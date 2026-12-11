import type { DbError } from "../../core/errors.ts";

import { amrOf } from "../../auth/mfa.ts";
import { dbError } from "../../core/errors.ts";

/** The `amr` methods of a WebAuthn (passkey or security key) verification. */
const PHISHING_RESISTANT = new Set(["mfa/webauthn", "webauthn"]);

/** The `amr` methods of a second factor. */
const SECOND_FACTOR = new Set([
  "totp",
  "mfa/totp",
  "mfa/phone",
  "mfa/webauthn",
  "webauthn",
]);

export interface AuthenticatorRequirement {
  /**
   * Only a WebAuthn verification counts (NIST SP 800-63B phishing resistance).
   * TOTP, phone codes and passwords do not.
   */
  readonly phishingResistant?: boolean;
  /**
   * The most seconds since the qualifying verification, for a reauthentication
   * limit such as 12 hours (43200) at AAL3.
   */
  readonly maxAgeSeconds?: number;
  /** Seconds since epoch. Default the clock. */
  readonly now?: () => number;
}

/** The caller `requireAuthenticator` checks: the `auth` of a handler. */
export type AuthenticatorSubject =
  | { readonly kind: "user"; readonly claims: object }
  | { readonly kind: string };

/**
 * A check for how the user verified in this session, read from the token's
 * `amr` entries: `undefined` when a WebAuthn verification (or, without
 * `phishingResistant`, any second factor) is in the token and no older than
 * `maxAgeSeconds`; otherwise a `forbidden` error with code
 * `AUTHENTICATOR_REQUIRED` and `required: "aal2"`, for the client to start a
 * challenge. Non-user callers pass, as with `checkAal`.
 */
export function requireAuthenticator(
  requirement: AuthenticatorRequirement = {},
): (auth: AuthenticatorSubject) => DbError | undefined {
  const { maxAgeSeconds } = requirement;

  if (
    maxAgeSeconds !== undefined &&
    (!Number.isFinite(maxAgeSeconds) || maxAgeSeconds <= 0)
  ) {
    throw new TypeError("maxAgeSeconds must be a positive number");
  }

  const methods =
    requirement.phishingResistant === true ? PHISHING_RESISTANT : SECOND_FACTOR;

  const now = requirement.now ?? (() => Date.now() / 1000);

  return (auth) => {
    if (auth.kind !== "user" || !("claims" in auth)) {
      return;
    }

    // SAFETY: user claims are a JWT payload object, and amrOf checks every field it reads.
    const entries = amrOf(auth.claims as Record<string, unknown>);

    const oldest =
      maxAgeSeconds === undefined ? -Infinity : now() - maxAgeSeconds;

    const met = entries.some(
      (entry) => methods.has(entry.method) && entry.timestamp >= oldest,
    );

    if (met) {
      return;
    }

    return dbError(
      "forbidden",
      requirement.phishingResistant === true
        ? "Verify with a passkey or security key to continue"
        : "Verify a second factor to continue",
      { code: "AUTHENTICATOR_REQUIRED", required: "aal2" },
    );
  };
}
