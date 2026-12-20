import { oc } from "@orpc/contract";
import { openapi } from "@orpc/openapi";
import { OpenAPIHandler } from "@orpc/openapi/fetch";
import { implement } from "@orpc/server";
import { Hono } from "hono";
import * as v from "valibot";
import { describe, expect, it } from "vitest";

import type { Result } from "../../src/core/result.ts";
import type { OrpcRequestContext } from "../../src/orpc/index.ts";

import { defineAuthorizer } from "../../src/core/authorizer.ts";
import { createSupabase } from "../../src/core/define.ts";
import { dbError } from "../../src/core/errors.ts";
import { err, ok } from "../../src/core/result.ts";
import { createOrpc } from "../../src/orpc/index.ts";
import { staticAuthorizer } from "../../src/testing/authorizer.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";
import { schema } from "../fixtures/generated-camel.ts";

const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";

const env = {
  url: PROJECT_URL,
  publishableKey: "sb_publishable_test",
  jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
};

const USER = "11111111-1111-4111-8111-111111111111";
const signer = await createTestSigner();

const customer = v.object({ id: v.string(), name: v.string() });

/**
 * The contract a client package shares with the server, without its
 * implementation.
 */
const contract = {
  me: oc
    .meta(openapi({ method: "GET", path: "/me" }))
    .output(v.object({ id: v.nullable(v.string()) })),
  customers: {
    get: oc
      .meta(openapi({ method: "GET", path: "/customers/{id}" }))
      .input(v.object({ id: v.string() }))
      .output(customer),
    rename: oc
      .meta(openapi({ method: "PATCH", path: "/customers/{id}" }))
      .input(v.object({ id: v.string(), name: v.string() }))
      .output(customer),
  },
};

type Customer = { id: string; name: string };

const failed = (
  kind: "not_found" | "forbidden",
  message: string,
): Result<Customer> => err(dbError(kind, message));

describe("a contract-first router under Hono", () => {
  const bsb = createOrpc(createSupabase(schema), {
    env,
    auth: { jwks: signer.jwks },
  });

  const os = implement(contract)
    .$context<OrpcRequestContext>()
    .use(bsb.middleware());

  const router = os.router({
    me: os.me.handler(({ context }) => ({
      id: context.auth.kind === "user" ? context.auth.user.id : null,
    })),
    customers: {
      get: os.customers.get.handler(({ input }) =>
        input.id === "missing"
          ? bsb.unwrap(failed("not_found", "No such customer"))
          : bsb.unwrap(ok({ id: input.id, name: "Acme" })),
      ),
      rename: os.customers.rename.handler(() =>
        bsb.unwrap(
          failed("forbidden", "new row violates row-level security policy"),
        ),
      ),
    },
  });

  const handle = bsb.fetchHandler(new OpenAPIHandler(router), {
    prefix: "/api",
  });

  const app = new Hono().all("/api/*", (c) => handle(c.req.raw));

  const call = async (path: string, init: RequestInit = {}, token?: string) =>
    app.request(path, {
      ...init,
      headers: {
        ...(token ? { authorization: `Bearer ${token}` } : {}),
        ...(init.body ? { "content-type": "application/json" } : {}),
      },
    });

  it("serves the contract's routes with the caller in context", async () => {
    const token = await signer.sign({ sub: USER });
    const me = await call("/api/me", {}, token);

    expect(me.status).toBe(200);
    expect(await me.json()).toEqual({ id: USER });

    const found = await call("/api/customers/c1", {}, token);

    expect(await found.json()).toEqual({ id: "c1", name: "Acme" });
  });

  it("rejects an anonymous caller before the handler runs", async () => {
    const response = await call("/api/me");

    expect(response.status).toBe(401);
    expect(response.headers.get("content-type")).toBe(
      "application/problem+json",
    );
    expect(response.headers.get("www-authenticate")).toBe(
      'Bearer realm="supabase"',
    );
    expect(await response.json()).toMatchObject({
      status: 401,
      kind: "unauthorized",
      code: "MISSING_CREDENTIALS",
    });
  });

  it("answers DbErrors with their status and Problem Details", async () => {
    const token = await signer.sign({ sub: USER });
    const missing = await call("/api/customers/missing", {}, token);

    expect(missing.status).toBe(404);
    expect(await missing.json()).toMatchObject({
      type: "about:blank",
      status: 404,
      kind: "not_found",
      detail: "No such customer",
      instance: "/api/customers/missing",
    });

    const unmatched = await call("/api/nowhere", {}, token);

    expect(unmatched.status).toBe(404);
    expect(unmatched.headers.get("content-type")).toBe(
      "application/problem+json",
    );

    const denied = await call(
      "/api/customers/c1",
      { method: "PATCH", body: JSON.stringify({ name: "B" }) },
      token,
    );

    expect(denied.status).toBe(403);
    expect(await denied.json()).toMatchObject({
      kind: "forbidden",
      status: 403,
    });
  });
});

describe("a permission on one contract procedure", () => {
  const guarded = {
    customers: {
      get: oc
        .meta(openapi({ method: "GET", path: "/customers/{id}" }))
        .input(v.object({ id: v.string() }))
        .output(customer),
      remove: oc
        .meta(openapi({ method: "DELETE", path: "/customers/{id}" }))
        .input(v.object({ id: v.string() }))
        .output(v.object({ deleted: v.boolean() })),
    },
  };

  const bsb = createOrpc(createSupabase(schema), {
    env,
    auth: { jwks: signer.jwks },
    authorizer: staticAuthorizer({
      roles: { authenticated: ["customers.read"] },
    }),
  });

  const os = implement(guarded)
    .$context<OrpcRequestContext>()
    .use(bsb.middleware());

  const router = os.router({
    customers: {
      get: os.customers.get
        .use(bsb.middleware({ permission: "customers.read" }))
        .handler(({ input, context }) => ({
          id: input.id,
          name: context.auth.kind,
        })),
      remove: os.customers.remove
        .use(bsb.middleware({ permission: "customers.delete" }))
        .handler(() => ({ deleted: true })),
    },
  });

  const handle = bsb.fetchHandler(new OpenAPIHandler(router), {
    prefix: "/api",
  });

  const call = async (method: string) =>
    handle(
      new Request("https://app.test/api/customers/c1", {
        method,
        headers: {
          authorization: `Bearer ${await signer.sign({ sub: USER })}`,
        },
      }),
    );

  it("runs the procedure when the authorizer allows the permission", async () => {
    const response = await call("GET");

    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ id: "c1", name: "user" });
  });

  it("refuses the procedure when the authorizer denies it", async () => {
    const response = await call("DELETE");

    expect(response.status).toBe(403);
    expect(await response.json()).toMatchObject({
      status: 403,
      kind: "forbidden",
      code: "PERMISSION_DENIED",
    });
  });
});

describe("a resource loader on a contract procedure", () => {
  const loaded: unknown[] = [];

  const bsb = createOrpc(createSupabase(schema), {
    env,
    auth: { jwks: signer.jwks },
    authorizer: defineAuthorizer({
      name: "owner",
      key: (ref: string) => ref,
      evaluate: (request) =>
        request.resource.properties?.["ownerId"] === request.subject.id
          ? { outcome: "granted" }
          : { outcome: "denied" },
    }),
  });

  const os = implement({ customers: { get: contract.customers.get } })
    .$context<OrpcRequestContext>()
    .use(bsb.middleware());

  const router = os.router({
    customers: {
      get: os.customers.get
        .use(
          bsb.middleware({
            permission: "customers.read",
            resource: (input, ctx) => {
              loaded.push({ input, db: typeof ctx.db, tenant: ctx.tenant });

              return {
                type: "customer",
                properties: {
                  ownerId:
                    typeof input === "object" &&
                    input !== null &&
                    "id" in input &&
                    input.id === "mine"
                      ? USER
                      : "someone-else",
                },
              };
            },
          }),
        )
        .handler(({ input }) => ({ id: input.id, name: "Acme" })),
    },
  });

  const handle = bsb.fetchHandler(new OpenAPIHandler(router), {
    prefix: "/api",
  });

  const get = async (id: string) =>
    handle(
      new Request(`https://app.test/api/customers/${id}`, {
        headers: {
          authorization: `Bearer ${await signer.sign({ sub: USER })}`,
        },
      }),
    );

  it("checks the permission against the resource loaded from the input", async () => {
    expect((await get("mine")).status).toBe(200);
    expect((await get("theirs")).status).toBe(403);
    expect(loaded).toEqual([
      { input: { id: "mine" }, db: "object", tenant: undefined },
      { input: { id: "theirs" }, db: "object", tenant: undefined },
    ]);
  });
});
