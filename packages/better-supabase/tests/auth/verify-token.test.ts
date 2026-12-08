import type { JWK } from "jose";

import { verifyCredentials } from "@supabase/server/core";
import { exportJWK, exportSPKI, generateKeyPair, SignJWT } from "jose";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import type { ResolveAuthOptions } from "../../src/auth/resolve.ts";
import type {
  TokenJwks,
  TokenVerifyOptions,
} from "../../src/auth/verify-token.ts";

import { clearKeyCaches, resolveAuth } from "../../src/auth/resolve.ts";
import {
  clearTokenKeys,
  verifyAccessToken,
} from "../../src/auth/verify-token.ts";
import { toBase64Url } from "../../src/core/base64.ts";

const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";
const ISSUER = `${PROJECT_URL}/auth/v1`;
const USER = "11111111-1111-4111-8111-111111111111";

const now = (): number => Math.floor(Date.now() / 1000);

/** A compact JWS from raw parts, for headers no signer would write. */
function raw(header: object, payload: object, signature = "c2ln"): string {
  return `${toBase64Url(JSON.stringify(header))}.${toBase64Url(JSON.stringify(payload))}.${signature}`;
}

async function pair(
  alg: "ES256" | "RS256" | "EdDSA",
  kid: string,
): Promise<{
  readonly kid: string;
  readonly alg: string;
  readonly privateKey: CryptoKey;
  readonly publicKey: CryptoKey;
  readonly jwk: JWK;
}> {
  const keys = await generateKeyPair(alg, { extractable: true });
  const jwk = { ...(await exportJWK(keys.publicKey)), kid, alg, use: "sig" };

  return { kid, alg, ...keys, jwk };
}

const es = await pair("ES256", "es-1");
const es2 = await pair("ES256", "es-2");
const rs = await pair("RS256", "rs-1");
const ed = await pair("EdDSA", "ed-1");
const hsSecret = crypto.getRandomValues(new Uint8Array(32));

const hsJwk: JWK = {
  kty: "oct",
  k: toBase64Url(hsSecret),
  kid: "hs-1",
  alg: "HS256",
};

const hsNoAlg: JWK = { kty: "oct", k: toBase64Url(hsSecret), kid: "hs-2" };

const baseClaims = {
  sub: USER,
  aud: "authenticated",
  role: "authenticated",
  iss: ISSUER,
  email: "a@example.com",
  app_metadata: { provider: "email", tenant: "t1" },
  user_metadata: { name: "A" },
};

interface Signable {
  readonly kid: string;
  readonly alg: string;
  readonly privateKey: CryptoKey | Uint8Array;
}

async function sign(
  key: Signable,
  claims: Record<string, unknown> = {},
  header: Record<string, unknown> = {},
): Promise<string> {
  return new SignJWT({
    iat: now(),
    exp: now() + 3600,
    ...baseClaims,
    ...claims,
  })
    .setProtectedHeader({ alg: key.alg, kid: key.kid, typ: "JWT", ...header })
    .sign(key.privateKey);
}

const hs = { kid: "hs-1", alg: "HS256", privateKey: hsSecret };

function tamper(token: string, part: 1 | 2): string {
  const parts = token.split(".");
  const segment = parts[part]!;
  const flipped = segment.at(-2) === "A" ? "B" : "A";
  parts[part] = `${segment.slice(0, -2)}${flipped}${segment.at(-1)}`;

  return parts.join(".");
}

const fullSet: TokenJwks = {
  keys: [es.jwk, es2.jwk, rs.jwk, ed.jwk, hsJwk, hsNoAlg],
};

const defaults: TokenVerifyOptions = { audience: "authenticated" };

interface Case {
  readonly name: string;
  readonly token: string;
  readonly jwks?: TokenJwks;
  readonly options?: TokenVerifyOptions;
}

const rsaPem = await exportSPKI(rs.publicKey);
const ecPublicJson = JSON.stringify(es.jwk);

const corpus: readonly Case[] = [
  { name: "valid ES256", token: await sign(es) },
  { name: "valid RS256", token: await sign(rs) },
  { name: "valid EdDSA", token: await sign(ed) },
  { name: "valid HS256 from an alg HS256 key", token: await sign(hs) },
  { name: "HS256 key without alg", token: await sign({ ...hs, kid: "hs-2" }) },
  { name: "expired", token: await sign(es, { exp: now() - 10 }) },
  { name: "expired one second ago", token: await sign(es, { exp: now() - 1 }) },
  { name: "not yet valid", token: await sign(es, { nbf: now() + 120 }) },
  { name: "iat in the future", token: await sign(es, { iat: now() + 3600 }) },
  {
    name: "wrong issuer",
    token: await sign(es, { iss: "https://other.supabase.co/auth/v1" }),
    options: { ...defaults, issuer: ISSUER },
  },
  {
    name: "right issuer from a list",
    token: await sign(es),
    options: { ...defaults, issuer: ["https://x.test", ISSUER] },
  },
  {
    name: "no issuer claim with an issuer set",
    token: await sign(es, { iss: undefined }),
    options: { ...defaults, issuer: ISSUER },
  },
  { name: "wrong audience", token: await sign(es, { aud: "anon" }) },
  {
    name: "audience list",
    token: await sign(es, { aud: ["x", "authenticated"] }),
  },
  { name: "no audience claim", token: await sign(es, { aud: undefined }) },
  {
    name: "audience from a list option",
    token: await sign(es, { aud: "api" }),
    options: { audience: ["api", "authenticated"] },
  },
  {
    name: "empty audience option",
    token: await sign(es),
    options: { audience: [] },
  },
  {
    name: "empty issuer option",
    token: await sign(es),
    options: { ...defaults, issuer: "" },
  },
  { name: "unknown kid", token: await sign({ ...es, kid: "nope" }) },
  {
    name: "rotated key in the set",
    token: await sign(es2),
    jwks: { keys: [es.jwk, es2.jwk] },
  },
  {
    name: "revoked key no longer in the set",
    token: await sign(es),
    jwks: { keys: [es2.jwk] },
  },
  { name: "tampered signature", token: tamper(await sign(es), 2) },
  { name: "tampered payload", token: tamper(await sign(es), 1) },
  {
    name: "signed by another key with the same kid",
    token: await sign({ ...es2, kid: es.kid }),
  },
  {
    name: "alg none",
    token: raw(
      { alg: "none", kid: es.kid },
      { ...baseClaims, exp: now() + 60 },
      "",
    ),
  },
  {
    name: "alg none without a kid",
    token: raw({ alg: "none" }, { ...baseClaims, exp: now() + 60 }, ""),
  },
  {
    name: "HS256 with the EC public key as secret",
    token: await sign({
      kid: es.kid,
      alg: "HS256",
      privateKey: new TextEncoder().encode(ecPublicJson),
    }),
  },
  {
    name: "HS256 with the RSA public key as secret",
    token: await sign({
      kid: rs.kid,
      alg: "HS256",
      privateKey: new TextEncoder().encode(rsaPem),
    }),
  },
  {
    name: "ES256 header naming the RSA key",
    token: await sign({ ...es, kid: rs.kid }),
  },
  {
    name: "RS384 header on an RS256 key",
    token: raw(
      { alg: "RS384", kid: rs.kid },
      { ...baseClaims, exp: now() + 60 },
    ),
  },
  {
    name: "oversized",
    token: await sign(es, { padding: "x".repeat(256 * 1024) }),
  },
  { name: "no kid", token: await sign(es, {}, { kid: undefined }) },
  { name: "no sub", token: await sign(es, { sub: undefined }) },
  { name: "numeric sub", token: await sign(es, { sub: 42 }) },
  { name: "string exp", token: await sign(es, { exp: "soon" }) },
  { name: "string nbf", token: await sign(es, { nbf: "later" }) },
  {
    name: "unknown crit header",
    token: await sign(es, {}, { crit: ["x-bsb"], "x-bsb": 1 }).catch(() =>
      raw({ alg: "ES256", kid: es.kid, crit: ["x-bsb"] }, baseClaims),
    ),
  },
  {
    name: "b64 false header",
    token: raw(
      { alg: "ES256", kid: es.kid, b64: false, crit: ["b64"] },
      baseClaims,
    ),
  },
  { name: "two segments", token: "eyJhbGciOiJFUzI1NiJ9.eyJzdWIiOiJ4In0" },
  { name: "not a token", token: "abc" },
  {
    name: "header not JSON",
    token: `${toBase64Url("{nope")}.${toBase64Url("{}")}.c2ln`,
  },
  {
    name: "payload not JSON",
    token: `${toBase64Url(JSON.stringify({ alg: "ES256", kid: es.kid }))}.${toBase64Url("nope")}.c2ln`,
  },
  { name: "payload an array", token: raw({ alg: "ES256", kid: es.kid }, []) },
  {
    name: "duplicate kid in the set",
    token: await sign(es),
    jwks: { keys: [es.jwk, { ...es2.jwk, kid: es.kid }] },
  },
  {
    name: "malformed key set",
    token: await sign(es),
    jwks: { keys: "nope" as unknown as [] },
  },
  {
    name: "key set with a bad key",
    token: await sign(es),
    jwks: {
      keys: [
        {
          kty: "EC",
          kid: es.kid,
          alg: "ES256",
          crv: "P-256",
          x: "AA",
          y: "AA",
        },
      ],
    },
  },
  { name: "empty key set", token: await sign(es), jwks: { keys: [] } },
];

type Outcome =
  | { ok: true; claims: unknown; user: unknown }
  | { ok: false; code: string; kind: string };

/** The path `resolveAuth` took before ADR 1313, mapped the way it mapped it. */
async function before(item: Case): Promise<Outcome> {
  const options = item.options ?? defaults;

  const { data, error } = await verifyCredentials(
    { token: item.token, apikey: null },
    {
      auth: ["user"],
      env: {
        url: PROJECT_URL,
        publishableKeys: { default: "sb_publishable_test" },
        secretKeys: {},
        // SAFETY: the corpus key sets, some malformed on purpose.
        jwks: (item.jwks ?? fullSet) as { keys: JsonWebKey[] },
      },
      // SAFETY: the corpus passes empty lists on purpose.
      audience: options.audience as string | string[],
      ...(options.issuer === undefined
        ? {}
        : { issuer: options.issuer as string | string[] }),
    },
  );

  if (error) {
    const kind =
      error.code === "JWKS_FETCH_FAILED"
        ? "network"
        : error.status >= 500
          ? "unexpected"
          : "unauthorized";

    return { ok: false, code: error.code, kind };
  }

  return { ok: true, claims: data.jwtClaims, user: data.userClaims };
}

async function after(item: Case): Promise<Outcome> {
  const verified = await verifyAccessToken(
    item.token,
    item.jwks ?? fullSet,
    item.options ?? defaults,
  );

  return verified.ok
    ? { ok: true, claims: verified.claims, user: verified.user }
    : {
        ok: false,
        code: verified.code,
        kind:
          verified.code === "JWKS_FETCH_FAILED" ? "network" : "unauthorized",
      };
}

beforeEach(() => {
  clearKeyCaches();
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe("verifyAccessToken against verifyCredentials", () => {
  it.each(corpus.map((item) => [item.name, item] as const))(
    "%s",
    async (_name, item) => {
      const expected = await before(item);

      // Twice: once with an empty key cache, once with the keys kept.
      expect(await after(item)).toStrictEqual(expected);
      expect(await after(item)).toStrictEqual(expected);
    },
  );

  it("covers accepted and rejected tokens", async () => {
    const outcomes = await Promise.all(corpus.map(before));

    expect(outcomes.filter((outcome) => outcome.ok).length).toBeGreaterThan(5);
    expect(
      new Set(
        outcomes.flatMap((outcome) => (outcome.ok ? [] : [outcome.code])),
      ),
    ).toStrictEqual(new Set(["INVALID_JWT", "JWKS_FETCH_FAILED"]));
  });
});

describe("the key cache", () => {
  it("imports a key once per key set", async () => {
    const importKey = vi.spyOn(crypto.subtle, "importKey");
    const jwks = { keys: [es.jwk] };
    const token = await sign(es);

    expect((await verifyAccessToken(token, jwks, defaults)).ok).toBe(true);
    const first = importKey.mock.calls.length;
    expect(first).toBeGreaterThan(0);

    expect((await verifyAccessToken(token, jwks, defaults)).ok).toBe(true);
    expect(importKey).toHaveBeenCalledTimes(first);
  });

  it("builds the set again when its keys change in place or it is cleared", async () => {
    const jwks = { keys: [es.jwk] };
    const token = await sign(es);

    expect((await verifyAccessToken(token, jwks, defaults)).ok).toBe(true);
    jwks.keys.length = 0;
    expect(await verifyAccessToken(token, jwks, defaults)).toMatchObject({
      ok: false,
      code: "INVALID_JWT",
    });

    jwks.keys.push(es.jwk);
    expect((await verifyAccessToken(token, jwks, defaults)).ok).toBe(true);

    const importKey = vi.spyOn(crypto.subtle, "importKey");
    clearTokenKeys();
    expect((await verifyAccessToken(token, jwks, defaults)).ok).toBe(true);
    expect(importKey.mock.calls.length).toBeGreaterThan(0);
  });

  it("keeps an HS256 key per JWK", async () => {
    const importKey = vi.spyOn(crypto.subtle, "importKey");
    const token = await sign(hs);

    expect((await verifyAccessToken(token, fullSet, defaults)).ok).toBe(true);
    const first = importKey.mock.calls.length;
    expect((await verifyAccessToken(token, fullSet, defaults)).ok).toBe(true);
    expect(importKey).toHaveBeenCalledTimes(first);
  });
});

describe("rotation and revocation through a JWKS URL", () => {
  const env = { url: PROJECT_URL, publishableKey: "sb_publishable_test" };

  function served(initial: readonly JWK[]): {
    readonly fetch: ReturnType<typeof vi.fn<typeof globalThis.fetch>>;
    set(keys: readonly JWK[]): void;
  } {
    let keys = initial;

    const fetch = vi.fn<typeof globalThis.fetch>(async () =>
      Response.json({ keys }),
    );

    return {
      fetch,
      set: (next) => {
        keys = next;
      },
    };
  }

  function bearer(token: string): Request {
    return new Request("https://api.test/", {
      headers: { authorization: `Bearer ${token}` },
    });
  }

  it("accepts a rotated key after one refetch and skips unknown kids inside the cooldown", async () => {
    const issuer = served([es.jwk]);
    let clock = 1_000_000;

    const options: ResolveAuthOptions = {
      env: {
        ...env,
        jwksUrl: new URL(`${PROJECT_URL}/rotate/auth/v1/.well-known/jwks.json`),
      },
      fetch: issuer.fetch,
      now: () => clock,
    };

    expect((await resolveAuth(bearer(await sign(es)), options)).auth.kind).toBe(
      "user",
    );
    expect(issuer.fetch).toHaveBeenCalledOnce();

    // The issuer rotates more than 30 seconds (the refetch cooldown) after the
    // last fetch.
    issuer.set([es.jwk, es2.jwk]);
    clock += 31_000;
    const rotated = await sign(es2);

    expect((await resolveAuth(bearer(rotated), options)).auth.kind).toBe(
      "user",
    );
    expect(issuer.fetch).toHaveBeenCalledTimes(2);
    expect((await resolveAuth(bearer(rotated), options)).auth.kind).toBe(
      "user",
    );
    expect(issuer.fetch).toHaveBeenCalledTimes(2);

    // A forged kid inside the 30 second cooldown fails without a fetch.
    const forged = await sign({ ...es2, kid: "forged" });
    expect((await resolveAuth(bearer(forged), options)).auth).toMatchObject({
      kind: "invalid",
      error: { code: "INVALID_JWT" },
    });
    expect(issuer.fetch).toHaveBeenCalledTimes(2);
  });

  it("rejects a revoked key once the 600 second Supabase cache ends", async () => {
    const issuer = served([es.jwk]);
    let clock = 2_000_000;

    const options: ResolveAuthOptions = {
      env: {
        ...env,
        jwksUrl: new URL(`${PROJECT_URL}/revoke/auth/v1/.well-known/jwks.json`),
      },
      fetch: issuer.fetch,
      now: () => clock,
    };

    const token = await sign(es);

    expect((await resolveAuth(bearer(token), options)).auth.kind).toBe("user");
    issuer.set([es2.jwk]);

    clock += 299_000;
    expect((await resolveAuth(bearer(token), options)).auth.kind).toBe("user");
    expect(issuer.fetch).toHaveBeenCalledOnce();

    clock += 302_000;
    expect((await resolveAuth(bearer(token), options)).auth).toMatchObject({
      kind: "invalid",
      error: { code: "INVALID_JWT" },
    });
    expect(
      (await resolveAuth(bearer(await sign(es2)), options)).auth.kind,
    ).toBe("user");
  });

  it("shares a rotated set between instances through jwksStore", async () => {
    const issuer = served([es.jwk, es2.jwk]);
    const values = new Map<string, unknown>();

    const jwksStore = {
      get: vi.fn(async (key: string) => values.get(key)),
      set: vi.fn(async (key: string, value: unknown) => {
        values.set(key, value);
      }),
    };

    const options: ResolveAuthOptions = {
      env: {
        ...env,
        jwksUrl: new URL(`${PROJECT_URL}/store/auth/v1/.well-known/jwks.json`),
      },
      fetch: issuer.fetch,
      jwksStore,
    };

    expect(
      (await resolveAuth(bearer(await sign(es2)), options)).auth.kind,
    ).toBe("user");

    // Another instance: nothing in memory, the stored set answers.
    clearKeyCaches();
    expect(
      (await resolveAuth(bearer(await sign(es2)), options)).auth.kind,
    ).toBe("user");
    expect(issuer.fetch).toHaveBeenCalledOnce();
  });
});
