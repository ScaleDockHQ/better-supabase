import type { SupabaseClient } from "@supabase/supabase-js";

/** How long a token read through the memo answers later reads. */
export const REALTIME_TOKEN_MEMO_MS = 1000;

/** The parts of a supabase-js client the realtime helpers read. */
export type RealtimeAuthClient = Pick<SupabaseClient, "realtime">;

/**
 * Hands the client's access token to Realtime before a private join, unless the
 * app set one itself with `realtime.setAuth(token)`. A bare `setAuth()`
 * replaces a manual token with the session's, so a client that joins with a
 * token minted for Realtime (a service or agent token) keeps it. realtime-js
 * versions without the manual-token check always refresh.
 *
 * It also installs the token memo (`memoizeRealtimeToken`), so the join, the
 * `setAuth()` each successful join makes and a reconnect share one session
 * read.
 *
 * Workaround for supabase/supabase-js#2655: realtime-js can join a private
 * channel before an in-flight auth call settles. Remove the `setAuth()` here
 * once that PR ships and the peer range starts at its release.
 */
export async function refreshRealtimeAuth(
  client: RealtimeAuthClient,
): Promise<void> {
  memoizeRealtimeToken(client);

  if (manualToken(client.realtime)) {
    return;
  }

  await client.realtime.setAuth();
}

/**
 * Whether realtime-js says the token came from `setAuth(token)`. Workaround for
 * supabase/supabase-js#2897: call the public `isManualToken()` once it ships.
 */
function manualToken(realtime: object): boolean {
  if (!("_isManualToken" in realtime)) {
    return false;
  }

  // oxlint-disable-next-line no-underscore-dangle -- realtime-js names its internal check this way.
  const check = realtime._isManualToken;

  return typeof check === "function" && check.call(realtime) === true;
}

type TokenSource = () => Promise<string | null>;

const memoized = new WeakSet<object>();

export interface RealtimeTokenMemoOptions {
  /** Default: `REALTIME_TOKEN_MEMO_MS`. */
  readonly ttlMs?: number;
  /** Epoch milliseconds. */
  readonly now?: () => number;
}

/**
 * Wraps realtime-js's `accessToken` callback (in supabase-js,
 * `auth.getSession()`, one storage read per call) so calls within `ttlMs` share
 * one read. realtime-js calls it once per successful join, on every reconnect
 * and on every heartbeat, so N joins cost one read instead of N + 1.
 *
 * The memo never answers with a token other than the one realtime-js holds:
 * after supabase-js hands it a refreshed token with `setAuth(token)`, the next
 * call reads again. A client with Auth forgets the memo on every auth event and
 * calls `setAuth()` again, so a sign-out reaches Realtime at once. Calling it
 * twice on one client does nothing.
 *
 * Workaround for supabase/supabase-js#3030: remove it once PR #3031 stops
 * calling the callback on every successful join.
 */
export function memoizeRealtimeToken(
  client: RealtimeAuthClient,
  options: RealtimeTokenMemoOptions = {},
): void {
  const { realtime } = client;

  if (memoized.has(realtime)) {
    return;
  }

  const source: unknown = realtime.accessToken;

  if (typeof source !== "function") {
    return;
  }

  memoized.add(realtime);

  const ttlMs = options.ttlMs ?? REALTIME_TOKEN_MEMO_MS;
  const now = options.now ?? Date.now;

  let cached:
    | { readonly token: string | null; readonly at: number }
    | undefined;

  let inflight: Promise<string | null> | undefined;
  let generation = 0;

  const read = async (): Promise<string | null> => {
    const token: unknown = await source.call(realtime);

    return typeof token === "string" ? token : null;
  };

  const memo: TokenSource = () => {
    const held = realtime.accessTokenValue;

    if (
      cached !== undefined &&
      now() - cached.at < ttlMs &&
      (held === null || held === cached.token)
    ) {
      return Promise.resolve(cached.token);
    }

    if (inflight === undefined) {
      const started = generation;

      const flight = read()
        .then((token) => {
          if (started === generation) {
            cached = { token, at: now() };
          }

          return token;
        })
        .finally(() => {
          if (inflight === flight) {
            inflight = undefined;
          }
        });

      inflight = flight;
    }

    return inflight;
  };

  realtime.accessToken = memo;

  authOf(client)?.onAuthStateChange(() => {
    generation += 1;
    cached = undefined;
    inflight = undefined;

    // supabase-js's own listener ran first and may have read the memo; read
    // the session again so Realtime holds the current token.
    if (!manualToken(realtime)) {
      realtime.setAuth().catch(() => undefined);
    }
  });
}

type AuthEvents = Pick<SupabaseClient["auth"], "onAuthStateChange">;

/**
 * `client.auth`, unless the client was built with the `accessToken` option, in
 * which case reading `auth` throws.
 */
function authOf(client: object): AuthEvents | undefined {
  if ("accessToken" in client && typeof client.accessToken === "function") {
    return undefined;
  }

  try {
    const auth: unknown = "auth" in client ? client.auth : undefined;

    if (
      typeof auth !== "object" ||
      auth === null ||
      !("onAuthStateChange" in auth) ||
      typeof auth.onAuthStateChange !== "function"
    ) {
      return undefined;
    }

    // SAFETY: an object with onAuthStateChange, as auth-js has.
    return auth as AuthEvents;
  } catch {
    return undefined;
  }
}
