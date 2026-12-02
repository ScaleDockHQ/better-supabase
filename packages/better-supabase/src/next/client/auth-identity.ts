import type { UserChangeSource } from "../../query/user-change.ts";

import { identityKey } from "../../query/user-change.ts";

/**
 * How the caller changed: another user (`user_changed`), a sign-out, a sign-in
 * from signed out, or new claims for the same user (an organization switch, a
 * role change).
 */
export type AuthIdentityChange =
  | "user_changed"
  | "signed_out"
  | "signed_in"
  | "claims_changed";

export interface AuthIdentityEvent {
  readonly change: AuthIdentityChange;
  readonly userId: string | null;
  readonly previousUserId: string | null;
}

export interface AuthIdentityWatchOptions {
  /**
   * The user the page was rendered for, or `null` for a signed-out render. A
   * browser session that differs on its first read reports a change. Without
   * it, the first settled session is the baseline.
   */
  readonly initialUserId?: string | null;
}

/**
 * Calls `onChange` when the caller behind `auth` (`bsb.auth`) changes. A token
 * refresh, a repeated `SIGNED_IN` and a tab regaining focus change nothing, so
 * they report nothing. Returns the function that stops watching.
 *
 * Workaround for supabase/supabase-js#2958 and #2960: auth-js events carry no
 * detail on what changed, so the change is derived from the identity key.
 */
export function watchAuthIdentity(
  auth: UserChangeSource,
  onChange: (event: AuthIdentityEvent) => void,
  options: AuthIdentityWatchOptions = {},
): () => void {
  let userId = options.initialUserId;
  let key: string | null | undefined;

  const check = (): void => {
    const snapshot = auth.current();

    if (snapshot.status === "loading") {
      return;
    }

    const nextUser = snapshot.user?.id ?? null;
    const nextKey = identityKey(snapshot);
    const previousUser = userId;
    const previousKey = key;
    userId = nextUser;
    key = nextKey;

    if (previousUser === undefined) {
      return;
    }

    if (previousUser !== nextUser) {
      onChange({
        change:
          nextUser === null
            ? "signed_out"
            : previousUser === null
              ? "signed_in"
              : "user_changed",
        userId: nextUser,
        previousUserId: previousUser,
      });

      return;
    }

    // The first read after an `initialUserId` has no claims to compare yet.
    if (previousKey !== undefined && previousKey !== nextKey) {
      onChange({
        change: "claims_changed",
        userId: nextUser,
        previousUserId: previousUser,
      });
    }
  };

  check();

  return auth.subscribe(check);
}
