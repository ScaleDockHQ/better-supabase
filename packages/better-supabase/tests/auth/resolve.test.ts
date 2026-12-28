import type { StandardSchemaV1 } from "@standard-schema/spec";

import { afterEach, describe, expect, it, vi } from "vitest";

import type * as Resolve from "../../src/auth/resolve.ts";
import type {
  ResolveAuthOptions,
  VerifiedUser,
} from "../../src/auth/resolve.ts";
import type { StoredSession } from "../../src/auth/session.ts";

import { authContext } from "../../src/auth/context.ts";
import { markSessionEnded } from "../../src/auth/ended-sessions.ts";
import {
  clearKeyCaches,
  prefetchJwks,
  resolveAuth,
  verifierFingerprint,
} from "../../src/auth/resolve.ts";
import {
  clearSessionChecks,
  endSession,
  forgetActiveSessions,
} from "../../src/auth/session-checks.ts";
import { sessionMemo } from "../../src/auth/snapshot.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";
import { writeSession } from "../fixtures/session-cookies.ts";

const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";
const NAME = "sb-abcdefghijklmnopqrst-auth-token";
const USER = "11111111-1111-4111-8111-111111111111";

const env = {
  url: PROJECT_URL,
  publishableKey: "sb_publishable_test",
  jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
};

const signer = await createTestSigner();

afterEach(() => {
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

/** A local JWKS object, emptied to prove a memo hit. */
function keys(): { keys: JsonWebKey[] } {
  return { keys: [...signer.jwks.keys] };
}

function bearer(token: string): Request {
  return new Request("https://api.test/", {
    headers: { authorization: `Bearer ${token}` },
  });
}

function cookieRequest(cookie: string): Request {
  return new Request("https://app.test/", { headers: { cookie } });
}

function sessionCookie(session: StoredSession): string {
  return writeSession([], NAME, session)
    .map((write) => `${write.name}=${encodeURIComponent(write.value)}`)
    .join("; ");
}

function schema<T>(
  validate: (
    value: unknown,
  ) => StandardSchemaV1.Result<T> | Promise<StandardSchemaV1.Result<T>>,
): StandardSchemaV1<unknown, T> {
  return { "~standard": { version: 1, vendor: "test", validate } };
}

const exp = (token: string): number =>
  JSON.parse(
    atob(token.split(".")[1]!.replaceAll("-", "+").replaceAll("_", "/")),
  ).exp as number;

describe("verified-token memo", () => {
  it("reuses a token the memo verified until it expires", async () => {
    let now = Date.now();
    const jwks = keys();

    const memo = sessionMemo<VerifiedUser>((user) => user.expiresAt, {
      now: () => now,
    });

    const options: ResolveAuthOptions = { env, jwks, memo };
    const token = await signer.sign({ sub: USER });

    expect((await resolveAuth(bearer(token), options)).auth.kind).toBe("user");

    // With the keys gone only a memo hit still verifies.
    jwks.keys.length = 0;

    expect((await resolveAuth(bearer(token), options)).auth.kind).toBe("user");
    expect(memo.stats()).toMatchObject({ hits: 1, misses: 1, size: 1 });

    now = (exp(token) + 1) * 1000;

    expect(
      (await resolveAuth(bearer(token), { ...options, now: () => now })).auth,
    ).toMatchObject({ kind: "invalid", reason: "token" });
  });

  it("verifies every call without a memo", async () => {
    const jwks = keys();
    const options: ResolveAuthOptions = { env, jwks };
    const token = await signer.sign({ sub: USER });
    await resolveAuth(bearer(token), options);
    jwks.keys.length = 0;

    expect((await resolveAuth(bearer(token), options)).auth.kind).toBe(
      "invalid",
    );
  });

  it("answers a memo hit with the caller's token source", async () => {
    const memo = sessionMemo<VerifiedUser>((user) => user.expiresAt);
    const options: ResolveAuthOptions = { env, jwks: keys(), memo };
    const token = await signer.sign({ sub: USER });

    expect((await resolveAuth(bearer(token), options)).auth).toMatchObject({
      source: "bearer",
    });

    const fromCookie = await resolveAuth(
      cookieRequest(
        sessionCookie({
          access_token: token,
          refresh_token: "r-memo",
          expires_at: exp(token),
          token_type: "bearer",
          user: { id: USER },
        }),
      ),
      options,
    );

    expect(fromCookie.auth).toMatchObject({ kind: "user", source: "cookie" });
    expect(memo.stats().hits).toBe(1);
  });

  it("never remembers a failure or a token without exp", async () => {
    const memo = sessionMemo<VerifiedUser>((user) => user.expiresAt);
    const jwks = keys();
    const options: ResolveAuthOptions = { env, jwks, memo };
    const noExp = await signer.sign({ sub: USER, exp: undefined });

    expect((await resolveAuth(bearer(noExp), options)).auth).toMatchObject({
      kind: "user",
      expiresAt: null,
    });

    const forged = `${await signer.sign({ sub: USER })}x`;

    const [first, second] = await Promise.all([
      resolveAuth(bearer(forged), options),
      resolveAuth(bearer(forged), options),
    ]);

    expect(first.auth.kind).toBe("invalid");
    expect(second.auth.kind).toBe("invalid");
    expect(memo.stats().size).toBe(0);
  });

  it("forgets the cached keys on clearKeyCaches", async () => {
    const fetch = vi.fn<typeof globalThis.fetch>(async () =>
      Response.json(signer.jwks),
    );

    const options: ResolveAuthOptions = {
      env: { ...env, jwksUrl: new URL(`${PROJECT_URL}/clear/jwks.json`) },
      fetch,
    };

    const token = await signer.sign({ sub: USER });
    await resolveAuth(bearer(token), options);
    await resolveAuth(bearer(token), options);

    expect(fetch).toHaveBeenCalledOnce();

    clearKeyCaches();
    await resolveAuth(bearer(token), options);

    expect(fetch).toHaveBeenCalledTimes(2);
  });

  it("reads and writes the JWKS through jwksStore, in prefetch too", async () => {
    const jwksUrl = new URL(`${PROJECT_URL}/shared-store/jwks.json`);
    const values = new Map<string, unknown>();

    const jwksStore = {
      get: vi.fn(async (key: string) => values.get(key)),
      set: vi.fn(async (key: string, value: unknown) => {
        values.set(key, value);
      }),
    };

    const fetch = vi.fn<typeof globalThis.fetch>(async () =>
      Response.json(signer.jwks),
    );

    const options: ResolveAuthOptions = {
      env: { ...env, jwksUrl },
      fetch,
      jwksStore,
    };

    await prefetchJwks(options);

    expect(jwksStore.set).toHaveBeenCalledOnce();

    clearKeyCaches();
    const token = await signer.sign({ sub: USER });

    expect((await resolveAuth(bearer(token), options)).auth.kind).toBe("user");
    expect(fetch).toHaveBeenCalledOnce();
    expect(jwksStore.get).toHaveBeenCalledWith(
      `better-supabase:jwks:${jwksUrl.href}`,
    );
  });

  it("fetches a remote JWKS, keyed by URL, audience and issuer", async () => {
    const fetch = vi.fn<typeof globalThis.fetch>(async () =>
      Response.json(signer.jwks),
    );

    vi.stubGlobal("fetch", fetch);
    const jwksUrl = new URL(`${PROJECT_URL}/remote-a/jwks.json`);

    const options: ResolveAuthOptions = {
      env: { ...env, jwksUrl },
      audience: "authenticated",
      issuer: ["https://issuer.test"],
    };

    const token = await signer.sign({ sub: USER, iss: "https://issuer.test" });

    expect((await resolveAuth(bearer(token), options)).auth).toMatchObject({
      kind: "user",
      user: { id: USER },
    });
    expect(String(fetch.mock.calls[0]![0])).toBe(String(jwksUrl));

    const wrongIssuer = await signer.sign({ sub: USER, iss: "https://x.test" });

    expect((await resolveAuth(bearer(wrongIssuer), options)).auth.kind).toBe(
      "invalid",
    );
  });

  it.each([false, null] as const)(
    "never looks up keys with jwks: %s, even with SUPABASE_JWKS set",
    async (jwks) => {
      const fetch = vi.fn<typeof globalThis.fetch>(async () =>
        Response.json(signer.jwks),
      );

      vi.stubGlobal("fetch", fetch);

      const options: ResolveAuthOptions = {
        env: {
          ...env,
          jwks: keys(),
          jwksUrl: new URL(`${PROJECT_URL}/remote-off/jwks.json`),
        },
        jwks,
      };

      const token = await signer.sign({ sub: USER });

      expect((await resolveAuth(bearer(token), options)).auth).toMatchObject({
        kind: "invalid",
        reason: "token",
      });
      expect(fetch).not.toHaveBeenCalled();
    },
  );

  it("maps an unreachable JWKS to a network error and keeps the cookie session", async () => {
    const down = vi.fn<typeof globalThis.fetch>(
      async () => new Response("down", { status: 500 }),
    );

    const options: ResolveAuthOptions = {
      env: { ...env, jwksUrl: new URL(`${PROJECT_URL}/remote-b/jwks.json`) },
      refresh: true,
      fetch: down,
    };

    const token = await signer.sign({ sub: USER });
    const { auth } = await resolveAuth(bearer(token), options);

    expect(auth).toMatchObject({
      kind: "invalid",
      reason: "token",
      error: { kind: "network", code: "JWKS_FETCH_FAILED" },
    });

    const session = await resolveAuth(
      cookieRequest(
        sessionCookie({
          access_token: token,
          refresh_token: "r-network",
          expires_at: exp(token),
          token_type: "bearer",
          user: { id: USER },
        }),
      ),
      options,
    );

    expect(session.auth).toMatchObject({ error: { kind: "network" } });
    expect(
      down.mock.calls.filter(([input]) => String(input).includes("/token")),
    ).toEqual([]);
  });
});

describe("cookie sessions", () => {
  const options: ResolveAuthOptions = { env, jwks: signer.jwks };

  it("reads the expiry from the access token when expires_at is missing", async () => {
    const token = await signer.sign({ sub: USER });

    const { auth } = await resolveAuth(
      cookieRequest(
        sessionCookie({
          access_token: token,
          refresh_token: "r",
          token_type: "bearer",
          user: { id: USER },
        }),
      ),
      options,
    );

    expect(auth).toMatchObject({ kind: "user", source: "cookie" });
  });

  it("ignores the session cookie with cookies: false", async () => {
    const token = await signer.sign({ sub: USER });

    const { auth } = await resolveAuth(
      cookieRequest(
        sessionCookie({
          access_token: token,
          refresh_token: "r",
          token_type: "bearer",
          user: { id: USER },
        }),
      ),
      { ...options, cookies: false },
    );

    expect(auth).toEqual({ kind: "none", reason: "none" });
  });

  it("treats undecodable access tokens as expired", async () => {
    for (const access_token of [
      "opaque",
      "a.!!!.c",
      `a.${btoa("5")}.c`,
      `a.${btoa(JSON.stringify({ exp: "soon" }))}.c`,
    ]) {
      const { auth } = await resolveAuth(
        cookieRequest(
          sessionCookie({
            access_token,
            refresh_token: "r",
            token_type: "bearer",
            user: { id: USER },
          }),
        ),
        options,
      );

      expect(auth).toEqual({ kind: "none", reason: "expired" });
    }
  });

  it("signs out a fresh session whose token fails, refreshing only when allowed", async () => {
    const other = await createTestSigner();
    const token = await other.sign({ sub: USER });

    const cookie = sessionCookie({
      access_token: token,
      refresh_token: "r-foreign",
      expires_at: exp(token),
      token_type: "bearer",
      user: { id: USER },
    });

    expect((await resolveAuth(cookieRequest(cookie), options)).auth).toEqual({
      kind: "none",
      reason: "signed_out",
    });

    const fresh = await signer.sign({ sub: USER });

    const fetch = vi.fn<typeof globalThis.fetch>(async () =>
      Response.json({
        access_token: fresh,
        refresh_token: "r-next",
        expires_in: 3600,
        token_type: "bearer",
        user: { id: USER },
      }),
    );

    const refreshed = await resolveAuth(cookieRequest(cookie), {
      ...options,
      refresh: true,
      fetch,
      now: () => Date.now(),
    });

    expect(fetch).toHaveBeenCalledOnce();
    expect(refreshed.auth).toMatchObject({ kind: "user", token: fresh });
    expect(refreshed.cookies.length).toBeGreaterThan(0);
  });

  it("clears a stale cookie it can't read only where it can write", async () => {
    const stale = cookieRequest(`${NAME}=garbage; other=1`);
    const read = await resolveAuth(stale, options);

    expect(read.auth).toEqual({ kind: "none", reason: "signed_out" });
    expect(read.cookies).toEqual([]);

    const cleared = await resolveAuth(cookieRequest(`${NAME}.0=garbage`), {
      ...options,
      refresh: true,
    });

    expect(cleared.auth).toEqual({ kind: "none", reason: "signed_out" });
    expect(cleared.cookies.map((write) => write.name)).toContain(`${NAME}.0`);
    expect(cleared.cookies.every((write) => write.options.maxAge === 0)).toBe(
      true,
    );
    expect(cleared.headers["cache-control"]).toContain("no-store");
  });

  it("reports an auth outage with the cause, and whether the token was kept", async () => {
    const token = await signer.sign({
      sub: USER,
      exp: Math.floor(Date.now() / 1000) + 30,
    });

    const early = sessionCookie({
      access_token: token,
      refresh_token: "r-outage",
      expires_at: exp(token),
      token_type: "bearer",
      user: { id: USER },
    });

    const events: unknown[] = [];

    const kept = await resolveAuth(cookieRequest(early), {
      ...options,
      refresh: true,
      fetch: vi.fn(async () => new Response("busy", { status: 503 })),
      onRefresh: (event) => events.push(event),
    });

    expect(kept.auth.kind).toBe("user");
    expect(kept.outage).toMatchObject({
      cause: "status",
      status: 503,
      kept: true,
    });
    expect(events[0]).toMatchObject({
      ok: false,
      reason: "network",
      status: 503,
    });

    const expired = sessionCookie({
      access_token: "opaque",
      refresh_token: "r-outage-2",
      token_type: "bearer",
      user: { id: USER },
    });

    const lost = await resolveAuth(cookieRequest(expired), {
      ...options,
      refresh: true,
      fetch: vi.fn(async () => {
        throw new TypeError("fetch failed");
      }),
    });

    expect(lost.auth).toEqual({ kind: "none", reason: "refresh_failed" });
    expect(lost.outage).toMatchObject({ cause: "network", kept: false });
    expect(lost.outage?.durationMs).toBeGreaterThanOrEqual(0);

    const rejected = await resolveAuth(
      cookieRequest(
        sessionCookie({
          access_token: "opaque",
          refresh_token: "r-rejected",
          token_type: "bearer",
          user: { id: USER },
        }),
      ),
      {
        ...options,
        refresh: true,
        fetch: vi.fn(async () =>
          Response.json({ code: "refresh_token_not_found" }, { status: 400 }),
        ),
      },
    );

    expect(rejected.outage).toBeUndefined();
  });

  it("uses a custom cookie name", async () => {
    const token = await signer.sign({ sub: USER });

    const writes = writeSession([], "session", {
      access_token: token,
      refresh_token: "r",
      expires_at: exp(token),
      token_type: "bearer",
      user: { id: USER },
    });

    const { auth } = await resolveAuth(
      cookieRequest(
        writes
          .map((write) => `${write.name}=${encodeURIComponent(write.value)}`)
          .join("; "),
      ),
      { ...options, cookie: { name: "session" } },
    );

    expect(auth).toMatchObject({ kind: "user", source: "cookie" });
  });

  it("copies the response when its headers are immutable", async () => {
    const response = await resolveAuth(cookieRequest(`${NAME}=garbage`), {
      ...options,
      refresh: true,
    });

    const redirect = Response.redirect("https://app.test/login", 302);
    const applied = response.apply(redirect);

    expect(applied).not.toBe(redirect);
    expect(applied.status).toBe(302);
    expect(applied.headers.get("location")).toBe("https://app.test/login");
    expect(applied.headers.getSetCookie()[0]).toMatch(new RegExp(`^${NAME}=`));
    expect(applied.headers.get("cache-control")).toContain("no-store");

    const untouched = new Response("ok");

    expect((await resolveAuth(bearer("x"), options)).apply(untouched)).toBe(
      untouched,
    );
  });
});

describe("claims and user_metadata schemas", () => {
  const options: ResolveAuthOptions = { env, jwks: signer.jwks };

  it("joins issues without a path and with numeric paths", async () => {
    const token = await signer.sign({ sub: USER });

    const { auth } = await resolveAuth(bearer(token), {
      ...options,
      claims: schema(() => ({
        issues: [
          { message: "bad token" },
          { message: "bad role", path: ["roles", 0] },
        ],
      })),
    });

    expect(auth).toMatchObject({
      kind: "invalid",
      reason: "claims",
      error: {
        message: "The token claims are invalid (bad token; roles.0: bad role)",
      },
    });
  });

  it("keeps the claims when an async schema returns a non-object", async () => {
    const token = await signer.sign({ sub: USER, tenant_id: "t1" });

    const { auth } = await resolveAuth(bearer(token), {
      ...options,
      claims: schema(async () => ({ value: "ok" })),
    });

    expect(auth).toMatchObject({
      kind: "user",
      claims: { sub: USER, tenant_id: "t1" },
    });
  });

  it("rejects a malformed act claim", async () => {
    const token = await signer.sign({ sub: USER, act: { reason: "no sub" } });
    const { auth } = await resolveAuth(bearer(token), options);

    expect(auth).toMatchObject({
      kind: "invalid",
      reason: "actor",
      error: { code: "ACTOR_INVALID" },
    });
  });

  it("runs async user_metadata schemas and warns through console by default", async () => {
    const warn = vi.spyOn(console, "warn").mockReturnValue(undefined);

    const token = await signer.sign({
      sub: USER,
      user_metadata: { theme: "dark" },
    });

    const parsed = await resolveAuth(bearer(token), {
      ...options,
      userMetadata: schema(async (value) => ({ value })),
    });

    expect(parsed.auth).toMatchObject({ userMetadata: { theme: "dark" } });

    const failing = await resolveAuth(bearer(token), {
      ...options,
      userMetadata: schema(() => ({
        issues: [
          { message: "no path" },
          { message: "index", path: [0, { key: "theme" }] },
        ],
      })),
    });

    expect(failing.auth).not.toHaveProperty("userMetadata");
    expect(warn).toHaveBeenCalledOnce();
    expect(JSON.stringify(warn.mock.calls[0])).toContain('["","0.theme"]');
  });
});

describe("authContext", () => {
  it("carries role, email and the impersonator for users", () => {
    expect(
      authContext({
        kind: "user",
        token: "t",
        claims: {
          sub: USER,
          role: "authenticated",
          act: { kind: "impersonation", sub: "admin-1" },
        },
        user: { id: USER, role: "authenticated", email: "a@b.c" },
        source: "bearer",
        expiresAt: null,
      }),
    ).toEqual({
      actor: {
        id: USER,
        kind: "user",
        role: "authenticated",
        email: "a@b.c",
        impersonator: "admin-1",
      },
      claims: {
        sub: USER,
        role: "authenticated",
        act: { kind: "impersonation", sub: "admin-1" },
      },
    });
    expect(
      authContext({
        kind: "user",
        token: "t",
        claims: { sub: USER },
        user: { id: USER },
        source: "bearer",
        expiresAt: null,
      }).actor,
    ).toEqual({ id: USER, kind: "user" });
  });

  it("maps service, anon and invalid callers", () => {
    expect(authContext({ kind: "secret", keyName: "cron" })).toEqual({
      actor: { id: "service:cron", kind: "service", role: "service_role" },
      claims: { role: "service_role" },
    });

    const anon = {
      actor: { id: "anon", kind: "anon", role: "anon" },
      claims: { role: "anon" },
    };

    expect(authContext({ kind: "none", reason: "none" })).toEqual(anon);
    expect(
      authContext({
        kind: "invalid",
        reason: "token",
        error: { kind: "unauthorized", message: "x", status: 401 } as never,
      }),
    ).toEqual(anon);
  });
});

describe("audience", () => {
  it("requires authenticated by default and honors an explicit audience", async () => {
    const options: ResolveAuthOptions = { env, jwks: keys() };
    const user = await signer.sign({ sub: USER, aud: "authenticated" });
    const other = await signer.sign({ sub: USER, aud: "another-service" });

    expect((await resolveAuth(bearer(user), options)).auth.kind).toBe("user");
    expect((await resolveAuth(bearer(other), options)).auth.kind).toBe(
      "invalid",
    );

    expect(
      (
        await resolveAuth(bearer(other), {
          ...options,
          audience: "another-service",
        })
      ).auth.kind,
    ).toBe("user");
  });
});

describe("issuer", () => {
  it("rejects a token another project issued, and accepts one without iss", async () => {
    const options: ResolveAuthOptions = { env, jwks: keys() };

    const own = await signer.sign({ sub: USER, iss: `${PROJECT_URL}/auth/v1` });
    const bare = await signer.sign({ sub: USER });

    const foreign = await signer.sign({
      sub: USER,
      iss: "https://zyxwvutsrqponmlkjihg.supabase.co/auth/v1",
    });

    expect((await resolveAuth(bearer(own), options)).auth.kind).toBe("user");
    expect((await resolveAuth(bearer(bare), options)).auth.kind).toBe("user");
    expect((await resolveAuth(bearer(foreign), options)).auth).toMatchObject({
      kind: "invalid",
      reason: "token",
      error: { code: "INVALID_ISSUER" },
    });
  });

  it("requires the claim when issuer is set, and skips the check with false", async () => {
    const bare = await signer.sign({ sub: USER });
    const foreign = await signer.sign({ sub: USER, iss: "https://other.test" });

    expect(
      (
        await resolveAuth(bearer(bare), {
          env,
          jwks: keys(),
          issuer: `${PROJECT_URL}/auth/v1`,
        })
      ).auth.kind,
    ).toBe("invalid");
    expect(
      (await resolveAuth(bearer(foreign), { env, jwks: keys(), issuer: false }))
        .auth.kind,
    ).toBe("user");
  });
});

describe("loopback issuer aliases", () => {
  const local = { ...env, url: "http://127.0.0.1:54321" };

  const token = (iss: string) => signer.sign({ sub: USER, iss });

  const kind = async (
    iss: string,
    options: Partial<ResolveAuthOptions> = {},
  ): Promise<string> =>
    (
      await resolveAuth(bearer(await token(iss)), {
        env: local,
        jwks: keys(),
        ...options,
      })
    ).auth.kind;

  it("accepts the loopback and emulator hosts on the same port and path", async () => {
    expect(await kind("http://localhost:54321/auth/v1")).toBe("user");
    expect(await kind("http://10.0.2.2:54321/auth/v1")).toBe("user");
    expect(await kind("http://10.0.3.2:54321/auth/v1")).toBe("user");
    expect(await kind("http://[::1]:54321/auth/v1")).toBe("user");
    expect(await kind("http://localhost:54322/auth/v1")).toBe("invalid");
    expect(await kind("http://localhost:54321/other")).toBe("invalid");
    expect(await kind("https://localhost:54321/auth/v1")).toBe("invalid");
  });

  it("accepts a listed LAN host and no other", async () => {
    const lan = "http://192.168.1.20:54321/auth/v1";

    expect(await kind(lan)).toBe("invalid");
    expect(await kind(lan, { loopbackAliases: ["192.168.1.20"] })).toBe("user");
    expect(
      await kind("http://192.168.1.21:54321/auth/v1", {
        loopbackAliases: ["192.168.1.20"],
      }),
    ).toBe("invalid");
  });

  it("never applies to a public project URL", async () => {
    expect(
      (
        await resolveAuth(
          bearer(await token("http://127.0.0.1:54321/auth/v1")),
          { env, jwks: keys(), loopbackAliases: ["127.0.0.1"] },
        )
      ).auth.kind,
    ).toBe("invalid");
  });
});

describe("shared JWKS", () => {
  it("fetches the JWKS once for resolvers in separate module graphs", async () => {
    clearKeyCaches();

    const fetch = vi.fn<typeof globalThis.fetch>(async () =>
      Response.json(signer.jwks),
    );

    const jwksEnv = {
      ...env,
      jwksUrl: new URL(`${PROJECT_URL}/shared-graph/jwks.json`),
    };

    vi.resetModules();

    // A second copy of the module, as the proxy and the server render load it.
    const graph = "../../src/auth/resolve.ts?graph=server";
    // SAFETY: the same module, loaded under a query that gives it its own state.
    const other = (await import(graph)) as typeof Resolve;

    const first = await signer.sign({ sub: USER });
    const second = await signer.sign({ sub: USER, n: 2 });

    const [proxy, server] = await Promise.all([
      resolveAuth(bearer(first), { env: jwksEnv, fetch }),
      other.resolveAuth(bearer(second), { env: jwksEnv, fetch }),
    ]);

    expect(proxy.auth.kind).toBe("user");
    expect(server.auth.kind).toBe("user");
    expect(fetch).toHaveBeenCalledOnce();
  });
});

describe("bearer session check", () => {
  const SESSION = "22222222-2222-4222-8222-222222222222";

  afterEach(() => {
    clearSessionChecks();
  });

  const authAnswering = (status: number, body: Record<string, unknown> = {}) =>
    vi.fn<typeof globalThis.fetch>(async () =>
      Response.json(status === 200 ? { id: USER, ...body } : body, { status }),
    );

  const checked = (
    fetch: typeof globalThis.fetch,
    extra: Partial<ResolveAuthOptions> = {},
  ): ResolveAuthOptions => ({
    env,
    jwks: signer.jwks,
    fetch,
    verifyBearerSession: true,
    ...extra,
  });

  it("refuses a bearer token whose session ended", async () => {
    const fetch = authAnswering(403, {
      code: 403,
      error_code: "session_not_found",
      msg: "Session from session_id claim in JWT does not exist",
    });

    const token = await signer.sign({ sub: USER, session_id: SESSION });
    const resolved = await resolveAuth(bearer(token), checked(fetch));

    expect(resolved.auth).toMatchObject({
      kind: "invalid",
      reason: "token",
      error: { kind: "unauthorized", code: "SESSION_REVOKED" },
    });
    expect(resolved).toMatchObject({
      sessionVerified: false,
      reason: "session_not_found",
    });
    expect(String(fetch.mock.calls[0]![0])).toBe(`${PROJECT_URL}/auth/v1/user`);

    // The ended session is remembered: another token of it is refused without
    // a second Auth call.
    const again = await signer.sign({ sub: USER, session_id: SESSION, n: 2 });

    expect((await resolveAuth(bearer(again), checked(fetch))).auth.kind).toBe(
      "invalid",
    );
    expect(fetch).toHaveBeenCalledOnce();
  });

  it("refuses a banned user's token with the user_banned reason", async () => {
    const fetch = authAnswering(403, {
      code: 403,
      error_code: "user_banned",
      msg: "User is banned",
    });

    const token = await signer.sign({ sub: USER, session_id: SESSION });
    const resolved = await resolveAuth(bearer(token), checked(fetch));

    expect(resolved.auth).toMatchObject({
      kind: "invalid",
      error: { code: "USER_BANNED" },
    });
    expect(resolved.reason).toBe("user_banned");
  });

  it("accepts an active session and asks Auth once while the answer is fresh", async () => {
    let now = Date.now();
    const fetch = authAnswering(200);
    const options = checked(fetch, { now: () => now });
    const token = await signer.sign({ sub: USER, session_id: SESSION });

    expect((await resolveAuth(bearer(token), options)).auth).toMatchObject({
      kind: "user",
      source: "bearer",
    });
    expect((await resolveAuth(bearer(token), options)).auth.kind).toBe("user");
    expect(fetch).toHaveBeenCalledOnce();

    // Past the 30-second lifetime the session is checked again.
    now += 30_001;

    expect((await resolveAuth(bearer(token), options)).auth.kind).toBe("user");
    expect(fetch).toHaveBeenCalledTimes(2);
  });

  it("shares one Auth call between concurrent requests of a session", async () => {
    const fetch = authAnswering(200);
    const token = await signer.sign({ sub: USER, session_id: SESSION });

    const states = await Promise.all(
      [1, 2, 3].map(() => resolveAuth(bearer(token), checked(fetch))),
    );

    expect(states.map((state) => state.auth.kind)).toEqual([
      "user",
      "user",
      "user",
    ]);
    expect(fetch).toHaveBeenCalledOnce();
  });

  it("takes a ttlMs for the active answer", async () => {
    let now = Date.now();
    const fetch = authAnswering(200);

    const options = checked(fetch, {
      now: () => now,
      verifyBearerSession: { ttlMs: 1000 },
    });

    const token = await signer.sign({ sub: USER, session_id: SESSION });
    await resolveAuth(bearer(token), options);
    now += 1001;
    await resolveAuth(bearer(token), options);

    expect(fetch).toHaveBeenCalledTimes(2);
  });

  it("refuses at once when this process ended the session", async () => {
    const fetch = authAnswering(200);
    const token = await signer.sign({ sub: USER, session_id: SESSION });

    expect((await resolveAuth(bearer(token), checked(fetch))).auth.kind).toBe(
      "user",
    );

    // What a sign-out in this process records.
    endSession(SESSION, "ended", exp(token));

    const other = await signer.sign({ sub: USER, session_id: SESSION, n: 2 });

    expect((await resolveAuth(bearer(other), checked(fetch))).auth.kind).toBe(
      "invalid",
    );
    expect(fetch).toHaveBeenCalledOnce();
  });

  it("refuses a token bsb.currentUser() found ended, without an Auth call", async () => {
    const fetch = authAnswering(200);
    const token = await signer.sign({ sub: USER, session_id: SESSION, n: 3 });

    markSessionEnded(token, "banned");

    const resolved = await resolveAuth(bearer(token), checked(fetch));

    expect(resolved.reason).toBe("user_banned");
    expect(fetch).not.toHaveBeenCalled();
  });

  it("checks again after a sign-out in this process", async () => {
    const fetch = authAnswering(200);
    const token = await signer.sign({ sub: USER, session_id: SESSION });
    await resolveAuth(bearer(token), checked(fetch));

    // Signing out every other session drops the cached answers of the user.
    forgetActiveSessions(USER);
    await resolveAuth(bearer(token), checked(fetch));

    expect(fetch).toHaveBeenCalledTimes(2);
  });

  it("keeps the session when Auth can't answer, without caching that", async () => {
    const fetch = authAnswering(500, { msg: "down" });
    const token = await signer.sign({ sub: USER, session_id: SESSION });

    expect((await resolveAuth(bearer(token), checked(fetch))).auth.kind).toBe(
      "user",
    );
    expect((await resolveAuth(bearer(token), checked(fetch))).auth.kind).toBe(
      "user",
    );
    expect(fetch).toHaveBeenCalledTimes(2);
  });

  it("leaves an OAuth client token as it is today, without an Auth call", async () => {
    const fetch = authAnswering(401, { code: 401, msg: "invalid" });

    const token = await signer.sign({
      sub: USER,
      session_id: SESSION,
      client_id: "33333333-3333-4333-8333-333333333333",
    });

    expect(
      (await resolveAuth(bearer(token), checked(fetch))).auth,
    ).toMatchObject({ kind: "user", source: "bearer" });
    expect(fetch).not.toHaveBeenCalled();
  });

  it("asks nothing without verifyBearerSession", async () => {
    const fetch = authAnswering(403, { error_code: "session_not_found" });
    const token = await signer.sign({ sub: USER, session_id: SESSION });

    expect(
      (await resolveAuth(bearer(token), { env, jwks: signer.jwks, fetch })).auth
        .kind,
    ).toBe("user");
    expect(fetch).not.toHaveBeenCalled();
  });

  it("refuses a session this process ended without verifyBearerSession", async () => {
    const fetch = authAnswering(200);
    const token = await signer.sign({ sub: USER, session_id: SESSION, n: 4 });
    const plain = { env, jwks: signer.jwks, fetch };

    expect((await resolveAuth(bearer(token), plain)).auth.kind).toBe("user");

    endSession(SESSION, "ended", exp(token));

    expect((await resolveAuth(bearer(token), plain)).auth).toMatchObject({
      kind: "invalid",
      error: { code: "SESSION_REVOKED" },
    });

    const marked = await signer.sign({ sub: USER, session_id: "other", n: 5 });
    markSessionEnded(marked, "banned");

    expect((await resolveAuth(bearer(marked), plain)).reason).toBe(
      "user_banned",
    );
    expect(
      (
        await resolveAuth(bearer(await signer.sign({ sub: USER, n: 6 })), {
          ...plain,
          endedSession: () => "ended",
        })
      ).auth.kind,
    ).toBe("invalid");
    expect(fetch).not.toHaveBeenCalled();
  });

  it("reports the Auth call as the ended phase", async () => {
    const phases: string[] = [];
    const token = await signer.sign({ sub: USER, session_id: SESSION });

    await resolveAuth(
      bearer(token),
      checked(authAnswering(200), { onTiming: (phase) => phases.push(phase) }),
    );

    expect(phases).toEqual(["verify", "ended"]);
  });
});

const next = await createTestSigner();

/** An issuer whose JWKS endpoint serves `initial` until `set` replaces it. */
function served(initial: readonly JsonWebKey[]): {
  readonly fetch: ReturnType<typeof vi.fn<typeof globalThis.fetch>>;
  set(keys: readonly JsonWebKey[]): void;
} {
  let current = initial;

  const fetch = vi.fn<typeof globalThis.fetch>(async () =>
    Response.json({ keys: current }),
  );

  return {
    fetch,
    set: (value) => {
      current = value;
    },
  };
}

describe("key rotation and revocation through a JWKS URL", () => {
  it("accepts a rotated key after one refetch and skips unknown kids inside the cooldown", async () => {
    const issuer = served(signer.jwks.keys);
    let clock = 1_000_000;

    const options: ResolveAuthOptions = {
      env: {
        ...env,
        jwksUrl: new URL(`${PROJECT_URL}/rotate/auth/v1/.well-known/jwks.json`),
      },
      fetch: issuer.fetch,
      now: () => clock,
    };

    const first = await signer.sign({ sub: USER });

    expect((await resolveAuth(bearer(first), options)).auth.kind).toBe("user");
    expect(issuer.fetch).toHaveBeenCalledOnce();

    // The issuer rotates more than 30 seconds (the refetch cooldown) later.
    issuer.set([...signer.jwks.keys, ...next.jwks.keys]);
    clock += 31_000;
    const rotated = await next.sign({ sub: USER });

    expect((await resolveAuth(bearer(rotated), options)).auth.kind).toBe(
      "user",
    );
    expect(issuer.fetch).toHaveBeenCalledTimes(2);

    const forged = await (await createTestSigner()).sign({ sub: USER });

    expect((await resolveAuth(bearer(forged), options)).auth).toMatchObject({
      kind: "invalid",
      error: { code: "INVALID_JWT" },
    });
    expect(issuer.fetch).toHaveBeenCalledTimes(2);
  });

  it("rejects a revoked key once the 600 second Supabase cache ends", async () => {
    const issuer = served(signer.jwks.keys);
    let clock = 2_000_000;

    const options: ResolveAuthOptions = {
      env: {
        ...env,
        jwksUrl: new URL(`${PROJECT_URL}/revoke/auth/v1/.well-known/jwks.json`),
      },
      fetch: issuer.fetch,
      now: () => clock,
    };

    const token = await signer.sign({ sub: USER });

    expect((await resolveAuth(bearer(token), options)).auth.kind).toBe("user");

    issuer.set(next.jwks.keys);

    clock += 299_000;

    expect((await resolveAuth(bearer(token), options)).auth.kind).toBe("user");
    expect(issuer.fetch).toHaveBeenCalledOnce();

    clock += 302_000;

    expect((await resolveAuth(bearer(token), options)).auth).toMatchObject({
      kind: "invalid",
      error: { code: "INVALID_JWT" },
    });
  });
});

describe("key rotation behind SUPABASE_JWKS", () => {
  function pinned(path: string): ResolveAuthOptions["env"] {
    return {
      ...env,
      jwks: keys(),
      jwksUrl: new URL(`${PROJECT_URL}/${path}/auth/v1/.well-known/jwks.json`),
    };
  }

  it("verifies a kid the inline set holds without a fetch, and any other against the JWKS URL", async () => {
    const issuer = served([...signer.jwks.keys, ...next.jwks.keys]);

    const options: ResolveAuthOptions = {
      env: pinned("pinned"),
      fetch: issuer.fetch,
    };

    const known = await signer.sign({ sub: USER });

    expect((await resolveAuth(bearer(known), options)).auth.kind).toBe("user");
    expect(issuer.fetch).not.toHaveBeenCalled();

    const rotated = await next.sign({ sub: USER });

    expect((await resolveAuth(bearer(rotated), options)).auth.kind).toBe(
      "user",
    );
    expect(issuer.fetch).toHaveBeenCalledOnce();

    expect((await resolveAuth(bearer(known), options)).auth.kind).toBe("user");
    expect(issuer.fetch).toHaveBeenCalledOnce();
  });

  it("rejects a kid neither set holds and refetches once per cooldown", async () => {
    const issuer = served(signer.jwks.keys);
    let clock = 3_000_000;

    const options: ResolveAuthOptions = {
      env: pinned("pinned-forged"),
      fetch: issuer.fetch,
      now: () => clock,
    };

    const forged = await next.sign({ sub: USER });

    expect((await resolveAuth(bearer(forged), options)).auth).toMatchObject({
      kind: "invalid",
      error: { code: "INVALID_JWT" },
    });

    const fetched = issuer.fetch.mock.calls.length;

    clock += 1000;

    expect((await resolveAuth(bearer(forged), options)).auth.kind).toBe(
      "invalid",
    );
    expect(issuer.fetch).toHaveBeenCalledTimes(fetched);
  });

  it("keeps the inline set in charge when the issuer can't be reached", async () => {
    const fetch = vi.fn<typeof globalThis.fetch>(async () => {
      throw new TypeError("fetch failed");
    });

    const options: ResolveAuthOptions = {
      env: pinned("pinned-unreachable"),
      fetch,
    };

    const rotated = await next.sign({ sub: USER });

    expect((await resolveAuth(bearer(rotated), options)).auth).toMatchObject({
      kind: "invalid",
      error: { code: "INVALID_JWT", kind: "unauthorized" },
    });
    expect(fetch).toHaveBeenCalledOnce();

    const known = await signer.sign({ sub: USER });

    expect((await resolveAuth(bearer(known), options)).auth.kind).toBe("user");
  });

  it("never fetches for keys the app passes as auth.jwks", async () => {
    const issuer = served([...signer.jwks.keys, ...next.jwks.keys]);

    const options: ResolveAuthOptions = {
      env: pinned("pinned-option"),
      jwks: keys(),
      fetch: issuer.fetch,
    };

    const rotated = await next.sign({ sub: USER });

    expect((await resolveAuth(bearer(rotated), options)).auth.kind).toBe(
      "invalid",
    );
    expect(issuer.fetch).not.toHaveBeenCalled();
  });

  it("fingerprints the URL that backs the inline set", () => {
    expect(verifierFingerprint({ env: pinned("pinned-a") })).not.toBe(
      verifierFingerprint({ env: pinned("pinned-b") }),
    );
    expect(verifierFingerprint({ env: pinned("pinned-a"), jwks: keys() })).toBe(
      verifierFingerprint({ env: pinned("pinned-b"), jwks: keys() }),
    );
  });
});
