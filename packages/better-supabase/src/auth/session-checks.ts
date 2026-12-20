import { createClient, isAuthSessionMissingError } from "@supabase/supabase-js";

import { sessionKeyOf } from "./ended-sessions.ts";

/**
 * The Auth call that asks whether a session ended, and the bearer session check
 * built on it. `resolveAuth` loads this module on its first check, so it
 * imports nothing but supabase-js: a module of the proxy graph here would make
 * bundlers split a shared chunk out of the proxy.
 */

/** `banned`: Auth rejected the token with `error_code: "user_banned"`. */
export type SessionStatus = "active" | "ended" | "banned" | "unknown";

export interface AskAuthOptions {
  readonly url: string;
  readonly publishableKey: string;
  readonly fetch?: typeof fetch | undefined;
  readonly timeoutMs?: number | undefined;
}

const DEFAULT_TIMEOUT_MS = 5000;

/**
 * Asks Auth about the session behind an unexpired `token` through auth-js
 * `getUser(token)`.
 */
export async function askAuth(
  token: string,
  options: AskAuthOptions,
): Promise<SessionStatus> {
  const baseFetch = options.fetch ?? fetch;
  const timeoutMs = options.timeoutMs ?? DEFAULT_TIMEOUT_MS;

  // Workaround for supabase/supabase-js#2942: pass a signal to getUser
  // instead of wrapping fetch once auth-js takes one per call.
  const client = createClient(options.url, options.publishableKey, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: {
      fetch: (input, init) =>
        baseFetch(input, { ...init, signal: AbortSignal.timeout(timeoutMs) }),
    },
  });

  const { error } = await client.auth.getUser(token);

  if (!error) {
    return "active";
  }

  // auth-js reports Auth's 403 `session_not_found` as a missing session.
  // Workaround for supabase/supabase-js#2892: check the code once auth-js
  // keeps it.
  if (isAuthSessionMissingError(error)) {
    return "ended";
  }

  if (error.status === 401 || error.status === 403) {
    return error.code === "user_banned" ? "banned" : "ended";
  }

  return "unknown";
}

const CHECKS = Symbol.for("better-supabase.session-checks");
const LIMIT = 1000;

/** How long Auth's `active` answer for a bearer session is trusted. */
const BEARER_SESSION_TTL_MS = 30_000;

/**
 * The bearer session checks, keyed by the `session_id` claim (the token for a
 * token without one): sessions found ended until their token's `exp` (seconds),
 * Auth's `active` answers until `until` (epoch milliseconds), and the Auth
 * calls in flight.
 */
interface SessionChecks {
  readonly ended: Map<string, { status: "ended" | "banned"; exp: number }>;
  readonly active: Map<string, { userId: string; until: number }>;
  readonly pending: Map<
    string,
    { readonly promise: Promise<SessionStatus>; readonly userId: string }
  >;
  /**
   * Bumped by `forgetActiveSessions`, so a check that started before it does
   * not recache.
   */
  forgotten?: Map<string, number>;
}

/**
 * Shared on `globalThis`, so the proxy and a render in another module graph
 * keep one set per runtime.
 */
function sessionChecks(): SessionChecks {
  // SAFETY: CHECKS is a module symbol, so nothing else writes to that global slot.
  const scope = globalThis as { [CHECKS]?: SessionChecks };

  scope[CHECKS] ??= {
    ended: new Map(),
    active: new Map(),
    pending: new Map(),
    forgotten: new Map(),
  };

  const checks = scope[CHECKS];

  checks.forgotten ??= new Map();

  return checks;
}

function forgottenOf(checks: SessionChecks, userId: string): number {
  return checks.forgotten?.get(userId) ?? 0;
}

/** Sets `key`, first dropping expired entries and then the oldest at the limit. */
function bounded<V>(
  map: Map<string, V>,
  key: string,
  value: V,
  expired: (entry: V) => boolean,
): void {
  for (const [each, entry] of map) {
    if (expired(entry)) {
      map.delete(each);
    }
  }

  if (map.size >= LIMIT && !map.has(key)) {
    const oldest = map.keys().next();

    if (!oldest.done) {
      map.delete(oldest.value);
    }
  }

  map.set(key, value);
}

/**
 * Records the session `key` (`sessionKeyOf`) as ended until `exp` (seconds), so
 * a bearer check refuses every token of it without asking Auth.
 */
export function endSession(
  key: string,
  status: "ended" | "banned",
  exp: number,
  now: number = Date.now(),
): void {
  if (exp * 1000 <= now) {
    return;
  }

  const checks = sessionChecks();

  checks.active.delete(key);
  bounded(
    checks.ended,
    key,
    { status, exp },
    (entry) => entry.exp * 1000 <= now,
  );
}

/**
 * Records the session behind `token` as ended, from its `claims`, so a bearer
 * check refuses the session's other tokens too. A token without `exp` is not
 * kept.
 */
export function endTokenSession(
  token: string,
  claims: Readonly<Record<string, unknown>> | undefined,
  status: "ended" | "banned",
): void {
  const exp = claims?.["exp"];

  if (typeof exp === "number") {
    endSession(sessionKeyOf(token, claims), status, exp);
  }
}

/**
 * Forgets the cached `active` answers of `userId`'s sessions after a sign-out
 * in this process, so their next bearer request asks Auth again.
 */
export function forgetActiveSessions(userId: string): void {
  const checks = sessionChecks();

  checks.forgotten?.set(userId, forgottenOf(checks, userId) + 1);

  for (const [key, entry] of checks.active) {
    if (entry.userId === userId) {
      checks.active.delete(key);
    }
  }

  for (const [key, entry] of checks.pending) {
    if (entry.userId === userId) {
      checks.pending.delete(key);
    }
  }
}

/** Forgets every recorded bearer session check. For tests. */
export function clearSessionChecks(): void {
  const checks = sessionChecks();

  checks.ended.clear();
  checks.active.clear();
  checks.pending.clear();
  checks.forgotten?.clear();
}

/** The verified user a bearer check reads. */
export interface BearerUser {
  readonly token: string;
  readonly claims: Readonly<Record<string, unknown>>;
  readonly user: { readonly id: string };
  /** Seconds since epoch, from the token's `exp`. */
  readonly expiresAt: number | null;
}

/**
 * Whether the session behind a verified bearer token ended: a session this
 * process recorded first, then a cached `active` answer, then one Auth call per
 * session that concurrent requests share. `unknown` (Auth unreachable) keeps
 * the session and is not cached, like the cookie path's `verifySession`.
 */
export async function bearerSessionEnded(
  check: BearerUser,
  setting: true | { readonly ttlMs?: number },
  now: number,
  ask: () => Promise<SessionStatus>,
): Promise<"ended" | "banned" | undefined> {
  const key = sessionKeyOf(check.token, check.claims);
  const checks = sessionChecks();
  const ended = checks.ended.get(key);

  if (ended) {
    if (ended.exp * 1000 > now) {
      return ended.status;
    }

    checks.ended.delete(key);
  }

  const active = checks.active.get(key);

  if (active && active.until > now) {
    return undefined;
  }

  // Workaround for supabase/supabase-js#3042: auth-js has no method for GET
  // /oauth/userinfo, and Auth is closing GET /user to OAuth client tokens, so
  // asking about one could refuse a live token. Ask about them once auth-js
  // has the method.
  if (typeof check.claims["client_id"] === "string") {
    return undefined;
  }

  const started = forgottenOf(checks, check.user.id);
  let pending = checks.pending.get(key);

  if (!pending) {
    const promise = ask().finally(() => {
      if (checks.pending.get(key)?.promise === promise) {
        checks.pending.delete(key);
      }
    });

    pending = { promise, userId: check.user.id };
    checks.pending.set(key, pending);
  }

  const status = await pending.promise;

  switch (status) {
    case "active": {
      const until = Math.min(
        now +
          ((setting === true ? undefined : setting.ttlMs) ??
            BEARER_SESSION_TTL_MS),
        check.expiresAt === null ? Infinity : check.expiresAt * 1000,
      );

      if (until > now && forgottenOf(checks, check.user.id) === started) {
        bounded(
          checks.active,
          key,
          { userId: check.user.id, until },
          (entry) => entry.until <= now,
        );
      }

      return undefined;
    }

    case "ended":
    case "banned": {
      if (check.expiresAt !== null) {
        endSession(key, status, check.expiresAt, now);
      }

      return status;
    }

    case "unknown": {
      return undefined;
    }

    default: {
      const unhandled: never = status;

      return unhandled;
    }
  }
}
