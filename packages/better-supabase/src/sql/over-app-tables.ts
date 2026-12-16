import type { OwnIndex } from "./layout-types.ts";

import { sqlIdent } from "../core/template.ts";
import {
  closingParen,
  indexStatements,
  NAME,
  normalizedPredicate,
  notNullKeyPredicate,
  qualified,
  splitTopLevel,
  TABLE,
} from "./text-edit.ts";

const TABLE_NAME = String.raw`${NAME}(?:\s*\.\s*${NAME})?`;

/**
 * Comments replaced by spaces, so offsets into `text` stay the same. A `--` or
 * `/*` inside a quoted string or identifier, such as the pattern
 * `'[a-z0-9]{2}--'`, is not a comment. Function bodies are scanned as SQL, so
 * their comments are masked too.
 */
export function maskComments(text: string): string {
  let out = "";
  let at = 0;

  while (at < text.length) {
    const char = text[at];
    let end = at;

    if (text.startsWith("--", at)) {
      end = text.indexOf("\n", at);
      end = end === -1 ? text.length : end;
      out += " ".repeat(end - at);
    } else if (text.startsWith("/*", at)) {
      end = text.indexOf("*/", at + 2);
      end = end === -1 ? text.length : end + 2;
      out += text.slice(at, end).replaceAll(/[^\n]/g, " ");
    } else if (char === "'" || char === '"') {
      end = skipQuoted(text, at);
      out += text.slice(at, end);
    } else {
      end = at + 1;
      out += char;
    }

    at = end;
  }

  return out;
}

/**
 * The name `ctx.col` gives a column of the app's table that the block maps to
 * `null`, so the table's DDL still renders; `withoutUnmappedColumns` drops it.
 */
export const UNMAPPED_COLUMN = "bsb_unmapped:";

const UNMAPPED_DDL = new RegExp(
  String.raw`^[ \t]*(?:alter table [^;\n]* add column if not exists|create (?:unique )?index [^;]*?)[^;]*"${UNMAPPED_COLUMN}[^;]*;\n?`,
  "gim",
);

const UNMAPPED_USE = new RegExp(
  String.raw`"${UNMAPPED_COLUMN}([^".]+)\.([^"]+)"`,
);

/**
 * `sql` without the column additions and indexes for columns of the app's
 * tables that the block maps to `null`. Any other use of such a column throws,
 * since the block needs it.
 */
export function withoutUnmappedColumns(sql: string, instance: string): string {
  const out = sql.replaceAll(UNMAPPED_DDL, "");
  const use = UNMAPPED_USE.exec(out);

  if (use !== null) {
    throw new TypeError(
      `Module "${instance}" needs ${use[1]}.${use[2]}, which blocks.${instance}.columns maps to null`,
    );
  }

  return out;
}

/**
 * The table name `ctx.table` gives a table the block maps to `null` while it
 * runs over the app's tables; `withoutUnmappedTables` drops what builds it.
 */
export const UNMAPPED_TABLE = "bsb_unmapped_table:";

const DOLLAR_TAG = /\$(?:[A-Za-z_]\w*)?\$/y;

/** The end of the quoted or commented text that starts at `at`, or `at`. */
function skipQuoted(sql: string, at: number): number {
  const char = sql[at];

  if (sql.startsWith("--", at)) {
    const end = sql.indexOf("\n", at);

    return end === -1 ? sql.length : end;
  }

  if (sql.startsWith("/*", at)) {
    const end = sql.indexOf("*/", at + 2);

    return end === -1 ? sql.length : end + 2;
  }

  if (char === "'" || char === '"') {
    let end = at + 1;

    while (end < sql.length) {
      if (sql[end] === char && sql[end + 1] === char) {
        end += 2;
      } else if (sql[end] === char) {
        return end + 1;
      } else {
        end += 1;
      }
    }

    return end;
  }

  if (char === "$") {
    DOLLAR_TAG.lastIndex = at;
    const tag = DOLLAR_TAG.exec(sql)?.[0];

    if (tag !== undefined) {
      const end = sql.indexOf(tag, at + tag.length);

      return end === -1 ? sql.length : end + tag.length;
    }
  }

  return at;
}

/** Each statement of `sql` with what precedes it, up to its semicolon. */
/**
 * The comments before a statement that is dropped, such as a module header, or
 * nothing when only whitespace precedes it.
 */
export function leadingComments(statement: string, masked: string): string {
  const lead = statement.slice(0, masked.search(/\S/));

  return lead.trim() === "" ? "" : lead;
}

export function statementSpans(sql: string): [number, number][] {
  const spans: [number, number][] = [];
  let start = 0;
  let at = 0;

  while (at < sql.length) {
    const skipped = skipQuoted(sql, at);

    if (skipped !== at) {
      at = skipped;
    } else if (sql[at] === ";") {
      spans.push([start, at + 1]);
      start = at + 1;
      at += 1;
    } else {
      at += 1;
    }
  }

  return start < sql.length ? [...spans, [start, sql.length]] : spans;
}

const UNMAPPED_TABLE_DDL = new RegExp(
  String.raw`^\s*(?:create\s+(?:unique\s+)?index|create\s+policy|drop\s+policy|create\s+(?:or\s+replace\s+)?trigger|drop\s+trigger|alter\s+table|grant|revoke|comment\s+on|create\s+table\s+(?:if\s+not\s+exists\s+)?\S*${UNMAPPED_TABLE})`,
  "i",
);

const UNMAPPED_TABLE_USE = new RegExp(String.raw`${UNMAPPED_TABLE}(\w+)`);

/**
 * `sql` without the statements that build or change the tables the block maps
 * to `null`. Any other use of such a table throws, since the block needs it.
 */
export function withoutUnmappedTables(sql: string, instance: string): string {
  if (!sql.includes(UNMAPPED_TABLE)) {
    return sql;
  }

  const out = statementSpans(sql)
    .map(([from, to]) => {
      const statement = sql.slice(from, to);
      const masked = maskComments(statement);

      return statement.includes(UNMAPPED_TABLE) &&
        UNMAPPED_TABLE_DDL.test(masked)
        ? leadingComments(statement, masked)
        : statement;
    })
    .join("");

  const use = UNMAPPED_TABLE_USE.exec(out);

  if (use !== null) {
    throw new TypeError(
      `Module "${instance}" needs table "${use[1]}", which blocks.${instance}.tables maps to null`,
    );
  }

  return out;
}

const ALTER_CONSTRAINT = /* @__PURE__ */ new RegExp(
  String.raw`^[ \t]*alter\s+table\s+(?:only\s+)?(${TABLE_NAME})\s+(?:add\s+constraint|drop\s+constraint|validate\s+constraint|alter\s+column)\b[^;]*;[ \t]*\n?`,
  "gim",
);

const REVOKE = /* @__PURE__ */ new RegExp(
  String.raw`^[ \t]*revoke\s[^;]*?\son\s+(?:table\s+)?(${TABLE_NAME})\s+from\b[^;]*;[ \t]*\n?`,
  "gim",
);

const ENSURE_CHECK =
  /^do \$\$\nbegin\n {2}if coalesce\(obj_description\(\(\n\s+select c\.oid from pg_catalog\.pg_constraint c\n\s+where c\.conrelid = '([^']+)'::regclass[\s\S]*?\n\$\$;\n?/gm;

/**
 * `sql` without the statements that would change the data rules or access of
 * the app's tables: checks and other constraints, column alterations and
 * revokes. Columns, RLS, grants, policies, triggers and indexes stay.
 */
export function withoutAppTableEdits(
  sql: string,
  appTables: ReadonlySet<string>,
): string {
  if (appTables.size === 0) {
    return sql;
  }

  const drop = (statement: string, table: string) =>
    appTables.has(qualified(table)) ? "" : statement;

  return sql
    .replaceAll(ALTER_CONSTRAINT, drop)
    .replaceAll(REVOKE, drop)
    .replaceAll(ENSURE_CHECK, drop);
}

const TABLE_PRIVILEGE = /* @__PURE__ */ new RegExp(
  String.raw`^[ \t]*(?:grant|revoke)\s[^;]*?\son\s+(?:table\s+)?(${TABLE_NAME})\s+(?:to|from)\b[^;]*;[ \t]*\n?`,
  "gim",
);

/**
 * `sql` without the grants and revokes on the tables `expose` lists (as
 * `schema.table`). The `grants` module writes their complete privileges, so a
 * module that grants `select` on the whole table can't widen a column list such
 * as `select(*, -note)`, whichever file runs last.
 */
export function withoutExposedGrants(
  sql: string,
  exposed: ReadonlySet<string>,
): string {
  if (exposed.size === 0) {
    return sql;
  }

  return sql.replaceAll(TABLE_PRIVILEGE, (statement, table: string) =>
    exposed.has(qualified(table)) ? "" : statement,
  );
}

/**
 * The relation a DDL statement builds or changes: its table, index, grant,
 * policy, trigger or comment target.
 */
const DDL_TARGETS: readonly RegExp[] = [
  new RegExp(
    String.raw`^\s*create\s+(?:unlogged\s+)?table\s+(?:if\s+not\s+exists\s+)?(${TABLE_NAME})`,
    "i",
  ),
  new RegExp(
    String.raw`^\s*alter\s+table\s+(?:if\s+exists\s+)?(?:only\s+)?(${TABLE_NAME})`,
    "i",
  ),
  new RegExp(
    String.raw`^\s*create\s+(?:unique\s+)?index\s+(?:concurrently\s+)?(?:if\s+not\s+exists\s+)?(?:${NAME}\s+)?on\s+(?:only\s+)?(${TABLE_NAME})`,
    "i",
  ),
  new RegExp(
    String.raw`^\s*(?:grant|revoke)\s[^;]*?\bon\s+(?:table\s+)?(${TABLE_NAME})\s+(?:to|from)\b`,
    "i",
  ),
  new RegExp(
    String.raw`^\s*(?:create|alter|drop)\s+policy\s+(?:if\s+exists\s+)?${NAME}\s+on\s+(${TABLE_NAME})`,
    "i",
  ),
  new RegExp(
    String.raw`^\s*create\s+(?:or\s+replace\s+)?(?:constraint\s+)?trigger\s+${NAME}\s[^;]*?\bon\s+(${TABLE_NAME})`,
    "i",
  ),
  new RegExp(
    String.raw`^\s*drop\s+trigger\s+(?:if\s+exists\s+)?${NAME}\s+on\s+(${TABLE_NAME})`,
    "i",
  ),
  new RegExp(String.raw`^\s*comment\s+on\s+table\s+(${TABLE_NAME})`, "i"),
  new RegExp(
    String.raw`^\s*comment\s+on\s+column\s+(${TABLE_NAME})\s*\.\s*${NAME}`,
    "i",
  ),
];

/**
 * `sql` without the statements that build or change the app's views in `views`
 * (as `schema.view`): their `create table`, columns, constraints, indexes, row
 * level security, grants, revokes, policies, triggers and comments. The
 * functions that read the views stay.
 */
export function overAppViews(sql: string, views: ReadonlySet<string>): string {
  if (views.size === 0) {
    return sql;
  }

  const said = new Set<string>();

  return statementSpans(sql)
    .map(([from, to]) => {
      const statement = sql.slice(from, to);
      const masked = maskComments(statement);

      const target = DDL_TARGETS.map(
        (pattern) => pattern.exec(masked)?.[1],
      ).find((match) => match !== undefined);

      const view = target === undefined ? undefined : qualified(target);

      if (view === undefined || !views.has(view)) {
        return statement;
      }

      const lead = /^\s*/.exec(statement)![0];

      if (said.has(view)) {
        return "";
      }

      said.add(view);

      return `${lead}-- ${view} is the app's view: this block writes only the functions that read it.`;
    })
    .join("");
}

const COLUMN_NAME = /^("(?:[^"]|"")+"|[a-z_][\w$]*)/i;

const TABLE_CONSTRAINT =
  /^(constraint|check|unique|primary|foreign|exclude|like)\b/i;

function unquote(name: string): string {
  return name.startsWith('"') ? name.slice(1, -1).replaceAll('""', '"') : name;
}

/**
 * A column definition as it can be added to a table that has rows: without
 * `primary key` or `unique`, and nullable unless it has a default.
 */
function addable(definition: string): string {
  const column = withoutTopLevel(definition, /\s+primary\s+key\b/gi);
  const unique = withoutTopLevel(column, /\s+unique\b(?!\s*\()/gi);

  const nullable = /\b(?:default|generated)\b/i.test(unique)
    ? unique
    : withoutTopLevel(unique, /\s+not\s+null\b/gi);

  return nullable.replaceAll(/\s+/g, " ").trim();
}

/**
 * `text` without the matches of `pattern` that sit outside parentheses,
 * brackets and quotes, so a `not null` inside a `check (...)` stays.
 */
function withoutTopLevel(text: string, pattern: RegExp): string {
  let depth = 0;
  let quote: string | undefined;
  const depths: number[] = [];

  for (const char of text) {
    if (quote !== undefined) {
      quote = char === quote ? undefined : quote;
    } else if (char === "'" || char === '"') {
      quote = char;
    } else if (char === "(" || char === "[") {
      depth += 1;
    } else if (char === ")" || char === "]") {
      depth -= 1;
    }

    depths.push(quote === undefined ? depth : depth + 1);
  }

  // The patterns have no capture groups, so the offset follows the match.
  return text.replaceAll(pattern, (match: string, offset: number) =>
    depths[offset] === 0 ? "" : match,
  );
}

/**
 * `columns` with each column after the ones its own definition mentions, so an
 * inline check that reads another new column runs once that column exists.
 */
function dependenciesFirst(columns: readonly string[]): string[] {
  const names = columns.map((column) => COLUMN_NAME.exec(column)?.[0] ?? "");
  const ordered: string[] = [];
  const placed = new Set<number>();

  const place = (index: number, trail: ReadonlySet<number>): void => {
    if (placed.has(index) || trail.has(index)) {
      return;
    }

    const next = new Set(trail).add(index);
    const own = names[index]!;

    // A foreign key names the other table's column, not a column of this one.
    const definition = columns[index]!.replaceAll(
      /\breferences\s+[^(]*\([^)]*\)/gi,
      "",
    );

    for (const [other, name] of names.entries()) {
      if (
        other !== index &&
        name !== "" &&
        definition.includes(name, own.length)
      ) {
        place(other, next);
      }
    }

    placed.add(index);
    ordered.push(columns[index]!);
  };

  for (const index of columns.keys()) {
    place(index, new Set());
  }

  return ordered;
}

/** A column the block's table keys on, or one that references another table. */
const KEYED = /\s(?:references|primary\s+key|unique)\b(?!\s*\()/i;

/**
 * An index for each added column that the block's table keys on or that
 * references another table, unless `sql` already indexes the table on that
 * column first. The block's table had an index there (its primary or unique
 * key, which `addable` leaves out, or a key that leads with the column), and
 * its functions and foreign keys rely on it. `withoutCoveredIndexes` drops the
 * index when the app's own one covers the column.
 */
function keyIndexes(
  sql: string,
  table: string,
  name: string,
  columns: readonly string[],
): string[] {
  const leading = new Set(
    indexStatements(maskComments(sql))
      .filter((index) => index.table === table)
      .map((index) => index.columns[0]),
  );

  const bare = table.slice(table.indexOf(".") + 1);

  return columns.flatMap((column) => {
    const columnName = COLUMN_NAME.exec(column)?.[0];

    if (
      columnName === undefined ||
      !KEYED.test(column) ||
      leading.has(unquote(columnName))
    ) {
      return [];
    }

    const index = sqlIdent(`${bare}_${unquote(columnName)}_idx`.slice(0, 63));

    return [`create index if not exists ${index} on ${name} (${columnName});`];
  });
}

/**
 * `sql` with the `create table` statement of each table in `appTables` (as
 * `schema.table`) replaced by `alter table ... add column if not exists` for
 * the columns it declares, and an index for each added key or foreign key
 * column that `sql` does not index. `appColumns` lists the columns the app's
 * table already has, when known, so only the missing ones are added.
 */
export function overAppTables(
  sql: string,
  appTables: ReadonlySet<string>,
  appColumns: Readonly<Record<string, readonly string[]>> = {},
): string {
  if (appTables.size === 0) {
    return sql;
  }

  const masked = maskComments(sql);
  let out = "";
  let at = 0;

  for (const match of masked.matchAll(TABLE)) {
    const table = qualified(match[1]!);

    if (!appTables.has(table) || match.index < at) {
      continue;
    }

    const open = match.index + match[0].length - 1;
    const close = closingParen(masked, open);
    const end = close === -1 ? -1 : masked.indexOf(";", close);

    if (end === -1) {
      continue;
    }

    const has = new Set(appColumns[table]);
    const name = match[1]!.trim();

    const columns = splitTopLevel(masked.slice(open + 1, close))
      .map((part) => part.trim())
      .filter((part) => part !== "" && !TABLE_CONSTRAINT.test(part))
      .filter((part) => !part.startsWith(`"${UNMAPPED_COLUMN}`))
      .filter((part) => {
        const column = COLUMN_NAME.exec(part)?.[0];

        return column !== undefined && !has.has(unquote(column));
      });

    const added =
      columns.length === 0
        ? `-- ${table} is the app's table, and it has every column this block needs.`
        : [
            `-- ${table} is the app's table: this block adds only the columns it needs.`,
            ...dependenciesFirst(columns).map(
              (column) =>
                `alter table ${name} add column if not exists ${addable(column)};`,
            ),
            ...keyIndexes(sql, table, name, columns),
          ].join("\n");

    out += sql.slice(at, match.index) + added;
    at = end + 1;
  }

  return out + sql.slice(at);
}

/**
 * Whether an index of the app's is one `sql` creates: the block's statement of
 * that name has the same columns. An app index that only shares the name stays
 * the app's, since the block's `if not exists` then builds nothing.
 */
function madeByBlock(sql: string): (own: OwnIndex) => boolean {
  const created = new Map(
    indexStatements(maskComments(sql)).map((index) => [index.name, index]),
  );

  return (own) => {
    const block = own.name === undefined ? undefined : created.get(own.name);

    return (
      block !== undefined &&
      block.columns.length === own.columns.length &&
      block.columns.every((column, at) => own.columns[at] === column)
    );
  };
}

/** A full btree index of the app's, the kind a prefix of its columns can use. */
const fullBtree = (own: OwnIndex): boolean =>
  own.method === undefined && own.where === undefined;

/**
 * `sql` without the plain indexes it creates on the app's tables in `appTables`
 * that an index in `ownIndexes` already covers. A full btree index is covered
 * by one whose leading columns are the same; a partial or other-method index
 * only by one with the same method, the same columns in the same order and the
 * same `where`. An index the block itself made doesn't count. Unique indexes
 * stay.
 */
export function withoutCoveredIndexes(
  sql: string,
  appTables: ReadonlySet<string>,
  ownIndexes: Readonly<Record<string, readonly OwnIndex[]>> = {},
): string {
  if (appTables.size === 0 || Object.keys(ownIndexes).length === 0) {
    return sql;
  }

  const byBlock = madeByBlock(sql);

  return statementSpans(sql)
    .map(([from, to]) => {
      const statement = sql.slice(from, to);
      const [index] = indexStatements(maskComments(statement));

      if (
        index === undefined ||
        !appTables.has(index.table) ||
        index.unique ||
        !index.plain ||
        index.columns.length === 0
      ) {
        return statement;
      }

      const full = !index.partial && index.method === "btree";
      const where = normalizedPredicate(index.where);

      const covered = (ownIndexes[index.table] ?? []).some((own) => {
        if (byBlock(own) || own.plain === false) {
          return false;
        }

        if (full) {
          return (
            fullBtree(own) &&
            own.columns.length >= index.columns.length &&
            index.columns.every((column, at) => own.columns[at] === column)
          );
        }

        return (
          (own.method ?? "btree") === index.method &&
          normalizedPredicate(own.where) === where &&
          own.columns.length === index.columns.length &&
          index.columns.every((column, at) => own.columns[at] === column)
        );
      });

      if (!covered) {
        return statement;
      }

      const start = /\bcreate\b/i.exec(maskComments(statement))!.index;

      return `${statement.slice(0, start)}-- ${index.table} already has an index on (${index.columns.join(", ")}), so this block adds none.`;
    })
    .join("");
}

/**
 * The line before a unique index whose key the app's own stricter key makes
 * redundant, so `withoutImpliedUniqueIndexes` may leave it out. Only an index
 * no `on conflict` target or foreign key needs carries it.
 */
export const IMPLIED_UNIQUE_MARK = "-- @bsb-implied-unique";

/**
 * `sql` without the unique indexes it creates on the app's tables in
 * `appTables` that a unique key of the app's already implies. An index over the
 * same columns is left out; so is one the module marks with
 * `IMPLIED_UNIQUE_MARK` when the app's key covers a subset of its columns. A
 * partial unique index whose `where` is exactly `<key column> is not null`
 * counts as that full key. The mark is removed from the rest. An index `sql`
 * creates under the same name and columns doesn't count, since the block made
 * it. A `nulls not distinct` index, any other partial index, and an expression
 * key stay.
 */
export function withoutImpliedUniqueIndexes(
  sql: string,
  appTables: ReadonlySet<string>,
  ownIndexes: Readonly<Record<string, readonly OwnIndex[]>> = {},
): string {
  const unmarked = (text: string): string =>
    text.replaceAll(new RegExp(`${IMPLIED_UNIQUE_MARK}\\n?`, "g"), "");

  // A module without app tables reads no index of the app's, so its render
  // doesn't depend on them (ADR 0362).
  if (appTables.size === 0) {
    return sql;
  }

  if (
    !sql.includes(IMPLIED_UNIQUE_MARK) &&
    Object.keys(ownIndexes).length === 0
  ) {
    return sql;
  }

  const byBlock = madeByBlock(sql);

  return statementSpans(sql)
    .map(([from, to]) => {
      const statement = sql.slice(from, to);
      const masked = maskComments(statement);
      const [index] = indexStatements(masked);

      const notNull =
        index !== undefined && notNullKeyPredicate(index.where, index.columns);

      if (
        index === undefined ||
        !appTables.has(index.table) ||
        !index.unique ||
        (index.partial && !notNull) ||
        !index.plain ||
        index.method !== "btree" ||
        /\bnulls\s+not\s+distinct\b/i.test(masked)
      ) {
        return unmarked(statement);
      }

      const marked = statement.includes(IMPLIED_UNIQUE_MARK);

      const covering = (ownIndexes[index.table] ?? []).find(
        (own) =>
          own.unique === true &&
          own.plain !== false &&
          fullBtree(own) &&
          !byBlock(own) &&
          own.columns.every((column) => index.columns.includes(column)) &&
          (marked || own.columns.length === index.columns.length),
      );

      if (covering === undefined) {
        return unmarked(statement);
      }

      const start = /\bcreate\b/i.exec(masked)!.index;

      return `${unmarked(statement.slice(0, start))}-- ${index.table} already has a unique key on (${covering.columns.join(", ")}), so this block adds none.`;
    })
    .join("");
}
