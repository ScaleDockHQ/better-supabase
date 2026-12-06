import type { BlockSqlContext } from "./context.ts";

import { sqlIdent } from "../core/template.ts";
import { getPolicies } from "./policy.ts";
import {
  closingParen,
  indexStatements,
  NAME,
  qualified,
  splitTopLevel,
  unquote,
  withoutComments,
} from "./text-edit.ts";

/** Postgres truncates longer identifiers, so the file names what it keeps. */
const MAX_IDENTIFIER = 63;

const KEY_LEAD = new RegExp(
  String.raw`^(?:constraint\s+${NAME}\s+)?(?:primary\s+key|unique(?:\s+nulls\s+(?:not\s+)?distinct)?)\s*\(\s*(${NAME})`,
  "i",
);

const EXCLUDE_LEAD = new RegExp(
  String.raw`^(?:constraint\s+${NAME}\s+)?exclude\s+(?:using\s+\w+\s*)?\(\s*(${NAME})`,
  "i",
);

const COLUMN_DEF = new RegExp(String.raw`^(${NAME})\s`, "i");

/** A module's SQL, with its indexes and policies parsed once for every table. */
interface Parsed {
  readonly source: string;
  readonly indexes: ReturnType<typeof indexStatements>;
  readonly policies: ReturnType<typeof getPolicies>;
}

const escape = (text: string): string =>
  text.replaceAll(/[.*+?^${}()|[\]\\]/g, String.raw`\$&`);

/** The `create table` body for `target` in `source`, or `undefined`. */
function tableBody(source: string, target: string): string | undefined {
  const head = new RegExp(
    String.raw`\bcreate\s+(?:unlogged\s+)?table\s+(?:if\s+not\s+exists\s+)?(${NAME}(?:\s*\.\s*${NAME})?)\s*\(`,
    "gi",
  );

  for (const match of source.matchAll(head)) {
    if (qualified(match[1]!) !== target) {
      continue;
    }

    const open = match.index + match[0].length - 1;
    const close = closingParen(source, open);

    return close === -1 ? undefined : source.slice(open + 1, close);
  }

  return undefined;
}

/**
 * Whether a key or index of `target` in `source` starts with `column`, so a
 * policy that filters on the column can use it.
 */
function hasLeadingIndex(
  { source, indexes }: Parsed,
  target: string,
  column: string,
): boolean {
  if (
    indexes.some(
      (index) => index.table === target && index.columns[0] === column,
    )
  ) {
    return true;
  }

  const body = tableBody(source, target) ?? "";

  for (const part of splitTopLevel(body)) {
    const lead = KEY_LEAD.exec(part)?.[1] ?? EXCLUDE_LEAD.exec(part)?.[1];

    if (lead !== undefined) {
      if (unquote(lead) === column) {
        return true;
      }

      continue;
    }

    const def = COLUMN_DEF.exec(part)?.[1];

    if (
      def !== undefined &&
      unquote(def) === column &&
      /\b(?:primary\s+key|unique)\b/i.test(part)
    ) {
      return true;
    }
  }

  const alter = new RegExp(
    String.raw`\balter\s+table\s+(?:if\s+exists\s+)?(?:only\s+)?(${NAME}(?:\s*\.\s*${NAME})?)\s+add\s+(?:constraint\s+${NAME}\s+)?(?:primary\s+key|unique(?:\s+nulls\s+(?:not\s+)?distinct)?|exclude\s+(?:using\s+\w+\s*)?)\s*\(\s*(${NAME})`,
    "gi",
  );

  return [...source.matchAll(alter)].some(
    (match) => qualified(match[1]!) === target && unquote(match[2]!) === column,
  );
}

/** Whether any policy on `target` reads `column` of the row itself. */
function policyFilters(
  { policies }: Parsed,
  target: string,
  column: string,
): boolean {
  const reference = new RegExp(
    String.raw`(?<![\w."$])(?:"${escape(column)}"|${escape(column)})(?![\w"$])`,
  );

  return policies.some(
    ({ policy }) =>
      qualified(policy.table) === target &&
      [policy.using, policy.check].some(
        (clause) => clause !== null && reference.test(clause),
      ),
  );
}

/**
 * `sql` with a `(tenant)` index on each tenant table the module creates (its
 * `lifecycle.tenant` column, or its `tenant` column without one) whose policies
 * filter on the tenant column but whose keys and indexes don't start with it.
 * Without one, every policy check scans the table. The index is named after the
 * table (`<table>_tenant_idx`), so it follows a rename, and
 * `blocks.<name>.indexes.skip` can still leave it out.
 */
export function applyTenantIndexes(sql: string, ctx: BlockSqlContext): string {
  if (ctx.scope.kind !== "tenant") {
    return sql;
  }

  const source = withoutComments(sql);

  const parsed: Parsed = {
    source,
    indexes: indexStatements(source),
    policies: getPolicies(source),
  };

  const taken = new Set(
    parsed.indexes.flatMap((index) =>
      index.name === undefined ? [] : [index.name],
    ),
  );

  const statements: string[] = [];

  for (const [logical, spec] of Object.entries(ctx.names.tables)) {
    const tenant =
      spec.lifecycle?.tenant ??
      (spec.columns["tenant"] === undefined ? undefined : "tenant");

    if (
      tenant === undefined ||
      ctx.appViews.includes(logical) ||
      !ctx.hasTable(logical) ||
      !ctx.has(logical, tenant)
    ) {
      continue;
    }

    const table = ctx.table(logical);
    const target = qualified(table);
    const column = unquote(ctx.col(logical, tenant));

    if (
      tableBody(source, target) === undefined ||
      !policyFilters(parsed, target, column) ||
      hasLeadingIndex(parsed, target, column)
    ) {
      continue;
    }

    const base = ctx.tableName(logical).name;

    const name = [`${base}_tenant_idx`, `${base}_${column}_idx`]
      .map((candidate) => candidate.slice(0, MAX_IDENTIFIER))
      .find((candidate) => !taken.has(candidate));

    if (name !== undefined) {
      taken.add(name);
      statements.push(
        `create index if not exists ${sqlIdent(name)} on ${table} (${ctx.col(logical, tenant)});`,
      );
    }
  }

  if (statements.length === 0) {
    return sql;
  }

  return `${sql.trimEnd()}

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
${statements.join("\n")}
`;
}
