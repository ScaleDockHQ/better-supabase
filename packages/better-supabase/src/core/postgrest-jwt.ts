import type { PostgrestError } from "@supabase/postgrest-js";

/** The JWT codes: a refreshed token may succeed where these failed. */
export type PostgrestJwtErrorCode = "PGRST301" | "PGRST302" | "PGRST303";

/**
 * Whether PostgREST refused the request's token: a postgrest-js
 * `PostgrestError` with code PGRST301 to PGRST303, which a refreshed token can
 * fix. PGRST300 is a server setting and is not one of them. Kept apart from
 * `POSTGREST_ERROR_CODES` so the browser client's refresh retry stays small.
 */
export function isPostgrestJwtError(
  error: Pick<PostgrestError, "code"> | null | undefined,
): boolean {
  const code = error?.code;

  return code === "PGRST301" || code === "PGRST302" || code === "PGRST303";
}
