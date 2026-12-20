import { describe, expect, it } from "vitest";

import type { IdempotencyClaims } from "../../../src/core/idempotent-write.ts";
import type { CredentialProvider } from "../../../src/credentials/provider.ts";

import {
  createConnections,
  credentialRefresher,
} from "../../../src/blocks/connections/index.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult } from "../../../src/core/result.ts";

const AT = "2026-12-01T10:00:00Z";

/** A row with every optional column empty. */
const BARE = {
  id: "k2",
  organizationId: "org",
  userId: null,
  provider: "google",
  accountId: "b@example.com",
  label: null,
  scopes: [],
  status: "active",
  credentialRef: null,
  tokenExpiresAt: null,
  lastRefreshedAt: null,
  lastError: null,
  lastErrorAt: null,
  metadata: null,
  createdAt: AT,
  updatedAt: AT,
};

const SYNC_ROW = {
  id: "s1",
  organizationId: "org",
  connectionId: "k2",
  resource: "primary",
  targetType: "calendar",
  targetId: "c1",
  cursor: "tok",
  fullResync: true,
  status: "failing",
  lastRunAt: AT,
  lastSuccessAt: null,
  lastError: "boom",
  lastErrorAt: AT,
  failures: 3,
  nextAttemptAt: AT,
  disabledAt: null,
};

const MAPPING_ROW = {
  externalId: "e1",
  subjectType: "calendar_event",
  subjectId: "ev1",
  etag: "1",
  lastSeenAt: AT,
  removedAt: null,
};

type Handler = (args: Record<string, unknown>) => unknown;

function fakeTransport(results: Readonly<Record<string, unknown>>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    transport: {
      call(
        _schema: string,
        fn: string,
        args: Readonly<Record<string, unknown>>,
      ) {
        calls.push([fn, { ...args }]);

        const found = results[fn];

        if (found instanceof Error) {
          return Promise.reject(found);
        }

        if (typeof found !== "function") {
          return Promise.resolve(found);
        }

        // SAFETY: a function result in the table is a `Handler`.
        const handler = found as Handler;

        return Promise.resolve(handler({ ...args }));
      },
    },
  };
}

function provider(
  getToken: CredentialProvider["getToken"],
): CredentialProvider {
  return {
    apiVersion: 1,
    name: "fake",
    getToken,
    capabilities: () => ({
      userSubjects: true,
      authorization: false,
      revoke: false,
      inbound: false,
    }),
    revoke: () => AsyncResult.ok(false),
  };
}

const CLAIMED = {
  ...SYNC_ROW,
  status: "idle",
  failures: 0,
  nextAttemptAt: Temporal.Instant.from(AT),
  lastRunAt: undefined,
  lastSuccessAt: undefined,
  lastError: undefined,
  lastErrorAt: undefined,
  disabledAt: undefined,
  cursor: undefined,
  targetType: undefined,
  targetId: undefined,
  claim: "c1",
} as const;

describe("connections client paths", () => {
  it("reads a bare row with empty optional columns", async () => {
    const connections = createConnections({
      transport: fakeTransport({ get_connection: BARE }).transport,
    });

    const row = await connections.get("k2").orThrow();

    expect(row.userId).toBeUndefined();
    expect(row.credentialRef).toBeUndefined();
    expect(row.tokenExpiresAt).toBeUndefined();
    expect(row.metadata).toEqual({});
    expect(row.fields).toEqual({});
  });

  it("refuses a row with an unknown status", async () => {
    const connections = createConnections({
      transport: fakeTransport({ get_connection: { ...BARE, status: "odd" } })
        .transport,
    });

    const result = await connections.get("k2");

    expect(result.ok).toBe(false);
  });

  it("lists, sends every connect option and reads due refreshes", async () => {
    const service = fakeTransport({
      list_connections: [BARE],
      upsert_connection: BARE,
      due_connection_refreshes: [BARE],
    });

    const connections = createConnections({ transport: service.transport });

    expect(await connections.list("org").orThrow()).toHaveLength(1);

    await connections
      .connect({
        organizationId: "org",
        provider: "google",
        accountId: "b@example.com",
        label: "Work",
        status: "active",
        credentialRef: null,
        tokenExpiresAt: null,
        metadata: { region: "eu" },
        createdBy: "u1",
      })
      .orThrow();

    expect(service.calls[1]?.[1]["connection"]).toEqual({
      label: "Work",
      status: "active",
      credentialRef: null,
      tokenExpiresAt: null,
      metadata: { region: "eu" },
      createdBy: "u1",
    });

    await connections.dueRefreshes().orThrow();
    await connections.dueRefreshes({ withinSeconds: 60, limit: 5 }).orThrow();

    expect(service.calls.slice(2).map(([, args]) => args)).toEqual([
      { within_seconds: 300, max_rows: 100 },
      { within_seconds: 60, max_rows: 5 },
    ]);
  });

  it("replays a connect with the same idempotency key", async () => {
    const service = fakeTransport({ upsert_connection: BARE });
    const stored: unknown[] = [];

    const idempotency: IdempotencyClaims = {
      begin: () =>
        AsyncResult.ok(
          stored.length === 0
            ? { state: "started", status: null, body: null, holder: "h" }
            : { state: "replay", status: 200, body: stored[0], holder: "h" },
        ),
      complete: ({ body }) => {
        stored.push(body);

        return AsyncResult.ok(true);
      },
      release: () => AsyncResult.ok(true),
    };

    const connections = createConnections({
      transport: service.transport,
      idempotency,
    });

    const input = {
      organizationId: "org",
      provider: "google",
      accountId: "b@example.com",
      idempotencyKey: "once",
    };

    const first = await connections.connect(input).orThrow();
    const second = await connections.connect(input).orThrow();

    expect(second.id).toBe(first.id);
    expect(service.calls).toHaveLength(1);
  });

  it("answers a stale connect with the conflict", async () => {
    const stale = Object.assign(
      new Error("the connection changed since it was read"),
      { code: "BS409", hint: "STALE_WRITE" },
    );

    const connections = createConnections({
      transport: fakeTransport({ upsert_connection: stale }).transport,
    });

    const result = await connections.connect({
      organizationId: "org",
      provider: "google",
      accountId: "b@example.com",
      expectedVersion: Temporal.Instant.from(AT),
    });

    expect(result.ok).toBe(false);
  });

  it("disconnects without a credential and reports an invisible one", async () => {
    const connections = createConnections({
      transport: fakeTransport({
        delete_connection: (args: Record<string, unknown>) =>
          args["connection_id"] === "k2" ? BARE : null,
      }).transport,
    });

    expect(await connections.disconnect("k2").orThrow()).toBe(true);
    expect(await connections.disconnect("nope").orThrow()).toBe(false);
  });

  it("keeps a connection active when the refresher fails for another reason", async () => {
    const service = fakeTransport({
      claim_connection_refresh: { ...BARE, claim: "c1" },
      fail_connection_refresh: true,
    });

    const connections = createConnections({ transport: service.transport });
    const controller = new AbortController();

    const result = await connections.refresh({
      connectionId: "k2",
      leaseSeconds: 30,
      signal: controller.signal,
      refresher: {
        refresh: ({ signal }) => {
          expect(signal).toBe(controller.signal);

          return AsyncResult.err(dbError("timeout", "provider down"));
        },
      },
    });

    expect(result.ok).toBe(false);
    expect(service.calls[0]?.[1]).toEqual({
      connection_id: "k2",
      lease_seconds: 30,
    });
    expect(service.calls[1]?.[1]["reauthorize"]).toBe(false);
  });

  it("returns the failure of recording a failed refresh", async () => {
    const connections = createConnections({
      transport: fakeTransport({
        claim_connection_refresh: { ...BARE, claim: "c1" },
        fail_connection_refresh: new Error("database down"),
      }).transport,
    });

    const result = await connections.refresh({
      connectionId: "k2",
      refresher: { refresh: () => AsyncResult.err(dbError("timeout", "down")) },
    });

    expect(result.ok ? undefined : result.error.message).toContain(
      "database down",
    );
  });

  it("skips a refresh whose claim was lost before it completed", async () => {
    const service = fakeTransport({
      claim_connection_refresh: { ...BARE, claim: "c1" },
      complete_connection_refresh: false,
    });

    const connections = createConnections({ transport: service.transport });

    const outcome = await connections
      .refresh({
        connectionId: "k2",
        refresher: {
          refresh: () =>
            AsyncResult.ok({ credentialRef: { provider: "vault", id: "x" } }),
        },
      })
      .orThrow();

    expect(outcome).toEqual({ status: "skipped" });
    expect(service.calls[1]?.[1]).toEqual({
      connection_id: "k2",
      claim: "c1",
      expires_at: null,
      credential_ref: { provider: "vault", id: "x" },
    });
  });

  it("asks to reauthorize a connection without a credential", async () => {
    const service = fakeTransport({
      claim_connection_refresh: { ...BARE, claim: "c1" },
      fail_connection_refresh: true,
    });

    const connections = createConnections({ transport: service.transport });

    const result = await connections.refresh({
      connectionId: "k2",
      refresher: credentialRefresher(
        provider(() => AsyncResult.err(dbError("timeout", "unused"))),
      ),
    });

    expect(result.ok ? undefined : result.error.hint).toBe(
      "CONNECTION_REAUTHORIZE",
    );
    expect(service.calls[1]?.[1]["reauthorize"]).toBe(true);
  });

  it("refreshes an app credential with the signal and no expiry", async () => {
    const seen: unknown[] = [];

    const refresher = credentialRefresher(
      provider((_ref, options) => {
        seen.push(options);

        return AsyncResult.ok({ token: "t", headers: {} });
      }),
    );

    const controller = new AbortController();

    const result = await refresher
      .refresh({
        connection: {
          id: "k2",
          organizationId: "org",
          userId: undefined,
          provider: "google",
          accountId: "b@example.com",
          label: undefined,
          scopes: ["calendar"],
          status: "active",
          credentialRef: { provider: "vault", tenant: "org", name: "g" },
          tokenExpiresAt: undefined,
          lastRefreshedAt: undefined,
          lastError: undefined,
          lastErrorAt: undefined,
          metadata: {},
          createdAt: Temporal.Instant.from(AT),
          updatedAt: Temporal.Instant.from(AT),
          fields: {},
        },
        signal: controller.signal,
      })
      .orThrow();

    expect(result).toEqual({});
    expect(seen).toEqual([
      {
        subject: { type: "app" },
        scopes: ["calendar"],
        fresh: true,
        signal: controller.signal,
      },
    ]);
  });

  it("claims, completes and resets syncs with and without options", async () => {
    const service = fakeTransport({
      claim_connection_sync: (args: Record<string, unknown>) =>
        args["force"] === true ? { ...SYNC_ROW, claim: "c9" } : null,
      complete_connection_sync: true,
      fail_connection_sync: null,
      reset_connection_sync: true,
      list_connection_syncs: [SYNC_ROW],
      due_connection_syncs: [{ ...SYNC_ROW, provider: "google" }],
    });

    const connections = createConnections({ transport: service.transport });

    expect(
      await connections
        .claimSync({ connectionId: "k2", resource: "primary" })
        .orThrow(),
    ).toBeUndefined();

    const claimed = await connections
      .claimSync({
        connectionId: "k2",
        resource: "primary",
        targetType: "calendar",
        targetId: "c1",
        leaseSeconds: 60,
        force: true,
      })
      .orThrow();

    expect(claimed?.claim).toBe("c9");
    expect(claimed?.status).toBe("failing");
    expect(claimed?.fullResync).toBe(true);

    expect(
      await connections
        .completeSync({ sync: CLAIMED, cursor: undefined })
        .orThrow(),
    ).toBe(true);

    await connections
      .completeSync({
        sync: CLAIMED,
        cursor: "next",
        nextAt: Temporal.Instant.from(AT),
      })
      .orThrow();

    expect(
      await connections.failSync({ sync: CLAIMED, error: "boom" }).orThrow(),
    ).toBeUndefined();

    expect(await connections.resetSync({ syncId: "s1" }).orThrow()).toBe(true);

    const [sync] = await connections.syncs("k2").orThrow();

    expect(sync?.failures).toBe(3);

    const [due] = await connections.dueSyncs().orThrow();

    expect(due?.provider).toBe("google");

    await connections.dueSyncs({ limit: 3 }).orThrow();

    expect(
      service.calls.map(([fn, args]) => [fn, args] as const).slice(0, 7),
    ).toEqual([
      [
        "claim_connection_sync",
        {
          connection_id: "k2",
          resource: "primary",
          target_type: null,
          target_id: null,
          lease_seconds: 300,
          force: false,
        },
      ],
      [
        "claim_connection_sync",
        {
          connection_id: "k2",
          resource: "primary",
          target_type: "calendar",
          target_id: "c1",
          lease_seconds: 60,
          force: true,
        },
      ],
      [
        "complete_connection_sync",
        { sync_id: "s1", claim: "c1", cursor: null, next_at: null },
      ],
      [
        "complete_connection_sync",
        { sync_id: "s1", claim: "c1", cursor: "next", next_at: AT },
      ],
      [
        "fail_connection_sync",
        {
          sync_id: "s1",
          claim: "c1",
          error: "boom",
          full_resync: false,
          max_failures: 8,
          base_seconds: 60,
          max_seconds: 21_600,
        },
      ],
      ["reset_connection_sync", { sync_id: "s1", full_resync: false }],
      ["list_connection_syncs", { connection_id: "k2" }],
    ]);
    expect(service.calls.slice(-2).map(([, args]) => args)).toEqual([
      { max_rows: 100 },
      { max_rows: 3 },
    ]);
  });

  it("reads and writes mappings", async () => {
    const service = fakeTransport({
      changed_connection_mappings: [
        { externalId: "e1", subjectType: null, subjectId: null },
        {
          externalId: "e2",
          subjectType: "calendar_event",
          subjectId: "ev2",
          removedAt: AT,
        },
      ],
      upsert_connection_mappings: [
        { ...MAPPING_ROW, created: true, deleted: false },
        { ...MAPPING_ROW, externalId: "e2", removedAt: AT, deleted: true },
      ],
      find_connection_mappings: [MAPPING_ROW],
      stale_connection_mappings: [{ ...MAPPING_ROW, etag: null }],
    });

    const connections = createConnections({ transport: service.transport });

    const pending = await connections
      .changedMappings({
        connectionId: "k2",
        resource: "primary",
        items: [{ externalId: "e1" }, { externalId: "e2", etag: "2" }],
      })
      .orThrow();

    expect(pending.map((item) => item.deleted)).toEqual([false, true]);

    const changed = await connections
      .upsertMappings({
        connectionId: "k2",
        resource: "primary",
        items: [
          {
            externalId: "e1",
            etag: "1",
            subjectType: "calendar_event",
            subjectId: "ev1",
          },
          { externalId: "e2", deleted: true },
        ],
      })
      .orThrow();

    expect(changed.map((row) => [row.created, row.deleted])).toEqual([
      [true, false],
      [false, true],
    ]);
    expect(changed[1]?.removedAt?.toString()).toBe(AT);

    expect(
      await connections
        .findMappings({
          connectionId: "k2",
          resource: "primary",
          externalIds: ["e1"],
        })
        .orThrow(),
    ).toHaveLength(1);

    const [stale] = await connections
      .staleMappings({
        connectionId: "k2",
        resource: "primary",
        seenBefore: Temporal.Instant.from(AT),
      })
      .orThrow();

    expect(stale?.etag).toBeUndefined();
    expect(service.calls[0]?.[1]["items"]).toEqual([
      { externalId: "e1", etag: null },
      { externalId: "e2", etag: "2" },
    ]);
    expect(service.calls[1]?.[1]["items"]).toEqual([
      {
        externalId: "e1",
        etag: "1",
        subjectType: "calendar_event",
        subjectId: "ev1",
        deleted: false,
      },
      { externalId: "e2", etag: null, deleted: true },
    ]);
    expect(service.calls[3]?.[1]["seen_before"]).toBe(AT);
  });
});
