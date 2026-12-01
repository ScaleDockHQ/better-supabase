import { decodeJwtPayload } from "../core/base64.ts";

/**
 * How long a channel stays joined after its last subscriber leaves, by default.
 * React's `<Activity>` hides and shows a subtree, and Strict Mode mounts
 * effects twice: both leave and join again within this window.
 */
export const DEFAULT_LINGER_MS = 3000;

/**
 * Who the client's Realtime token belongs to: its `sub`, or `null` without a
 * user token. A lingering channel is reused only for the same subject, so a
 * subscribe after a sign-in or sign-out joins with the new token.
 */
export function realtimeSubject(realtime: object): string | null {
  const token =
    "accessTokenValue" in realtime ? realtime.accessTokenValue : undefined;

  if (typeof token !== "string" || token === "") {
    return null;
  }

  const sub = decodeJwtPayload(token)?.["sub"];

  return typeof sub === "string" ? sub : null;
}
