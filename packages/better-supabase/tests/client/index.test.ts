import type * as Ssr from "@supabase/ssr";
import type {
  AuthChangeEvent,
  Session,
  SupabaseClient,
} from "@supabase/supabase-js";

import { describe, expect, it, vi } from "vitest";

import type { Executor } from "../../src/core/executor.ts";

import {
  bindClient,
  createClient,
  memoryEngine,
} from "../../src/client/index.ts";
import { createSupabase } from "../../src/core/define.ts";
import { ok } from "../../src/core/result.ts";
import { currentTenant } from "../../src/core/tenant-source.ts";
import { EnvValidationError } from "../../src/env/index.ts";
import { capturingClient } from "../fixtures/client.ts";
import { schema } from "../fixtures/generated-camel.ts";

const browserClients = vi.hoisted((): unknown[][] => []);

vi.mock("@supabase/ssr", async (importOriginal) => {
  const actual = await importOriginal<typeof Ssr>();

  return {
    ...actual,
    createBrowserClient: (url: string, key: string, options: object) => {
      browserClients.push([url, key, options]);

      return actual.createBrowserClient(url, key, options as never);
    },
  };
});

const betterSupabase = createSupabase(schema);
const URL_BASE = "https://abcdefghijklmnopqrst.supabase.co";

const ANON = {
  actor: { id: "anon", kind: "anon", role: "anon" },
  claims: { role: "anon" },
};

function base64url(text: string): string {
  return btoa(text)
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replace(/[=]+$/, "");
}

function token(payload: unknown): string {
  return `${base64url('{"alg":"none"}')}.${base64url(JSON.stringify(payload))}.sig`;
}

function session(
  accessToken: string,
  user: { id: string; email?: string; role?: string },
): Session {
  // SAFETY: snapshotOf reads only access_token and the user's id, email and role.
  return { access_token: accessToken, user } as unknown as Session;
}

type Listener = (event: AuthChangeEvent, session: Session | null) => void;

function setup(options: { staleTime?: number } = {}) {
  const { client, requests } = capturingClient();
  let emit: Listener = () => undefined;
  const unsubscribe = vi.fn();
  vi.spyOn(client.auth, "onAuthStateChange").mockImplementation((callback) => {
    emit = (event, value) => void callback(event, value);

    return { data: { subscription: { unsubscribe } } } as never;
  });
  const browser = createClient(betterSupabase, { client, ...options });

  return {
    browser,
    client,
    requests,
    unsubscribe,
    emit: (value: Session | null) => {
      emit("SIGNED_IN", value);
    },
  };
}

function verifyingClient(answer: { data: unknown; error: unknown }) {
  let emit: Listener = () => undefined;
  const signOut = vi.fn(async () => ({ error: null }));
  const rpc = vi.fn(async () => answer);
  const schemaOf = vi.fn(() => ({ rpc }));

  const supabase = {
    auth: {
      onAuthStateChange: (callback: Listener) => {
        emit = callback;

        return { data: { subscription: { unsubscribe: vi.fn() } } };
      },
      signOut,
    },
    schema: schemaOf,
  };

  return {
    // SAFETY: bindClient reads auth, schema().rpc() and signOut from it.
    supabase: supabase as unknown as SupabaseClient,
    signOut,
    rpc,
    schemaOf,
    emit: (value: Session | null) => {
      emit("SIGNED_IN", value);
    },
  };
}

const flushTimers = async () => {
  await import("../../src/client/verify-session.ts");

  for (let round = 0; round < 3; round += 1) {
    await new Promise((resolve) => {
      setTimeout(resolve, 0);
    });
  }
};

describe("bindClient verifySession", () => {
  const signedIn = session(token({ sub: "u1", role: "authenticated" }), {
    id: "u1",
  });

  it("signs out locally once the wrapper says the session ended", async () => {
    const fake = verifyingClient({
      data: { session_active: false },
      error: null,
    });

    bindClient(betterSupabase, fake.supabase, {
      verifySession: { rpc: "app" },
    });

    fake.emit(signedIn);
    fake.emit(signedIn);
    await flushTimers();

    expect(fake.schemaOf).toHaveBeenCalledWith("better_supabase");
    expect(fake.rpc).toHaveBeenCalledExactlyOnceWith("bootstrap_app", {
      args: {},
    });
    expect(fake.signOut).toHaveBeenCalledWith({ scope: "local" });
  });

  it("keeps a session that changed while the check was out", async () => {
    const fake = verifyingClient({
      data: { session_active: false },
      error: null,
    });

    bindClient(betterSupabase, fake.supabase, {
      verifySession: { rpc: "app" },
    });

    fake.emit(signedIn);
    fake.emit(
      session(token({ sub: "u2", role: "authenticated" }), { id: "u2" }),
    );
    await flushTimers();

    expect(fake.rpc).toHaveBeenCalledTimes(2);
    expect(fake.signOut).toHaveBeenCalledOnce();
  });

  it("keeps an active session, a failed call and an unverified client", async () => {
    const active = verifyingClient({
      data: { session_active: true },
      error: null,
    });

    bindClient(betterSupabase, active.supabase, {
      verifySession: { rpc: "app", schema: "app_api" },
    });
    active.emit(signedIn);

    const failed = verifyingClient({ data: null, error: { message: "down" } });
    bindClient(betterSupabase, failed.supabase, {
      verifySession: { rpc: "app" },
    });
    failed.emit(signedIn);

    const plain = verifyingClient({
      data: { session_active: false },
      error: null,
    });

    bindClient(betterSupabase, plain.supabase);
    plain.emit(signedIn);

    await flushTimers();

    expect(active.schemaOf).toHaveBeenCalledWith("app_api");
    expect(active.signOut).not.toHaveBeenCalled();
    expect(failed.signOut).not.toHaveBeenCalled();
    expect(plain.rpc).not.toHaveBeenCalled();
  });
});

describe("bindClient without the auth module", () => {
  it("starts signed out and disposes without a subscription", () => {
    const supabase = {} as unknown as SupabaseClient;
    const bound = bindClient(betterSupabase, supabase);

    expect(bound.auth.current()).toEqual({
      status: "signed-out",
      user: null,
      claims: null,
    });
    expect(bound.db.$client).toBe(supabase);
    expect(() => {
      bound.dispose();
    }).not.toThrow();
  });

  it("runs db on the executor a local engine connects, once", async () => {
    const supabase = {} as unknown as SupabaseClient;
    const servers: string[] = [];

    const engine = {
      ...memoryEngine(),
      connect: (server: Executor): Executor => {
        servers.push(server.name);

        return {
          name: "local",
          execute: () => Promise.resolve(ok({ rows: [], count: 3 })),
        };
      },
    };

    const bound = bindClient(betterSupabase, supabase, { engine });

    expect(await bound.db.customers.count().orThrow()).toBe(3);
    expect(bound.db).toBe(bound.db);
    expect(servers).toEqual(["postgrest"]);

    bound.dispose();
  });
});

describe("createClient", () => {
  it("stops following the session after dispose", () => {
    const { browser, emit, unsubscribe } = setup();
    const listener = vi.fn();
    browser.auth.subscribe(listener);
    browser.dispose();

    expect(unsubscribe).toHaveBeenCalledOnce();

    emit(session(token({ sub: "u1" }), { id: "u1" }));

    expect(listener).not.toHaveBeenCalled();
  });

  it("defaults the block tenant to the session's tenant claim", () => {
    const { browser, emit } = setup();

    expect(currentTenant(browser.tenant)).toBeUndefined();

    emit(session(token({ sub: "u1", tenant_id: "org-1" }), { id: "u1" }));

    expect(currentTenant(browser.tenant)).toBe("org-1");
  });

  it("keeps an organization the caller passes", () => {
    const { client } = capturingClient();

    const browser = createClient(betterSupabase, {
      client,
      organization: "org-2",
    });

    expect(browser.tenant).toBe("org-2");
  });

  it("passes staleTime to every query option", () => {
    const { browser } = setup({ staleTime: 30_000 });

    expect(browser.queries.customers.list({}).staleTime).toBe(30_000);
    expect(setup().browser.queries.customers.list({})).not.toHaveProperty(
      "staleTime",
    );
  });

  it("uses the given client and starts loading as anon", () => {
    const { browser, client } = setup();

    expect(browser.supabase).toBe(client);
    expect(browser.betterSupabase).toBe(betterSupabase);
    expect(browser.auth.current()).toEqual({
      status: "loading",
      user: null,
      claims: null,
    });
    expect(browser.db.$context).toEqual(ANON);
    expect(browser.db.$client).toBe(client);
  });

  it("follows the session in the snapshot and the repositories' context", () => {
    const { browser, emit } = setup();

    const claims = {
      sub: "u1",
      role: "authenticated",
      exp: 100,
      app_metadata: { tenant_id: "t1" },
    };

    emit(session(token(claims), { id: "u1", email: "ada@example.test" }));

    expect(browser.auth.current()).toEqual({
      status: "signed-in",
      user: { id: "u1", email: "ada@example.test", role: "authenticated" },
      claims,
    });
    expect(browser.db.$context).toEqual({
      actor: {
        id: "u1",
        kind: "user",
        role: "authenticated",
        email: "ada@example.test",
      },
      claims,
      tenant: "t1",
    });

    emit(null);

    expect(browser.auth.current()).toEqual({
      status: "signed-out",
      user: null,
      claims: null,
    });
    expect(browser.db.$context).toEqual(ANON);
  });

  it("falls back to the user's role when the token has none or is unreadable", () => {
    const { browser, emit } = setup();

    for (const accessToken of [
      "opaque",
      "a.%%%.c",
      `a.${base64url("[1]")}.c`,
      `a.${base64url("null")}.c`,
      token({ role: 7 }),
    ]) {
      emit(null);
      emit(session(accessToken, { id: "u1", role: "member" }));
      const current = browser.auth.current();

      expect(current.status).toBe("signed-in");
      expect(current.user).toEqual({ id: "u1", role: "member" });
      expect(browser.db.$context.actor).toEqual({
        id: "u1",
        kind: "user",
        role: "member",
      });
    }

    emit(null);
    emit(session("opaque", { id: "u1" }));

    expect(browser.auth.current()).toEqual({
      status: "signed-in",
      user: { id: "u1" },
      claims: {},
    });
    expect(browser.db.$context).toEqual({
      actor: { id: "u1", kind: "user" },
      claims: {},
    });
  });

  it("reads the user from the claims when tokens-only cookies left no user object", () => {
    const { browser, emit } = setup();

    // auth-js puts a placeholder there that throws on every other property read.
    const missing = new Proxy(
      {},
      {
        get: (_target, property) => {
          if (property === "__isUserNotAvailableProxy") {
            return true;
          }

          throw new Error(`read ${String(property)}`);
        },
      },
    );

    const claims = {
      sub: "u1",
      email: "ada@example.test",
      role: "authenticated",
    };

    emit(session(token(claims), missing as never));

    expect(browser.auth.current()).toEqual({
      status: "signed-in",
      user: { id: "u1", email: "ada@example.test", role: "authenticated" },
      claims,
    });

    emit(session("opaque", missing as never));

    expect(browser.auth.current().status).toBe("signed-out");
  });

  it("carries the impersonator from the act claim", () => {
    const { browser, emit } = setup();
    emit(
      session(token({ act: { kind: "impersonation", sub: "admin-1" } }), {
        id: "u1",
      }),
    );

    expect(browser.db.$context.actor).toEqual({
      id: "u1",
      kind: "user",
      impersonator: "admin-1",
    });
  });

  it("notifies subscribers when the user or a claim changes, not on a refresh", () => {
    const { browser, emit } = setup();
    const listener = vi.fn();
    const unsubscribe = browser.auth.subscribe(listener);
    const user = { id: "u1" };

    emit(session(token({ exp: 1, tenant_id: "t1" }), user));
    const db = browser.db;
    const snapshot = browser.auth.current();

    expect(listener).toHaveBeenCalledOnce();

    emit(session(token({ exp: 2, iat: 1, jti: "j", tenant_id: "t1" }), user));

    expect(listener).toHaveBeenCalledOnce();
    expect(browser.db).toBe(db);
    expect(browser.auth.current()).toBe(snapshot);

    emit(session(token({ exp: 3, tenant_id: "t2" }), user));

    expect(listener).toHaveBeenCalledTimes(2);
    expect(browser.db).not.toBe(db);
    expect(browser.auth.current().claims).toEqual({ exp: 3, tenant_id: "t2" });

    emit(session(token({ exp: 3, tenant_id: "t2" }), { id: "u2" }));

    expect(listener).toHaveBeenCalledTimes(3);
    expect(browser.auth.current().user?.id).toBe("u2");

    emit(null);
    emit(null);

    expect(listener).toHaveBeenCalledTimes(4);

    unsubscribe();
    emit(session(token({ exp: 3 }), user));

    expect(listener).toHaveBeenCalledTimes(4);
    expect(browser.auth.current().status).toBe("signed-in");
  });

  it("builds query options that run on the current repositories", async () => {
    const { browser, requests } = setup();
    const options = browser.queries.customers.list({ select: ["id"] });

    expect(options.queryKey.slice(0, 3)).toEqual(["bsb", "customers", "list"]);

    const queryFn = options.queryFn as (context: {
      signal: AbortSignal;
    }) => Promise<unknown>;

    await expect(
      queryFn({ signal: new AbortController().signal }),
    ).resolves.toEqual([]);
    expect(requests.map((request) => request.path)).toEqual([
      "/rest/v1/customers",
    ]);
  });

  it("creates a client from env, with cookies or localStorage", () => {
    const env = { url: URL_BASE, publishableKey: "sb_publishable_test" };
    const local = createClient(betterSupabase, { env, storage: "local" });

    expect(local.supabase.storage).toBeDefined();
    expect(local.auth.current().status).toBe("loading");

    const cookies = createClient(betterSupabase, { env });

    expect(cookies.supabase).not.toBe(local.supabase);
    expect(cookies.db.$context).toEqual(ANON);
  });

  it("passes cookies.encode and auth.userStorage to @supabase/ssr", () => {
    const env = { url: URL_BASE, publishableKey: "sb_publishable_test" };

    const userStorage = {
      getItem: () => null,
      setItem: () => undefined,
      removeItem: () => undefined,
    };

    browserClients.length = 0;
    createClient(betterSupabase, { env });
    createClient(betterSupabase, {
      env,
      cookies: { encode: "tokens-only" },
      auth: { userStorage },
    });

    expect(browserClients).toEqual([
      [
        URL_BASE,
        "sb_publishable_test",
        { global: { fetch: expect.any(Function) } },
      ],
      [
        URL_BASE,
        "sb_publishable_test",
        {
          auth: { userStorage },
          cookies: { encode: "tokens-only" },
          global: { fetch: expect.any(Function) },
        },
      ],
    ]);

    const local = createClient(betterSupabase, {
      env,
      storage: "local",
      auth: { userStorage },
    });

    expect(local.auth.current().status).toBe("loading");
  });

  it("needs env or a client, and a valid env", () => {
    expect(() => createClient(betterSupabase)).toThrow(
      "createClient needs `env` ({ url, publishableKey }) or `client`",
    );
    expect(() =>
      createClient(betterSupabase, {
        env: { url: "not a url", publishableKey: "" },
      }),
    ).toThrow(EnvValidationError);
  });
});

describe("bindClient watchStorage", () => {
  function fakeDocument() {
    const target = new EventTarget();

    return Object.assign(target, { visibilityState: "visible" });
  }

  function storageClient(stored: () => Session | null) {
    const supabase = {
      auth: {
        onAuthStateChange: () => ({
          data: { subscription: { unsubscribe: vi.fn() } },
        }),
        getSession: vi.fn(async () => ({
          data: { session: stored() },
          error: null,
        })),
      },
    };

    // SAFETY: bindClient reads onAuthStateChange and getSession from it.
    return supabase as unknown as SupabaseClient & typeof supabase;
  }

  it("re-reads the stored session when the tab becomes visible", async () => {
    const doc = fakeDocument();
    vi.stubGlobal("document", doc);

    try {
      let stored: Session | null = session(token({ sub: "u1" }), { id: "u1" });
      const supabase = storageClient(() => stored);
      const bound = bindClient(betterSupabase, supabase);
      const seen: (string | null)[] = [];

      bound.auth.subscribe(() => {
        seen.push(bound.auth.current().user?.id ?? null);
      });

      doc.dispatchEvent(new Event("visibilitychange"));
      await flushTimers();

      expect(seen).toEqual(["u1"]);

      // The server cleared the cookie: auth-js reports nothing.
      stored = null;
      doc.visibilityState = "hidden";
      doc.dispatchEvent(new Event("visibilitychange"));
      await flushTimers();

      expect(supabase.auth.getSession).toHaveBeenCalledOnce();

      doc.visibilityState = "visible";
      doc.dispatchEvent(new Event("visibilitychange"));
      await flushTimers();

      expect(seen).toEqual(["u1", null]);

      bound.dispose();
      doc.dispatchEvent(new Event("visibilitychange"));
      await flushTimers();

      expect(supabase.auth.getSession).toHaveBeenCalledTimes(2);
    } finally {
      vi.unstubAllGlobals();
    }
  });

  it("stays off with watchStorage false", async () => {
    const doc = fakeDocument();
    vi.stubGlobal("document", doc);

    try {
      const supabase = storageClient(() => null);
      bindClient(betterSupabase, supabase, { watchStorage: false });
      doc.dispatchEvent(new Event("visibilitychange"));
      await flushTimers();

      expect(supabase.auth.getSession).not.toHaveBeenCalled();
    } finally {
      vi.unstubAllGlobals();
    }
  });
});
