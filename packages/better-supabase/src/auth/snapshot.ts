import type { JWTClaims } from "@supabase/server";

import type { AuthState } from "./resolve.ts";

import { AUTHZ_VERSION_CLAIM } from "../core/claim-names.ts";

/**
 * A verified user session, frozen and serializable. Times are epoch seconds,
 * like `AuthSession.expiresAt`, because the snapshot crosses `use cache`
 * serialization (ADR 0095).
 */
export interface SessionSnapshot<C = unknown> {
  readonly accessToken: string;
  readonly claims: Readonly<JWTClaims & C>;
  /** The Auth session id (`session_id`), or `null` for tokens without one. */
  readonly sessionId: string | null;
  readonly userId: string;
  /** Seconds since epoch, from `exp`. */
  readonly expiresAt: number | null;
  /** Seconds since epoch, from `iat`. */
  readonly issuedAt: number | null;
  /** The `authz_ver` claim, or `null` when the token has none. */
  readonly authzVersion: number | null;
}

/** Verified JWT claims, read by name. */
type Claims = Readonly<Record<string, unknown>>;

/** The `iat` claim in epoch seconds, or `null`. */
export function issuedAtOf(claims: Claims): number | null {
  const iat = claims["iat"];

  return typeof iat === "number" && Number.isFinite(iat) ? iat : null;
}

/** The `authz_ver` claim as a number, or `null` when absent or malformed. */
export function authzVersionOf(claims: Claims): number | null {
  const value = claims[AUTHZ_VERSION_CLAIM];

  if (typeof value === "number" && Number.isFinite(value)) {
    return value;
  }

  if (typeof value === "string" && /^\d+$/.test(value)) {
    return Number(value);
  }

  return null;
}

const branded = new WeakSet<object>();

const sources = new WeakMap<object, AuthState>();
const built = new WeakMap<object, SessionSnapshot>();

/**
 * Whether `value` is a snapshot this process built from a verified token. A
 * snapshot that crossed serialization, or was built by hand, is not.
 */
export function isSessionSnapshot(value: unknown): value is SessionSnapshot {
  return typeof value === "object" && value !== null && branded.has(value);
}

/** The snapshot of a verified user, or `null` for any other caller. */
export function snapshotOf<C, P>(
  auth: AuthState<C, P>,
): SessionSnapshot<C> | null {
  if (auth.kind !== "user" || auth.token === "") {
    return null;
  }

  // SAFETY: the memo only holds snapshots snapshotOf built from this same
  // AuthState<C, P>, so the claims type matches.
  const known = built.get(auth) as SessionSnapshot<C> | undefined;

  if (known !== undefined) {
    return known;
  }

  const sessionId = auth.claims["session_id"];

  const snapshot: SessionSnapshot<C> = Object.freeze({
    accessToken: auth.token,
    claims: Object.freeze({ ...auth.claims }),
    sessionId: typeof sessionId === "string" ? sessionId : null,
    userId: auth.user.id,
    expiresAt: auth.expiresAt,
    issuedAt: issuedAtOf(auth.claims),
    authzVersion: authzVersionOf(auth.claims),
  });

  branded.add(snapshot);
  sources.set(snapshot, auth);
  built.set(auth, snapshot);

  return snapshot;
}

/**
 * The verified auth state a branded snapshot was built from, or `undefined` for
 * a snapshot this process didn't build.
 */
export function authOfSnapshot<C, P>(
  snapshot: SessionSnapshot<C>,
): AuthState<C, P> | undefined {
  // SAFETY: snapshotOf stores the AuthState<C, P> it built SessionSnapshot<C> from.
  return sources.get(snapshot) as AuthState<C, P> | undefined;
}

/**
 * A stable cache key for a session: user, Auth session and authorization
 * version. It never contains the token, which rotates hourly and would churn
 * every key.
 */
export function sessionCacheKey(
  snapshot: Pick<SessionSnapshot, "userId" | "sessionId" | "authzVersion">,
): string {
  return `${snapshot.userId}:${snapshot.sessionId ?? "-"}:${String(snapshot.authzVersion ?? 0)}`;
}

export interface SessionMemoOptions {
  /** The most sessions kept; the least recently used goes first. Default: 1000. */
  readonly max?: number;
  /**
   * Milliseconds an entry lives at most. It never outlives the token's `exp`.
   * Default: 300000 (5 minutes).
   */
  readonly ttlMs?: number;
  /** Epoch milliseconds. */
  readonly now?: () => number;
  /**
   * Where the memo counts its lookups, so several memos can share one count: a
   * Next.js route handler is bundled apart from the pages, and each bundle
   * builds its own server. The memo increments `hits` and `misses` on this
   * object; keep one per process (a module-level or `globalThis` value).
   */
  readonly counters?: SessionMemoCounters;
}

/** The mutable lookup counts of a session memo. */
export interface SessionMemoCounters {
  hits: number;
  misses: number;
}

export interface SessionMemoStats {
  /** Lookups answered by a stored or in-flight verification. */
  readonly hits: number;
  /** Lookups that ran a verification. */
  readonly misses: number;
  readonly size: number;
}

/**
 * Verified sessions by their access token. Every `use cache` scope of a request
 * resolves the same token; the first one verifies it and the others await the
 * same promise.
 */
export interface SessionMemo<T> {
  /**
   * The stored value for `token`, else `load()`'s. A `null` result is not
   * stored. Read the clock (call this) only after the request's dynamic APIs
   * (`cookies()`) have been awaited.
   */
  get(token: string, load: () => Promise<T | null>): Promise<T | null>;
  /** Stores a value verified elsewhere (a refresh, a sign-in). */
  seed(token: string, value: T): Promise<void>;
  /**
   * Also counts this memo's lookups into `counters`. Servers that share the
   * process memo each pass their own counters, and every one sees every
   * lookup.
   */
  count(counters: SessionMemoCounters): void;
  /** Drops every entry `match` returns true for (a user's sessions). */
  evict(match: (value: T) => boolean): void;
  clear(): void;
  stats(): SessionMemoStats;
}

interface Entry<T> {
  readonly promise: Promise<T | null>;
  value?: T;
  until: number;
  evicts?: ((value: T) => boolean)[];
}

const PROCESS_MEMO = Symbol.for("better-supabase.session-memo");

/**
 * A bounded LRU of verified sessions. The key is the raw token (ADR 0116): the
 * stored value already holds it, and an awaited digest made every lookup wait.
 * Keys never come from a user id or a header, so one instance can serve many
 * users at once (Fluid compute). Create it once at module scope; `createServer`
 * keeps one per process on `globalThis`.
 */
export function sessionMemo<T>(
  /**
   * Seconds since epoch when a stored value stops being valid (its token's
   * `exp`).
   */
  expiresAt: (value: T) => number | null,
  options: SessionMemoOptions = {},
): SessionMemo<T> {
  const max = Math.max(1, options.max ?? 1000);
  const ttlMs = options.ttlMs ?? 300_000;
  const clock = options.now ?? Date.now;
  const entries = new Map<string, Entry<T>>();
  const own: SessionMemoCounters = { hits: 0, misses: 0 };
  const sinks = new Set<SessionMemoCounters>([options.counters ?? own]);

  const hit = (): void => {
    for (const sink of sinks) {
      sink.hits += 1;
    }
  };

  const miss = (): void => {
    for (const sink of sinks) {
      sink.misses += 1;
    }
  };

  const untilFor = (now: number, expiresAt: number | null): number =>
    expiresAt === null ? now + ttlMs : Math.min(now + ttlMs, expiresAt * 1000);

  const store = (key: string, entry: Entry<T>): void => {
    entries.delete(key);
    entries.set(key, entry);

    while (entries.size > max) {
      const oldest = entries.keys().next();

      if (oldest.done) {
        break;
      }

      entries.delete(oldest.value);
    }
  };

  return {
    async get(token, load) {
      const now = clock();
      const known = entries.get(token);

      if (known && known.until > now && !known.evicts) {
        hit();
        // Refresh the entry's place in the LRU order.
        store(token, known);

        return known.promise;
      }

      miss();

      const entry: Entry<T> = {
        promise: load().then(
          (value) => {
            if (value === null) {
              if (entries.get(token) === entry) {
                entries.delete(token);
              }
            } else if (entry.evicts?.some((match) => match(value))) {
              if (entries.get(token) === entry) {
                entries.delete(token);
              }
            } else {
              entry.value = value;
              delete entry.evicts;
              entry.until = Math.min(
                entry.until,
                untilFor(entry.until - ttlMs, expiresAt(value)),
              );
            }

            return value;
          },
          (cause: unknown) => {
            if (entries.get(token) === entry) {
              entries.delete(token);
            }

            throw cause;
          },
        ),
        until: now + ttlMs,
      };

      store(token, entry);

      return entry.promise;
    },

    seed(token, value) {
      const until = untilFor(clock(), expiresAt(value));

      store(token, { promise: Promise.resolve(value), value, until });

      return Promise.resolve();
    },

    evict(match) {
      for (const [key, entry] of entries) {
        if (entry.value === undefined) {
          (entry.evicts ??= []).push(match);
        } else if (match(entry.value)) {
          entries.delete(key);
        }
      }
    },

    count(counters) {
      sinks.add(counters);
    },

    clear() {
      entries.clear();

      for (const sink of sinks) {
        sink.hits = 0;
        sink.misses = 0;
      }
    },

    stats() {
      const [first] = sinks;

      return {
        hits: first?.hits ?? 0,
        misses: first?.misses ?? 0,
        size: entries.size,
      };
    },
  };
}

/**
 * The process-wide memo. The proxy and the render are separate module graphs
 * (ADR 0340) and share this slot on `globalThis`, so a verification the proxy
 * seeded is a hit in the render. A custom clock, bound, ttl or counter object
 * gets a private memo, which is what tests use. A `counters` object alone
 * attaches to the shared memo, so the proxy's seed after a refresh reaches the
 * render and the counts still cover every lookup.
 */
export function processSessionMemo<T>(
  expiresAt: (value: T) => number | null,
  options?: SessionMemoOptions,
  /**
   * Names the verifier configuration (`verifierFingerprint`). A hit skips the
   * signature, audience and issuer checks, so entries are kept apart per
   * configuration: two servers in one process share an entry only when they
   * verify alike. Read on the first lookup, so it may load the environment.
   */
  partition?: () => string,
): SessionMemo<T> {
  const given = options ?? {};

  if (
    given.now !== undefined ||
    given.max !== undefined ||
    given.ttlMs !== undefined
  ) {
    return sessionMemo(expiresAt, given);
  }

  // SAFETY: PROCESS_MEMO is this module's symbol, so nothing else writes that slot.
  const scope = globalThis as { [PROCESS_MEMO]?: SessionMemo<T> };
  scope[PROCESS_MEMO] ??= sessionMemo(expiresAt);
  const shared = scope[PROCESS_MEMO];

  if (given.counters) {
    shared.count(given.counters);
  }

  return partition ? partitioned(shared, partition) : shared;
}

/** A view of `memo` whose keys carry `partition()`, read once. */
function partitioned<T>(
  memo: SessionMemo<T>,
  partition: () => string,
): SessionMemo<T> {
  let prefix: string | undefined;

  const key = (token: string): string => {
    prefix ??= `${partition()}\u0000`;

    return `${prefix}${token}`;
  };

  return {
    get: (token, load) => memo.get(key(token), load),
    seed: (token, value) => memo.seed(key(token), value),
    count: (counters) => {
      memo.count(counters);
    },
    evict: (match) => {
      memo.evict(match);
    },
    clear: () => {
      memo.clear();
    },
    stats: () => memo.stats(),
  };
}

/** Drops the process-wide memo. Tests call it so one file cannot seed the next. */
export function clearProcessSessionMemo(): void {
  // SAFETY: PROCESS_MEMO is this module's symbol, so nothing else writes that slot.
  const scope = globalThis as { [PROCESS_MEMO]?: unknown };

  delete scope[PROCESS_MEMO];
}
