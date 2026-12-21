import { NextRequest, NextResponse } from "next/server.js";
import { beforeEach, describe, expect, it, vi } from "vitest";

import type { AuthState } from "../../src/auth/resolve.ts";

import { markSessionEnded } from "../../src/auth/ended-sessions.ts";
import { createSupabase } from "../../src/core/define.ts";
import { createNext } from "../../src/next/index.ts";
import { createProxy } from "../../src/next/proxy/index.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";
import { schema } from "../fixtures/generated-camel.ts";
import { writeSession } from "../fixtures/session-cookies.ts";

const mocks = vi.hoisted(() => ({ headers: new Headers() }));

vi.mock(import("next/headers.js"), () => ({
  headers: () => Promise.resolve(mocks.headers),
  cookies: () =>
    Promise.resolve(
      // SAFETY: the proxy and getClaims only await the cookie jar.
      {
        set: () => undefined,
        getAll: () =>
          (mocks.headers.get("cookie") ?? "")
            .split("; ")
            .filter(Boolean)
            .map((pair) => ({
              name: pair.slice(0, pair.indexOf("=")),
              value: decodeURIComponent(pair.slice(pair.indexOf("=") + 1)),
            })),
      } as never,
    ),
}));

vi.mock(import("next/cache.js"), () => ({
  updateTag: () => undefined,
  revalidateTag: () => undefined,
  cacheTag: () => undefined,
  cacheLife: () => undefined,
  io: () => Promise.resolve(),
}));

const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";
const NAME = "sb-abcdefghijklmnopqrst-auth-token";
const USER = "11111111-1111-4111-8111-111111111111";

const env = {
  url: PROJECT_URL,
  publishableKey: "sb_publishable_test",
  jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
};

const signer = await createTestSigner();
const auth = vi.fn<typeof fetch>();

const bsb = createNext(createSupabase(schema), {
  env,
  auth: { jwks: signer.jwks, fetch: auth },
  prefetchJwks: false,
});

/** A session cookie whose token expires in `seconds`. */
async function expiring(seconds: number, refresh = "r-1"): Promise<string> {
  const token = await signer.sign({ sub: USER, expiresIn: seconds });

  return writeSession([], NAME, {
    access_token: token,
    refresh_token: refresh,
    expires_at: Math.floor(Date.now() / 1000) + seconds,
  })
    .map((write) => `${write.name}=${encodeURIComponent(write.value)}`)
    .join("; ");
}

function page(cookie: string, headers: Record<string, string> = {}) {
  return new NextRequest("https://app.test/dashboard", {
    headers: { "sec-fetch-dest": "document", cookie, ...headers },
  });
}

const renewed = async () =>
  Response.json({
    access_token: await signer.sign({ sub: USER }),
    refresh_token: "r-next",
    expires_in: 3600,
  });

/** Runs the proxy and returns the response with the auth it resolved. */
async function run(
  request: NextRequest,
  options: Parameters<typeof bsb.proxy>[1] = {},
) {
  let seen: AuthState | undefined;

  const response = await bsb.proxy(request, {
    ...options,
    after: (_response, state) => {
      seen = state;
    },
  });

  return { response, auth: seen };
}

beforeEach(() => {
  auth.mockReset();
  auth.mockImplementation(renewed);
});

describe("createProxy", () => {
  it("hands after the request and answers from the session runtime", async () => {
    let seen: NextRequest | undefined;

    const proxy = createProxy(createSupabase(schema), {
      env,
      auth: { jwks: signer.jwks, fetch: auth },
      prefetchJwks: false,
      after: (_response, _state, request) => {
        seen = request;
      },
    });

    const request = page(await expiring(3600));
    const response = await proxy(request);

    expect(response.status).toBeLessThan(400);
    expect(seen).toBe(request);
  });
});

describe("proxy fast path", () => {
  it.each([
    { "next-router-prefetch": "1" },
    { "next-router-segment-prefetch": "/_tree" },
    { "x-middleware-prefetch": "1" },
    { purpose: "prefetch" },
    { "sec-purpose": "prefetch;prerender" },
  ])("refreshes an expiring cookie on a prefetch with %o", async (headers) => {
    const { response } = await run(
      page(await expiring(20, `r-${Object.keys(headers)[0]!}`), headers),
    );

    expect(auth).toHaveBeenCalledOnce();
    expect(response.headers.getSetCookie().join("\n")).toContain(NAME);
  });

  it("refreshes the same expiring cookie on a page load", async () => {
    const { response } = await run(page(await expiring(20, "r-page")));

    expect(auth).toHaveBeenCalledOnce();
    expect(response.headers.getSetCookie().join("\n")).toContain(NAME);
  });

  it("verifies locally outside the refresh skew and refreshes inside it", async () => {
    const cookie = await expiring(30, "r-skew");
    const outside = await run(page(cookie), { leeway: 10 });

    expect(auth).not.toHaveBeenCalled();
    expect(outside.auth).toMatchObject({ kind: "user" });

    await run(page(cookie), { leeway: 60 });

    expect(auth).toHaveBeenCalledOnce();
  });

  it("keeps the session when another request already rotated the token", async () => {
    auth.mockImplementation(async () =>
      Response.json(
        { code: 400, error_code: "refresh_token_already_used" },
        { status: 400 },
      ),
    );

    const { response, auth: state } = await run(
      page(await expiring(20, "r-raced")),
    );

    expect(auth).toHaveBeenCalledOnce();
    expect(state).toMatchObject({ kind: "user", user: { id: USER } });
    expect(
      response.headers
        .getSetCookie()
        .some((value) => value.includes("Max-Age=0")),
    ).toBe(false);
  });

  it("checks for an ended session on document loads only", async () => {
    auth.mockImplementation(async () => Response.json({ id: USER }));
    const cookie = await expiring(3600);

    await run(page(cookie, { "sec-fetch-dest": "empty", rsc: "1" }), {
      verifySession: true,
    });
    await run(page(cookie, { "next-router-prefetch": "1" }), {
      verifySession: true,
    });

    expect(auth).not.toHaveBeenCalled();

    await run(page(cookie), { verifySession: true });

    expect(auth).toHaveBeenCalledOnce();
  });

  it("leaves the ended-session check to bsb.currentUser() with verifySession bootstrap", async () => {
    auth.mockImplementation(async () => Response.json({ id: USER }));

    const { auth: state } = await run(page(await expiring(3600)), {
      verifySession: "bootstrap",
    });

    expect(auth).not.toHaveBeenCalled();
    expect(state).toMatchObject({ kind: "user", user: { id: USER } });
  });

  it("clears the cookies of a session bsb.currentUser() found ended", async () => {
    const token = await signer.sign({ sub: USER, expiresIn: 3600 });

    const cookie = writeSession([], NAME, {
      access_token: token,
      refresh_token: "r-ended",
      expires_at: Math.floor(Date.now() / 1000) + 3600,
    })
      .map((write) => `${write.name}=${encodeURIComponent(write.value)}`)
      .join("; ");

    markSessionEnded(token, "banned");

    const { response, auth: state } = await run(page(cookie), {
      verifySession: "bootstrap",
    });

    expect(auth).not.toHaveBeenCalled();
    expect(state).toMatchObject({ kind: "none" });
    expect(response.headers.getSetCookie().join("\n")).toContain(NAME);
    expect(response.headers.get("x-middleware-set-cookie")).toContain(
      "Expires=Thu, 01 Jan 1970",
    );
  });

  it("hands refreshed cookies to the render through x-middleware-set-cookie", async () => {
    const { response } = await run(page(await expiring(20, "r-render")));

    expect(response.headers.get("x-middleware-set-cookie")).toContain(NAME);
  });

  it("reports each phase that ran in Server-Timing", async () => {
    const { response } = await run(page(await expiring(20, "r-timing")), {
      serverTiming: true,
    });

    const names = (response.headers.get("server-timing") ?? "")
      .split(", ")
      .map((entry) => entry.split(";")[0]);

    expect(names).toEqual(
      expect.arrayContaining([
        "bsb-proxy",
        "bsb-auth",
        "bsb-parse",
        "bsb-refresh",
        "bsb-verify",
      ]),
    );
    expect(names).not.toContain("bsb-ended");
  });
});

describe("before and protect", () => {
  it("runs protect on the request when before passes it on", async () => {
    const protect = vi.fn(() => undefined);

    await run(page(await expiring(3600, "r-before-1")), { protect });

    expect(protect).toHaveBeenCalledOnce();
  });

  it("skips protect when before redirects, because the target passes through the proxy again", async () => {
    const protect = vi.fn(() => Response.redirect("https://app.test/login"));

    const { response } = await run(page(await expiring(3600, "r-before-2")), {
      before: () => Response.redirect("https://app.test/nl/dashboard"),
      protect,
    });

    expect(protect).not.toHaveBeenCalled();
    expect(response.headers.get("location")).toBe(
      "https://app.test/nl/dashboard",
    );
  });

  it("skips rewriting x-middleware-request-* when before already set override headers and nothing is forwarded", async () => {
    const deleted: string[] = [];

    const { response } = await run(
      page(await expiring(3600, "r-intl-fresh"), { "accept-language": "nl" }),
      {
        before: (request) => {
          const headers = new Headers(request.headers);
          headers.set("x-next-intl-locale", "nl");

          const early = NextResponse.rewrite(
            new URL("/nl/dashboard", request.url),
            { request: { headers } },
          );

          const originalDelete = early.headers.delete.bind(early.headers);

          vi.spyOn(early.headers, "delete").mockImplementation((name) => {
            deleted.push(name);
            originalDelete(name);
          });

          return early;
        },
      },
    );

    expect(response.headers.get("x-middleware-rewrite")).toBe(
      "https://app.test/nl/dashboard",
    );
    expect(
      response.headers.get("x-middleware-request-x-next-intl-locale"),
    ).toBe("nl");
    expect(
      deleted.filter((name) => name.startsWith("x-middleware-request-")),
    ).toEqual([]);
  });

  it("still forwards mutated request.headers when before returns a plain rewrite without override headers", async () => {
    const { response } = await run(page(await expiring(3600, "r-mutated")), {
      before: (request) => {
        request.headers.set("x-portal-path", "/quote/1");

        return NextResponse.rewrite(new URL("/nl/dashboard", request.url));
      },
    });

    expect(response.headers.get("x-middleware-override-headers")).toContain(
      "x-portal-path",
    );
    expect(response.headers.get("x-middleware-request-x-portal-path")).toBe(
      "/quote/1",
    );
  });
});

describe("proxy refresh policy", () => {
  it.each([
    { "next-router-prefetch": "1" },
    { "next-router-segment-prefetch": "/_tree" },
    { "x-middleware-prefetch": "1" },
    { purpose: "prefetch" },
    { "sec-purpose": "prefetch;prerender" },
  ])(
    'skips refreshing an expiring cookie on prefetch %o with refresh: "navigation"',
    async (headers) => {
      const { response, auth: state } = await run(
        page(await expiring(20, `r-nav-${Object.keys(headers)[0]!}`), headers),
        { refresh: "navigation" },
      );

      expect(auth).not.toHaveBeenCalled();
      expect(response.headers.getSetCookie()).toEqual([]);
      expect(state).toMatchObject({ kind: "user", user: { id: USER } });
    },
  );

  it('returns expired without calling Auth for an already-expired prefetch under refresh: "navigation"', async () => {
    const { response, auth: state } = await run(
      page(await expiring(-10, "r-nav-expired"), { "sec-purpose": "prefetch" }),
      { refresh: "navigation" },
    );

    expect(auth).not.toHaveBeenCalled();
    expect(response.headers.getSetCookie()).toEqual([]);
    expect(state).toEqual({ kind: "none", reason: "expired" });
  });

  it('still refreshes document loads and client navigations under refresh: "navigation"', async () => {
    const doc = await run(page(await expiring(20, "r-nav-doc")), {
      refresh: "navigation",
    });

    expect(auth).toHaveBeenCalledOnce();
    expect(doc.response.headers.getSetCookie().join("\n")).toContain(NAME);

    auth.mockClear();

    const rsc = await run(
      page(await expiring(20, "r-nav-rsc"), {
        "sec-fetch-dest": "empty",
        rsc: "1",
      }),
      { refresh: "navigation" },
    );

    expect(auth).toHaveBeenCalledOnce();
    expect(rsc.response.headers.getSetCookie().join("\n")).toContain(NAME);
  });
});

describe("session memo", () => {
  it("seeds the memo with a refreshed token, so the render never verifies it", async () => {
    let issued = "";
    auth.mockImplementation(async () => {
      issued = await signer.sign({ sub: USER });

      return Response.json({
        access_token: issued,
        refresh_token: "r-next",
        expires_in: 3600,
      });
    });

    await run(page(await expiring(20, "r-seed")));

    const { hits, misses } = bsb.sessions.stats();

    const snapshot = await bsb.snapshot(
      new Request("https://app.test/", {
        headers: { authorization: `Bearer ${issued}` },
      }),
    );

    expect(snapshot).toMatchObject({ userId: USER });
    expect(bsb.sessions.stats()).toMatchObject({ hits: hits + 1, misses });
  });

  it("evicts a user's sessions on evictSession", async () => {
    const token = await signer.sign({ sub: USER });

    const request = new Request("https://app.test/", {
      headers: { authorization: `Bearer ${token}` },
    });

    await bsb.snapshot(request);
    await bsb.evictSession(USER);
    await vi.waitFor(() => {
      expect(bsb.sessions.stats().size).toBe(0);
    });

    const { misses } = bsb.sessions.stats();
    await bsb.snapshot(request);

    expect(bsb.sessions.stats().misses).toBe(misses + 1);
  });

  it("getClaims verifies a request's token once across scopes", async () => {
    const token = await signer.sign({ sub: USER });
    mocks.headers = new Headers({ authorization: `Bearer ${token}` });
    const { misses } = bsb.sessions.stats();

    const [first, second] = await Promise.all([
      bsb.getClaims(),
      bsb.getClaims(),
    ]);

    expect(first).toMatchObject({ userId: USER });
    expect(second).toMatchObject({ userId: USER });
    expect(bsb.sessions.stats().misses).toBe(misses + 1);

    mocks.headers = new Headers();
  });
});
