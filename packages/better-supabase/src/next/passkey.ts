import type { AuthError, SupabaseClient } from "@supabase/supabase-js";

import type { DbError } from "../core/errors.ts";
import type { ActionResult } from "../server/kit.ts";

import { authFailure } from "../auth/sign-in.ts";
import { dbError } from "../core/errors.ts";

/**
 * WebAuthn request options in their JSON form
 * (`PublicKeyCredentialRequestOptionsJSON`). Pass them to
 * `PublicKeyCredential.parseRequestOptionsFromJSON()` in the browser, then to
 * `navigator.credentials.get({ publicKey })`.
 */
export interface PasskeyRequestOptionsJSON {
  /** Base64url. */
  readonly challenge: string;
  readonly rpId?: string;
  readonly timeout?: number;
  readonly userVerification?: string;
  readonly allowCredentials?: readonly {
    readonly id: string;
    readonly type: string;
    readonly transports?: readonly string[];
  }[];
  readonly hints?: readonly string[];
  readonly extensions?: object;
}

/**
 * The browser's assertion in its JSON form (`credential.toJSON()`, an
 * `AuthenticationResponseJSON`), every binary field base64url.
 */
export interface PasskeyCredentialJSON {
  readonly id: string;
  readonly rawId: string;
  readonly type: string;
  readonly response: {
    readonly clientDataJSON: string;
    readonly authenticatorData: string;
    readonly signature: string;
    readonly userHandle?: string;
  };
  readonly authenticatorAttachment?: string | null;
  readonly clientExtensionResults: object;
}

/** What `startPasskeySignIn` returns for the browser's ceremony. */
export interface PasskeyChallenge {
  /** Pass it back to `finishPasskeySignIn` with the credential. */
  readonly challengeId: string;
  readonly options: PasskeyRequestOptionsJSON;
  /** Epoch seconds after which Auth rejects the challenge. */
  readonly expiresAt: number;
}

/** The passkey API of auth-js, `undefined` on a release without it. */
export function passkeyApi(
  auth: SupabaseClient["auth"],
): SupabaseClient["auth"]["passkey"] | undefined {
  return "passkey" in auth ? auth.passkey : undefined;
}

const PASSKEY_UNSUPPORTED: DbError = dbError(
  "unsupported",
  "Passkey sign-in needs a @supabase/supabase-js release with auth.passkey",
  { code: "passkey_unsupported" },
);

/**
 * A passkey flow's error as a `DbError`. auth-js reports a malformed credential
 * or challenge as a `WebAuthnError`, and Auth's own errors as an `AuthError`.
 */
export function passkeyFailure(
  error: Error & { readonly code?: string | undefined },
  what: string,
  timedOut: boolean,
): DbError {
  if (error.name === "WebAuthnError") {
    return dbError("invalid_request", `${what} failed`, {
      ...(error.code === undefined ? {} : { code: error.code }),
    });
  }

  // SAFETY: auth-js returns an AuthError for everything but a WebAuthnError.
  // oxlint-disable-next-line typescript/no-unsafe-class-instance-assignment -- auth-js built it; the cast only names its class.
  return authFailure(error as AuthError, what, timedOut);
}

/**
 * Runs `run` with the passkey API, or answers `unsupported` on a supabase-js
 * without it.
 */
export function withPasskey<T>(
  auth: SupabaseClient["auth"],
  run: (passkey: SupabaseClient["auth"]["passkey"]) => Promise<ActionResult<T>>,
): Promise<ActionResult<T>> {
  const passkey = passkeyApi(auth);

  return passkey
    ? run(passkey)
    : Promise.resolve({ ok: false, data: null, error: PASSKEY_UNSUPPORTED });
}
