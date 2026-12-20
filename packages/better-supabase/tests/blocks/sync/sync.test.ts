import * as v from "valibot";
import { describe, expect, it } from "vitest";

import type {
  SyncProvider,
  SyncPushRequest,
} from "../../../src/blocks/sync/index.ts";

import {
  SyncProviderError,
  createSync,
  syncBlock,
  syncEvents,
} from "../../../src/blocks/sync/index.ts";

const AT = "2026-10-22T10:00:00Z";
const CONN = "c1";

interface FakeState {
  id: string;
  entity: string;
  localId: string;
  payloadHash: string;
  status: string;
  attempts: number;
  claim: string | null;
  remoteId: string | null;
  remoteVersion: string | null;
  lastError: string | null;
}

interface World {
  connection: Record<string, unknown>;
  states: FakeState[];
  maps: Map<string, string>;
  cursor: unknown;
  hooks: Set<string>;
  calls: string[];
  failComplete: boolean;
  failFail: boolean;
  failClaim: boolean;
}

const stateJson = (s: FakeState): Record<string, unknown> => ({
  id: s.id,
  organizationId: "org-1",
  connectionId: CONN,
  entity: s.entity,
  localId: s.localId,
  direction: "push",
  status: s.status,
  payloadHash: s.payloadHash,
  attempts: s.attempts,
  maxAttempts: 8,
  nextAttemptAt: AT,
  remoteId: s.remoteId,
  lastError: s.lastError,
  lastErrorCode: null,
  syncedAt: s.status === "synced" ? AT : null,
  createdAt: AT,
  updatedAt: AT,
});

// A small stand-in for the SQL module: it keeps the states, the id map and the
// claim bookkeeping the way the functions do.
function world(extra: Record<string, unknown> = {}): {
  w: World;
  transport: {
    call: (
      schema: string,
      fn: string,
      args: Readonly<Record<string, unknown>>,
    ) => Promise<unknown>;
  };
} {
  const w: World = {
    connection: {
      id: CONN,
      organizationId: "org-1",
      provider: "fake",
      name: "main",
      status: "active",
      credentialRef: { vault: "k1" },
      hasCredential: true,
      scopes: ["invoices"],
      settings: { division: 7 },
      conflictPolicy: {},
      termsAcceptedAt: AT,
      termsAcceptedBy: "u1",
      blockedUntil: null,
      lastSyncedAt: null,
      lastError: null,
      counts: { pending: "2" },
      createdAt: AT,
      updatedAt: AT,
      fields: { cost_center: "ops" },
      ...extra,
    },
    states: [],
    maps: new Map(),
    cursor: null,
    hooks: new Set(),
    calls: [],
    failComplete: false,
    failFail: false,
    failClaim: false,
  };

  let n = 0;

  const find = (id: unknown): FakeState => {
    const found = w.states.find((s) => s.id === id);

    if (found === undefined) {
      throw new Error("no such sync state");
    }

    return found;
  };

  const handlers: Record<string, (a: Record<string, unknown>) => unknown> = {
    connect_sync: () => w.connection,
    set_sync_connection_status: (a) => {
      w.connection["status"] = a["status"];

      return w.connection;
    },
    delete_sync_connection: () => ({ credentialRef: { vault: "k1" } }),
    get_sync_connection: (a) =>
      a["connection_id"] === CONN ? w.connection : null,
    list_sync_connections: () => [w.connection],
    get_sync_credential: () => ({
      ...w.connection,
      conflictPolicy: w.connection["conflictPolicy"],
    }),
    request_sync: (a) => {
      const found = w.states.find(
        (s) => s.entity === a["entity"] && s.localId === a["local_id"],
      );

      if (found !== undefined) {
        const same =
          found.status === "synced" && found.payloadHash === a["payload_hash"];

        if (!same) {
          found.payloadHash = String(a["payload_hash"]);
          found.status = "pending";
        }

        return { ...stateJson(found), queued: !same };
      }

      n += 1;

      const created: FakeState = {
        id: `s${String(n)}`,
        entity: String(a["entity"]),
        localId: String(a["local_id"]),
        payloadHash: String(a["payload_hash"]),
        status: "pending",
        attempts: 0,
        claim: null,
        remoteId: null,
        remoteVersion: null,
        lastError: null,
      };

      w.states.push(created);

      return { ...stateJson(created), queued: true };
    },
    list_sync_states: () => w.states.map(stateJson),
    get_sync_state: (a) => {
      const found = w.states.find((s) => s.localId === a["local_id"]);

      return found === undefined ? null : stateJson(found);
    },
    resolve_sync_state: (a) => {
      const s = find(a["state_id"]);

      s.status = a["resolution"] === "retry" ? "pending" : "skipped";

      return stateJson(s);
    },
    lookup_sync_id: (a) => {
      const remote = w.maps.get(
        `${String(a["entity"])}/${String(a["local_id"])}`,
      );

      return remote === undefined
        ? null
        : {
            id: "m1",
            organizationId: "org-1",
            connectionId: CONN,
            entity: a["entity"],
            localId: a["local_id"],
            remoteId: remote,
            remoteVersion: null,
            contentHash: null,
            syncedAt: AT,
          };
    },
    link_sync_id: (a) => {
      w.maps.set(
        `${String(a["entity"])}/${String(a["local_id"])}`,
        String(a["remote_id"]),
      );

      return {
        id: "m1",
        organizationId: "org-1",
        connectionId: CONN,
        entity: a["entity"],
        localId: a["local_id"],
        remoteId: a["remote_id"],
        remoteVersion: a["remote_version"],
        contentHash: a["content_hash"],
        syncedAt: AT,
      };
    },
    claim_sync_states: () => {
      if (w.failClaim) {
        throw new Error("claim down");
      }

      if (w.connection["status"] !== "active") {
        return [];
      }

      const due = w.states.filter((s) => s.status === "pending");

      return due.map((s) => {
        s.status = "syncing";
        s.attempts += 1;
        s.claim = `claim-${s.id}-${String(s.attempts)}`;

        const remote = w.maps.get(`${s.entity}/${s.localId}`);

        return {
          id: s.id,
          organizationId: "org-1",
          connectionId: CONN,
          entity: s.entity,
          localId: s.localId,
          direction: "push",
          payloadHash: s.payloadHash,
          attempt: s.attempts,
          maxAttempts: 8,
          claim: s.claim,
          idempotencyKey: `${s.id}:${s.payloadHash}`,
          remoteId: remote ?? null,
          remoteVersion: null,
        };
      });
    },
    complete_sync_state: (a) => {
      if (w.failComplete) {
        throw new Error("complete down");
      }

      const s = find(a["state_id"]);

      w.maps.set(`${s.entity}/${s.localId}`, String(a["remote_id"]));
      s.status = "synced";
      s.remoteId = String(a["remote_id"]);

      return stateJson(s);
    },
    fail_sync_state: (a) => {
      if (w.failFail) {
        throw new Error("fail down");
      }

      const s = find(a["state_id"]);

      s.lastError = String(a["message"]);
      s.status =
        a["kind"] === "permanent"
          ? "failed"
          : a["kind"] === "conflict"
            ? "conflict"
            : "pending";

      return stateJson(s);
    },
    report_sync_connection_error: () => w.connection,
    due_sync_connections: () => [
      { connectionId: CONN, organizationId: "org-1", provider: "fake" },
    ],
    get_sync_cursor: () => w.cursor,
    advance_sync_cursor: (a) => {
      w.cursor = a["cursor"];

      return true;
    },
    record_sync_webhook: (a) => {
      const key = String(a["key"]);
      const fresh = !w.hooks.has(key);

      w.hooks.add(key);

      return fresh;
    },
  };

  return {
    w,
    transport: {
      call(_schema, fn, args) {
        w.calls.push(fn);

        const handler = handlers[fn];

        if (handler === undefined) {
          return Promise.reject(new Error(`unexpected ${fn}`));
        }

        try {
          return Promise.resolve(handler({ ...args }));
        } catch (error) {
          return Promise.reject(error);
        }
      },
    },
  };
}

// A remote system that keeps what was pushed under its own ids and honors the
// idempotency key, so a retried push creates nothing twice.
function remoteSystem(script: Record<string, SyncProviderError[]> = {}) {
  const records = new Map<
    string,
    { id: string; data: unknown; version: number }
  >();

  const keys = new Map<string, string>();
  const pushes: SyncPushRequest[] = [];
  let ids = 0;

  const provider: SyncProvider = {
    apiVersion: 1,
    name: "fake",
    terms: { version: "1" },
    async push(request) {
      pushes.push(request);

      const planned = script[request.localId]?.shift();

      if (planned !== undefined) {
        throw planned;
      }

      const seen = keys.get(request.idempotencyKey);

      if (seen !== undefined) {
        return { remoteId: seen };
      }

      const id = request.remoteId ?? `R-${String((ids += 1))}`;
      const found = records.get(id);

      records.set(id, {
        id,
        data: request.payload,
        version: (found?.version ?? 0) + 1,
      });
      keys.set(request.idempotencyKey, id);

      return { remoteId: id, remoteVersion: String(records.get(id)?.version) };
    },
    async pull(request) {
      const page = request.cursor === null ? 1 : Number(request.cursor) + 1;

      return {
        items: [
          {
            entity: "invoice",
            remoteId: `P-${String(page)}`,
            remoteVersion: "1",
            data: { n: page },
          },
          {
            entity: "invoice",
            remoteId: `Q-${String(page)}`,
            data: { n: page },
          },
        ],
        cursor: page,
        done: page >= 2,
      };
    },
    async verifyWebhook(request) {
      if (request.headers["x-sig"] === "bad") {
        throw new Error("bad signature");
      }

      if (request.body === "") {
        return null;
      }

      return { key: request.body };
    },
  };

  return { provider, records, pushes };
}

const load = async (state: { localId: string }) => ({
  payload: { id: state.localId },
});

describe("sync block", () => {
  it("describes itself", () => {
    expect(syncBlock.name).toBe("sync");
    expect(syncEvents).toBeDefined();
  });

  it("manages connections without exposing the credential", async () => {
    const { transport, w } = world({
      conflictPolicy: { invoice: "local_wins", x: "nope" },
      status: "weird",
      scopes: [3],
    });

    const sync = createSync({
      transport,
      tenant: "org-1",
      fields: v.object({ cost_center: v.optional(v.string()) }),
    });

    const connection = await sync
      .connect({
        provider: "fake",
        name: "main",
        credentialRef: { vault: "k1" },
        scopes: ["invoices"],
        settings: { division: 7 },
        conflictPolicy: { invoice: "local_wins" },
        acceptTerms: true,
        fields: { cost_center: "ops" },
      })
      .orThrow();

    expect(connection.hasCredential).toBe(true);
    expect("credentialRef" in connection).toBe(false);
    expect(connection.conflictPolicy).toEqual({ invoice: "local_wins" });
    expect(connection.status).toBe("needs_auth");
    expect(connection.scopes).toEqual(["3"]);
    expect(connection.fields).toEqual({ cost_center: "ops" });
    expect(connection.termsAcceptedAt?.toString()).toBe("2026-10-22T10:00:00Z");

    w.connection["status"] = "active";
    w.connection["scopes"] = ["invoices"];

    expect(
      (await sync.setStatus({ id: CONN, status: "paused" }).orThrow()).status,
    ).toBe("paused");
    expect((await sync.getConnection(CONN).orThrow())?.id).toBe(CONN);
    expect(await sync.getConnection("none").orThrow()).toBeNull();
    expect(await sync.listConnections().orThrow()).toHaveLength(1);
    expect(await sync.disconnect(CONN).orThrow()).toEqual({
      credentialRef: { vault: "k1" },
    });
  });

  it("reads the credential reference for the provider only", async () => {
    const { transport } = world({
      credentialRef: "text",
      settings: null,
      termsAcceptedAt: null,
    });

    const sync = createSync({ transport, tenant: "org-1" });
    const info = await sync.credential(CONN).orThrow();

    expect(info.credentialRef).toBeNull();
    expect(info.settings).toEqual({});
    expect(info.termsAcceptedAt).toBeUndefined();
  });

  it("needs a tenant for tenant calls", async () => {
    const { transport } = world();
    const sync = createSync({ transport });

    expect((await sync.listConnections()).ok).toBe(false);
  });

  it("pushes one record once, however often it is requested", async () => {
    const { transport, w } = world();
    const sync = createSync({ transport, tenant: "org-1" });
    const remote = remoteSystem();

    const first = await sync
      .request({
        connectionId: CONN,
        entity: "invoice",
        localId: "inv-1",
        payloadHash: "h1",
      })
      .orThrow();

    expect(first.queued).toBe(true);

    const summary = await sync
      .run({ connectionId: CONN, provider: remote.provider, load })
      .orThrow();

    expect(summary).toEqual({
      claimed: 1,
      synced: 1,
      retried: 0,
      failed: 0,
      conflicts: 0,
      skipped: false,
    });

    const again = await sync
      .request({
        connectionId: CONN,
        entity: "invoice",
        localId: "inv-1",
        payloadHash: "h1",
      })
      .orThrow();

    expect(again.queued).toBe(false);
    expect(
      (
        await sync
          .run({ connectionId: CONN, provider: remote.provider, load })
          .orThrow()
      ).claimed,
    ).toBe(0);
    expect(remote.records.size).toBe(1);

    // New content updates the same remote record.
    await sync
      .request({
        connectionId: CONN,
        entity: "invoice",
        localId: "inv-1",
        payloadHash: "h2",
      })
      .orThrow();
    await sync
      .run({ connectionId: CONN, provider: remote.provider, load })
      .orThrow();

    expect(remote.records.size).toBe(1);
    expect(remote.pushes.at(-1)?.remoteId).toBe("R-1");
    expect(w.maps.get("invoice/inv-1")).toBe("R-1");

    // A retried push with the same key creates nothing.
    const key = remote.pushes[0]?.idempotencyKey ?? "";

    expect(key).toBe("s1:h1");
    expect(
      await sync
        .state({ connectionId: CONN, entity: "invoice", localId: "inv-1" })
        .orThrow(),
    ).not.toBeNull();
    expect(
      await sync
        .state({ connectionId: CONN, entity: "invoice", localId: "zzz" })
        .orThrow(),
    ).toBeNull();
    expect(await sync.states().orThrow()).toHaveLength(1);
    expect(
      (
        await sync
          .lookupId({ connectionId: CONN, entity: "invoice", localId: "inv-1" })
          .orThrow()
      )?.remoteId,
    ).toBe("R-1");
    expect(
      await sync
        .lookupId({ connectionId: CONN, entity: "invoice", localId: "zzz" })
        .orThrow(),
    ).toBeNull();
  });

  it("retries a rate limited record without holding back the others", async () => {
    const { transport } = world();
    const sync = createSync({ transport, tenant: "org-1" });

    const remote = remoteSystem({
      "inv-1": [
        new SyncProviderError("slow down", {
          kind: "rate_limited",
          code: "429",
          retryAfterSeconds: 60,
        }),
      ],
      "inv-3": [new SyncProviderError("boom", { kind: "permanent" })],
    });

    for (const id of ["inv-1", "inv-2", "inv-3"]) {
      await sync
        .request({
          connectionId: CONN,
          entity: "invoice",
          localId: id,
          payloadHash: id,
        })
        .orThrow();
    }

    const summary = await sync
      .run({ connectionId: CONN, provider: remote.provider, load, batch: 5 })
      .orThrow();

    expect(summary).toMatchObject({
      claimed: 3,
      synced: 1,
      retried: 1,
      failed: 1,
    });
    expect(remote.records.size).toBe(1);

    const after = await sync
      .run({ connectionId: CONN, provider: remote.provider, load })
      .orThrow();

    expect(after).toMatchObject({ claimed: 1, synced: 1 });
    expect(remote.records.size).toBe(2);
  });

  it("treats a thrown plain error as transient and a missing record as permanent", async () => {
    const { transport } = world();
    const sync = createSync({ transport, tenant: "org-1" });
    const remote = remoteSystem();

    await sync
      .request({
        connectionId: CONN,
        entity: "invoice",
        localId: "a",
        payloadHash: "1",
      })
      .orThrow();
    await sync
      .request({
        connectionId: CONN,
        entity: "invoice",
        localId: "b",
        payloadHash: "1",
      })
      .orThrow();
    await sync
      .request({
        connectionId: CONN,
        entity: "invoice",
        localId: "c",
        payloadHash: "1",
      })
      .orThrow();

    const summary = await sync
      .run({
        connectionId: CONN,
        provider: remote.provider,
        load: async (state) => {
          if (state.localId === "a") {
            throw new Error("db down");
          }

          return state.localId === "b" ? null : { payload: 1 };
        },
      })
      .orThrow();

    expect(summary).toMatchObject({ synced: 1, retried: 1, failed: 1 });
  });

  it("honors the conflict policy", async () => {
    const conflict = (): SyncProviderError =>
      new SyncProviderError("changed", {
        kind: "conflict",
        remote: {
          id: "R-9",
          version: "4",
          updatedAt: "2026-01-01T00:00:00Z",
          data: { x: 1 },
        },
      });

    // local_wins pushes again with force.
    {
      const { transport } = world({
        conflictPolicy: { invoice: "local_wins" },
      });

      const sync = createSync({ transport, tenant: "org-1" });
      const remote = remoteSystem({ a: [conflict()] });

      await sync
        .request({
          connectionId: CONN,
          entity: "invoice",
          localId: "a",
          payloadHash: "1",
        })
        .orThrow();

      const summary = await sync
        .run({ connectionId: CONN, provider: remote.provider, load })
        .orThrow();

      expect(summary.synced).toBe(1);
      expect(remote.pushes.map((p) => p.force)).toEqual([false, true]);
      expect(remote.pushes[1]?.remoteId).toBe("R-9");
    }

    // remote_wins keeps the remote record and tells the app.
    {
      const { transport, w } = world({
        conflictPolicy: { invoice: "remote_wins" },
      });

      const sync = createSync({ transport, tenant: "org-1" });
      const remote = remoteSystem({ a: [conflict()], b: [conflict()] });
      const taken: unknown[] = [];

      await sync
        .request({
          connectionId: CONN,
          entity: "invoice",
          localId: "a",
          payloadHash: "1",
        })
        .orThrow();

      const summary = await sync
        .run({
          connectionId: CONN,
          provider: remote.provider,
          load,
          onRemote: async (_s, r) => {
            taken.push(r.data);
          },
        })
        .orThrow();

      expect(summary.synced).toBe(1);
      expect(taken).toEqual([{ x: 1 }]);
      expect(w.maps.get("invoice/a")).toBe("R-9");

      // A failing onRemote retries the record.
      await sync
        .request({
          connectionId: CONN,
          entity: "invoice",
          localId: "b",
          payloadHash: "1",
        })
        .orThrow();

      const failing = await sync
        .run({
          connectionId: CONN,
          provider: remote.provider,
          load,
          onRemote: async () => {
            throw new Error("store down");
          },
        })
        .orThrow();

      expect(failing.retried).toBe(1);
    }

    // last_write_wins with a newer remote and no onRemote hook.
    {
      const { transport } = world({
        conflictPolicy: { invoice: "last_write_wins" },
      });

      const sync = createSync({ transport, tenant: "org-1" });

      const remote = remoteSystem({
        a: [
          new SyncProviderError("changed", {
            kind: "conflict",
            remote: { updatedAt: "2030-01-01T00:00:00Z" },
          }),
        ],
      });

      await sync
        .request({
          connectionId: CONN,
          entity: "invoice",
          localId: "a",
          payloadHash: "1",
        })
        .orThrow();

      const summary = await sync
        .run({
          connectionId: CONN,
          provider: remote.provider,
          load: async () => ({
            payload: 1,
            updatedAt: "2026-01-01T00:00:00Z",
            hash: "1",
          }),
        })
        .orThrow();

      expect(summary.synced).toBe(1);
    }

    // No policy records the conflict for a person to resolve.
    {
      const { transport } = world();
      const sync = createSync({ transport, tenant: "org-1" });
      const remote = remoteSystem({ a: [conflict()] });

      await sync
        .request({
          connectionId: CONN,
          entity: "invoice",
          localId: "a",
          payloadHash: "1",
        })
        .orThrow();

      expect(
        (
          await sync
            .run({ connectionId: CONN, provider: remote.provider, load })
            .orThrow()
        ).conflicts,
      ).toBe(1);

      const state = await sync
        .state({ connectionId: CONN, entity: "invoice", localId: "a" })
        .orThrow();

      expect(
        (
          await sync
            .resolve({ id: state?.id ?? "", resolution: "retry" })
            .orThrow()
        ).status,
      ).toBe("pending");
      expect(
        (
          await sync
            .resolve({ id: state?.id ?? "", resolution: "skip" })
            .orThrow()
        ).status,
      ).toBe("skipped");
    }
  });

  it("refuses a provider whose terms the connection has not accepted", async () => {
    const { transport } = world({ termsAcceptedAt: null });
    const sync = createSync({ transport, tenant: "org-1" });

    const result = await sync.run({
      connectionId: CONN,
      provider: remoteSystem().provider,
      load,
    });

    expect(result.ok).toBe(false);
  });

  it("does nothing for a connection that is not active", async () => {
    const { transport } = world({ status: "paused" });
    const sync = createSync({ transport, tenant: "org-1" });

    const summary = await sync
      .run({ connectionId: CONN, provider: remoteSystem().provider, load })
      .orThrow();

    expect(summary.skipped).toBe(true);
  });

  it("reports store failures and runs pushes side by side", async () => {
    const { transport, w } = world();
    const sync = createSync({ transport, tenant: "org-1" });
    const remote = remoteSystem();

    const provider: SyncProvider = {
      ...remote.provider,
      limits: { batch: 2, concurrency: 2 },
    };

    for (const id of ["a", "b", "c"]) {
      await sync
        .request({
          connectionId: CONN,
          entity: "invoice",
          localId: id,
          payloadHash: id,
        })
        .orThrow();
    }

    expect(
      (
        await sync
          .run({ connectionId: CONN, provider, load, lease: 60 })
          .orThrow()
      ).synced,
    ).toBe(3);

    await sync
      .request({
        connectionId: CONN,
        entity: "invoice",
        localId: "d",
        payloadHash: "d",
      })
      .orThrow();
    w.failComplete = true;

    expect((await sync.run({ connectionId: CONN, provider, load })).ok).toBe(
      false,
    );

    w.failComplete = false;

    await sync
      .request({
        connectionId: CONN,
        entity: "invoice",
        localId: "e",
        payloadHash: "e",
      })
      .orThrow();
    w.failFail = true;

    expect(
      (
        await sync.run({
          connectionId: CONN,
          provider: remoteSystem({
            e: [new SyncProviderError("x", { kind: "permanent" })],
          }).provider,
          load,
        })
      ).ok,
    ).toBe(false);

    w.failFail = false;

    w.failClaim = true;

    expect((await sync.run({ connectionId: CONN, provider, load })).ok).toBe(
      false,
    );
  });

  it("stops a run when completing a conflict accept fails", async () => {
    const { transport, w } = world({
      conflictPolicy: { invoice: "remote_wins" },
    });

    const sync = createSync({ transport, tenant: "org-1" });

    const remote = remoteSystem({
      a: [
        new SyncProviderError("changed", {
          kind: "conflict",
          remote: { id: "R-9" },
        }),
      ],
    });

    await sync
      .request({
        connectionId: CONN,
        entity: "invoice",
        localId: "a",
        payloadHash: "1",
      })
      .orThrow();
    w.failComplete = true;

    expect(
      (await sync.run({ connectionId: CONN, provider: remote.provider, load }))
        .ok,
    ).toBe(false);
  });

  it("pulls a stream page by page and stores the cursor", async () => {
    const { transport, w } = world();
    const sync = createSync({ transport, tenant: "org-1" });
    const remote = remoteSystem();
    const applied: string[] = [];

    const summary = await sync
      .pull({
        connectionId: CONN,
        provider: remote.provider,
        stream: "invoices",
        apply: async (item) => {
          applied.push(item.remoteId);

          return item.remoteId.startsWith("P")
            ? { localId: `L-${item.remoteId}` }
            : undefined;
        },
      })
      .orThrow();

    expect(summary).toEqual({ pages: 2, items: 4, done: true });
    expect(applied).toEqual(["P-1", "Q-1", "P-2", "Q-2"]);
    expect(w.cursor).toBe(2);
    expect(w.maps.get("invoice/L-P-1")).toBe("P-1");
    expect(
      await sync.cursor({ connectionId: CONN, stream: "invoices" }).orThrow(),
    ).toBe(2);

    const capped = await sync
      .pull({
        connectionId: CONN,
        provider: remote.provider,
        stream: "s",
        apply: async () => undefined,
        maxPages: 1,
      })
      .orThrow();

    expect(capped.pages).toBe(1);
  });

  it("reports a refused pull on the connection", async () => {
    const { transport } = world();
    const sync = createSync({ transport, tenant: "org-1" });

    const provider: SyncProvider = {
      apiVersion: 1,
      name: "fake",
      push: async () => ({ remoteId: "x" }),
      pull: async () => {
        throw new SyncProviderError("expired", {
          kind: "unauthorized",
          retryAfterSeconds: 5,
        });
      },
    };

    const result = await sync.pull({
      connectionId: CONN,
      provider,
      stream: "s",
      apply: async () => undefined,
    });

    expect(result.ok).toBe(false);

    const odd: SyncProvider = {
      ...provider,
      pull: async () => {
        throw new SyncProviderError("c", { kind: "conflict" });
      },
    };

    expect(
      (
        await sync.pull({
          connectionId: CONN,
          provider: odd,
          stream: "s",
          apply: async () => undefined,
        })
      ).ok,
    ).toBe(false);

    const plain: SyncProvider = {
      ...provider,
      pull: () => Promise.reject("string"),
    };

    expect(
      (
        await sync.pull({
          connectionId: CONN,
          provider: plain,
          stream: "s",
          apply: async () => undefined,
        })
      ).ok,
    ).toBe(false);

    const none: SyncProvider = {
      apiVersion: 1,
      name: "fake",
      push: async () => ({ remoteId: "x" }),
    };

    expect(
      (
        await sync.pull({
          connectionId: CONN,
          provider: none,
          stream: "s",
          apply: async () => undefined,
        })
      ).ok,
    ).toBe(false);
  });

  it("drops a webhook delivery it has seen", async () => {
    const { transport } = world();
    const sync = createSync({ transport, tenant: "org-1" });
    const { provider } = remoteSystem();
    const input = { provider, headers: {}, body: "evt-1" };

    const first = await sync
      .handleWebhook({ connectionId: CONN, ...input })
      .orThrow();

    expect(first.duplicate).toBe(false);
    expect(first.event?.key).toBe("evt-1");

    const second = await sync
      .handleWebhook({ connectionId: CONN, ...input })
      .orThrow();

    expect(second).toEqual({ duplicate: true, event: null });
    expect(
      await sync
        .handleWebhook({ connectionId: CONN, provider, headers: {}, body: "" })
        .orThrow(),
    ).toEqual({ duplicate: false, event: null });
    expect(
      (
        await sync.handleWebhook({
          connectionId: CONN,
          provider,
          headers: { "x-sig": "bad" },
          body: "x",
        })
      ).ok,
    ).toBe(false);

    const refusing: SyncProvider = {
      ...provider,
      verifyWebhook: () => Promise.reject("nope"),
    };

    expect(
      (
        await sync.handleWebhook({
          connectionId: CONN,
          provider: refusing,
          headers: {},
          body: "x",
        })
      ).ok,
    ).toBe(false);
    expect(
      (
        await sync.handleWebhook({
          connectionId: CONN,
          provider: {
            apiVersion: 1,
            name: "n",
            push: async () => ({ remoteId: "x" }),
          },
          headers: {},
          body: "x",
        })
      ).ok,
    ).toBe(false);
  });

  it("links ids, reads due connections and reports connection errors", async () => {
    const { transport } = world();
    const sync = createSync({ transport, tenant: "org-1" });

    const linked = await sync
      .linkId({
        connectionId: CONN,
        entity: "invoice",
        localId: "i",
        remoteId: "R",
        remoteVersion: "2",
        contentHash: "h",
      })
      .orThrow();

    expect(linked.remoteId).toBe("R");
    expect(await sync.due({ limit: 5 }).orThrow()).toEqual([
      { connectionId: CONN, organizationId: "org-1", provider: "fake" },
    ]);
    expect(await sync.due().orThrow()).toHaveLength(1);
    expect(
      (
        await sync
          .reportError({
            connectionId: CONN,
            failure: { kind: "unauthorized", message: "x" },
          })
          .orThrow()
      ).id,
    ).toBe(CONN);
    expect(
      (
        await sync
          .reportError({
            connectionId: CONN,
            failure: { kind: "rate_limited", retryAfterSeconds: 4 },
          })
          .orThrow()
      ).id,
    ).toBe(CONN);
    expect(
      await sync
        .advanceCursor({ connectionId: CONN, stream: "s", cursor: { a: 1 } })
        .orThrow(),
    ).toBe(true);
    expect(
      await sync.recordWebhook({ connectionId: CONN, key: "k" }).orThrow(),
    ).toBe(true);
    expect(
      await sync
        .states({
          connectionId: CONN,
          status: "pending",
          entity: "invoice",
          limit: 5,
        })
        .orThrow(),
    ).toEqual([]);
  });
});
