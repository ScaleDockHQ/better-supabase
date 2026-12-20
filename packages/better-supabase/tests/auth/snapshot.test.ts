import { describe, expect, it, vi } from "vitest";

import {
  authzVersionOf,
  clearProcessSessionMemo,
  isSessionSnapshot,
  issuedAtOf,
  processSessionMemo,
  sessionCacheKey,
  sessionMemo,
} from "../../src/auth/snapshot.ts";
import { requestAs, server } from "../fixtures/test-server.ts";

interface Value {
  readonly user: string;
  readonly exp: number | null;
}

const memoAt = (now: { ms: number }, max?: number) =>
  sessionMemo<Value>((value) => value.exp, {
    now: () => now.ms,
    ttlMs: 60_000,
    ...(max === undefined ? {} : { max }),
  });

describe("sessionMemo", () => {
  it("counts into shared counters, so two memos report one total", async () => {
    const counters = { hits: 0, misses: 0 };

    const first = sessionMemo<Value>((value) => value.exp, { counters });
    const second = sessionMemo<Value>((value) => value.exp, { counters });
    const load = async () => ({ user: "a", exp: null });

    await first.get("token", load);
    await first.get("token", load);
    await second.get("other", load);

    expect(counters).toEqual({ hits: 1, misses: 2 });
    expect(first.stats()).toEqual({ hits: 1, misses: 2, size: 1 });
    expect(second.stats()).toEqual({ hits: 1, misses: 2, size: 1 });

    first.clear();

    expect(counters).toEqual({ hits: 0, misses: 0 });
  });

  it("shares one in-flight verification between concurrent lookups", async () => {
    const memo = memoAt({ ms: 0 });
    const load = vi.fn(async () => ({ user: "a", exp: null }));

    const [first, second] = await Promise.all([
      memo.get("token", load),
      memo.get("token", load),
    ]);

    expect(first).toBe(second);
    expect(load).toHaveBeenCalledOnce();
    expect(memo.stats()).toEqual({ hits: 1, misses: 1, size: 1 });
  });

  it("answers a lookup from a seeded token without loading", async () => {
    const memo = memoAt({ ms: 0 });
    const load = vi.fn(async () => ({ user: "b", exp: null }));

    await memo.seed("token", { user: "a", exp: null });

    expect(await memo.get("token", load)).toEqual({ user: "a", exp: null });
    expect(await memo.get("other", load)).toEqual({ user: "b", exp: null });
    expect(load).toHaveBeenCalledOnce();
  });

  it("keeps at most max entries and drops the least recently used", async () => {
    const memo = memoAt({ ms: 0 }, 2);
    const load = (user: string) => async () => ({ user, exp: null });

    await memo.get("a", load("a"));
    await memo.get("b", load("b"));
    await memo.get("a", load("a"));
    await memo.get("c", load("c"));

    expect(memo.stats().size).toBe(2);

    const reloaded = vi.fn(load("b"));
    await memo.get("b", reloaded);

    expect(reloaded).toHaveBeenCalledOnce();

    const kept = vi.fn(load("c"));
    await memo.get("c", kept);

    expect(kept).not.toHaveBeenCalled();
  });

  it("never keeps an entry past its token's exp or the ttl", async () => {
    const now = { ms: 1_000_000 };
    const memo = memoAt(now);
    const load = vi.fn(async () => ({ user: "a", exp: 1010 }));

    await memo.get("token", load);
    now.ms = 1_009_000;
    await memo.get("token", load);

    expect(load).toHaveBeenCalledOnce();

    now.ms = 1_010_000;
    await memo.get("token", load);

    expect(load).toHaveBeenCalledTimes(2);

    const lasting = vi.fn(async () => ({ user: "b", exp: null }));
    await memo.get("other", lasting);
    now.ms += 60_000;
    await memo.get("other", lasting);

    expect(lasting).toHaveBeenCalledTimes(2);
  });

  it("caches neither a null result nor a failure", async () => {
    const memo = memoAt({ ms: 0 });
    const empty = vi.fn(async () => null);

    expect(await memo.get("none", empty)).toBeNull();

    await memo.get("none", empty);

    expect(empty).toHaveBeenCalledTimes(2);

    const failing = vi.fn(async (): Promise<Value> => {
      throw new Error("jwks down");
    });

    await expect(memo.get("broken", failing)).rejects.toThrow("jwks down");
    await expect(memo.get("broken", failing)).rejects.toThrow("jwks down");
    expect(failing).toHaveBeenCalledTimes(2);
    expect(memo.stats().size).toBe(0);
  });

  it("answers from a seeded value and evicts a user's entries", async () => {
    const memo = memoAt({ ms: 0 });
    await memo.seed("seeded", { user: "a", exp: null });
    await memo.get("loaded", async () => ({ user: "b", exp: null }));

    const load = vi.fn(async () => ({ user: "a", exp: null }));
    await memo.get("seeded", load);

    expect(load).not.toHaveBeenCalled();

    memo.evict((value) => value.user === "a");
    await memo.get("seeded", load);

    expect(load).toHaveBeenCalledOnce();
    expect(memo.stats().size).toBe(2);
  });

  it("drops a load that an evict overtook before the value arrived", async () => {
    const memo = memoAt({ ms: 0 });
    const { promise, resolve } = Promise.withResolvers<Value>();
    const pending = memo.get("token", () => promise);

    memo.evict((value) => value.user === "a");
    resolve({ user: "a", exp: null });
    await pending;

    const load = vi.fn(async () => ({ user: "fresh", exp: null }));

    expect(await memo.get("token", load)).toEqual({ user: "fresh", exp: null });
    expect(load).toHaveBeenCalledOnce();
  });
});

describe("processSessionMemo", () => {
  it("shares one memo across calls and keeps a custom clock private", async () => {
    clearProcessSessionMemo();

    const first = processSessionMemo<Value>((value) => value.exp);
    const second = processSessionMemo<Value>((value) => value.exp);
    const load = vi.fn(async () => ({ user: "a", exp: null }));

    await first.seed("token", { user: "a", exp: null });

    expect(await second.get("token", load)).toEqual({ user: "a", exp: null });
    expect(load).not.toHaveBeenCalled();

    const clock = { ms: 0 };

    const custom = processSessionMemo<Value>((value) => value.exp, {
      now: () => clock.ms,
    });

    expect(await custom.get("token", load)).toEqual({ user: "a", exp: null });
    expect(load).toHaveBeenCalledOnce();

    clearProcessSessionMemo();
  });
});

describe("sessionCacheKey", () => {
  it("depends on the user, the session and the version, never the token", () => {
    const base = { userId: "u", sessionId: "s", authzVersion: 3 };

    expect(sessionCacheKey(base)).toBe(sessionCacheKey({ ...base }));
    expect(sessionCacheKey(base)).toBe("u:s:3");
    expect(sessionCacheKey({ ...base, authzVersion: 4 })).not.toBe(
      sessionCacheKey(base),
    );
    expect(
      sessionCacheKey({ userId: "u", sessionId: null, authzVersion: null }),
    ).toBe("u:-:0");
  });
});

describe("claims", () => {
  it("reads iat and authz_ver as numbers, else null", () => {
    expect(issuedAtOf({ iat: 10 })).toBe(10);
    expect(issuedAtOf({ iat: "10" })).toBeNull();
    expect(authzVersionOf({ authz_ver: 2 })).toBe(2);
    expect(authzVersionOf({})).toBeNull();
  });
});

describe("snapshots", () => {
  it("brands the snapshots it builds, and a copy is not one", async () => {
    const snapshot = await server.snapshot(await requestAs({ role: "m" }));

    expect(isSessionSnapshot(snapshot)).toBe(true);
    expect(isSessionSnapshot(structuredClone(snapshot))).toBe(false);
    expect(isSessionSnapshot({ ...snapshot })).toBe(false);
  });

  it("builds one context per snapshot and tenant", async () => {
    const snapshot = await server.snapshot(await requestAs({ role: "m" }));

    const first = await server.contextFromSession(snapshot);
    const again = await server.contextFromSession(snapshot);

    const tenant = await server.contextFromSession(snapshot, { tenant: "t1" });

    expect(again).toBe(first);
    expect(tenant).not.toBe(first);
    expect(await server.contextFromSession(snapshot, { tenant: "t1" })).toBe(
      tenant,
    );
  });
});

describe("processSessionMemo counters", () => {
  it("attaches counters to the shared memo instead of making a private one", async () => {
    clearProcessSessionMemo();

    const counters = { hits: 0, misses: 0 };
    const proxy = processSessionMemo<Value>((value) => value.exp);

    const render = processSessionMemo<Value>((value) => value.exp, {
      counters,
    });

    const load = vi.fn(async () => ({ user: "a", exp: null }));

    await proxy.seed("token", { user: "a", exp: null });
    await render.get("token", load);

    expect(load).not.toHaveBeenCalled();
    expect(counters).toEqual({ hits: 1, misses: 0 });

    clearProcessSessionMemo();
  });
});
