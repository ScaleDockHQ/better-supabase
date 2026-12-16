import {
  cacheIdempotency,
  memoryDurableCacheStore,
} from "better-supabase/server";

/**
 * Submit keys kept in a durable cache store. `memoryDurableCacheStore()` keeps
 * them in this process; a deploy with more than one instance passes a shared
 * store, such as `vercelRuntimeCacheAdapter(getCache)`. A retry that arrives
 * while the first call still runs waits up to five seconds for its response.
 */
const claims = cacheIdempotency({
  store: memoryDurableCacheStore(),
  wait: 5000,
});

export interface Reply {
  readonly status: number;
  readonly body: unknown;
}

/**
 * Runs `run` once per `Idempotency-Key`: a retry with the same key and the same
 * `fingerprint` gets the first reply back, a different call with the key gets
 * 422, and a call that is still running gets 409. Without a key the call runs
 * as usual.
 */
export async function once(
  request: { readonly key: string | undefined; readonly scope: string },
  fingerprint: string,
  run: () => Promise<Reply>,
): Promise<Reply> {
  if (request.key === undefined) {
    return run();
  }

  const { key, scope } = request;
  const claim = await claims.begin({ key, scope, fingerprint }).orThrow();

  switch (claim.state) {
    case "replay": {
      return { status: claim.status ?? 200, body: claim.body };
    }

    case "running": {
      return { status: 409, body: { error: "still_running" } };
    }

    case "mismatch": {
      return { status: 422, body: { error: "key_reused" } };
    }

    case "started": {
      break;
    }

    default: {
      const unknown: never = claim.state;

      throw new TypeError(`Unknown claim state ${String(unknown)}`);
    }
  }

  const { holder } = claim;

  if (holder === undefined) {
    throw new TypeError("A started claim names its holder");
  }

  try {
    const reply = await run();

    await claims.complete({ key, scope, holder, ...reply }).orThrow();

    return reply;
  } catch (cause) {
    await claims.release({ key, scope, holder });

    throw cause;
  }
}
