import * as connectMcp from "@vercel/connect/mcp";
import { afterEach, describe, expect, it, vi } from "vitest";

import type {
  ConnectEventStatus,
  ConnectEventSubscription,
  ConnectEventSubscriptions,
  ConnectMcpSubscription,
} from "../../src/vercel-connect/index.ts";

import { dbError } from "../../src/core/errors.ts";
import { AsyncResult } from "../../src/core/result.ts";
import { connectEvents } from "../../src/vercel-connect/index.ts";

function memoryStore(options: { failSave?: boolean } = {}) {
  const rows = new Map<string, ConnectEventSubscription>();

  const store: ConnectEventSubscriptions = {
    get: (id) => AsyncResult.ok(rows.get(id) ?? null),
    listByTenant: (tenantId, filter) =>
      AsyncResult.ok(
        [...rows.values()].filter(
          (row) =>
            row.tenantId === tenantId &&
            (filter?.status === undefined || row.status === filter.status),
        ),
      ),
    save: (sub) => {
      if (options.failSave === true) {
        return AsyncResult.err(dbError("network", "store unavailable"));
      }

      rows.set(sub.id, sub);

      return AsyncResult.ok(undefined);
    },
    setStatus: (id, status: ConnectEventStatus, reason?: string) => {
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
    remove: (id) => {
      const existed = rows.delete(id);

      return AsyncResult.ok(existed);
    },
  };

  return { rows, store };
}

describe("connectEvents contract against real @vercel/connect/mcp", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it("drives discover, subscribe, reconcile, rollback and unsubscribe through real @vercel/connect/mcp", async () => {
    const calls: {
      method: string;
      url: string;
      body?: Record<string, unknown>;
    }[] = [];

    const remoteSubs = new Map<string, ConnectMcpSubscription>();
    let seq = 0;

    vi.stubGlobal(
      "fetch",
      (input: string | URL | Request, init?: RequestInit) => {
        const url =
          typeof input === "string"
            ? input
            : input instanceof URL
              ? input.toString()
              : input.url;

        const method = init?.method ?? "GET";

        const body =
          typeof init?.body === "string" && init.body !== ""
            ? (JSON.parse(init.body) as Record<string, unknown>)
            : undefined;

        calls.push({ method, url, ...(body === undefined ? {} : { body }) });

        const parsedUrl = new URL(url);

        if (parsedUrl.pathname.endsWith("/events/discover")) {
          return Promise.resolve(Response.json({ status: "supported" }));
        }

        if (parsedUrl.pathname === "/v1/connect/mcp-events/event-types") {
          return Promise.resolve(
            Response.json({
              events: [
                {
                  name: "issue.created",
                  delivery: ["webhook"],
                  inputSchema: { type: "object" },
                  payloadSchema: { type: "object" },
                },
              ],
            }),
          );
        }

        if (parsedUrl.pathname.endsWith("/subscriptions")) {
          seq += 1;
          const id = `sub_${String(seq)}`;

          const tokenParams = body?.["tokenParams"] as {
            subject: ConnectMcpSubscription["subject"];
          };

          const created: ConnectMcpSubscription = {
            id,
            connectorId: "scl_linear",
            projectId: "prj_1",
            environment: "production",
            subject: tokenParams.subject,
            name: String(body?.["name"] ?? ""),
            arguments: (body?.["arguments"] ?? {}) as Record<string, unknown>,
            destination: body?.["destination"] as { path: string },
            context: (body?.["context"] ?? {}) as Record<string, unknown>,
            status: "active",
            expiresAt: null,
            createdAt: "2026-12-20T12:00:00.000Z",
            updatedAt: "2026-12-20T12:00:00.000Z",
          };

          remoteSubs.set(id, created);

          return Promise.resolve(Response.json(created));
        }

        if (parsedUrl.pathname.endsWith("/subscriptions/actions/list")) {
          return Promise.resolve(
            Response.json({
              subscriptions: [...remoteSubs.values()],
              pagination: { next: null },
            }),
          );
        }

        if (parsedUrl.pathname.endsWith("/subscriptions/actions/unsubscribe")) {
          const id = String(body?.["id"] ?? "");
          const found = remoteSubs.get(id);

          if (found === undefined) {
            return Promise.resolve(
              Response.json(
                {
                  error: {
                    code: "subscription_not_found",
                    message: "Not found",
                  },
                },
                { status: 404 },
              ),
            );
          }

          const stopped: ConnectMcpSubscription = {
            ...found,
            status: "stopped",
            stopReason: "Stopped by caller",
          };

          remoteSubs.delete(id);

          return Promise.resolve(Response.json(stopped));
        }

        return Promise.resolve(
          Response.json({ error: "unexpected" }, { status: 404 }),
        );
      },
    );

    const { rows, store } = memoryStore();

    const events = connectEvents({
      subscriptions: store,
      path: "/api/connect/events",
      supabaseUrl: "https://proj.supabase.co",
      discovery: true,
      requestOptions: { vercelToken: "vcp_test_token" },
      loadMcp: () => Promise.resolve(connectMcp),
    });

    // 1. Real discoverEvents + listEventTypes send issuer derived from supabaseUrl
    const discovered = await events
      .discover({
        tenantId: "org_1",
        connectorId: "scl_linear",
        userId: "user_42",
      })
      .orThrow();

    expect(discovered.status).toBe("supported");
    expect(discovered.events.map((e) => e.name)).toEqual(["issue.created"]);

    const discoverCall = calls.find((c) => c.url.includes("/events/discover"));

    expect(discoverCall?.body).toMatchObject({
      tokenParams: {
        subject: {
          type: "user",
          id: "user_42",
          issuer: "https://proj.supabase.co/auth/v1",
        },
      },
      source: { type: "mcp" },
    });

    // 2. Real @vercel/connect/mcp rejects too-short ttlMs (< 120_000) -> invalid_request
    const invalidTtl = await events.subscribe({
      tenantId: "org_1",
      connectorId: "scl_linear",
      userId: "user_42",
      name: "issue.created",
      idempotencyKey: "idk_bad_ttl",
      ttlMs: 1000,
    });

    expect(invalidTtl.ok).toBe(false);
    expect(invalidTtl.error?.kind).toBe("invalid_request");

    // 3. Real subscribe creates upstream watch and persists locally
    const sub = await events
      .subscribe({
        tenantId: "org_1",
        connectorId: "scl_linear",
        userId: "user_42",
        name: "issue.created",
        idempotencyKey: "idk_1",
        ttlMs: null,
      })
      .orThrow();

    expect(sub.id).toBe("sub_1");
    expect(rows.get("sub_1")?.status).toBe("active");

    // 4. Reconcile adopts an upstream subscription created outside this store
    remoteSubs.set("sub_remote", {
      id: "sub_remote",
      connectorId: "scl_linear",
      projectId: "prj_1",
      environment: "production",
      subject: {
        type: "user",
        id: "user_42",
        issuer: "https://proj.supabase.co/auth/v1",
      },
      name: "issue.updated",
      arguments: {},
      destination: { path: "/api/connect/events" },
      context: { tenantId: "org_1" },
      status: "active",
      expiresAt: null,
      createdAt: "2026-12-20T12:00:00.000Z",
      updatedAt: "2026-12-20T12:00:00.000Z",
    });

    const reconciled = await events
      .reconcile({
        tenantId: "org_1",
        connectorId: "scl_linear",
        userId: "user_42",
      })
      .orThrow();

    expect(reconciled.adopted.map((s) => s.id)).toEqual(["sub_remote"]);
    expect(reconciled.unchanged).toEqual(["sub_1"]);

    // 5. Real unsubscribe sends expectedSubject with derived issuer and marks stopped
    const stopped = await events
      .unsubscribe({
        tenantId: "org_1",
        connectorId: "scl_linear",
        id: "sub_1",
      })
      .orThrow();

    expect(stopped?.status).toBe("stopped");
    expect(rows.get("sub_1")?.status).toBe("stopped");

    const unsubCall = calls.find((c) =>
      c.url.includes("/subscriptions/actions/unsubscribe"),
    );

    expect(unsubCall?.body).toMatchObject({
      id: "sub_1",
      expectedSubject: {
        type: "user",
        id: "user_42",
        issuer: "https://proj.supabase.co/auth/v1",
      },
    });

    // 6. Store save failure rolls back via real experimental_unsubscribe
    const failingStore = memoryStore({ failSave: true }).store;

    const rollbackEvents = connectEvents({
      subscriptions: failingStore,
      path: "/api/connect/events",
      supabaseUrl: "https://proj.supabase.co",
      requestOptions: { vercelToken: "vcp_test_token" },
      loadMcp: () => Promise.resolve(connectMcp),
    });

    const failed = await rollbackEvents.subscribe({
      tenantId: "org_1",
      connectorId: "scl_linear",
      userId: "user_42",
      name: "issue.created",
      idempotencyKey: "idk_rollback",
      ttlMs: 300_000,
    });

    expect(failed.ok).toBe(false);
    expect(failed.error?.hint).toBe("CONNECT_EVENTS_STORE_FAILED_ROLLED_BACK");
    expect(remoteSubs.has("sub_2")).toBe(false);
  });
});
