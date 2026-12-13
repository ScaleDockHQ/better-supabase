import type { CacheAdapter } from "./cache.ts";

import { encodeCacheTag } from "./cache-vercel.ts";
import { canonicalJson } from "./canonical-json.ts";
import { isRecord } from "./guards.ts";
import { cacheTagsOf } from "./tags.ts";
import { VERSION } from "./version.ts";

/**
 * What a durable cache entry holds. Times are epoch milliseconds, `revalidate`
 * seconds.
 */
export interface DurableCacheEnvelope {
  /**
   * When the fill started reading. A tag expired after it expires the entry,
   * even when the fill finished later, so a fill that raced a write is never
   * served as fresh.
   */
  readonly storedAt: number;
  readonly revalidate: number;
  /** The fill's value as JSON gives it back; absent for `undefined`. */
  readonly value?: unknown;
}

export interface DurableCacheSetOptions {
  /** Seconds the store keeps the entry: the `expire` of its life. */
  readonly ttl: number;
  /** `bsb:` tags, not yet encoded for a store. */
  readonly tags: readonly string[];
}

/**
 * Where `bsb.durableCached()` keeps entries across requests and deploys.
 * `vercelRuntimeCacheAdapter`, `postgresDurableCacheStore` and
 * `memoryDurableCacheStore` are stores. `get` may return anything; a value that
 * is not an envelope is a miss.
 */
export interface DurableCacheStore {
  get(key: string): Promise<unknown>;
  set(
    key: string,
    value: unknown,
    options: DurableCacheSetOptions,
  ): Promise<void>;
  /** Expires every entry with one of `tags` (`bsb:` tags, not encoded). */
  expireTags(tags: readonly string[]): Promise<void>;
  /** Removes one entry; a store without it lets the entry expire. */
  delete?(key: string): Promise<void>;
  /**
   * Whether `holder` may fill `key` for the next `ttlMs` milliseconds, so one
   * instance fills a missing entry while the others wait for it. A store
   * without it lets every instance fill.
   */
  lease?(key: string, holder: string, ttlMs: number): Promise<boolean>;
  /** Ends `holder`'s lease on `key` once its fill is stored. */
  release?(key: string, holder: string): Promise<void>;
}

/**
 * The fill lease of a store, on its own: `postgresDurableCacheLease()` gives
 * `vercelRuntimeCacheAdapter` a lease Postgres takes in one statement.
 */
export interface DurableCacheLease {
  lease(key: string, holder: string, ttlMs: number): Promise<boolean>;
  release(key: string, holder: string): Promise<void>;
}

/** The limits of the Vercel Runtime Cache, applied to every store. */
export const DURABLE_CACHE_LIMITS: {
  readonly bytes: number;
  readonly tags: number;
  readonly tagBytes: number;
} = { bytes: 2 * 1024 * 1024, tags: 128, tagBytes: 256 };

/** Why a fill's value was not stored. */
export type DurableCacheSkipReason =
  /** The entry is over `DURABLE_CACHE_LIMITS.bytes` as JSON. */
  | "size"
  /** More than `DURABLE_CACHE_LIMITS.tags` tags. */
  | "tags"
  /** A tag over `DURABLE_CACHE_LIMITS.tagBytes` once encoded. */
  | "tag"
  /** The value is not JSON (a `bigint`, a cycle). */
  | "value"
  /** The value is a failed `Result`, which is never stored. */
  | "error"
  /**
   * A `share: "tenant"` fill read a table outside the entry's `tables`, or one
   * the authorization provider doesn't share per tenant.
   */
  | "share";

export interface DurableCacheSkip {
  readonly name: string;
  readonly key: string;
  readonly reason: DurableCacheSkipReason;
  readonly detail: string;
}

/** How a call was served. `wait` is a call that waited for another's fill. */
export type DurableCacheOutcome = "hit" | "miss" | "stale" | "wait";

export interface DurableCacheCall<T> {
  /** The name the app gave the function, for reports. */
  readonly name: string;
  /** From `durableCacheKey`. */
  readonly key: string;
  readonly tags: readonly string[];
  /** Seconds the entry is fresh. */
  readonly revalidate: number;
  /** Seconds the store keeps it; a stale entry is served until then. */
  readonly expire: number;
  /** Runs the function as the caller. */
  readonly fill: () => Promise<T>;
  /**
   * Why the value the fill just returned must not be stored, checked after each
   * fill; `undefined` stores it.
   */
  readonly refuse?: (() => string | undefined) | undefined;
  /**
   * Keeps a refresh alive after the response, such as `waitUntil`. Without it
   * the refresh runs unawaited.
   */
  readonly background?: ((pending: Promise<unknown>) => void) | undefined;
}

export interface DurableCacheServed<T> {
  readonly value: T;
  readonly outcome: DurableCacheOutcome;
  /** Milliseconds the fill took, when this call ran one. */
  readonly fillMs?: number;
}

export interface DurableCacheOptions {
  readonly store: DurableCacheStore;
  /** Called for each value that was not stored. Default: nothing. */
  readonly onSkip?: ((skip: DurableCacheSkip) => void) | undefined;
  /** Called when the store fails; the call then reads through. */
  readonly onError?: ((error: unknown) => void) | undefined;
  /**
   * Milliseconds a call waits for a fill another instance holds the lease for,
   * before it fills itself. Default: 250.
   */
  readonly wait?: number | undefined;
  /** Milliseconds a fill holds its lease at most. Default: 10 000. */
  readonly leaseMs?: number | undefined;
  readonly now?: () => number;
}

export interface DurableCache {
  readonly store: DurableCacheStore;
  /** Serves `call` from the store, or fills and stores it. */
  serve<T>(call: DurableCacheCall<T>): Promise<DurableCacheServed<T>>;
  /** Expires the store's entries with one of `tags`. */
  expireTags(tags: readonly string[]): Promise<void>;
  /** For `betterSupabase.cache()`: a write expires its tables' entries. */
  readonly adapter: CacheAdapter;
}

const encoder = new TextEncoder();

async function sha256(text: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", encoder.encode(text));

  return [...new Uint8Array(digest)]
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

/**
 * The store key of a call: the SHA-256 of the name, the arguments as canonical
 * JSON, the share key and the version. The build id is never part of it, so an
 * entry outlives a deploy until `version` changes.
 */
export async function durableCacheKey(parts: {
  readonly name: string;
  readonly args: readonly unknown[];
  readonly share: string;
  readonly version: string;
}): Promise<string> {
  const hash = await sha256(
    canonicalJson([
      parts.name,
      parts.args,
      parts.share,
      parts.version,
      VERSION,
    ]),
  );

  return `durable:${hash}`;
}

/**
 * The default `version`: a hash of the generated schema's metadata, so a
 * migration that changes a table starts new entries.
 */
export async function durableCacheVersionOf(meta: unknown): Promise<string> {
  return (await sha256(canonicalJson(meta))).slice(0, 16);
}

const schemaHashes = new WeakMap<object, Promise<string | null>>();

/**
 * {@link durableCacheVersionOf}, once per meta object, or `null` without a
 * generated schema or when hashing fails.
 */
export function schemaHashOf(meta: unknown): Promise<string | null> {
  if (typeof meta !== "object" || meta === null) {
    return Promise.resolve(null);
  }

  let hash = schemaHashes.get(meta);

  if (!hash) {
    hash = durableCacheVersionOf(meta).catch(() => null);
    schemaHashes.set(meta, hash);
  }

  return hash;
}

function isDurableCacheEnvelope(value: unknown): value is DurableCacheEnvelope {
  return (
    isRecord(value) &&
    typeof value["storedAt"] === "number" &&
    typeof value["revalidate"] === "number"
  );
}

interface Refusal {
  readonly ok: false;
  readonly reason: DurableCacheSkipReason;
  readonly detail: string;
}

/** Why `tags` can't go on an entry, or `undefined` when they can. */
function tagProblem(tags: readonly string[]): Refusal | undefined {
  if (tags.length > DURABLE_CACHE_LIMITS.tags) {
    return {
      ok: false,
      reason: "tags",
      detail: `${String(tags.length)} tags, over the limit of ${String(DURABLE_CACHE_LIMITS.tags)}`,
    };
  }

  const long = tags.find((tag) => encodeCacheTag(tag) === undefined);

  return long === undefined
    ? undefined
    : {
        ok: false,
        reason: "tag",
        detail: `the tag ${long.slice(0, 64)}... is over ${String(DURABLE_CACHE_LIMITS.tagBytes)} bytes once encoded`,
      };
}

/** The value as JSON gives it back, or why it can't be stored. */
function serialize(
  envelope: DurableCacheEnvelope,
): { readonly ok: true; readonly text: string } | Refusal {
  if (isRecord(envelope.value) && envelope.value["ok"] === false) {
    return {
      ok: false,
      reason: "error",
      detail: "the function returned a failed Result",
    };
  }

  let text: string;

  try {
    text = JSON.stringify(envelope);
  } catch (cause) {
    return { ok: false, reason: "value", detail: String(cause) };
  }

  const bytes = encoder.encode(text).length;

  return bytes > DURABLE_CACHE_LIMITS.bytes
    ? {
        ok: false,
        reason: "size",
        detail: `${String(bytes)} bytes, over the limit of ${String(DURABLE_CACHE_LIMITS.bytes)}`,
      }
    : { ok: true, text };
}

/**
 * Entries that outlive a deploy: a hit returns the stored value, a stale entry
 * is served while one refresh runs, and a miss fills through `fill`. A store
 * error never fails a call; it reads through and reports to `onError`.
 */
const POLL_MS = 25;

const sleep = (ms: number): Promise<void> =>
  new Promise((resolve) => {
    setTimeout(resolve, ms);
  });

export function createDurableCache(options: DurableCacheOptions): DurableCache {
  const { store } = options;
  const now = options.now ?? Date.now;
  const wait = options.wait ?? 250;
  const leaseMs = options.leaseMs ?? 10_000;
  // One fill per key in this process; the lease covers the other instances.
  const flights = new Map<string, Promise<DurableCacheServed<unknown>>>();
  const refreshing = new Set<string>();

  const report = (error: unknown): void => {
    options.onError?.(error);
  };

  const read = async (
    key: string,
  ): Promise<DurableCacheEnvelope | undefined> => {
    try {
      const value = await store.get(key);

      return isDurableCacheEnvelope(value) ? value : undefined;
    } catch (error) {
      report(error);

      return undefined;
    }
  };

  const fill = async <T>(
    call: DurableCacheCall<T>,
  ): Promise<DurableCacheServed<T>> => {
    const started = now();
    const value = await call.fill();
    const fillMs = now() - started;

    const envelope: DurableCacheEnvelope = {
      storedAt: started,
      revalidate: call.revalidate,
      ...(value === undefined ? {} : { value }),
    };

    const refused = call.refuse?.();

    const written: { readonly ok: true; readonly text: string } | Refusal =
      refused === undefined
        ? (tagProblem(call.tags) ?? serialize(envelope))
        : { ok: false, reason: "share", detail: refused };

    if (!written.ok) {
      options.onSkip?.({
        name: call.name,
        key: call.key,
        reason: written.reason,
        detail: written.detail,
      });

      return { value, outcome: "miss", fillMs };
    }

    // A store holds what JSON gives back, so a miss returns the same shape a
    // hit will.
    // SAFETY: `written.text` is `envelope` as JSON.
    const stored = JSON.parse(written.text) as DurableCacheEnvelope;

    try {
      await store.set(call.key, stored, {
        ttl: Math.max(call.expire, call.revalidate),
        tags: call.tags,
      });
    } catch (error) {
      report(error);
    }

    // SAFETY: `stored.value` is the fill's value after a JSON round trip.
    return { value: stored.value as T, outcome: "miss", fillMs };
  };

  /** A holder when this call may fill, or `false` when another holds it. */
  const lease = async (key: string): Promise<string | true | false> => {
    if (!store.lease) {
      return true;
    }

    const holder = crypto.randomUUID();

    try {
      return (await store.lease(key, holder, leaseMs)) ? holder : false;
    } catch (error) {
      report(error);

      return true;
    }
  };

  const release = (key: string, holder: string | true): void => {
    if (holder !== true) {
      store.release?.(key, holder).catch(report);
    }
  };

  const fillLeased = async <T>(
    call: DurableCacheCall<T>,
  ): Promise<DurableCacheServed<T>> => {
    const holder = await lease(call.key);

    if (holder !== false) {
      try {
        return await fill(call);
      } finally {
        release(call.key, holder);
      }
    }

    for (let polled = 0; polled < wait; polled += POLL_MS) {
      await sleep(POLL_MS);

      const found = await read(call.key);

      if (found) {
        // SAFETY: the entry under this key was written from this call's fill.
        return { value: found.value as T, outcome: "wait" };
      }
    }

    return fill(call);
  };

  const once = async <T>(
    call: DurableCacheCall<T>,
  ): Promise<DurableCacheServed<T>> => {
    const running = flights.get(call.key);

    if (running) {
      // SAFETY: a flight under this key runs this call's fill.
      const served = (await running) as DurableCacheServed<T>;

      return { value: served.value, outcome: "wait" };
    }

    const flight = fillLeased(call).finally(() => {
      flights.delete(call.key);
    });

    flights.set(call.key, flight);

    return flight;
  };

  const refresh = async <T>(call: DurableCacheCall<T>): Promise<void> => {
    refreshing.add(call.key);

    try {
      const holder = await lease(call.key);

      if (holder === false) {
        return;
      }

      try {
        await fill(call);
      } finally {
        release(call.key, holder);
      }
    } finally {
      refreshing.delete(call.key);
    }
  };

  const expireTags = async (tags: readonly string[]): Promise<void> => {
    if (tags.length > 0) {
      await store.expireTags(tags);
    }
  };

  return {
    store,
    async serve<T>(call: DurableCacheCall<T>): Promise<DurableCacheServed<T>> {
      const found = await read(call.key);

      if (!found) {
        return once(call);
      }

      // SAFETY: the entry under this key was written from this call's fill.
      const value = found.value as T;

      if (now() < found.storedAt + found.revalidate * 1000) {
        return { value, outcome: "hit" };
      }

      if (!refreshing.has(call.key) && !flights.has(call.key)) {
        call.background?.(refresh(call).catch(report));
      }

      return { value, outcome: "stale" };
    },
    expireTags,
    adapter: {
      name: "durable",
      invalidate: (target) => expireTags(cacheTagsOf(target)),
    },
  };
}

interface MemoryEntry {
  readonly value: unknown;
  readonly tags: readonly string[];
  readonly storedAt: number;
  readonly expiresAt: number;
}

/**
 * When a store records `value` as stored: an envelope's `storedAt` (when its
 * fill started reading), else `at`. A tag counts against an entry only when it
 * expired after this time, in every store.
 */
function storedAtOf(value: unknown, at: number): number {
  return isDurableCacheEnvelope(value) ? Math.min(value.storedAt, at) : at;
}

/**
 * A `DurableCacheStore` in this process, for development and tests. Entries end
 * with the process, and each instance has its own.
 */
export function memoryDurableCacheStore(
  options: { readonly now?: () => number } = {},
): DurableCacheStore {
  const now = options.now ?? Date.now;
  const entries = new Map<string, MemoryEntry>();
  const expired = new Map<string, number>();
  const leases = new Map<string, { holder: string; until: number }>();

  return {
    get(key) {
      const entry = entries.get(key);
      const at = now();

      if (
        !entry ||
        at >= entry.expiresAt ||
        entry.tags.some((tag) => (expired.get(tag) ?? -1) > entry.storedAt)
      ) {
        entries.delete(key);

        return Promise.resolve(undefined);
      }

      return Promise.resolve(entry.value);
    },
    set(key, value, setOptions) {
      const at = now();

      entries.set(key, {
        value,
        tags: [...setOptions.tags],
        storedAt: storedAtOf(value, at),
        expiresAt: at + setOptions.ttl * 1000,
      });

      return Promise.resolve();
    },
    expireTags(tags) {
      const at = now();

      for (const tag of tags) {
        expired.set(tag, at);
      }

      return Promise.resolve();
    },
    delete(key) {
      entries.delete(key);

      return Promise.resolve();
    },
    lease(key, holder, ttlMs) {
      const at = now();
      const current = leases.get(key);

      if (current && current.until > at && current.holder !== holder) {
        return Promise.resolve(false);
      }

      leases.set(key, { holder, until: at + ttlMs });

      return Promise.resolve(true);
    },
    release(key, holder) {
      if (leases.get(key)?.holder === holder) {
        leases.delete(key);
      }

      return Promise.resolve();
    },
  };
}
