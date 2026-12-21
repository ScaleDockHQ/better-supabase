import { describe, expect, it, vi } from "vitest";

import {
  encodeCacheTag,
  vercelCdnCache,
  vercelRuntimeCacheAdapter,
} from "../../src/core/cache-vercel.ts";
import { createDurableCache } from "../../src/core/durable-cache.ts";
import { testCacheAdapter } from "../../src/testing/index.ts";

function fakeCache() {
  return {
    get: vi.fn<(key: string) => Promise<unknown>>(() => Promise.resolve(null)),
    set: vi.fn<
      (
        key: string,
        value: unknown,
        options?: { name?: string; tags?: string[]; ttl?: number },
      ) => Promise<void>
    >(() => Promise.resolve()),
    expireTag: vi.fn<(tag: string | string[]) => Promise<void>>(() =>
      Promise.resolve(),
    ),
  };
}

describe("encodeCacheTag", () => {
  it("keeps the tags the library writes", () => {
    expect(encodeCacheTag("bsb:orders")).toBe("bsb:orders");
    expect(encodeCacheTag("bsb:orders@acme")).toBe("bsb:orders@acme");
    expect(encodeCacheTag("bsb:orders@*")).toBe("bsb:orders@*");
    expect(encodeCacheTag("bsb:orders:018f-ab")).toBe("bsb:orders:018f-ab");
    expect(encodeCacheTag("bsb:orders@acme:018f-ab")).toBe(
      "bsb:orders@acme:018f-ab",
    );
    expect(encodeCacheTag("bsb:orders@*:018f-ab")).toBe("bsb:orders@*:018f-ab");
  });

  it("removes the comma of a composite key and every URL delimiter", () => {
    expect(encodeCacheTag("bsb:links:1,2")).toBe("bsb:links:1~2c2");
    expect(encodeCacheTag("bsb:a:x&y#z?w%v+u t")).not.toMatch(/[,&#?% +]/u);
  });

  it("keeps two different tags different", () => {
    expect(encodeCacheTag("a~2c")).not.toBe(encodeCacheTag("a,"));
    expect(encodeCacheTag("é")).toBe("~c3~a9");
  });

  it("drops a tag over 256 bytes", () => {
    expect(encodeCacheTag(`bsb:t:${"x".repeat(251)}`)).toBeUndefined();
    expect(encodeCacheTag(`bsb:t:${"x".repeat(250)}`)).toBeDefined();
  });
});

describe("vercelRuntimeCacheAdapter", () => {
  it("expires the tags of a mutation, once each", async () => {
    const cache = fakeCache();
    const adapter = vercelRuntimeCacheAdapter(() => cache);

    await adapter.invalidate({
      table: "orders",
      tables: ["orders", "orders"],
      ids: ["1", "a,b"],
      tenant: "acme",
    });

    expect(cache.expireTag).toHaveBeenCalledExactlyOnceWith([
      "bsb:orders",
      "bsb:orders@acme",
      "bsb:orders:1",
      "bsb:orders@acme:1",
      "bsb:orders:a~2cb",
      "bsb:orders@acme:a~2cb",
    ]);
  });

  it("splits a large mutation into calls of 16 tags", async () => {
    const cache = fakeCache();
    const adapter = vercelRuntimeCacheAdapter(() => cache);
    const ids = Array.from({ length: 40 }, (_, index) => String(index));

    await adapter.invalidate({ table: "orders", tables: ["orders"], ids });

    const sizes = cache.expireTag.mock.calls.map(([tags]) => tags.length);

    expect(sizes).toEqual([16, 16, 16, 16, 16, 2]);
  });

  it("expires kept tags encoded, in calls of 16", async () => {
    const cache = fakeCache();
    const adapter = vercelRuntimeCacheAdapter(() => cache);

    const tags = Array.from(
      { length: 20 },
      (_, index) => `bsb:t:a,${String(index)}`,
    );

    await adapter.expireTags(tags);

    const calls = cache.expireTag.mock.calls.map(([batch]) => batch);

    expect(calls.map((batch) => batch.length)).toEqual([16, 4]);
    expect(calls[0]?.[0]).toBe("bsb:t:a~2c0");
  });

  it("takes a lease as a lock entry, refuses another holder and releases its own", async () => {
    const entries = new Map<string, unknown>();

    const cache = {
      get: (key: string) => Promise.resolve(entries.get(key)),
      set: (key: string, value: unknown) => {
        entries.set(key, value);

        return Promise.resolve();
      },
      delete: (key: string) => {
        entries.delete(key);

        return Promise.resolve();
      },
      expireTag: () => Promise.resolve(),
    };

    const adapter = vercelRuntimeCacheAdapter(() => cache);

    expect(await adapter.lease("kept:a", "one", 1500)).toBe(true);
    expect(entries.get("lease:kept:a")).toBe("one");
    expect(await adapter.lease("kept:a", "two", 1500)).toBe(false);

    await adapter.release("kept:a", "two");

    expect(entries.has("lease:kept:a")).toBe(true);

    await adapter.release("kept:a", "one");

    expect(await adapter.lease("kept:a", "two", 1500)).toBe(true);
  });

  it("takes the lease from the lease option and writes no lock entry", async () => {
    const cache = fakeCache();

    const lease = {
      lease: vi.fn<
        (key: string, holder: string, ttlMs: number) => Promise<boolean>
      >(() => Promise.resolve(false)),
      release: vi.fn<(key: string, holder: string) => Promise<void>>(() =>
        Promise.resolve(),
      ),
    };

    const adapter = vercelRuntimeCacheAdapter(() => cache, { lease });

    expect(await adapter.lease("kept:a", "one", 1500)).toBe(false);

    await adapter.release("kept:a", "one");

    expect(lease.lease).toHaveBeenCalledExactlyOnceWith("kept:a", "one", 1500);
    expect(lease.release).toHaveBeenCalledExactlyOnceWith("kept:a", "one");
    expect(cache.get).not.toHaveBeenCalled();
    expect(cache.set).not.toHaveBeenCalled();
  });

  it("skips lease lock round trips on miss when lease is false while still coalescing in-process", async () => {
    const createBackend = () => {
      const entries = new Map<string, unknown>();

      return {
        get: vi.fn(async (key: string) => entries.get(key)),
        set: vi.fn(async (key: string, value: unknown) => {
          entries.set(key, value);
        }),
        delete: vi.fn(async (key: string) => {
          entries.delete(key);
        }),
        expireTag: vi.fn(async () => undefined),
      };
    };

    const leasedBackend = createBackend();

    const leasedCache = createDurableCache({
      store: vercelRuntimeCacheAdapter(() => leasedBackend),
    });

    await leasedCache.serve({
      name: "orders",
      key: "kept:orders",
      tags: ["bsb:orders"],
      revalidate: 60,
      expire: 300,
      fill: async () => "v1",
    });

    // Wait for background release() to finish.
    await vi.waitFor(() => {
      expect(leasedBackend.delete).toHaveBeenCalledOnce();
    });

    // Default lock lease: 1 key get + 2 lease gets + 1 release get = 4 gets,
    // 1 lease set + 1 key set = 2 sets, 1 release delete = 7 total backend calls.
    expect(leasedBackend.get).toHaveBeenCalledTimes(4);
    expect(leasedBackend.set).toHaveBeenCalledTimes(2);
    expect(leasedBackend.delete).toHaveBeenCalledOnce();

    const noLeaseBackend = createBackend();

    const noLeaseCache = createDurableCache({
      store: vercelRuntimeCacheAdapter(() => noLeaseBackend, { lease: false }),
    });

    const fill = vi.fn(async () => "v2");

    const [first, second] = await Promise.all([
      noLeaseCache.serve({
        name: "orders",
        key: "kept:orders",
        tags: ["bsb:orders"],
        revalidate: 60,
        expire: 300,
        fill,
      }),
      noLeaseCache.serve({
        name: "orders",
        key: "kept:orders",
        tags: ["bsb:orders"],
        revalidate: 60,
        expire: 300,
        fill,
      }),
    ]);

    expect(first.value).toBe("v2");
    expect(second.value).toBe("v2");
    expect(fill).toHaveBeenCalledOnce();
    // With lease: false: 1 get per concurrent caller before flights dedup + 1 set, 0 lease calls.
    expect(noLeaseBackend.set).toHaveBeenCalledOnce();
    expect(noLeaseBackend.delete).not.toHaveBeenCalled();

    noLeaseBackend.get.mockClear();
    noLeaseBackend.set.mockClear();

    await noLeaseCache.serve({
      name: "invoices",
      key: "kept:invoices",
      tags: ["bsb:invoices"],
      revalidate: 60,
      expire: 300,
      fill: async () => "i1",
    });

    // Single miss with lease: false: 1 get + 1 set = 2 backend calls (5 fewer than default).
    expect(noLeaseBackend.get).toHaveBeenCalledOnce();
    expect(noLeaseBackend.set).toHaveBeenCalledOnce();
    expect(noLeaseBackend.delete).not.toHaveBeenCalled();
  });

  it("sets the lock entry with a ttl in whole seconds", async () => {
    const cache = fakeCache();
    const adapter = vercelRuntimeCacheAdapter(() => cache);

    await adapter.lease("kept:a", "one", 1500);

    expect(cache.set).toHaveBeenCalledWith("lease:kept:a", "one", { ttl: 2 });
  });

  it("opens the cache on first use, in its namespace", async () => {
    const cache = fakeCache();

    const getCache = vi.fn<(options?: { namespace?: string }) => typeof cache>(
      () => cache,
    );

    const adapter = vercelRuntimeCacheAdapter(getCache, { namespace: "app" });

    expect(getCache).not.toHaveBeenCalled();

    await adapter.get("k");
    await adapter.get("k");

    expect(getCache).toHaveBeenCalledExactlyOnceWith({ namespace: "app" });
    expect(cache.get).toHaveBeenCalledWith("k");
  });

  it("stores a value with its tags encoded and its ttl", async () => {
    const cache = fakeCache();
    const adapter = vercelRuntimeCacheAdapter(() => cache);

    await adapter.set("orders:list", [1], {
      ttl: 60,
      tags: ["bsb:orders", "bsb:links:1,2"],
    });

    await adapter.set("plain", 1);

    expect(cache.set).toHaveBeenNthCalledWith(1, "orders:list", [1], {
      ttl: 60,
      tags: ["bsb:orders", "bsb:links:1~2c2"],
    });

    expect(cache.set).toHaveBeenNthCalledWith(2, "plain", 1, {});
  });

  it("deletes an entry by key, and does nothing on a cache without delete", async () => {
    const remove = vi.fn<(key: string) => Promise<void>>(() =>
      Promise.resolve(),
    );

    const withDelete = vercelRuntimeCacheAdapter(() => ({
      ...fakeCache(),
      delete: remove,
    }));

    await withDelete.delete("orders:list");
    await vercelRuntimeCacheAdapter(() => fakeCache()).delete("orders:list");

    expect(remove).toHaveBeenCalledExactlyOnceWith("orders:list");
  });

  it("passes the conformance kit", async () => {
    const report = await testCacheAdapter(
      vercelRuntimeCacheAdapter(() => fakeCache()),
    );

    expect(report.checks.filter((check) => !check.ok)).toEqual([]);
  });

  it("skips storing a durable fill whose tag expired between fill start and store without adding cache calls", async () => {
    let time = 1000;
    const now = () => time;
    const entries = new Map<string, { value: unknown; tags: string[] }>();

    const backend = {
      get: vi.fn(async (key: string) => entries.get(key)?.value),
      set: vi.fn(
        async (
          key: string,
          value: unknown,
          options?: { name?: string; tags?: string[]; ttl?: number },
        ) => {
          entries.set(key, { value, tags: [...(options?.tags ?? [])] });
        },
      ),
      delete: vi.fn(async (key: string) => {
        entries.delete(key);
      }),
      expireTag: vi.fn(async (tag: string | string[]) => {
        const set = new Set(Array.isArray(tag) ? tag : [tag]);

        for (const [key, entry] of entries) {
          if (entry.tags.some((t) => set.has(t))) {
            entries.delete(key);
          }
        }
      }),
    };

    const store = vercelRuntimeCacheAdapter(() => backend, {
      now,
      lease: { lease: async () => true, release: async () => undefined },
    });

    const cache = createDurableCache({ store, now });

    // Baseline normal miss + hit: 0 extra backend calls.
    const unrelatedFirst = await cache.serve({
      name: "customers",
      key: "kept:customers",
      tags: ["bsb:customers"],
      revalidate: 60,
      expire: 300,
      fill: async () => "c1",
    });

    expect(unrelatedFirst).toMatchObject({ outcome: "miss", value: "c1" });
    expect(backend.get).toHaveBeenCalledOnce();
    expect(backend.set).toHaveBeenCalledOnce();
    expect(backend.delete).toHaveBeenCalledTimes(0);

    // Fill starts at t=1000, mutation expires bsb:invoices at t=1001 before fill returns.
    const raced = await cache.serve({
      name: "invoices",
      key: "kept:invoices",
      tags: ["bsb:invoices", "bsb:invoices@acme"],
      revalidate: 60,
      expire: 300,
      fill: async () => {
        time += 1;
        await cache.adapter.invalidate({
          table: "invoices",
          tables: ["invoices"],
          ids: [],
          tenant: "acme",
        });
        time += 1;

        return "stale";
      },
    });

    expect(raced).toMatchObject({ outcome: "miss", value: "stale" });
    // Stale write was skipped entirely (still only 1 set from the baseline customers entry).
    expect(backend.set).toHaveBeenCalledOnce();
    expect(entries.has("kept:invoices")).toBe(false);

    // Next read misses and fills the fresh value, then hits.
    time += 1;

    const fresh = await cache.serve({
      name: "invoices",
      key: "kept:invoices",
      tags: ["bsb:invoices", "bsb:invoices@acme"],
      revalidate: 60,
      expire: 300,
      fill: async () => "fresh",
    });

    expect(fresh).toMatchObject({ outcome: "miss", value: "fresh" });
    expect(backend.set).toHaveBeenCalledTimes(2);

    const hit = await cache.serve({
      name: "invoices",
      key: "kept:invoices",
      tags: ["bsb:invoices", "bsb:invoices@acme"],
      revalidate: 60,
      expire: 300,
      fill: async () => "should-not-run",
    });

    expect(hit).toMatchObject({ outcome: "hit", value: "fresh" });

    // Unrelated tag still hits without refilling.
    const unrelatedHit = await cache.serve({
      name: "customers",
      key: "kept:customers",
      tags: ["bsb:customers"],
      revalidate: 60,
      expire: 300,
      fill: async () => "should-not-run",
    });

    expect(unrelatedHit).toMatchObject({ outcome: "hit", value: "c1" });
    expect(backend.delete).toHaveBeenCalledTimes(0);
  });

  it("cleans up an in-flight set overtaken by tag expiry without disturbing a newer fill on the same adapter", async () => {
    let time = 2000;
    const now = () => time;
    const entries = new Map<string, { value: unknown; tags: string[] }>();
    const firstSetGate = Promise.withResolvers<void>();
    let setCalls = 0;

    const backend = {
      get: vi.fn(async (key: string) => entries.get(key)?.value),
      set: vi.fn(
        async (
          key: string,
          value: unknown,
          options?: { name?: string; tags?: string[]; ttl?: number },
        ) => {
          setCalls += 1;

          if (setCalls === 1) {
            await firstSetGate.promise;
          }

          entries.set(key, { value, tags: [...(options?.tags ?? [])] });
        },
      ),
      delete: vi.fn(async (key: string) => {
        entries.delete(key);
      }),
      expireTag: vi.fn(async (tag: string | string[]) => {
        const set = new Set(Array.isArray(tag) ? tag : [tag]);

        for (const [key, entry] of entries) {
          if (entry.tags.some((t) => set.has(t))) {
            entries.delete(key);
          }
        }
      }),
    };

    const adapter = vercelRuntimeCacheAdapter(() => backend, { now });

    // Case 1: set starts at t=2000, tag expires at t=2001 while set is in flight -> deleted after set finishes.
    const staleWrite = adapter.set(
      "kept:race",
      { storedAt: 2000, revalidate: 60, value: "stale" },
      { ttl: 300, tags: ["bsb:orders"] },
    );

    time = 2001;
    await adapter.expireTags(["bsb:orders"]);

    firstSetGate.resolve();
    await staleWrite;

    expect(entries.has("kept:race")).toBe(false);
    expect(backend.delete).toHaveBeenCalledExactlyOnceWith("kept:race");

    // Case 2: overlapping newer fill starts while an older set is in flight -> newer fill wins and survives.
    const olderGate = Promise.withResolvers<void>();
    setCalls = 0;
    backend.set.mockImplementation(async (key, value, options) => {
      setCalls += 1;

      if (setCalls === 1) {
        await olderGate.promise;
      }

      entries.set(key, { value, tags: [...(options?.tags ?? [])] });
    });

    time = 2010;

    const olderWrite = adapter.set(
      "kept:overlap",
      { storedAt: 2010, revalidate: 60, value: "old" },
      { ttl: 300, tags: ["bsb:orders"] },
    );

    time = 2011;
    await adapter.expireTags(["bsb:orders"]);

    time = 2012;

    const newerWrite = adapter.set(
      "kept:overlap",
      { storedAt: 2012, revalidate: 60, value: "new" },
      { ttl: 300, tags: ["bsb:orders"] },
    );

    olderGate.resolve();
    await Promise.all([olderWrite, newerWrite]);

    expect(await adapter.get("kept:overlap")).toEqual({
      storedAt: 2012,
      revalidate: 60,
      value: "new",
    });
  });
});

describe("vercelCdnCache", () => {
  const sdk = () => ({
    addCacheTag: vi.fn<(tag: string | string[]) => Promise<void>>(() =>
      Promise.resolve(),
    ),
    invalidateByTag: vi.fn<(tag: string | string[]) => Promise<void>>(() =>
      Promise.resolve(),
    ),
  });

  it("invalidates by tag", async () => {
    const functions = sdk();
    const cdn = vercelCdnCache(functions);

    await cdn.invalidate({ table: "orders", tables: ["orders"], ids: ["9"] });

    expect(functions.invalidateByTag).toHaveBeenCalledWith([
      "bsb:orders",
      "bsb:orders@*",
      "bsb:orders:9",
      "bsb:orders@*:9",
    ]);

    await cdn.invalidate({
      table: "orders",
      tables: ["orders"],
      ids: ["9"],
      tenant: "acme",
    });

    expect(functions.invalidateByTag).toHaveBeenLastCalledWith([
      "bsb:orders",
      "bsb:orders@acme",
      "bsb:orders:9",
      "bsb:orders@acme:9",
    ]);
  });

  it("tags a response with encoded tags, at most 128", async () => {
    const functions = sdk();
    const cdn = vercelCdnCache(functions);

    await cdn.tag("bsb:links:1,2", "bsb:links");

    expect(functions.addCacheTag).toHaveBeenCalledWith([
      "bsb:links:1~2c2",
      "bsb:links",
    ]);

    await cdn.tag(
      ...Array.from({ length: 200 }, (_, index) => `bsb:t:${String(index)}`),
    );

    expect(functions.addCacheTag.mock.calls.at(-1)?.[0]).toHaveLength(128);
  });

  it("does not call addCacheTag without a usable tag", async () => {
    const functions = sdk();
    await vercelCdnCache(functions).tag(`bsb:t:${"x".repeat(300)}`);

    expect(functions.addCacheTag).not.toHaveBeenCalled();
  });

  it("passes the conformance kit", async () => {
    const report = await testCacheAdapter(vercelCdnCache(sdk()));

    expect(report.checks.filter((check) => !check.ok)).toEqual([]);
  });
});
