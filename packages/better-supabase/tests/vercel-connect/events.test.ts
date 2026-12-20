import { describe, expect, it } from "vitest";

import type {
  ConnectEventDelivery,
  ConnectEventMcpModule,
  ConnectEventStatus,
  ConnectEventSubscription,
  ConnectEventSubscriptions,
  ConnectEventVerifier,
  ConnectMcpSubscription,
} from "../../src/vercel-connect/index.ts";

import { dbError } from "../../src/core/errors.ts";
import { AsyncResult } from "../../src/core/result.ts";
import {
  connectEventRoute,
  connectEvents,
  postgresConnectEventSubscriptions,
} from "../../src/vercel-connect/index.ts";

const subscription: ConnectEventSubscription = {
  id: "sub_1",
  tenantId: "org_1",
  connectorId: "scl_linear",
  userId: "user_1",
  name: "issue.created",
  status: "active",
};

const envelope = {
  version: 1,
  deliveryId: "dlv_1",
  subscriptionId: "sub_1",
  source: { type: "mcp", connectorId: "scl_linear" },
  context: { tenantId: "org_1" },
} as const;

const eventDelivery: ConnectEventDelivery = {
  ...envelope,
  event: {
    eventId: "evt_1",
    name: "issue.created",
    timestamp: "2026-11-21T10:00:00Z",
    data: { title: "Bug" },
    cursor: "c1",
  },
};

type Emitted = Parameters<
  Parameters<typeof connectEventRoute>[0]["outbox"]["emit"]
>[0];

function setup(
  over: {
    delivery?: ConnectEventDelivery;
    found?: ConnectEventSubscription | null;
    verify?: ConnectEventVerifier;
    emitFails?: boolean;
  } = {},
) {
  const emitted: Emitted[] = [];
  const statuses: [string, ConnectEventStatus, string | undefined][] = [];
  const outcomes: unknown[] = [];
  const keys = new Map<string, string>();

  const route = connectEventRoute({
    path: "/api/connect/events",
    verify:
      over.verify ?? (() => Promise.resolve(over.delivery ?? eventDelivery)),
    outbox: {
      emit: (input) => {
        emitted.push(input);

        if (over.emitFails === true) {
          return AsyncResult.err(dbError("network", "down"));
        }

        const key = input.key ?? "";
        const id = keys.get(key) ?? `out_${keys.size + 1}`;
        keys.set(key, id);

        return AsyncResult.ok(id);
      },
    },
    subscriptions: {
      get: () =>
        AsyncResult.ok(over.found === undefined ? subscription : over.found),
      setStatus: (id, status, reason) => {
        statuses.push([id, status, reason]);

        return AsyncResult.ok(true);
      },
    },
    onDelivery: (outcome) => {
      outcomes.push(outcome);
    },
  });

  const post = (): Promise<Response> =>
    route(
      new Request("https://app.test/api/connect/events", { method: "POST" }),
    );

  return { route, post, emitted, statuses, outcomes };
}

describe("connectEventRoute", () => {
  it("writes an event to the outbox under the tenant, keyed by the delivery", async () => {
    const { post, emitted, outcomes } = setup();
    const response = await post();

    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ status: "accepted", id: "out_1" });
    expect(emitted).toEqual([
      {
        type: "connect.issue.created",
        tenant: "org_1",
        subject: "user_1",
        key: "connect:dlv_1",
        source: "vercel-connect",
        payload: expect.objectContaining({
          eventId: "evt_1",
          data: { title: "Bug" },
          deliveryId: "dlv_1",
        }),
      },
    ]);
    expect(outcomes).toEqual([
      {
        deliveryId: "dlv_1",
        subscriptionId: "sub_1",
        status: "accepted",
        tenantId: "org_1",
        type: "connect.issue.created",
      },
    ]);
  });

  it("answers a redelivery with the first event's id", async () => {
    const { post } = setup();

    const first = await (await post()).json();
    const second = await (await post()).json();

    expect(second).toEqual(first);
  });

  it("acknowledges and drops a delivery for an unknown or stopped subscription", async () => {
    for (const found of [
      null,
      { ...subscription, status: "stopped" as const },
    ]) {
      const { post, emitted, outcomes } = setup({ found });
      const response = await post();

      expect(await response.json()).toEqual({ status: "ignored" });
      expect(emitted).toEqual([]);
      expect(outcomes).toHaveLength(1);
    }
  });

  it("answers 503 when the outbox write fails, so Connect retries", async () => {
    const { post } = setup({ emitFails: true });
    const response = await post();

    expect(response.status).toBe(503);
  });

  it("writes a gap as an event a consumer can resync on", async () => {
    const { post, emitted } = setup({
      delivery: {
        ...envelope,
        control: { type: "gap", cursor: "c9", truncated: true },
      },
    });

    expect((await post()).status).toBe(200);
    expect(emitted[0]).toMatchObject({
      type: "connect.gap",
      payload: { cursor: "c9", truncated: true },
    });
  });

  it("marks the subscription failed when Connect ends it", async () => {
    const { post, emitted, statuses } = setup({
      delivery: {
        ...envelope,
        control: {
          type: "terminated",
          error: { code: -32_000, message: "x".repeat(900) },
        },
      },
    });

    expect((await post()).status).toBe(200);
    expect(emitted[0]?.type).toBe("connect.terminated");
    expect(statuses).toEqual([["sub_1", "failed", "x".repeat(500)]]);
  });

  it("maps verification failures to 401, 503 and 500 without writing", async () => {
    const failing =
      (code: string): ConnectEventVerifier =>
      () =>
        Promise.reject(
          Object.assign(new Error("no"), {
            name: "McpEventVerificationError",
            code,
          }),
        );

    const cases: [ConnectEventVerifier, number][] = [
      [failing("invalid_delivery"), 401],
      [failing("verification_unavailable"), 503],
      [failing("configuration_error"), 500],
      [() => Promise.reject(new Error("anything")), 401],
    ];

    for (const [verify, status] of cases) {
      const { post, emitted } = setup({ verify });

      expect((await post()).status).toBe(status);
      expect(emitted).toEqual([]);
    }
  });

  it("rejects other methods and keeps an observer's error away from the response", async () => {
    const { route } = setup();

    expect(
      (await route(new Request("https://app.test/x", { method: "GET" })))
        .status,
    ).toBe(405);

    const throwing = connectEventRoute({
      path: "/p",
      verify: () => Promise.resolve(eventDelivery),
      outbox: { emit: () => AsyncResult.ok("out_1") },
      subscriptions: {
        get: () => AsyncResult.ok(subscription),
        setStatus: () => AsyncResult.ok(true),
      },
      onDelivery: () => {
        throw new Error("boom");
      },
    });

    expect(
      (await throwing(new Request("https://app.test/p", { method: "POST" })))
        .status,
    ).toBe(200);
  });
});

describe("postgresConnectEventSubscriptions", () => {
  function sqlFake(rows: Record<string, unknown>[]) {
    const calls: { text: string; params: unknown[] | undefined }[] = [];

    return {
      calls,
      sql: {
        queryRaw: (text: string, params?: unknown[]) => {
          calls.push({ text, params });

          return Promise.resolve(rows as never);
        },
      },
    };
  }

  it("reads a row into a subscription", async () => {
    const { sql, calls } = sqlFake([
      {
        id: "sub_1",
        tenant_id: "org_1",
        connector_id: "scl_linear",
        user_id: "user_1",
        name: "issue.created",
        status: "active",
        status_reason: null,
        expires_at: new Date(60_000),
        created_at: new Date(0),
      },
    ]);

    const result = await postgresConnectEventSubscriptions(sql).get("sub_1");

    expect(result.ok && result.data).toMatchObject({
      id: "sub_1",
      tenantId: "org_1",
      userId: "user_1",
      status: "active",
    });
    expect(calls[0]?.text).toContain('"public"."connect_event_subscriptions"');
  });

  it("returns null for a missing row and false for a missing update", async () => {
    const { sql } = sqlFake([]);
    const store = postgresConnectEventSubscriptions(sql);
    const found = await store.get("nope");
    const updated = await store.setStatus("nope", "stopped");

    expect(found.ok && found.data).toBeNull();
    expect(updated.ok && updated.data).toBe(false);
  });

  it("returns a network error when the query fails", async () => {
    const store = postgresConnectEventSubscriptions({
      queryRaw: () => Promise.reject(new Error("down")),
    });

    const result = await store.remove("sub_1");

    expect(!result.ok && result.error.kind).toBe("network");
  });

  it("saves, lists and removes subscriptions in the named table", async () => {
    const { sql, calls } = sqlFake([
      {
        id: "sub_2",
        tenant_id: "org_1",
        connector_id: "scl_linear",
        user_id: null,
        name: "issue.created",
        status: "paused",
        status_reason: "token revoked",
        expires_at: "2026-11-01T00:00:00Z",
        created_at: null,
      },
    ]);

    const store = postgresConnectEventSubscriptions(sql, {
      schema: "connect",
      table: "subs",
    });

    await store
      .save({
        id: "sub_1",
        tenantId: "org_1",
        connectorId: "scl_linear",
        name: "issue.created",
        status: "active",
        expiresAt: Temporal.Instant.from("2026-11-01T00:00:00Z"),
      })
      .orThrow();
    await store
      .save({
        id: "sub_1",
        tenantId: "org_1",
        connectorId: "scl_linear",
        userId: "user_1",
        name: "issue.created",
        status: "needs_auth",
        statusReason: "reauthorize",
      })
      .orThrow();

    const listed = await store
      .listByTenant("org_1", { status: "failed" })
      .orThrow();

    await store.listByTenant("org_1").orThrow();

    expect(await store.setStatus("sub_2", "stopped", "done").orThrow()).toBe(
      true,
    );
    expect(await store.remove("sub_2").orThrow()).toBe(true);

    expect(listed).toEqual([
      {
        id: "sub_2",
        tenantId: "org_1",
        connectorId: "scl_linear",
        name: "issue.created",
        status: "failed",
        statusReason: "token revoked",
        expiresAt: Temporal.Instant.from("2026-11-01T00:00:00Z"),
      },
    ]);
    expect(calls.every((call) => call.text.includes('"connect"."subs"'))).toBe(
      true,
    );
    expect(calls.map((call) => call.params)).toEqual([
      [
        "sub_1",
        "org_1",
        "scl_linear",
        null,
        "issue.created",
        "active",
        null,
        new Date("2026-11-01T00:00:00Z"),
      ],
      [
        "sub_1",
        "org_1",
        "scl_linear",
        "user_1",
        "issue.created",
        "needs_auth",
        "reauthorize",
        null,
      ],
      ["org_1", "failed"],
      ["org_1", null],
      ["sub_2", "stopped", "done"],
      ["sub_2"],
    ]);
  });

  it("keeps a database error the query raised", async () => {
    const store = postgresConnectEventSubscriptions({
      queryRaw: () => Promise.reject(dbError("conflict", "taken")),
    });

    const result = await store.get("sub_1");

    expect(!result.ok && result.error.kind).toBe("conflict");
  });

  it("refuses a table name that is not an identifier", () => {
    expect(() =>
      postgresConnectEventSubscriptions(sqlFake([]).sql, { table: 'x"; drop' }),
    ).toThrow(/identifier/);
  });
});

function memoryEventStore(
  initial: readonly ConnectEventSubscription[] = [],
  options: {
    failSaveIds?: ReadonlySet<string>;
    failStopIds?: ReadonlySet<string>;
  } = {},
): ConnectEventSubscriptions & { rows: Map<string, ConnectEventSubscription> } {
  const rows = new Map<string, ConnectEventSubscription>(
    initial.map((item) => [item.id, item]),
  );

  return {
    rows,
    get: (id) => AsyncResult.ok(rows.get(id) ?? null),
    save: (item) => {
      if (options.failSaveIds?.has(item.id) === true) {
        return AsyncResult.err(dbError("network", "store write failed"));
      }

      rows.set(item.id, item);

      return AsyncResult.ok(undefined);
    },
    setStatus: (id, status, reason) => {
      if (options.failStopIds?.has(id) === true) {
        return AsyncResult.err(dbError("network", "status write failed"));
      }

      const current = rows.get(id);

      if (current === undefined) {
        return AsyncResult.ok(false);
      }

      rows.set(id, {
        ...current,
        status,
        ...(reason === undefined ? {} : { statusReason: reason }),
      });

      return AsyncResult.ok(true);
    },
    listByTenant: (tenantId, filter) =>
      AsyncResult.ok(
        [...rows.values()].filter(
          (item) =>
            item.tenantId === tenantId &&
            (filter?.status === undefined || item.status === filter.status),
        ),
      ),
    remove: (id) => AsyncResult.ok(rows.delete(id)),
  };
}

function remoteSub(
  over: Partial<ConnectMcpSubscription> = {},
): ConnectMcpSubscription {
  return {
    id: "sub_1",
    connectorId: "scl_linear",
    projectId: "prj_1",
    environment: "production",
    subject: {
      type: "user",
      id: "user_1",
      issuer: "https://proj.supabase.co/auth/v1",
    },
    name: "issue.created",
    arguments: {},
    destination: { path: "/api/connect/events" },
    context: { tenantId: "org_1" },
    status: "active",
    expiresAt: "2026-12-31T00:00:00Z",
    createdAt: "2026-12-01T00:00:00Z",
    updatedAt: "2026-12-01T00:00:00Z",
    ...over,
  };
}

describe("connectEvents", () => {
  it("keeps discovery opt-in and lists event types when enabled", async () => {
    let discoverCalls = 0;

    const mcp: ConnectEventMcpModule = {
      experimental_discoverEvents: async () => {
        discoverCalls += 1;

        return { status: "supported" };
      },
      experimental_listEventTypes: async () => ({
        events: [
          {
            name: "issue.created",
            description: "New issue",
            delivery: ["webhook"],
            inputSchema: {},
            payloadSchema: {},
          },
        ],
        nextCursor: "c2",
      }),
      experimental_subscribe: async () => remoteSub(),
      experimental_listSubscriptions: async () => ({
        subscriptions: [],
        pagination: { next: null },
      }),
      experimental_unsubscribe: async () => remoteSub({ status: "stopped" }),
    };

    const disabled = connectEvents({
      subscriptions: memoryEventStore(),
      path: "/api/connect/events",
      loadMcp: async () => mcp,
    });

    const denied = await disabled.discover({
      tenantId: "org_1",
      connectorId: "scl_linear",
      userId: "user_1",
    });

    expect(denied).toMatchObject({
      ok: false,
      error: { kind: "forbidden", hint: "CONNECT_EVENTS_DISCOVERY_DISABLED" },
    });
    expect(discoverCalls).toBe(0);

    const enabled = connectEvents({
      subscriptions: memoryEventStore(),
      path: "/api/connect/events",
      supabaseUrl: "https://proj.supabase.co",
      discovery: true,
      loadMcp: async () => mcp,
    });

    const discovered = await enabled
      .discover({
        tenantId: "org_1",
        connectorId: "scl_linear",
        userId: "user_1",
      })
      .orThrow();

    expect(discovered).toEqual({
      status: "supported",
      events: [
        {
          name: "issue.created",
          description: "New issue",
          delivery: ["webhook"],
          inputSchema: {},
          payloadSchema: {},
        },
      ],
      nextCursor: "c2",
    });
    expect(discoverCalls).toBe(1);
  });

  it("subscribes, aligns subject issuer, lists, and rolls back on partial store failure", async () => {
    const subscribeCalls: unknown[] = [];
    const unsubscribeCalls: unknown[] = [];

    const mcp: ConnectEventMcpModule = {
      experimental_subscribe: async (connector, params) => {
        subscribeCalls.push({ connector, params });

        return remoteSub({ id: "sub_new", name: params.name });
      },
      experimental_listSubscriptions: async () => ({
        subscriptions: [],
        pagination: { next: null },
      }),
      experimental_unsubscribe: async (connector, params) => {
        unsubscribeCalls.push({ connector, params });

        return remoteSub({ id: params.id, status: "stopped" });
      },
    };

    const store = memoryEventStore();

    const events = connectEvents({
      subscriptions: store,
      path: "/api/connect/events",
      supabaseUrl: "https://proj.supabase.co/",
      loadMcp: async () => mcp,
    });

    const created = await events
      .subscribe({
        tenantId: "org_1",
        connectorId: "scl_linear",
        userId: "user_1",
        name: "issue.created",
        idempotencyKey: "idem_1",
        ttlMs: 3_600_000,
      })
      .orThrow();

    expect(created.id).toBe("sub_new");
    expect(subscribeCalls[0]).toMatchObject({
      connector: "scl_linear",
      params: {
        tokenParams: {
          subject: {
            type: "user",
            id: "user_1",
            issuer: "https://proj.supabase.co/auth/v1",
          },
        },
        destination: { path: "/api/connect/events" },
        context: { tenantId: "org_1" },
      },
    });

    const listed = await events
      .list({
        tenantId: "org_1",
        connectorId: "scl_linear",
        userId: "user_1",
        status: "active",
      })
      .orThrow();

    expect(listed.map((item) => item.id)).toEqual(["sub_new"]);

    // Partial failure: store save fails after upstream subscribe succeeds -> rollback!
    const failingStore = memoryEventStore([], {
      failSaveIds: new Set(["sub_new"]),
    });

    const failingEvents = connectEvents({
      subscriptions: failingStore,
      path: "/api/connect/events",
      supabaseUrl: "https://proj.supabase.co",
      loadMcp: async () => mcp,
    });

    const failed = await failingEvents.subscribe({
      tenantId: "org_1",
      connectorId: "scl_linear",
      userId: "user_1",
      name: "issue.created",
      idempotencyKey: "idem_2",
      ttlMs: null,
    });

    expect(failed).toMatchObject({
      ok: false,
      error: {
        kind: "network",
        hint: "CONNECT_EVENTS_STORE_FAILED_ROLLED_BACK",
      },
    });
    expect(unsubscribeCalls).toHaveLength(1);
  });

  it("reconciles paginated remote state against local store and reports partial failures", async () => {
    const store = memoryEventStore(
      [
        {
          id: "sub_drift",
          tenantId: "org_1",
          connectorId: "scl_linear",
          userId: "user_1",
          name: "issue.created",
          status: "active",
        },
        {
          id: "sub_gone",
          tenantId: "org_1",
          connectorId: "scl_linear",
          userId: "user_1",
          name: "issue.deleted",
          status: "active",
        },
        {
          id: "sub_stop_fail",
          tenantId: "org_1",
          connectorId: "scl_linear",
          userId: "user_1",
          name: "comment.created",
          status: "pending",
        },
      ],
      {
        failSaveIds: new Set(["sub_adopt_fail"]),
        failStopIds: new Set(["sub_stop_fail"]),
      },
    );

    const mcp: ConnectEventMcpModule = {
      experimental_subscribe: async () => remoteSub(),
      experimental_listSubscriptions: async (_connector, params) => {
        if (params.cursor === undefined) {
          return {
            subscriptions: [
              remoteSub({
                id: "sub_drift",
                status: "needs_auth",
                lastError: "token expired",
              }),
              remoteSub({ id: "sub_adopt" }),
              remoteSub({
                id: "sub_other_tenant",
                context: { tenantId: "org_2" },
              }),
            ],
            pagination: { next: "page_2" },
          };
        }

        return {
          subscriptions: [remoteSub({ id: "sub_adopt_fail" })],
          pagination: { next: null },
        };
      },
      experimental_unsubscribe: async () => remoteSub({ status: "stopped" }),
    };

    const events = connectEvents({
      subscriptions: store,
      path: "/api/connect/events",
      loadMcp: async () => mcp,
    });

    const summary = await events
      .reconcile({
        tenantId: "org_1",
        connectorId: "scl_linear",
        userId: "user_1",
      })
      .orThrow();

    expect(summary.adopted.map((item) => item.id)).toEqual(["sub_adopt"]);
    expect(summary.updated.map((item) => item.id)).toEqual(["sub_drift"]);
    expect(summary.stopped).toEqual(["sub_gone"]);
    expect(summary.failures.map((f) => [f.id, f.operation])).toEqual([
      ["sub_adopt_fail", "adopt"],
      ["sub_stop_fail", "stop"],
    ]);
    expect(store.rows.get("sub_drift")?.status).toBe("needs_auth");
    expect(store.rows.get("sub_gone")?.status).toBe("stopped");
    expect(store.rows.has("sub_other_tenant")).toBe(false);
  });

  it("unsubscribes with tenant isolation, recovers from upstream 404, and enforces generic authorization hooks", async () => {
    const store = memoryEventStore([
      {
        id: "sub_1",
        tenantId: "org_1",
        connectorId: "scl_linear",
        userId: "user_1",
        name: "issue.created",
        status: "active",
      },
      {
        id: "sub_other",
        tenantId: "org_2",
        connectorId: "scl_linear",
        userId: "user_2",
        name: "issue.created",
        status: "active",
      },
    ]);

    const mcp: ConnectEventMcpModule = {
      experimental_subscribe: async () => remoteSub(),
      experimental_listSubscriptions: async () => ({
        subscriptions: [],
        pagination: { next: null },
      }),
      experimental_unsubscribe: async () => {
        throw Object.assign(new Error("not found"), { status: 404 });
      },
    };

    const authorizedActions: string[] = [];

    const events = connectEvents({
      subscriptions: store,
      path: "/api/connect/events",
      loadMcp: async () => mcp,
      authorization: {
        authorize: (input) => {
          authorizedActions.push(input.action);

          if (input.userId === "blocked") {
            return false;
          }

          if (input.userId === "throws") {
            throw new Error("policy store offline");
          }

          return true;
        },
      },
    });

    // Cross-tenant unsubscribe is refused.
    const crossTenant = await events.unsubscribe({
      tenantId: "org_1",
      connectorId: "scl_linear",
      id: "sub_other",
      userId: "user_1",
    });

    expect(crossTenant).toMatchObject({
      ok: false,
      error: { kind: "forbidden", hint: "CONNECT_EVENTS_FORBIDDEN" },
    });

    // Upstream 404 still marks the local subscription stopped.
    const converged = await events
      .unsubscribe({
        tenantId: "org_1",
        connectorId: "scl_linear",
        id: "sub_1",
        userId: "user_1",
      })
      .orThrow();

    expect(converged?.status).toBe("stopped");
    expect(store.rows.get("sub_1")?.status).toBe("stopped");

    // Authorization returning false or throwing fails closed.
    const denied = await events.list({ tenantId: "org_1", userId: "blocked" });

    expect(denied).toMatchObject({
      ok: false,
      error: { kind: "forbidden", hint: "CONNECT_EVENTS_FORBIDDEN" },
    });

    const thrown = await events.list({ tenantId: "org_1", userId: "throws" });

    expect(thrown).toMatchObject({
      ok: false,
      error: { kind: "forbidden", hint: "CONNECT_EVENTS_FORBIDDEN" },
    });

    expect(authorizedActions).toEqual([
      "unsubscribe",
      "unsubscribe",
      "list",
      "list",
    ]);
  });

  it("handles missing peer, unsupported discovery, upstream errors, rollback failure, and store errors", async () => {
    const store = memoryEventStore([
      {
        id: "sub_local",
        tenantId: "org_1",
        connectorId: "scl_linear",
        userId: "user_1",
        name: "issue.created",
        status: "active",
      },
    ]);

    const missingPeer = connectEvents({
      subscriptions: store,
      path: "/api/connect/events",
      discovery: true,
      loadMcp: async () => null,
    });

    for (const result of [
      await missingPeer.discover({
        tenantId: "org_1",
        connectorId: "scl_linear",
      }),
      await missingPeer.subscribe({
        tenantId: "org_1",
        connectorId: "scl_linear",
        name: "issue.created",
        idempotencyKey: "k_missing",
        ttlMs: 60_000,
      }),
      await missingPeer.reconcile({
        tenantId: "org_1",
        connectorId: "scl_linear",
      }),
      await missingPeer.unsubscribe({
        tenantId: "org_1",
        connectorId: "scl_linear",
        id: "sub_local",
      }),
    ]) {
      expect(result).toMatchObject({
        ok: false,
        error: { hint: "CONNECT_EVENTS_MISSING_PEER" },
      });
    }

    // Discovery: missing experimental_discoverEvents, unsupported probe, listEventTypes: false, cursor + nextCursor, upstream throw
    const noDiscover = connectEvents({
      subscriptions: store,
      path: "/api/connect/events",
      discovery: true,
      loadMcp: async () => ({
        experimental_subscribe: async () => remoteSub(),
        experimental_listSubscriptions: async () => ({
          subscriptions: [],
          pagination: { next: null },
        }),
        experimental_unsubscribe: async () => remoteSub({ status: "stopped" }),
      }),
    });

    expect(
      await noDiscover.discover({
        tenantId: "org_1",
        connectorId: "scl_linear",
      }),
    ).toMatchObject({
      ok: false,
      error: { hint: "CONNECT_EVENTS_UNSUPPORTED" },
    });

    const partialMcp: ConnectEventMcpModule = {
      experimental_discoverEvents: async (_c, source) => {
        if (source.mcpUrl === "https://fail.test") {
          throw new Error("probe boom");
        }

        return {
          status:
            source.mcpUrl === "https://unsupported.test"
              ? "unsupported"
              : "supported",
        };
      },
      experimental_listEventTypes: async (_c, opts) => ({
        events: [
          {
            name: "issue.created",
            description: "Issue created",
            delivery: ["webhook"],
            inputSchema: {},
            payloadSchema: {},
          },
        ],
        ...(opts.cursor === "c1" ? { nextCursor: "c2" } : {}),
      }),
      experimental_subscribe: async () => {
        throw new Error("sub boom");
      },
      experimental_listSubscriptions: async (_c, opts) => {
        if (opts.limit === 99) {
          throw new Error("list boom");
        }

        return {
          subscriptions: [
            remoteSub(
              opts.cursor === "p2"
                ? { id: "sub_p2", subject: { type: "app" } }
                : {
                    id: "sub_local",
                    subject: { type: "user", id: "user_1" },
                    expiresAt: null,
                  },
            ),
          ],
          pagination: { next: opts.cursor === undefined ? "p2" : null },
        };
      },
      experimental_unsubscribe: async (_c, opts) => {
        if (opts.id === "sub_err") {
          throw new Error("unsub boom");
        }

        return remoteSub({
          id: opts.id,
          status: "stopped",
          stopReason: "done",
        });
      },
    };

    const partialDiscover = connectEvents({
      subscriptions: store,
      path: "/api/connect/events",
      discovery: true,
      supabaseUrl: "https://proj.supabase.co",
      loadMcp: async () => partialMcp,
    });

    expect(
      await partialDiscover
        .discover({
          tenantId: "org_1",
          connectorId: "scl_linear",
          mcpUrl: "https://unsupported.test",
          scopes: ["read"],
          installationId: "inst_1",
        })
        .orThrow(),
    ).toEqual({ status: "unsupported", events: [] });

    expect(
      await partialDiscover
        .discover({
          tenantId: "org_1",
          connectorId: "scl_linear",
          listEventTypes: false,
        })
        .orThrow(),
    ).toEqual({ status: "supported", events: [] });

    expect(
      await partialDiscover
        .discover({
          tenantId: "org_1",
          connectorId: "scl_linear",
          cursor: "c1",
          userId: "user_1",
        })
        .orThrow(),
    ).toEqual({
      status: "supported",
      events: [
        {
          name: "issue.created",
          description: "Issue created",
          delivery: ["webhook"],
          inputSchema: {},
          payloadSchema: {},
        },
      ],
      nextCursor: "c2",
    });

    expect(
      await partialDiscover.discover({
        tenantId: "org_1",
        connectorId: "scl_linear",
        mcpUrl: "https://fail.test",
      }),
    ).toMatchObject({ ok: false, error: { kind: "network" } });

    expect(
      await partialDiscover.subscribe({
        tenantId: "org_1",
        connectorId: "scl_linear",
        name: "issue.created",
        mcpUrl: "https://mcp.test",
        idempotencyKey: "k_fail",
        ttlMs: 60_000,
      }),
    ).toMatchObject({ ok: false, error: { kind: "network" } });

    expect(
      await partialDiscover.reconcile({
        tenantId: "org_1",
        connectorId: "scl_linear",
        limit: 99,
      }),
    ).toMatchObject({ ok: false, error: { kind: "network" } });

    const paged = await partialDiscover
      .reconcile({ tenantId: "org_1", connectorId: "scl_linear", limit: 10 })
      .orThrow();

    expect(paged.unchanged).toEqual(["sub_local"]);
    expect(paged.adopted.map((item) => item.id)).toEqual(["sub_p2"]);

    // List filters by connectorId, userId, and status
    const filtered = await partialDiscover
      .list({
        tenantId: "org_1",
        connectorId: "scl_linear",
        userId: "user_1",
        status: "active",
      })
      .orThrow();

    expect(filtered.map((item) => item.id)).toEqual(["sub_local"]);

    // Unsubscribe non-404 error, remote success with remove: true and remove: false
    expect(
      await partialDiscover.unsubscribe({
        tenantId: "org_1",
        connectorId: "scl_linear",
        id: "sub_err",
      }),
    ).toMatchObject({ ok: false, error: { kind: "network" } });

    const stopped = await partialDiscover
      .unsubscribe({
        tenantId: "org_1",
        connectorId: "scl_linear",
        id: "sub_local",
      })
      .orThrow();

    expect(stopped?.status).toBe("stopped");

    const removed = await partialDiscover
      .unsubscribe({
        tenantId: "org_1",
        connectorId: "scl_linear",
        id: "sub_p2",
        remove: true,
      })
      .orThrow();

    expect(removed?.id).toBe("sub_p2");
    expect(store.rows.has("sub_p2")).toBe(false);

    // Subscribe rollback failure when both save and experimental_unsubscribe fail
    const failingStore: ConnectEventSubscriptions = {
      get: () => AsyncResult.err(dbError("network", "get failed")),
      listByTenant: () => AsyncResult.err(dbError("network", "list failed")),
      save: () => AsyncResult.err(dbError("network", "save failed")),
      setStatus: () => AsyncResult.err(dbError("network", "status failed")),
      remove: () => AsyncResult.err(dbError("network", "remove failed")),
    };

    const broken = connectEvents({
      subscriptions: failingStore,
      path: "/api/connect/events",
      loadMcp: async () => ({
        experimental_subscribe: async () => remoteSub({ id: "sub_broken" }),
        experimental_listSubscriptions: async () => ({
          subscriptions: [],
          pagination: { next: null },
        }),
        experimental_unsubscribe: async () => {
          throw new Error("rollback failed");
        },
      }),
    });

    expect(
      await broken.subscribe({
        tenantId: "org_1",
        connectorId: "scl_linear",
        name: "issue.created",
        idempotencyKey: "k_broken",
        ttlMs: 60_000,
      }),
    ).toMatchObject({
      ok: false,
      error: { hint: "CONNECT_EVENTS_STORE_FAILED_ROLLBACK_INCOMPLETE" },
    });
    expect(await broken.list({ tenantId: "org_1" })).toMatchObject({
      ok: false,
      error: { message: "list failed" },
    });
    expect(
      await broken.reconcile({ tenantId: "org_1", connectorId: "scl_linear" }),
    ).toMatchObject({ ok: false, error: { message: "list failed" } });
    expect(
      await broken.unsubscribe({
        tenantId: "org_1",
        connectorId: "scl_linear",
        id: "sub_1",
      }),
    ).toMatchObject({ ok: false, error: { message: "get failed" } });
  });
});
