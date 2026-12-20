import { describe, expect, it, vi } from "vitest";

import type { IdempotencyCacheStore } from "../../src/core/cache-idempotency.ts";

import { cacheIdempotency } from "../../src/core/cache-idempotency.ts";
import { memoryDurableCacheStore } from "../../src/core/durable-cache.ts";

const scope = "action:u1:t1";

async function begun(
  claims: ReturnType<typeof cacheIdempotency>,
  key: string,
  fingerprint: string,
) {
  const began = await claims.begin({ key, fingerprint, scope });

  if (!began.ok) {
    throw new Error(began.error.message);
  }

  return began.data;
}

describe("cacheIdempotency", () => {
  it("starts, replays the stored body and refuses another input", async () => {
    const claims = cacheIdempotency({ store: memoryDurableCacheStore() });

    const first = await begun(claims, "k1", "f1");

    expect(first.state).toBe("started");
    expect(typeof first.holder).toBe("string");

    expect((await begun(claims, "k1", "f1")).state).toBe("running");
    expect((await begun(claims, "k1", "f2")).state).toBe("mismatch");

    const completed = await claims.complete({
      key: "k1",
      holder: first.holder!,
      status: 200,
      body: { id: 1 },
      scope,
    });

    expect(completed).toEqual({ ok: true, data: true, error: null });

    expect(await begun(claims, "k1", "f1")).toEqual({
      state: "replay",
      status: 200,
      body: { id: 1 },
      holder: undefined,
    });
    expect(await begun(claims, "k1", "f2")).toMatchObject({
      state: "mismatch",
      body: null,
    });
  });

  it("keeps scopes apart", async () => {
    const claims = cacheIdempotency({ store: memoryDurableCacheStore() });

    await begun(claims, "k1", "f1");

    const other = await claims.begin({
      key: "k1",
      fingerprint: "f1",
      scope: "action:u2:t1",
    });

    expect(other.ok && other.data.state).toBe("started");
  });

  it("frees the key on release, only for its holder", async () => {
    const claims = cacheIdempotency({ store: memoryDurableCacheStore() });
    const first = await begun(claims, "k1", "f1");

    expect(
      await claims.release({ key: "k1", holder: "someone-else", scope }),
    ).toMatchObject({ data: false });
    expect(
      await claims.complete({
        key: "k1",
        holder: "someone-else",
        status: 200,
        body: 1,
        scope,
      }),
    ).toMatchObject({ data: false });

    expect(
      await claims.release({ key: "k1", holder: first.holder!, scope }),
    ).toMatchObject({ data: true });
    expect((await begun(claims, "k1", "f1")).state).toBe("started");
  });

  it("waits for a running call and replays its result", async () => {
    const store = memoryDurableCacheStore();
    const claims = cacheIdempotency({ store, wait: 1000, waitStep: 10 });
    const first = await begun(claims, "k1", "f1");

    const sleep = vi.fn(async () => {
      await claims.complete({
        key: "k1",
        holder: first.holder!,
        status: 200,
        body: "done",
        scope,
      });
    });

    const waiting = cacheIdempotency({
      store,
      wait: 1000,
      waitStep: 10,
      sleep,
    });

    expect(await begun(waiting, "k1", "f1")).toMatchObject({
      state: "replay",
      body: "done",
    });
    expect(sleep).toHaveBeenCalledOnce();
  });

  it("starts again when the running call failed while a repeat waited", async () => {
    const store = memoryDurableCacheStore();
    const claims = cacheIdempotency({ store });
    const first = await begun(claims, "k1", "f1");

    const waiting = cacheIdempotency({
      store,
      wait: 100,
      waitStep: 10,
      sleep: async () => {
        await claims.release({ key: "k1", holder: first.holder!, scope });
      },
    });

    expect((await begun(waiting, "k1", "f1")).state).toBe("started");
  });

  it("answers running after the wait runs out", async () => {
    const store = memoryDurableCacheStore();
    const claims = cacheIdempotency({ store });
    await begun(claims, "k1", "f1");

    const sleep = vi.fn(() => Promise.resolve());
    const waiting = cacheIdempotency({ store, wait: 30, waitStep: 10, sleep });

    expect((await begun(waiting, "k1", "f1")).state).toBe("running");
    expect(sleep).toHaveBeenCalledTimes(3);
  });

  it("answers running when another instance holds the lease", async () => {
    const store = memoryDurableCacheStore();
    const claims = cacheIdempotency({ store });
    const lease = vi.spyOn(store, "lease").mockResolvedValue(false);

    expect((await begun(claims, "k1", "f1")).state).toBe("running");
    expect(lease).toHaveBeenCalledOnce();
  });

  it("works on a store without delete, lease or release", async () => {
    const entries = new Map<string, unknown>();

    const store: IdempotencyCacheStore = {
      get: (key) => Promise.resolve(entries.get(key)),
      set: (key, value) => {
        entries.set(key, value);

        return Promise.resolve();
      },
    };

    const claims = cacheIdempotency({ store });

    const first = await begun(claims, "k1", "f1");
    await claims.release({ key: "k1", holder: first.holder!, scope });

    expect((await begun(claims, "k1", "f1")).state).toBe("started");
  });

  it("treats an entry it did not write as a miss, behind the lease", async () => {
    const store = memoryDurableCacheStore();
    const claims = cacheIdempotency({ store });
    const first = await begun(claims, "k1", "f1");

    vi.spyOn(store, "get").mockResolvedValue({ v: 2 });

    expect(
      await claims.complete({
        key: "k1",
        holder: first.holder!,
        status: 200,
        body: 1,
        scope,
      }),
    ).toMatchObject({ data: false });
    // The first holder's lease still stands, so a new claim waits for it.
    expect((await begun(claims, "k1", "f1")).state).toBe("running");
  });
});
