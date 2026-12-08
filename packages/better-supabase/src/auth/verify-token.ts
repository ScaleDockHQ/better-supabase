import type { JWTClaims, UserClaims } from "@supabase/server";
import type { JSONWebKeySet, JWK, JWTVerifyGetKey } from "jose";

import {
  createLocalJWKSet,
  decodeProtectedHeader,
  importJWK,
  jwtVerify,
} from "jose";

/** What `verifyAccessToken` found. */
export type TokenVerification =
  | { readonly ok: true; readonly claims: JWTClaims; readonly user: UserClaims }
  | {
      readonly ok: false;
      /**
       * `JWKS_FETCH_FAILED` when the key set itself is unusable, `INVALID_JWT`
       * for anything wrong with the token. The codes `@supabase/server` uses.
       */
      readonly code: "INVALID_JWT" | "JWKS_FETCH_FAILED";
      readonly message: string;
    };

export interface TokenVerifyOptions {
  readonly audience?: string | readonly string[];
  readonly issuer?: string | readonly string[];
}

/** A JWK Set as the issuer serves it. */
export interface TokenJwks {
  readonly keys: readonly unknown[];
}

/**
 * A key set built once per JWK Set object. jose keeps each imported key inside
 * it, so a `kid` is imported once per key set instead of once per token. The
 * key objects are kept too: a set whose `keys` array was edited in place is
 * built again.
 */
interface KeySetEntry {
  readonly members: readonly unknown[];
  readonly getKey: JWTVerifyGetKey;
}

let keySets = new WeakMap<TokenJwks, KeySetEntry>();

// Typed from `crypto.subtle`, because `CryptoKey` is a value only under @types/node without the DOM lib.
type ImportedSecret = ReturnType<typeof crypto.subtle.importKey>;

/** Imported HS256 keys, by the JWK object they came from. */
let secrets = new WeakMap<object, ImportedSecret>();

/** Forgets every imported key. For tests and benchmarks. */
export function clearTokenKeys(): void {
  keySets = new WeakMap();
  secrets = new WeakMap();
}

function sameMembers(
  members: readonly unknown[],
  keys: readonly unknown[],
): boolean {
  if (members.length !== keys.length) {
    return false;
  }

  for (let index = 0; index < keys.length; index += 1) {
    if (members[index] !== keys[index]) {
      return false;
    }
  }

  return true;
}

/** The cached key set for `jwks`; throws like `createLocalJWKSet` on a bad set. */
function keySetOf(jwks: TokenJwks): JWTVerifyGetKey {
  const cached = keySets.get(jwks);

  if (
    cached &&
    Array.isArray(jwks.keys) &&
    sameMembers(cached.members, jwks.keys)
  ) {
    return cached.getKey;
  }

  // SAFETY: the issuer's JWK Set as given; createLocalJWKSet validates its shape and throws ERR_JWKS_INVALID.
  const getKey = createLocalJWKSet(jwks as JSONWebKeySet);

  keySets.set(jwks, { members: [...jwks.keys], getKey });

  return getKey;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

/** The HS256 key with this `kid`; only a key that names `alg: HS256` counts. */
function hs256Key(jwks: TokenJwks, kid: string): JWK | undefined {
  const found = jwks.keys.find(
    (key) => isRecord(key) && key["alg"] === "HS256" && key["kid"] === kid,
  );

  // SAFETY: a JWK Set member; importJWK validates it.
  return found as JWK | undefined;
}

/**
 * The HMAC key for an HS256 JWK. `importJWK` checks the JWK and returns its
 * bytes, which `jwtVerify` would import again on every call; the `CryptoKey`
 * made from them once is kept instead.
 */
function importSecret(jwk: JWK): ImportedSecret {
  let secret = secrets.get(jwk);

  if (!secret) {
    secret = importJWK(jwk, "HS256").then((bytes) =>
      bytes instanceof Uint8Array
        ? crypto.subtle.importKey(
            "raw",
            // SAFETY: jose decodes `k` into a fresh Uint8Array over an ArrayBuffer.
            bytes as Uint8Array<ArrayBuffer>,
            { name: "HMAC", hash: "SHA-256" },
            false,
            ["verify"],
          )
        : bytes,
    );
    secrets.set(jwk, secret);
    // A failed import is not kept, so the next call reports it again.
    secret.catch(() => secrets.delete(jwk));
  }

  return secret;
}

/** The jose codes that mean the key set, not the token, is the problem. */
const KEY_SET_FAILURES = new Set([
  "ERR_JWKS_TIMEOUT",
  "ERR_JWKS_INVALID",
  "ERR_JOSE_GENERIC",
]);

function joseCode(error: unknown): string | undefined {
  const code = isRecord(error) ? error["code"] : undefined;

  return typeof code === "string" && code.startsWith("ERR_") ? code : undefined;
}

/** Why jose rejected a token, by its error code. */
const JOSE_REASONS: Readonly<Record<string, string>> = {
  ERR_JWT_EXPIRED: "the token has expired",
  ERR_JWS_SIGNATURE_VERIFICATION_FAILED:
    "the signature does not match the key set",
  ERR_JWKS_NO_MATCHING_KEY: "no key in the key set matches the token's kid",
  ERR_JWKS_MULTIPLE_MATCHING_KEYS:
    "more than one key in the key set matches the token's kid",
  ERR_JOSE_ALG_NOT_ALLOWED: "the token's signing algorithm is not supported",
  ERR_JOSE_NOT_SUPPORTED: "the token's signing algorithm is not supported",
};

function joseReason(error: unknown): string {
  const code = joseCode(error);

  if (code === "ERR_JWT_CLAIM_VALIDATION_FAILED") {
    const claim = isRecord(error) ? error["claim"] : undefined;

    return `its ${typeof claim === "string" ? claim : "registered"} claim failed validation`;
  }

  return (code && JOSE_REASONS[code]) ?? "the token is malformed";
}

function invalid(reason: string): TokenVerification {
  return {
    ok: false,
    code: "INVALID_JWT",
    message: `The access token failed verification: ${reason}`,
  };
}

/** An empty string, `null` or an array with an empty member: a setup mistake. */
function emptyOption(value: unknown): boolean {
  return (
    value === "" ||
    value === null ||
    (Array.isArray(value) &&
      (value.length === 0 || value.some((item) => !item)))
  );
}

/**
 * The user `verifyCredentials` returns for these claims. Every member is
 * present, `undefined` when the claim is missing, as upstream sets them.
 */
function userOf(claims: JWTClaims): UserClaims {
  const user = {
    id: claims.sub,
    role: claims.role,
    email: claims.email,
    appMetadata: claims.app_metadata,
    userMetadata: claims.user_metadata,
  };

  // SAFETY: UserClaims with its optional members present and possibly undefined.
  return user as UserClaims;
}

/**
 * Verifies a user access token against an inline JWK Set with jose, keeping the
 * imported keys between calls (ADR 1313). It accepts and rejects the same
 * tokens as `verifyCredentials` from `@supabase/server/core` in `user` mode,
 * with the same error codes and claims: the header needs `alg` and `kid`, an
 * HS256 token needs a key in the set that names `alg: HS256`, `exp`, `nbf`,
 * `aud` and `iss` are checked by `jwtVerify` without clock tolerance, and the
 * payload needs a string `sub`. Workaround for supabase/server#198 and #199:
 * return to `verifyCredentials` once it takes a resolver or keeps the key set.
 */
export async function verifyAccessToken(
  token: string,
  jwks: TokenJwks,
  options: TokenVerifyOptions,
): Promise<TokenVerification> {
  let alg: string | undefined;
  let kid: string | undefined;

  try {
    ({ alg, kid } = decodeProtectedHeader(token));
  } catch {
    return invalid("its header could not be decoded");
  }

  if (!alg || !kid) {
    return invalid("its header has no alg or no kid");
  }

  if (emptyOption(options.audience) || emptyOption(options.issuer)) {
    return invalid("the configured audience or issuer is empty");
  }

  // SAFETY: jose reads the audience and issuer arrays and never writes them.
  const audience = options.audience as string | string[] | undefined;
  // SAFETY: as above.
  const issuer = options.issuer as string | string[] | undefined;

  const verifyOptions = {
    ...(audience === undefined ? {} : { audience }),
    ...(issuer === undefined ? {} : { issuer }),
  };

  try {
    const getKey = keySetOf(jwks);
    let payload: Record<string, unknown>;

    if (alg === "HS256") {
      const jwk = hs256Key(jwks, kid);

      if (!jwk) {
        return invalid("no HS256 key in the key set matches the token's kid");
      }

      ({ payload } = await jwtVerify(
        token,
        await importSecret(jwk),
        verifyOptions,
      ));
    } else {
      ({ payload } = await jwtVerify(token, getKey, verifyOptions));
    }

    if (typeof payload["sub"] !== "string") {
      return invalid("it has no sub claim, so it names no user");
    }

    // SAFETY: a verified payload with a string `sub`, the shape @supabase/server returns as JWTClaims.
    const claims = payload as JWTClaims;

    return { ok: true, claims, user: userOf(claims) };
  } catch (error) {
    const code = joseCode(error);

    if (code !== undefined && KEY_SET_FAILURES.has(code)) {
      return {
        ok: false,
        code: "JWKS_FETCH_FAILED",
        message: `The key set could not be used to verify the access token: ${
          error instanceof Error ? error.message : String(error)
        }`,
      };
    }

    return invalid(joseReason(error));
  }
}
