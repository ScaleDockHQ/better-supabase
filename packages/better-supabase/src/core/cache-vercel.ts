import type { CacheAdapter } from "./cache.ts";
import type { DurableCacheLease } from "./durable-cache.ts";

import { isRecord } from "./guards.ts";
import { cacheTagsOf } from "./tags.ts";

/** Most tags a purge call carries, from the Vercel limit on a bulk call. */
const PURGE_BATCH = 16;

/** Most UTF-8 bytes a Vercel cache tag may have. */
const MAX_TAG_BYTES = 256;

/** Most tags Vercel keeps on one cached response. */
const MAX_TAGS_PER_RESPONSE = 128;

/** Most expired-tag timestamps kept in memory per adapter instance. */
const MAX_EXPIRED_TAGS = 4096;

/**
 * When an entry started reading: a `DurableCacheEnvelope`'s `storedAt` (clamped
 * to `at`), else `at`. Kept local to avoid a cycle with `durable-cache.ts`,
 * which imports `encodeCacheTag` from here.
 */
function storedAtOf(value: unknown, at: number): number {
  if (
    isRecord(value) &&
    typeof value["storedAt"] === "number" &&
    typeof value["revalidate"] === "number"
  ) {
    return Math.min(value["storedAt"], at);
  }

  return at;
}

const encoder = new TextEncoder();

/** What a tag keeps as it is: no comma, no URL delimiter, no `~`. */
const UNSAFE = /[^\w:@.*/=-]/gu;

function escapeChar(char: string): string {
  return [...encoder.encode(char)]
    .map((byte) => `~${byte.toString(16).padStart(2, "0")}`)
    .join("");
}

/**
 * Makes a `bsb:` tag safe for Vercel: a comma splits a tag in two (composite
 * keys join their parts with one), and the Runtime Cache puts tags in a URL
 * query unescaped (vercel/vercel#17887). Each other character becomes `~` and
 * the hex of its UTF-8 bytes, so two tags never collide. A tag over 256 bytes
 * returns `undefined`: the entry keeps its table tag, which a write expires
 * too.
 */
export function encodeCacheTag(tag: string): string | undefined {
  const encoded = tag.replaceAll(UNSAFE, escapeChar);

  return encoder.encode(encoded).length > MAX_TAG_BYTES ? undefined : encoded;
}

/** The encoded tags, once each, without the ones Vercel can't hold. */
function encodedTags(tags: readonly string[]): string[] {
  return [...new Set(tags.flatMap((tag) => encodeCacheTag(tag) ?? []))];
}

function inBatches(tags: readonly string[]): string[][] {
  const batches: string[][] = [];

  for (let index = 0; index < tags.length; index += PURGE_BATCH) {
    batches.push(tags.slice(index, index + PURGE_BATCH));
  }

  return batches;
}

/**
 * The part of the Vercel Runtime Cache that `vercelRuntimeCacheAdapter` calls,
 * typed structurally; `getCache()` from `@vercel/functions` returns it.
 */
export interface VercelRuntimeCacheTags {
  get(key: string): Promise<unknown>;
  set(
    key: string,
    value: unknown,
    options?: { name?: string; tags?: string[]; ttl?: number },
  ): Promise<void>;
  /**
   * Best-effort tag expiry: `@vercel/functions` catches and swallows backend
   * failures instead of rejecting, so a resolved promise does not guarantee the
   * cache entry was purged. Always pair with a bounded entry `ttl`.
   */
  expireTag(tag: string | string[]): Promise<void>;
  /** Removes one entry; `@vercel/functions` has it, a hand-written stub may not. */
  delete?(key: string): Promise<void>;
}

export interface VercelRuntimeCacheAdapterOptions {
  /** The cache namespace the entries go in. Default: `better-supabase-data`. */
  readonly namespace?: string;
  /**
   * Who fills a missing `bsb.durableCached()` entry. Without it the lease is a
   * lock entry in the Runtime Cache, which two instances can both take;
   * `postgresDurableCacheLease({ client })` takes it in one Postgres statement,
   * so one instance fills. Pass `false` to skip the lock entry and its round
   * trips; concurrent fills inside one process still coalesce.
   */
  readonly lease?: DurableCacheLease | false;
  /** Epoch milliseconds clock used to order tag expiry against fills. */
  readonly now?: () => number;
}

/** What `set` takes: `tags` are `bsb:` tags from `tagFor`, not yet encoded. */
export interface RuntimeCacheEntryOptions {
  /** Seconds the entry lives. */
  readonly ttl?: number;
  /** Tags such as `tagFor("orders")` and `tagFor("orders", id)`. */
  readonly tags?: readonly string[];
  /** A name for the entry in Vercel's observability. */
  readonly name?: string;
}

export interface VercelRuntimeCacheAdapter extends CacheAdapter {
  readonly name: "vercel-runtime-cache";
  get(key: string): Promise<unknown>;
  /** Stores a value under `key` with its tags encoded for Vercel. */
  set(
    key: string,
    value: unknown,
    options?: RuntimeCacheEntryOptions,
  ): Promise<void>;
  /** Removes the entry under `key`; a cache without `delete` keeps it. */
  delete(key: string): Promise<void>;
  /**
   * Expires `bsb:` tags, encoded, in calls of 16 tags. Best-effort: the
   * `@vercel/functions` Runtime Cache SDK hides `expireTag` failures and
   * resolves anyway, so callers must not assume a purge succeeded and should
   * always set a bounded `ttl` on cached entries.
   */
  expireTags(tags: readonly string[]): Promise<void>;
  /**
   * The `lease` option's lease, or a lock entry under `lease:<key>`. The
   * Runtime Cache has no set-if-absent, so with the lock entry two instances
   * that read at the same moment can both win: it only narrows a stampede.
   */
  lease(key: string, holder: string, ttlMs: number): Promise<boolean>;
  /** Removes the lock entry when `holder` still holds it. */
  release(key: string, holder: string): Promise<void>;
}

/**
 * A `CacheAdapter` on the Vercel Runtime Cache. A mutation calls `expireTag`
 * with the tags of its table, tenant and rows; entries you stored with `set`
 * and the same tags go stale on the next read. Pass `getCache` from
 * `@vercel/functions`; it is called on first use, so the adapter can be created
 * at module scope.
 *
 * Within one adapter instance, `set()` checks whether any of the entry's tags
 * expired after its `DurableCacheEnvelope.storedAt` timestamp and skips or
 * deletes the stale write, serializing overlapping writes to the same key with
 * no extra cache reads on the fast path. Across separate serverless instances,
 * the Runtime Cache has no atomic compare-and-set on tag epochs and
 * `@vercel/functions` hides `expireTag` failures rather than rejecting: expiry
 * remains best-effort, so always set a bounded `ttl` on stored entries (or use
 * `postgresDurableCacheStore` when cross-instance write-vs-fill ordering must
 * be enforced by the store).
 *
 * ```ts
 * betterSupabase.cache(vercelRuntimeCacheAdapter(getCache));
 * ```
 */
export function vercelRuntimeCacheAdapter(
  getCache: (options?: { namespace?: string }) => VercelRuntimeCacheTags,
  options: VercelRuntimeCacheAdapterOptions = {},
): VercelRuntimeCacheAdapter {
  let cache: VercelRuntimeCacheTags | undefined;
  const now = options.now ?? Date.now;
  const expired = new Map<string, number>();
  const inFlightSets = new Map<string, Promise<void>>();
  const writeVersions = new Map<string, number>();
  let nextWriteVersion = 0;

  const open = (): VercelRuntimeCacheTags =>
    (cache ??= getCache({
      namespace: options.namespace ?? "better-supabase-data",
    }));

  const markExpired = (tags: readonly string[]): void => {
    const at = now();

    for (const tag of tags) {
      const previous = expired.get(tag);
      const next = previous === undefined ? at : Math.max(previous, at);

      expired.delete(tag);
      expired.set(tag, next);
    }

    while (expired.size > MAX_EXPIRED_TAGS) {
      const oldest = expired.keys().next();

      if (oldest.done) {
        break;
      }

      expired.delete(oldest.value);
    }
  };

  const isExpiredAfter = (tags: readonly string[], storedAt: number): boolean =>
    tags.some((tag) => (expired.get(tag) ?? -1) > storedAt);

  return {
    name: "vercel-runtime-cache",
    get: async (key) => open().get(key),
    set: async (key, value, entry = {}) => {
      const tags = encodedTags(entry.tags ?? []);
      const storedAt = storedAtOf(value, now());

      if (isExpiredAfter(tags, storedAt)) {
        return;
      }

      const previous = inFlightSets.get(key);
      nextWriteVersion += 1;
      const version = nextWriteVersion;

      writeVersions.set(key, version);

      const current = (async () => {
        if (previous !== undefined) {
          await previous.catch(() => undefined);
        }

        if (isExpiredAfter(tags, storedAt)) {
          return;
        }

        await open().set(key, value, {
          ...(entry.ttl === undefined ? {} : { ttl: entry.ttl }),
          ...(entry.name === undefined ? {} : { name: entry.name }),
          ...(tags.length === 0 ? {} : { tags }),
        });

        if (
          isExpiredAfter(tags, storedAt) &&
          writeVersions.get(key) === version
        ) {
          await open().delete?.(key);
        }
      })();

      inFlightSets.set(key, current);

      try {
        await current;
      } finally {
        if (inFlightSets.get(key) === current) {
          inFlightSets.delete(key);
        }

        if (writeVersions.get(key) === version) {
          writeVersions.delete(key);
        }
      }
    },
    delete: async (key) => {
      await open().delete?.(key);
    },
    expireTags: async (tags) => {
      const encoded = encodedTags(tags);

      markExpired(encoded);
      await Promise.all(
        inBatches(encoded).map((batch) => open().expireTag(batch)),
      );
    },
    invalidate: async (target) => {
      const encoded = encodedTags(cacheTagsOf(target));

      markExpired(encoded);
      await Promise.all(
        inBatches(encoded).map((batch) => open().expireTag(batch)),
      );
    },
    lease: async (key, holder, ttlMs) => {
      if (options.lease === false) {
        return true;
      }

      if (options.lease) {
        return options.lease.lease(key, holder, ttlMs);
      }

      const lock = `lease:${key}`;
      const current = await open().get(lock);

      if (current !== undefined && current !== null && current !== holder) {
        return false;
      }

      await open().set(lock, holder, {
        ttl: Math.max(1, Math.ceil(ttlMs / 1000)),
      });

      return (await open().get(lock)) === holder;
    },
    release: async (key, holder) => {
      if (options.lease === false) {
        return;
      }

      if (options.lease) {
        await options.lease.release(key, holder);

        return;
      }

      const lock = `lease:${key}`;

      if ((await open().get(lock)) === holder) {
        await open().delete?.(lock);
      }
    },
  };
}

/**
 * The part of `@vercel/functions` that `vercelCdnCache` calls: `addCacheTag`
 * tags the response being built and `invalidateByTag` marks every cached
 * response with a tag stale.
 */
export interface VercelCdnFunctions {
  readonly addCacheTag: (tag: string | string[]) => Promise<void>;
  readonly invalidateByTag: (tag: string | string[]) => Promise<void>;
}

export interface VercelCdnCache extends CacheAdapter {
  readonly name: "vercel-cdn";
  /**
   * Tags the current response (`addCacheTag`) with `bsb:` tags from `tagFor`,
   * encoded for Vercel and capped at the 128 tags a response keeps.
   */
  tag(...tags: readonly string[]): Promise<void>;
}

/**
 * A `CacheAdapter` on Vercel's CDN, for frameworks other than Next.js (Next.js
 * `cacheTag` already tags the CDN entry). A mutation calls `invalidateByTag`:
 * the next request serves the stale response and refreshes it in the
 * background. Vercel purges a tag in the CDN, the Runtime Cache and the Data
 * Cache, so one adapter covers all three. Outside a Vercel function, both
 * functions do nothing.
 *
 * ```ts
 * import { addCacheTag, invalidateByTag } from "@vercel/functions";
 *
 * const cdn = vercelCdnCache({ addCacheTag, invalidateByTag });
 * betterSupabase.cache(cdn);
 * // In a route: await cdn.tag(tagFor("orders"));
 * ```
 */
export function vercelCdnCache(sdk: VercelCdnFunctions): VercelCdnCache {
  return {
    name: "vercel-cdn",
    tag: async (...tags) => {
      const encoded = encodedTags(tags).slice(0, MAX_TAGS_PER_RESPONSE);

      if (encoded.length > 0) {
        await sdk.addCacheTag(encoded);
      }
    },
    invalidate: async (target) => {
      const tags = encodedTags(cacheTagsOf(target));

      await Promise.all(
        inBatches(tags).map((batch) => sdk.invalidateByTag(batch)),
      );
    },
  };
}
