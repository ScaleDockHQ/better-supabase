import type { Jwk } from "../../core/jws.ts";
import type { BoundedTtlCache } from "../../core/ttl-cache.ts";
import type { AllowUrl } from "../webhooks/url-policy.ts";

import { bytesCapped } from "../../core/block-helpers.ts";
import { isRecord } from "../../core/guards.ts";
import { jwkAlgorithm, jwkThumbprint, publicJwk } from "../../core/jws.ts";
import { temporal } from "../../core/temporal-required.ts";
import { boundedTtlCache } from "../../core/ttl-cache.ts";
import { createSafeFetch } from "../webhooks/safe-fetch.ts";

/** The well-known path and media type of a Web Bot Auth key directory. */
export const KEY_DIRECTORY_PATH =
  "/.well-known/http-message-signatures-directory";

export const KEY_DIRECTORY_CONTENT_TYPE =
  "application/http-message-signatures-directory+json";

/** A `Signature-Agent` member: a claim until its URL has been read. */
export interface SignatureAgent {
  readonly url: string;
  /** How the URL leads to keys; `directory` when the request names no type. */
  readonly type: string;
}

/** A key that the agent's own URL published. */
export interface ResolvedAgentKey {
  /** The URL the keys came from, without query and fragment. */
  readonly agent: string;
  readonly jwk: Jwk;
}

/**
 * Finds the key `keyId` at the URL an agent names, or says why it can't. A
 * custom one must look keys up by URL and key id together: a key learned from
 * one URL may never vouch for another.
 */
export type KeyDirectoryResolver = (
  agent: SignatureAgent,
  keyId: string,
) => Promise<
  | { readonly ok: true; readonly key: ResolvedAgentKey }
  | { readonly ok: false; readonly reason: string }
>;

export interface KeyDirectoryOptions {
  /**
   * The agents to resolve, as origins such as `https://agent.example.com`.
   * Every other agent is refused without a request. Default: any public agent.
   */
  readonly allowAgents?: readonly string[];
  /** The fetch to call. Defaults to the global `fetch`. */
  readonly fetch?: typeof fetch;
  /**
   * Decides which URLs may be read. Defaults to the webhooks block's
   * `publicUrl()`: HTTPS, no credentials, public addresses only.
   */
  readonly allowUrl?: AllowUrl;
  /** Per request. Defaults to 3 seconds. */
  readonly timeoutMs?: number;
  /** The most bytes of a directory. Defaults to 64 KiB. */
  readonly maxBytes?: number;
  /** The most keys of a directory. Defaults to 50. */
  readonly maxKeys?: number;
  /** The most directories read at once. Defaults to 20. */
  readonly maxConcurrent?: number;
  readonly now?: () => Temporal.Instant;
}

interface Directory {
  readonly keys: ReadonlyMap<string, Jwk>;
  readonly fetchedAt: number;
  readonly freshUntil: number;
}

const MINUTE = 60_000;
const DEFAULT_FRESH = 5 * MINUTE;
const MAX_FRESH = 24 * 60 * MINUTE;

/** A cached directory answers this long while its URL can't be read. */
const MAX_STALE = 60 * MINUTE;

/** The wait after a failed read, and before a fresh directory is read again. */
const RETRY = MINUTE;

const MAX_DIRECTORIES = 1000;

/** The URL of a member's keys and the identity it stands for. */
function locate(
  agent: SignatureAgent,
): { readonly url: URL; readonly origin: string } | undefined {
  let url: URL;

  try {
    url = new URL(agent.url);
  } catch {
    return undefined;
  }

  const { origin } = url;

  if (url.protocol !== "https:" || url.username !== "" || url.password !== "") {
    return undefined;
  }

  switch (agent.type) {
    case "directory": {
      // A serialized origin, with or without its slash, and nothing else.
      return agent.url === origin || agent.url === `${origin}/`
        ? { url: new URL(KEY_DIRECTORY_PATH, origin), origin }
        : undefined;
    }

    case "jwks_uri": {
      url.hash = "";

      return { url, origin };
    }

    default: {
      return undefined;
    }
  }
}

/** When a key may be used, in epoch seconds (`nbf` and `exp`). */
const inUse = (key: Record<string, unknown>, now: number): boolean =>
  !(typeof key["nbf"] === "number" && key["nbf"] * 1000 > now) &&
  !(typeof key["exp"] === "number" && key["exp"] * 1000 <= now);

/** `max-age` of a response, within the bounds a directory is cached for. */
function freshFor(response: Response): number {
  const control = response.headers.get("cache-control") ?? "";

  if (/\bno-(?:store|cache)\b/i.test(control)) {
    return RETRY;
  }

  const age = /\bmax-age=(\d{1,9})\b/i.exec(control)?.[1];

  return age === undefined
    ? DEFAULT_FRESH
    : Math.min(Math.max(Number(age) * 1000, RETRY), MAX_FRESH);
}

/**
 * Resolves the keys of signing agents
 * (draft-ietf-webbotauth-httpsig-protocol-00 section 5.5): the directory of an
 * origin, or a JWK Set URL. The URL comes from the request, so a read is HTTPS
 * to a public address, bounded in time, size and number, and follows no
 * redirect. A directory is cached as its `Cache-Control` says; a failed read
 * keeps the cached keys for at most an hour.
 */
export function createKeyDirectory(
  options: KeyDirectoryOptions = {},
): KeyDirectoryResolver {
  const now = (): number =>
    (options.now?.() ?? temporal().Now.instant()).epochMilliseconds;

  const maxBytes = options.maxBytes ?? 64 * 1024;
  const maxKeys = options.maxKeys ?? 50;
  const maxConcurrent = options.maxConcurrent ?? 20;

  const allowed = options.allowAgents?.map((agent) => {
    const { origin, protocol } = new URL(agent);

    if (protocol !== "https:") {
      throw new TypeError(
        `createKeyDirectory: ${agent} must be an https origin`,
      );
    }

    return origin;
  });

  const read = createSafeFetch({
    maxRedirects: 0,
    timeoutMs: options.timeoutMs ?? 3000,
    ...(options.fetch ? { fetch: options.fetch } : {}),
    ...(options.allowUrl ? { allowUrl: options.allowUrl } : {}),
  });

  const directories: BoundedTtlCache<string, Directory> = boundedTtlCache({
    max: MAX_DIRECTORIES,
    now,
  });

  const failures: BoundedTtlCache<string, string> = boundedTtlCache({
    max: MAX_DIRECTORIES,
    now,
  });

  const reading = new Map<string, Promise<Directory | string>>();

  const keysOf = async (
    body: unknown,
    wellKnown: boolean,
  ): Promise<ReadonlyMap<string, Jwk> | undefined> => {
    const listed = isRecord(body) ? body["keys"] : undefined;

    if (!Array.isArray(listed) || listed.length > maxKeys) {
      return undefined;
    }

    const keys = new Map<string, Jwk>();

    for (const value of listed) {
      if (!isRecord(value) || typeof value["kty"] !== "string") {
        return undefined;
      }

      const jwk: Jwk = { ...value, kty: value["kty"] };

      if (jwkAlgorithm(jwk) === undefined || !inUse(value, now())) {
        continue;
      }

      const thumbprint = await jwkThumbprint(jwk);

      // At the well-known URL a kid has to be the thumbprint (section 5.5).
      if (wellKnown && jwk.kid !== undefined && jwk.kid !== thumbprint) {
        continue;
      }

      keys.set(thumbprint, publicJwk(jwk));
    }

    return keys;
  };

  /** The directory at `url`, or why it can't be read. */
  const fetchDirectory = async (
    url: URL,
    wellKnown: boolean,
  ): Promise<Directory | string> => {
    try {
      const response = await read(url, {
        headers: {
          accept: wellKnown
            ? KEY_DIRECTORY_CONTENT_TYPE
            : "application/jwk-set+json, application/json",
        },
      });

      const type = response.headers.get("content-type") ?? "";

      if (
        response.status !== 200 ||
        (wellKnown &&
          type.split(";")[0]?.trim().toLowerCase() !==
            KEY_DIRECTORY_CONTENT_TYPE)
      ) {
        await response.body?.cancel();

        return `The key directory answered ${String(response.status)} ${type}`;
      }

      const bytes = await bytesCapped(response, maxBytes);

      if (bytes === undefined) {
        return "The key directory is too large";
      }

      const keys = await keysOf(
        JSON.parse(new TextDecoder().decode(bytes)),
        wellKnown,
      );

      return keys === undefined
        ? "The key directory is not a JWK Set"
        : { keys, fetchedAt: now(), freshUntil: now() + freshFor(response) };
    } catch {
      return "The key directory could not be read";
    }
  };

  /** Reads `url` once for every caller that waits for it. */
  const refresh = (
    url: URL,
    wellKnown: boolean,
  ): Promise<Directory | string> => {
    const { href } = url;
    const running = reading.get(href);

    if (running) {
      return running;
    }

    if (reading.size >= maxConcurrent) {
      return Promise.resolve("Too many key directories are being read");
    }

    const started = fetchDirectory(url, wellKnown)
      .then((result) => {
        if (typeof result === "string") {
          failures.set(href, result, now() + RETRY);
        } else {
          failures.delete(href);
          directories.set(href, result, result.freshUntil + MAX_STALE);
        }

        return result;
      })
      .finally(() => {
        reading.delete(href);
      });

    reading.set(href, started);

    return started;
  };

  return async (agent, keyId) => {
    const located = locate(agent);

    if (!located) {
      return { ok: false, reason: "The Signature-Agent is not supported" };
    }

    const { url, origin } = located;

    if (allowed && !allowed.includes(origin)) {
      return { ok: false, reason: "The agent is not on the list" };
    }

    const wellKnown = agent.type === "directory";
    let directory = directories.get(url.href);

    // An unknown key may be a new one, so a fresh directory is read again too,
    // at most once a minute.
    const wanted =
      directory === undefined ||
      directory.freshUntil <= now() ||
      (!directory.keys.has(keyId) && directory.fetchedAt + RETRY <= now());

    if (wanted && failures.get(url.href) === undefined) {
      const result = await refresh(url, wellKnown);

      if (typeof result !== "string") {
        directory = result;
      } else if (directory === undefined) {
        return { ok: false, reason: result };
      }
    }

    if (directory === undefined) {
      return {
        ok: false,
        reason: failures.get(url.href) ?? "The key directory could not be read",
      };
    }

    const jwk = directory.keys.get(keyId);

    return jwk === undefined
      ? { ok: false, reason: "The agent does not publish this key" }
      : { ok: true, key: { agent: `${origin}${url.pathname}`, jwk } };
  };
}
