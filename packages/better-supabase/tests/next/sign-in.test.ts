import { beforeEach, describe, expect, it, vi } from "vitest";

import { authErrorKind } from "../../src/auth/error-kind.ts";
import { resolveAuth } from "../../src/auth/resolve.ts";
import { ssrSession } from "../../src/auth/session.ts";
import { createSupabase } from "../../src/core/define.ts";
import { createNext, postAuthPath } from "../../src/next/index.ts";
import { createAuthFlows } from "../../src/next/sign-in.ts";
import { createServer } from "../../src/server/server.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";
import { schema } from "../fixtures/generated-camel.ts";

interface Written {
  readonly value: string;
  readonly options: Record<string, unknown>;
}

const mocks = vi.hoisted(() => ({
  jar: new Map<string, Written>(),
  requestCookies: "",
  scope: new Map<unknown, Map<string, unknown>>(),
  /** Server Actions and route handlers run outside React's request cache. */
  cacheOff: false,
  updateTag: vi.fn<(tag: string) => undefined>(),
}));

vi.mock(import("react"), async (original) => ({
  ...(await original()),
  // React's request-scoped cache: one entry per function and arguments until
  // the test starts the next request.
  cache: ((fn: (...args: unknown[]) => unknown) =>
    (...args: unknown[]) => {
      if (mocks.cacheOff) {
        return fn(...args);
      }

      const entries = mocks.scope.get(fn) ?? new Map<string, unknown>();
      mocks.scope.set(fn, entries);
      const key = JSON.stringify(args);

      if (!entries.has(key)) {
        entries.set(key, fn(...args));
      }

      return entries.get(key);
    }) as never,
}));

vi.mock(import("next/headers.js"), () => ({
  headers: () =>
    Promise.resolve(
      new Headers(
        mocks.requestCookies === "" ? {} : { cookie: mocks.requestCookies },
      ),
    ),
  cookies: () =>
    Promise.resolve(
      // SAFETY: the auth flows read only getAll and set from the cookie jar.
      {
        getAll: () =>
          [...mocks.jar].map(([name, { value }]) => ({ name, value })),
        set: (
          name: string,
          value: string,
          options: Record<string, unknown>,
        ) => {
          if (options["maxAge"] === 0) {
            mocks.jar.delete(name);
          } else {
            mocks.jar.set(name, { value, options });
          }
        },
      } as never,
    ),
}));

vi.mock(import("next/cache.js"), () => ({
  updateTag: mocks.updateTag,
  revalidateTag: () => undefined,
  cacheTag: () => undefined,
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
const OTHER = "22222222-2222-4222-8222-222222222222";
const signer = await createTestSigner();

type Fetch = typeof globalThis.fetch;

function tokens(accessToken: string, factors: unknown[] = []): Response {
  return Response.json({
    access_token: accessToken,
    refresh_token: "r1",
    expires_in: 3600,
    user: { id: USER, factors },
  });
}

function callsOf(
  fetch: ReturnType<typeof vi.fn<Fetch>>,
): {
  readonly url: string;
  readonly body: unknown;
  readonly headers: Record<string, string>;
}[] {
  return fetch.mock.calls.map(([input, init]) => ({
    url: String(input),
    body: typeof init?.body === "string" ? JSON.parse(init.body) : undefined,
    headers: Object.fromEntries(new Headers(init?.headers)),
  }));
}

/** The PKCE verifier cookies auth-js keeps through `@supabase/ssr`. */
function verifierCookies(): string[] {
  return [...mocks.jar.keys()].filter((name) =>
    name.endsWith("-code-verifier"),
  );
}

async function challengeOf(verifier: unknown): Promise<string> {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(String(verifier)),
  );

  return Buffer.from(new Uint8Array(digest)).toString("base64url");
}

function bodyOf(
  fetch: ReturnType<typeof vi.fn<Fetch>>,
  index: number,
): Record<string, unknown> {
  // SAFETY: Auth requests send JSON objects.
  return (callsOf(fetch)[index]?.body ?? {}) as Record<string, unknown>;
}

function setup(
  handler: (url: string) => Response | Promise<Response>,
  extra: {
    readonly cookieScopes?: readonly { readonly domain: string }[];
  } = {},
) {
  const fetch = vi.fn<Fetch>(async (input) => handler(String(input)));
  const betterSupabase = createSupabase(schema);
  const options = { env, auth: { jwks: signer.jwks, fetch } };
  const server = createServer(betterSupabase, options);

  const bsb = createNext(betterSupabase, {
    ...options,
    ...extra,
    server,
    tenant: () => "org-1",
  });

  return { bsb, server, fetch };
}

/** Starts a new request carrying the cookies written so far. */
function nextRequest(): void {
  mocks.scope.clear();
  mocks.requestCookies = [...mocks.jar]
    .map(([name, { value }]) => `${name}=${encodeURIComponent(value)}`)
    .join("; ");
}

async function sessionToken(): Promise<string | undefined> {
  const cookies = [...mocks.jar].map(([name, { value }]) => ({ name, value }));

  return (await ssrSession(cookies, NAME))?.access_token;
}

describe("auth flows", () => {
  beforeEach(() => {
    mocks.jar.clear();
    mocks.requestCookies = "";
    mocks.scope.clear();
    mocks.cacheOff = false;
    mocks.updateTag.mockClear();
  });

  it("signs in, writes the session, stores it for the render and checks next", async () => {
    const token = await signer.sign({ sub: USER });
    const { bsb, fetch } = setup(() => tokens(token));

    const signed = await createAuthFlows(bsb).signInWithPassword(
      { email: "a@b.test", password: "pw", next: "//evil.test" },
      { fallback: "/en" },
    );

    expect(signed).toEqual({
      ok: true,
      data: {
        redirectTo: "/en",
        mfa: false,
        user: expect.objectContaining({ id: USER, role: "authenticated" }),
      },
      error: null,
    });
    expect(fetch).toHaveBeenCalledOnce();
    expect(callsOf(fetch)[0]).toMatchObject({
      url: `${PROJECT_URL}/auth/v1/token?grant_type=password`,
      body: { email: "a@b.test", password: "pw" },
    });
    expect(await sessionToken()).toBe(token);

    const before = bsb.sessions.stats();

    const snapshot = await bsb.snapshot(
      new Request("https://app.test/", {
        headers: { authorization: `Bearer ${token}` },
      }),
    );

    expect(snapshot?.userId).toBe(USER);
    expect(bsb.sessions.stats().misses).toBe(before.misses);
    expect(bsb.sessions.stats().hits).toBe(before.hits + 1);
  });

  it("keeps signInWithPassword as the same flow", async () => {
    const token = await signer.sign({ sub: USER });
    const { bsb } = setup(() => tokens(token));

    const signed = await createAuthFlows(bsb).signInWithPassword({
      email: "a@b.test",
      password: "pw",
      next: "/inbox?tab=1",
    });

    expect(signed.data?.redirectTo).toBe("/inbox?tab=1");
    expect(await sessionToken()).toBe(token);
  });

  it("rejects every next that could leave the origin", async () => {
    const token = await signer.sign({ sub: USER });
    const { bsb } = setup(() => tokens(token));

    for (const next of [
      "https://evil.test",
      "//evil.test",
      "/\\evil.test",
      "/ok\nevil",
      null,
    ]) {
      const signed = await createAuthFlows(bsb).signInWithPassword(
        { email: "a@b.test", password: "pw", next },
        { fallback: "/home" },
      );

      expect(signed.data?.redirectTo).toBe("/home");
    }
  });

  it("maps Auth errors without Auth's message and writes nothing", async () => {
    const answers: Response[] = [
      Response.json(
        { error_code: "invalid_credentials", msg: "Invalid login credentials" },
        { status: 400 },
      ),
      Response.json(
        { error_code: "over_request_rate_limit", msg: "slow down" },
        { status: 429 },
      ),
      Response.json({ msg: "boom" }, { status: 502 }),
      new Response("not json", { status: 400 }),
      Response.json({ msg: "pending" }),
    ];

    const { bsb } = setup(() => answers.shift() ?? Response.error());
    const results = [];

    for (let index = 0; index < 5; index += 1) {
      results.push(
        await createAuthFlows(bsb).signInWithPassword({
          email: "a@b.test",
          password: "no",
        }),
      );
    }

    expect(results.map((result) => result.error)).toMatchObject([
      { kind: "unauthorized", code: "invalid_credentials" },
      { kind: "rate_limited", code: "over_request_rate_limit" },
      { kind: "network" },
      { kind: "unauthorized" },
      { kind: "unauthorized", code: "no_session" },
    ]);

    for (const result of results) {
      expect(result.error?.message).not.toMatch(/Invalid|slow|boom|pending/);
    }

    expect(mocks.jar.size).toBe(0);
  });

  it("reports network failures and timeouts", async () => {
    const thrown = setup(() => {
      throw new TypeError("connect ECONNREFUSED");
    });

    expect(
      (
        await createAuthFlows(thrown.bsb).signInWithPassword({
          email: "a@b.test",
          password: "pw",
        })
      ).error,
    ).toMatchObject({ kind: "network", message: "connect ECONNREFUSED" });

    const odd = setup(() => Promise.reject("down"));

    expect(
      (
        await createAuthFlows(odd.bsb).signInWithPassword({
          email: "a@b.test",
          password: "pw",
        })
      ).error,
    ).toMatchObject({ kind: "network" });

    const fetch = vi.fn<Fetch>(
      async (_input, init) =>
        new Promise<Response>((_resolve, reject) => {
          init?.signal?.addEventListener("abort", () => {
            reject(new Error("aborted"));
          });
        }),
    );

    const slow = createNext(createSupabase(schema), {
      env,
      auth: { jwks: signer.jwks, fetch, refreshTimeoutMs: 1 },
    });

    expect(
      (
        await createAuthFlows(slow).signInWithPassword({
          email: "a@b.test",
          password: "pw",
        })
      ).error,
    ).toMatchObject({ kind: "timeout" });
  });

  it("refuses a session whose token does not verify", async () => {
    const other = await createTestSigner();
    const token = await other.sign({ sub: USER });
    const { bsb } = setup(() => tokens(token));

    const signed = await createAuthFlows(bsb).signInWithPassword({
      email: "a@b.test",
      password: "pw",
    });

    expect(signed).toMatchObject({
      ok: false,
      error: { kind: "unauthorized" },
    });
    expect(mocks.jar.size).toBe(0);
  });

  it("forwards the caller's IP with the secret key", async () => {
    const token = await signer.sign({ sub: USER });
    const fetch = vi.fn<Fetch>(async () => tokens(token));

    const bsb = createNext(createSupabase(schema), {
      env: { ...env, secretKey: "sb_secret_test" },
      auth: { jwks: signer.jwks, fetch, clientIp: () => "203.0.113.9" },
    });

    await createAuthFlows(bsb).signInWithPassword({
      email: "a@b.test",
      password: "pw",
    });

    expect(callsOf(fetch)[0]?.headers).toMatchObject({
      apikey: "sb_secret_test",
      "sb-forwarded-for": "203.0.113.9",
    });
  });

  it("reads before sign-in and after it in the same request", async () => {
    const token = await signer.sign({
      sub: USER,
      app_metadata: { tenant_id: "org-1" },
    });

    const { bsb } = setup(() => tokens(token));

    expect(await bsb.getClaims()).toBeNull();
    expect((await bsb.claims()).kind).toBe("none");
    expect((await bsb.context()).auth.kind).toBe("none");
    expect((await bsb.context({ tenant: "org-1" })).auth.kind).toBe("none");

    const signed = await createAuthFlows(bsb).signInWithPassword({
      email: "a@b.test",
      password: "pw",
    });

    expect((await bsb.getClaims())?.userId).toBe(USER);
    expect(await bsb.claims()).toMatchObject({
      kind: "user",
      user: { id: USER },
    });
    expect((await bsb.context()).auth.kind).toBe("user");
    expect((await bsb.context({ tenant: "org-1" })).auth).toMatchObject({
      kind: "user",
      user: { id: USER },
    });

    // Plain data only: the token stays in the cookie and on the request's reads.
    expect(Object.keys(signed.data ?? {})).toEqual([
      "redirectTo",
      "mfa",
      "user",
    ]);
    expect(structuredClone(signed.data?.user)).toMatchObject({
      id: USER,
      appMetadata: { tenant_id: "org-1" },
    });
  });

  it("reads the jar in a Server Action, where React's cache is off", async () => {
    const token = await signer.sign({ sub: USER });

    const { bsb } = setup((url) =>
      url.includes("logout")
        ? new Response(null, { status: 204 })
        : tokens(token),
    );

    mocks.cacheOff = true;

    expect(await bsb.getClaims()).toBeNull();

    await createAuthFlows(bsb).signInWithPassword({
      email: "a@b.test",
      password: "pw",
    });

    expect((await bsb.getClaims())?.userId).toBe(USER);
    expect((await bsb.context({ tenant: "org-1" })).auth.kind).toBe("user");

    await createAuthFlows(bsb).signOut();

    expect(await bsb.getClaims()).toBeNull();
    expect((await bsb.claims()).kind).toBe("none");
  });

  it("resolves once for a render that never commits", async () => {
    const token = await signer.sign({ sub: USER });
    const { bsb, server } = setup(() => tokens(token));

    await createAuthFlows(bsb).signInWithPassword({
      email: "a@b.test",
      password: "pw",
    });
    nextRequest();

    const resolve = vi.spyOn(server, "resolve");
    const [first, second] = await Promise.all([bsb.claims(), bsb.claims()]);

    await bsb.context();
    await bsb.context({ tenant: "org-1" });
    await bsb.getClaims();

    expect(first).toBe(second);
    expect(first.kind).toBe("user");
    expect(resolve).toHaveBeenCalledOnce();
  });

  it("signs out on the Auth server first, then clears the cookies", async () => {
    const token = await signer.sign({ sub: USER });
    const order: string[] = [];

    const { bsb, fetch } = setup(
      (url) => {
        order.push(url.includes("logout") ? "logout" : "grant");

        return url.includes("logout")
          ? new Response(null, { status: 204 })
          : tokens(token);
      },
      { cookieScopes: [{ domain: ".old.test" }] },
    );

    await createAuthFlows(bsb).signInWithPassword({
      email: "a@b.test",
      password: "pw",
    });
    nextRequest();

    expect((await bsb.claims()).kind).toBe("user");

    const signedOut = await createAuthFlows(bsb).signOut({
      scope: "global",
      next: "/bye",
    });

    expect(signedOut).toEqual({
      ok: true,
      data: { redirectTo: "/bye", mfa: false, user: null },
      error: null,
    });
    expect(order).toEqual(["grant", "logout"]);
    expect(callsOf(fetch)[1]).toMatchObject({
      url: `${PROJECT_URL}/auth/v1/logout?scope=global`,
      headers: { authorization: `Bearer ${token}` },
    });
    expect(await sessionToken()).toBeUndefined();
    expect(mocks.updateTag).toHaveBeenCalledWith(expect.stringContaining(USER));
    expect(await bsb.getClaims()).toBeNull();
    expect((await bsb.claims()).kind).toBe("none");
    expect((await bsb.context({ tenant: "org-1" })).auth.kind).toBe("none");
    // A bearer check in this process refuses the ended session at once.
    expect(
      await resolveAuth(
        new Request("https://api.test/", {
          headers: { authorization: `Bearer ${token}` },
        }),
        {
          env: {
            url: PROJECT_URL,
            publishableKey: "pk",
            jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
          },
          jwks: signer.jwks,
          verifyBearerSession: true,
          fetch: () => Promise.reject(new Error("no Auth call")),
        },
      ),
    ).toMatchObject({ reason: "session_not_found" });
  });

  it("treats a session Auth already ended as signed out", async () => {
    const token = await signer.sign({ sub: USER });

    const { bsb } = setup((url) =>
      url.includes("logout")
        ? Response.json({ error_code: "session_not_found" }, { status: 404 })
        : tokens(token),
    );

    await createAuthFlows(bsb).signInWithPassword({
      email: "a@b.test",
      password: "pw",
    });
    nextRequest();

    expect((await createAuthFlows(bsb).signOut()).ok).toBe(true);
    expect(await sessionToken()).toBeUndefined();
  });

  it("keeps the cookies when the revoke fails", async () => {
    const token = await signer.sign({ sub: USER });

    const { bsb } = setup((url) =>
      url.includes("logout")
        ? new Response(null, { status: 503 })
        : tokens(token),
    );

    await createAuthFlows(bsb).signInWithPassword({
      email: "a@b.test",
      password: "pw",
    });
    nextRequest();

    expect((await createAuthFlows(bsb).signOut()).error).toMatchObject({
      kind: "network",
    });
    expect(await sessionToken()).toBe(token);
  });

  it("keeps this session when signing out the others", async () => {
    const token = await signer.sign({ sub: USER });

    const { bsb, fetch } = setup((url) =>
      url.includes("logout")
        ? new Response(null, { status: 204 })
        : tokens(token),
    );

    await createAuthFlows(bsb).signInWithPassword({
      email: "a@b.test",
      password: "pw",
    });
    nextRequest();

    const kept = await createAuthFlows(bsb).signOut({ scope: "others" });

    expect(kept.data).toMatchObject({
      redirectTo: "/",
      mfa: false,
      user: { id: USER },
    });
    expect(callsOf(fetch)[1]?.url).toContain("scope=others");
    expect(await sessionToken()).toBe(token);
    expect((await bsb.getClaims())?.userId).toBe(USER);
    // The other sessions' tokens stay valid, so their memo entries and tags go.
    expect(mocks.updateTag).toHaveBeenCalledWith(expect.stringContaining(USER));
  });

  it("signs out a signed-out caller without calling Auth", async () => {
    const { bsb, fetch } = setup(() => Response.error());

    expect((await createAuthFlows(bsb).signOut()).data).toEqual({
      redirectTo: "/",
      mfa: false,
      user: null,
    });
    expect(fetch).not.toHaveBeenCalled();
  });

  it("verifies a token_hash and an emailed code", async () => {
    const token = await signer.sign({ sub: USER });
    const { bsb, fetch } = setup(() => tokens(token));

    const linked = await createAuthFlows(bsb).verifyOtp({
      type: "magiclink",
      tokenHash: "hash",
      next: "/welcome",
    });

    const coded = await createAuthFlows(bsb).verifyOtp({
      type: "email",
      email: "a@b.test",
      token: "123456",
    });

    expect(linked.data?.redirectTo).toBe("/welcome");
    expect(coded.data?.redirectTo).toBe("/");
    expect((await bsb.getClaims())?.userId).toBe(USER);
    expect(callsOf(fetch).map((call) => [call.url, call.body])).toMatchObject([
      [
        `${PROJECT_URL}/auth/v1/verify`,
        { type: "magiclink", token_hash: "hash" },
      ],
      [
        `${PROJECT_URL}/auth/v1/verify`,
        { type: "email", email: "a@b.test", token: "123456" },
      ],
    ]);
    expect(await sessionToken()).toBe(token);
  });

  it("replaces the session a link lands on instead of merging it", async () => {
    const first = await signer.sign({ sub: USER });
    const second = await signer.sign({ sub: OTHER });
    const answers = [tokens(first), tokens(second)];
    const { bsb } = setup(() => answers.shift() ?? Response.error());

    await createAuthFlows(bsb).signInWithPassword({
      email: "a@b.test",
      password: "pw",
    });
    nextRequest();

    const verified = await createAuthFlows(bsb).verifyOtp({
      type: "invite",
      tokenHash: "h",
    });

    expect(verified.ok).toBe(true);
    expect((await bsb.getClaims())?.userId).toBe(OTHER);
    expect(await sessionToken()).toBe(second);
    expect(await bsb.claims()).toMatchObject({ user: { id: OTHER } });
  });

  it("starts OAuth with a PKCE verifier cookie and exchanges the code once", async () => {
    const token = await signer.sign({ sub: USER });
    const { bsb, fetch } = setup(() => tokens(token));

    const { url } = await createAuthFlows(bsb).signInWithOAuth({
      provider: "github",
      redirectTo: "https://app.test/auth/callback",
      next: "/projects",
      scopes: "read:user",
      queryParams: { prompt: "consent", code_challenge: "forged" },
    });

    const target = new URL(url);

    expect(target.origin + target.pathname).toBe(
      `${PROJECT_URL}/auth/v1/authorize`,
    );
    expect(Object.fromEntries(target.searchParams)).toMatchObject({
      provider: "github",
      redirect_to: "https://app.test/auth/callback?next=%2Fprojects",
      code_challenge_method: "s256",
      scopes: "read:user",
      prompt: "consent",
    });
    expect(target.searchParams.get("code_challenge")).not.toBe("forged");
    expect(verifierCookies()).not.toEqual([]);

    nextRequest();

    const exchanged = await createAuthFlows(bsb).exchangeCodeForSession({
      code: "c1",
      next: "/projects",
    });

    expect(exchanged.data?.redirectTo).toBe("/projects");
    expect(callsOf(fetch)[0]).toMatchObject({
      url: `${PROJECT_URL}/auth/v1/token?grant_type=pkce`,
      body: { auth_code: "c1" },
    });
    expect(await challengeOf(bodyOf(fetch, 0)["code_verifier"])).toBe(
      target.searchParams.get("code_challenge"),
    );
    expect(await sessionToken()).toBe(token);

    nextRequest();

    const replayed = await createAuthFlows(bsb).exchangeCodeForSession({
      code: "c1",
    });

    expect(replayed.error).toMatchObject({ kind: "unauthorized" });
    expect(fetch).toHaveBeenCalledOnce();
  });

  it("drops an unsafe next from the OAuth callback", async () => {
    const { bsb } = setup(() => Response.error());

    const { url } = await createAuthFlows(bsb).signInWithOAuth({
      provider: "google",
      redirectTo: "https://app.test/auth/callback",
      next: "https://evil.test",
    });

    expect(new URL(url).searchParams.get("redirect_to")).toBe(
      "https://app.test/auth/callback",
    );
  });

  it("passes a failed exchange through", async () => {
    const { bsb } = setup(() =>
      Response.json({ error_code: "flow_state_expired" }, { status: 400 }),
    );

    await createAuthFlows(bsb).signInWithOAuth({
      provider: "github",
      redirectTo: "https://app.test/cb",
    });

    const exchanged = await createAuthFlows(bsb).exchangeCodeForSession({
      code: "old",
    });

    expect(exchanged.error).toMatchObject({ code: "flow_state_expired" });
  });

  it("verifies MFA and commits the aal2 session", async () => {
    const factors = [{ id: "f1", status: "verified" }];
    const aal1 = await signer.sign({ sub: USER, aal: "aal1" });
    const aal2 = await signer.sign({ sub: USER, aal: "aal2" });

    const { bsb, fetch } = setup((url) => {
      if (url.endsWith("/challenge")) {
        return Response.json({ id: "ch1", type: "totp" });
      }

      return tokens(url.endsWith("/verify") ? aal2 : aal1, factors);
    });

    const signed = await createAuthFlows(bsb).signInWithPassword({
      email: "a@b.test",
      password: "pw",
    });

    expect(signed.data?.mfa).toBe(true);

    const verified = await createAuthFlows(bsb).verifyMfa({
      factorId: "f1",
      code: "123456",
      next: "/secure",
    });

    expect(verified).toMatchObject({
      ok: true,
      data: { redirectTo: "/secure", mfa: false },
    });
    expect(callsOf(fetch).slice(1)).toMatchObject([
      {
        url: `${PROJECT_URL}/auth/v1/factors/f1/challenge`,
        headers: { authorization: `Bearer ${aal1}` },
      },
      {
        url: `${PROJECT_URL}/auth/v1/factors/f1/verify`,
        body: { challenge_id: "ch1", code: "123456" },
        headers: { authorization: `Bearer ${aal1}` },
      },
    ]);
    expect(await sessionToken()).toBe(aal2);
    expect((await bsb.getClaims())?.claims["aal"]).toBe("aal2");
  });

  it("refuses MFA without a session", async () => {
    const { bsb, fetch } = setup(() => Response.error());

    expect(
      (await createAuthFlows(bsb).verifyMfa({ factorId: "f1", code: "1" }))
        .error,
    ).toMatchObject({ kind: "unauthorized" });
    expect(fetch).not.toHaveBeenCalled();
  });

  it("passes a failed challenge through", async () => {
    const token = await signer.sign({ sub: USER });

    const { bsb } = setup((url) =>
      url.endsWith("/challenge")
        ? Response.json({ error_code: "mfa_factor_not_found" }, { status: 404 })
        : tokens(token),
    );

    await createAuthFlows(bsb).signInWithPassword({
      email: "a@b.test",
      password: "pw",
    });

    expect(
      (await createAuthFlows(bsb).verifyMfa({ factorId: "f1", code: "1" }))
        .error,
    ).toMatchObject({ code: "mfa_factor_not_found" });
  });

  const CALLBACK = "https://app.test/auth/callback";

  it("emails a magic link with a PKCE challenge and exchanges its code", async () => {
    const token = await signer.sign({ sub: USER, email: "a@b.test" });

    const { bsb, fetch } = setup((url) =>
      url.includes("/otp") ? Response.json({}) : tokens(token),
    );

    const sent = await createAuthFlows(bsb).signInWithOtp({
      email: "a@b.test",
      redirectTo: CALLBACK,
      next: "/projects",
      data: { name: "A" },
    });

    expect(sent).toEqual({ ok: true, data: null, error: null });
    expect(verifierCookies()).not.toEqual([]);
    expect(callsOf(fetch)[0]).toMatchObject({
      url: `${PROJECT_URL}/auth/v1/otp?redirect_to=${encodeURIComponent(`${CALLBACK}?next=%2Fprojects`)}`,
      body: {
        email: "a@b.test",
        create_user: true,
        data: { name: "A" },
        code_challenge_method: "s256",
      },
    });
    expect(await sessionToken()).toBeUndefined();

    nextRequest();

    const exchanged = await createAuthFlows(bsb).exchangeCodeForSession({
      code: "c1",
      next: "/projects",
    });

    expect(exchanged.data).toMatchObject({
      redirectTo: "/projects",
      user: { id: USER, email: "a@b.test" },
    });
    expect(bodyOf(fetch, 1)).toMatchObject({ auth_code: "c1" });
    expect(await challengeOf(bodyOf(fetch, 1)["code_verifier"])).toBe(
      bodyOf(fetch, 0)["code_challenge"],
    );
    expect(await sessionToken()).toBe(token);
  });

  it("resets a password through a code the raw verifier exchanges", async () => {
    const token = await signer.sign({ sub: USER });

    const { bsb, fetch } = setup((url) =>
      url.includes("/recover") ? Response.json({}) : tokens(token),
    );

    const sent = await createAuthFlows(bsb).resetPasswordForEmail({
      email: "a@b.test",
      redirectTo: `${CALLBACK}?type=recovery`,
      next: "//evil.test",
    });

    expect(sent.ok).toBe(true);
    expect(callsOf(fetch)[0]).toMatchObject({
      url: `${PROJECT_URL}/auth/v1/recover?redirect_to=${encodeURIComponent(`${CALLBACK}?type=recovery`)}`,
      body: { email: "a@b.test", code_challenge_method: "s256" },
    });

    nextRequest();

    const exchanged = await createAuthFlows(bsb).exchangeCodeForSession({
      code: "r1",
    });

    expect(exchanged.ok).toBe(true);
    expect(bodyOf(fetch, 1)).toMatchObject({ auth_code: "r1" });
    expect(await challengeOf(bodyOf(fetch, 1)["code_verifier"])).toBe(
      bodyOf(fetch, 0)["code_challenge"],
    );
    expect(await sessionToken()).toBe(token);
  });

  it("signs up with email confirmation and leaves the session to the link", async () => {
    const { bsb, fetch } = setup(() =>
      Response.json({ id: USER, email: "a@b.test" }),
    );

    const signed = await createAuthFlows(bsb).signUp({
      email: "a@b.test",
      password: "pw",
      redirectTo: CALLBACK,
    });

    expect(signed).toEqual({ ok: true, data: null, error: null });
    expect(callsOf(fetch)[0]).toMatchObject({
      url: `${PROJECT_URL}/auth/v1/signup?redirect_to=${encodeURIComponent(CALLBACK)}`,
      body: {
        email: "a@b.test",
        password: "pw",
        data: {},
        code_challenge: expect.any(String),
      },
    });
    expect(await sessionToken()).toBeUndefined();
  });

  it.each([
    {
      status: 500,
      code: "unexpected_failure",
      msg: "Error sending confirmation email",
    },
    {
      status: 422,
      code: "hook_timeout",
      msg: "Failed to reach the send_email hook",
    },
  ])(
    "reports a confirmation email Auth could not send ($code)",
    async ({ status, code, msg }) => {
      const { bsb } = setup(() =>
        Response.json(
          { code, msg },
          { status, headers: { "x-supabase-api-version": "2024-01-01" } },
        ),
      );

      const signed = await createAuthFlows(bsb).signUp({
        email: "a@b.test",
        password: "pw",
        redirectTo: CALLBACK,
      });

      expect(signed).toMatchObject({
        ok: false,
        error: { kind: "network", code: "email_delivery_failed" },
      });
      expect(authErrorKind(signed.error)).toBe("email-delivery");
    },
  );

  it("tells the app when a sign-up hits an existing account, without saying so in an error", async () => {
    const { bsb } = setup(() =>
      Response.json({
        id: "00000000-0000-4000-8000-000000000000",
        email: "a@b.test",
        identities: [],
      }),
    );

    const signed = await createAuthFlows(bsb).signUp({
      email: "a@b.test",
      password: "pw",
      redirectTo: CALLBACK,
    });

    expect(signed).toEqual({
      ok: true,
      data: { existingAccount: true },
      error: null,
    });
    expect(await sessionToken()).toBeUndefined();

    const fresh = setup(() =>
      Response.json({
        id: USER,
        email: "a@b.test",
        identities: [{ provider: "email" }],
      }),
    );

    expect(
      await createAuthFlows(fresh.bsb).signUp({
        email: "a@b.test",
        password: "pw",
        redirectTo: CALLBACK,
      }),
    ).toEqual({ ok: true, data: null, error: null });
  });

  it("commits the session a sign-up returns when confirmation is off", async () => {
    const token = await signer.sign({ sub: USER, email: "a@b.test" });
    const { bsb } = setup(() => tokens(token));

    const signed = await createAuthFlows(bsb).signUp(
      {
        email: "a@b.test",
        password: "pw",
        redirectTo: CALLBACK,
        next: "/welcome",
      },
      { fallback: "/en" },
    );

    expect(signed.data).toMatchObject({
      redirectTo: "/welcome",
      mfa: false,
      user: { id: USER, email: "a@b.test" },
    });
    expect(await sessionToken()).toBe(token);
    expect(verifierCookies()).toEqual([]);
    expect((await bsb.getClaims())?.userId).toBe(USER);
  });

  it("resends a link with a new verifier", async () => {
    const { bsb, fetch } = setup(() => Response.json({}));

    await createAuthFlows(bsb).signUp({
      email: "a@b.test",
      password: "pw",
      redirectTo: CALLBACK,
    });

    const sent = await createAuthFlows(bsb).resend({
      type: "signup",
      email: "a@b.test",
      redirectTo: CALLBACK,
    });

    expect(sent.ok).toBe(true);
    expect(callsOf(fetch)[1]).toMatchObject({
      url: `${PROJECT_URL}/auth/v1/resend?redirect_to=${encodeURIComponent(CALLBACK)}`,
      body: {
        email: "a@b.test",
        type: "signup",
        code_challenge_method: "s256",
      },
    });
    expect(bodyOf(fetch, 1)["code_challenge"]).not.toBe(
      bodyOf(fetch, 0)["code_challenge"],
    );
  });

  it("maps a refused email request without Auth's message", async () => {
    const { bsb } = setup((url) =>
      url.includes("/otp")
        ? Response.json(
            { error_code: "otp_disabled", msg: "Signups not allowed for otp" },
            { status: 422 },
          )
        : Response.json(
            { error_code: "over_email_send_rate_limit" },
            { status: 429 },
          ),
    );

    const refused = await createAuthFlows(bsb).signInWithOtp({
      email: "a@b.test",
      redirectTo: CALLBACK,
      shouldCreateUser: false,
    });

    expect(refused).toMatchObject({
      ok: false,
      error: { kind: "unauthorized", code: "otp_disabled" },
    });
    expect(refused.error?.message).not.toContain("Signups");

    const limited = await createAuthFlows(bsb).resetPasswordForEmail({
      email: "a@b.test",
      redirectTo: CALLBACK,
    });

    expect(limited.error).toMatchObject({
      kind: "rate_limited",
      code: "over_email_send_rate_limit",
    });
  });
});

describe("postAuthPath", () => {
  it("reads ?next= from a request, search params or page props", () => {
    expect(
      postAuthPath(new Request("https://app.test/sign-in?next=/inbox"), "/"),
    ).toBe("/inbox");
    expect(postAuthPath(new URLSearchParams("next=/a?b=1"), "/")).toBe(
      "/a?b=1",
    );
    expect(postAuthPath({ next: ["/first", "/second"] }, "/")).toBe("/first");
    expect(postAuthPath({}, "/home")).toBe("/home");
  });

  it("falls back for a path that leaves the app", () => {
    expect(postAuthPath({ next: "https://evil.test/" }, "/")).toBe("/");
    expect(postAuthPath({ next: "//evil.test" }, "/")).toBe("/");
    expect(postAuthPath(new URLSearchParams("next=/\\evil.test"), "/")).toBe(
      "/",
    );
  });
});

describe("passkey sign-in", () => {
  beforeEach(() => {
    mocks.jar.clear();
    mocks.requestCookies = "";
    mocks.scope.clear();
    mocks.cacheOff = false;
  });

  const CREDENTIAL = {
    id: "cred-1",
    rawId: "cred-1",
    type: "public-key",
    response: {
      clientDataJSON: "e30",
      authenticatorData: "AA",
      signature: "AA",
      userHandle: "dQ",
    },
    clientExtensionResults: {},
  };

  it("returns the challenge, then verifies the assertion and commits the session", async () => {
    const token = await signer.sign({ sub: USER });

    const { bsb, fetch } = setup((url) =>
      url.endsWith("/passkeys/authentication/options")
        ? Response.json({
            challenge_id: "ch-1",
            options: { challenge: "Y2g", rpId: "app.test" },
            expires_at: 1_900_000_000,
          })
        : tokens(token),
    );

    const flows = createAuthFlows(bsb);
    const started = await flows.startPasskeySignIn({ captchaToken: "cap" });

    expect(started).toEqual({
      ok: true,
      data: {
        challengeId: "ch-1",
        options: { challenge: "Y2g", rpId: "app.test" },
        expiresAt: 1_900_000_000,
      },
      error: null,
    });
    expect(callsOf(fetch)[0]).toMatchObject({
      url: `${PROJECT_URL}/auth/v1/passkeys/authentication/options`,
      body: { gotrue_meta_security: { captcha_token: "cap" } },
    });

    const signed = await flows.finishPasskeySignIn(
      { challengeId: "ch-1", credential: CREDENTIAL, next: "/inbox" },
      { fallback: "/" },
    );

    expect(signed).toMatchObject({
      ok: true,
      data: { redirectTo: "/inbox", mfa: false },
    });
    expect(callsOf(fetch)[1]).toMatchObject({
      url: `${PROJECT_URL}/auth/v1/passkeys/authentication/verify`,
      body: { challenge_id: "ch-1", credential: CREDENTIAL },
    });
    expect(await sessionToken()).toBe(token);
  });

  it("starts without a CAPTCHA token and reports a failed start", async () => {
    const { bsb, fetch } = setup(() =>
      Response.json(
        { error_code: "over_request_rate_limit", msg: "slow" },
        { status: 429 },
      ),
    );

    const started = await createAuthFlows(bsb).startPasskeySignIn();

    expect(started).toMatchObject({
      ok: false,
      error: { kind: "rate_limited" },
    });
    expect(bodyOf(fetch, 0)).toEqual({ gotrue_meta_security: {} });
  });

  it("reports a verify that returns no session", async () => {
    const { bsb } = setup(() => Response.json({ user: { id: USER } }));

    const signed = await createAuthFlows(bsb).finishPasskeySignIn({
      challengeId: "ch-1",
      credential: CREDENTIAL,
    });

    expect(signed).toMatchObject({
      ok: false,
      error: { kind: "unauthorized", code: "no_session" },
    });
  });

  it("reports a rejected assertion without writing a session", async () => {
    const { bsb } = setup(() =>
      Response.json(
        { error_code: "webauthn_verification_failed", msg: "no" },
        { status: 400 },
      ),
    );

    const signed = await createAuthFlows(bsb).finishPasskeySignIn({
      challengeId: "ch-1",
      credential: CREDENTIAL,
    });

    expect(signed).toMatchObject({
      ok: false,
      error: { kind: "unauthorized", code: "webauthn_verification_failed" },
    });
    expect(await sessionToken()).toBeUndefined();
  });
});
