import { describe, expect, it } from "vitest";

import {
  postgresDurableCacheLease,
  postgresDurableCacheStore,
} from "../../src/cache-postgres/durable-cache.ts";
import { vercelRuntimeCacheAdapter } from "../../src/core/cache-vercel.ts";
import { createDurableCache } from "../../src/core/durable-cache.ts";
import { dbError } from "../../src/core/errors.ts";
import { err } from "../../src/core/result.ts";
import { memoryStore } from "./memory-store.ts";

describe("postgresDurableCacheStore", () => {
  it("stores the envelope as JSON bytes with its tags and ttl", async () => {
    const tables = memoryStore();
    const store = postgresDurableCacheStore({ client: tables });
    const before = Date.now();

    await store.set(
      "kept:a",
      { storedAt: before, revalidate: 60, value: [1] },
      { ttl: 600, tags: ["bsb:invoices"] },
    );

    const entry = tables.entries.get("kept:a");

    expect(entry?.tags).toEqual(["bsb:invoices"]);
    expect(entry?.meta).toEqual({ kind: "durable" });
    // The entry counts as stored when its fill started, the envelope's time.
    expect(entry?.storedAt).toBe(before);
    expect(entry?.expiresAt ?? 0).toBeGreaterThanOrEqual(before + 600_000);
    expect(await store.get("kept:a")).toEqual({
      storedAt: before,
      revalidate: 60,
      value: [1],
    });
  });

  it("misses after a write to a table and after delete", async () => {
    const tables = memoryStore();

    const cache = createDurableCache({
      store: postgresDurableCacheStore({ client: tables }),
    });

    const call = {
      name: "f",
      key: "kept:a",
      tags: ["bsb:invoices"],
      revalidate: 60,
      expire: 600,
    };

    await cache.serve({ ...call, fill: () => Promise.resolve(1) });
    await new Promise((resolve) => {
      setTimeout(resolve, 2);
    });
    await cache.adapter.invalidate({
      table: "invoices",
      tables: ["invoices"],
      ids: [],
    });
    await new Promise((resolve) => {
      setTimeout(resolve, 2);
    });

    expect(
      await cache.serve({ ...call, fill: () => Promise.resolve(2) }),
    ).toMatchObject({ outcome: "miss", value: 2 });

    await postgresDurableCacheStore({ client: tables }).delete?.("kept:a");

    expect(tables.entries.has("kept:a")).toBe(false);
  });

  it("throws the store's error, so the cache reads through", async () => {
    const tables = memoryStore();

    const failing = {
      ...tables,
      lookup: () => Promise.resolve(err(dbError("network", "down"))),
    };

    await expect(
      postgresDurableCacheStore({ client: failing }).get("kept:a"),
    ).rejects.toThrow("down");
  });
});

describe("postgresDurableCacheLease", () => {
  it("gives one holder the lease until it releases it", async () => {
    const lease = postgresDurableCacheLease({ client: memoryStore() });

    expect(await lease.lease("kept:a", "one", 1000)).toBe(true);
    expect(await lease.lease("kept:a", "two", 1000)).toBe(false);

    await lease.release("kept:a", "one");

    expect(await lease.lease("kept:a", "two", 1000)).toBe(true);
  });

  it("lets one of two Runtime Cache instances fill a missing entry", async () => {
    const entries = new Map<string, unknown>();

    // Every get answers "missing" until a set lands, as two instances that
    // read the Runtime Cache at the same moment both see.
    const runtimeCache = () => ({
      get: async (key: string) => {
        await Promise.resolve();

        return entries.get(key);
      },
      set: (key: string, value: unknown) => {
        entries.set(key, value);

        return Promise.resolve();
      },
      expireTag: () => Promise.resolve(),
    });

    const lease = postgresDurableCacheLease({ client: memoryStore() });
    let fills = 0;

    const instance = () =>
      createDurableCache({
        store: vercelRuntimeCacheAdapter(runtimeCache, { lease }),
        wait: 200,
      });

    const fill = async () => {
      fills += 1;
      await new Promise((resolve) => {
        setTimeout(resolve, 20);
      });

      return "value";
    };

    const call = {
      name: "f",
      key: "kept:a",
      tags: [],
      revalidate: 60,
      expire: 600,
    };

    const served = await Promise.all([
      instance().serve({ ...call, fill }),
      instance().serve({ ...call, fill }),
    ]);

    expect(served.map((entry) => entry.value)).toEqual(["value", "value"]);
    expect(fills).toBe(1);
  });
});
