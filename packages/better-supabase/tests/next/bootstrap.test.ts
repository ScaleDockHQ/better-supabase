import {
  afterEach,
  beforeEach,
  describe,
  expect,
  expectTypeOf,
  it,
  vi,
} from "vitest";

import type { RemoteCacheKey } from "../../src/next/index.ts";

import { clearSessionChecks } from "../../src/auth/session-checks.ts";
import { defineAuthorizer } from "../../src/core/authorizer.ts";
import { createSupabase } from "../../src/core/define.ts";
import { durableCacheVersionOf } from "../../src/core/durable-cache.ts";
import { VERSION } from "../../src/core/version.ts";
import { defineSchema } from "../../src/index.ts";
import { createNext, sessionTag } from "../../src/next/index.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";
import { schema } from "../fixtures/generated-camel.ts";

const mocks = vi.hoisted(() => ({
  headers: new Headers(),
  scope: new Map<unknown, Map<string, unknown>>(),
  after: vi.fn<(work: () => unknown) => void>(),
  cacheLife: vi.fn<(profile: unknown) => void>(),
  cacheTag: vi.fn<(...tags: string[]) => void>(),
  updateTag: vi.fn<(tag: string) => undefined>(),
  redirect: vi.fn<(to: string) => never>((to) => {
    throw new Error(`NEXT_REDIRECT ${to}`);
  }),
}));

vi.mock(import("react"), async (original) => ({
  ...(await original()),
  // React's request-scoped cache: one entry per function and arguments until
  // the test starts the next request.
  cache: ((fn: (...args: unknown[]) => unknown) =>
    (...args: unknown[]) => {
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
  // SAFETY: the code under test reads only getAll from the cookie jar.
  cookies: () => Promise.resolve({ getAll: () => [] } as never),
  headers: () => Promise.resolve(mocks.headers as never),
}));

vi.mock(import("next/server.js"), async (original) => ({
  ...(await original()),
  after: mocks.after as never,
}));

vi.mock(import("next/cache.js"), () => ({
  cacheLife: mocks.cacheLife,
  cacheTag: mocks.cacheTag,
  updateTag: mocks.updateTag,
  revalidateTag: vi.fn(),
  io: () => Promise.resolve(),
}));

vi.mock(
  import("next/dist/client/components/redirect.js"),
  async (original) => ({ ...(await original()), redirect: mocks.redirect }),
);

const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";

const env = {
  url: PROJECT_URL,
  publishableKey: "sb_publishable_test",
  jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
};

const USER = "11111111-1111-4111-8111-111111111111";
const SESSION = "33333333-3333-4333-8333-333333333333";
const TENANT = "00000000-0000-4000-8000-0000000000aa";
const signer = await createTestSigner();

const signIn = async (claims: Record<string, unknown> = {}): Promise<void> => {
  mocks.headers = new Headers({
    authorization: `Bearer ${await signer.sign({ sub: USER, session_id: SESSION, jti: crypto.randomUUID(), ...claims })}`,
  });
};

const nextRequest = (): void => {
  mocks.scope.clear();
};

beforeEach(() => {
  // A test that ends SESSION would refuse every later bearer token of it; each
  // token also carries its own jti, so the ended-token record never matches.
  clearSessionChecks();
  nextRequest();
  mocks.headers = new Headers();
  mocks.after.mockReset();
  mocks.cacheLife.mockReset();
  mocks.cacheTag.mockReset();
  mocks.updateTag.mockReset();
  mocks.redirect.mockClear();
});

describe("bsb.remote()", () => {
  const bsb = createNext(createSupabase(schema), {
    env,
    cacheTags: false,
    auth: { jwks: signer.jwks },
  });

  it("hands the caller's session to the remote scope under its key", async () => {
    await signIn({ authz_ver: 4 });
    const keys: RemoteCacheKey[] = [];

    const read = bsb.remote(async (key: RemoteCacheKey, page: string) => {
      keys.push(key);
      const ctx = await bsb.cached({ scope: "remote", key });

      return `${page}:${ctx.auth.kind}:${ctx.session.kind === "user" ? ctx.session.user.id : "-"}`;
    });

    expect(await read("inbox")).toBe(`inbox:user:${USER}`);
    expect(keys[0]).toEqual({
      userId: USER,
      sessionId: SESSION,
      tenant: null,
      authzVersion: 4,
      shared: null,
      support: null,
      schema: await durableCacheVersionOf(createSupabase(schema).meta),
      library: VERSION,
    });
    expect(mocks.cacheLife).toHaveBeenLastCalledWith({
      stale: 300,
      revalidate: 300,
      expire: 3600,
    });
    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      sessionTag(USER),
      `bsb:session-id:${SESSION}`,
    );

    // The handoff ends with the call: a key replayed later has no session.
    const late = await bsb.cached({ scope: "remote", key: keys[0]! });

    expect(late.auth).toMatchObject({
      kind: "invalid",
      error: { kind: "unauthorized" },
    });
  });

  it("keys by user or by a shared key when asked", async () => {
    await signIn();
    const keys: RemoteCacheKey[] = [];

    const record = async (key: RemoteCacheKey) => {
      keys.push(key);
    };

    await bsb.remote(record, { share: "user" })();
    await bsb.remote(record, { share: { key: () => "pricing" } })();
    await bsb.remote(async (key: RemoteCacheKey, _id: string) => record(key), {
      tenant: (id) => id,
    })(TENANT);

    expect(keys[0]).toMatchObject({ userId: USER, sessionId: null });
    expect(keys[1]).toMatchObject({
      userId: null,
      sessionId: null,
      authzVersion: null,
      shared: "pricing",
    });
    expect(keys[2]).toMatchObject({ userId: USER, tenant: TENANT });
  });

  it("gives a signed-out caller an anonymous context", async () => {
    const read = bsb.remote(async (key: RemoteCacheKey) => {
      const ctx = await bsb.cached({ scope: "remote", key });

      return ctx.auth.kind;
    });

    expect(await read()).toBe("none");
  });
});

describe("bsb.sessionHandle()", () => {
  const bsb = createNext(createSupabase(schema), {
    env,
    cacheTags: false,
    auth: { jwks: signer.jwks },
  });

  it("resolves a private scope from the handle without reading the request", async () => {
    await signIn({ authz_ver: 2 });

    const handle = await bsb.sessionHandle();

    expect(handle).toEqual({
      userId: USER,
      sessionId: SESSION,
      tenant: null,
      authzVersion: 2,
      shared: null,
      support: null,
      schema: await durableCacheVersionOf(createSupabase(schema).meta),
      library: VERSION,
    });

    // The scope can't read the request: the headers are gone.
    mocks.headers = new Headers();

    const ctx = await bsb.cached({ session: handle });

    expect(ctx.session.kind === "user" ? ctx.session.user.id : "-").toBe(USER);
    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      sessionTag(USER),
      `bsb:session-id:${SESSION}`,
    );
  });

  it("releases the parked session once the response is sent", async () => {
    await signIn();

    const handle = await bsb.sessionHandle();
    const release = mocks.after.mock.calls[0]?.[0];

    expect(release).toBeTypeOf("function");

    release?.();
    nextRequest();
    mocks.headers = new Headers();

    // Without a parked session the scope reads the (now anonymous) request.
    const ctx = await bsb.cached({ session: handle });

    expect(ctx.auth.kind).toBe("none");
  });
});

describe("bsb.currentUser()", () => {
  const seed = vi.fn<(userId: string, version: number) => void>();
  const evicted = vi.fn<(userId: string) => void>();

  const bsb = createNext(createSupabase(schema), {
    env,
    cacheTags: false,
    auth: { jwks: signer.jwks },
    versions: {
      get: () => undefined,
      set: () => undefined,
      evict: evicted,
      seed,
    } as never,
  });

  let calls: { url: string; body: unknown; profile: string | null }[] = [];
  let row: Record<string, unknown> = {};

  beforeEach(() => {
    calls = [];
    seed.mockReset();
    row = {
      session_active: true,
      authz_version: 7,
      tenant: null,
      data: { unread: 3 },
    };
    vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
      calls.push({
        url: String(input instanceof Request ? input.url : input),
        body: JSON.parse(String(init?.body ?? "null")),
        profile: new Headers(init?.headers).get("content-profile"),
      });

      return Response.json(row);
    });
  });

  afterEach(() => {
    vi.restoreAllMocks();
  });

  it("reads the session, the authz version and the data in one call", async () => {
    await signIn();

    const boot = await bsb.currentUser<{ unread: number }>({
      rpc: "home",
      args: { page: "inbox" },
    });

    expect(boot).toEqual({
      session: expect.objectContaining({ kind: "user" }),
      sessionActive: true,
      authzVersion: 7,
      tokenAuthzVersion: 7,
      stale: false,
      endReason: null,
      tenant: null,
      subject: null,
      subjectTenant: null,
      permissions: null,
      teamIdsTruncated: false,
      data: { unread: 3 },
      reads: null,
    });
    expect(calls).toEqual([
      {
        url: `${PROJECT_URL}/rest/v1/rpc/bootstrap_home`,
        body: { args: { page: "inbox" } },
        profile: "better_supabase",
      },
    ]);
    expect(seed).toHaveBeenCalledWith(USER, 7);
    expect(mocks.cacheLife).toHaveBeenLastCalledWith({ stale: 300 });
  });

  it("seeds the live version and flags a token that predates it", async () => {
    await signIn({ authz_ver: 5 });
    row = { ...row, authz_version: "8", token_authz_version: 5 };

    const boot = await bsb.currentUser({ rpc: "home" });

    expect(boot).toMatchObject({
      authzVersion: 8,
      tokenAuthzVersion: 5,
      stale: true,
    });
    expect(seed).toHaveBeenCalledWith(USER, 8);
  });

  it("calls once per request for the same arguments", async () => {
    await signIn();
    await Promise.all([
      bsb.currentUser({ rpc: "home" }),
      bsb.currentUser({ rpc: "home" }),
      bsb.currentUser({ rpc: "home", args: { page: 2 } }),
    ]);

    expect(calls).toHaveLength(2);

    nextRequest();
    await bsb.currentUser({ rpc: "home" });

    expect(calls).toHaveLength(3);
  });

  it("passes the tenant to the wrapper", async () => {
    await signIn();
    row = { ...row, tenant: TENANT };
    const boot = await bsb.currentUser({ rpc: "home", tenant: TENANT });

    expect(calls[0]?.body).toEqual({ args: { tenant: TENANT } });
    expect(boot.tenant).toBe(TENANT);
  });

  it("keeps an ended session out of the cache and evicts it", async () => {
    await signIn();
    row = {
      ...row,
      session_active: false,
      end_reason: "session_not_found",
      data: null,
    };
    const boot = await bsb.currentUser({ rpc: "home" });

    expect(boot).toMatchObject({ sessionActive: false, data: null });
    expect(mocks.cacheLife).toHaveBeenLastCalledWith({
      stale: 0,
      revalidate: 0,
      expire: 0,
    });
    expect(mocks.updateTag).toHaveBeenCalledWith(sessionTag(USER));
    expect(seed).not.toHaveBeenCalled();
  });

  it("redirects an ended session when asked", async () => {
    await signIn();
    row = {
      ...row,
      session_active: false,
      end_reason: "session_not_found",
      data: null,
    };

    await expect(
      bsb.currentUser({ rpc: "home", redirect: "/sign-in" }),
    ).rejects.toThrow("NEXT_REDIRECT /sign-in?reason=session_not_found");
  });

  it("redirects a banned user with the banned reason", async () => {
    await signIn();
    row = {
      ...row,
      session_active: false,
      end_reason: "user_banned",
      data: null,
    };

    await expect(
      bsb.currentUser({
        rpc: "home",
        redirect: "/sign-in",
        reasons: { banned: "disabled" },
      }),
    ).rejects.toThrow("NEXT_REDIRECT /sign-in?reason=disabled");
  });

  it("reports why the session ended", async () => {
    await signIn();
    row = { ...row, session_active: false, end_reason: "user_banned" };

    await expect(bsb.currentUser({ rpc: "home" })).resolves.toMatchObject({
      sessionActive: false,
      endReason: "user_banned",
    });
  });

  it("skips the call for a signed-out caller", async () => {
    const boot = await bsb.currentUser({ rpc: "home" });

    expect(boot).toEqual({
      session: { kind: "none", reason: "none" },
      sessionActive: false,
      endReason: null,
      authzVersion: null,
      tokenAuthzVersion: null,
      stale: false,
      tenant: null,
      data: null,
      reads: null,
    });
    expect(calls).toEqual([]);
  });

  it("redirects a signed-out caller under require: user", async () => {
    await expect(
      bsb.currentUser({ rpc: "home", redirect: "/sign-in", require: "user" }),
    ).rejects.toThrow("NEXT_REDIRECT /sign-in?reason=signed_out");
    await expect(
      bsb.currentUser({
        rpc: "home",
        redirect: "/sign-in",
        require: "user",
        reasons: { signedOut: "expired" },
      }),
    ).rejects.toThrow("NEXT_REDIRECT /sign-in?reason=expired");
    expect(calls).toEqual([]);
  });

  it("refuses require: user without redirect", async () => {
    await expect(
      // @ts-expect-error -- require: "user" needs redirect
      bsb.currentUser({ rpc: "home", require: "user" }),
    ).rejects.toThrow('bsb.currentUser({ require: "user" }) needs redirect');
  });

  it("returns the user session under require: user", async () => {
    await signIn();

    const boot = await bsb.currentUser({
      rpc: "home",
      redirect: "/sign-in",
      require: "user",
    });

    expectTypeOf(boot.session.user.id).toEqualTypeOf<string>();
    expectTypeOf(boot.sessionActive).toEqualTypeOf<true>();

    expect(boot.session.user.id).toBe(USER);
    expect(mocks.redirect).not.toHaveBeenCalled();
  });

  it("calls the schema gen recorded for the sessions block, unless told otherwise", async () => {
    const recorded = createNext(
      createSupabase(
        defineSchema({ ...schema.meta, bootstrap: { schema: "api" } }),
      ),
      { env, cacheTags: false, auth: { jwks: signer.jwks } },
    );

    const overridden = createNext(
      createSupabase(
        defineSchema({ ...schema.meta, bootstrap: { schema: "api" } }),
      ),
      {
        env,
        cacheTags: false,
        auth: { jwks: signer.jwks },
        currentUserSchema: "app",
      },
    );

    await signIn();
    await recorded.currentUser({ rpc: "home" });
    await overridden.currentUser({ rpc: "home" });
    await recorded.currentUser({ rpc: "home", schema: "own" });

    expect(calls.map((call) => call.profile)).toEqual(["api", "app", "own"]);
  });

  it("throws a DbException when the wrapper is missing", async () => {
    await signIn();
    vi.mocked(globalThis.fetch).mockResolvedValueOnce(
      Response.json(
        { code: "PGRST202", message: "Could not find the function" },
        { status: 404 },
      ),
    );

    await expect(bsb.currentUser({ rpc: "missing" })).rejects.toMatchObject({
      name: "DbException",
    });
  });
});

describe("bsb.getAccess()", () => {
  const authorizer = defineAuthorizer<"invite" | "export">({
    name: "test",
    key: (ref) => ref,
    evaluate: (request) =>
      request.action === "export"
        ? { outcome: "granted" }
        : { outcome: "denied" },
  });

  const bsb = createNext(createSupabase(schema), {
    env,
    cacheTags: false,
    auth: { jwks: signer.jwks },
    authorizer,
  });

  it("checks permissions for the request's caller", async () => {
    await signIn({ authz_ver: 2 });
    const access = await bsb.getAccess();

    expect(access.session).toMatchObject({ kind: "user" });
    expect(access.authzVersion).toBe(2);
    expect(await access.can("export")).toBe(true);
    expect(await access.can("invite")).toBe(false);
  });

  it("reuses a snapshot or a bootstrap result", async () => {
    await signIn();
    const snapshot = await bsb.getClaims();
    const fromSnapshot = await bsb.getAccess(snapshot);

    expect(fromSnapshot.session).toMatchObject({ kind: "user" });

    const fromBoot = await bsb.getAccess({
      session: fromSnapshot.session,
      sessionActive: true,
      endReason: null,
      authzVersion: 9,
      tokenAuthzVersion: 9,
      stale: false,
      tenant: TENANT,
      data: null,
    });

    expect(fromBoot).toMatchObject({ authzVersion: 9, tenant: TENANT });
  });

  it("denies everything to a signed-out caller", async () => {
    const access = await bsb.getAccess();

    expect(access.session.kind).toBe("none");
    expect(await access.can("export")).toBe(false);
  });
});

describe("root params", () => {
  it("reads locale, brand and tenant, and falls back to the tenant root param", async () => {
    const bsb = createNext(createSupabase(schema), {
      env,
      cacheTags: false,
      auth: { jwks: signer.jwks },
      rootParams: {
        locale: () => Promise.resolve("nl"),
        brand: () => Promise.reject(new Error("outside the root layout")),
        tenant: () => Promise.resolve(TENANT),
      },
    });

    expect(await bsb.locale()).toBe("nl");
    expect(await bsb.brand()).toBeUndefined();
    expect(await bsb.tenant()).toBe(TENANT);

    await signIn();

    expect((await bsb.context()).db.$context.tenant).toBe(TENANT);
  });

  it("reads nothing without them", async () => {
    const bsb = createNext(createSupabase(schema), { env, cacheTags: false });

    expect(await bsb.locale()).toBeUndefined();
  });
});

describe("bsb.currentUser() tables", () => {
  const withTables = (tables?: Record<string, readonly string[]>) =>
    createNext(
      createSupabase(
        defineSchema({
          ...schema.meta,
          bootstrap: {
            schema: "better_supabase",
            ...(tables ? { tables } : {}),
          },
        }),
      ),
      { env, auth: { jwks: signer.jwks } },
    );

  beforeEach(() => {
    vi.spyOn(globalThis, "fetch").mockImplementation(async () =>
      Response.json({
        session_active: true,
        authz_version: 7,
        tenant: null,
        data: {},
      }),
    );
  });

  afterEach(() => {
    vi.restoreAllMocks();
  });

  it("tags the entry with the tables gen recorded for the rpc", async () => {
    await signIn({ tenant_id: "org-1" });
    await withTables({ home: ["customers", "notes"] }).currentUser({
      rpc: "home",
    });

    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      `bsb:session:${USER}`,
      `bsb:session-id:${SESSION}`,
      "bsb:customers@org-1",
      "bsb:customers@*",
      "bsb:notes@org-1",
      "bsb:notes@*",
    );
  });

  it("adds the call's own tables and leaves other rpcs alone", async () => {
    await signIn({ tenant_id: "org-1" });
    const bsb = withTables({ home: ["customers"] });
    await bsb.currentUser({ rpc: "home", tables: ["notes"] });

    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      `bsb:session:${USER}`,
      `bsb:session-id:${SESSION}`,
      "bsb:notes@org-1",
      "bsb:notes@*",
      "bsb:customers@org-1",
      "bsb:customers@*",
    );

    await bsb.currentUser({ rpc: "other" });

    expect(mocks.cacheTag).toHaveBeenLastCalledWith(
      `bsb:session:${USER}`,
      `bsb:session-id:${SESSION}`,
    );
  });
});
