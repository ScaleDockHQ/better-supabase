import type { UserClaims } from "@supabase/server";
import type { NextRequest } from "next/server.js";

import type { AuthState } from "../auth/resolve.ts";
import type {
  AuthorizeUrlParams,
  OtpParams,
  SignOutScope,
} from "../auth/sign-in.ts";
import type { AuthSession } from "../auth/view.ts";
import type { CurrentUser } from "../server/current-user.ts";
import type { AuthOutageHook } from "../server/entries/session.ts";
import type { RefreshPolicy } from "../server/request-kind.ts";

export interface ProxyOptions<C = unknown, P = unknown> {
  /**
   * Another middleware to compose with, such as next-intl's. It runs on the
   * original request, alongside auth; its rewrite, redirect or request headers
   * are kept, and refreshed cookies are merged into its response.
   */
  readonly before?: (
    request: NextRequest,
  ) => Response | undefined | Promise<Response | undefined>;
  /**
   * Answer before rendering, e.g. redirect signed-out users. Refreshed cookies
   * are kept.
   */
  readonly protect?: (
    auth: AuthState<C, P>,
    request: NextRequest,
  ) => Response | undefined | Promise<Response | undefined>;
  /**
   * Methods that run `protect`. Defaults to `GET` and `HEAD`, so a Server
   * Action POST is not redirected before the action runs. Set `true` to include
   * mutations, or pass the methods yourself.
   */
  readonly protectMethods?: true | readonly string[];
  /**
   * Post-processes the final response; return a new one to replace it. The
   * session cookies and cache headers are added to a replacement too. It also
   * receives the original request.
   */
  readonly after?: (
    response: Response,
    auth: AuthState<C, P>,
    request: NextRequest,
  ) => Response | undefined | void | Promise<Response | undefined | void>;
  /**
   * Adds `Server-Timing` entries in ms: `bsb-proxy` (the whole proxy),
   * `bsb-auth` (resolving the session), and `bsb-parse`, `bsb-verify`,
   * `bsb-refresh` and `bsb-ended` for the phases that ran.
   */
  readonly serverTiming?: boolean;
  /**
   * Whether a request may refresh an expiring session cookie: `true` (default,
   * every request), `"navigation"` (skips prefetch requests), `false`, or a
   * predicate. Set `"navigation"` so prefetches do not call Auth or spend
   * single-use refresh tokens.
   */
  readonly refresh?: RefreshPolicy;
  /**
   * Refresh a session whose token expires within this many seconds. A token
   * outside the window is verified locally and never refreshed. Defaults to
   * `auth.leeway`, else 60.
   */
  readonly leeway?: number;
  /**
   * Ask Auth whether the session still exists (one network call), on top-level
   * document loads only. `true` checks every document load. `"bootstrap"` skips
   * the call: `bsb.currentUser()` checks `session_active()` in the same query
   * as the page's data.
   */
  readonly verifySession?: true | "bootstrap" | VerifySessionOptions;
  /**
   * Called when a refresh failed because the Auth server was unreachable, timed
   * out or answered 5xx or 429. When the access token couldn't be kept
   * (`event.kept` is false), a returned `Response` replaces the proxy's
   * response, such as a 503 with `Retry-After`. A throw is logged and ignored.
   */
  readonly onAuthOutage?: AuthOutageHook;
}

export interface VerifySessionOptions {
  /**
   * The paths whose document loads check the session, such as `/settings`.
   * Defaults to every document load. Client navigations, prefetches and
   * mutations never check.
   */
  readonly paths?: readonly string[];
  readonly redirect?: string;
  /**
   * The `reason` query value on the redirect. Defaults to `session_not_found`
   * and `user_banned`.
   */
  readonly reasons?: { readonly ended?: string; readonly banned?: string };
}

export interface SignInCredentials {
  readonly email: string;
  readonly password: string;
  /** The `?next=` value from the sign-in URL; checked before use. */
  readonly next?: string | null;
}

export interface SignInOptions {
  /** Where to go when `next` is missing or not a same-origin path. */
  readonly fallback?: string;
}

/** `verifyOtp` input: a link's `token_hash`, or an email and its code. */
export type VerifyOtpParams = OtpParams & {
  /** Checked before use, like `signInWithPassword`'s. */
  readonly next?: string | null;
};

/** `signInWithOAuth` input. */
export interface SignInWithOAuthParams extends AuthorizeUrlParams {
  /** Where to go after the callback; checked before use. */
  readonly next?: string | null;
}

/** Where an email link lands. */
export interface EmailRedirect {
  /**
   * The absolute URL of the callback route that calls `exchangeCodeForSession`.
   * It must be in the project's redirect allow list.
   */
  readonly redirectTo: string;
  /** Rides on `redirectTo` as `?next=` when it is a same-origin path. */
  readonly next?: string | null;
}

/** `signInWithOtp` input. */
export interface SignInWithOtpParams extends EmailRedirect {
  readonly email: string;
  /** Create a user when no account has the email. Defaults to `true`. */
  readonly shouldCreateUser?: boolean;
  /** `user_metadata` for a user this creates. */
  readonly data?: Readonly<Record<string, unknown>>;
}

/** `resetPasswordForEmail` input. */
export interface ResetPasswordParams extends EmailRedirect {
  readonly email: string;
}

/** `signUp` input. */
export interface SignUpParams extends EmailRedirect {
  readonly email: string;
  readonly password: string;
  /** `user_metadata` for the new user. */
  readonly data?: Readonly<Record<string, unknown>>;
}

/** `resend` input. */
export interface ResendParams extends EmailRedirect {
  readonly type: "signup" | "email_change";
  readonly email: string;
}

/** `exchangeCodeForSession` input: the callback's `?code=` and `?next=`. */
export interface ExchangeCodeParams {
  readonly code: string;
  readonly next?: string | null;
}

/** `verifyMfa` input. */
export interface MfaVerification {
  readonly factorId: string;
  /** The code from the authenticator app. */
  readonly code: string;
  readonly next?: string | null;
}

/** `signOut` input. */
export interface SignOutParams {
  readonly scope?: SignOutScope;
  readonly next?: string | null;
}

/**
 * What the sign-in and sign-out helpers return: plain data, safe across the
 * action boundary. The committed session is on `getClaims()` and `context()`
 * for the rest of the request.
 */
export interface SignedIn {
  /** `next` when it is a same-origin path, else `fallback` (`/`). */
  readonly redirectTo: string;
  /**
   * The user has a verified MFA factor and the session is not `aal2` yet: send
   * them to the challenge (with `redirectTo` as its `next`) before
   * `redirectTo`. Advisory: keep the proxy and `action({ aal: 2 })` gates.
   */
  readonly mfa: boolean;
  /**
   * The signed-in user, read from the verified claims like `AuthSession.user`;
   * `null` once signed out.
   */
  readonly user: UserClaims | null;
}

/** What `startSupport` returns: plain data, safe across the action boundary. */
export interface SupportStarted {
  readonly sessionId: string;
  readonly targetUserId: string;
  readonly readOnly: boolean;
  /** ISO 8601. */
  readonly expiresAt: string;
}

/** A `bsb.currentUser({ require: "user" })` result: an active user session. */
export type SignedInCurrentUser<
  C = unknown,
  P = unknown,
  T = unknown,
  R = Readonly<Record<string, unknown>>,
> = CurrentUser<C, P, T, R> & {
  readonly session: Extract<AuthSession<C, P>, { readonly kind: "user" }>;
  readonly sessionActive: true;
};

export interface RequireAalOptions {
  /**
   * Page that enrolls or challenges a second factor. Signed-in users below the
   * level are redirected there with `?next=<path>`; without it they get a 403
   * Problem Details response.
   */
  readonly redirect?: string;
  /** Paths that need the level. Defaults to every path but `redirect`. */
  readonly match?: (pathname: string) => boolean;
}
