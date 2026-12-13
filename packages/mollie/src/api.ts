import type { Result } from "better-supabase";

import { dbError, dbErrorOfStatus, err, ok, toDbError } from "better-supabase";

import type { Json } from "./read.ts";

import { obj, str } from "./read.ts";

export const MOLLIE_API = "https://api.mollie.com/v2";

export interface MollieClientOptions {
  /**
   * A live or test API key, an OAuth access token, or a function that returns
   * one.
   */
  readonly apiKey: string | (() => string | Promise<string>);
  /** Defaults to `globalThis.fetch`. Inject one in tests. */
  readonly fetch?: typeof globalThis.fetch;
  /** Defaults to `https://api.mollie.com/v2`. */
  readonly baseUrl?: string;
  /** Sent as `testmode` with an OAuth access token. */
  readonly testmode?: boolean;
}

export interface MollieRequest {
  readonly query?: Readonly<Record<string, string>>;
  readonly body?: Readonly<Record<string, unknown>>;
  readonly idempotencyKey?: string | undefined;
  readonly signal?: AbortSignal | undefined;
}

export interface MollieClient {
  get(path: string, request?: MollieRequest): Promise<Result<Json>>;
  post(path: string, request?: MollieRequest): Promise<Result<Json>>;
  patch(path: string, request?: MollieRequest): Promise<Result<Json>>;
  delete(path: string, request?: MollieRequest): Promise<Result<Json>>;
}

/**
 * A small client for the Mollie API v2: bearer auth, JSON bodies, an
 * `Idempotency-Key` header and Mollie's problem bodies mapped to `DbError`s.
 */
export function mollieClient(options: MollieClientOptions): MollieClient {
  const base = (options.baseUrl ?? MOLLIE_API).replace(/\/+$/, "");

  const send = async (
    method: "GET" | "POST" | "PATCH" | "DELETE",
    path: string,
    request: MollieRequest = {},
  ): Promise<Result<Json>> => {
    const key =
      typeof options.apiKey === "function"
        ? await options.apiKey()
        : options.apiKey;

    const query = new URLSearchParams(request.query);
    const body: Record<string, unknown> = { ...request.body };

    if (options.testmode === true) {
      if (method === "POST" || method === "PATCH") {
        body["testmode"] = true;
      } else {
        query.set("testmode", "true");
      }
    }

    const hasBody = method === "POST" || method === "PATCH";
    const suffix = query.size > 0 ? `?${query.toString()}` : "";

    const headers: Record<string, string> = {
      authorization: `Bearer ${key}`,
      accept: "application/json",
      ...(hasBody ? { "content-type": "application/json" } : {}),
      ...(request.idempotencyKey === undefined
        ? {}
        : { "idempotency-key": request.idempotencyKey }),
    };

    let response: Response;

    try {
      response = await (options.fetch ?? globalThis.fetch)(
        `${base}${path}${suffix}`,
        {
          method,
          headers,
          ...(hasBody ? { body: JSON.stringify(body) } : {}),
          ...(request.signal === undefined ? {} : { signal: request.signal }),
        },
      );
    } catch (cause) {
      const mapped = toDbError(cause);

      return err(
        mapped.kind === "aborted" ? mapped : dbError("network", mapped.message),
      );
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
      const title = str(json["title"]);

      return err(
        dbErrorOfStatus(
          response.status,
          str(json["detail"]) ?? title ?? `Mollie answered ${response.status}`,
          title === undefined ? {} : { code: title },
        ),
      );
    }

    return ok(json);
  };

  return {
    get: (path, request) => send("GET", path, request),
    post: (path, request) => send("POST", path, request),
    patch: (path, request) => send("PATCH", path, request),
    delete: (path, request) => send("DELETE", path, request),
  };
}
