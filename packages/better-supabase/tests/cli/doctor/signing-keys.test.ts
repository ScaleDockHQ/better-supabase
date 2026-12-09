import { describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";
import type { SigningKeysCheck } from "../../../src/cli/doctor/signing-keys.ts";

import {
  getSigningKeysCheck,
  servesAsymmetricKey,
  SIGNING_KEY_RULES,
} from "../../../src/cli/doctor/signing-keys.ts";
import { supabaseConfigFromText } from "../../../src/cli/supabase-config.ts";

const ES256 = { kty: "EC", crv: "P-256", kid: "a", x: "x", y: "y" };

/** A fetch that answers each URL from `sets`, and records the URLs asked. */
function jwksFetch(sets: Readonly<Record<string, unknown>>): {
  readonly fetch: typeof fetch;
  readonly asked: string[];
} {
  const asked: string[] = [];

  const fake = (input: RequestInfo | URL): Promise<Response> => {
    const url = input instanceof Request ? input.url : String(input);
    asked.push(url);
    const body = sets[url];

    return Promise.resolve(
      body === undefined
        ? new Response("missing", { status: 404 })
        : Response.json(body),
    );
  };

  return { fetch: fake, asked };
}

const run = (
  signingKeys: SigningKeysCheck | undefined,
  configToml?: string,
) => {
  const rule = SIGNING_KEY_RULES.find((found) => found.code === "BS431")!;

  // SAFETY: BS431 reads only signingKeys and configToml from the context.
  return rule.check({
    ...(signingKeys ? { signingKeys } : {}),
    configToml:
      configToml === undefined ? undefined : supabaseConfigFromText(configToml),
  } as unknown as DoctorContext);
};

describe("servesAsymmetricKey", () => {
  it("accepts EC, RSA and OKP keys only", () => {
    expect(servesAsymmetricKey({ keys: [ES256] })).toBe(true);
    expect(servesAsymmetricKey({ keys: [{ kty: "RSA" }] })).toBe(true);
    expect(servesAsymmetricKey({ keys: [{ kty: "OKP" }] })).toBe(true);
    expect(servesAsymmetricKey({ keys: [] })).toBe(false);
    expect(servesAsymmetricKey({ keys: [{ kty: "oct" }] })).toBe(false);
    expect(servesAsymmetricKey({ error: "nope" })).toBeUndefined();
    expect(servesAsymmetricKey(null)).toBeUndefined();
  });
});

describe("getSigningKeysCheck", () => {
  it("fetches each hosted key set once and skips local URLs", async () => {
    const { fetch, asked } = jwksFetch({
      "https://abc.supabase.co/auth/v1/.well-known/jwks.json": { keys: [] },
      "https://keys.example.com/jwks.json": { keys: [ES256] },
    });

    const facts = await getSigningKeysCheck(
      [
        {
          path: ".env.local",
          text: [
            "SUPABASE_URL=https://abc.supabase.co",
            "NEXT_PUBLIC_SUPABASE_URL=https://abc.supabase.co/",
            "SUPABASE_JWKS_URL=https://keys.example.com/jwks.json",
          ].join("\n"),
        },
        {
          path: ".env.development.local",
          text: [
            "SUPABASE_URL=http://127.0.0.1:54321",
            "VITE_SUPABASE_URL=https://app.localhost",
            "SUPABASE_URL_OTHER=https://other.supabase.co",
          ].join("\n"),
        },
      ],
      { fetch },
    );

    expect(asked.toSorted()).toEqual([
      "https://abc.supabase.co/auth/v1/.well-known/jwks.json",
      "https://keys.example.com/jwks.json",
    ]);
    expect(facts).toEqual([
      {
        file: ".env.local",
        line: 1,
        variable: "SUPABASE_URL",
        jwksUrl: "https://abc.supabase.co/auth/v1/.well-known/jwks.json",
        asymmetric: false,
      },
      {
        file: ".env.local",
        line: 3,
        variable: "SUPABASE_JWKS_URL",
        jwksUrl: "https://keys.example.com/jwks.json",
        asymmetric: true,
      },
    ]);
  });

  it("marks a key set that did not answer in time", async () => {
    const file = { path: ".env", text: "SUPABASE_URL=https://abc.supabase.co" };

    const slow: typeof fetch = () =>
      Promise.reject(new DOMException("took too long", "TimeoutError"));

    const facts = await getSigningKeysCheck([file], { fetch: slow });

    expect(facts).toEqual([expect.objectContaining({ unread: "timeout" })]);
  });

  it("marks a key set that can't be read", async () => {
    const failing: typeof fetch = () => Promise.reject(new Error("offline"));
    const file = { path: ".env", text: "SUPABASE_URL=https://abc.supabase.co" };

    const unread = {
      file: ".env",
      line: 1,
      variable: "SUPABASE_URL",
      jwksUrl: "https://abc.supabase.co/auth/v1/.well-known/jwks.json",
      unread: "unreachable",
    };

    expect(await getSigningKeysCheck([file], { fetch: failing })).toEqual([
      unread,
    ]);

    const { fetch } = jwksFetch({});

    expect(await getSigningKeysCheck([file], { fetch })).toEqual([unread]);
  });
});

describe("BS431", () => {
  const hs256: SigningKeysCheck = [
    {
      file: ".vercel/.env.production.local",
      line: 4,
      variable: "SUPABASE_URL",
      jwksUrl: "https://abc.supabase.co/auth/v1/.well-known/jwks.json",
      asymmetric: false,
    },
  ];

  it("warns when a hosted project serves no asymmetric key", async () => {
    expect(await run(hs256)).toEqual([
      {
        message: expect.stringContaining(
          "abc.supabase.co serves no asymmetric signing key",
        ),
        target: ".vercel/.env.production.local:SUPABASE_URL",
        location: { file: ".vercel/.env.production.local", line: 4 },
      },
    ]);
  });

  it("says it skipped a project whose key set it could not read", async () => {
    const [fact] = hs256;
    const { asymmetric: _, ...unread } = fact!;

    expect(await run([{ ...unread, unread: "timeout" }])).toEqual([
      {
        message: expect.stringContaining(
          "BS431 skipped abc.supabase.co: its key set did not answer within 5 s",
        ),
        target: ".vercel/.env.production.local:SUPABASE_URL",
        location: { file: ".vercel/.env.production.local", line: 4 },
        incomplete: { check: "BS431", reason: "timeout" },
      },
    ]);
  });

  it("passes with asymmetric keys, without facts and on Supabase Lite", async () => {
    expect(await run([{ ...hs256[0]!, asymmetric: true }])).toEqual([]);
    expect(await run(undefined)).toEqual([]);
    expect(await run(hs256, '[db]\ndriver = "pglite"\n')).toEqual([]);
    expect(await run(hs256, "[auth]\njwt_expiry = 3600\n")).toHaveLength(1);
  });
});
