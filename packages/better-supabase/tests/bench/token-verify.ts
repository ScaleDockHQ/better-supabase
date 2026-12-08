// Token verification cost (ADR 1313): `verifyCredentials` from
// `@supabase/server/core` with an inline key set (the path before 1313) against
// `verifyAccessToken` (jose with the key set kept), per verification, and
// `resolveAuth` per request on a memo miss (a new token each call) and a memo
// hit (the same token). Runs on Node and Bun, no database.
//   node tests/bench/token-verify.ts [--iterations 5000] [--json]
//   bun tests/bench/token-verify.ts
import { verifyCredentials } from "@supabase/server/core";

import type {
  ResolveAuthOptions,
  VerifiedUser,
} from "../../src/auth/resolve.ts";

import { clearKeyCaches, resolveAuth } from "../../src/auth/resolve.ts";
import { sessionMemo } from "../../src/auth/snapshot.ts";
import { verifyAccessToken } from "../../src/auth/verify-token.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";

const at = process.argv.indexOf("--iterations");
const iterations = at === -1 ? 5000 : Number(process.argv[at + 1]);
const warmup = Math.min(1000, iterations);
const asJson = process.argv.includes("--json");

const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";
const USER = "11111111-1111-4111-8111-111111111111";
const signer = await createTestSigner();

const env = {
  url: PROJECT_URL,
  publishableKey: "sb_publishable_test",
  jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
};

/** Median microseconds of `iterations` calls, after `warmup` untimed ones. */
async function median(
  run: (index: number) => Promise<unknown>,
): Promise<number> {
  for (let index = 0; index < warmup; index += 1) {
    await run(index);
  }

  const samples: number[] = [];

  for (let index = 0; index < iterations; index += 1) {
    const start = performance.now();
    await run(warmup + index);
    samples.push((performance.now() - start) * 1000);
  }

  samples.sort((a, b) => a - b);

  return samples[Math.floor(samples.length / 2)] ?? 0;
}

const tokens = await Promise.all(
  Array.from({ length: warmup + iterations }, (_, index) =>
    signer.sign({ sub: USER, session_id: `s-${index}` }),
  ),
);

const token = tokens[0]!;

function bearer(value: string): Request {
  return new Request("https://api.test/", {
    headers: { authorization: `Bearer ${value}` },
  });
}

const upstreamEnv = {
  url: PROJECT_URL,
  publishableKeys: { default: env.publishableKey },
  secretKeys: {},
  jwks: signer.jwks,
};

/** Holds every token, so each miss is a miss and nothing is evicted. */
const missMemo = sessionMemo<VerifiedUser>((user) => user.expiresAt, {
  max: 2 * (warmup + iterations),
});

const hitMemo = sessionMemo<VerifiedUser>((user) => user.expiresAt);

clearKeyCaches();

const results = {
  runtime:
    (globalThis as { Bun?: unknown }).Bun === undefined
      ? `node ${process.versions.node}`
      : `bun ${(globalThis as unknown as { Bun: { version: string } }).Bun.version}`,
  iterations,
  verifyCredentialsUs: await median(() =>
    verifyCredentials(
      { token, apikey: null },
      { auth: ["user"], env: upstreamEnv, audience: "authenticated" },
    ),
  ),
  verifyAccessTokenUs: await median(() =>
    verifyAccessToken(token, signer.jwks, { audience: "authenticated" }),
  ),
  requestMissUs: await median((index) => {
    const options: ResolveAuthOptions = {
      env,
      jwks: signer.jwks,
      memo: missMemo,
    };

    return resolveAuth(bearer(tokens[index]!), options);
  }),
  requestHitUs: await median(() =>
    resolveAuth(bearer(token), { env, jwks: signer.jwks, memo: hitMemo }),
  ),
};

if (asJson) {
  console.log(JSON.stringify(results));
} else {
  for (const [key, value] of Object.entries(results)) {
    console.log(
      `${key.padEnd(22)} ${typeof value === "number" ? value.toFixed(1) : value}`,
    );
  }
}
