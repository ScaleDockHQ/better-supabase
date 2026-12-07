// Verification of a user access token against an inline key set, each call a
// token the process has not seen: `@supabase/server`'s `verifyCredentials`
// (a jose key set per call, so one key import per call, supabase/server#199),
// the local verifier `resolveAuth` uses (one import per key), and the floor of
// a bare `crypto.subtle.verify` with a pre-imported key.
//   node tests/bench/verify-jwt.ts [--json]
import { verifyCredentials } from "@supabase/server/core";

import { verifyUserJwt } from "../../src/auth/verify-jwt.ts";
import { fromBase64 } from "../../src/core/base64.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";

const RUNS = 2000;
const WARM = 300;
const asJson = process.argv.includes("--json");

const signer = await createTestSigner();

const tokens = await Promise.all(
  Array.from({ length: RUNS + WARM }, async () =>
    signer.sign({
      sub: "11111111-1111-4111-8111-111111111111",
      session_id: crypto.randomUUID(),
    }),
  ),
);

const env = {
  url: "https://abcdefghijklmnopqrst.supabase.co",
  publishableKeys: { default: "sb_publishable_test" },
  secretKeys: {},
  jwks: signer.jwks,
};

const [published] = signer.jwks.keys;

const key = await crypto.subtle.importKey(
  "jwk",
  { kty: "EC", crv: "P-256", x: String(published?.x), y: String(published?.y) },
  { name: "ECDSA", namedCurve: "P-256" },
  false,
  ["verify"],
);

const encoder = new TextEncoder();

async function measure(
  verify: (token: string) => Promise<unknown>,
): Promise<number> {
  for (let index = 0; index < WARM; index += 1) {
    await verify(tokens[index]!);
  }

  const started = performance.now();

  for (let index = WARM; index < WARM + RUNS; index += 1) {
    await verify(tokens[index]!);
  }

  return ((performance.now() - started) / RUNS) * 1000;
}

const rows = {
  "@supabase/server verifyCredentials": await measure((token) =>
    verifyCredentials(
      { token, apikey: null },
      { auth: ["user"], env, audience: "authenticated" },
    ),
  ),
  "local verifyUserJwt": await measure((token) =>
    verifyUserJwt(token, signer.jwks, {
      audience: "authenticated",
      now: Math.floor(Date.now() / 1000),
    }),
  ),
  "crypto.subtle.verify floor": await measure(async (token) => {
    const [header, payload, signature] = token.split(".");

    return crypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      key,
      fromBase64(signature ?? ""),
      encoder.encode(`${header ?? ""}.${payload ?? ""}`),
    );
  }),
};

const shown = Object.fromEntries(
  Object.entries(rows).map(([name, us]) => [name, { µs: us.toFixed(1) }]),
);

if (asJson) {
  console.log(JSON.stringify(shown, null, 2));
} else {
  console.table(shown);
}
