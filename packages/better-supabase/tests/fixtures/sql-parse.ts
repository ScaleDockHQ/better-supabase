import { PgParser } from "@supabase/pg-parser";
import * as fc from "fast-check";

const parser = new PgParser({ version: 17 });

/** The parse tree of one SQL statement, as JSON, or the parser's error. */
export async function parseOne(
  sql: string,
): Promise<{ readonly stmt?: unknown; readonly error?: unknown }> {
  const parsed = await parser.parse(sql);

  if (parsed.error !== undefined) {
    return { error: parsed.error };
  }

  const statements = parsed.tree.stmts ?? [];

  return statements.length === 1
    ? { stmt: statements[0]?.stmt }
    : { error: `${statements.length} statements` };
}

/**
 * Text that tries to leave a quoted literal or identifier: quotes, backslashes,
 * dollar quotes, comments, keywords and any code point. Postgres text can't
 * hold NUL, so the generators leave it out.
 */
const hostile = fc.constantFrom(
  "'",
  "''",
  '"',
  '""',
  "\\",
  "\\'",
  "$$",
  "$a$",
  "E'",
  "--",
  "/*",
  "*/",
  ";",
  " ",
  "\n",
  "select",
  "drop table x;",
  "😀",
  "\u{FFFF}",
  "é",
);

const unit = fc.oneof(
  hostile,
  fc.string({ unit: "binary", minLength: 1, maxLength: 1 }),
);

const noNul = (text: string): boolean => !text.includes("\0");

/** Any SQL string value: empty, hostile, Unicode or long. */
export const sqlText: fc.Arbitrary<string> = fc
  .oneof(
    { weight: 8, arbitrary: fc.string({ unit, maxLength: 20 }) },
    {
      weight: 1,
      arbitrary: fc.string({ unit, minLength: 500, maxLength: 2000 }),
    },
  )
  .filter(noNul);

/**
 * Any identifier Postgres keeps as written: not empty (a zero-length quoted
 * identifier is an error) and at most 63 bytes of UTF-8 (`NAMEDATALEN`; a
 * longer one is truncated).
 */
export const sqlName: fc.Arbitrary<string> = fc
  .oneof(
    fc.string({ unit, minLength: 1, maxLength: 12 }),
    fc.constantFrom(
      "select",
      "user",
      "order",
      "table",
      "all",
      "from",
      "to",
      "public",
      "authenticated",
      "a",
      "Name",
    ),
  )
  .filter((name) => noNul(name) && new TextEncoder().encode(name).length <= 63);
