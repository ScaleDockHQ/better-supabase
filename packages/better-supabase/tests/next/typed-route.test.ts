import { Result } from "better-result";
import { NextRequest } from "next/server.js";
import * as v from "valibot";
import { describe, expect, it, vi } from "vitest";

import { DbException } from "../../src/core/db-exception.ts";
import { createSupabase } from "../../src/core/define.ts";
import { dbError } from "../../src/core/errors.ts";
import { err, ok } from "../../src/core/result.ts";
import { createNext } from "../../src/next/index.ts";
import {
  queryObject,
  parseRouteInput,
  routeValue,
} from "../../src/next/typed-route.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";
import { schema } from "../fixtures/generated-camel.ts";

const mocks = vi.hoisted(() => ({ headers: new Headers() }));

vi.mock(import("next/headers.js"), () => ({
  headers: () => Promise.resolve(mocks.headers),
  cookies: () => Promise.resolve({ set: vi.fn(), getAll: () => [] } as never),
}));

vi.mock(import("next/server.js"), async (original) => ({
  ...(await original()),
  after: () => undefined,
}));

class InvoiceLockedError extends Error {
  readonly _tag = "InvoiceLockedError";
}

describe("queryObject", () => {
  it("keeps a single key as a string and a repeated one as an array", () => {
    expect(queryObject(new URLSearchParams("a=1&b=x&b=y&c="))).toEqual({
      a: "1",
      b: ["x", "y"],
      c: "",
    });
  });
});

describe("parseRouteInput", () => {
  const Body = v.object({ title: v.string() });

  it("validates each section and passes the others through", async () => {
    const request = new Request("https://app.test/x?limit=5", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ title: "Hi" }),
    });

    expect(
      await parseRouteInput(
        request,
        { id: "c1" },
        {
          body: Body,
          query: v.object({ limit: v.pipe(v.string(), v.transform(Number)) }),
        },
      ),
    ).toEqual({
      ok: true,
      data: {
        params: { id: "c1" },
        query: { limit: 5 },
        body: { title: "Hi" },
      },
    });
  });

  it("reports every failing section with prefixed paths", async () => {
    const request = new Request("https://app.test/x", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ title: 1 }),
    });

    const read = await parseRouteInput(
      request,
      { id: 1 },
      { params: v.object({ id: v.string() }), body: Body },
    );

    expect(read).toMatchObject({ ok: false, error: { kind: "validation" } });
    expect(
      !read.ok && read.error.kind === "validation"
        ? read.error.issues.map((issue) => issue.path)
        : [],
    ).toEqual([
      ["params", "id"],
      ["body", "title"],
    ]);
  });

  it("refuses a body that is not JSON and reads forms as objects", async () => {
    const broken = await parseRouteInput(
      new Request("https://app.test/x", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: "{",
      }),
      {},
      { body: Body },
    );

    expect(broken).toMatchObject({
      ok: false,
      error: { kind: "validation", issues: [{ path: ["body"] }] },
    });

    const form = new FormData();
    form.append("title", "Hi");

    expect(
      await parseRouteInput(
        new Request("https://app.test/x", { method: "POST", body: form }),
        {},
        { body: Body },
      ),
    ).toMatchObject({ ok: true, data: { body: { title: "Hi" } } });
  });

  it("never reads the body of a GET, and keeps text bodies as text", async () => {
    expect(
      await parseRouteInput(
        new Request("https://app.test/x"),
        {},
        { body: v.optional(v.string()) },
      ),
    ).toMatchObject({ ok: true, data: { body: undefined } });

    expect(
      await parseRouteInput(
        new Request("https://app.test/x", {
          method: "PUT",
          headers: { "content-type": "text/plain" },
          body: "hello",
        }),
        {},
        { body: v.string() },
      ),
    ).toMatchObject({ ok: true, data: { body: "hello" } });
  });
});

describe("routeValue", () => {
  const problem = (error: unknown) =>
    error instanceof InvoiceLockedError
      ? dbError("conflict", "The invoice is locked", { code: "INVOICE_LOCKED" })
      : undefined;

  it("unwraps a better-result Ok and maps its Err", () => {
    expect(routeValue(Result.ok({ id: 1 }), problem)).toEqual(ok({ id: 1 }));
    expect(
      routeValue(Result.err(new InvoiceLockedError("locked")), problem),
    ).toMatchObject({ ok: false, error: { code: "INVOICE_LOCKED" } });
  });

  it("keeps a DbError and maps unknown errors to unexpected", () => {
    const missing = dbError("not_found", "No invoice");

    expect(routeValue(err(missing), problem)).toEqual(err(missing));
    expect(routeValue(err(new Error("boom")), undefined)).toMatchObject({
      ok: false,
      error: { kind: "unexpected" },
    });
  });

  it("passes a Response and plain data through", () => {
    const response = new Response("x");

    expect(routeValue(response, problem)).toBe(response);
    expect(routeValue({ status: "error", error: 1 }, problem)).toEqual(
      ok({ status: "error", error: 1 }),
    );
  });

  it("lets the mapper answer with a whole Response", () => {
    const teapot = new Response(null, { status: 418 });

    expect(routeValue(Result.err("x"), () => teapot)).toBe(teapot);
  });
});

describe("bsb.route with input, services and problem", async () => {
  const signer = await createTestSigner();
  const url = "https://abcdefghijklmnopqrst.supabase.co";

  const bsb = createNext(createSupabase(schema), {
    env: {
      url,
      publishableKey: "sb_publishable_test",
      jwksUrl: new URL(`${url}/auth/v1/.well-known/jwks.json`),
    },
    auth: { jwks: signer.jwks },
  });

  const token = await signer.sign({
    sub: "11111111-1111-4111-8111-111111111111",
  });

  const services = vi.fn((ctx: { readonly session: unknown }) => ({
    invoices: {
      create: (organizationId: string, title: string) =>
        title === "locked"
          ? Result.err(new InvoiceLockedError("locked"))
          : Result.ok({
              organizationId,
              title,
              signedIn: Boolean(ctx.session),
            }),
    },
  }));

  const POST = bsb.route(
    {
      allow: ["user"],
      input: {
        params: v.object({ organizationId: v.pipe(v.string(), v.uuid()) }),
        body: v.object({ title: v.string() }),
      },
      services,
      problem: (error) =>
        error instanceof InvoiceLockedError
          ? dbError("conflict", "The invoice is locked", {
              code: "INVOICE_LOCKED",
            })
          : undefined,
      status: 201,
    },
    ({ params, body, services: built }) =>
      built.invoices.create(params.organizationId, body.title),
  );

  const organizationId = "22222222-2222-4222-8222-222222222222";

  const call = (body: unknown, id = organizationId, auth = true) =>
    POST(
      new NextRequest(`https://app.test/api/orgs/${id}/invoices`, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          ...(auth ? { authorization: `Bearer ${token}` } : {}),
        },
        body: JSON.stringify(body),
      }),
      { params: Promise.resolve({ organizationId: id }) },
    );

  it("answers with the unwrapped Ok at the route's status", async () => {
    const response = await call({ title: "Hi" });

    expect(response.status).toBe(201);
    expect(await response.json()).toEqual({
      organizationId,
      title: "Hi",
      signedIn: true,
    });
  });

  it("maps a domain error through problem", async () => {
    const response = await call({ title: "locked" });

    expect(response.status).toBe(409);
    expect(response.headers.get("content-type")).toContain(
      "application/problem+json",
    );
    expect(await response.json()).toMatchObject({ code: "INVOICE_LOCKED" });
  });

  it("answers 422 for invalid input without building services", async () => {
    services.mockClear();
    const response = await call({ title: 1 }, "nope");

    expect(response.status).toBe(422);
    expect(await response.json()).toMatchObject({ kind: "validation" });
    expect(services).not.toHaveBeenCalled();
  });

  it("refuses a caller the guard refuses before reading input", async () => {
    services.mockClear();

    expect((await call({ title: "Hi" }, organizationId, false)).status).toBe(
      401,
    );
    expect(services).not.toHaveBeenCalled();
  });

  it("maps a thrown domain error and keeps thrown DbExceptions", async () => {
    const route = bsb.route(
      {
        problem: (error) =>
          error instanceof InvoiceLockedError
            ? dbError("conflict", "locked", { code: "INVOICE_LOCKED" })
            : undefined,
      },
      ({ query }) => {
        if (query["kind"] === "locked") {
          throw new InvoiceLockedError("locked");
        }

        if (query["kind"] === "missing") {
          throw new DbException(dbError("not_found", "No invoice"));
        }

        throw new Error("boom");
      },
    );

    const get = (kind: string) =>
      route(
        new NextRequest(`https://app.test/x?kind=${kind}`, {
          headers: { authorization: `Bearer ${token}` },
        }),
        { params: Promise.resolve({}) },
      );

    expect((await get("locked")).status).toBe(409);
    expect((await get("missing")).status).toBe(404);
    expect((await get("other")).status).toBe(500);
  });

  it("keeps the handler-first form", async () => {
    const route = bsb.route<{ id: string }>((_request, { params }) => ({
      id: params.id,
    }));

    const response = await route(
      new NextRequest("https://app.test/x", {
        headers: { authorization: `Bearer ${token}` },
      }),
      { params: Promise.resolve({ id: "c1" }) },
    );

    expect(await response.json()).toEqual({ id: "c1" });
  });

  it("defers query parsing when no query schema is configured", async () => {
    let urlReads = 0;

    const route = bsb.route({}, () => ({ ok: true }));

    const request = new NextRequest("https://app.test/x?a=1&b=2", {
      headers: { authorization: `Bearer ${token}` },
    });

    const originalUrl = request.url;

    Object.defineProperty(request, "url", {
      get: () => {
        urlReads += 1;

        return originalUrl;
      },
    });

    const response = await route(request, { params: Promise.resolve({}) });

    expect(await response.json()).toEqual({ ok: true });
    expect(urlReads).toBe(0);

    const readingRoute = bsb.route({}, ({ query }) => ({ a: query["a"] }));

    const readingResponse = await readingRoute(
      new NextRequest("https://app.test/x?a=hello", {
        headers: { authorization: `Bearer ${token}` },
      }),
      { params: Promise.resolve({}) },
    );

    expect(await readingResponse.json()).toEqual({ a: "hello" });
  });
});
