import {
  retryAfterSecondsOf,
  SyncProviderError,
  syncErrorOfStatus,
} from "better-supabase/blocks/sync";

/** The production API host and version. */
export const VISMA_API_URL = "https://eaccountingapi.vismaonline.com/v2";

/** The sandbox API that Visma's developer program hands out. */
export const VISMA_SANDBOX_API_URL =
  "https://eaccountingapi-sandbox.test.vismaonline.com/v2";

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
 * Visma Connect issues a new refresh token on every refresh, so store it where
 * you read it.
 */
export type VismaAccessToken = (request: {
  readonly refresh: boolean;
}) => string | Promise<string>;

export interface VismaClientOptions {
  readonly accessToken: VismaAccessToken;
  /** Defaults to `VISMA_API_URL`; use `VISMA_SANDBOX_API_URL` for a sandbox. */
  readonly baseUrl?: string;
  /** Defaults to `globalThis.fetch`. Inject one in tests. */
  readonly fetch?: typeof globalThis.fetch;
  /** The clock, for an HTTP date in `Retry-After`. Defaults to `Date.now`. */
  readonly now?: () => number;
}

/** One page of a list: `Data`, and whether `Meta` reports another page. */
export interface VismaAnswer {
  /** The object of a single record, or `{}` for a list. */
  readonly record: Json;
  /** The `Data` rows of a list. */
  readonly rows: readonly Json[];
  /** Set for a list whose `Meta` says there is a page after this one. */
  readonly morePages: boolean;
}

export interface VismaClient {
  request(
    method: "GET" | "POST" | "PUT" | "DELETE",
    path: string,
    options?: {
      readonly body?: unknown;
      readonly query?: Readonly<Record<string, string>>;
    },
  ): Promise<VismaAnswer>;
}

const GUID = /^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$/u;

/** Throws when `value` is not a GUID, before it goes into a URL. */
export function guid(value: string): string {
  if (!GUID.test(value)) {
    throw new SyncProviderError(
      `"${value}" is not a valid Visma eAccounting id`,
      { kind: "permanent", code: "VISMA_ID_INVALID" },
    );
  }

  return value;
}

/**
 * The text of a Visma error body. eAccounting answers `{ ErrorCode,
 * DeveloperErrorMessage, ErrorId }`, and a validation failure may list its
 * fields; both shapes are read loosely because the documentation shows them
 * only by example.
 */
function errorMessage(json: Json, status: number): string {
  const base =
    str(json["DeveloperErrorMessage"]) ??
    str(json["Message"]) ??
    str(json["message"]) ??
    str(json["error_description"]) ??
    `Visma eAccounting answered ${status}`;

  const raw = json["ValidationErrors"] ?? json["Errors"];
  const list: readonly unknown[] = Array.isArray(raw) ? raw : [];

  const details = list.flatMap((entry) => {
    const fields = obj(entry);
    const field = str(fields["PropertyName"]) ?? str(fields["Property"]);
    const text = str(fields["ErrorMessage"]) ?? str(fields["Message"]);

    if (text === undefined) {
      return [];
    }

    return [field === undefined ? text : `${field}: ${text}`];
  });

  return details.length === 0 ? base : `${base} (${details.join("; ")})`;
}

/** A numeric `ErrorCode`, kept as the error code so apps can match on it. */
const codeOf = (json: Json, status: number): string => {
  const code = str(json["ErrorCode"]);

  if (status === 400 || status === 422) {
    return code === undefined ? "VISMA_VALIDATION" : `VISMA_${code}`;
  }

  return code === undefined ? String(status) : `VISMA_${code}`;
};

/**
 * A small client for the Visma eAccounting API v2: OAuth2 bearer auth from an
 * injected token provider (one refresh and retry on a 401), the `Meta` and
 * `Data` envelope of lists unwrapped, and failures thrown as
 * `SyncProviderError`. A 429 holds back the connection for `Retry-After`.
 */
export function vismaClient(options: VismaClientOptions): VismaClient {
  const base = (options.baseUrl ?? VISMA_API_URL).replace(/\/+$/u, "");
  const now = options.now ?? Date.now;

  const send = async (
    method: string,
    url: string,
    body: unknown,
    refresh: boolean,
  ): Promise<VismaAnswer> => {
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
      throw new SyncProviderError("Visma eAccounting could not be reached", {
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
          ? retryAfterSecondsOf(response.headers.get("retry-after"), now())
          : undefined;

      throw syncErrorOfStatus(
        response.status,
        errorMessage(json, response.status),
        {
          code: codeOf(json, response.status),
          ...(wait === undefined ? {} : { retryAfterSeconds: wait }),
          // Visma limits calls per client and company, so a 429 covers the
          // whole connection.
          ...(response.status === 429 ? { scope: "connection" as const } : {}),
        },
      );
    }

    if (Array.isArray(json["Data"])) {
      const meta = obj(json["Meta"]);
      const page = Number(meta["CurrentPage"] ?? 1);
      const pages = Number(meta["TotalNumberOfPages"] ?? 1);

      return {
        record: {},
        rows: json["Data"].map((row) => obj(row)),
        morePages:
          Number.isFinite(page) && Number.isFinite(pages) && page < pages,
      };
    }

    return { record: json, rows: [], morePages: false };
  };

  return {
    request(method, path, request = {}) {
      const query = new URLSearchParams(request.query);
      const suffix = query.size > 0 ? `?${query.toString()}` : "";

      return send(method, `${base}${path}${suffix}`, request.body, false);
    },
  };
}

/** A string literal for an OData `$filter`: single quotes doubled. */
export const odataString = (value: string): string =>
  `'${value.replaceAll("'", "''")}'`;
