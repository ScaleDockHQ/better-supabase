import type { BlockSqlLayout } from "./module-types.ts";

/** The first Postgres major with `uuidv7()`. */
const UUIDV7_MAJOR = 18;

const RANDOM_ID =
  /(\buuid(?: not null)? primary key default )gen_random_uuid\(\)/g;

/**
 * `sql` with time-ordered ids on a Postgres that has `uuidv7()`, so new rows
 * append to the primary key index instead of landing at random. Only primary
 * keys change: a claim, token or nonce must not tell when it was made.
 */
export const withIdDefaults = (sql: string, layout: BlockSqlLayout): string =>
  (layout.postgresMajor ?? 0) >= UUIDV7_MAJOR
    ? sql.replaceAll(RANDOM_ID, "$1uuidv7()")
    : sql;
