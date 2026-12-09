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

const NOT_WORD = /\bnot\b/gi;

/** Where the group that opens at `open` closes, or the end of `text`. */
function groupEnd(text: string, open: number): number {
  let depth = 0;

  for (let at = open; at < text.length; at += 1) {
    const char = text[at];

    if (char === "'") {
      at = text.indexOf("'", at + 1);

      if (at === -1) {
        return text.length;
      }
    } else if (char === "(") {
      depth += 1;
    } else if (char === ")") {
      depth -= 1;

      if (depth === 0) {
        return at;
      }
    }
  }

  return text.length;
}

/**
 * Where the operand of a `not` that ends at `from` stops: its parenthesized
 * group, or, for a bare operand, the next `and`, `or` or closing parenthesis at
 * its own depth (`not` binds looser than `in`).
 */
function notScope(text: string, from: number): number {
  const rest = text.slice(from);
  const lead = rest.length - rest.trimStart().length;

  if (rest[lead] === "(") {
    return groupEnd(text, from + lead);
  }

  let depth = 0;

  for (let at = from; at < text.length; at += 1) {
    const char = text[at];

    if (char === "(") {
      depth += 1;
    } else if (char === ")") {
      if (depth === 0) {
        return at;
      }

      depth -= 1;
    } else if (
      depth === 0 &&
      /^(?:and|or)\b/i.test(text.slice(at)) &&
      /\W/.test(text[at - 1] ?? " ")
    ) {
      return at;
    }
  }

  return text.length;
}

/**
 * Whether the test at `index` sits under a `not`, as Postgres stores `col not
 * in (...)`: `(NOT (col IN (...)))`. A negated test reads every row in either
 * form, and the array rewrite would not help it.
 */
function negated(text: string, index: number): boolean {
  for (const match of text.slice(0, index).matchAll(NOT_WORD)) {
    const after = match.index + match[0].length;

    if (index < notScope(text, after)) {
      return true;
    }
  }

  return false;
}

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
 * rewrite would not keep its meaning. A test under a `not` is left out too: no
 * index narrows a negated set test in either form.
 */
export function setMemberships(expression: string): SetMembership[] {
  return [...expression.matchAll(SET_MEMBERSHIP)].flatMap((match) => {
    const column = match[1]!;

    if (
      NOT_A_COLUMN.has(column.toLowerCase()) ||
      negated(expression, match.index)
    ) {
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
    (found, column: string, call: string, offset: number) =>
      NOT_A_COLUMN.has(column.toLowerCase()) || negated(expression, offset)
        ? found
        : `${column} = any(array(select ${call}))`,
  );
}

/** `schema.table` with quotes dropped and lowercased, `public` when unqualified. */
const tableKey = (name: string): string => {
  const plain = name.replaceAll('"', "").toLowerCase();

  return plain.includes(".") ? plain : `public.${plain}`;
};

const unquoted = (name: string): string =>
  name
    .trim()
    .replace(/^"(.*)"$/s, "$1")
    .replaceAll('""', '"');

const POLICY = /\bcreate\s+policy\s+\S+\s+on\s+([\w."$]+)[\s\S]*?;/gi;

const INDEX =
  /\bcreate\s+(?:unique\s+)?index\s+(?:concurrently\s+)?(?:if\s+not\s+exists\s+)?\S+\s+on\s+(?:only\s+)?([\w."$]+)\s+(?:using\s+btree\s*)?\(\s*("(?:[^"]|"")+"|[\w$]+)\s*[,)]/gi;

const CREATE_TABLE =
  /\bcreate\s+(?:unlogged\s+)?table\s+(?:if\s+not\s+exists\s+)?([\w."$]+)\s*\(([^;]*)\)\s*;/gi;

const TABLE_KEY =
  /\b(?:primary\s+key|unique(?:\s+nulls\s+(?:not\s+)?distinct)?)\s*\(\s*("(?:[^"]|"")+"|[\w$]+)/gi;

const COLUMN_KEY =
  /^\s*("(?:[^"]|"")+"|[\w$]+)\s+[^,\n]*?\b(?:primary\s+key|unique)\b(?!\s*\()/gim;

const ALTER_KEY =
  /\balter\s+table\s+(?:if\s+exists\s+)?(?:only\s+)?([\w."$]+)\s+add\s+(?:constraint\s+\S+\s+)?(?:primary\s+key|unique(?:\s+nulls\s+(?:not\s+)?distinct)?)\s*\(\s*("(?:[^"]|"")+"|[\w$]+)/gi;

/**
 * The first column of each primary key and unique constraint in `sql`, as
 * `[table, column]`. Postgres backs each with a btree index that leads with
 * that column.
 */
function keyColumns(sql: string): [string, string][] {
  const found: [string, string][] = [];

  for (const [, table, body] of sql.matchAll(CREATE_TABLE)) {
    for (const [, column] of body!.matchAll(TABLE_KEY)) {
      found.push([table!, column!]);
    }

    for (const [, column] of body!.matchAll(COLUMN_KEY)) {
      found.push([table!, column!]);
    }
  }

  for (const [, table, column] of sql.matchAll(ALTER_KEY)) {
    found.push([table!, column!]);
  }

  return found;
}

/**
 * `sql` with each `col = any(array(select fn()))` on an app table written back
 * as `col in (select fn())` when no index leads with `col`: neither one in
 * `ownIndexes` nor one `indexSql` (by default `sql`) creates. Without that
 * index the array form compares every row with each element and is slower than
 * the hashed `in` (ADR 1301, doctor BS247). Tables the blocks create always
 * have the index.
 */
export function withoutUnindexedArrays(
  sql: string,
  appTables: Iterable<string>,
  ownIndexes: Readonly<
    Record<string, readonly { readonly columns: readonly string[] }[]>
  > = {},
  indexSql: string = sql,
): string {
  const apps = new Set([...appTables].map(tableKey));

  if (apps.size === 0) {
    return sql;
  }

  const leads = new Set<string>();

  for (const [table, indexes] of Object.entries(ownIndexes)) {
    for (const index of indexes) {
      const [first] = index.columns;

      if (first !== undefined) {
        leads.add(`${tableKey(table)}:${first.toLowerCase()}`);
      }
    }
  }

  for (const match of indexSql.matchAll(INDEX)) {
    leads.add(`${tableKey(match[1]!)}:${unquoted(match[2]!).toLowerCase()}`);
  }

  for (const [table, column] of keyColumns(indexSql)) {
    leads.add(`${tableKey(table)}:${unquoted(column).toLowerCase()}`);
  }

  return sql.replaceAll(POLICY, (statement, target: string) => {
    const table = tableKey(target);

    if (!apps.has(table)) {
      return statement;
    }

    const name = table.split(".").at(-1)!;

    return statement.replaceAll(
      ARRAY_MEMBERSHIP,
      (found, column: string, call: string) => {
        const parts = column.split(".").map(unquoted);
        const own = parts.length === 1 || parts.at(-2)!.toLowerCase() === name;
        const key = `${table}:${parts.at(-1)!.toLowerCase()}`;

        return own && !leads.has(key) ? `${column} in (select ${call})` : found;
      },
    );
  });
}
