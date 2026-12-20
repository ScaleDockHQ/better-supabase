import * as v from "valibot";
import { describe, expect, it } from "vitest";

import type {
  AuthorizationOutcome,
  AuthorizationRequest,
} from "../../src/core/authorizer.ts";
import type { Executor } from "../../src/core/executor.ts";
import type { Result } from "../../src/core/result.ts";

import { defineAuthorizer, requestMemo } from "../../src/core/authorizer.ts";
import { createSupabase } from "../../src/core/define.ts";
import { dbError } from "../../src/core/errors.ts";
import { err, ok } from "../../src/core/result.ts";
import { defineListQuery } from "../../src/list/index.ts";
import { defineAction } from "../../src/server/resource-execute.ts";
import { defineResource } from "../../src/server/resource.ts";
import { planResource } from "../../src/spec/resource.ts";
import { schema } from "../fixtures/generated-camel.ts";

const betterSupabase = createSupabase(schema);

function fakeDb() {
  const queries: Parameters<Executor["execute"]>[0][] = [];

  const executor: Executor = {
    name: "fake",
    execute: (query) => {
      queries.push(query);

      return Promise.resolve(
        ok({ rows: [{ id: "c1", name: "Acme" }], count: 1 }),
      );
    },
  };

  return { db: betterSupabase.connect(executor), queries };
}

const request = (path: string, init: RequestInit = {}) =>
  new Request(`https://api.test${path}`, init);

const json = (method: string, body: unknown): RequestInit => ({
  method,
  headers: { "content-type": "application/json" },
  body: JSON.stringify(body),
});

describe("defineResource", () => {
  it("serves CRUD with the status codes createOpenApi documents", async () => {
    const { db, queries } = fakeDb();

    const customers = defineResource(betterSupabase, "customers", {
      select: ["id", "name"],
      pagination: "offset",
    });

    expect(customers.keyParam).toBe("id");

    const list = await customers.handle(
      request("/customers?size=5"),
      db,
      undefined,
    );

    expect(list.status).toBe(200);
    expect(await list.json()).toMatchObject({
      items: [{ id: "c1" }],
      page: { number: 1, size: 5, total: 1 },
    });

    const created = await customers.handle(
      request(
        "/customers",
        json("POST", { name: "Acme", organizationId: "o1" }),
      ),
      db,
      undefined,
    );

    expect(created.status).toBe(201);

    expect(
      (await customers.handle(request("/customers/c1"), db, "c1")).status,
    ).toBe(200);
    expect(
      (
        await customers.handle(
          request("/customers/c1", json("PATCH", { name: "B" })),
          db,
          "c1",
        )
      ).status,
    ).toBe(200);
    expect(
      (
        await customers.handle(
          request("/customers/c1", { method: "DELETE" }),
          db,
          "c1",
        )
      ).status,
    ).toBe(204);
    expect(queries.map((query) => query.kind)).toEqual([
      "select",
      "insert",
      "select",
      "update",
      "delete",
    ]);
  });

  it("answers a create with Location and a get with a strong ETag", async () => {
    const { db } = fakeDb();
    const customers = defineResource(betterSupabase, "customers");

    const created = await customers.handle(
      request(
        "/customers/",
        json("POST", { name: "Acme", organizationId: "o1" }),
      ),
      db,
      undefined,
    );

    expect(created.status).toBe(201);
    expect(created.headers.get("location")).toBe("/customers/c1");

    const read = await customers.handle(request("/customers/c1"), db, "c1");
    const etag = read.headers.get("etag");

    expect(etag).toMatch(/^"[\w-]+"$/);

    const again = await customers.handle(
      request("/customers/c1", { headers: { "if-none-match": `W/${etag}` } }),
      db,
      "c1",
    );

    expect(again.status).toBe(304);
    expect(again.headers.get("etag")).toBe(etag);

    const updated = await customers.handle(
      request("/customers/c1", {
        ...json("PATCH", { name: "B" }),
        headers: { "content-type": "application/json", "if-match": etag! },
      }),
      db,
      "c1",
    );

    expect(updated.status).toBe(200);
    expect(updated.headers.get("etag")).toBe(etag);
  });

  it("refuses a write whose If-Match no longer matches with 412", async () => {
    const { db, queries } = fakeDb();
    const customers = defineResource(betterSupabase, "customers");

    const stale = await customers.handle(
      request("/customers/c1", {
        method: "DELETE",
        headers: { "if-match": '"old"' },
      }),
      db,
      "c1",
    );

    expect(stale.status).toBe(412);
    expect(stale.headers.get("content-type")).toBe("application/problem+json");
    expect(queries.map((query) => query.kind)).toEqual(["select"]);

    const any = await customers.handle(
      request("/customers/c1", {
        method: "DELETE",
        headers: { "if-match": "*" },
      }),
      db,
      "c1",
    );

    expect(any.status).toBe(204);
  });

  it("answers 413 for a body over maxBodyBytes and problem 404 and 405 bodies", async () => {
    const { db, queries } = fakeDb();

    const customers = defineResource(betterSupabase, "customers", {
      maxBodyBytes: 16,
    });

    const large = await customers.handle(
      request("/customers", json("POST", { name: "A".repeat(32) })),
      db,
      undefined,
    );

    expect(large.status).toBe(413);
    expect(await large.json()).toMatchObject({
      status: 413,
      title: "Content Too Large",
      code: "REQUEST_BODY_TOO_LARGE",
    });
    expect(queries).toEqual([]);

    const missing = await customers.serve(
      request("/customers/a/b/c"),
      db,
      "a/b/c",
    );

    expect(missing.status).toBe(404);
    expect(missing.headers.get("content-type")).toBe(
      "application/problem+json",
    );

    const wrong = await customers.handle(
      request("/customers", { method: "PUT" }),
      db,
      undefined,
    );

    expect(wrong.status).toBe(405);
    expect(wrong.headers.get("allow")).toBe("GET, POST");
    expect(await wrong.json()).toMatchObject({ title: "Method Not Allowed" });
  });

  it("rejects bad bodies, paging and methods", async () => {
    const { db, queries } = fakeDb();

    const customers = defineResource(betterSupabase, "customers", {
      operations: ["list", "get", "create"],
      input: {
        create: v.object({
          name: v.pipe(v.string(), v.minLength(2)),
          organizationId: v.string(),
        }),
      },
    });

    const invalid = await customers.handle(
      request("/customers", json("POST", { name: "x", organizationId: "o1" })),
      db,
      undefined,
    );

    expect(invalid.status).toBe(422);
    expect(await invalid.json()).toMatchObject({
      kind: "validation",
      issues: [{ path: ["name"] }],
    });

    const notJson = await customers.handle(
      request("/customers", { method: "POST", body: "[1]" }),
      db,
      undefined,
    );

    expect(notJson.status).toBe(400);
    expect(await notJson.json()).toMatchObject({
      kind: "invalid_input",
      detail: "The request body must be a JSON object",
    });
    expect(
      (await customers.handle(request("/customers?size=999"), db, undefined))
        .status,
    ).toBe(422);

    const deleting = await customers.handle(
      request("/customers/c1", { method: "DELETE" }),
      db,
      "c1",
    );

    expect(deleting.status).toBe(405);
    expect(deleting.headers.get("allow")).toBe("GET");
    expect(queries).toEqual([]);
  });

  it("refuses cross-site form posts that ride on the session cookie", async () => {
    const { db, queries } = fakeDb();
    const customers = defineResource(betterSupabase, "customers");

    const post = (headers: Record<string, string>) =>
      customers.handle(
        request("/customers", {
          method: "POST",
          headers,
          body: JSON.stringify({ name: "Acme", organizationId: "o1" }),
        }),
        db,
        undefined,
      );

    const forged = await post({
      origin: "https://evil.test",
      "content-type": "text/plain",
      cookie: "sb-session=x",
    });

    expect(forged.status).toBe(403);
    expect(await forged.json()).toMatchObject({ code: "CROSS_SITE_REQUEST" });
    expect(queries).toHaveLength(0);

    for (const headers of [
      { origin: "https://evil.test", "content-type": "application/json" },
      { origin: "https://evil.test", authorization: "Bearer t" },
      { origin: "https://api.test", "content-type": "text/plain" },
      { "content-type": "text/plain" },
    ]) {
      expect((await post(headers)).status).toBe(201);
    }
  });

  it("runs a list definition for GET collection requests", async () => {
    const { db, queries } = fakeDb();

    const list = defineListQuery(betterSupabase, "customers", {
      search: ["name"],
      sorts: { name: { name: "asc" } },
      defaultSort: "name",
      pageSize: 10,
    });

    const customers = defineResource(betterSupabase, "customers", { list });

    const response = await customers.handle(
      request("/customers?q=acme&sort=name"),
      db,
      undefined,
    );

    expect(response.status).toBe(200);
    expect(queries[0]).toMatchObject({ kind: "select", limit: 11 });
    expect(
      (await customers.handle(request("/customers?sort=nope"), db, undefined))
        .status,
    ).toBe(422);
    expect(() =>
      defineResource(betterSupabase, "tags" as never, { list }),
    ).toThrow('not "tags"');
  });

  it("pages the default list by cursor unless told otherwise", async () => {
    const { db, queries } = fakeDb();

    const customers = defineResource(betterSupabase, "customers", {
      maxPageSize: 5,
    });

    expect(customers.pagination).toBe("cursor");

    const first = await customers.execute(db, "list", {
      query: new URLSearchParams("size=1"),
    });

    expect(first.ok && first.data).toMatchObject({
      items: [{ id: "c1" }],
      hasMore: false,
      nextCursor: null,
    });
    expect(queries[0]).toMatchObject({ kind: "select", limit: 2 });
    expect((queries[0] as { count?: unknown }).count).toBeUndefined();

    const rejected = await customers.execute(db, "list", {
      query: { page: 2, after: 3, size: 9 },
    });

    expect(!rejected.ok && rejected.error).toMatchObject({
      kind: "validation",
      issues: [
        { path: ["size"] },
        { message: "This list pages with `after`", path: ["page"] },
        { message: "Must be text", path: ["after"] },
      ],
    });

    const offset = defineResource(betterSupabase, "customers", {
      pagination: "offset",
    });

    expect(offset.pagination).toBe("offset");

    const mixed = await offset.execute(db, "list", {
      query: { after: "x", page: 0 },
    });

    expect(!mixed.ok && mixed.error).toMatchObject({
      issues: [
        { message: "This list pages with `page`", path: ["after"] },
        { message: "Must be a positive integer", path: ["page"] },
      ],
    });

    const list = defineListQuery(betterSupabase, "customers", {
      sorts: { name: { name: "asc" } },
      defaultSort: "name",
    });

    expect(
      defineResource(betterSupabase, "customers", { list }).pagination,
    ).toBe("cursor");
  });

  it("pages a table without a primary key by offset", () => {
    const customers = betterSupabase.meta.tables["customers"]!;

    const plan = planResource(
      {
        ...betterSupabase.meta,
        tables: { log: { ...customers, primaryKey: [] } },
      },
      "log",
    );

    expect(plan.pagination).toBe("offset");
    expect(plan.keyParam).toBeUndefined();
  });
});

const grantAll = defineAuthorizer({
  name: "test",
  key: (ref: string) => ref,
  evaluate: () => ({ outcome: "granted" as const }),
});

function authorizerOf(
  decide: (request: AuthorizationRequest) => AuthorizationOutcome,
) {
  const requests: AuthorizationRequest[] = [];

  const authorizer = defineAuthorizer({
    name: "test",
    key: (ref: string) => ref,
    evaluate: (request) => {
      requests.push(request);

      return decide(request);
    },
  });

  return { authorizer, requests };
}

const USER_ACTOR = { kind: "user", id: "u1", role: "authenticated" } as const;

function userDb(
  actor: { kind: "user" | "service"; id: string; role: string } = USER_ACTOR,
) {
  const queries: Parameters<Executor["execute"]>[0][] = [];

  const executor: Executor = {
    name: "fake",
    execute: (query) => {
      queries.push(query);

      return Promise.resolve(
        ok({
          rows: [
            { id: "c1", name: "Acme", organizationId: "o1" },
            { id: "c2", name: "Beta", organizationId: "o2" },
          ],
          count: 2,
        }),
      );
    },
  };

  const db = betterSupabase.connect(executor, {
    actor,
    tenant: "o1",
    claims: { scope: "read write" },
  });

  return { db, queries };
}

describe("defineResource actions", () => {
  it("routes collection, item and action paths through serve()", async () => {
    const { db } = fakeDb();
    const seen: unknown[] = [];

    const customers = defineResource(betterSupabase, "customers", {
      actions: {
        send: defineAction({
          method: "POST",
          path: "/{id}/send",
          input: v.object({ subject: v.string() }),
          status: 202,
          handler: (ctx, { id, data }) => {
            seen.push([ctx.table, id, data.subject, ctx.request?.method]);

            return ok({ queued: true });
          },
        }),
        export: {
          method: "GET",
          path: "/export",
          query: v.object({ format: v.picklist(["csv", "json"]) }),
          handler: (_ctx, { query }) => ({ query }),
        },
        ping: { method: "POST", path: "/ping", handler: () => undefined },
      },
    });

    expect(customers.plan.actions.map((action) => action.name)).toEqual([
      "send",
      "export",
      "ping",
    ]);

    const sent = await customers.serve(
      request("/customers/c1/send", json("POST", { subject: "Hi" })),
      db,
      "c1/send",
    );

    expect(sent.status).toBe(202);
    expect(await sent.json()).toEqual({ queued: true });
    expect(seen).toEqual([["customers", "c1", "Hi", "POST"]]);

    const exported = await customers.serve(
      request("/customers/export?format=csv"),
      db,
      ["export"],
    );

    expect(await exported.json()).toEqual({ query: { format: "csv" } });
    expect(
      (
        await customers.serve(
          request("/customers/export?format=x"),
          db,
          "export",
        )
      ).status,
    ).toBe(422);
    expect(
      (
        await customers.serve(
          request("/customers/ping", { method: "POST" }),
          db,
          "/ping/",
        )
      ).status,
    ).toBe(204);

    const wrong = await customers.serve(
      request("/customers/c1/send"),
      db,
      "c1/send",
    );

    expect(wrong.status).toBe(405);
    expect(wrong.headers.get("allow")).toBe("POST");

    const invalid = await customers.serve(
      request("/customers/c1/send", json("POST", { subject: 1 })),
      db,
      "c1/send",
    );

    expect(invalid.status).toBe(422);
    expect(
      (await customers.serve(request("/customers/a/b/c"), db, "a/b/c")).status,
    ).toBe(404);
    expect((await customers.serve(request("/customers"), db, "")).status).toBe(
      200,
    );
    expect(
      (await customers.serve(request("/customers/c1"), db, "c1")).status,
    ).toBe(200);
    expect(
      (await customers.serve(request("/customers/%E0"), db, "%E0")).status,
    ).toBe(400);
    // handle() keeps its old routing: "export" is an id there.
    expect(
      (await customers.handle(request("/customers/export"), db, "export"))
        .status,
    ).toBe(200);
  });

  it("turns a throwing handler into an unexpected error", async () => {
    const { db } = fakeDb();

    const customers = defineResource(betterSupabase, "customers", {
      actions: {
        boom: {
          method: "POST",
          path: "/boom",
          handler: () => {
            throw new Error("secret detail");
          },
        },
        refuse: {
          method: "POST",
          path: "/refuse",
          handler: () => err(dbError("conflict", "Already sent")),
        },
      },
    });

    const boom = await customers.action(db, "boom");

    expect(!boom.ok && boom.error).toMatchObject({
      kind: "unexpected",
      message: "The boom action failed",
    });

    const refused = await customers.action(db, "refuse");

    expect(!refused.ok && refused.error.kind).toBe("conflict");

    const missing = await customers.action(db, "nope");

    expect(!missing.ok && missing.error.kind).toBe("not_found");
  });
});

describe("defineResource hooks", () => {
  it("runs before and after hooks around the repository", async () => {
    const { db, queries } = fakeDb();
    const calls: string[] = [];

    const customers = defineResource(betterSupabase, "customers", {
      hooks: {
        authorize: (_ctx, operation) => {
          calls.push(`authorize:${operation}`);

          return ok(undefined);
        },
        beforeCreate: (_ctx, data) => ok({ ...data, name: data.name.trim() }),
        beforeUpdate: (_ctx, data) => ok({ ...data, name: "Changed" }),
        beforeDelete: () => {
          calls.push("beforeDelete");

          return ok(undefined);
        },
        afterGet: (_ctx, row) => ok({ id: row.id, extra: true }),
        afterList: (_ctx, page) => ok({ count: page.items.length }),
        afterCreate: (_ctx, row) => ok({ created: row.id }),
        afterUpdate: (_ctx, row) => ok({ updated: row.id }),
      },
    });

    const created = await customers.execute(db, "create", {
      data: { name: "  Acme ", organizationId: "o1" },
    });

    expect(created).toMatchObject({ ok: true, data: { created: "c1" } });
    expect(queries[0]).toMatchObject({ kind: "insert" });
    expect(JSON.stringify(queries[0])).toContain('"Acme"');
    expect(await customers.execute(db, "get", { id: "c1" })).toMatchObject({
      data: { id: "c1", extra: true },
    });
    expect(await customers.execute(db, "list", {})).toMatchObject({
      data: { count: 1 },
    });
    expect(
      await customers.execute(db, "update", { id: "c1", data: { name: "x" } }),
    ).toMatchObject({ data: { updated: "c1" } });
    expect(JSON.stringify(queries.at(-1))).toContain('"Changed"');
    expect((await customers.execute(db, "delete", { id: "c1" })).ok).toBe(true);
    expect(calls).toEqual([
      "authorize:create",
      "authorize:get",
      "authorize:list",
      "authorize:update",
      "authorize:delete",
      "beforeDelete",
    ]);
  });

  it("stops on an error Result and maps throws and plain values to unexpected", async () => {
    const { db, queries } = fakeDb();

    const denied = defineResource(betterSupabase, "customers", {
      hooks: { authorize: () => err(dbError("forbidden", "Not yours")) },
    });

    const response = await denied.handle(request("/customers"), db, undefined);

    expect(response.status).toBe(403);
    expect(queries).toHaveLength(0);

    const throwing = defineResource(betterSupabase, "customers", {
      hooks: {
        beforeCreate: () => {
          throw new Error("secret");
        },
      },
    });

    const thrown = await throwing.execute(db, "create", {
      data: { name: "A", organizationId: "o1" },
    });

    expect(!thrown.ok && thrown.error).toMatchObject({
      kind: "unexpected",
      message: "The beforeCreate hook failed",
    });

    const plain = defineResource(betterSupabase, "customers", {
      // @ts-expect-error hooks return a Result
      hooks: { afterGet: () => ({ id: "c1" }) },
    });

    const value = await plain.execute(db, "get", { id: "c1" });

    expect(!value.ok && value.error.message).toBe(
      "The afterGet hook must return a Result",
    );
    expect(queries.map((query) => query.kind)).toEqual(["select"]);
  });
});

describe("defineResource permissions", () => {
  it("tells the authorizer a caller's write is enforced by RLS, an admin write isn't", async () => {
    const { authorizer, requests } = authorizerOf(() => ({
      outcome: "granted",
    }));

    const customers = defineResource(
      betterSupabase,
      "customers",
      {
        permissions: {
          create: "customers.create",
          update: "customers.update",
          delete: "customers.delete",
          get: "customers.read",
        },
      },
      authorizer,
    );

    const caller = userDb().db;

    const admin = userDb({
      kind: "service",
      id: "service",
      role: "service_role",
    }).db;

    for (const db of [caller, admin]) {
      await customers.execute(db, "create", {
        data: { name: "N", organizationId: "o1" },
      });
      await customers.execute(db, "update", { id: "c1", data: { name: "B" } });
      await customers.execute(db, "delete", { id: "c1" });
      await customers.execute(db, "get", { id: "c1" });
    }

    expect(
      requests.map(({ context }) => [context.operation, context.enforcement]),
    ).toEqual([
      ["create", "rls"],
      ["update", "rls"],
      ["delete", "rls"],
      ["get", undefined],
      ["create", undefined],
      ["update", undefined],
      ["delete", undefined],
      ["get", undefined],
    ]);
  });

  it("checks the permission with the fetched row before update", async () => {
    const { db, queries } = userDb();

    const { authorizer, requests } = authorizerOf((request) =>
      request.resource.properties?.["organizationId"] === "o1"
        ? { outcome: "granted" }
        : { outcome: "denied", reason: "Wrong organization" },
    );

    const customers = defineResource(
      betterSupabase,
      "customers",
      { permissions: { update: "customers.update", get: "customers.read" } },
      authorizer,
    );

    expect(customers.plan.permissions).toEqual({
      update: "customers.update",
      get: "customers.read",
    });

    const updated = await customers.execute(db, "update", {
      id: "c1",
      data: { name: "B" },
    });

    expect(updated.ok).toBe(true);
    expect(queries.map((query) => query.kind)).toEqual(["select", "update"]);
    expect(requests[0]).toEqual({
      subject: {
        type: "user",
        id: "u1",
        properties: { role: "authenticated", claims: { scope: "read write" } },
      },
      action: "customers.update",
      resource: {
        type: "customers",
        id: "c1",
        properties: { id: "c1", name: "Acme", organizationId: "o1" },
        source: "loaded",
        change: {
          current: { id: "c1", name: "Acme", organizationId: "o1" },
          next: { name: "B" },
        },
      },
      context: {
        tenant: "o1",
        scopes: ["read", "write"],
        intent: "write",
        operation: "update",
        enforcement: "rls",
      },
    });
    expect(
      (
        await customers.execute(db, "create", {
          data: { name: "N", organizationId: "o1" },
        })
      ).ok,
    ).toBe(true);
    expect(requests).toHaveLength(1);
  });

  it("denies before the repository writes and fails closed", async () => {
    const { db, queries } = userDb();

    const { authorizer } = authorizerOf(() => ({
      outcome: "denied",
      reason: "No",
    }));

    const customers = defineResource(
      betterSupabase,
      "customers",
      {
        permissions: { delete: "customers.delete", create: "customers.create" },
      },
      authorizer,
    );

    const deleted = await customers.handle(
      request("/customers/c1", { method: "DELETE" }),
      db,
      "c1",
    );

    expect(deleted.status).toBe(403);
    expect(await deleted.json()).toMatchObject({
      code: "PERMISSION_DENIED",
      permission: "customers.delete",
    });

    const created = await customers.execute(db, "create", {
      data: { name: "N", organizationId: "o1" },
    });

    expect(!created.ok && created.error.code).toBe("PERMISSION_DENIED");
    expect(queries.map((query) => query.kind)).toEqual(["select"]);

    const throwing = defineResource(
      betterSupabase,
      "customers",
      { permissions: { create: "customers.create" } },
      defineAuthorizer({
        name: "broken",
        key: (ref: string) => ref,
        evaluate: () => {
          throw new Error("down");
        },
      }),
    );

    const failed = await throwing.execute(db, "create", {
      data: { name: "N", organizationId: "o1" },
    });

    expect(!failed.ok && failed.error.kind).toBe("forbidden");

    const unset = defineResource(betterSupabase, "customers", {
      permissions: { create: "customers.create" },
    });

    const missing = await unset.execute(db, "create", {
      data: { name: "N", organizationId: "o1" },
    });

    expect(!missing.ok && missing.error.code).toBe("PERMISSION_DENIED");
  });

  it("answers 403 APPROVAL_REQUIRED with the approval id", async () => {
    const { db, queries } = userDb();

    const { authorizer } = authorizerOf(() => ({
      outcome: "approval-required",
      approval: { id: "apr_1" },
    }));

    const customers = defineResource(
      betterSupabase,
      "customers",
      {
        actions: {
          refund: {
            method: "POST",
            path: "/{id}/refund",
            permission: "customers.refund",
            handler: () => ok({ refunded: true }),
          },
        },
      },
      authorizer,
    );

    const response = await customers.serve(
      request("/customers/c1/refund", { method: "POST" }),
      db,
      "c1/refund",
    );

    expect(response.status).toBe(403);
    expect(await response.json()).toMatchObject({
      code: "APPROVAL_REQUIRED",
      permission: "customers.refund",
      approval: { id: "apr_1" },
    });
    expect(queries.map((query) => query.kind)).toEqual(["select"]);
  });

  it("passes an action's enforcement to the authorizer", async () => {
    const { db } = userDb();

    const { authorizer, requests } = authorizerOf(() => ({
      outcome: "granted",
    }));

    const customers = defineResource(
      betterSupabase,
      "customers",
      {
        actions: {
          refund: {
            method: "POST",
            path: "/{id}/refund",
            permission: "customers.refund",
            enforcement: "definer",
            handler: () => ok({ refunded: true }),
          },
          archive: {
            method: "POST",
            path: "/{id}/archive",
            permission: "customers.archive",
            handler: () => ok({ archived: true }),
          },
        },
      },
      authorizer,
    );

    await customers.serve(
      request("/customers/c1/refund", { method: "POST" }),
      db,
      "c1/refund",
    );
    await customers.serve(
      request("/customers/c1/archive", { method: "POST" }),
      db,
      "c1/archive",
    );

    expect(requests.map(({ context }) => context.enforcement)).toEqual([
      "definer",
      undefined,
    ]);
  });

  it("filters list rows with one batch and keeps the request order", async () => {
    const { db } = userDb();
    const batches: AuthorizationRequest[][] = [];

    const authorizer = defineAuthorizer({
      name: "batch",
      key: (ref: string) => ref,
      evaluate: () => ({ outcome: "denied" as const }),
      evaluations: (requests) => {
        batches.push([...requests]);

        return Promise.resolve(
          requests.map((request) =>
            request.resource.id === "c2"
              ? { outcome: "granted" as const }
              : { outcome: "denied" as const },
          ),
        );
      },
    });

    const customers = defineResource(
      betterSupabase,
      "customers",
      { permissions: { list: "customers.read" } },
      authorizer,
    );

    const listed = await customers.execute(db, "list", {});

    expect(listed.ok && listed.data).toMatchObject({ items: [{ id: "c2" }] });
    expect(batches).toHaveLength(1);
    expect(batches[0]!.map((request) => request.resource.id)).toEqual([
      "c1",
      "c2",
    ]);

    const unset = defineResource(betterSupabase, "customers", {
      permissions: { list: "customers.read" },
    });

    const refused = await unset.execute(db, "list", {});

    expect(!refused.ok && refused.error.kind).toBe("forbidden");
  });

  it("asks forOperation for permissions: true and types refs from the authorizer", () => {
    const typed = defineAuthorizer<"read" | "write">({
      name: "typed",
      key: (ref) => ref,
      forOperation: (_table, operation) =>
        operation === "list" || operation === "get" ? "read" : "write",
      evaluate: () => ({ outcome: "granted" }),
    });

    const all = defineResource(
      betterSupabase,
      "customers",
      { permissions: true },
      typed,
    );

    expect(all.plan.permissions).toMatchObject({
      list: "read",
      delete: "write",
    });

    defineResource(
      betterSupabase,
      "customers",
      // @ts-expect-error "admin" is not a permission of this authorizer
      { permissions: { list: "admin" } },
      typed,
    );

    expect(() =>
      defineResource(
        betterSupabase,
        "customers",
        { permissions: true },
        grantAll,
      ),
    ).toThrow("forOperation");
  });
});

describe("defineResource request fields", () => {
  it("names the operation, intent, source and change of each call", async () => {
    const { db } = userDb();

    const { authorizer, requests } = authorizerOf(() => ({
      outcome: "granted",
    }));

    const customers = defineResource(
      betterSupabase,
      "customers",
      {
        permissions: {
          list: "customers.list",
          get: "customers.read",
          create: "customers.create",
          delete: "customers.delete",
        },
      },
      authorizer,
    );

    await customers.execute(db, "get", { id: "c1" });
    await customers.execute(db, "create", {
      data: { name: "N", organizationId: "o1" },
    });
    await customers.execute(db, "delete", { id: "c1" });
    await customers.execute(db, "list", {});

    const summary = requests.map(({ context, resource }) => ({
      operation: context.operation,
      intent: context.intent,
      source: resource.source,
      change: resource.change,
    }));

    expect(summary.slice(0, 4)).toEqual([
      { operation: "get", intent: "read", source: "loaded", change: undefined },
      {
        operation: "create",
        intent: "write",
        source: "input",
        change: { next: { name: "N", organizationId: "o1" } },
      },
      {
        operation: "delete",
        intent: "write",
        source: "loaded",
        change: undefined,
      },
      {
        operation: "list",
        intent: "read",
        source: "loaded",
        change: undefined,
      },
    ]);
  });

  it("passes the context's request id, memo and sessionKey to the authorizer", async () => {
    const memo = requestMemo();
    const runtimes: unknown[] = [];
    const requests: AuthorizationRequest[] = [];

    const authorizer = defineAuthorizer({
      name: "test",
      key: (ref: string) => ref,
      evaluate: (request, runtime) => {
        requests.push(request);
        runtimes.push(runtime);

        return { outcome: "granted" };
      },
    });

    const db = betterSupabase.connect(userDb().db.$executor, {
      actor: { kind: "user", id: "u1", role: "authenticated" },
      tenant: "o1",
      requestId: "req_1",
      approval: "apr_1",
      memo,
      sessionKey: "u1:sess-1:2",
    });

    const customers = defineResource(
      betterSupabase,
      "customers",
      { permissions: { get: "customers.read" } },
      authorizer,
    );

    await customers.execute(db, "get", { id: "c1" });

    expect(requests[0]?.context).toMatchObject({
      requestId: "req_1",
      approval: "apr_1",
    });
    expect(runtimes[0]).toEqual({ memo, sessionKey: "u1:sess-1:2" });
  });
});

describe("defineResource verbs", () => {
  it("serves POST /<verb> next to the item routes", async () => {
    const { db, queries } = fakeDb();
    const customers = defineResource(betterSupabase, "customers");

    const count = await customers.serve(
      request("/customers/count", json("POST", {})),
      db,
      "/count",
    );

    expect(count.status).toBe(200);
    expect(await count.json()).toBe(1);
    expect(queries.at(-1)).toMatchObject({ kind: "select" });

    const invalid = await customers.serve(
      request("/customers/page", json("POST", [1])),
      db,
      "/page",
    );

    expect(invalid.status).toBe(400);

    const upserted = await customers.verb(db, "upsert", {
      data: { id: "c1", name: "Acme", organizationId: "o1" },
    });

    expect(upserted).toMatchObject({ ok: true });
  });

  it("drops upsert when write hooks shape the row", () => {
    const customers = defineResource(betterSupabase, "customers", {
      hooks: { beforeCreate: (_ctx, data) => ok(data) },
    });

    expect(customers.plan.verbs).toEqual(["page", "count", "aggregate"]);
    expect(
      planResource(betterSupabase.meta, "customers", {
        operations: ["list", "get"],
      }).verbs,
    ).toEqual(["page", "count", "aggregate"]);
    expect(
      planResource(betterSupabase.meta, "customers", { verbs: false }).verbs,
    ).toEqual([]);
  });
});

const dbDown = err(dbError("unexpected", "db down"));

/** A db whose `customers` repository answers each method from `answers`. */
function stubDb(answers: Record<string, Result<unknown>> = {}) {
  const calls: [string, unknown[]][] = [];

  const defaults: Record<string, Result<unknown>> = {
    get: ok({ id: "c1", name: "Acme" }),
    page: ok({ items: [{ id: "c1" }, { id: "c2" }] }),
    create: ok({ id: "c1" }),
    update: ok({ id: "c1" }),
    delete: ok(undefined),
    upsert: ok([{ id: "c1" }]),
    count: ok(2),
    aggregate: ok({ count: 2 }),
  };

  const repository = Object.fromEntries(
    Object.entries({ ...defaults, ...answers }).map(([name, answer]) => [
      name,
      (...args: unknown[]) => {
        calls.push([name, args]);

        return Promise.resolve(answer);
      },
    ]),
  );

  return { db: { customers: repository }, calls };
}

const customersMeta = betterSupabase.meta.tables["customers"]!;

/**
 * The customers table without a primary key. `meta` is a getter on the
 * instance, so the copy shadows it with its own property.
 */
const keyless: typeof betterSupabase = Object.create(betterSupabase, {
  meta: {
    value: {
      ...betterSupabase.meta,
      tables: {
        ...betterSupabase.meta.tables,
        customers: { ...customersMeta, primaryKey: [] },
      },
    },
  },
});

const refuseAll = () => err(dbError("forbidden", "Not yours"));

describe("defineResource errors", () => {
  it("throws for a db without the table's repository", async () => {
    const customers = defineResource(betterSupabase, "customers");

    await expect(customers.execute({}, "list")).rejects.toThrow(
      'The db has no "customers" repository',
    );
    await expect(customers.verb({}, "count")).rejects.toThrow(
      'The db has no "customers" repository',
    );
  });

  it("refuses operations and verbs it does not serve", async () => {
    const { db, calls } = stubDb();

    const customers = defineResource(betterSupabase, "customers", {
      operations: ["list"],
      verbs: ["count"],
    });

    const deleted = await customers.execute(db, "delete", { id: "c1" });

    expect(!deleted.ok && deleted.error).toMatchObject({
      kind: "forbidden",
      message: "delete is not enabled for customers",
    });

    const paged = await customers.verb(db, "page", { data: {} });

    expect(!paged.ok && paged.error).toMatchObject({
      kind: "forbidden",
      message: "page is not enabled for customers",
    });
    expect(calls).toEqual([]);
  });

  it("answers invalid_request for item operations on a keyless table", async () => {
    const { db, calls } = stubDb();

    const { authorizer, requests } = authorizerOf(() => ({
      outcome: "granted",
    }));

    const customers = defineResource(
      keyless,
      "customers",
      { permissions: { list: "customers.read" } },
      authorizer,
    );

    expect(customers.keyParam).toBeUndefined();

    for (const operation of ["get", "update", "delete"] as const) {
      const result = await customers.execute(db, operation, {
        id: "c1",
        data: { name: "B" },
      });

      expect(!result.ok && result.error).toMatchObject({
        kind: "invalid_request",
        message: "customers has no single-column key",
      });
    }

    const listed = await customers.execute(db, "list", {});

    expect(listed.ok && listed.data).toEqual({
      items: [{ id: "c1" }, { id: "c2" }],
    });
    expect(requests.map(({ resource }) => resource.id)).toEqual([
      undefined,
      undefined,
    ]);
    expect(calls.map(([name]) => name)).toEqual(["page"]);
  });

  it("routes verbs and actions on a keyless table", async () => {
    const { db } = stubDb();

    const customers = defineResource(keyless, "customers", {
      actions: {
        ping: {
          method: "POST",
          path: "/ping",
          handler: (_ctx, { id }) => ({ id: id ?? "none" }),
        },
      },
    });

    const getCount = await customers.serve(
      request("/customers/count"),
      db,
      "count",
    );

    expect(getCount.status).toBe(405);
    expect(getCount.headers.get("allow")).toBe("POST");

    const postCount = await customers.serve(
      request("/customers/count", json("POST", {})),
      db,
      "count",
    );

    expect(await postCount.json()).toBe(2);

    const ping = await customers.serve(
      request("/customers/ping", { method: "POST" }),
      db,
      "ping",
    );

    expect(await ping.json()).toEqual({ id: "none" });
  });

  it("passes repository failures through before the permission check", async () => {
    const { db, calls } = stubDb({ get: dbDown });

    const { authorizer, requests } = authorizerOf(() => ({
      outcome: "granted",
    }));

    const customers = defineResource(
      betterSupabase,
      "customers",
      {
        permissions: {
          get: "customers.read",
          update: "customers.update",
          delete: "customers.delete",
        },
        actions: {
          send: {
            method: "POST",
            path: "/{id}/send",
            permission: "customers.send",
            handler: () => ok({ sent: true }),
          },
        },
      },
      authorizer,
    );

    const results = [
      await customers.execute(db, "get", { id: "c1" }),
      await customers.execute(db, "update", { id: "c1", data: { name: "B" } }),
      await customers.execute(db, "delete", { id: "c1" }),
      await customers.action(db, "send", { id: "c1" }),
    ];

    for (const result of results) {
      expect(!result.ok && result.error.message).toBe("db down");
    }

    expect(requests).toEqual([]);
    expect(calls.map(([name]) => name)).toEqual(["get", "get", "get", "get"]);
  });

  it("stops at the authorize hook for every operation, verb and action", async () => {
    const { db, calls } = stubDb();
    const seen: string[] = [];

    const customers = defineResource(betterSupabase, "customers", {
      hooks: {
        authorize: (_ctx, operation) => {
          seen.push(operation);

          return refuseAll();
        },
      },
      actions: {
        send: {
          method: "POST",
          path: "/{id}/send",
          handler: () => ok({ sent: true }),
        },
      },
    });

    const results = [
      await customers.execute(db, "get", { id: "c1" }),
      await customers.execute(db, "create", {
        data: { name: "N", organizationId: "o1" },
      }),
      await customers.execute(db, "update", { id: "c1", data: { name: "B" } }),
      await customers.execute(db, "delete", { id: "c1" }),
      await customers.verb(db, "upsert", { data: { id: "c1", name: "N" } }),
      await customers.verb(db, "count", { data: {} }),
      await customers.action(db, "send", { id: "c1" }),
    ];

    for (const result of results) {
      expect(!result.ok && result.error).toMatchObject({
        kind: "forbidden",
        message: "Not yours",
      });
    }

    expect(seen).toEqual([
      "get",
      "create",
      "update",
      "delete",
      "upsert",
      "count",
      "send",
    ]);
    expect(calls.map(([name]) => name)).toEqual(["get"]);
  });

  it("denies a get, update, upsert and verb with their permissions", async () => {
    const { db, calls } = stubDb();

    const { authorizer, requests } = authorizerOf(() => ({
      outcome: "denied",
      reason: "No",
    }));

    const customers = defineResource(
      betterSupabase,
      "customers",
      {
        permissions: {
          get: "customers.read",
          update: "customers.update",
          upsert: "customers.upsert",
          count: "customers.count",
        },
      },
      authorizer,
    );

    const results = [
      await customers.execute(db, "get", { id: "c1" }),
      await customers.execute(db, "update", { id: "c1", data: { name: "B" } }),
      await customers.verb(db, "upsert", { data: { id: "c1", name: "N" } }),
      await customers.verb(db, "count", { data: {} }),
    ];

    expect(results.map((result) => !result.ok && result.error.code)).toEqual([
      "PERMISSION_DENIED",
      "PERMISSION_DENIED",
      "PERMISSION_DENIED",
      "PERMISSION_DENIED",
    ]);
    expect(requests.map(({ action }) => action)).toEqual([
      "customers.read",
      "customers.update",
      "customers.upsert",
      "customers.count",
    ]);
    expect(requests[2]?.resource).toMatchObject({
      source: "input",
      change: { next: { id: "c1", name: "N" } },
    });
    expect(requests[3]?.resource).toEqual({ type: "customers" });
    expect(calls.map(([name]) => name)).toEqual(["get", "get"]);
  });

  it("rejects create and update bodies that are not objects or fail the schema", async () => {
    const { db, calls } = stubDb();

    const customers = defineResource(betterSupabase, "customers", {
      input: { update: v.object({ name: v.pipe(v.string(), v.minLength(2)) }) },
    });

    const created = await customers.execute(db, "create", { data: "x" });

    expect(!created.ok && created.error.kind).toBe("invalid_input");

    const listBody = await customers.execute(db, "update", {
      id: "c1",
      data: [{ name: "Bo" }],
    });

    expect(!listBody.ok && listBody.error.kind).toBe("invalid_input");

    const short = await customers.execute(db, "update", {
      id: "c1",
      data: { name: "B" },
    });

    expect(!short.ok && short.error).toMatchObject({
      kind: "validation",
      issues: [{ path: ["name"] }],
    });

    const valid = await customers.execute(db, "update", {
      id: "c1",
      data: { name: "Bo", extra: true },
    });

    expect(valid.ok).toBe(true);
    expect(calls).toEqual([["update", ["c1", { name: "Bo" }, {}]]]);
  });

  it("describes a change without a record body or row", async () => {
    const { db } = stubDb({ get: ok(null) });

    const { authorizer, requests } = authorizerOf(() => ({
      outcome: "granted",
    }));

    const asLabel = v.pipe(
      v.object({ name: v.string() }),
      v.transform((value) => value.name),
    );

    const customers = defineResource(
      betterSupabase,
      "customers",
      {
        // @ts-expect-error the schemas answer a label, not a row
        input: { create: asLabel, update: asLabel },
        permissions: { create: "customers.create", update: "customers.update" },
      },
      authorizer,
    );

    expect(
      await customers.execute(db, "create", { data: { name: "N" } }),
    ).toMatchObject({ ok: true });

    const seen: unknown[] = [];

    const hooked = defineResource(
      betterSupabase,
      "customers",
      {
        permissions: { update: "customers.update" },
        hooks: {
          authorize: (_ctx, _operation, target) => {
            seen.push(target);

            return ok(undefined);
          },
        },
      },
      authorizer,
    );

    expect(
      await customers.execute(db, "update", { id: "c1", data: { name: "B" } }),
    ).toMatchObject({ ok: true });
    expect(
      await hooked.execute(db, "update", { id: "c1", data: { name: "B" } }),
    ).toMatchObject({ ok: true });
    expect(requests.map(({ resource }) => resource.change)).toEqual([
      undefined,
      undefined,
      { next: { name: "B" } },
    ]);
    expect(seen).toEqual([{ id: "c1", data: { name: "B" }, row: null }]);
  });

  it("stops on a failing beforeUpdate or beforeDelete hook", async () => {
    const { db, calls } = stubDb();

    const customers = defineResource(betterSupabase, "customers", {
      hooks: {
        beforeUpdate: () => err(dbError("conflict", "Locked")),
        beforeDelete: () => err(dbError("conflict", "Locked")),
      },
    });

    for (const result of [
      await customers.execute(db, "update", { id: "c1", data: { name: "B" } }),
      await customers.execute(db, "delete", { id: "c1" }),
    ]) {
      expect(!result.ok && result.error).toMatchObject({
        kind: "conflict",
        message: "Locked",
      });
    }

    expect(calls).toEqual([]);
  });

  it("checks each upserted row and keeps an array an array", async () => {
    const { db, calls } = stubDb();

    const { authorizer, requests } = authorizerOf(() => ({
      outcome: "granted",
    }));

    const customers = defineResource(
      betterSupabase,
      "customers",
      {
        input: {
          create: v.object({
            id: v.string(),
            name: v.string(),
            organizationId: v.string(),
          }),
        },
        permissions: { upsert: "customers.upsert" },
      },
      authorizer,
    );

    const notObject = await customers.verb(db, "upsert", {
      data: [{ id: "c1", name: "A", organizationId: "o1" }, "x"],
    });

    expect(!notObject.ok && notObject.error.kind).toBe("invalid_input");

    const invalid = await customers.verb(db, "upsert", {
      data: [{ id: "c1" }],
    });

    expect(!invalid.ok && invalid.error.kind).toBe("validation");

    const rows = [
      { id: "c1", name: "A", organizationId: "o1", extra: 1 },
      { id: "c2", name: "B", organizationId: "o1" },
    ];

    expect(await customers.verb(db, "upsert", { data: rows })).toEqual(
      ok([{ id: "c1" }]),
    );
    expect(calls).toEqual([
      [
        "upsert",
        [
          [
            { id: "c1", name: "A", organizationId: "o1" },
            { id: "c2", name: "B", organizationId: "o1" },
          ],
          {},
        ],
      ],
    ]);
    expect(requests[0]?.resource).toEqual({ type: "customers" });
  });

  it("runs the page and aggregate verbs and defaults missing arguments", async () => {
    const { db, calls } = stubDb();

    const customers = defineResource(betterSupabase, "customers", {
      select: ["id", "name"],
    });

    expect(await customers.verb(db, "page", { data: { limit: 5 } })).toEqual(
      ok({ items: [{ id: "c1" }, { id: "c2" }] }),
    );
    expect(
      await customers.verb(db, "aggregate", { data: { count: true } }),
    ).toEqual(ok({ count: 2 }));
    expect(await customers.verb(db, "count")).toEqual(ok(2));
    expect(calls).toEqual([
      ["page", [{ limit: 5, select: ["id", "name"] }]],
      ["aggregate", [{ count: true }]],
      ["count", [{}]],
    ]);
  });

  it("keeps a list result that is not a page and parses a missing query", async () => {
    const { db } = stubDb({ page: ok([{ id: "c1" }]) });

    const customers = defineResource(
      betterSupabase,
      "customers",
      { permissions: { list: "customers.read" } },
      grantAll,
    );

    expect(await customers.execute(db, "list", {})).toEqual(ok([{ id: "c1" }]));

    const fake = fakeDb();

    const listed = defineResource(betterSupabase, "customers", {
      list: defineListQuery(betterSupabase, "customers", {
        sorts: { name: { name: "asc" } },
        defaultSort: "name",
      }),
    });

    const result = await listed.execute(fake.db, "list");

    expect(result.ok && result.data).toMatchObject({ items: [{ id: "c1" }] });
  });

  it("refuses an action whose key is missing", async () => {
    const { db, calls } = stubDb();

    const customers = defineResource(betterSupabase, "customers", {
      actions: {
        send: {
          method: "POST",
          path: "/{id}/send",
          handler: () => ok({ sent: true }),
        },
      },
    });

    const result = await customers.action(db, "send", {});

    expect(!result.ok && result.error).toMatchObject({
      kind: "invalid_input",
      message: "undefined is not a valid customers key",
    });
    expect(calls).toEqual([]);
  });
});

describe("defineResource HTTP edge cases", () => {
  it("answers HEAD on a GET action and 400 for bodies that are not JSON", async () => {
    const { db } = stubDb();

    const customers = defineResource(betterSupabase, "customers", {
      actions: {
        export: {
          method: "GET",
          path: "/export",
          handler: () => ({ rows: 1 }),
        },
        send: {
          method: "POST",
          path: "/{id}/send",
          handler: () => ok({ sent: true }),
        },
      },
    });

    const head = await customers.serve(
      request("/customers/export", { method: "HEAD" }),
      db,
      "export",
    );

    expect(head.status).toBe(200);

    const badJson = {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: "{",
    };

    for (const [path, subpath] of [
      ["/customers/c1/send", "c1/send"],
      ["/customers/count", "count"],
    ] as const) {
      const response = await customers.serve(
        request(path, badJson),
        db,
        subpath,
      );

      expect(response.status).toBe(400);
      expect(await response.json()).toMatchObject({
        detail: "The request body must be JSON",
      });
    }

    const patched = await customers.handle(
      request("/customers/c1", { ...badJson, method: "PATCH" }),
      db,
      "c1",
    );

    expect(patched.status).toBe(400);
  });

  it("answers a missing row without an ETag and refuses its If-Match", async () => {
    const { db, calls } = stubDb({
      get: err(dbError("not_found", "No such customer")),
    });

    const customers = defineResource(betterSupabase, "customers");

    const read = await customers.handle(request("/customers/c1"), db, "c1");

    expect(read.status).toBe(404);
    expect(read.headers.get("etag")).toBeNull();

    const patched = await customers.handle(
      request("/customers/c1", {
        ...json("PATCH", { name: "B" }),
        headers: { "content-type": "application/json", "if-match": '"x"' },
      }),
      db,
      "c1",
    );

    expect(patched.status).toBe(404);
    expect(calls.map(([name]) => name)).toEqual(["get", "get"]);
  });

  it("refuses a stale If-Match on PATCH with 412", async () => {
    const { db, calls } = stubDb();
    const customers = defineResource(betterSupabase, "customers");

    const patched = await customers.handle(
      request("/customers/c1", {
        ...json("PATCH", { name: "B" }),
        headers: { "content-type": "application/json", "if-match": '"old"' },
      }),
      db,
      "c1",
    );

    expect(patched.status).toBe(412);
    expect(await patched.json()).toMatchObject({
      detail: "The record changed since the entity tag was read.",
      instance: "/customers/c1",
    });
    expect(calls.map(([name]) => name)).toEqual(["get"]);
  });

  it("checks If-Match without a get operation by the wildcard only", async () => {
    const { db, calls } = stubDb();

    const customers = defineResource(betterSupabase, "customers", {
      operations: ["update", "delete"],
    });

    const tagged = await customers.handle(
      request("/customers/c1", {
        method: "DELETE",
        headers: { "if-match": '"x"' },
      }),
      db,
      "c1",
    );

    expect(tagged.status).toBe(412);
    expect(await tagged.json()).toMatchObject({
      detail: "The record has no entity tag.",
    });

    const any = await customers.handle(
      request("/customers/c1", {
        method: "DELETE",
        headers: { "if-match": " * " },
      }),
      db,
      "c1",
    );

    expect(any.status).toBe(204);
    expect(calls.map(([name]) => name)).toEqual(["delete"]);
  });

  it("sets Location for a numeric key and skips it for any other value", async () => {
    const numeric = stubDb({ create: ok({ id: 7, name: "A" }) });
    const nested = stubDb({ create: ok({ id: { inner: 1 }, name: "A" }) });
    const customers = defineResource(betterSupabase, "customers");

    const body = json("POST", { name: "A", organizationId: "o1" });

    const first = await customers.handle(
      request("/customers", body),
      numeric.db,
      undefined,
    );

    expect(first.status).toBe(201);
    expect(first.headers.get("location")).toBe("/customers/7");

    const second = await customers.handle(
      request("/customers", json("POST", { name: "A", organizationId: "o1" })),
      nested.db,
      undefined,
    );

    expect(second.status).toBe(201);
    expect(second.headers.get("location")).toBeNull();
  });
});
