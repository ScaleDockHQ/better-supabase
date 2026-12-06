import type { Rule, TextFile } from "./rules.ts";

import { tomlGet } from "../supabase-config.ts";
import { envEntries, PUBLIC_PREFIXES } from "./env.ts";

/** One hosted project's key set, as an env file names it (BS431). */
export interface SigningKeysFact {
  readonly file: string;
  readonly line: number;
  readonly variable: string;
  readonly jwksUrl: string;
  /** Whether the key set serves an EC, RSA or OKP key. */
  readonly asymmetric: boolean;
}

/**
 * The key sets of the hosted projects the env files name. A key set that could
 * not be read is left out.
 */
export type SigningKeysCheck = readonly SigningKeysFact[];

const URL_VARIABLE = new RegExp(
  `^(?:${PUBLIC_PREFIXES.join("|")})?SUPABASE_URL$`,
);

const JWKS_PATH = "auth/v1/.well-known/jwks.json";
const JWKS_TIMEOUT_MS = 5000;
const ASYMMETRIC_KTY = new Set(["EC", "RSA", "OKP"]);

/** Whether `host` is this machine, where BS403 checks the local stack instead. */
function isLocalHost(host: string): boolean {
  const name = host.replaceAll(/^\[|\]$/g, "").toLowerCase();

  return (
    name === "localhost" ||
    name.endsWith(".localhost") ||
    name === "::1" ||
    name === "0.0.0.0" ||
    name.startsWith("127.") ||
    name === "host.docker.internal"
  );
}

/** The key set URL a variable names, `undefined` for a local or bad value. */
function jwksUrlOf(variable: string, value: string): string | undefined {
  let url: URL;

  try {
    url = new URL(value);
  } catch {
    return undefined;
  }

  if (url.protocol !== "https:" || isLocalHost(url.hostname)) {
    return undefined;
  }

  if (variable === "SUPABASE_JWKS_URL") {
    return url.href;
  }

  return new URL(JWKS_PATH, url.href.endsWith("/") ? url.href : `${url.href}/`)
    .href;
}

/**
 * Whether a JWKS document serves an asymmetric key; `undefined` when it is not
 * a key set.
 */
export function servesAsymmetricKey(document: unknown): boolean | undefined {
  if (
    typeof document !== "object" ||
    document === null ||
    !("keys" in document) ||
    !Array.isArray(document.keys)
  ) {
    return undefined;
  }

  return document.keys.some(
    (key: unknown) =>
      typeof key === "object" &&
      key !== null &&
      "kty" in key &&
      typeof key.kty === "string" &&
      ASYMMETRIC_KTY.has(key.kty),
  );
}

async function fetchAsymmetric(
  url: string,
  fetcher: typeof fetch,
  signal?: AbortSignal,
): Promise<boolean | undefined> {
  try {
    const response = await fetcher(url, {
      headers: { accept: "application/jwk-set+json, application/json" },
      signal: AbortSignal.any([
        AbortSignal.timeout(JWKS_TIMEOUT_MS),
        ...(signal ? [signal] : []),
      ]),
    });

    return response.ok ? servesAsymmetricKey(await response.json()) : undefined;
  } catch {
    return undefined;
  }
}

/**
 * Reads the key set of every hosted project an env file names in `SUPABASE_URL`
 * (plain or with a browser prefix) or `SUPABASE_JWKS_URL`. Each key set is
 * fetched once; local URLs are skipped.
 */
export async function getSigningKeysCheck(
  files: readonly TextFile[],
  options: {
    readonly fetch?: typeof fetch;
    readonly signal?: AbortSignal;
  } = {},
): Promise<SigningKeysCheck> {
  const named = new Map<string, Omit<SigningKeysFact, "asymmetric">>();

  for (const file of files) {
    for (const entry of envEntries(file)) {
      if (entry.key !== "SUPABASE_JWKS_URL" && !URL_VARIABLE.test(entry.key)) {
        continue;
      }

      const jwksUrl = jwksUrlOf(entry.key, entry.value);

      if (jwksUrl !== undefined && !named.has(jwksUrl)) {
        named.set(jwksUrl, {
          file: file.path,
          line: entry.line,
          variable: entry.key,
          jwksUrl,
        });
      }
    }
  }

  const fetcher = options.fetch ?? fetch;

  const facts = await Promise.all(
    [...named.values()].map(async (fact) => {
      const asymmetric = await fetchAsymmetric(
        fact.jwksUrl,
        fetcher,
        options.signal,
      );

      return asymmetric === undefined ? [] : [{ ...fact, asymmetric }];
    }),
  );

  return facts.flat();
}

/** The hosted project's signing keys (BS431). */
export const SIGNING_KEY_RULES: readonly Rule[] = [
  {
    code: "BS431",
    severity: "warning",
    title: "Project signs access tokens with HS256",
    description:
      "The project's JWKS serves no asymmetric key, so Auth still signs access tokens with the legacy HS256 secret. better-supabase can't verify them locally, and supabase-js `getClaims()` falls back to a network `getUser()` call on every request. Create an ES256 or RS256 key in the dashboard under Project Settings, JWT Keys, and rotate to it. Supabase Lite signs with HS256 by design and is skipped.",
    check: (context) => {
      if (
        !context.signingKeys ||
        (context.configToml &&
          tomlGet(context.configToml.document, ["db", "driver"]) !== undefined)
      ) {
        return [];
      }

      return context.signingKeys
        .filter((fact) => !fact.asymmetric)
        .map((fact) => ({
          message: `${new URL(fact.jwksUrl).host} serves no asymmetric signing key, so access tokens are signed with HS256. better-supabase can't verify them against the JWKS, and supabase-js getClaims() calls Auth's /user endpoint for each one. Create an ES256 or RS256 key under Project Settings, JWT Keys, then rotate to it.`,
          target: `${fact.file}:${fact.variable}`,
          location: { file: fact.file, line: fact.line },
        }));
    },
  },
];
