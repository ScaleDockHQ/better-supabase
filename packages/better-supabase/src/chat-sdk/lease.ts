import type { Lock, StateAdapter } from "chat";

import { sleep } from "../core/block-helpers.ts";
import { temporal } from "../core/temporal-required.ts";

/** The lock methods of a Chat SDK `StateAdapter` a thread lease runs on. */
export type ThreadLeaseState = Pick<
  StateAdapter,
  "acquireLock" | "extendLock" | "releaseLock"
>;

export interface ThreadLeaseOptions {
  /** The bot's state, such as `createSupabaseState(...)` or `chat.getState()`. */
  readonly state: ThreadLeaseState;
  /**
   * Milliseconds the lease holds without a renewal, so a holder that died frees
   * the thread after this long. Defaults to 60 000.
   */
  readonly ttlMs?: number;
  /**
   * Milliseconds to wait for another holder to release. Defaults to 0: a held
   * thread fails at once.
   */
  readonly waitMs?: number;
  /** Milliseconds between two tries while it waits. Defaults to 250. */
  readonly pollMs?: number;
  /** Ends the wait early; the call rejects with the signal's reason. */
  readonly signal?: AbortSignal;
  /**
   * Names the work the lease guards, so two kinds of work on one thread do not
   * wait for each other. The lock is stored under `<scope>:<threadId>`, which
   * keeps it apart from the lock Chat SDK takes on the thread id while a
   * handler runs. Defaults to `lease`.
   */
  readonly scope?: string;
}

/** A held lease on a thread. */
export interface ThreadLease {
  readonly threadId: string;
  /** When the lease runs out unless it is renewed. */
  readonly expiresAt: Temporal.Instant;
  /**
   * Holds the lease for another `ttlMs` (the lease's own by default), counted
   * from now. Rejects with a `ThreadLeaseLostError` when the lease ran out and
   * another caller took the thread.
   */
  renew(ttlMs?: number): Promise<void>;
  /** Frees the thread. A lease that was lost or released is left alone. */
  release(): Promise<void>;
}

/** The lease `withThreadLease` hands the work. */
export interface HeldThreadLease extends ThreadLease {
  /** Aborts with a `ThreadLeaseLostError` once a renewal finds the lease gone. */
  readonly signal: AbortSignal;
}

/** Thrown when the thread stayed held until the wait's deadline. */
export class ThreadLeaseBusyError extends Error {
  readonly code = "CHAT_THREAD_LEASE_BUSY";
  readonly threadId: string;
  /** Milliseconds the call waited before it gave up. */
  readonly waitedMs: number;

  constructor(threadId: string, waitedMs: number) {
    super(
      `Thread ${threadId} is held by another caller${waitedMs > 0 ? ` after a wait of ${waitedMs} ms` : ""}`,
    );
    this.name = "ThreadLeaseBusyError";
    this.threadId = threadId;
    this.waitedMs = waitedMs;
  }
}

/** Thrown by `renew` when the lease ran out and the thread has another holder. */
export class ThreadLeaseLostError extends Error {
  readonly code = "CHAT_THREAD_LEASE_LOST";
  readonly threadId: string;

  constructor(threadId: string) {
    super(
      `The lease on thread ${threadId} ran out before it was renewed; stop the work, another caller may hold the thread`,
    );
    this.name = "ThreadLeaseLostError";
    this.threadId = threadId;
  }
}

const DEFAULT_TTL_MS = 60_000;
const DEFAULT_POLL_MS = 250;

function positive(name: string, value: number, minimum: number): number {
  if (!Number.isFinite(value) || value < minimum) {
    throw new RangeError(
      `better-supabase: a thread lease needs a ${name} of ${minimum} or more, got ${value}`,
    );
  }

  return value;
}

/**
 * Takes the lease on `threadId`, waiting up to `waitMs` for another holder to
 * release it. One caller holds a thread at a time across every process that
 * shares the state, so two replies to one thread run one after the other.
 * Rejects with a `ThreadLeaseBusyError` (`code: "CHAT_THREAD_LEASE_BUSY"`) when
 * the thread is still held at the deadline. Renew the lease while the work runs
 * longer than `ttlMs`, and release it when the work ends; `withThreadLease`
 * does both.
 */
export async function acquireThreadLease(
  threadId: string,
  options: ThreadLeaseOptions,
): Promise<ThreadLease> {
  if (threadId === "") {
    throw new TypeError("better-supabase: a thread lease needs a thread id");
  }

  const { state, signal } = options;
  const ttl = positive("ttlMs", options.ttlMs ?? DEFAULT_TTL_MS, 1);
  const wait = positive("waitMs", options.waitMs ?? 0, 0);
  const poll = positive("pollMs", options.pollMs ?? DEFAULT_POLL_MS, 1);
  const key = `${options.scope ?? "lease"}:${threadId}`;
  const started = Date.now();
  let lock: Lock | null = null;

  for (;;) {
    lock = await state.acquireLock(key, ttl);

    if (lock !== null) {
      break;
    }

    const waited = Date.now() - started;

    if (waited >= wait) {
      throw new ThreadLeaseBusyError(threadId, waited);
    }

    await sleep(Math.min(poll, wait - waited), signal);

    if (signal?.aborted === true) {
      throw signal.reason;
    }
  }

  let held: Lock | undefined = lock;
  let expiresAt = Date.now() + ttl;

  return {
    threadId,
    get expiresAt() {
      return temporal().Instant.fromEpochMilliseconds(expiresAt);
    },
    renew: async (ttlMs = ttl) => {
      const next = positive("ttlMs", ttlMs, 1);

      if (held === undefined || !(await state.extendLock(held, next))) {
        held = undefined;

        throw new ThreadLeaseLostError(threadId);
      }

      expiresAt = Date.now() + next;
    },
    release: async () => {
      const current = held;

      held = undefined;

      if (current !== undefined) {
        await state.releaseLock(current);
      }
    },
  };
}

/**
 * Runs `work` while it holds the lease on `threadId`: takes the lease as
 * `acquireThreadLease` does, renews it every third of `ttlMs` and releases it
 * when `work` settles. When a renewal finds the lease gone, the lease's
 * `signal` aborts with a `ThreadLeaseLostError`; pass the signal to the model
 * call and stop before you post. A release that fails is left to the lease's
 * time to live, so it never replaces the result of `work`.
 */
export async function withThreadLease<T>(
  threadId: string,
  options: ThreadLeaseOptions,
  work: (lease: HeldThreadLease) => Promise<T>,
): Promise<T> {
  const lease = await acquireThreadLease(threadId, options);
  const lost = new AbortController();
  const ttl = options.ttlMs ?? DEFAULT_TTL_MS;
  let renewing = false;

  const timer = setInterval(
    () => {
      if (renewing) {
        return;
      }

      renewing = true;

      lease
        .renew()
        .catch((error: unknown) => {
          // A transport error says nothing about the lease; the next tick asks
          // again, and the lock's own time to live bounds the damage.
          if (error instanceof ThreadLeaseLostError) {
            clearInterval(timer);
            lost.abort(error);
          }
        })
        .finally(() => {
          renewing = false;
        });
    },
    Math.max(1, Math.floor(ttl / 3)),
  );

  try {
    return await work({
      threadId: lease.threadId,
      get expiresAt() {
        return lease.expiresAt;
      },
      renew: (ttlMs) => lease.renew(ttlMs),
      release: () => lease.release(),
      signal: lost.signal,
    });
  } finally {
    clearInterval(timer);

    await lease.release().catch(() => undefined);
  }
}
