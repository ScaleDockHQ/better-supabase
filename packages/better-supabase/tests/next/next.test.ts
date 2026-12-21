import { notFound, redirect } from "next/navigation";
import { NextRequest, NextResponse } from "next/server.js";
import * as v from "valibot";
import { beforeEach, describe, expect, expectTypeOf, it, vi } from "vitest";

import type { Executor } from "../../src/core/executor.ts";
import type { FunctionSpec, FunctionSpecOptions } from "../../src/core/spec.ts";

import { createSupabase } from "../../src/core/define.ts";
import { DbException, dbError } from "../../src/core/errors.ts";
import { defineReadSet } from "../../src/core/read-set.ts";
import { AsyncResult, ok } from "../../src/core/result.ts";
import { createFunctionSpecs } from "../../src/core/spec.ts";
import {
  createNext,
  requireAal,
  shouldCheckSession,
  tagFor,
} from "../../src/next/index.ts";
import { testAdapter } from "../../src/testing/adapter.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";
import { schema } from "../fixtures/generated-camel.ts";
import { writeSession } from "../fixtures/session-cookies.ts";

const mocks = vi.hoisted(() => ({
  headers: new Headers(),
  updateTag: vi.fn<(tag: string) => void>(),
  revalidateTag:
    vi.fn<(tag: string, profile: string | { expire?: number }) => void>(),
  cacheTag: vi.fn<(...tags: string[]) => void>(),
  setCookie: vi.fn<(name: string, value: string, options: unknown) => void>(),
  after: vi.fn<(task: () => unknown) => void>(),
}));

vi.mock("next/headers.js", () => ({
  headers: () => Promise.resolve(mocks.headers),
  cookies: () =>
    Promise.resolve({
      set: mocks.setCookie,
      getAll: () =>
        (mocks.headers.get("cookie") ?? "")
          .split("; ")
          .filter(Boolean)
          .map((pair) => ({
            name: pair.slice(0, pair.indexOf("=")),
            value: decodeURIComponent(pair.slice(pair.indexOf("=") + 1)),
          })),
    }),
}));

// The tests run as one request, so the request recording may read headers().
vi.mock(
  "next/dist/server/app-render/work-unit-async-storage.external.js",
  () => ({ workUnitAsyncStorage: { getStore: () => ({ type: "request" }) } }),
);

vi.mock("next/server.js", async (original) => ({
  ...(await original<Record<string, unknown>>()),
  after: mocks.after,
}));

vi.mock("next/cache.js", () => ({
  updateTag: mocks.updateTag,
  revalidateTag: mocks.revalidateTag,
  cacheTag: mocks.cacheTag,
  cacheLife: () => undefined,
  io: () => Promise.resolve(),
}));

const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";

const env = {
  url: PROJECT_URL,
  publishableKey: "sb_publishable_test",
  jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
};

const NAME = "sb-abcdefghijklmnopqrst-auth-token";
const USER = "11111111-1111-4111-8111-111111111111";

const signer = await createTestSigner();

function page(
  init: {
    cookie?: string;
    headers?: Record<string, string>;
    method?: string;
  } = {},
): NextRequest {
  return new NextRequest("https://app.test/dashboard", {
    method: init.method ?? "GET",
    headers: {
      "sec-fetch-dest": "document",
      ...(init.cookie ? { cookie: init.cookie } : {}),
      ...init.headers,
    },
  });
}

function cookieFor(token: string, refresh: string): string {
  const exp = Math.floor(Date.now() / 1000) + 20;

  return writeSession([], NAME, {
    access_token: token,
    refresh_token: refresh,
    expires_at: exp,
  })
    .map((write) => `${write.name}=${encodeURIComponent(write.value)}`)
    .join("; ");
}

describe("shouldCheckSession", () => {
  it("checks document loads, only to the listed paths when there are any", () => {
    expect(shouldCheckSession(page())).toBe(true);
    expect(shouldCheckSession(page(), { paths: ["/dashboard"] })).toBe(true);
    expect(shouldCheckSession(page(), { paths: ["/settings"] })).toBe(false);

    const navigation = page({
      headers: { "sec-fetch-dest": "empty", rsc: "1" },
    });

    expect(shouldCheckSession(navigation)).toBe(false);
    expect(shouldCheckSession(navigation, { paths: ["/dashboard"] })).toBe(
      false,
    );
    expect(
      shouldCheckSession(
        page({ headers: { "next-router-segment-prefetch": "/_tree" } }),
      ),
    ).toBe(false);
    expect(
      shouldCheckSession(page({ headers: { "next-router-prefetch": "1" } })),
    ).toBe(false);
    expect(
      shouldCheckSession(
        page({ method: "POST", headers: { "next-action": "abc" } }),
        { paths: ["/dashboard"] },
      ),
    ).toBe(false);
  });
});

describe("createNext", () => {
  const fresh = vi.fn<typeof fetch>();
  const betterSupabase = createSupabase(schema);

  const bsb = createNext(betterSupabase, {
    env,
    auth: { jwks: signer.jwks, fetch: fresh },
  });

  beforeEach(() => {
    fresh.mockReset();
    mocks.updateTag.mockReset();
    mocks.revalidateTag.mockReset();
    mocks.headers = new Headers();
  });

  it("passes fresh sessions through untouched", async () => {
    const token = await signer.sign({ sub: USER });
    const exp = Math.floor(Date.now() / 1000) + 3600;

    const cookie = writeSession([], NAME, {
      access_token: token,
      refresh_token: "r",
      expires_at: exp,
    })
      .map((write) => `${write.name}=${encodeURIComponent(write.value)}`)
      .join("; ");

    const response = await bsb.proxy(page({ cookie }));

    expect(response.headers.getSetCookie()).toEqual([]);
    expect(response.headers.get("x-middleware-next")).toBe("1");
    expect(fresh).not.toHaveBeenCalled();
  });

  it("refreshes in the proxy and forwards the new cookie to Server Components", async () => {
    const stale = await signer.sign({ sub: USER, expiresIn: 20 });
    const renewed = await signer.sign({ sub: USER });
    fresh.mockResolvedValue(
      Response.json({
        access_token: renewed,
        refresh_token: "next-2",
        expires_in: 3600,
      }),
    );

    const response = await bsb.proxy(
      page({ cookie: cookieFor(stale, "next-1") }),
    );

    expect(fresh).toHaveBeenCalledOnce();
    expect(response.headers.getSetCookie()[0]).toMatch(
      new RegExp(`^${NAME}=base64-`),
    );
    expect(response.headers.get("cache-control")).toContain("no-store");
    expect(response.headers.get("x-middleware-override-headers")).toContain(
      "cookie",
    );
    expect(response.headers.get("x-middleware-request-cookie")).toContain(NAME);
  });

  it("keeps refreshed cookies on protect() responses", async () => {
    const stale = await signer.sign({ sub: USER, expiresIn: 20 });
    fresh.mockResolvedValue(
      Response.json({ msg: "Invalid Refresh Token" }, { status: 400 }),
    );

    const response = await bsb.proxy(
      page({ cookie: cookieFor(stale, "next-dead") }),
      {
        protect: (auth, request) =>
          auth.kind === "user"
            ? undefined
            : NextResponse.redirect(new URL("/login", request.url)),
      },
    );

    expect(response.status).toBe(307);
    expect(response.headers.get("location")).toBe("https://app.test/login");
    expect(
      response.headers
        .getSetCookie()
        .every((cookie) => cookie.includes("Max-Age=0")),
    ).toBe(true);
  });

  it("hands an auth outage to onAuthOutage, replacing the response only when the session is lost", async () => {
    const onAuthOutage = vi.fn(() => new Response("down", { status: 503 }));
    fresh.mockResolvedValue(new Response("busy", { status: 503 }));
    const stale = await signer.sign({ sub: USER, expiresIn: 20 });

    const kept = await bsb.proxy(page({ cookie: cookieFor(stale, "o-1") }), {
      onAuthOutage,
    });

    expect(kept.status).toBe(200);
    expect(onAuthOutage).toHaveBeenLastCalledWith(
      expect.objectContaining({ cause: "status", status: 503, kept: true }),
      expect.anything(),
    );

    fresh.mockRejectedValue(new TypeError("fetch failed"));

    const lost = await bsb.proxy(page({ cookie: cookieFor("opaque", "o-2") }), {
      onAuthOutage,
      protect: () => NextResponse.redirect("https://app.test/login"),
    });

    expect(lost.status).toBe(503);
    expect(onAuthOutage).toHaveBeenLastCalledWith(
      expect.objectContaining({ cause: "network", kept: false }),
      expect.anything(),
    );

    fresh.mockRejectedValue(new TypeError("fetch failed"));

    const thrown = await bsb.proxy(
      page({ cookie: cookieFor("opaque", "o-3") }),
      {
        onAuthOutage: () => {
          throw new Error("hook");
        },
      },
    );

    expect(thrown.status).toBe(200);
  });

  describe("ended sessions", () => {
    const session = async () => {
      const token = await signer.sign({ sub: USER });

      return {
        token,
        cookie: writeSession([], NAME, {
          access_token: token,
          refresh_token: "r-ended",
          expires_at: Math.floor(Date.now() / 1000) + 3600,
        })
          .map((write) => `${write.name}=${encodeURIComponent(write.value)}`)
          .join("; "),
      };
    };

    const ended = () =>
      Response.json(
        { code: 403, error_code: "session_not_found" },
        { status: 403 },
      );

    it("signs out and redirects when Auth no longer knows the session", async () => {
      const { token, cookie } = await session();
      fresh.mockImplementation(async () => ended());
      const protect = vi.fn(() => undefined);

      const response = await bsb.proxy(page({ cookie }), {
        protect,
        verifySession: { redirect: "/login" },
      });

      expect(response.status).toBe(307);
      expect(response.headers.get("location")).toBe(
        "https://app.test/login?reason=session_not_found",
      );
      expect(response.headers.getSetCookie().length).toBeGreaterThan(0);
      expect(
        response.headers
          .getSetCookie()
          .every((value) => value.includes("Max-Age=0")),
      ).toBe(true);
      expect(protect).not.toHaveBeenCalled();

      const [url, init] = fresh.mock.calls[0]!;

      expect(String(url)).toBe(`${PROJECT_URL}/auth/v1/user`);
      expect(new Headers(init?.headers).get("authorization")).toBe(
        `Bearer ${token}`,
      );
    });

    it("redirects a banned account with its own reason", async () => {
      const banned = () =>
        Response.json(
          { code: 403, error_code: "user_banned" },
          { status: 403 },
        );

      const { cookie } = await session();
      fresh.mockResolvedValue(banned());

      const response = await bsb.proxy(page({ cookie }), {
        verifySession: { redirect: "/login" },
      });

      expect(response.headers.get("location")).toBe(
        "https://app.test/login?reason=user_banned",
      );

      fresh.mockResolvedValue(banned());

      const named = await bsb.proxy(page({ cookie }), {
        verifySession: {
          redirect: "/login",
          reasons: { banned: "suspended", ended: "expired" },
        },
      });

      expect(named.headers.get("location")).toBe(
        "https://app.test/login?reason=suspended",
      );

      fresh.mockImplementation(async () => ended());

      const gone = await bsb.proxy(page({ cookie }), {
        verifySession: { redirect: "/login", reasons: { banned: "suspended" } },
      });

      expect(gone.headers.get("location")).toBe(
        "https://app.test/login?reason=session_not_found",
      );
    });

    it("hands an ended session to protect without a redirect", async () => {
      const { cookie } = await session();
      fresh.mockImplementation(async () => ended());
      const protect = vi.fn((_auth: unknown) => undefined);

      const response = await bsb.proxy(page({ cookie }), {
        protect,
        verifySession: true,
      });

      expect(protect).toHaveBeenCalledWith(
        { kind: "none", reason: "signed_out" },
        expect.anything(),
      );
      expect(response.headers.get("x-middleware-next")).toBe("1");
      expect(response.headers.getSetCookie().length).toBeGreaterThan(0);

      const onLogin = await bsb.proxy(
        new NextRequest("https://app.test/login", {
          headers: { "sec-fetch-dest": "document", cookie },
        }),
        { verifySession: { redirect: "/login" } },
      );

      expect(onLogin.headers.get("location")).toBeNull();
      expect(onLogin.headers.getSetCookie().length).toBeGreaterThan(0);
    });

    it("keeps the session when Auth answers or cannot be reached", async () => {
      const { cookie } = await session();
      fresh.mockResolvedValueOnce(Response.json({ id: USER }));

      const live = await bsb.proxy(page({ cookie }), {
        verifySession: { redirect: "/login" },
      });

      expect(live.headers.get("x-middleware-next")).toBe("1");
      expect(live.headers.getSetCookie()).toEqual([]);

      fresh.mockRejectedValueOnce(new TypeError("fetch failed"));

      const offline = await bsb.proxy(page({ cookie }), {
        verifySession: { redirect: "/login" },
      });

      expect(offline.headers.get("x-middleware-next")).toBe("1");

      fresh.mockResolvedValueOnce(Response.json({}, { status: 500 }));

      const failing = await bsb.proxy(page({ cookie }), {
        verifySession: { redirect: "/login" },
      });

      expect(failing.headers.get("x-middleware-next")).toBe("1");
    });

    it("asks Auth only on the requests it checks", async () => {
      const { cookie } = await session();
      fresh.mockImplementation(async () => ended());
      await bsb.proxy(page({ cookie }));

      const navigation = page({
        cookie,
        headers: { "sec-fetch-dest": "empty", rsc: "1" },
      });

      await bsb.proxy(navigation, {
        verifySession: { redirect: "/login", paths: ["/dashboard"] },
      });
      await bsb.proxy(page({ cookie }), {
        verifySession: { redirect: "/login", paths: ["/settings"] },
      });

      expect(fresh).not.toHaveBeenCalled();

      const listed = await bsb.proxy(page({ cookie }), {
        verifySession: { redirect: "/login", paths: ["/dashboard"] },
      });

      expect(fresh).toHaveBeenCalledOnce();
      expect(listed.status).toBe(307);
    });
  });

  describe("proxy composition", () => {
    const stale = () => signer.sign({ sub: USER, expiresIn: 20 });

    const renew = async () => {
      fresh.mockResolvedValue(
        Response.json({
          access_token: await signer.sign({ sub: USER }),
          refresh_token: "next-3",
          expires_in: 3600,
        }),
      );
    };

    it("merges refreshed cookies into a before() rewrite, keeping its request headers", async () => {
      await renew();

      const before = vi.fn((request: NextRequest) => {
        const headers = new Headers(request.headers);
        headers.set("x-next-intl-locale", "nl");

        return NextResponse.rewrite(new URL("/nl/dashboard", request.url), {
          request: { headers },
        });
      });

      const request = page({
        cookie: cookieFor(await stale(), "compose-1"),
        headers: { "accept-language": "nl" },
      });

      const response = await bsb.proxy(request, { before });

      expect(before).toHaveBeenCalledWith(request);
      expect(response.headers.get("x-middleware-rewrite")).toBe(
        "https://app.test/nl/dashboard",
      );
      expect(response.headers.getSetCookie()[0]).toMatch(
        new RegExp(`^${NAME}=base64-`),
      );

      const listed = response.headers
        .get("x-middleware-override-headers")!
        .split(",");

      expect(listed).toEqual(
        expect.arrayContaining([
          "cookie",
          "x-next-intl-locale",
          "accept-language",
        ]),
      );
      expect(
        response.headers.get("x-middleware-request-x-next-intl-locale"),
      ).toBe("nl");
      expect(response.headers.get("x-middleware-request-cookie")).toContain(
        NAME,
      );
    });

    it("keeps before() redirects and adds cookies to them", async () => {
      await renew();

      const response = await bsb.proxy(
        page({ cookie: cookieFor(await stale(), "compose-2") }),
        {
          before: (request) =>
            Response.redirect(new URL("/nl", request.url), 307),
        },
      );

      expect(response.status).toBe(307);
      expect(response.headers.get("location")).toBe("https://app.test/nl");
      expect(response.headers.getSetCookie()).toHaveLength(1);
      expect(response.headers.has("x-middleware-override-headers")).toBe(false);
    });

    it("refreshes a prefetch under a before() rewrite", async () => {
      await renew();

      const response = await bsb.proxy(
        page({
          cookie: cookieFor(await stale(), "compose-3"),
          headers: { "next-router-prefetch": "1", rsc: "1" },
        }),
        {
          before: (request) =>
            NextResponse.rewrite(new URL("/nl", request.url)),
        },
      );

      expect(fresh).toHaveBeenCalledOnce();
      expect(response.headers.getSetCookie()).toHaveLength(1);
      expect(response.headers.get("x-middleware-rewrite")).toBe(
        "https://app.test/nl",
      );
    });

    it("lets after() edit or replace the response and adds Server-Timing", async () => {
      const token = await signer.sign({ sub: USER });

      const cookie = writeSession([], NAME, {
        access_token: token,
        refresh_token: "r",
        expires_at: Math.floor(Date.now() / 1000) + 3600,
      })
        .map((write) => `${write.name}=${encodeURIComponent(write.value)}`)
        .join("; ");

      const edited = await bsb.proxy(page({ cookie }), {
        after: (response, auth) => {
          response.headers.set(
            "x-user",
            auth.kind === "user" ? auth.user.id : "",
          );
        },
        serverTiming: true,
      });

      expect(edited.headers.get("x-user")).toBe(USER);
      expect(edited.headers.get("x-middleware-next")).toBe("1");
      expect(edited.headers.get("server-timing")).toMatch(
        /^bsb-proxy;dur=\d+\.\d, bsb-auth;dur=\d+\.\d, bsb-parse;dur=\d+\.\d, bsb-verify;dur=\d+\.\d$/,
      );

      const replaced = await bsb.proxy(page(), {
        after: () => new Response("maintenance", { status: 503 }),
      });

      expect(replaced.status).toBe(503);
    });
  });

  it("forwards the client IP on refresh with a secret key", async () => {
    const withSecret = createNext(createSupabase(schema), {
      env: { ...env, secretKey: "sb_secret_test" },
      auth: { jwks: signer.jwks, fetch: fresh },
    });

    fresh.mockResolvedValue(
      Response.json({
        access_token: await signer.sign({ sub: USER }),
        refresh_token: "ip-2",
        expires_in: 3600,
      }),
    );
    await withSecret.proxy(
      page({
        cookie: cookieFor(
          await signer.sign({ sub: USER, expiresIn: 20 }),
          "ip-1",
        ),
        headers: { "x-forwarded-for": "198.51.100.9, 203.0.113.7" },
      }),
    );
    const sent = new Headers(fresh.mock.calls[0]![1]!.headers);

    expect(sent.get("apikey")).toBe("sb_secret_test");
    expect(sent.get("sb-forwarded-for")).toBe("203.0.113.7");

    fresh.mockClear();
    await bsb.proxy(
      page({
        cookie: cookieFor(
          await signer.sign({ sub: USER, expiresIn: 20 }),
          "ip-3",
        ),
        headers: { "x-forwarded-for": "203.0.113.7" },
      }),
    );

    expect(new Headers(fresh.mock.calls[0]![1]!.headers).get("apikey")).toBe(
      "sb_publishable_test",
    );
    expect(fresh.mock.calls[0]![1]!.headers).not.toHaveProperty(
      "sb-forwarded-for",
    );
  });

  it("guards route handlers and answers with Problem Details", async () => {
    const handler = bsb.route<{ id: string }>(async (_request, ctx) => {
      if (ctx.params.id === "missing") {
        throw new DbException(dbError("not_found", "No customer"));
      }

      if (ctx.params.id === "result") {
        return { ok: false, data: null, error: dbError("conflict", "Taken") };
      }

      if (ctx.params.id === "crash") {
        throw new Error("secret detail");
      }

      if (ctx.params.id === "redirect") {
        redirect("/login");
      }

      if (ctx.params.id === "gone") {
        notFound();
      }

      if (ctx.params.id === "wrapped") {
        try {
          redirect("/login");
        } catch (cause) {
          throw new Error("wrapped", { cause });
        }
      }

      return {
        id: ctx.params.id,
        user: ctx.auth.kind === "user" ? ctx.auth.user.id : null,
      };
    });

    const call = async (id: string, token?: string) =>
      handler(
        new NextRequest(
          `https://app.test/api/customers/${id}`,
          token ? { headers: { authorization: `Bearer ${token}` } } : {},
        ),
        { params: Promise.resolve({ id }) },
      );

    const anonymous = await call("1");

    expect(anonymous.status).toBe(401);
    expect(anonymous.headers.get("www-authenticate")).toBe(
      'Bearer realm="supabase"',
    );

    const token = await signer.sign({ sub: USER });

    expect(await (await call("1", token)).json()).toEqual({
      id: "1",
      user: USER,
    });

    const missing = await call("missing", token);

    expect(missing.status).toBe(404);
    expect(await missing.json()).toMatchObject({
      kind: "not_found",
      instance: "/api/customers/missing",
    });
    expect((await call("result", token)).status).toBe(409);

    const crash = await call("crash", token);

    expect(crash.status).toBe(500);
    expect(crash.headers.get("content-type")).toBe("application/problem+json");
    expect(JSON.stringify(await crash.json())).not.toContain("secret detail");
    await expect(call("redirect", token)).rejects.toMatchObject({
      digest: expect.stringContaining("NEXT_REDIRECT"),
    });
    await expect(call("gone", token)).rejects.toMatchObject({
      digest: expect.stringContaining("NEXT_HTTP_ERROR_FALLBACK;404"),
    });
    await expect(call("wrapped", token)).rejects.toMatchObject({
      digest: expect.stringContaining("NEXT_REDIRECT"),
    });
  });

  it("unwraps AsyncResults returned without await", async () => {
    const handler = bsb.route<{ id: string }>((_request, ctx) =>
      ctx.params.id === "gone"
        ? AsyncResult.err(dbError("not_found", "Gone"))
        : AsyncResult.ok({ id: ctx.params.id }),
    );

    const token = await signer.sign({ sub: USER });

    const call = (id: string) =>
      handler(
        new NextRequest(`https://app.test/api/customers/${id}`, {
          headers: { authorization: `Bearer ${token}` },
        }),
        { params: Promise.resolve({ id }) },
      );

    expect(await (await call("c1")).json()).toEqual({ id: "c1" });
    expect((await call("gone")).status).toBe(404);
  });

  it("hands event sends a route or action started to after()", async () => {
    mocks.after.mockReset();
    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({ sub: USER })}`,
    });
    let release: () => void = () => undefined;

    const sending = (): void => {
      betterSupabase.events.track(
        new Promise<void>((resolve) => {
          release = resolve;
        }),
      );
    };

    const route = bsb.route(() => {
      sending();

      return { ok: true };
    });

    await route(
      new NextRequest("https://app.test/api/x", { headers: mocks.headers }),
      { params: Promise.resolve({}) },
    );

    expect(mocks.after).toHaveBeenCalledOnce();

    let flushed = false;
    void Promise.resolve(mocks.after.mock.calls[0]![0]()).then(() => {
      flushed = true;

      return true;
    });
    await Promise.resolve();

    expect(flushed).toBe(false);

    release();
    await betterSupabase.events.settled();
    await Promise.resolve();

    expect(flushed).toBe(true);

    const action = bsb.action({}, () => {
      sending();

      return "done";
    });

    expect(await action(undefined)).toMatchObject({ ok: true });
    expect(mocks.after).toHaveBeenCalledTimes(2);

    release();
    await bsb.route(() => ({ ok: true }))(
      new NextRequest("https://app.test/api/x", { headers: mocks.headers }),
      { params: Promise.resolve({}) },
    );

    expect(mocks.after).toHaveBeenCalledTimes(2);
  });

  it("hands event sends the proxy started to after()", async () => {
    mocks.after.mockReset();
    let release: () => void = () => undefined;

    const protect = vi.fn((): undefined => {
      betterSupabase.events.track(
        new Promise<void>((resolve) => {
          release = resolve;
        }),
      );
    });

    await bsb.proxy(page(), { protect });

    expect(protect).toHaveBeenCalledOnce();
    expect(mocks.after).toHaveBeenCalledOnce();

    release();
    await betterSupabase.events.settled();
    await bsb.proxy(page());

    expect(mocks.after).toHaveBeenCalledOnce();
  });

  it("runs a block method as an action, with its args and typed result", async () => {
    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({ sub: USER })}`,
    });

    const calls: unknown[][] = [];

    const invoices = {
      create: (input: { readonly title: string }) => {
        calls.push(["create", input]);

        return AsyncResult.from(() =>
          Promise.resolve(ok({ id: "i1", ...input })),
        );
      },
      issue: (id: string, when: string) => {
        calls.push(["issue", id, when]);

        return AsyncResult.from(() =>
          Promise.resolve(
            id === "missing"
              ? {
                  ok: false as const,
                  data: null,
                  error: dbError("not_found", "No invoice"),
                }
              : ok("issued"),
          ),
        );
      },
    };

    const create = bsb.blockAction(() => invoices, "create", {
      input: v.object({ title: v.pipe(v.string(), v.minLength(1)) }),
    });

    const invoicesFor = (_supabase: unknown) => invoices;

    // A callback that reads the context, so TypeScript infers the client late.
    const issue = bsb.blockAction(
      ({ supabase }) => invoicesFor(supabase),
      "issue",
      {
        input: v.object({ invoiceId: v.string() }),
        args: ({ invoiceId }) => [invoiceId, "today"],
      },
    );

    // @ts-expect-error: issue takes two arguments, so `args` is required
    bsb.blockAction(() => invoices, "issue", {
      input: v.object({ invoiceId: v.string() }),
    });

    // @ts-expect-error: not a method of the client
    bsb.blockAction(({ supabase }) => invoicesFor(supabase), "refund", {});

    const created = await create({ title: "Ship" });

    expect(created).toEqual({
      ok: true,
      data: { id: "i1", title: "Ship" },
      error: null,
    });

    expectTypeOf(created.data).toEqualTypeOf<{
      id: string;
      title: string;
    } | null>();

    expect(await create({ title: "" })).toMatchObject({
      ok: false,
      error: { kind: "validation" },
    });
    expect(await issue({ invoiceId: "i1" })).toEqual({
      ok: true,
      data: "issued",
      error: null,
    });
    expect(await issue({ invoiceId: "missing" })).toMatchObject({
      ok: false,
      error: { kind: "not_found" },
    });
    expect(calls).toEqual([
      ["create", { title: "Ship" }],
      ["issue", "i1", "today"],
      ["issue", "missing", "today"],
    ]);
  });

  it("maps a block action's data after its tags saw the method's own data", async () => {
    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({ sub: USER })}`,
    });

    const invoices = {
      create: (input: { readonly title: string }) =>
        AsyncResult.from(() =>
          Promise.resolve(ok({ id: "i1", title: input.title, total: 40 })),
        ),
    };

    const seen: unknown[] = [];

    const create = bsb.blockAction(
      () => invoices,
      "create",
      {
        input: v.object({ title: v.string() }),
        tags: ({ data }) => {
          seen.push(data);

          return ["invoices"];
        },
      },
      (invoice) => ({ id: invoice.id }),
    );

    const created = await create({ title: "Ship" });

    expect(created).toEqual({ ok: true, data: { id: "i1" }, error: null });

    expectTypeOf(created.data).toEqualTypeOf<{ id: string } | null>();

    expect(seen).toEqual([{ id: "i1", title: "Ship", total: 40 }]);
  });

  it("drops the cache tags of the tables a block action invalidates", async () => {
    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({ sub: USER })}`,
    });

    const invoices = {
      create: () => AsyncResult.from(() => Promise.resolve(ok("made"))),
    };

    const create = bsb.blockAction(() => invoices, "create", {
      input: v.object({}),
      args: () => [],
      invalidates: ["invoices"],
    });

    mocks.updateTag.mockReset();

    expect(await create({})).toMatchObject({ ok: true });
    expect(mocks.updateTag.mock.calls.map(([tag]) => tag)).toEqual([
      "bsb:invoices",
      "bsb:invoices@*",
    ]);
  });

  it("invalidates after a successful action only, and awaits an async result mapper", async () => {
    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({ sub: USER })}`,
    });

    const save = bsb.action(
      {
        input: v.object({ fail: v.boolean() }),
        invalidates: ["notes"],
        result: async (outcome) => {
          await Promise.resolve();

          return outcome.ok ? { ...outcome, data: { mapped: true } } : outcome;
        },
      },
      (input) => {
        if (input.fail) {
          throw new DbException(dbError("conflict", "Taken"));
        }

        return "saved";
      },
    );

    mocks.updateTag.mockReset();

    expect(await save({ fail: true })).toMatchObject({ ok: false });
    expect(mocks.updateTag).not.toHaveBeenCalled();

    expect(await save({ fail: false })).toMatchObject({
      ok: true,
      data: { mapped: true },
    });
    expect(mocks.updateTag.mock.calls.map(([tag]) => tag)).toEqual([
      "bsb:notes",
      "bsb:notes@*",
    ]);
  });

  it("evicts the caller's session entries after a successful action only", async () => {
    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({ sub: USER })}`,
    });

    const save = bsb.action(
      { input: v.object({ fail: v.boolean() }), evictSession: true },
      (input) => {
        if (input.fail) {
          throw new DbException(dbError("conflict", "Taken"));
        }

        return "saved";
      },
    );

    mocks.updateTag.mockReset();

    expect(await save({ fail: true })).toMatchObject({ ok: false });
    expect(mocks.updateTag).not.toHaveBeenCalled();

    expect(await save({ fail: false })).toMatchObject({ ok: true });
    expect(mocks.updateTag.mock.calls.some(([tag]) => tag.includes(USER))).toBe(
      true,
    );
  });

  it("maps the data of a successful action to another type, after invalidating", async () => {
    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({ sub: USER })}`,
    });

    const save = bsb.action(
      {
        input: v.object({ fail: v.boolean(), bad: v.boolean() }),
        invalidates: ["notes"],
      },
      (input) => {
        if (input.fail) {
          throw new DbException(dbError("conflict", "Taken"));
        }

        return { id: 7 };
      },
      async (row) => {
        await Promise.resolve();

        return `note-${String(row.id)}`;
      },
    );

    mocks.updateTag.mockReset();

    expect(await save({ fail: true, bad: false })).toMatchObject({ ok: false });
    expect(mocks.updateTag).not.toHaveBeenCalled();

    expect(await save({ fail: false, bad: false })).toEqual({
      ok: true,
      data: "note-7",
      error: null,
    });
    expect(mocks.updateTag).toHaveBeenCalledTimes(2);
  });

  it("turns a DbException from the mapper into the action's error", async () => {
    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({ sub: USER })}`,
    });

    const save = bsb.action(
      {},
      () => 1,
      () => {
        throw new DbException(dbError("conflict", "Mapped"));
      },
    );

    expect(await save(undefined as never)).toMatchObject({
      ok: false,
      error: { kind: "conflict" },
    });
  });

  it("runs actions with validation, FormData and serializable results", async () => {
    const save = bsb.action(
      {
        input: v.object({
          name: v.pipe(v.string(), v.minLength(2)),
          tags: v.optional(v.array(v.string())),
        }),
      },
      async (input, ctx) => {
        if (input.name === "boom") {
          throw new DbException(dbError("conflict", "Taken"));
        }

        return {
          ...input,
          by: ctx.auth.kind === "user" ? ctx.auth.user.id : null,
        };
      },
    );

    expect(await save({ name: "Acme" })).toMatchObject({
      ok: false,
      error: { kind: "unauthorized" },
    });

    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({ sub: USER })}`,
    });

    expect(await save({ name: "Acme" })).toEqual({
      ok: true,
      data: { name: "Acme", by: USER },
      error: null,
    });

    const form = new FormData();
    form.append("name", "Form Co");
    form.append("tags", "a");
    form.append("tags", "b");

    expect(await save(form)).toMatchObject({
      ok: true,
      data: { name: "Form Co", tags: ["a", "b"] },
    });

    expect(await save({ name: "x" })).toMatchObject({
      ok: false,
      error: { kind: "validation", issues: [{ path: ["name"] }] },
    });
    expect(await save({ name: "boom" })).toMatchObject({
      ok: false,
      error: { kind: "conflict" },
    });
  });

  it("checks requireTenant and authorize after validation, and passes session and tenant", async () => {
    const authorize = vi.fn(
      (_session: unknown, input: { name: string }) => input.name !== "nope",
    );

    const save = bsb.action(
      { input: v.object({ name: v.string() }), requireTenant: true, authorize },
      (input, ctx) => {
        const tenant: string = ctx.tenant;

        return { name: input.name, tenant, kind: ctx.session.kind };
      },
    );

    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({ sub: USER })}`,
    });

    expect(await save({ name: "Acme" })).toMatchObject({
      ok: false,
      error: { kind: "forbidden", code: "NO_TENANT" },
    });
    expect(authorize).not.toHaveBeenCalled();

    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({ sub: USER, app_metadata: { tenant_id: "org-1" } })}`,
    });

    expect(await save({ name: "Acme" })).toEqual({
      ok: true,
      data: { name: "Acme", tenant: "org-1", kind: "user" },
      error: null,
    });
    expect(authorize).toHaveBeenLastCalledWith(
      expect.objectContaining({ kind: "user" }),
      { name: "Acme" },
    );
    expect(await save({ name: "nope" })).toMatchObject({
      ok: false,
      error: { kind: "forbidden", code: "NOT_AUTHORIZED" },
    });

    const scoped = bsb.action(
      { input: v.object({ org: v.string() }), tenant: (input) => input.org },
      (_input, { tenant }) => tenant,
    );

    expect(await scoped({ org: "org-2" })).toMatchObject({ data: "org-2" });

    const resolver = vi.fn(() => "org-default");

    const withResolver = createNext(betterSupabase, {
      env,
      auth: { jwks: signer.jwks },
      tenant: resolver,
    });

    const perInput = withResolver.action(
      { input: v.object({ org: v.string() }), tenant: (input) => input.org },
      (_input, { tenant }) => tenant,
    );

    expect(await perInput({ org: "org-3" })).toMatchObject({ data: "org-3" });
    expect(resolver).not.toHaveBeenCalled();
  });

  it("refuses a route caller that authorize rejects with a 403", async () => {
    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({ sub: USER, tenant_id: "org-1" })}`,
    });

    const handler = vi.fn((_request: NextRequest, ctx: { tenant: string }) => ({
      tenant: ctx.tenant,
    }));

    const call = (authorized: boolean) =>
      bsb.route(handler, {
        requireTenant: true,
        authorize: (session, request) =>
          authorized && session.kind === "user" && request.method === "GET",
      })(
        new NextRequest("https://app.test/api/x", { headers: mocks.headers }),
        { params: Promise.resolve({}) },
      );

    const allowed = await call(true);

    expect(await allowed.json()).toEqual({ tenant: "org-1" });

    const refused = await call(false);

    expect(refused.status).toBe(403);
    expect(handler).toHaveBeenCalledOnce();
  });

  it("require() returns the context or throws the matching interrupt", async () => {
    const digest = async (run: () => Promise<unknown>) => {
      try {
        await run();
      } catch (cause) {
        return (cause as { digest?: string }).digest;
      }

      return "resolved";
    };

    // Without authInterrupts, unauthorized() and forbidden() fall back to notFound().
    expect(await digest(() => bsb.require())).toBe(
      "NEXT_HTTP_ERROR_FALLBACK;404",
    );

    vi.stubEnv("__NEXT_EXPERIMENTAL_AUTH_INTERRUPTS", "true");

    try {
      expect(await digest(() => bsb.require())).toBe(
        "NEXT_HTTP_ERROR_FALLBACK;401",
      );

      mocks.headers = new Headers({
        authorization: `Bearer ${await signer.sign({ sub: USER, tenant_id: "org-1" })}`,
      });

      expect(await digest(() => bsb.require({ authorize: () => false }))).toBe(
        "NEXT_HTTP_ERROR_FALLBACK;403",
      );
    } finally {
      vi.unstubAllEnvs();
    }

    const ctx = await bsb.require({ requireTenant: true });
    const tenant: string = ctx.tenant;

    expect(tenant).toBe("org-1");
    expect(ctx.session.kind).toBe("user");
  });

  it("tags bsb.cached() entries with the tables they read", async () => {
    mocks.cacheTag.mockReset();
    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({ sub: USER })}`,
    });
    await bsb.cached({ tables: ["customers", "notes"], id: "c1" });

    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      `bsb:session:${USER}`,
      "bsb:customers",
      "bsb:notes",
      "bsb:customers:c1",
    );

    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({ sub: USER, tenant_id: "org-1" })}`,
    });
    await bsb.cached({ tables: ["customers"] });

    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      `bsb:session:${USER}`,
      "bsb:customers@org-1",
      "bsb:customers@*",
    );

    await bsb.cached({ tables: ["customers"], id: "c1" });

    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      `bsb:session:${USER}`,
      "bsb:customers@org-1",
      "bsb:customers@*",
      "bsb:customers@org-1:c1",
      "bsb:customers@*:c1",
    );
  });

  it("derives bsb.cached() tags from a read set", async () => {
    mocks.cacheTag.mockReset();
    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({ sub: USER })}`,
    });

    const hub = defineReadSet(
      createSupabase(schema),
      "tag_hub",
      {},
      (specs) => ({ customers: specs.customers.count() }),
    );

    await bsb.cached({ readSet: hub });

    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      `bsb:session:${USER}`,
      "bsb:customers",
    );
  });

  it("reads the session as serializable data without the token", async () => {
    expect(await bsb.claims()).toEqual({ kind: "none", reason: "none" });

    const token = await signer.sign({
      sub: USER,
      email: "ada@example.com",
      user_role: "admin",
    });

    mocks.headers = new Headers({ authorization: `Bearer ${token}` });
    const session = await bsb.claims();

    expect(session).toMatchObject({
      kind: "user",
      user: { id: USER, email: "ada@example.com" },
      claims: { sub: USER, user_role: "admin" },
    });
    expect(JSON.stringify(session)).not.toContain(token);
    expect(structuredClone(session)).toEqual(session);

    mocks.headers = new Headers({ authorization: "Bearer not-a-jwt" });

    expect(await bsb.claims()).toMatchObject({
      kind: "invalid",
      error: { kind: "unauthorized" },
    });
  });

  it("requires a second factor on routes, actions and proxied pages", async () => {
    const aal1 = await signer.sign({
      sub: USER,
      aal: "aal1",
      amr: [{ method: "password", timestamp: 1 }],
    });

    const aal2 = await signer.sign({
      sub: USER,
      aal: "aal2",
      amr: [
        { method: "totp", timestamp: 2 },
        { method: "password", timestamp: 1 },
      ],
    });

    mocks.headers = new Headers({ authorization: `Bearer ${aal2}` });

    expect(await bsb.claims()).toMatchObject({
      aal: "aal2",
      amr: [{ method: "totp" }, { method: "password" }],
    });

    const handler = bsb.route(() => ({ ok: true }), { aal: "aal2" });

    const call = (token: string) =>
      handler(
        new NextRequest("https://app.test/api/billing", {
          headers: { authorization: `Bearer ${token}` },
        }),
        { params: Promise.resolve({}) },
      );

    const denied = await call(aal1);

    expect(denied.status).toBe(403);
    expect(await denied.json()).toMatchObject({
      kind: "forbidden",
      code: "INSUFFICIENT_AAL",
      required: "aal2",
    });
    expect((await call(aal2)).status).toBe(200);

    const rotate = bsb.action({ aal: "aal2" }, () => "rotated");
    mocks.headers = new Headers({ authorization: `Bearer ${aal1}` });

    expect(await rotate(undefined)).toMatchObject({
      ok: false,
      error: { kind: "forbidden", required: "aal2" },
    });

    mocks.headers = new Headers({ authorization: `Bearer ${aal2}` });

    expect(await rotate(undefined)).toEqual({
      ok: true,
      data: "rotated",
      error: null,
    });

    const exp = Math.floor(Date.now() / 1000) + 3600;

    const cookie = (token: string) =>
      writeSession([], NAME, {
        access_token: token,
        refresh_token: "r",
        expires_at: exp,
      })
        .map((write) => `${write.name}=${encodeURIComponent(write.value)}`)
        .join("; ");

    const protect = requireAal("aal2", {
      redirect: "/mfa",
      match: (path) => path.startsWith("/dashboard"),
    });

    const redirected = await bsb.proxy(page({ cookie: cookie(aal1) }), {
      protect,
    });

    expect(redirected.status).toBe(307);
    expect(redirected.headers.get("location")).toBe(
      "https://app.test/mfa?next=%2Fdashboard",
    );

    const passed = await bsb.proxy(page({ cookie: cookie(aal2) }), { protect });

    expect(passed.headers.get("x-middleware-next")).toBe("1");
  });

  it("refreshes prefetches, with one token call for parallel requests", async () => {
    const expired = writeSession([], NAME, {
      access_token: await signer.sign({ sub: USER, expiresIn: -60 }),
      refresh_token: "expired-prefetch",
      expires_at: Math.floor(Date.now() / 1000) - 60,
    })
      .map((write) => `${write.name}=${encodeURIComponent(write.value)}`)
      .join("; ");

    const token = await signer.sign({ sub: USER });

    fresh.mockImplementation(async () =>
      Response.json({
        access_token: token,
        refresh_token: "rotated-prefetch",
        expires_in: 3600,
        expires_at: Math.floor(Date.now() / 1000) + 3600,
        token_type: "bearer",
        user: { id: USER, aud: "authenticated" },
      }),
    );

    const protect = vi.fn(() => undefined);

    const responses = await Promise.all(
      Array.from({ length: 10 }, () =>
        bsb.proxy(
          page({
            cookie: expired,
            headers: { "next-router-prefetch": "1", rsc: "1" },
          }),
          { protect },
        ),
      ),
    );

    const tokenCalls = fresh.mock.calls.filter(([input]) =>
      String(input).includes("grant_type=refresh_token"),
    );

    expect(tokenCalls).toHaveLength(1);
    expect(protect).toHaveBeenCalledWith(
      expect.objectContaining({ kind: "user" }),
      expect.anything(),
    );

    for (const response of responses) {
      expect(response.headers.getSetCookie().join(";")).toContain(NAME);
      expect(response.headers.get("cache-control")).toContain("no-store");
    }
  });

  it("keeps the session cookies on a response after replaces", async () => {
    const expired = writeSession([], NAME, {
      access_token: await signer.sign({ sub: USER, expiresIn: -60 }),
      refresh_token: "expired-after",
      expires_at: Math.floor(Date.now() / 1000) - 60,
    })
      .map((write) => `${write.name}=${encodeURIComponent(write.value)}`)
      .join("; ");

    const token = await signer.sign({ sub: USER });

    fresh.mockImplementation(async () =>
      Response.json({
        access_token: token,
        refresh_token: "rotated-after",
        expires_in: 3600,
        expires_at: Math.floor(Date.now() / 1000) + 3600,
        token_type: "bearer",
        user: { id: USER, aud: "authenticated" },
      }),
    );

    const response = await bsb.proxy(page({ cookie: expired }), {
      after: () => NextResponse.redirect(new URL("https://app.test/home")),
    });

    expect(response.status).toBe(307);
    expect(response.headers.getSetCookie().join(";")).toContain(NAME);
    expect(response.headers.get("cache-control")).toContain("no-store");
  });

  it("skips protect on Server Action POSTs unless asked", async () => {
    const protect = vi.fn((_auth: unknown, request: NextRequest) =>
      NextResponse.redirect(new URL("/login", request.url)),
    );

    const action = new NextRequest("https://app.test/customers", {
      method: "POST",
      headers: {
        cookie: cookieFor(await signer.sign({ sub: USER }), "refresh-action"),
      },
    });

    const skipped = await bsb.proxy(action, { protect });

    expect(protect).not.toHaveBeenCalled();
    expect(skipped.headers.get("x-middleware-next")).toBe("1");

    protect.mockClear();

    const guarded = await bsb.proxy(action, { protect, protectMethods: true });

    expect(protect).toHaveBeenCalledWith(
      expect.objectContaining({
        kind: "user",
        user: expect.objectContaining({ id: USER }),
      }),
      expect.anything(),
    );
    expect(guarded.status).toBe(307);
  });

  it("never refreshes an expiring cookie session, and keeps it valid until exp", async () => {
    const token = await signer.sign({ sub: USER });
    mocks.headers = new Headers({ cookie: cookieFor(token, "refresh-1") });

    expect(await bsb.claims()).toMatchObject({ kind: "user" });
    expect(fresh).not.toHaveBeenCalled();
  });

  it("collects database calls per request id when debug is on", async () => {
    const rest = vi
      .spyOn(globalThis, "fetch")
      .mockImplementation(async () => Response.json([]));

    try {
      const debugged = createNext(createSupabase(schema), {
        env,
        cacheTags: false,
        auth: { jwks: signer.jwks, fetch: fresh },
        debug: { enabled: true },
      });

      const proxied = await debugged.proxy(page());
      const id = proxied.headers.get("x-bsb-request-id")!;

      expect(id).toMatch(/^[0-9a-f-]{36}$/);
      expect(proxied.headers.get("x-bsb-stats")).toBe(
        `/api/bsb-stats?id=${id}`,
      );
      expect(proxied.headers.get("x-middleware-request-x-bsb-request-id")).toBe(
        id,
      );

      mocks.headers = new Headers({ "x-bsb-request-id": id });
      const ctx = await debugged.context();
      await Promise.all([ctx.db.customers.list(), ctx.db.notes.list()]);
      await ctx.db.tags.list();

      const stats = await debugged.debugRoute()(
        new Request(`https://app.test/api/bsb-stats?id=${id}`),
      );

      expect(stats.headers.get("x-bsb-db-calls")).toMatch(/^3;2;/);
      expect(await stats.json()).toMatchObject({
        calls: 3,
        waves: 2,
        tables: ["customers", "notes", "tags"],
      });

      const cached = await debugged.debugRoute()(
        new Request("https://app.test/api/bsb-stats?id=nope"),
      );

      expect(await cached.json()).toMatchObject({ calls: 0, waves: 0 });

      const handler = debugged.route(async (_request, routeCtx) => {
        await routeCtx.db.customers.list();

        return { ok: true };
      });

      const routed = await handler(
        new NextRequest("https://app.test/api/x", {
          headers: {
            authorization: `Bearer ${await signer.sign({ sub: USER })}`,
          },
        }),
        { params: Promise.resolve({}) },
      );

      expect(routed.headers.get("x-bsb-db-calls")).toMatch(/^1;1;/);
    } finally {
      rest.mockRestore();
    }
  });

  it("counts the calls of a session-handle fill for the request that made the handle", async () => {
    const rest = vi
      .spyOn(globalThis, "fetch")
      .mockImplementation(async () => Response.json([]));

    try {
      const debugged = createNext(createSupabase(schema), {
        env,
        cacheTags: false,
        auth: { jwks: signer.jwks, fetch: fresh },
        debug: { enabled: true },
      });

      const token = await signer.sign({ sub: USER });
      const proxied = await debugged.proxy(page());
      const id = proxied.headers.get("x-bsb-request-id")!;

      mocks.headers = new Headers({
        "x-bsb-request-id": id,
        cookie: cookieFor(token, "refresh-handle"),
      });

      const handle = await debugged.sessionHandle();

      // A `"use cache: private"` fill has no request headers of its own.
      mocks.headers = new Headers();
      const ctx = await debugged.cached({ session: handle });
      await ctx.db.customers.list();

      const stats = await debugged.debugRoute()(
        new Request(`https://app.test/api/bsb-stats?id=${id}`),
      );

      expect(await stats.json()).toMatchObject({
        calls: 1,
        tables: ["customers"],
      });
    } finally {
      rest.mockRestore();
    }
  });

  it("records kept and remote calls and the calls of statsFetch for the request", async () => {
    const rest = vi
      .spyOn(globalThis, "fetch")
      .mockImplementation(async () => Response.json([]));

    try {
      const debugged = createNext(createSupabase(schema), {
        env,
        cacheTags: false,
        auth: { jwks: signer.jwks, fetch: fresh },
        debug: { enabled: true },
      });

      const token = await signer.sign({ sub: USER });
      const proxied = await debugged.proxy(page());
      const id = proxied.headers.get("x-bsb-request-id")!;

      mocks.headers = new Headers({
        "x-bsb-request-id": id,
        authorization: `Bearer ${token}`,
      });

      const list = debugged.durableCached(
        async (ctx) => ctx.db.customers.list({ select: ["id"] }),
        { name: "customer-ids", tables: ["customers"] },
      );

      await list();
      await list();

      const remote = debugged.remote(
        async (key) => {
          const ctx = await debugged.cached({ scope: "remote", key });

          return ctx.db.customers.count();
        },
        { name: "customerCount" },
      );

      await remote();

      const counted = debugged.statsFetch(globalThis.fetch);
      await counted(`${PROJECT_URL}/rest/v1/notes?select=id`);

      await new Promise((resolve) => {
        setTimeout(resolve, 0);
      });

      const stats = await debugged.debugRoute()(
        new Request(`https://app.test/api/bsb-stats?id=${id}`),
      );

      const body = (await stats.json()) as {
        tables: string[];
        entries: { id: string; kind: string; outcome: string }[];
      };

      expect(body.tables).toEqual(
        expect.arrayContaining(["customers", "notes"]),
      );
      expect(body.entries).toEqual([
        expect.objectContaining({
          id: "customer-ids",
          kind: "durable",
          outcome: "miss",
        }),
        expect.objectContaining({
          id: "customer-ids",
          kind: "durable",
          outcome: "hit",
        }),
        expect.objectContaining({
          id: "customerCount",
          kind: "remote",
          outcome: "miss",
        }),
      ]);
    } finally {
      rest.mockRestore();
    }
  });

  it("logs the stats of a server action when debug is on", async () => {
    const rest = vi
      .spyOn(globalThis, "fetch")
      .mockImplementation(async () => Response.json([]));

    const info = vi.fn();

    try {
      const debugged = createNext(
        createSupabase(schema, {
          logger: { debug() {}, info, warn() {}, error() {} },
        }),
        {
          env,
          cacheTags: false,
          auth: { jwks: signer.jwks, fetch: fresh },
          debug: { enabled: true },
        },
      );

      const proxied = await debugged.proxy(page());
      const id = proxied.headers.get("x-bsb-request-id")!;
      mocks.headers = new Headers({
        "x-bsb-request-id": id,
        authorization: `Bearer ${await signer.sign({ sub: USER })}`,
      });

      const act = debugged.action({}, async (_input, { db }) => {
        await db.customers.list();

        return "done";
      });

      expect(await act(undefined as never)).toMatchObject({ ok: true });
      expect(info).toHaveBeenCalledWith(
        expect.stringMatching(/^bsb\.action x-bsb-db-calls: 1;1;/),
      );
    } finally {
      rest.mockRestore();
    }
  });

  it("collects nothing without debug", async () => {
    const proxied = await bsb.proxy(page());

    expect(proxied.headers.get("x-bsb-request-id")).toBeNull();

    const reply = await bsb.debugRoute()(
      new Request("https://app.test/api/bsb-stats?id=x"),
    );

    expect(reply.status).toBe(404);
  });

  it("invalidates table and row tags after mutations", async () => {
    const executor: Executor = {
      name: "fake",
      execute: () =>
        Promise.resolve(ok({ rows: [{ id: "c1", name: "Acme" }], count: 1 })),
    };

    mocks.updateTag.mockReset();
    mocks.updateTag.mockImplementation(() => {
      throw new Error("updateTag can only be called from a Server Action");
    });
    await betterSupabase
      .connect(executor)
      .customers.update("c1", { name: "Acme" })
      .orThrow();

    expect(mocks.updateTag).toHaveBeenCalledOnce();
    expect(mocks.revalidateTag.mock.calls).toEqual([
      [tagFor("customers"), { expire: 0 }],
      ["bsb:customers@*", { expire: 0 }],
      [tagFor("customers", "c1"), { expire: 0 }],
      ["bsb:customers@*:c1", { expire: 0 }],
    ]);

    bsb.tag("customers", "c1");

    expect(mocks.cacheTag).toHaveBeenCalledWith(
      "bsb:customers",
      "bsb:customers:c1",
    );

    bsb.tags(
      betterSupabase.spec.customers.get("c1", { include: { notes: true } }),
    );

    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      "bsb:customers",
      "bsb:notes",
      "bsb:customers:c1",
    );

    bsb.tags([
      betterSupabase.spec.tags.count(),
      betterSupabase.spec.notes.count(),
    ]);

    expect(mocks.cacheTag).toHaveBeenLastCalledWith("bsb:tags", "bsb:notes");

    bsb.tags(
      defineReadSet(betterSupabase, "chrome", {}, (s) => ({
        customers: s.customers.count(),
        notes: s.notes.list({ include: { customer: true } }),
      })),
    );

    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      "bsb:customers",
      "bsb:notes",
    );

    const fn = createFunctionSpecs();

    // SAFETY: createFunctionSpecs returns builders for any function name.
    const payload = fn["board_payload"] as (
      args: Record<string, unknown>,
      options?: FunctionSpecOptions,
    ) => FunctionSpec;

    bsb.tags(payload({}, { tables: ["customers", "notes"] }), { tenant: "t1" });

    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      "bsb:customers@t1",
      "bsb:customers@*",
      "bsb:notes@t1",
      "bsb:notes@*",
    );

    bsb.tags([payload({}), betterSupabase.spec.tags.count()]);

    expect(mocks.cacheTag).toHaveBeenLastCalledWith("bsb:tags");
  });

  it("invalidates each tag once when createNext runs again for a definition", async () => {
    createNext(betterSupabase, { env, auth: { jwks: signer.jwks } });

    const executor: Executor = {
      name: "fake",
      execute: () => Promise.resolve(ok({ rows: [{ id: "c1" }], count: 1 })),
    };

    await betterSupabase
      .connect(executor)
      .customers.update("c1", { name: "Acme" })
      .orThrow();

    expect(mocks.updateTag.mock.calls).toEqual([
      [tagFor("customers")],
      ["bsb:customers@*"],
      [tagFor("customers", "c1")],
      ["bsb:customers@*:c1"],
    ]);
  });

  it("scopes table and row tags to the tenant of the read and of the mutation", async () => {
    const executor: Executor = {
      name: "fake",
      execute: () => Promise.resolve(ok({ rows: [{ id: "c1" }], count: 1 })),
    };

    await betterSupabase
      .connect(executor, { tenant: "t1" })
      .customers.update("c1", { name: "Acme" })
      .orThrow();

    expect(mocks.updateTag.mock.calls).toEqual([
      ["bsb:customers"],
      ["bsb:customers@t1"],
      ["bsb:customers:c1"],
      ["bsb:customers@t1:c1"],
    ]);
    expect(mocks.updateTag.mock.calls.flat()).not.toContain("bsb:customers@t2");
    expect(mocks.updateTag.mock.calls.flat()).not.toContain(
      "bsb:customers@t2:c1",
    );

    bsb.tag("customers", undefined, { tenant: "t1" });

    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      "bsb:customers@t1",
      "bsb:customers@*",
    );

    bsb.tag("customers", "c1", { tenant: "t1" });

    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      "bsb:customers@t1",
      "bsb:customers@*",
      "bsb:customers@t1:c1",
      "bsb:customers@*:c1",
    );

    bsb.tags(betterSupabase.spec.customers.get("c1"), { tenant: "t1" });

    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      "bsb:customers@t1",
      "bsb:customers@*",
      "bsb:customers@t1:c1",
      "bsb:customers@*:c1",
    );
    expect(tagFor("customers", undefined, { tenant: "t1" })).toBe(
      "bsb:customers@t1",
    );
    expect(tagFor("customers", "c1", { tenant: "t1" })).toBe(
      "bsb:customers@t1:c1",
    );

    // A read across tenants carries the table and row tags, which t1's update above invalidated.
    bsb.tag("customers", undefined, { tenant: "*" });

    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      "bsb:customers",
      "bsb:customers@*",
    );

    bsb.tag("customers", "c1", { tenant: "*" });

    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      "bsb:customers",
      "bsb:customers@*",
      "bsb:customers:c1",
      "bsb:customers@*:c1",
    );
  });
});

describe("next.route conformance", () => {
  it("passes testAdapter", async () => {
    const betterSupabase = createSupabase(schema);
    await testAdapter("next", {
      betterSupabase,
      serve: (server, run, { allow, waitUntil }) => {
        mocks.after.mockImplementation((task) => {
          waitUntil(Promise.resolve(task()));
        });

        const route = createNext(betterSupabase, server).route(
          (_request, ctx) => run(ctx),
          { allow },
        );

        return (request) =>
          route(new NextRequest(request), { params: Promise.resolve({}) });
      },
    });
    mocks.after.mockReset();
  });
});

describe("next.liveCount", () => {
  const betterSupabase = createSupabase(schema);

  const bsb = createNext(betterSupabase, { env, auth: { jwks: signer.jwks } });

  const spec = betterSupabase.spec.notes.count({
    where: { body: { contains: "x" } },
  });

  it("returns a serializable seed from the db passed in", async () => {
    const run = vi.fn(() => AsyncResult.ok(4));
    const before = Date.now();
    const seed = await bsb.liveCount(spec, { $run: run });

    expect(seed).toEqual({ spec, count: 4, at: expect.any(Number) });
    expect(seed.at).toBeGreaterThanOrEqual(before);
    expect(JSON.parse(JSON.stringify(seed))).toEqual(seed);
    expect(run).toHaveBeenCalledWith(spec);
  });

  it("gives count null instead of throwing", async () => {
    const seed = await bsb.liveCount(spec, {
      $run: () => AsyncResult.err(dbError("forbidden", "no")),
    });

    expect(seed.count).toBeNull();
  });
});

describe("read replicas", () => {
  const READ_URL = "https://abcdefghijklmnopqrst-all.supabase.co";

  it("keeps the next requests on the primary after a write", async () => {
    const seen: string[] = [];

    const fetch = vi
      .spyOn(globalThis, "fetch")
      .mockImplementation((input, init) => {
        seen.push(`${init?.method ?? "GET"} ${new URL(String(input)).host}`);

        return Promise.resolve(
          Response.json(init?.method === "POST" ? [{ id: "c1" }] : []),
        );
      });

    const token = await signer.sign({ sub: USER });

    const bsb = createNext(createSupabase(schema), {
      env: { ...env, readUrl: READ_URL },
      auth: { jwks: signer.jwks },
      cacheTags: false,
      replicas: { pinMs: 2000 },
    });

    const request = (method: string) =>
      new NextRequest("https://app.test/api/customers", {
        method,
        headers: { authorization: `Bearer ${token}` },
      });

    const segment = { params: Promise.resolve({}) };

    try {
      const read = bsb.route((_request, { db }) =>
        db.customers.list({ select: ["id"] }),
      );

      const write = bsb.route((_request, { db }) =>
        db.customers.create(
          { name: "Acme", organizationId: "o1" },
          { select: ["id"] },
        ),
      );

      expect(
        (await read(request("GET"), segment)).headers.get("set-cookie"),
      ).toBeNull();

      const cookie = (await write(request("POST"), segment)).headers.get(
        "set-cookie",
      );

      expect(cookie).toMatch(
        /^__Host-bsb-primary-until=\d+; Max-Age=2; Path=\/; HttpOnly; Secure; SameSite=Lax$/,
      );

      mocks.headers = new Headers({ authorization: `Bearer ${token}` });
      mocks.setCookie.mockReset();

      const action = bsb.action({}, (_input, { db }) =>
        db.customers.create(
          { name: "Acme", organizationId: "o1" },
          { select: ["id"] },
        ),
      );

      expect(await action(undefined)).toMatchObject({ ok: true });
      expect(mocks.setCookie).toHaveBeenCalledWith(
        "__Host-bsb-primary-until",
        expect.stringMatching(/^\d+$/),
        { path: "/", maxAge: 2, httpOnly: true, secure: true, sameSite: "lax" },
      );
      expect(seen).toEqual([
        "GET abcdefghijklmnopqrst-all.supabase.co",
        "POST abcdefghijklmnopqrst.supabase.co",
        "POST abcdefghijklmnopqrst.supabase.co",
      ]);
    } finally {
      fetch.mockRestore();
    }
  });

  it("keeps the pin and flushes events when an action or route redirects after a write", async () => {
    const fetch = vi
      .spyOn(globalThis, "fetch")
      .mockImplementation(async () => Response.json([{ id: "c1" }]));

    const token = await signer.sign({ sub: USER });
    const definition = createSupabase(schema);

    const bsb = createNext(definition, {
      env: { ...env, readUrl: READ_URL },
      auth: { jwks: signer.jwks },
      cacheTags: false,
      replicas: { pinMs: 2000 },
    });

    let release = (): void => undefined;

    const writeThenRedirect = async ({
      db,
    }: Awaited<ReturnType<typeof bsb.context>>): Promise<never> => {
      await db.customers
        .create({ name: "Acme", organizationId: "o1" }, { select: ["id"] })
        .orThrow();
      definition.events.track(
        new Promise<void>((resolve) => {
          release = resolve;
        }),
      );
      redirect("/customers/c1");
    };

    try {
      mocks.headers = new Headers({ authorization: `Bearer ${token}` });
      mocks.setCookie.mockReset();
      mocks.after.mockReset();
      const action = bsb.action({}, (_input, ctx) => writeThenRedirect(ctx));

      await expect(action(undefined)).rejects.toMatchObject({
        digest: expect.stringContaining("NEXT_REDIRECT"),
      });
      expect(mocks.setCookie).toHaveBeenCalledWith(
        "__Host-bsb-primary-until",
        expect.stringMatching(/^\d+$/),
        expect.objectContaining({ maxAge: 2 }),
      );
      expect(mocks.after).toHaveBeenCalledOnce();

      release();

      mocks.setCookie.mockReset();
      mocks.after.mockReset();
      const route = bsb.route((_request, ctx) => writeThenRedirect(ctx));

      await expect(
        route(
          new NextRequest("https://app.test/api/customers", {
            method: "POST",
            headers: { authorization: `Bearer ${token}` },
          }),
          { params: Promise.resolve({}) },
        ),
      ).rejects.toMatchObject({
        digest: expect.stringContaining("NEXT_REDIRECT"),
      });
      expect(mocks.setCookie).toHaveBeenCalledWith(
        "__Host-bsb-primary-until",
        expect.stringMatching(/^\d+$/),
        expect.objectContaining({ maxAge: 2 }),
      );
      expect(mocks.after).toHaveBeenCalledOnce();

      release();
    } finally {
      fetch.mockRestore();
    }
  });
});
