import { safeRedirectPath } from "../auth/safe-redirect.ts";

/**
 * Where to send the user after signing in: the `next` value of the search
 * params (a `URLSearchParams`, a page's `searchParams` object or a request)
 * when it is a same-origin path, else `fallback`.
 *
 * ```ts
 * redirect(postAuthPath(await searchParams, "/dashboard"));
 * ```
 */
export function postAuthPath(
  source:
    | Request
    | URLSearchParams
    | Readonly<Record<string, string | readonly string[] | undefined>>,
  fallback: string,
): string {
  if (source instanceof Request) {
    return safeRedirectPath(
      new URL(source.url).searchParams.get("next"),
      fallback,
    );
  }

  if (source instanceof URLSearchParams) {
    return safeRedirectPath(source.get("next"), fallback);
  }

  const next = source["next"];

  return safeRedirectPath(
    typeof next === "string" ? next : next?.[0],
    fallback,
  );
}
