import type { SupabaseClient } from "@supabase/supabase-js";

import { createClient } from "@supabase/supabase-js";

import type { FakeHandler, FakeRequest } from "./fake-client.ts";

const METHODS: ReadonlySet<string> = new Set([
  "GET",
  "HEAD",
  "POST",
  "PATCH",
  "DELETE",
]);

export interface FakePostgrestClientOptions {
  /** The bearer token the client sends; the key by default. */
  readonly accessToken?: string;
}

/** What `createFakePostgrest` returns. */
export interface FakePostgrest {
  /**
   * A `fetch` that answers PostgREST requests (`/rest/v1/<table>` and
   * `/rest/v1/rpc/<name>`) from the handler. Pass it to `createClient`'s
   * `global.fetch`, to `asUser`'s `fetch` option or to a repository.
   */
  readonly fetch: typeof fetch;
  /** Every request the fetch answered, as the handler saw it. */
  readonly requests: readonly FakeRequest[];
  /**
   * A supabase-js client whose requests go to `fetch`, with no session
   * persisted or refreshed. Each call builds a new client.
   */
  client(options?: FakePostgrestClientOptions): SupabaseClient;
  client<Database>(
    options?: FakePostgrestClientOptions,
  ): SupabaseClient<Database>;
}

/** Where `client()` points; nothing listens there. */
const FAKE_URL = "http://fake-postgrest.test";

/** The JSON body, or the text itself for a body that is not JSON (bytes). */
function parseBody(text: string): unknown {
  if (text.length === 0) {
    return undefined;
  }

  try {
    const parsed: unknown = JSON.parse(text);

    return parsed;
  } catch {
    return text;
  }
}

function json(
  status: number,
  body: unknown,
  headers: Readonly<Record<string, string>> = {},
): Response {
  return new Response(body === undefined ? null : JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", ...headers },
  });
}

function abortReason(signal: AbortSignal): unknown {
  return (
    signal.reason ??
    new DOMException("This operation was aborted", "AbortError")
  );
}

/**
 * A PostgREST stand-in at the `fetch` level, so the real supabase-js client
 * (and its URL building, headers and error handling) runs in a test with no
 * stack. The handler returns the rows or an error for each request, like
 * `createFakeClient`'s handler, and `status` to answer 401, 403, 409 or a 5xx.
 * It answers `Prefer: count=exact` with a `Content-Range` header, and
 * `.single()` like PostgREST does (406 and `PGRST116` unless exactly one row
 * matches). The handler sees every query parameter in `params`, the headers
 * (`x-upsert`, `authorization`) in `headers`, and a body that is not JSON as
 * its text. This is the supported fake for apps and libraries that test
 * supabase-js code; it replaces a hand-written wire fake.
 *
 * ```ts
 * const api = createFakePostgrest((request) => ({ data: [{ id: 1 }] }));
 * const supabase = api.client<Database>();
 * ```
 */
export function createFakePostgrest(handler: FakeHandler): FakePostgrest {
  const requests: FakeRequest[] = [];

  const answer = async (
    input: Request | string | URL,
    init?: RequestInit,
  ): Promise<Response> => {
    const request = new Request(input, init);

    if (request.signal.aborted) {
      throw abortReason(request.signal);
    }

    const url = new URL(request.url);
    const asked = request.method.toUpperCase();
    const method = asked === "HEAD" ? "GET" : asked;

    if (!METHODS.has(asked)) {
      return json(405, { message: `Method ${asked} is not supported` });
    }

    const path = url.pathname.replace(/^\/rest\/v1/, "") || "/";
    const text = await request.text();

    const prefer = (request.headers.get("prefer") ?? "")
      .split(",")
      .map((part) => part.trim())
      .filter((part) => part.length > 0);

    const body = parseBody(text);

    const seen: FakeRequest = {
      // SAFETY: `METHODS` holds the four verbs `FakeRequest` allows, plus HEAD, which became GET above.
      method: method as FakeRequest["method"],
      path,
      schema:
        request.headers.get(
          method === "GET" ? "accept-profile" : "content-profile",
        ) ??
        request.headers.get("accept-profile") ??
        "public",
      query: Object.fromEntries(url.searchParams),
      ...(body === undefined ? {} : { body }),
      prefer: prefer.filter((part) => !part.startsWith("count=")),
      params: new URLSearchParams(url.searchParams),
      headers: Object.fromEntries(request.headers),
    };

    requests.push(seen);

    const { signal } = request;
    let onAbort: (() => void) | undefined;
    let reply;

    try {
      reply = await Promise.race([
        Promise.resolve(handler(seen)),
        new Promise<never>((_, reject) => {
          onAbort = (): void => {
            const reason = abortReason(signal);

            reject(
              reason instanceof Error
                ? reason
                : new DOMException(String(reason), "AbortError"),
            );
          };

          signal.addEventListener("abort", onAbort, { once: true });
        }),
      ]);
    } finally {
      if (onAbort !== undefined) {
        signal.removeEventListener("abort", onAbort);
      }
    }

    if (reply.error) {
      return json(reply.status ?? 400, {
        message: reply.error.message,
        code: reply.error.code ?? "",
        details: reply.error.details ?? null,
        hint: reply.error.hint ?? null,
      });
    }

    const rows = Array.isArray(reply.data) ? reply.data : undefined;

    const wantsObject = (request.headers.get("accept") ?? "").includes(
      "vnd.pgrst.object",
    );

    const headers: Record<string, string> = {};

    if (
      prefer.includes("count=exact") ||
      prefer.includes("count=estimated") ||
      prefer.includes("count=planned")
    ) {
      const total = reply.count ?? rows?.length ?? 0;
      headers["content-range"] =
        `${rows && rows.length > 0 ? `0-${String(rows.length - 1)}` : "*"}/${String(total)}`;
    }

    if (asked === "HEAD") {
      return new Response(null, { status: reply.status ?? 200, headers });
    }

    if (wantsObject) {
      if (rows?.length !== 1) {
        return json(406, {
          message: "JSON object requested, multiple (or no) rows returned",
          code: "PGRST116",
          details: `The result contains ${String(rows?.length ?? 0)} rows`,
          hint: null,
        });
      }

      return json(200, rows[0], headers);
    }

    const returnsBody =
      method === "GET" ||
      path.startsWith("/rpc/") ||
      prefer.includes("return=representation");

    if (!returnsBody || reply.data === undefined) {
      return new Response(null, {
        status: reply.status ?? (method === "GET" ? 200 : 204),
        headers,
      });
    }

    return json(
      reply.status ??
        (method === "POST" && !path.startsWith("/rpc/") ? 201 : 200),
      reply.data,
      headers,
    );
  };

  return {
    fetch: answer,
    requests,
    client: (options: FakePostgrestClientOptions = {}) =>
      createClient(FAKE_URL, "fake-key", {
        global: { fetch: answer },
        auth: { persistSession: false, autoRefreshToken: false },
        ...(options.accessToken === undefined
          ? {}
          : {
              accessToken: () => Promise.resolve(options.accessToken ?? null),
            }),
      }),
  };
}
