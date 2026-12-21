import type { SessionSnapshot } from "../auth/snapshot.ts";
import type { AuthorizationHooks } from "../core/contracts/authorization-hooks.ts";

import { userSessionTags } from "../server/cache-tags.ts";
import { invalidateAll, sessionIdTag } from "./cache.ts";

export { userSessionTags } from "../server/cache-tags.ts";

/**
 * Drops the caller's own cached entries and evicts them from the version cache.
 * Only the caller's verified snapshot decides whose, so the action is safe to
 * expose.
 */
export async function refreshCallerCache(
  snapshot: SessionSnapshot | null,
  server: {
    readonly authorization: AuthorizationHooks | undefined;
    evictSession(userId: string): Promise<void>;
  },
): Promise<void> {
  if (!snapshot) {
    return;
  }

  invalidateAll([
    ...userSessionTags(server.authorization, snapshot.userId),
    ...(snapshot.sessionId === null ? [] : [sessionIdTag(snapshot.sessionId)]),
  ]);
  await server.evictSession(snapshot.userId);
}

/**
 * `bsb.evictSession`: expires the user's session tags and `tags`, then evicts
 * the user from the server's verified sessions.
 */
export function sessionEviction(
  invalidate: (tags: readonly string[]) => void | Promise<void>,
  userTags: (userId: string) => readonly string[],
  server: { evictSession(userId: string): Promise<void> },
): (
  userId: string,
  options?: { readonly tags?: readonly string[] },
) => Promise<void> {
  return async (userId, options = {}) => {
    await invalidate([...userTags(userId), ...(options.tags ?? [])]);
    await server.evictSession(userId);
  };
}
