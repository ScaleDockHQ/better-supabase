import type { PostgrestError } from "@supabase/postgrest-js";

export { isPostgrestJwtError } from "./postgrest-jwt.ts";

export type { PostgrestJwtErrorCode } from "./postgrest-jwt.ts";

/**
 * PostgREST's own error codes that callers branch on, from the PostgREST 14
 * error reference. postgrest-js types `PostgrestError.code` as a plain string
 * and exports no list of codes.
 *
 * Workaround for supabase/supabase-js#3028: once PR #3029 ships a typed
 * `PostgrestError.code` and an `isPostgrestError` guard, re-export its
 * `PostgrestErrorCode` and remove this list. The name matches it.
 */
export const POSTGREST_ERROR_CODES = [
  "PGRST000",
  "PGRST001",
  "PGRST002",
  "PGRST003",
  "PGRST103",
  "PGRST116",
  "PGRST200",
  "PGRST202",
  "PGRST204",
  "PGRST205",
  "PGRST300",
  "PGRST301",
  "PGRST302",
  "PGRST303",
] as const;

/** A code in `POSTGREST_ERROR_CODES`. */
export type PostgrestErrorCode = (typeof POSTGREST_ERROR_CODES)[number];

const codes: ReadonlySet<string> = new Set(POSTGREST_ERROR_CODES);

/** Whether `code` is one of `POSTGREST_ERROR_CODES`. */
export function isPostgrestErrorCode(code: string): code is PostgrestErrorCode {
  return codes.has(code);
}

/** The listed PostgREST code of a postgrest-js `PostgrestError`, if any. */
export function postgrestErrorCode(
  error: Pick<PostgrestError, "code"> | null | undefined,
): PostgrestErrorCode | undefined {
  return error && isPostgrestErrorCode(error.code) ? error.code : undefined;
}
