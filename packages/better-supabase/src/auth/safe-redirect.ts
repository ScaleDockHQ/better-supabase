/**
 * The redirect guard on its own, so the proxy entry (`postAuthPath`) reaches it
 * without the sign-in helpers and their `@supabase/supabase-js` import.
 */

/** Matches a same-origin path. Browsers read `/\host` like `//host`. */
const SAME_ORIGIN_PATH = /^\/(?![/\\])/;

/** Control characters and spaces, which some browsers strip before parsing. */
function hasUnsafe(path: string): boolean {
  for (const char of path) {
    const code = char.codePointAt(0) ?? 0;

    if (code <= 0x20 || code === 0x7f) {
      return true;
    }
  }

  return false;
}

/**
 * `next` when it is a same-origin path (`/dashboard?tab=1`), else `fallback`.
 * Use it on any `?next=` or `redirectTo` value a request carries, so the value
 * can't send the user to another origin.
 */
export function safeRedirectPath(
  next: string | null | undefined,
  fallback: string,
): string {
  return next && SAME_ORIGIN_PATH.test(next) && !hasUnsafe(next)
    ? next
    : fallback;
}
