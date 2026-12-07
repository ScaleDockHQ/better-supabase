/**
 * The proxy's per-request cost with a signed-in session cookie: decoding the
 * cookie, verifying a token the process has not seen (each request carries a
 * new one, so the verified-token memo misses), and a repeat of a known token.
 * "Small" is a one-chunk cookie (a 900-byte payload with the user object),
 * "large" a two-chunk one (2,300 bytes). Time is wall time per request, and
 * allocation the growth of `heapUsed` over a batch without a collection. Run
 * with `node --expose-gc tests/next/proxy.bench.ts [--json]`.
 */
import { NextRequest } from "next/server.js";

import { clearKeyCaches } from "../../src/auth/resolve.ts";
import { ssrSession } from "../../src/auth/session.ts";
import { createSupabase } from "../../src/core/define.ts";
import { createProxy } from "../../src/next/proxy/index.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";
import { schema } from "../fixtures/generated-camel.ts";
import { writeSession } from "../fixtures/session-cookies.ts";

const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";
const NAME = "sb-abcdefghijklmnopqrst-auth-token";
const USER = "11111111-1111-4111-8111-111111111111";
const RUNS = 1000;
const BATCH = 100;
const asJson = process.argv.includes("--json");

const signer = await createTestSigner();

/** A user object of about `bytes` of JSON, as auth-js stores it in the cookie. */
function userOf(bytes: number): Record<string, unknown> {
  return {
    id: USER,
    aud: "authenticated",
    role: "authenticated",
    email: "someone@example.com",
    app_metadata: { provider: "email", providers: ["email"] },
    user_metadata: { note: "x".repeat(Math.max(0, bytes - 260)) },
  };
}

/** `count` cookie headers, each with its own token. */
async function cookies(
  count: number,
  payloadBytes: number,
): Promise<readonly string[]> {
  const user = userOf(payloadBytes);
  const filler = "y".repeat(Math.max(0, payloadBytes - 700));
  const headers: string[] = [];

  for (let index = 0; index < count; index += 1) {
    const token = await signer.sign({
      sub: USER,
      session_id: crypto.randomUUID(),
      app_metadata: { filler },
    });

    headers.push(
      writeSession([], NAME, {
        access_token: token,
        refresh_token: `r-${String(index)}`,
        expires_at: Math.floor(Date.now() / 1000) + 3600,
        expires_in: 3600,
        token_type: "bearer",
        user,
      })
        .map((write) => `${write.name}=${encodeURIComponent(write.value)}`)
        .join("; "),
    );
  }

  return headers;
}

const proxy = createProxy(createSupabase(schema), {
  env: {
    url: PROJECT_URL,
    publishableKey: "sb_publishable_test",
    jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
  },
  auth: {
    jwks: signer.jwks,
    fetch: () => Promise.reject(new Error("no Auth call expected")),
  },
  prefetchJwks: false,
});

const page = (cookie: string): NextRequest =>
  new NextRequest("https://app.test/dashboard", {
    headers: { "sec-fetch-dest": "document", cookie },
  });

const gc = (globalThis as { gc?: () => void }).gc;

/** µs per call and bytes allocated per call, both medians over batches. */
async function measure(
  work: (index: number) => Promise<unknown>,
): Promise<{ readonly us: number; readonly bytes: number }> {
  for (let warm = 0; warm < 200; warm += 1) {
    await work(warm);
  }

  const times: number[] = [];
  const allocated: number[] = [];

  for (let start = 0; start < RUNS; start += BATCH) {
    gc?.();
    const heap = process.memoryUsage().heapUsed;
    const began = performance.now();

    for (let run = start; run < start + BATCH; run += 1) {
      await work(run);
    }

    times.push(((performance.now() - began) / BATCH) * 1000);
    const grown = process.memoryUsage().heapUsed - heap;

    if (grown > 0) {
      allocated.push(grown / BATCH);
    }
  }

  const median = (values: number[]): number => {
    const sorted = values.toSorted((a, b) => a - b);

    return sorted[Math.floor(sorted.length / 2)] ?? Number.NaN;
  };

  return { us: median(times), bytes: median(allocated) };
}

const rows: Record<string, { µs: string; KB: string }> = {};

for (const [label, bytes] of [
  ["small", 900],
  ["large", 2300],
] as const) {
  const headers = await cookies(RUNS + 200, bytes);

  const lists = headers.map((header) =>
    header
      .split("; ")
      .map((pair) => ({
        name: pair.slice(0, pair.indexOf("=")),
        value: decodeURIComponent(pair.slice(pair.indexOf("=") + 1)),
      })),
  );

  const decode = await measure((index) => ssrSession(lists[index]!, NAME));

  clearKeyCaches();

  const fresh = await measure((index) => proxy(page(headers[index]!)));
  const repeat = await measure(() => proxy(page(headers[0]!)));

  const length = headers[0]!.length;

  for (const [step, result] of [
    [`${label} (${String(length)} chars): decode cookie`, decode],
    [`${label}: proxy, new token`, fresh],
    [`${label}: proxy, same token`, repeat],
  ] as const) {
    rows[step] = {
      µs: result.us.toFixed(1),
      KB: (result.bytes / 1024).toFixed(1),
    };
  }
}

if (asJson) {
  console.log(JSON.stringify(rows, null, 2));
} else {
  console.table(rows);
}
