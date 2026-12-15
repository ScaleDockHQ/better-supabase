import type { Aal } from "../auth/mfa.ts";
import type { AuthState } from "../auth/resolve.ts";
import type { DbError } from "../core/errors.ts";
import type { RefreshPolicy } from "./request-kind.ts";

import { actorOf, delegationOf } from "../auth/actor.ts";
import { checkAal } from "../auth/mfa.ts";
import { isAnonymousUser } from "../auth/view.ts";
import { dbError, dbErrorOf, isDbError } from "../core/errors.ts";
import { jsonResponse, wireReplacer } from "../core/json.ts";
import { problemResponse } from "../core/problem.ts";
import { toDbError } from "../core/result.ts";

export type AuthKind = AuthState["kind"];

/**
 * An auth kind a guard lets through. `anonymous` admits users signed in with
 * `signInAnonymously()` (`is_anonymous`); `anon` admits callers without a
 * session only.
 */
export type AllowedCaller = Exclude<AuthKind, "invalid"> | "anonymous";

export interface GuardOptions {
  /**
   * Callers allowed through. Defaults to `['user']`, which refuses anonymous
   * sign-ins. Only `'anonymous'` admits them: `['anonymous']` alone admits
   * anonymous sign-ins and refuses other users, and `'none'` (no session) never
   * admits them.
   */
  readonly allow?: readonly AllowedCaller[];
  /**
   * Assurance level user sessions need. `aal2` answers 403 with `required:
   * 'aal2'` until the user verifies a second factor.
   */
  readonly aal?: Aal;
  /**
   * OAuth scopes a delegated token (an OAuth client or an `act` chain) or an
   * API key needs. A missing one answers 403 with `error="insufficient_scope"`.
   * The user's own session is not limited by scopes.
   */
  readonly scopes?: readonly string[];
}

/**
 * Guard options for middleware and fetch handlers that resolve the caller
 * themselves.
 */
export interface MiddlewareOptions extends GuardOptions {
  /**
   * Refresh an expired cookie session and send the new cookies. Only for routes
   * browsers call with cookies; bearer tokens never refresh. Parallel requests
   * share one token refresh, so every request may refresh.
   */
  readonly refresh?: RefreshPolicy;
  /**
   * Read the session cookie. Defaults to true; `false` resolves bearer tokens
   * and API keys only, for routes that native apps and servers call. It can't
   * be combined with `refresh`, which rewrites cookies.
   */
  readonly cookies?: boolean;
}

/**
 * Refuses `cookies: false` with a `refresh` policy at setup: a refresh reads
 * and writes the session cookie.
 */
export function assertCookieRefresh(
  options: Pick<MiddlewareOptions, "cookies" | "refresh">,
): void {
  if (
    options.cookies === false &&
    options.refresh !== undefined &&
    options.refresh !== false
  ) {
    throw new TypeError(
      "better-supabase: `cookies: false` can't be combined with `refresh`; a refresh needs the session cookie",
    );
  }
}

/**
 * The scopes a delegated user token lacks. Empty for the user's own session,
 * which a support or impersonated session counts as: an `oauth-client` actor,
 * and an `agent` on a token with a `scope`, are limited to what the user
 * delegated.
 */
function missingScopes(
  auth: Extract<AuthState, { kind: "user" }>,
  required: readonly string[],
): readonly string[] {
  if (required.length === 0) {
    return [];
  }

  const outcome = actorOf(auth.claims);

  if (!outcome.ok) {
    return [];
  }

  const delegation = delegationOf(auth.claims);
  const kind = outcome.actor?.kind;

  if (kind !== "oauth-client" && !(kind === "agent" && delegation)) {
    return [];
  }

  const granted = new Set(delegation?.scopes);

  return required.filter((scope) => !granted.has(scope));
}

/** An API key's `*` scope grants every scope. */
function missingKeyScopes(
  granted: readonly string[],
  required: readonly string[],
): readonly string[] {
  if (granted.includes("*")) {
    return [];
  }

  return required.filter((scope) => !granted.includes(scope));
}

/** `undefined` when `auth` may pass; otherwise the 401/403 error to send. */
export function guard(
  auth: AuthState,
  allow: GuardOptions["allow"] = ["user"],
  aal: Aal = "aal1",
  scopes: readonly string[] = [],
): DbError | undefined {
  if (auth.kind === "invalid") {
    return auth.error;
  }

  const anonymous = auth.kind === "user" && isAnonymousUser(auth.claims);

  if (anonymous ? allow.includes("anonymous") : allow.includes(auth.kind)) {
    const denied = checkAal(auth, aal);

    if (denied) {
      return denied;
    }

    if (auth.kind !== "user" && auth.kind !== "apiKey") {
      return undefined;
    }

    const missing =
      auth.kind === "apiKey"
        ? missingKeyScopes(auth.scopes, scopes)
        : missingScopes(auth, scopes);

    return missing.length > 0
      ? dbError("forbidden", `The token lacks the scope ${missing.join(" ")}`, {
          code: "INSUFFICIENT_SCOPE",
          scopes,
        })
      : undefined;
  }

  if (anonymous) {
    return dbError("forbidden", "Sign up to continue", {
      code: "ANONYMOUS_USER",
    });
  }

  return auth.kind === "none"
    ? dbError("unauthorized", "Sign in to continue", {
        code: "MISSING_CREDENTIALS",
      })
    : dbError("forbidden", `A ${auth.kind} caller is not allowed here`);
}

/**
 * The refusal for an OAuth client whose token delegates no permission scope (no
 * `scope` claim, or identity scopes such as `openid` only). An actor with no
 * delegation is denied everything, so `createMcp` refuses such a client unless
 * its `requiredScopes` decide what a client needs.
 */
export function undelegatedClient(
  auth: AuthState,
  advertised: readonly string[] = [],
): DbError | undefined {
  if (auth.kind !== "user") {
    return undefined;
  }

  const outcome = actorOf(auth.claims);

  if (!outcome.ok || outcome.actor?.kind !== "oauth-client") {
    return undefined;
  }

  const delegation = delegationOf(auth.claims);

  if (delegation !== undefined && delegation.scopes.length > 0) {
    return undefined;
  }

  return dbError(
    "forbidden",
    "The client was delegated no scope; ask the user to grant one",
    { code: "INSUFFICIENT_SCOPE", scopes: advertised },
  );
}

export function isResult(
  value: unknown,
): value is { ok: boolean; data: unknown; error: unknown } {
  return (
    typeof value === "object" &&
    value !== null &&
    "ok" in value &&
    "data" in value &&
    "error" in value
  );
}

export type Settled =
  | { readonly ok: true; readonly data: unknown }
  | { readonly ok: false; readonly error: DbError };

/**
 * Settles a handler's return value: `Result`s and `AsyncResult`s unwrap, thrown
 * `DbException`s (or errors whose `cause` is a `DbError`) become errors,
 * anything else is data. Other thrown errors propagate.
 */
export async function settle(run: () => unknown): Promise<Settled> {
  try {
    const value: unknown = await run();

    if (!isResult(value)) {
      return { ok: true, data: value };
    }

    if (value.ok) {
      return { ok: true, data: value.data };
    }

    return {
      ok: false,
      error: isDbError(value.error) ? value.error : toDbError(value.error),
    };
  } catch (cause) {
    const thrown = dbErrorOf(cause);

    if (thrown) {
      return { ok: false, error: thrown };
    }

    throw cause;
  }
}

export interface RespondOptions {
  readonly instance?: string;
  readonly expose?: boolean;
  /** Status for data responses. Defaults to 200 (204 without data). */
  readonly status?: number;
}

/**
 * What a response that depends on the caller says to caches, RFC 9111: never
 * store it, so no shared cache or browser serves it to another user.
 */
export const PRIVATE_NO_STORE = "private, no-store";

/**
 * A handler's value as a response: `Response` as is, data as JSON, errors as
 * Problem Details. Data and errors carry `Cache-Control: private, no-store`,
 * and UTC timestamps end in `Z`. A handler that wants to be cached returns its
 * own `Response`.
 */
export async function respond(
  run: () => unknown,
  options: RespondOptions = {},
): Promise<Response> {
  const settled = await settle(run);
  const headers = { "cache-control": PRIVATE_NO_STORE };

  if (!settled.ok) {
    return problemResponse(settled.error, { ...options, headers });
  }

  if (settled.data instanceof Response) {
    return settled.data;
  }

  if (settled.data === undefined) {
    return new Response(null, { status: 204 });
  }

  return jsonResponse(
    settled.data,
    { status: options.status ?? 200, headers },
    wireReplacer,
  );
}

/**
 * Prefetching the JWKS would add a network call to every test that builds a
 * server.
 */
export function defaultPrefetchJwks(): boolean {
  // oxlint-disable-next-line typescript/prefer-optional-chain -- `process?.env` throws where `process` is undeclared.
  return typeof process === "undefined" || process.env["NODE_ENV"] !== "test";
}

export function defaultExpose(): boolean {
  return (
    // oxlint-disable-next-line typescript/prefer-optional-chain -- `process?.env` throws where `process` is undeclared.
    typeof process !== "undefined" && process.env["NODE_ENV"] === "development"
  );
}
