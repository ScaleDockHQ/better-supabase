import { isPostgrestJwtError } from "../core/postgrest-jwt.ts";

export interface RefreshRetryOptions {
  /** The fetch to send with. Defaults to the global one. */
  readonly fetch?: typeof fetch;
  /**
   * Refreshes the session and resolves to the new access token, or `null` when
   * there is no session to refresh. `createClient` passes
   * `supabase.auth.refreshSession()`.
   */
  readonly refresh: () => Promise<string | null>;
}

/** The first argument of `fetch`. */
type FetchInput = string | URL | Request;

/** Whether `init`'s body can be sent a second time as it is. */
function replayable(input: FetchInput, init?: RequestInit): boolean {
  if (input instanceof Request && input.body !== null) {
    return false;
  }

  const body = init?.body;

  return !(
    typeof ReadableStream !== "undefined" && body instanceof ReadableStream
  );
}

function bearerOf(input: FetchInput, init?: RequestInit): string | null {
  const header = new Headers(
    init?.headers ?? (input instanceof Request ? input.headers : undefined),
  ).get("authorization");

  return header?.toLowerCase().startsWith("bearer ")
    ? header.slice("bearer ".length)
    : null;
}

/** The PostgREST code of a 401 answer, read from a copy of the body. */
async function jwtRefused(response: Response): Promise<boolean> {
  if (response.status !== 401) {
    return false;
  }

  try {
    const body: unknown = await response.clone().json();

    // PostgREST answers with the JSON body postgrest-js turns into a
    // `PostgrestError`; only its `code` is read.
    return (
      typeof body === "object" &&
      body !== null &&
      "code" in body &&
      typeof body.code === "string" &&
      isPostgrestJwtError({ code: body.code })
    );
  } catch {
    return false;
  }
}

/**
 * A `fetch` for supabase-js that answers a PostgREST 401 with a JWT code
 * (PGRST301 to PGRST303: the token expired between the read and the arrival, or
 * was revoked) by refreshing the session once and sending the request again
 * with the new token. Only a request that sent a user token and whose body can
 * be replayed (not a stream) is retried, and only once. Concurrent 401s share
 * one refresh. Other requests and answers pass through unchanged. Writes and
 * RPC calls are retried as well: PostgREST rejects the token before it opens
 * the transaction, so a refused request ran no statement.
 *
 * Workaround: supabase-js sends each request once (`fetchWithAuth` in
 * `supabase-js/src/lib/fetch.ts`) and has no retry hook. Remove it once the
 * opt-in refresh and retry on 401 in supabase/supabase-js#3036 ships.
 */
export function refreshRetryFetch(options: RefreshRetryOptions): typeof fetch {
  let refreshing: Promise<string | null> | undefined;

  const refresh = (): Promise<string | null> => {
    refreshing ??= options
      .refresh()
      .catch(() => null)
      .finally(() => {
        refreshing = undefined;
      });

    return refreshing;
  };

  return async (input: FetchInput, init?: RequestInit) => {
    const send = options.fetch ?? fetch;
    const response = await send(input, init);
    const sent = bearerOf(input, init);

    if (
      sent === null ||
      !replayable(input, init) ||
      !(await jwtRefused(response))
    ) {
      return response;
    }

    const token = await refresh();

    if (token === null || token === sent) {
      return response;
    }

    const headers = new Headers(
      init?.headers ?? (input instanceof Request ? input.headers : undefined),
    );

    headers.set("authorization", `Bearer ${token}`);

    return send(input, { ...init, headers });
  };
}
