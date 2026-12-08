import { decodeJwtPayload } from "../core/base64.ts";

/**
 * The access tokens this process found ended, without `@supabase/supabase-js`:
 * the proxy reads them (`endedSessionOf`), so they live apart from the Auth
 * call in `./ended.ts` and `./session-checks.ts`.
 */

const ENDED = Symbol.for("better-supabase.ended-tokens");
const ENDED_LIMIT = 1000;

/** Access tokens a database check found ended, until each token's `exp`. */
type EndedTokens = Map<string, { status: "ended" | "banned"; exp: number }>;

/**
 * Shared on `globalThis`, so the proxy sees what a render in another module
 * graph recorded.
 */
function endedTokens(): EndedTokens {
  // SAFETY: ENDED is a module symbol, so nothing else writes to that global slot.
  const scope = globalThis as { [ENDED]?: EndedTokens };

  scope[ENDED] ??= new Map();

  return scope[ENDED];
}

/**
 * Records that the session behind `token` ended, as `bsb.currentUser()` learns
 * from `session_active()`, so the proxy clears its cookies on the next request
 * this process serves. A token past its `exp` is not kept.
 */
export function markSessionEnded(
  token: string,
  status: "ended" | "banned",
  now: () => number = Date.now,
): void {
  const exp = decodeJwtPayload(token)?.["exp"];

  if (typeof exp !== "number" || exp * 1000 <= now()) {
    return;
  }

  const tokens = endedTokens();

  for (const [key, entry] of tokens) {
    if (entry.exp * 1000 <= now()) {
      tokens.delete(key);
    }
  }

  if (tokens.size >= ENDED_LIMIT) {
    const oldest = tokens.keys().next();

    if (!oldest.done) {
      tokens.delete(oldest.value);
    }
  }

  tokens.set(token, { status, exp });
}

/** How the session behind `token` ended, if `markSessionEnded` recorded it. */
export function endedSessionOf(
  token: string,
  now: () => number = Date.now,
): "ended" | "banned" | undefined {
  const entry = endedTokens().get(token);

  if (entry === undefined) {
    return undefined;
  }

  if (entry.exp * 1000 <= now()) {
    endedTokens().delete(token);

    return undefined;
  }

  return entry.status;
}

/**
 * The key of a token's session in the bearer session checks: its `session_id`,
 * else the token itself.
 */
export function sessionKeyOf(
  token: string,
  claims: Readonly<Record<string, unknown>> | undefined,
): string {
  const id = claims?.["session_id"];

  return typeof id === "string" && id !== "" ? id : token;
}

/**
 * The slot `./session-checks.ts` keeps its sessions in, read here without
 * loading it.
 */
const CHECKS = Symbol.for("better-supabase.session-checks");

/**
 * How the session behind a verified token ended, if this process recorded it
 * (`markSessionEnded` for the token, or a sign-out or bearer check for its
 * session). A map lookup: it asks Auth nothing and loads no module.
 */
export function knownSessionEnd(
  token: string,
  claims: Readonly<Record<string, unknown>> | undefined,
  now: () => number = Date.now,
): "ended" | "banned" | undefined {
  const byToken = endedSessionOf(token, now);

  if (byToken) {
    return byToken;
  }

  // SAFETY: CHECKS is the module symbol `./session-checks.ts` writes this shape to.
  const scope = globalThis as {
    [CHECKS]?: {
      readonly ended: Map<string, { status: "ended" | "banned"; exp: number }>;
    };
  };

  const entry = scope[CHECKS]?.ended.get(sessionKeyOf(token, claims));

  return entry && entry.exp * 1000 > now() ? entry.status : undefined;
}
