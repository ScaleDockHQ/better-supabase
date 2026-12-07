/** A PostgREST code `POSTGREST_ERRORS` lists. */
export type PostgrestErrorCode =
  | "PGRST000"
  | "PGRST001"
  | "PGRST002"
  | "PGRST003"
  | "PGRST103"
  | "PGRST116"
  | "PGRST200"
  | "PGRST202"
  | "PGRST204"
  | "PGRST205"
  | "PGRST300"
  | "PGRST301"
  | "PGRST302"
  | "PGRST303";

/** What a code says, and the HTTP status PostgREST answers it with. */
export interface PostgrestErrorInfo {
  readonly status: number;
  readonly meaning:
    | "connection"
    | "pool_timeout"
    | "range"
    | "singular"
    | "relationship"
    | "function_missing"
    | "column_missing"
    | "table_missing"
    | "jwt";
}

/**
 * PostgREST's own error codes (`PGRST...`) that callers branch on, with the
 * HTTP status PostgREST answers them with. postgrest-js types `code` as a plain
 * string and exports no list (supabase/supabase-js#1905 added only the
 * `success` discriminator), so each consumer used to match strings by hand.
 * Source: the PostgREST 14 error reference.
 */
export const POSTGREST_ERRORS: Readonly<
  Record<PostgrestErrorCode, PostgrestErrorInfo>
> = Object.freeze({
  /** The database could not be reached. */
  PGRST000: { status: 503, meaning: "connection" },
  /** The connection to the database failed. */
  PGRST001: { status: 503, meaning: "connection" },
  /** The schema cache could not be built. */
  PGRST002: { status: 503, meaning: "connection" },
  /** No pool connection was free within the acquire timeout. */
  PGRST003: { status: 504, meaning: "pool_timeout" },
  /** The requested range starts past the last row (`count` gives the total). */
  PGRST103: { status: 416, meaning: "range" },
  /** A single-row request found no row or more than one. */
  PGRST116: { status: 406, meaning: "singular" },
  /** A relationship named in `select` does not exist. */
  PGRST200: { status: 400, meaning: "relationship" },
  /** The function is not in the schema cache. */
  PGRST202: { status: 404, meaning: "function_missing" },
  /** A column is not in the schema cache. */
  PGRST204: { status: 400, meaning: "column_missing" },
  /** The table or view is not in the schema cache. */
  PGRST205: { status: 404, meaning: "table_missing" },
  /** The server has no JWT secret or key set. */
  PGRST300: { status: 500, meaning: "jwt" },
  /** The JWT could not be decoded or its signature is invalid. */
  PGRST301: { status: 401, meaning: "jwt" },
  /** The request has no token and the anonymous role is off. */
  PGRST302: { status: 401, meaning: "jwt" },
  /** A JWT claim failed validation, such as an expired `exp`. */
  PGRST303: { status: 401, meaning: "jwt" },
});

/** The JWT codes: a refreshed token may succeed where these failed. */
export type PostgrestJwtErrorCode = "PGRST301" | "PGRST302" | "PGRST303";

/** Whether `code` is one of the codes `POSTGREST_ERRORS` lists. */
export function isPostgrestErrorCode(
  code: unknown,
): code is PostgrestErrorCode {
  return typeof code === "string" && Object.hasOwn(POSTGREST_ERRORS, code);
}

/**
 * The listed PostgREST code of an error: a postgrest-js `PostgrestError`, a
 * `DbError`, a response body, or anything else with a `code`.
 */
export function postgrestErrorCode(
  error: unknown,
): PostgrestErrorCode | undefined {
  if (typeof error !== "object" || error === null || !("code" in error)) {
    return undefined;
  }

  return isPostgrestErrorCode(error.code) ? error.code : undefined;
}

/**
 * Whether PostgREST refused the request's token: the JWT codes PGRST301 to
 * PGRST303, which a refreshed token can fix. PGRST300 is a server setting and
 * is not one of them.
 */
export function isPostgrestJwtError(error: unknown): boolean {
  const code = postgrestErrorCode(error);

  return code === "PGRST301" || code === "PGRST302" || code === "PGRST303";
}
