/** The JWT codes: a refreshed token may succeed where these failed. */
export type PostgrestJwtErrorCode = "PGRST301" | "PGRST302" | "PGRST303";

/**
 * Whether PostgREST refused the request's token: the JWT codes PGRST301 to
 * PGRST303, which a refreshed token can fix. PGRST300 is a server setting and
 * is not one of them. Kept apart from `POSTGREST_ERRORS` so the browser
 * client's refresh retry does not ship the whole table.
 */
export function isPostgrestJwtError(error: unknown): boolean {
  if (typeof error !== "object" || error === null || !("code" in error)) {
    return false;
  }

  const { code } = error;

  return code === "PGRST301" || code === "PGRST302" || code === "PGRST303";
}
