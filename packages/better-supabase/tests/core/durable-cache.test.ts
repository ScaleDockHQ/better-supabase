import { createHash } from "node:crypto";
import { describe, expect, it, vi } from "vitest";

import type {
  DurableCacheCall,
  DurableCacheSkip,
  DurableCacheStore,
} from "../../src/core/durable-cache.ts";

import { canonicalJson } from "../../src/core/canonical-json.ts";
import {
  DURABLE_CACHE_LIMITS,
  createDurableCache,
  durableCacheKey,
  durableCacheVersionOf,
  memoryDurableCacheStore,
  schemaHashOf,
} from "../../src/core/durable-cache.ts";
import { VERSION } from "../../src/core/version.ts";

function clock(start = 1_000_000): {
  now: () => number;
  tick: (ms: number) => void;
} {
  let at = start;

  return {
    now: () => at,
    tick: (ms) => {
      at += ms;
    },
  };
}

function call<T>(
  fill: () => Promise<T>,
  overrides: Partial<DurableCacheCall<T>> = {},
): DurableCacheCall<T> {
  return {
    name: "open-invoices",
    key: "kept:a",
    tags: ["bsb:invoices"],
    revalidate: 60,
    expire: 3600,
    fill,
    ...overrides,
  };
}

describe("durableCacheKey", () => {
  it("is the same for arguments with keys in another order", async () => {
    const one = await durableCacheKey({
      name: "f",
      args: [{ a: 1, b: 2 }],
      share: "u1",
      version: "v",
    });

    const two = await durableCacheKey({
      name: "f",
      args: [{ b: 2, a: 1 }],
      share: "u1",
      version: "v",
    });

    expect(one).toBe(two);
    expect(one).toMatch(/^durable:[0-9a-f]{64}$/);
  });

  it("differs by name, arguments, share key and version", async () => {
    const base = { name: "f", args: [1], share: "u1", version: "v" };

    const keys = await Promise.all([
      durableCacheKey(base),
      durableCacheKey({ ...base, name: "g" }),
      durableCacheKey({ ...base, args: [2] }),
      durableCacheKey({ ...base, share: "u2" }),
      durableCacheKey({ ...base, version: "w" }),
    ]);

    expect(new Set(keys).size).toBe(5);
  });

  it("hashes the schema metadata into a short version", async () => {
    const one = await durableCacheVersionOf({ tables: { a: 1 } });

    expect(one).toHaveLength(16);
    expect(await durableCacheVersionOf({ tables: { a: 2 } })).not.toBe(one);
  });

  it("carries the package version, so an upgrade starts new entries", async () => {
    const parts = { name: "f", args: [1], share: "u1", version: "v" };

    const hash = createHash("sha256")
      .update(canonicalJson(["f", [1], "u1", "v", VERSION]))
      .digest("hex");

    expect(await durableCacheKey(parts)).toBe(`durable:${hash}`);
  });
});

describe("schemaHashOf", () => {
  it("hashes each meta object once and follows a gen run", async () => {
    const meta = { tables: { a: 1 } };
    const first = schemaHashOf(meta);

    expect(schemaHashOf(meta)).toBe(first);
    expect(await first).toBe(await durableCacheVersionOf(meta));
    expect(await schemaHashOf({ tables: { a: 2 } })).not.toBe(await first);
  });

  it("is null without a generated schema", async () => {
    expect(await schemaHashOf(undefined)).toBeNull();
  });
});

describe("createDurableCache", () => {
  it("fills on a miss and serves the stored value until it is stale", async () => {
    const time = clock();
    const store = memoryDurableCacheStore({ now: time.now });
    const cache = createDurableCache({ store, now: time.now });
    const fill = vi.fn(() => Promise.resolve({ ok: true, data: [1] }));

    expect(await cache.serve(call(fill))).toMatchObject({
      outcome: "miss",
      value: { ok: true, data: [1] },
    });

    time.tick(59_000);

    expect(await cache.serve(call(fill))).toEqual({
      outcome: "hit",
      value: { ok: true, data: [1] },
    });
    expect(fill).toHaveBeenCalledOnce();
  });

  it("returns what JSON gives back on a miss, as a hit would", async () => {
    const cache = createDurableCache({ store: memoryDurableCacheStore() });
    const at = new Date(0);

    const served = await cache.serve(
      call(() => Promise.resolve({ at, gone: undefined })),
    );

    expect(served.value).toEqual({ at: at.toISOString() });
  });

  it("serves a stale entry and refreshes it in the background", async () => {
    const time = clock();

    const cache = createDurableCache({
      store: memoryDurableCacheStore({ now: time.now }),
      now: time.now,
    });

    let value = 1;
    const background: Promise<unknown>[] = [];

    await cache.serve(call(() => Promise.resolve(value)));
    time.tick(61_000);
    value = 2;

    const stale = await cache.serve(
      call(() => Promise.resolve(value), {
        background: (work) => background.push(work),
      }),
    );

    expect(stale).toEqual({ outcome: "stale", value: 1 });
    expect(background).toHaveLength(1);

    await Promise.all(background);

    expect(await cache.serve(call(() => Promise.resolve(3)))).toEqual({
      outcome: "hit",
      value: 2,
    });
  });

  it("misses once a tag of the entry expires", async () => {
    const time = clock();

    const cache = createDurableCache({
      store: memoryDurableCacheStore({ now: time.now }),
      now: time.now,
    });

    await cache.serve(call(() => Promise.resolve(1)));
    time.tick(1);
    await cache.adapter.invalidate({
      table: "invoices",
      tables: ["invoices"],
      ids: [],
    });
    time.tick(1);

    expect(await cache.serve(call(() => Promise.resolve(2)))).toMatchObject({
      outcome: "miss",
      value: 2,
    });
  });

  it("misses after a tag expired while the fill was reading", async () => {
    const time = clock();

    const cache = createDurableCache({
      store: memoryDurableCacheStore({ now: time.now }),
      now: time.now,
    });

    await cache.serve(
      call(async () => {
        // The fill read version 1; a write then commits and expires the tag.
        time.tick(1);
        await cache.adapter.invalidate({
          table: "invoices",
          tables: ["invoices"],
          ids: [],
        });
        time.tick(1);

        return 1;
      }),
    );
    time.tick(1);

    expect(await cache.serve(call(() => Promise.resolve(2)))).toMatchObject({
      outcome: "miss",
      value: 2,
    });
  });

  it.each([
    [
      "error",
      () => Promise.resolve({ ok: false, error: { code: "unknown" } }),
      {},
    ],
    ["value", () => Promise.resolve({ n: 10n }), {}],
    ["size", () => Promise.resolve("x".repeat(DURABLE_CACHE_LIMITS.bytes)), {}],
    [
      "tags",
      () => Promise.resolve(1),
      {
        tags: Array.from(
          { length: DURABLE_CACHE_LIMITS.tags + 1 },
          (_, i) => `t${String(i)}`,
        ),
      },
    ],
    ["tag", () => Promise.resolve(1), { tags: ["x".repeat(300)] }],
  ] as const)(
    "skips the store for reason %s",
    async (reason, fill, overrides) => {
      const store = memoryDurableCacheStore();
      const set = vi.spyOn(store, "set");
      const skips: DurableCacheSkip[] = [];

      const cache = createDurableCache({
        store,
        onSkip: (skip) => skips.push(skip),
      });

      const served = await cache.serve(call<unknown>(fill, overrides));

      expect(served.outcome).toBe("miss");
      expect(set).not.toHaveBeenCalled();
      expect(skips).toEqual([
        expect.objectContaining({
          name: "open-invoices",
          key: "kept:a",
          reason,
        }),
      ]);
    },
  );

  it("reads through and reports when the store fails", async () => {
    const errors: unknown[] = [];

    const broken: DurableCacheStore = {
      get: () => Promise.reject(new Error("down")),
      set: () => Promise.reject(new Error("down")),
      expireTags: () => Promise.resolve(),
    };

    const cache = createDurableCache({
      store: broken,
      onError: (e) => errors.push(e),
    });

    expect(await cache.serve(call(() => Promise.resolve(1)))).toMatchObject({
      outcome: "miss",
      value: 1,
    });
    expect(errors).toHaveLength(2);
  });

  it("ignores a stored value that is not an envelope", async () => {
    const store = memoryDurableCacheStore();
    await store.set("kept:a", "junk", { ttl: 60, tags: [] });
    const cache = createDurableCache({ store });

    expect((await cache.serve(call(() => Promise.resolve(1)))).outcome).toBe(
      "miss",
    );
  });
});

describe("memoryDurableCacheStore", () => {
  it("drops an entry after its ttl and after delete", async () => {
    const time = clock();
    const store = memoryDurableCacheStore({ now: time.now });

    await store.set("a", 1, { ttl: 10, tags: [] });
    await store.set("b", 2, { ttl: 10, tags: [] });
    await store.delete?.("b");

    expect(await store.get("a")).toBe(1);
    expect(await store.get("b")).toBeUndefined();

    time.tick(10_000);

    expect(await store.get("a")).toBeUndefined();
  });

  it("keeps an entry stored after its tag expired", async () => {
    const time = clock();
    const store = memoryDurableCacheStore({ now: time.now });

    await store.expireTags(["t"]);
    time.tick(1);
    await store.set("a", 1, { ttl: 10, tags: ["t"] });

    expect(await store.get("a")).toBe(1);
  });
});

describe("createDurableCache fills once", () => {
  it("runs one fill for concurrent misses in one process", async () => {
    const cache = createDurableCache({ store: memoryDurableCacheStore() });
    const fill = vi.fn(() => Promise.resolve({ total: 1 }));

    const [first, second] = await Promise.all([
      cache.serve(call(fill)),
      cache.serve(call(fill)),
    ]);

    expect(fill).toHaveBeenCalledOnce();
    expect(first.outcome).toBe("miss");
    expect(second).toEqual({ value: { total: 1 }, outcome: "wait" });
  });

  it("lets another instance wait for the fill that holds the lease", async () => {
    const store = memoryDurableCacheStore();
    const one = createDurableCache({ store });
    const two = createDurableCache({ store, wait: 1000 });

    let finish = (_value: number): void => {};

    const slow = vi.fn(
      () =>
        new Promise<number>((resolve) => {
          finish = resolve;
        }),
    );

    const fast = vi.fn(() => Promise.resolve(2));
    const filling = one.serve(call(slow));

    await vi.waitFor(() => {
      expect(slow).toHaveBeenCalledWith();
    });

    const waiting = two.serve(call(fast));

    finish(1);

    expect(await filling).toMatchObject({ value: 1, outcome: "miss" });
    expect(await waiting).toEqual({ value: 1, outcome: "wait" });
    expect(fast).not.toHaveBeenCalled();
  });

  it("fills itself once the wait runs out", async () => {
    const store = memoryDurableCacheStore();
    await store.lease?.("kept:a", "someone else", 60_000);

    const cache = createDurableCache({ store, wait: 50 });
    const served = await cache.serve(call(() => Promise.resolve(3)));

    expect(served).toMatchObject({ value: 3, outcome: "miss" });
  });

  it("releases the lease after the fill", async () => {
    const store = memoryDurableCacheStore();
    const cache = createDurableCache({ store });

    await cache.serve(call(() => Promise.resolve(1), { key: "kept:b" }));

    expect(await store.lease?.("kept:b", "next", 1000)).toBe(true);
  });

  it("starts one refresh for a stale entry and none while another holds the lease", async () => {
    const time = clock();
    const store = memoryDurableCacheStore({ now: time.now });
    const cache = createDurableCache({ store, now: time.now });
    const background: Promise<unknown>[] = [];

    await cache.serve(call(() => Promise.resolve(1)));
    time.tick(61_000);

    const refill = vi.fn(() => Promise.resolve(2));

    const stale = call(refill, {
      background: (pending) => {
        background.push(pending);
      },
    });

    await Promise.all([cache.serve(stale), cache.serve(stale)]);
    await Promise.all(background);

    expect(background).toHaveLength(1);
    expect(refill).toHaveBeenCalledOnce();

    time.tick(61_000);
    await store.lease?.("kept:a", "another instance", 60_000);
    await cache.serve(stale);
    await Promise.all(background);

    expect(refill).toHaveBeenCalledOnce();
  });

  it("fills when the lease call fails, and reports it", async () => {
    const errors: unknown[] = [];

    const store: DurableCacheStore = {
      ...memoryDurableCacheStore(),
      lease: () => Promise.reject(new Error("lock down")),
    };

    const cache = createDurableCache({
      store,
      onError: (error) => errors.push(error),
    });

    expect(await cache.serve(call(() => Promise.resolve(4)))).toMatchObject({
      value: 4,
      outcome: "miss",
    });
    expect(errors).toHaveLength(1);
  });
});
