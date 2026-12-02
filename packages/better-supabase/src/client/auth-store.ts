import type { Session, SupabaseClient } from "@supabase/supabase-js";

import { decodeJwtPayload } from "../core/base64.ts";
import { pageDocument } from "../core/page-document.ts";
import { identityKey } from "../query/user-change.ts";

export interface AuthUser {
  readonly id: string;
  readonly email?: string;
  readonly role?: string;
}

/**
 * What the UI needs to know. Claims are decoded, not verified: RLS enforces
 * access. A token refresh that changes only `exp`, `iat`, `nbf` or `jti` keeps
 * the previous snapshot, so read expiry from the session, not here.
 */
export type AuthSnapshot =
  | { readonly status: "loading"; readonly user: null; readonly claims: null }
  | {
      readonly status: "signed-out";
      readonly user: null;
      readonly claims: null;
    }
  | {
      readonly status: "signed-in";
      readonly user: AuthUser;
      readonly claims: Readonly<Record<string, unknown>>;
    };

export interface ClientAuth {
  readonly current: () => AuthSnapshot;
  /** `useSyncExternalStore`-compatible. */
  readonly subscribe: (listener: () => void) => () => void;
}

/** A `ClientAuth` you created yourself; `dispose` stops following the client. */
export interface AuthStore extends ClientAuth {
  /**
   * The access token of the last signed-in session this store saw, refreshes
   * included. It stays after a sign-out, so a `signed_out` handler can still
   * ask the server why the session ended; a later sign-in replaces it.
   */
  readonly lastAccessToken: () => string | null;
  readonly dispose: () => void;
}

/** The part of `supabase.auth` the store reads. */
export type AuthStoreClient = Pick<
  SupabaseClient["auth"],
  "getSession" | "onAuthStateChange"
>;

export interface AuthStoreOptions {
  /**
   * Reads the stored session again when the tab becomes visible, so a cookie
   * the server rotated or cleared (another tab, a Server Action, the proxy)
   * reaches the store without a reload. auth-js re-reads storage then too, but
   * reports nothing when the session is gone. Defaults to `true` in browsers.
   * Workaround for supabase/ssr#333.
   */
  readonly watchStorage?: boolean;
}

const LOADING: AuthSnapshot = { status: "loading", user: null, claims: null };

const SIGNED_OUT: AuthSnapshot = {
  status: "signed-out",
  user: null,
  claims: null,
};

const text = (value: unknown): string | undefined =>
  typeof value === "string" && value !== "" ? value : undefined;

/**
 * `session.user`, or `undefined` when auth-js put its placeholder there: with
 * `tokens-only` cookies and no user in `userStorage`, reading `id` throws.
 */
function storedUser(session: Session): Session["user"] | undefined {
  try {
    return typeof session.user.id === "string" ? session.user : undefined;
  } catch {
    return undefined;
  }
}

/** The snapshot of a session; signed out without a user id. */
export function authSnapshotOf(session: Session | null): AuthSnapshot {
  if (!session) {
    return SIGNED_OUT;
  }

  const claims = decodeJwtPayload(session.access_token) ?? {};
  const stored = storedUser(session);
  const id = text(claims["sub"]) ?? stored?.id;

  if (id === undefined) {
    return SIGNED_OUT;
  }

  const email = text(claims["email"]) ?? text(stored?.email);
  const role = text(claims["role"]) ?? text(stored?.role);

  return {
    status: "signed-in",
    user: { id, ...(email ? { email } : {}), ...(role ? { role } : {}) },
    claims,
  };
}

/**
 * An auth store over a supabase-js `auth` client you created yourself, for
 * `useAuthRouter`, `watchAuthIdentity` or `useSyncExternalStore`, without
 * `bindClient` and its schema. It starts `loading`, follows
 * `onAuthStateChange`, and notifies only when the caller or their claims
 * change: a token refresh keeps the snapshot. `bindClient` builds its `auth`
 * with it.
 *
 * ```ts
 * const auth = createAuthStore(supabase.auth);
 * useAuthRouter(auth, { redirect: "/sign-in" });
 * ```
 */
export function createAuthStore(
  auth: AuthStoreClient,
  options: AuthStoreOptions = {},
): AuthStore {
  let snapshot: AuthSnapshot = LOADING;
  let accessToken: string | null = null;
  const listeners = new Set<() => void>();

  const onChange = (_event: unknown, session: Session | null): void => {
    if (session) {
      accessToken = session.access_token;
    }

    const next = authSnapshotOf(session);

    // A refresh only moves the time claims: keeping the snapshot spares every
    // consumer a render once an hour.
    if (
      next.status === snapshot.status &&
      identityKey(next) === identityKey(snapshot)
    ) {
      return;
    }

    snapshot = next;

    for (const listener of listeners) {
      listener();
    }
  };

  const subscription = auth.onAuthStateChange(onChange);
  const page = (options.watchStorage ?? true) ? pageDocument() : undefined;

  const reread = (): void => {
    if (page?.visibilityState === "hidden") {
      return;
    }

    auth.getSession().then(
      ({ data }) => {
        onChange("STORAGE", data.session);
      },
      () => undefined,
    );
  };

  page?.addEventListener("visibilitychange", reread);

  return {
    current: () => snapshot,
    subscribe: (listener) => {
      listeners.add(listener);

      return () => {
        listeners.delete(listener);
      };
    },
    lastAccessToken: () => accessToken,
    dispose: () => {
      subscription.data.subscription.unsubscribe();
      page?.removeEventListener("visibilitychange", reread);
      listeners.clear();
    },
  };
}

/** A store that never changes, for a client built without the auth module. */
export function signedOutAuthStore(): AuthStore {
  return {
    current: () => SIGNED_OUT,
    subscribe: () => () => undefined,
    lastAccessToken: () => null,
    dispose: () => undefined,
  };
}
