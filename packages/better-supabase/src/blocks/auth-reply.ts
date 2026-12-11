import type { DbError } from "../core/errors.ts";
import type { Result } from "../core/result.ts";

import { authErrorKind } from "../auth/error-kind.ts";
import { dbError, dbErrorOfStatus } from "../core/errors.ts";
import { err, ok, toDbError } from "../core/result.ts";

/** A supabase-js Auth answer: `data` or an `AuthError`. */
export type AuthReply<T> =
  | { readonly data: T; readonly error: null }
  | { readonly data: null; readonly error: object };

interface AuthLinkError {
  readonly message?: unknown;
  readonly name?: unknown;
  readonly status?: unknown;
  readonly code?: unknown;
}

/** The Auth error codes `authErrorKey` names, by the key it returns. */
const AUTH_ERROR_KEYS: Readonly<Record<string, string>> = {
  invalid_credentials: "auth.error.invalid_credentials",
  email_not_confirmed: "auth.error.email_not_confirmed",
  phone_not_confirmed: "auth.error.phone_not_confirmed",
  user_already_exists: "auth.error.user_already_exists",
  email_exists: "auth.error.user_already_exists",
  phone_exists: "auth.error.user_already_exists",
  weak_password: "auth.error.weak_password",
  same_password: "auth.error.same_password",
  user_banned: "auth.error.user_banned",
  user_not_found: "auth.error.invalid_credentials",
  signup_disabled: "auth.error.signup_disabled",
  email_provider_disabled: "auth.error.signup_disabled",
  otp_expired: "auth.error.code_expired",
  otp_disabled: "auth.error.code_expired",
  session_expired: "auth.error.session_expired",
  session_not_found: "auth.error.session_expired",
  refresh_token_not_found: "auth.error.session_expired",
  refresh_token_already_used: "auth.error.session_expired",
  reauthentication_needed: "auth.error.reauthentication_needed",
  reauthentication_not_valid: "auth.error.reauthentication_needed",
  insufficient_aal: "auth.error.mfa_required",
  mfa_verification_failed: "auth.error.mfa_failed",
  mfa_challenge_expired: "auth.error.code_expired",
  mfa_factor_not_found: "auth.error.mfa_failed",
  mfa_verification_rejected: "auth.error.mfa_failed",
  too_many_enrolled_mfa_factors: "auth.error.too_many_factors",
  over_request_rate_limit: "auth.error.rate_limited",
  over_email_send_rate_limit: "auth.error.rate_limited",
  over_sms_send_rate_limit: "auth.error.rate_limited",
  sso_provider_not_found: "auth.error.sso_not_configured",
  saml_provider_disabled: "auth.error.sso_not_configured",
  identity_already_exists: "auth.error.identity_linked",
  single_identity_not_deletable: "auth.error.last_identity",
  captcha_failed: "auth.error.captcha_failed",
};

/**
 * A stable i18n key for an Auth failure, from its `code`: one of the
 * `auth.error.*` keys, `auth.error.rate_limited` or `auth.error.network` by
 * kind, else `auth.error.unknown`. Show the translation, never Auth's own
 * message, which can name accounts and changes between Auth releases.
 */
export function authErrorKey(
  error: Pick<DbError, "kind"> & { readonly code?: string | undefined },
): string {
  const known =
    error.code === undefined ? undefined : AUTH_ERROR_KEYS[error.code];

  if (known !== undefined) {
    return known;
  }

  if (error.kind === "rate_limited") {
    return "auth.error.rate_limited";
  }

  return error.kind === "network" ? "auth.error.network" : "auth.error.unknown";
}

/**
 * An `AuthError` from the Auth API as a `DbError` with its code and a generic
 * message. Auth's own message is dropped: it can name accounts (whether an
 * email is registered) and is not translated. `authErrorKey` maps the code.
 */
function authFailure(error: object): DbError {
  // SAFETY: every AuthLinkError field is optional and type-checked below.
  const failure = error as AuthLinkError;
  const message = "Auth request failed";

  const status = typeof failure.status === "number" ? failure.status : 0;
  const base = typeof failure.code === "string" ? { code: failure.code } : {};

  const kind = authErrorKind(error);

  if (kind === "retryable") {
    return dbError("network", message, base);
  }

  if (kind === "rate-limited") {
    return dbError("rate_limited", message, base);
  }

  return dbErrorOfStatus(status, message, base);
}

/** Awaits an Auth call as a `Result`; a throw becomes its `DbError` too. */
export async function authResult<T>(
  call: () => PromiseLike<AuthReply<T>>,
): Promise<Result<T>> {
  try {
    const reply = await call();

    return reply.error === null
      ? ok(reply.data)
      : err(authFailure(reply.error));
  } catch (cause) {
    return err(toDbError(cause));
  }
}
