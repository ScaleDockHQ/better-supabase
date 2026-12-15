import {
  retryAfterSecondsOf,
  SyncProviderError,
  syncErrorOfStatus,
} from "better-supabase/blocks/sync";

export const EXACT_BASE_URL = "https://start.exactonline.nl";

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

/**
 * Returns an OAuth2 access token. `refresh: true` means the last token was
 * rejected, so exchange the refresh token and return the new access token.
 * Exact rotates refresh tokens, so store the new one where you read it.
 */
export type ExactAccessToken = (request: {
  readonly refresh: boolean;
}) => string | Promise<string>;

export interface ExactClientOptions {
  readonly accessToken: ExactAccessToken;
  /**
   * The country host, such as `https://start.exactonline.nl`,
   * `https://start.exactonline.be` or `https://start.exactonline.co.uk`.
   */
  readonly baseUrl?: string;
  /** Defaults to `globalThis.fetch`. Inject one in tests. */
  readonly fetch?: typeof globalThis.fetch;
  /** The clock, for the rate-limit reset times. Defaults to `Date.now`. */
  readonly now?: () => number;
}

/** What Exact reports about its limits on every answer. */
export interface ExactRateLimits {
  readonly minutelyRemaining?: number;
  readonly dailyRemaining?: number;
}

export interface ExactAnswer {
  /** The unwrapped `d` of a single record, or the `results` of a list. */
  readonly record: Json;
  readonly results: readonly Json[];
  /** The absolute URL of the next page of a list. */
  readonly next?: string;
  readonly limits: ExactRateLimits;
}

export interface ExactClient {
  request(
    method: "GET" | "POST" | "PUT" | "DELETE",
    pathOrUrl: string,
    body?: unknown,
  ): Promise<ExactAnswer>;
}

const GUID = /^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$/u;

/** Throws when `value` is not a GUID, before it goes into a URL. */
export function guid(value: string): string {
  if (!GUID.test(value)) {
    throw new SyncProviderError(`"${value}" is not a valid Exact Online id`, {
      kind: "permanent",
      code: "EXACT_ID_INVALID",
    });
  }

  return value;
}

const numberHeader = (headers: Headers, name: string): number | undefined => {
  const value = headers.get(name);

  if (value === null || value.trim() === "") {
    return undefined;
  }

  const number = Number(value);

  return Number.isFinite(number) ? number : undefined;
};

/** The limit headers of an answer. */
function readLimits(headers: Headers): ExactRateLimits {
  const minutely = numberHeader(headers, "x-ratelimit-minutely-remaining");
  const daily = numberHeader(headers, "x-ratelimit-remaining");

  return {
    ...(minutely === undefined ? {} : { minutelyRemaining: minutely }),
    ...(daily === undefined ? {} : { dailyRemaining: daily }),
  };
}

/**
 * Seconds to wait after a 429. The daily limit wins when it is spent, because
 * waiting for the minute to turn does not help. Reset headers are epoch
 * milliseconds.
 */
function waitSeconds(headers: Headers, now: number): number | undefined {
  const reset = (name: string): number | undefined => {
    const at = numberHeader(headers, name);

    return at === undefined
      ? undefined
      : Math.max(1, Math.ceil((at - now) / 1000));
  };

  if (numberHeader(headers, "x-ratelimit-remaining") === 0) {
    const daily = reset("x-ratelimit-reset");

    if (daily !== undefined) {
      return daily;
    }
  }

  return (
    reset("x-ratelimit-minutely-reset") ??
    retryAfterSecondsOf(headers.get("retry-after"), now) ??
    reset("x-ratelimit-reset")
  );
}

/** Exact's `{ error: { message: { value } } }` text, when it sent one. */
function errorMessage(json: Json, status: number): string {
  const error = obj(json["error"]);
  const message = error["message"];

  return (
    (typeof message === "string" ? message : str(obj(message)["value"])) ??
    `Exact Online answered ${status}`
  );
}

/**
 * A small client for the Exact Online REST API: OAuth2 bearer auth from an
 * injected token provider (one refresh and retry on a 401), the `d` envelope
 * unwrapped and failures thrown as `SyncProviderError`. A 429 holds back the
 * connection until the minutely or daily limit resets.
 */
export function exactClient(options: ExactClientOptions): ExactClient {
  const base = (options.baseUrl ?? EXACT_BASE_URL).replace(/\/+$/u, "");
  const now = options.now ?? Date.now;

  const send = async (
    method: string,
    url: string,
    body: unknown,
    refresh: boolean,
  ): Promise<ExactAnswer> => {
    const token = await options.accessToken({ refresh });
    let response: Response;

    try {
      response = await (options.fetch ?? globalThis.fetch)(url, {
        method,
        headers: {
          authorization: `Bearer ${token}`,
          accept: "application/json",
          ...(body === undefined ? {} : { "content-type": "application/json" }),
        },
        ...(body === undefined ? {} : { body: JSON.stringify(body) }),
      });
    } catch (cause) {
      throw new SyncProviderError("Exact Online could not be reached", {
        kind: "transient",
        code: "network",
        cause,
      });
    }

    if (response.status === 401 && !refresh) {
      return send(method, url, body, true);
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

    const json = obj(parsed);

    if (!response.ok) {
      const wait =
        response.status === 429
          ? waitSeconds(response.headers, now())
          : undefined;

      throw syncErrorOfStatus(
        response.status,
        errorMessage(json, response.status),
        {
          ...(wait === undefined ? {} : { retryAfterSeconds: wait }),
          ...(response.status === 429 ? { scope: "connection" as const } : {}),
        },
      );
    }

    const data = obj(json["d"]);

    const rows = Array.isArray(data["results"])
      ? data["results"].map((row) => obj(row))
      : [];

    const next = str(data["__next"]);

    return {
      record: data,
      results: rows,
      ...(next === undefined ? {} : { next }),
      limits: readLimits(response.headers),
    };
  };

  return {
    request(method, pathOrUrl, body) {
      if (/^https?:/iu.test(pathOrUrl) && !pathOrUrl.startsWith(`${base}/`)) {
        throw new SyncProviderError(
          "Exact Online sent a link to another host",
          { kind: "permanent", code: "EXACT_HOST_REFUSED" },
        );
      }

      const url = /^https?:/iu.test(pathOrUrl)
        ? pathOrUrl
        : `${base}${pathOrUrl}`;

      return send(method, url, body, false);
    },
  };
}

/** A string literal for an OData `$filter`: single quotes doubled. */
export const odataString = (value: string): string =>
  `'${value.replaceAll("'", "''")}'`;
