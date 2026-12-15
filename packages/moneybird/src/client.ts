import {
  retryAfterSecondsOf,
  SyncProviderError,
  syncErrorOfStatus,
} from "better-supabase/blocks/sync";

export const MONEYBIRD_API = "https://moneybird.com/api/v2";

export type Json = Readonly<Record<string, unknown>>;

export const obj = (value: unknown): Json =>
  typeof value === "object" && value !== null && !Array.isArray(value)
    ? { ...value }
    : {};

export const str = (value: unknown): string | undefined => {
  if (typeof value === "number") {
    return String(value);
  }

  return typeof value === "string" && value.length > 0 ? value : undefined;
};

export interface MoneybirdClientOptions {
  /**
   * An OAuth access token or a personal API token, or a function that returns
   * one.
   */
  readonly token: string | (() => string | Promise<string>);
  /** The administration (company) id, the first part of every path. */
  readonly administrationId: string;
  /** Defaults to `globalThis.fetch`. Inject one in tests. */
  readonly fetch?: typeof globalThis.fetch;
  /** Defaults to `https://moneybird.com/api/v2`. */
  readonly baseUrl?: string;
}

/** A parsed answer: an object, or a list of objects. An empty body is `{}`. */
export type Body = Json | readonly Json[];

export interface MoneybirdClient {
  request(
    method: "GET" | "POST" | "PATCH" | "DELETE",
    path: string,
    options?: {
      readonly body?: unknown;
      readonly query?: Readonly<Record<string, string>>;
    },
  ): Promise<Body>;
}

const ID = /^[A-Za-z0-9_-]+$/u;

/** Throws when `value` would break out of a URL path segment. */
export function pathId(value: string): string {
  if (!ID.test(value)) {
    throw new SyncProviderError(`"${value}" is not a valid Moneybird id`, {
      kind: "permanent",
      code: "MONEYBIRD_ID_INVALID",
    });
  }

  return value;
}

/**
 * Seconds to wait after a 429. Moneybird answers with `RateLimit-Reset` (the
 * time the window resets, in epoch seconds) and may send `Retry-After`.
 */
function waitSeconds(headers: Headers, now: number): number | undefined {
  const retry = retryAfterSecondsOf(headers.get("retry-after"), now);

  if (retry !== undefined) {
    return retry;
  }

  const reset = Number(headers.get("ratelimit-reset"));

  if (!Number.isFinite(reset) || reset <= 0) {
    return undefined;
  }

  return reset > 1_000_000_000
    ? Math.max(0, Math.ceil(reset - now / 1000))
    : reset;
}

/**
 * A small client for the Moneybird API v2: bearer auth, JSON bodies, and
 * failures thrown as `SyncProviderError` (a 429 holds back the connection,
 * because Moneybird limits per token).
 */
export function moneybirdClient(
  options: MoneybirdClientOptions,
): MoneybirdClient {
  const base = (options.baseUrl ?? MONEYBIRD_API).replace(/\/+$/u, "");
  const root = `${base}/${pathId(options.administrationId)}`;

  return {
    async request(method, path, request = {}) {
      const token =
        typeof options.token === "function"
          ? await options.token()
          : options.token;

      const query = new URLSearchParams(request.query);
      const suffix = query.size > 0 ? `?${query.toString()}` : "";
      const hasBody = request.body !== undefined;
      let response: Response;

      try {
        response = await (options.fetch ?? globalThis.fetch)(
          `${root}${path}${suffix}`,
          {
            method,
            headers: {
              authorization: `Bearer ${token}`,
              accept: "application/json",
              ...(hasBody ? { "content-type": "application/json" } : {}),
            },
            ...(hasBody ? { body: JSON.stringify(request.body) } : {}),
          },
        );
      } catch (cause) {
        throw new SyncProviderError("Moneybird could not be reached", {
          kind: "transient",
          code: "network",
          cause,
        });
      }

      const text = await response.text();
      let parsed: unknown = {};

      if (text.length > 0) {
        try {
          parsed = JSON.parse(text);
        } catch {
          parsed = {};
        }
      }

      if (!response.ok) {
        const json = obj(parsed);
        const detail = json["error"];

        const message =
          typeof detail === "string"
            ? detail
            : (str(obj(detail)["message"]) ??
              `Moneybird answered ${response.status}`);

        const wait =
          response.status === 429
            ? waitSeconds(response.headers, Date.now())
            : undefined;

        throw syncErrorOfStatus(response.status, message, {
          ...(wait === undefined ? {} : { retryAfterSeconds: wait }),
          ...(response.status === 429 ? { scope: "connection" as const } : {}),
        });
      }

      return Array.isArray(parsed)
        ? parsed.map((row) => obj(row))
        : obj(parsed);
    },
  };
}
