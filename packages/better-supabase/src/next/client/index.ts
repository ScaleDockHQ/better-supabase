"use client";

import { useRouter } from "next/navigation.js";
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
} from "react";

import type { SessionStatusBody } from "../../server/session-status.ts";
import type { AuthIdentityEvent, AuthIdentitySource } from "./auth-identity.ts";
import type {
  SessionWatchEvent,
  SessionWatchOptions,
} from "./session-watch.ts";

import { watchAuthIdentity } from "./auth-identity.ts";
import { watchSession } from "./session-watch.ts";

export { watchAuthIdentity } from "./auth-identity.ts";

export { authSnapshotOf, createAuthStore } from "../../client/auth-store.ts";

export type {
  AuthSnapshot,
  AuthStore,
  AuthStoreClient,
  AuthStoreOptions,
  AuthUser,
  ClientAuth,
} from "../../client/auth-store.ts";

export type {
  AuthIdentityChange,
  AuthIdentityEvent,
  AuthIdentitySource,
  AuthIdentityWatchOptions,
} from "./auth-identity.ts";

export { watchSession } from "./session-watch.ts";

export type {
  SessionChangeReason,
  SessionWatchEvent,
  SessionWatcher,
  SessionWatchOptions,
} from "./session-watch.ts";

export type {
  SessionStatusBody,
  SessionWatchStatus,
} from "../../server/session-status.ts";

/** The `push` and `refresh` `useSessionChange` needs; next-intl's router fits. */
export interface SessionChangeRouter {
  push(href: string): void;
  refresh(): void;
}

/** The part of a supabase-js client `refreshToken` calls, e.g. `useSupabase()`. */
export interface TokenRefresher {
  readonly auth: {
    refreshSession(): Promise<{ readonly error: Error | null }>;
  };
}

export interface SessionChangeOptions {
  /**
   * Refresh the browser's access token first, so the server reads the new
   * claims (an organization switch, a new membership) from the cookie.
   */
  readonly refreshToken?: TokenRefresher;
}

/**
 * After a session change, expire the server cache (`changed`), navigate, then
 * refresh the client router. `refresh()` in a Server Action leaves prefetched
 * private App Shells, so `router.push` alone shows the old session. Pass a
 * next-intl (or other) router when `push` must keep the locale prefix.
 *
 * ```ts
 * const switched = useSessionChange(sessionChanged, router, {
 *   refreshToken: useSupabase(),
 * });
 * await switched("/dashboard");
 * ```
 */
export function useSessionChange(
  changed: () => Promise<void>,
  router?: SessionChangeRouter,
  options: SessionChangeOptions = {},
): (to?: string) => Promise<void> {
  const nextRouter = useRouter();
  const used = router ?? nextRouter;
  const refresher = options.refreshToken;

  return useCallback(
    async (to?: string): Promise<void> => {
      if (refresher) {
        const { error } = await refresher.auth.refreshSession();

        if (error) {
          throw error;
        }
      }

      await changed();

      if (to !== undefined) {
        used.push(to);
      }

      used.refresh();
    },
    [changed, used, refresher],
  );
}

export interface UseSessionWatchOptions extends SessionWatchOptions {
  /**
   * Replaces the default reaction. By default an ended, banned or signed-out
   * session loads `redirect` (or the current page, which the proxy then sends
   * to sign-in) as a full document load, and a claims change refreshes the
   * router so Server Components render with the new claims.
   */
  readonly onChange?: (event: SessionWatchEvent) => void;
  /**
   * Replaces the default reaction to a session that ended, a banned user or a
   * sign-out (not a claims change, which still refreshes the router), for
   * example to show a dialog before sending the user to `redirect`. Ignored
   * when `onChange` is set.
   */
  readonly onEnded?: (event: SessionWatchEvent) => void;
  /** Where an ended session goes. Defaults to reloading the current page. */
  readonly redirect?: string;
  /** The router a claims change refreshes. Defaults to Next.js's. */
  readonly router?: Pick<SessionChangeRouter, "refresh">;
  /** Pauses the watch, e.g. on pages without a session. */
  readonly enabled?: boolean;
}

/**
 * Watches the session of an app that keeps it in httpOnly cookies, without a
 * browser Supabase client: it asks `sessionStatusRoute` on focus, when the tab
 * becomes visible and on an interval, and reacts when Auth ended the session,
 * banned the user, the user signed out, or the claims or support target
 * changed. Other tabs of the app hear each change through a `BroadcastChannel`.
 * Returns the last answer.
 *
 * ```tsx
 * useSessionWatch({ url: "/api/session-status", redirect: "/sign-in" });
 * ```
 */
export function useSessionWatch(
  options: UseSessionWatchOptions = {},
): SessionStatusBody | undefined {
  const nextRouter = useRouter();
  const [last, setLast] = useState<SessionStatusBody | undefined>(undefined);
  const latest = useRef({ options, router: options.router ?? nextRouter });
  useLayoutEffect(() => {
    latest.current = { options, router: options.router ?? nextRouter };
  });
  const { url, intervalMs, channel, fingerprint } = options;
  const enabled = options.enabled ?? true;

  useEffect(() => {
    if (!enabled) {
      return;
    }

    const watcher = watchSession(
      (event) => {
        const current = latest.current;

        if (current.options.onChange) {
          current.options.onChange(event);

          return;
        }

        if (event.reason === "claims_changed") {
          current.router.refresh();

          return;
        }

        if (current.options.onEnded) {
          current.options.onEnded(event);

          return;
        }

        window.location.assign(
          current.options.redirect ?? window.location.href,
        );
      },
      {
        ...(url === undefined ? {} : { url }),
        ...(intervalMs === undefined ? {} : { intervalMs }),
        ...(channel === undefined ? {} : { channel }),
        ...(fingerprint === undefined ? {} : { fingerprint }),
        ...(latest.current.options.fetch
          ? { fetch: latest.current.options.fetch }
          : {}),
        onStatus: setLast,
      },
    );

    return () => {
      watcher.stop();
    };
  }, [enabled, url, intervalMs, channel, fingerprint]);

  return last;
}

export interface UseAuthRouterOptions {
  /**
   * Replaces the default reaction. By default another user or a sign-out loads
   * `redirect` (or the current page) as a full document load, which drops the
   * previous user's client state, and a sign-in or a claims change refreshes
   * the router so Server Components render for the new caller.
   */
  readonly onChange?: (event: AuthIdentityEvent) => void;
  /** Where a user change or sign-out goes. Defaults to the current page. */
  readonly redirect?: string;
  /** The router a sign-in or claims change refreshes. Defaults to Next.js's. */
  readonly router?: Pick<SessionChangeRouter, "refresh">;
  /** The user the server rendered the page for; see `watchAuthIdentity`. */
  readonly initialUserId?: string | null;
  /** Pauses the watch. */
  readonly enabled?: boolean;
}

/**
 * Keeps the Next.js router in step with a browser client's session
 * (`bsb.auth`): another user or a sign-out reloads the page, and a sign-in or
 * new claims refresh the router. A token refresh or a repeated `SIGNED_IN` does
 * neither. With `bindClient`'s `watchStorage` (on by default), a cookie the
 * server rotated or cleared is noticed when the tab becomes visible.
 *
 * ```tsx
 * useAuthRouter(bsb.auth, { redirect: "/sign-in" });
 * ```
 */
export function useAuthRouter(
  auth: AuthIdentitySource,
  options: UseAuthRouterOptions = {},
): void {
  const nextRouter = useRouter();
  const latest = useRef({ options, router: options.router ?? nextRouter });
  useLayoutEffect(() => {
    latest.current = { options, router: options.router ?? nextRouter };
  });
  const enabled = options.enabled ?? true;
  const { initialUserId } = options;

  useEffect(() => {
    if (!enabled) {
      return;
    }

    return watchAuthIdentity(
      auth,
      (event) => {
        const current = latest.current;

        if (current.options.onChange) {
          current.options.onChange(event);

          return;
        }

        switch (event.change) {
          case "signed_in":
          case "claims_changed": {
            current.router.refresh();

            return;
          }

          case "signed_out":
          case "user_changed": {
            window.location.assign(
              current.options.redirect ?? window.location.href,
            );

            return;
          }

          default: {
            const unknown: never = event.change;
            throw new Error(`Unknown auth change ${String(unknown)}`);
          }
        }
      },
      initialUserId === undefined ? {} : { initialUserId },
    );
  }, [auth, enabled, initialUserId]);
}
