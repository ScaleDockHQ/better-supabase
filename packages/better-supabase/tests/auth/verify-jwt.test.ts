import { afterEach, describe, expect, it, vi } from "vitest";

import {
  NBF_SKEW_SECONDS,
  verifiesLocally,
  verifyUserJwt,
} from "../../src/auth/verify-jwt.ts";
import { toBase64Url } from "../../src/core/base64.ts";
import { clearVerifyKeys } from "../../src/core/jws.ts";
import { createTestSigner, signTestJwt } from "../../src/testing/jwt.ts";

const USER = "11111111-1111-4111-8111-111111111111";
const ISSUER = "https://abcdefghijklmnopqrst.supabase.co/auth/v1";
const signer = await createTestSigner();
const other = await createTestSigner();
const now = (): number => Math.floor(Date.now() / 1000);

const verify = (token: string, options: { issuer?: string | string[] } = {}) =>
  verifyUserJwt(token, signer.jwks, {
    audience: "authenticated",
    now: now(),
    ...options,
  });

afterEach(() => {
  vi.restoreAllMocks();
  clearVerifyKeys();
});

describe("verifiesLocally", () => {
  it("takes an asymmetric token with a kid", async () => {
    expect(verifiesLocally(await signer.sign({ sub: USER }))).toBe(true);
  });

  it("leaves HS256 and tokens without a kid to @supabase/server", async () => {
    expect(verifiesLocally(await signTestJwt("secret", { sub: USER }))).toBe(
      false,
    );

    const header = toBase64Url(JSON.stringify({ alg: "ES384", kid: "k" }));

    expect(verifiesLocally(`${header}.e30.sig`)).toBe(false);
    expect(verifiesLocally("not a token")).toBe(false);
  });
});

describe("verifyUserJwt", () => {
  it("returns the claims and the user claims @supabase/server would", async () => {
    const token = await signer.sign({
      sub: USER,
      email: "a@example.com",
      app_metadata: { provider: "email" },
    });

    expect(await verify(token)).toMatchObject({
      ok: true,
      claims: { sub: USER, aud: "authenticated" },
      user: {
        id: USER,
        role: "authenticated",
        email: "a@example.com",
        appMetadata: { provider: "email" },
      },
    });
  });

  it("imports a key once for many verifications", async () => {
    const importKey = vi.spyOn(crypto.subtle, "importKey");

    for (let index = 0; index < 5; index += 1) {
      expect((await verify(await signer.sign({ sub: USER }))).ok).toBe(true);
    }

    expect(
      importKey.mock.calls.filter(([, , , , usages]) =>
        [...usages].includes("verify"),
      ),
    ).toHaveLength(1);
  });

  it("rejects an expired token", async () => {
    expect(
      await verify(await signer.sign({ sub: USER, expiresIn: -1 })),
    ).toEqual({ ok: false, reason: "the token has expired" });
  });

  it("allows nbf up to 60 seconds ahead, and rejects it beyond", async () => {
    const soon = await signer.sign({ sub: USER, nbf: now() + 30 });

    const later = await signer.sign({
      sub: USER,
      nbf: now() + NBF_SKEW_SECONDS + 30,
    });

    expect((await verify(soon)).ok).toBe(true);
    expect(await verify(later)).toEqual({
      ok: false,
      reason: 'its "nbf" claim is in the future',
    });
  });

  it("checks aud, including an aud list", async () => {
    expect(
      (
        await verify(
          await signer.sign({ sub: USER, aud: ["x", "authenticated"] }),
        )
      ).ok,
    ).toBe(true);
    expect(
      await verify(await signer.sign({ sub: USER, aud: "other" })),
    ).toEqual({
      ok: false,
      reason: 'its "aud" claim does not match the configured audience',
    });
  });

  it("checks iss only when one is configured", async () => {
    const token = await signer.sign({ sub: USER, iss: ISSUER });
    const foreign = await signer.sign({ sub: USER, iss: "https://elsewhere" });

    expect((await verify(foreign)).ok).toBe(true);
    expect((await verify(token, { issuer: [ISSUER] })).ok).toBe(true);
    expect(await verify(foreign, { issuer: ISSUER })).toEqual({
      ok: false,
      reason: 'its "iss" claim does not match the configured issuer',
    });
  });

  it("rejects a token without sub", async () => {
    // SAFETY: the claims type requires sub; this token is malformed on purpose.
    const token = await signer.sign({ role: "anon" } as never);

    expect(await verify(token)).toEqual({
      ok: false,
      reason: 'it has no "sub" claim, so it identifies no user',
    });
  });

  it("rejects an unknown kid and a signature by another key", async () => {
    expect(await verify(await other.sign({ sub: USER }))).toEqual({
      ok: false,
      reason: 'no key in the JWKS matches the token\'s "kid"',
    });

    const [header, , signature] = (await signer.sign({ sub: USER })).split(".");

    const body = toBase64Url(
      JSON.stringify({ sub: USER, aud: "authenticated" }),
    );

    expect(await verify(`${header}.${body}.${signature}`)).toEqual({
      ok: false,
      reason: "the signature did not verify against the configured JWKS",
    });
  });
});
