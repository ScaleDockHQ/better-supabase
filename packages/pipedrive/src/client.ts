/** The host an API token calls. OAuth apps call the `api_domain` they got. */
export const PIPEDRIVE_BASE_URL = "https://api.pipedrive.com";

export type Json = Readonly<Record<string, unknown>>;

export const obj = (value: unknown): Json =>
  typeof value === "object" && value !== null && !Array.isArray(value)
    ? { ...value }
    : {};

export const str = (value: unknown): string | undefined => {
  if (typeof value === "number" && Number.isFinite(value)) {
    return String(value);
  }

  return typeof value === "string" && value.trim().length > 0
    ? value.trim()
    : undefined;
};

export const num = (value: unknown): number | undefined => {
  const number = typeof value === "string" ? Number(value) : value;

  return typeof number === "number" && Number.isFinite(number)
    ? number
    : undefined;
};

/** How the client signs its calls. */
export type PipedriveAuth =
  /** A personal API token, sent in the `x-api-token` header. */
  | { readonly apiToken: string }
  /**
   * An OAuth access token provider. `refresh: true` means the last token was
   * rejected: refresh it and return the new one.
   */
  | {
      readonly accessToken: (request: {
        readonly refresh: boolean;
      }) => string | Promise<string>;
    };

export interface PipedriveClientOptions {
  readonly auth: PipedriveAuth;
  /**
   * `https://api.pipedrive.com` for an API token (the default), or the
   * `api_domain` of an OAuth token, such as `https://acme.pipedrive.com`.
   */
  readonly baseUrl?: string;
  /** Defaults to `globalThis.fetch`. Inject one in tests. */
  readonly fetch?: typeof globalThis.fetch;
  /** Waits between retries. Defaults to a timer; inject one in tests. */
  readonly sleep?: (milliseconds: number) => Promise<void>;
  /** Retries after a 429 before the call fails. Default 3. */
  readonly maxRetries?: number;
  /** Rows per page, at most 500 (Pipedrive's limit). Default 500. */
  readonly pageSize?: number;
}

/** A failed Pipedrive call. `status` is the HTTP status, 0 for a network error. */
export class PipedriveError extends Error {
  readonly status: number;
  /** `rate_limited`, `unauthorized`, `not_found`, `invalid` or `failed`. */
  readonly code: string;

  constructor(
    message: string,
    options: {
      readonly status: number;
      readonly code: string;
      readonly cause?: unknown;
    },
  ) {
    super(
      message,
      options.cause === undefined ? undefined : { cause: options.cause },
    );
    this.name = "PipedriveError";
    this.status = options.status;
    this.code = options.code;
  }
}

export interface PipedriveClient {
  /**
   * Every row of a v2 list, following `additional_data.next_cursor` page by
   * page.
   */
  list(
    path: string,
    query?: Readonly<Record<string, string>>,
  ): Promise<readonly Json[]>;
}

const codeOf = (status: number): string => {
  if (status === 401 || status === 403) {
    return "unauthorized";
  }

  if (status === 404) {
    return "not_found";
  }

  return status === 400 || status === 422 ? "invalid" : "failed";
};

/**
 * Milliseconds to wait after a 429. `Retry-After` (seconds) wins; otherwise
 * `x-ratelimit-reset`, which Pipedrive sends as the seconds left in the window.
 * Without either, one second, doubling per attempt.
 */
export function retryDelay(headers: Headers, attempt: number): number {
  for (const name of ["retry-after", "x-ratelimit-reset"]) {
    const seconds = Number(headers.get(name) ?? "");

    if (
      headers.get(name) !== null &&
      Number.isFinite(seconds) &&
      seconds >= 0
    ) {
      return Math.ceil(seconds * 1000);
    }
  }

  return 1000 * 2 ** attempt;
}

const defaultSleep = (milliseconds: number): Promise<void> =>
  new Promise((resolve) => {
    setTimeout(resolve, milliseconds);
  });

/**
 * A small read-only client for the Pipedrive API v2: API token or OAuth bearer
 * auth (one refresh and retry on a 401), cursor pagination, and retries on a
 * 429 that wait for the rate-limit window.
 */
export function pipedriveClient(
  options: PipedriveClientOptions,
): PipedriveClient {
  const base = (options.baseUrl ?? PIPEDRIVE_BASE_URL).replace(/\/+$/u, "");
  const sleep = options.sleep ?? defaultSleep;
  const maxRetries = options.maxRetries ?? 3;
  const limit = Math.min(Math.max(options.pageSize ?? 500, 1), 500);
  const { auth } = options;

  const headersOf = async (refresh: boolean): Promise<Record<string, string>> =>
    "apiToken" in auth
      ? { "x-api-token": auth.apiToken, accept: "application/json" }
      : {
          authorization: `Bearer ${await auth.accessToken({ refresh })}`,
          accept: "application/json",
        };

  const get = async (url: string): Promise<Json> => {
    let refreshed = false;
    let retries = 0;

    for (;;) {
      let response: Response;

      try {
        response = await (options.fetch ?? globalThis.fetch)(url, {
          method: "GET",
          headers: await headersOf(refreshed),
        });
      } catch (cause) {
        throw new PipedriveError("Pipedrive could not be reached", {
          status: 0,
          code: "network",
          cause,
        });
      }

      if (response.status === 401 && !refreshed && "accessToken" in auth) {
        refreshed = true;
        continue;
      }

      if (response.status === 429 && retries < maxRetries) {
        await sleep(retryDelay(response.headers, retries));
        retries += 1;
        continue;
      }

      const text = await response.text();
      let parsed: unknown = {};

      try {
        parsed = text.length > 0 ? JSON.parse(text) : {};
      } catch {
        parsed = {};
      }

      const json = obj(parsed);

      if (!response.ok) {
        throw new PipedriveError(
          str(json["error"]) ?? `Pipedrive answered ${response.status}`,
          {
            status: response.status,
            code:
              response.status === 429
                ? "rate_limited"
                : codeOf(response.status),
          },
        );
      }

      return json;
    }
  };

  return {
    async list(path, query = {}) {
      const rows: Json[] = [];
      let cursor: string | undefined;

      do {
        const params = new URLSearchParams({
          ...query,
          limit: String(limit),
          ...(cursor === undefined ? {} : { cursor }),
        });

        const page = await get(`${base}/api/v2${path}?${params.toString()}`);
        const data: unknown = page["data"];

        if (Array.isArray(data)) {
          for (const row of data) {
            rows.push(obj(row));
          }
        }

        const next = str(obj(page["additional_data"])["next_cursor"]);

        // A cursor that repeats would loop forever.
        cursor = next === cursor ? undefined : next;
      } while (cursor !== undefined);

      return rows;
    },
  };
}
