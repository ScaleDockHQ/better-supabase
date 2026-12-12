import { describe, expect, it } from "vitest";

import type { CredentialProvider } from "../../../src/credentials/provider.ts";

import {
  connectionsBlock,
  createConnections,
  credentialRefresher,
} from "../../../src/blocks/connections/index.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult } from "../../../src/core/result.ts";

const AT = "2026-12-01T10:00:00Z";

const ROW = {
  id: "k1",
  organizationId: "org",
  userId: "u1",
  provider: "google",
  accountId: "a@example.com",
  label: null,
  scopes: ["calendar"],
  status: "active",
  credentialRef: { provider: "vault", tenant: "org", name: "google:a" },
  tokenExpiresAt: AT,
  lastRefreshedAt: null,
  lastError: null,
  lastErrorAt: null,
  metadata: {},
  createdAt: AT,
  updatedAt: AT,
  fields: { region: "eu" },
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

function fakeCredentials(
  token: () => AsyncResult<{ expiresAt?: Temporal.Instant }>,
): CredentialProvider & { readonly revoked: unknown[] } {
  const revoked: unknown[] = [];

  return {
    apiVersion: 1,
    name: "fake",
    revoked,
    getToken: () =>
      token().map((result) => ({ token: "t", headers: {}, ...result })),
    capabilities: () => ({
      userSubjects: true,
      authorization: false,
      revoke: true,
      inbound: false,
    }),
    revoke: (ref, options) => {
      revoked.push([ref, options.subject]);

      return AsyncResult.ok(true);
    },
  };
}

describe("connections", () => {
  it("declares its block and permissions", () => {
    expect(connectionsBlock.name).toBe("connections");
    expect(connectionsBlock.sql).toEqual(["connections"]);
  });

  it("connects an account through the service role with its extra fields", async () => {
    const user = fakeTransport({});
    const service = fakeTransport({ upsert_connection: ROW });

    const connections = createConnections({
      transport: user.transport,
      service: service.transport,
    });

    const connection = await connections
      .connect({
        organizationId: "org",
        provider: "google",
        accountId: "a@example.com",
        userId: "u1",
        scopes: ["calendar"],
        tokenExpiresAt: Temporal.Instant.from(AT),
        fields: { region: "eu" },
      })
      .orThrow();

    expect(service.calls).toEqual([
      [
        "upsert_connection",
        {
          tenant: "org",
          provider: "google",
          account_id: "a@example.com",
          connection: {
            userId: "u1",
            scopes: ["calendar"],
            tokenExpiresAt: AT,
            fields: { region: "eu" },
          },
        },
      ],
    ]);
    expect(user.calls).toEqual([]);
    expect(connection).toMatchObject({
      id: "k1",
      userId: "u1",
      status: "active",
      fields: { region: "eu" },
    });
    expect(connection.tokenExpiresAt?.toString()).toBe(AT);
  });

  it("sends expectedVersion and asks for the idempotency option with a key", async () => {
    const service = fakeTransport({ upsert_connection: ROW });
    const connections = createConnections({ transport: service.transport });

    await connections
      .connect({
        organizationId: "org",
        provider: "google",
        accountId: "a@example.com",
        expectedVersion: Temporal.Instant.from(AT),
      })
      .orThrow();

    expect(service.calls[0]?.[1]["connection"]).toEqual({
      expectedVersion: "2026-12-01T10:00:00Z",
    });

    const keyed = await connections.connect({
      organizationId: "org",
      provider: "google",
      accountId: "a@example.com",
      idempotencyKey: "k",
    });

    expect(keyed.ok ? undefined : keyed.error.hint).toBe(
      "IDEMPOTENCY_NOT_CONFIGURED",
    );
  });

  it("answers not_found for a connection the caller can't see", async () => {
    const connections = createConnections({
      transport: fakeTransport({ get_connection: null }).transport,
    });

    const result = await connections.get("k1");

    expect(result.ok ? undefined : result.error.hint).toBe(
      "CONNECTION_NOT_FOUND",
    );
  });

  it("refreshes under a lease and stores the new expiry", async () => {
    const expires = Temporal.Instant.from("2026-12-01T11:00:00Z");

    const service = fakeTransport({
      claim_connection_refresh: { ...ROW, claim: "c1" },
      complete_connection_refresh: true,
    });

    const connections = createConnections({ transport: service.transport });

    const outcome = await connections
      .refresh({
        connectionId: "k1",
        refresher: credentialRefresher(
          fakeCredentials(() => AsyncResult.ok({ expiresAt: expires })),
        ),
      })
      .orThrow();

    expect(outcome).toEqual({ status: "refreshed", expiresAt: expires });
    expect(service.calls.at(-1)).toEqual([
      "complete_connection_refresh",
      {
        connection_id: "k1",
        claim: "c1",
        expires_at: expires.toString(),
        credential_ref: null,
      },
    ]);
  });

  it("skips a refresh another worker holds", async () => {
    const service = fakeTransport({ claim_connection_refresh: null });
    const connections = createConnections({ transport: service.transport });

    const outcome = await connections
      .refresh({
        connectionId: "k1",
        refresher: { refresh: () => AsyncResult.ok({}) },
      })
      .orThrow();

    expect(outcome).toEqual({ status: "skipped" });
    expect(service.calls.map(([fn]) => fn)).toEqual([
      "claim_connection_refresh",
    ]);
  });

  it("asks a person to reauthorize when the provider refuses the grant", async () => {
    const service = fakeTransport({
      claim_connection_refresh: { ...ROW, claim: "c1" },
      fail_connection_refresh: true,
    });

    const connections = createConnections({ transport: service.transport });

    const result = await connections.refresh({
      connectionId: "k1",
      refresher: credentialRefresher(
        fakeCredentials(() =>
          AsyncResult.err(dbError("unauthorized", "invalid_grant")),
        ),
      ),
    });

    expect(result.ok).toBe(false);
    expect(service.calls.at(-1)).toEqual([
      "fail_connection_refresh",
      {
        connection_id: "k1",
        claim: "c1",
        error: "invalid_grant",
        reauthorize: true,
      },
    ]);
  });

  it("revokes the credential of a disconnected account", async () => {
    const credentials = fakeCredentials(() => AsyncResult.ok({}));

    const connections = createConnections({
      transport: fakeTransport({ delete_connection: ROW }).transport,
      credentials,
    });

    expect(await connections.disconnect("k1").orThrow()).toBe(true);
    expect(credentials.revoked).toEqual([
      [ROW.credentialRef, { type: "user", id: "u1" }],
    ]);
  });

  it("sends the retry policy with a failed sync", async () => {
    const service = fakeTransport({
      fail_connection_sync: { failures: 2, nextAttemptAt: AT, disabled: false },
    });

    const connections = createConnections({
      transport: service.transport,
      retry: { maxFailures: 4, baseDelaySeconds: 30, maxDelaySeconds: 600 },
    });

    const sync = {
      id: "s1",
      organizationId: "org",
      connectionId: "k1",
      resource: "primary",
      targetType: undefined,
      targetId: undefined,
      cursor: undefined,
      fullResync: false,
      status: "idle",
      lastRunAt: undefined,
      lastSuccessAt: undefined,
      lastError: undefined,
      lastErrorAt: undefined,
      failures: 1,
      nextAttemptAt: Temporal.Instant.from(AT),
      disabledAt: undefined,
      claim: "c1",
    } as const;

    const failed = await connections
      .failSync({ sync, error: "boom", fullResync: true })
      .orThrow();

    expect(failed?.failures).toBe(2);
    expect(service.calls[0]).toEqual([
      "fail_connection_sync",
      {
        sync_id: "s1",
        claim: "c1",
        error: "boom",
        full_resync: true,
        max_failures: 4,
        base_seconds: 30,
        max_seconds: 600,
      },
    ]);
  });
});
