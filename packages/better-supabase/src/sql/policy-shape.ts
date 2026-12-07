/**
 * The index-friendly shape of a set membership test inside a row level security
 * policy (ADR 1301).
 *
 * Postgres never pulls a sublink in a policy up into a join, because policy
 * quals are security quals. `col in (select f())` therefore stays a hashed
 * SubPlan that filters every row the scan reads, and no index on `col` can
 * narrow the scan. `col = any(array(select f()))` runs `f()` once as an
 * InitPlan, and its result becomes an index condition on `col`. On Postgres 17
 * with 500,000 rows over 200 tenants, an unfiltered count as a member of one
 * tenant read 24,165 buffers in 35 ms with the first form and 2,518 buffers in
 * 0.8 ms with the second. The two forms return the same rows: both are false
 * for an empty set and null for a null `col`.
 */

const IDENT = String.raw`(?:"(?:[^"]|"")+"|[a-z_][\w$]*)`;

/** A column, optionally qualified by a table alias or a schema and table. */
const OPERAND = String.raw`(?:${IDENT}\s*\.\s*){0,2}${IDENT}`;

/** A literal or a group without a nested sub-select, inside call arguments. */
const ARGUMENT = String.raw`(?:[^()']|'(?:[^']|'')*'|\((?:[^()']|'(?:[^']|'')*')*\))*`;

/** `schema.fn(args)`: one set-returning call, no `from`, no alias. */
const SET_CALL = String.raw`(?:${IDENT}\s*\.\s*)?${IDENT}\s*\(${ARGUMENT}\)`;

const SET_MEMBERSHIP = new RegExp(
  String.raw`(?<![\w."$])(${OPERAND})\s+in\s+\(\s*select\s+(${SET_CALL})(?:\s+as\s+${IDENT})?\s*\)`,
  "gi",
);

const ARRAY_MEMBERSHIP = new RegExp(
  String.raw`(?<![\w."$])(${OPERAND})\s*=\s*any\s*\(\s*array\s*\(\s*select\s+(${SET_CALL})(?:\s+as\s+${IDENT})?\s*\)\s*\)`,
  "gi",
);

/** Words that can stand before `in` and are not a column. */
const NOT_A_COLUMN = new Set(["not", "and", "or", "when", "then", "else"]);

/** One `col in (select fn(...))` found in a policy expression. */
export interface SetMembership {
  /** The column, as written. */
  readonly column: string;
  /** The set-returning call, as written. */
  readonly call: string;
  /** Where the match starts in the expression. */
  readonly index: number;
  /** The text that matched. */
  readonly text: string;
}

/**
 * Each `col in (select fn(...))` in `expression` whose sub-select is a single
 * function call. A sub-select with `from`, a cast or a `where` is left out: the
 * rewrite would not keep its meaning.
 */
export function setMemberships(expression: string): SetMembership[] {
  return [...expression.matchAll(SET_MEMBERSHIP)].flatMap((match) => {
    const column = match[1]!;

    if (NOT_A_COLUMN.has(column.toLowerCase())) {
      return [];
    }

    return [{ column, call: match[2]!, index: match.index, text: match[0] }];
  });
}

/**
 * Each `col = any(array(select fn(...)))` in `expression`. The form is fast
 * only when an index leads with `col`: without one, Postgres compares every row
 * with each element of the array, which is slower than the hashed `in (select
 * ...)` once the set has more than a few ids.
 */
export function arrayMemberships(expression: string): SetMembership[] {
  return [...expression.matchAll(ARRAY_MEMBERSHIP)].map((match) => ({
    column: match[1]!,
    call: match[2]!,
    index: match.index,
    text: match[0],
  }));
}

/**
 * `expression` with every `col in (select fn(...))` written as `col =
 * any(array(select fn(...)))`. The rest of the text is unchanged.
 */
export function indexFriendlyPolicy(expression: string): string {
  return expression.replaceAll(
    SET_MEMBERSHIP,
    (found, column: string, call: string) =>
      NOT_A_COLUMN.has(column.toLowerCase())
        ? found
        : `${column} = any(array(select ${call}))`,
  );
}
