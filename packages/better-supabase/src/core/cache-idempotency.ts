import type { DurableCacheStore } from "./durable-cache.ts";
import type { IdempotencyClaims } from "./idempotent-write.ts";

import { AsyncResult, ok } from "./result.ts";
import { sha256Hex } from "./sha256.ts";

/**
 * The part of a cache `cacheIdempotency` calls. Every `DurableCacheStore` fits:
 * `memoryDurableCacheStore()`, `vercelRuntimeCacheAdapter(getCache)` and
 * `postgresDurableCacheStore(...)`. With `lease`, two instances that claim the
 * same key at once can't both start; without it, the cache entry alone
 * decides.
 */
export type IdempotencyCacheStore = Pick<
  DurableCacheStore,
  "get" | "set" | "delete" | "lease" | "release"
>;

export interface CacheIdempotencyOptions {
  /** Where the claims and stored results live. */
  readonly store: IdempotencyCacheStore;
  /** Seconds a finished call's result is replayed. Default: 600. */
  readonly resultTtl?: number;
  /**
   * Seconds a running claim holds its key, so a call that crashed frees it.
   * Default: 60.
   */
  readonly runningTtl?: number;
  /**
   * Milliseconds a repeat waits for a call another request is still running,
   * then answers with its stored result. After it, the repeat answers
   * `conflict` (`IDEMPOTENCY_KEY_IN_USE`). Default: 0, no wait.
   */
  readonly wait?: number;
  /** Milliseconds between two reads while a repeat waits. Default: 250. */
  readonly waitStep?: number;
  /** Sleeps between two reads. Default: `setTimeout`. */
  readonly sleep?: (ms: number) => Promise<void>;
}

const DEFAULT_RESULT_TTL = 600;
const DEFAULT_RUNNING_TTL = 60;
const DEFAULT_WAIT_STEP = 250;

/** What one key's cache entry holds. */
type Entry =
  | {
      readonly v: 1;
      readonly state: "running";
      readonly fingerprint: string;
      readonly holder: string;
    }
  | {
      readonly v: 1;
      readonly state: "done";
      readonly fingerprint: string;
      readonly status: number;
      readonly body: unknown;
    };

type BeginState = Awaited<ReturnType<IdempotencyClaims["begin"]>>;

function isEntry(value: unknown): value is Entry {
  if (typeof value !== "object" || value === null) {
    return false;
  }

  // SAFETY: checked above to be a non-null object; each field is checked below.
  const entry = value as Record<string, unknown>;

  return (
    entry["v"] === 1 &&
    typeof entry["fingerprint"] === "string" &&
    ((entry["state"] === "running" && typeof entry["holder"] === "string") ||
      (entry["state"] === "done" && typeof entry["status"] === "number"))
  );
}

function delay(ms: number): Promise<void> {
  return new Promise((resolve) => {
    setTimeout(resolve, ms);
  });
}

function stateOf(entry: Entry, fingerprint: string): BeginState {
  const mismatch = entry.fingerprint !== fingerprint;

  if (entry.state === "done") {
    return ok({
      state: mismatch ? ("mismatch" as const) : ("replay" as const),
      status: entry.status,
      body: mismatch ? null : entry.body,
      holder: undefined,
    });
  }

  return ok({
    state: mismatch ? ("mismatch" as const) : ("running" as const),
    status: null,
    body: null,
    holder: undefined,
  });
}

/**
 * An `IdempotencyClaims` over a cache instead of the idempotency block's table,
 * for `NextActions.idempotency` in an app that dedupes submits in the Vercel
 * Runtime Cache rather than in Postgres. A repeat with the same key and input
 * replays the first call's data for `resultTtl` seconds; a failed call frees
 * its key. Bring your own store by implementing `IdempotencyCacheStore`, or
 * your own protocol by implementing `IdempotencyClaims`.
 *
 * ```ts
 * import { getCache } from "@vercel/functions";
 *
 * const bsb = createNext(supabase, {
 *   actions: {
 *     idempotency: cacheIdempotency({
 *       store: vercelRuntimeCacheAdapter(getCache),
 *       wait: 10_000,
 *     }),
 *   },
 * });
 * ```
 */
export function cacheIdempotency(
  options: CacheIdempotencyOptions,
): IdempotencyClaims {
  const { store } = options;
  const resultTtl = options.resultTtl ?? DEFAULT_RESULT_TTL;
  const runningTtl = options.runningTtl ?? DEFAULT_RUNNING_TTL;
  const wait = options.wait ?? 0;
  const waitStep = options.waitStep ?? DEFAULT_WAIT_STEP;
  const sleep = options.sleep ?? delay;

  const keyOf = async (key: string, scope: string | undefined) =>
    `idempotency:${await sha256Hex(`${scope ?? ""}\n${key}`)}`;

  const read = async (cacheKey: string): Promise<Entry | undefined> => {
    const value = await store.get(cacheKey);

    return isEntry(value) ? value : undefined;
  };

  /** Reads until the entry is no longer running, at most `wait` ms. */
  const settledEntry = async (
    cacheKey: string,
    first: Entry,
  ): Promise<Entry | undefined> => {
    let entry: Entry | undefined = first;

    for (
      let waited = 0;
      entry?.state === "running" && waited < wait;
      waited += waitStep
    ) {
      await sleep(waitStep);
      entry = await read(cacheKey);
    }

    return entry;
  };

  const start = async (
    cacheKey: string,
    fingerprint: string,
  ): Promise<BeginState> => {
    const holder = globalThis.crypto.randomUUID();

    if (
      store.lease &&
      !(await store.lease(cacheKey, holder, runningTtl * 1000))
    ) {
      return ok({
        state: "running" as const,
        status: null,
        body: null,
        holder: undefined,
      });
    }

    await store.set(
      cacheKey,
      { v: 1, state: "running", fingerprint, holder } satisfies Entry,
      { ttl: runningTtl, tags: [] },
    );

    return ok({ state: "started" as const, status: null, body: null, holder });
  };

  /** Whether `holder` still owns the running claim on `cacheKey`. */
  const owns = async (cacheKey: string, holder: string): Promise<boolean> => {
    const entry = await read(cacheKey);

    return entry?.state === "running" && entry.holder === holder;
  };

  return {
    begin: ({ key, fingerprint, scope }) =>
      AsyncResult.from(async () => {
        const cacheKey = await keyOf(key, scope);
        const found = await read(cacheKey);

        if (!found) {
          return start(cacheKey, fingerprint);
        }

        if (found.fingerprint !== fingerprint) {
          return stateOf(found, fingerprint);
        }

        const settled = await settledEntry(cacheKey, found);

        // The running call failed and freed its key while this one waited.
        return settled
          ? stateOf(settled, fingerprint)
          : start(cacheKey, fingerprint);
      }),
    complete: ({ key, holder, status, body, scope }) =>
      AsyncResult.from(async () => {
        const cacheKey = await keyOf(key, scope);
        const found = await read(cacheKey);

        if (found?.state !== "running" || found.holder !== holder) {
          return ok(false);
        }

        await store.set(
          cacheKey,
          {
            v: 1,
            state: "done",
            fingerprint: found.fingerprint,
            status,
            body,
          } satisfies Entry,
          { ttl: resultTtl, tags: [] },
        );
        await store.release?.(cacheKey, holder);

        return ok(true);
      }),
    release: ({ key, holder, scope }) =>
      AsyncResult.from(async () => {
        const cacheKey = await keyOf(key, scope);

        if (!(await owns(cacheKey, holder))) {
          return ok(false);
        }

        // A store without `delete` gets an entry that reads as a miss.
        await (store.delete
          ? store.delete(cacheKey)
          : store.set(cacheKey, null, { ttl: 1, tags: [] }));
        await store.release?.(cacheKey, holder);

        return ok(true);
      }),
  };
}
