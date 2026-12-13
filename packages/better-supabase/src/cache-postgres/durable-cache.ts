import type {
  DurableCacheLease,
  DurableCacheStore,
} from "../core/durable-cache.ts";
import type { PostgresCacheSource, PostgresCacheTables } from "./store.ts";

import { storeOf } from "./store.ts";

const encoder = new TextEncoder();
const decoder = new TextDecoder();

type Store = ReturnType<typeof storeOf>;

/**
 * The envelope's `storedAt` (when its fill started reading), else `at`, so a
 * tag expired while the fill ran expires the entry (`storedAtOf` in
 * `core/durable-cache.ts`, kept apart so this entry stays small).
 */
function storedAtOf(value: unknown, at: number): number {
  const storedAt =
    typeof value === "object" && value !== null && "storedAt" in value
      ? value.storedAt
      : undefined;

  return typeof storedAt === "number" ? Math.min(storedAt, at) : at;
}

const leaseOf = (store: Store): DurableCacheLease => ({
  async lease(key, holder, ttlMs) {
    const leased = await store.lease(key, holder, ttlMs);

    if (!leased.ok) {
      throw new Error(leased.error.message);
    }

    return leased.data;
  },
  async release(key, holder) {
    const released = await store.release(key, holder);

    if (!released.ok) {
      throw new Error(released.error.message);
    }
  },
});

/**
 * The fill lease of `postgresDurableCacheStore` without its entries, for a
 * store that has no set-if-absent. Postgres takes the lease in one statement,
 * so exactly one instance fills a missing key while the entries stay in the
 * Runtime Cache:
 *
 * ```ts
 * vercelRuntimeCacheAdapter(getCache, {
 *   lease: postgresDurableCacheLease({ client }),
 * });
 * ```
 */
export function postgresDurableCacheLease(
  options: PostgresCacheTables & PostgresCacheSource,
): DurableCacheLease {
  return leaseOf(storeOf(options));
}

/**
 * A `DurableCacheStore` for `bsb.durableCached()` in the tables of
 * `postgresCacheSql()`, next to the Next.js handler's entries. A write expires
 * its entries on every instance. A failed call throws, and
 * `bsb.durableCached()` then reads through.
 */
export function postgresDurableCacheStore(
  options: PostgresCacheTables & PostgresCacheSource,
): DurableCacheStore {
  const store = storeOf(options);

  return {
    async get(key) {
      const found = await store.lookup(key);

      if (!found.ok) {
        throw new Error(found.error.message);
      }

      const entry = found.data?.entry;

      const value: unknown = entry
        ? JSON.parse(decoder.decode(entry.value))
        : undefined;

      return value;
    },
    async set(key, value, setOptions) {
      const now = Date.now();

      const written = await store.set({
        key,
        value: encoder.encode(JSON.stringify(value)),
        tags: setOptions.tags,
        storedAt: storedAtOf(value, now),
        expiresAt: now + setOptions.ttl * 1000,
        meta: { kind: "durable" },
      });

      if (!written.ok) {
        throw new Error(written.error.message);
      }
    },
    async expireTags(tags) {
      const marked = await store.markTags(tags);

      if (!marked.ok) {
        throw new Error(marked.error.message);
      }
    },
    async delete(key) {
      const deleted = await store.delete(key);

      if (!deleted.ok) {
        throw new Error(deleted.error.message);
      }
    },
    ...leaseOf(store),
  };
}
