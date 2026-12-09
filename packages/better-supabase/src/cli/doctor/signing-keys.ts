import type { Rule, TextFile } from "./rules.ts";

import { tomlGet } from "../supabase-config.ts";
import { envEntries, PUBLIC_PREFIXES, timedOut } from "./env.ts";

/** One hosted project's key set, as an env file names it (BS431). */
export interface SigningKeysFact {
  readonly file: string;
  readonly line: number;
  readonly variable: string;
  readonly jwksUrl: string;
  /**
   * Whether the key set serves an EC, RSA or OKP key; unset when it could not
   * be read.
   */
  readonly asymmetric?: boolean;
  /**
   * Why the key set could not be read: the request took longer than 5 s, or it
   * failed or returned no key set.
   */
  readonly unread?: "timeout" | "unreachable";
}

/** The key sets of the hosted projects the env files name. */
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
): Promise<Pick<SigningKeysFact, "asymmetric" | "unread">> {
  const timeout = AbortSignal.timeout(JWKS_TIMEOUT_MS);

  try {
    const response = await fetcher(url, {
      headers: { accept: "application/jwk-set+json, application/json" },
      signal: AbortSignal.any([timeout, ...(signal ? [signal] : [])]),
    });

    const asymmetric = response.ok
      ? servesAsymmetricKey(await response.json())
      : undefined;

    return asymmetric === undefined
      ? { unread: "unreachable" }
      : { asymmetric };
  } catch (error) {
    return { unread: timedOut(error, timeout) ? "timeout" : "unreachable" };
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

  return Promise.all(
    [...named.values()].map(async (fact) => ({
      ...fact,
      ...(await fetchAsymmetric(fact.jwksUrl, fetcher, options.signal)),
    })),
  );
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

      return context.signingKeys.flatMap((fact) => {
        const host = new URL(fact.jwksUrl).host;
        const target = `${fact.file}:${fact.variable}`;
        const location = { file: fact.file, line: fact.line };

        if (fact.unread !== undefined) {
          return [
            {
              message: `BS431 skipped ${host}: its key set ${fact.unread === "timeout" ? `did not answer within ${String(JWKS_TIMEOUT_MS / 1000)} s` : "could not be read"}, so doctor does not know whether the project signs access tokens with HS256. Run doctor again when ${fact.jwksUrl} answers, or pass --ignore BS431 to skip the check.`,
              target,
              location,
              incomplete: { check: "BS431", reason: fact.unread },
            },
          ];
        }

        return fact.asymmetric === false
          ? [
              {
                message: `${host} serves no asymmetric signing key, so access tokens are signed with HS256. better-supabase can't verify them against the JWKS, and supabase-js getClaims() calls Auth's /user endpoint for each one. Create an ES256 or RS256 key under Project Settings, JWT Keys, then rotate to it.`,
                target,
                location,
              },
            ]
          : [];
      });
    },
  },
];
