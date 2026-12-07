import type { JWTClaims, UserClaims } from "@supabase/server";

import type { JwsAlgorithm } from "../core/jws.ts";

import { decodeJwtHeader } from "../core/base64.ts";
import { JwsError, jwksOf, verifyCompact } from "../core/jws.ts";

/**
 * The algorithms the local verifier checks; anything else goes to
 * `@supabase/server`.
 */
const LOCAL_ALGORITHMS: readonly JwsAlgorithm[] = [
  "ES256",
  "RS256",
  "PS256",
  "EdDSA",
  "Ed25519",
];

/**
 * How far in the future `nbf` may be: Supabase's `get_claims` spec (sdk#419)
 * allows 60 seconds of clock skew on local verification. `exp` has no leeway,
 * as before. auth-js `getClaims` skips the `nbf` check today
 * (supabase/supabase-js#3026, fixed by PR #3027 with the same skew). The `iss`
 * and `aud` checks here are not part of the merged `get_claims` spec, so they
 * stay local.
 */
export const NBF_SKEW_SECONDS = 60;

export interface VerifyUserJwtOptions {
  /** The `aud` the token must carry, or one of these. */
  readonly audience: string | readonly string[];
  /** The `iss` the token must carry, or one of these. Unset skips the check. */
  readonly issuer?: string | readonly string[];
  /** Epoch seconds. */
  readonly now: number;
}

export type VerifyUserJwtResult =
  | { readonly ok: true; readonly claims: JWTClaims; readonly user: UserClaims }
  | { readonly ok: false; readonly reason: string };

/**
 * Whether the local verifier takes this token: a `kid` and an asymmetric `alg`
 * it checks. A token without a `kid` (a legacy shared-secret token) or with
 * another `alg` (HS256 with a `kid`, ES384) is left to `@supabase/server`.
 */
export function verifiesLocally(token: string): boolean {
  const header = decodeJwtHeader(token);
  const alg = header?.["alg"];

  return (
    typeof header?.["kid"] === "string" &&
    typeof alg === "string" &&
    LOCAL_ALGORITHMS.some((name) => name === alg)
  );
}

function matches(
  claim: unknown,
  expected: string | readonly string[],
): boolean {
  const wanted = typeof expected === "string" ? [expected] : expected;

  if (typeof claim === "string") {
    return wanted.includes(claim);
  }

  return (
    Array.isArray(claim) &&
    claim.some((value) => typeof value === "string" && wanted.includes(value))
  );
}

/** Why the signature check failed, in the words `@supabase/server` uses. */
function signatureReason(error: unknown): string {
  if (!(error instanceof JwsError)) {
    return "the token is malformed";
  }

  switch (error.code) {
    case "JWS_KEY": {
      return 'no key in the JWKS matches the token\'s "kid"';
    }

    case "JWS_SIGNATURE": {
      return "the signature did not verify against the configured JWKS";
    }

    case "JWS_ALG": {
      return "the token's signing algorithm is not supported";
    }

    default: {
      return "the token is malformed";
    }
  }
}

/**
 * Verifies a user access token against `jwks` with WebCrypto and a public key
 * imported once per key, then checks `exp`, `nbf` (with 60 seconds of skew),
 * `aud`, `iss` when asked, and a string `sub`. Call it only for a token
 * `verifiesLocally` accepts.
 *
 * `@supabase/server` builds a jose key set per call, so it imports the key on
 * every verification (supabase/server#199); this path skips that import. Remove
 * it, and call `verifyCredentials` again, once supabase/server#199 caches
 * imported keys.
 */
export async function verifyUserJwt(
  token: string,
  jwks: { readonly keys: readonly Readonly<Record<string, unknown>>[] },
  options: VerifyUserJwtOptions,
): Promise<VerifyUserJwtResult> {
  let payload: Readonly<Record<string, unknown>>;

  try {
    ({ payload } = await verifyCompact(token, jwksOf(jwks, { rsa: true }), {
      algorithms: LOCAL_ALGORITHMS,
    }));
  } catch (error) {
    return { ok: false, reason: signatureReason(error) };
  }

  const { exp, nbf, aud, iss, sub } = payload;

  if (exp !== undefined && typeof exp !== "number") {
    return { ok: false, reason: 'its "exp" claim is malformed' };
  }

  if (typeof exp === "number" && exp <= options.now) {
    return { ok: false, reason: "the token has expired" };
  }

  if (nbf !== undefined && typeof nbf !== "number") {
    return { ok: false, reason: 'its "nbf" claim is malformed' };
  }

  if (typeof nbf === "number" && nbf > options.now + NBF_SKEW_SECONDS) {
    return { ok: false, reason: 'its "nbf" claim is in the future' };
  }

  if (!matches(aud, options.audience)) {
    return {
      ok: false,
      reason:
        aud === undefined
          ? 'it has no "aud" claim, but an audience is configured'
          : 'its "aud" claim does not match the configured audience',
    };
  }

  if (options.issuer !== undefined && !matches(iss, options.issuer)) {
    return {
      ok: false,
      reason:
        iss === undefined
          ? 'it has no "iss" claim, but an issuer is configured'
          : 'its "iss" claim does not match the configured issuer',
    };
  }

  if (typeof sub !== "string") {
    return {
      ok: false,
      reason: 'it has no "sub" claim, so it identifies no user',
    };
  }

  // SAFETY: a verified Supabase access token payload with a string `sub`;
  // callers read every other claim through its own type check.
  const claims = payload as JWTClaims;

  // The same mapping `@supabase/server` makes (`jwtClaimsToUserClaims`).
  const user: UserClaims = {
    id: sub,
    ...(claims.role === undefined ? {} : { role: claims.role }),
    ...(claims.email === undefined ? {} : { email: claims.email }),
    ...(claims.app_metadata === undefined
      ? {}
      : { appMetadata: claims.app_metadata }),
    ...(claims.user_metadata === undefined
      ? {}
      : { userMetadata: claims.user_metadata }),
  };

  return { ok: true, claims, user };
}
