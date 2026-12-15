import type { BlockSqlContext } from "./context.ts";

import { sqlIdent, sqlString } from "../core/template.ts";
import { guarded, qualified } from "./rename-sql.ts";
import { ensureCheck } from "./shared.ts";

/** An ISO 4217 currency code in upper case, such as `EUR`. */
export const CURRENCY_PATTERN = "'^[A-Z]{3}$'";

/** A BCP 47 language tag such as `nl` or `pt-BR`. */
const LOCALE_PATTERN = "'^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$'";

/** An ISO 3166-1 alpha-2 country code in upper case, such as `NL`. */
export const COUNTRY_PATTERN = "'^[A-Z]{2}$'";

/** An E.164 phone number: a plus, then up to 15 digits without a leading 0. */
export const E164_PATTERN: string = String.raw`'^\+[1-9][0-9]{1,14}$'`;

/** `column ~ pattern`; a null column passes, as every check does. */
export const matches = (column: string, pattern: string): string =>
  `${column} ~ ${pattern}`;

/** The check that keeps `column` (an email) in lower case. */
export const lowerCheck = (column: string): string =>
  `${column} = lower(${column})`;

/**
 * `expression` (a phone number) without spaces, dashes, dots and parentheses,
 * or null when nothing is left. A check with `E164_PATTERN` rejects what is
 * still not E.164.
 */
export const normalizedPhone = (expression: string): string =>
  `nullif(regexp_replace(regexp_replace(${expression}, '[[:space:]().-]', '', 'g'), '^00', '+'), '')`;

/**
 * `expression` (a language tag) with `_` as `-` and its language subtag in
 * lower case, so `EN_US` becomes `en-US`.
 */
export const normalizedLocale = (expression: string): string => {
  const tag = `replace(trim(${expression}), '_', '-')`;

  return `lower(split_part(${tag}, '-', 1)) || substr(${tag}, length(split_part(${tag}, '-', 1)) + 1)`;
};

/** `expression` (a currency or country code) trimmed and in upper case. */
export const normalizedCode = (expression: string): string =>
  `upper(trim(${expression}))`;

/**
 * `create function <name>(zone text) returns boolean`: whether `zone` is an
 * IANA time zone name Postgres knows. A check can't hold a subquery, so a
 * column check calls this stable function instead.
 */
export function timeZoneFunction(name: string): string {
  return `create or replace function ${name}(zone text)
returns boolean
language sql
stable
parallel safe
set search_path = ''
as $$
  select exists (select 1 from pg_catalog.pg_timezone_names z where z.name = zone)
$$;
revoke execute on function ${name}(text) from public, anon;
grant execute on function ${name}(text) to authenticated, service_role;`;
}

/**
 * Upgrade SQL that runs `statements` only while the logical `table` has the
 * column `column` (its written name), so a step that replaces a column runs
 * once and a rerun does nothing.
 */
export function whenColumn(
  ctx: BlockSqlContext,
  table: string,
  column: string,
  statements: string,
): string {
  if (!ctx.hasTable(table)) {
    return "";
  }

  const name = qualified(ctx.table(table), ctx.schemaName);

  return guarded(
    `exists (select 1 from information_schema.columns where table_schema = ${sqlString(name.schema)} and table_name = ${sqlString(name.name)} and column_name = ${sqlString(column)})`,
    statements,
  );
}

/**
 * Upgrade SQL that lowercases the emails stored in the logical `column` of
 * `table`, when the module creates that table and the column exists.
 */
export function lowercaseStep(
  ctx: BlockSqlContext,
  table: string,
  column: string,
  where = "",
): string {
  return codeStep(ctx, {
    table,
    column,
    name: "",
    nullable: true,
    normalize: (c) => `lower(${c})`,
    check: lowerCheck,
    ...(where === "" ? {} : { where }),
  });
}

/**
 * The quoted `column` of `table` when the module creates the table and has the
 * column, else `undefined`. Checks and upgrade steps only touch those.
 */
export function ownedColumn(
  ctx: BlockSqlContext,
  table: string,
  column: string,
): string | undefined {
  return ctx.hasTable(table) && ctx.owns(table) && ctx.has(table, column)
    ? ctx.col(table, column)
    : undefined;
}

/**
 * The named check `check(column)` on `table`, when the module owns it.
 * `notValid` leaves rows an upgrade could not fix unchecked, for a column a
 * unique key covers, where two stored values may differ only in case.
 */
export function columnCheck(
  ctx: BlockSqlContext,
  table: string,
  column: string,
  name: string,
  check: (column: string) => string,
  options: { readonly notValid?: boolean } = {},
): string {
  const c = ownedColumn(ctx, table, column);

  return c === undefined
    ? ""
    : ensureCheck(ctx.table(table), name, check(c), options);
}

/**
 * Upgrade SQL that fixes the stored values of a coded column before its check
 * is added: it rewrites each value to `normalize(value)`, then clears what
 * still fails `check` when the column is nullable, or adds the check `not
 * valid` when it is not (old rows stay, new writes are checked).
 */
export function codeStep(
  ctx: BlockSqlContext,
  options: {
    readonly table: string;
    readonly column: string;
    readonly name: string;
    readonly nullable: boolean;
    readonly normalize: (column: string) => string;
    readonly check: (column: string) => string;
    readonly where?: string;
  },
): string {
  const c = ownedColumn(ctx, options.table, options.column);

  if (c === undefined) {
    return "";
  }

  const table = ctx.table(options.table);
  const scope = options.where === undefined ? "" : ` and ${options.where}`;

  const fixed = options.nullable
    ? options.normalize(c)
    : `coalesce(${options.normalize(c)}, ${c})`;

  const rest = options.nullable
    ? `update ${table} set ${c} = null where ${c} is not null and not (${options.check(c)})${scope};`
    : checkOnce(table, options.name, options.check(c), { notValid: true });

  return whenColumn(
    ctx,
    options.table,
    ctx.colName(options.table, options.column),
    `update ${table} set ${c} = ${fixed} where ${c} is not null and ${c} is distinct from ${fixed}${scope};
${rest}`,
  );
}

/** The check that keeps `column` a BCP 47 language tag. */
export const localeCheck = (column: string): string =>
  matches(column, LOCALE_PATTERN);

/** The check that keeps `column` an ISO 4217 code in upper case. */
export const currencyCheck = (column: string): string =>
  matches(column, CURRENCY_PATTERN);

/**
 * The upgrade step for a language tag column: a nullable column gets its stored
 * tags normalized and invalid ones cleared; a required one keeps its values (a
 * unique key may hold them) and gets the check `not valid`.
 */
export function localeStep(
  ctx: BlockSqlContext,
  table: string,
  column: string,
  name: string,
  nullable: boolean,
): string {
  return codeStep(ctx, {
    table,
    column,
    name,
    nullable,
    normalize: nullable ? normalizedLocale : (c) => c,
    check: localeCheck,
  });
}

/**
 * `expression` as a BCP 47 tag (`normalizedLocale`), or null when it still
 * isn't one. For writes that take a tag from elsewhere (auth metadata, a
 * transcription), where a stray value should not fail the write.
 */
export const validLocale = (expression: string): string =>
  `(select case when n.tag ~ ${LOCALE_PATTERN} then n.tag end from (select ${normalizedLocale(expression)} as tag) n)`;

/**
 * The rows of `table` whose lower-case `column` no other row with the same
 * `key` columns holds yet, so lowercasing them can't break a unique key. A row
 * left out keeps its case, so the check on such a column is `not valid`.
 */
export function lowerIsFree(
  ctx: BlockSqlContext,
  table: string,
  column: string,
  key: readonly string[],
): string {
  const t = ctx.table(table);
  const c = (logical: string): string => ctx.col(table, logical);
  const same = key.map((logical) => `o.${c(logical)} = ${t}.${c(logical)}`);

  return `not exists (select 1 from ${t} o where ${[...same, `o.${c(column)} = lower(${t}.${c(column)})`].join(" and ")})`;
}

/**
 * PL/pgSQL that adds the check `name` to `table` unless the table has it, for
 * an upgrade step that runs inside a `do` block.
 */
export function checkOnce(
  table: string,
  name: string,
  expression: string,
  options: { readonly notValid?: boolean } = {},
): string {
  return `if not exists (select 1 from pg_catalog.pg_constraint k where k.conrelid = ${sqlString(table)}::regclass and k.conname = ${sqlString(name)}) then
${ensureCheck(table, name, expression, options)}
end if;`;
}

/**
 * Ends an upgrade step that changes rows of an audited table. The row audit
 * trigger is deferred, and Postgres refuses `alter table` and `create index` on
 * a table with pending triggers, which the same migration may run next.
 */
export const RUN_DEFERRED_TRIGGERS = "set constraints all immediate;";

/**
 * Upgrade SQL that turns the percentage column `was` of `table` into the
 * logical `column` in basis points (10000 is 100 percent). It changes the type
 * in place, so no row trigger fires, and drops the checks that read the old
 * column first; `checks` are added back over the new one. A table the app owns
 * is left to the app.
 */
export function percentToBpsStep(
  ctx: BlockSqlContext,
  options: {
    readonly table: string;
    readonly was: string;
    readonly column: string;
    readonly checks: (column: string) => readonly string[];
    readonly defaultBps?: number;
  },
): string {
  const to = ownedColumn(ctx, options.table, options.column);

  if (to === undefined) {
    return "";
  }

  const table = ctx.table(options.table);
  const name = qualified(table, ctx.schemaName);
  const was = ctx.naming.rename(options.was);
  const from = sqlIdent(was);

  return `do $$
declare
  v_check record;
begin
  if not exists (select 1 from information_schema.columns where table_schema = ${sqlString(name.schema)} and table_name = ${sqlString(name.name)} and column_name = ${sqlString(was)}) then
    return;
  end if;
  for v_check in
    select k.conname from pg_constraint k
    join pg_attribute a on a.attrelid = k.conrelid and a.attnum = any (k.conkey)
    where k.conrelid = ${sqlString(table)}::regclass and k.contype = 'c' and a.attname = ${sqlString(was)}
  loop
    execute format('alter table ${table} drop constraint %I', v_check.conname);
  end loop;
  alter table ${table} alter column ${from} drop default;
  alter table ${table} alter column ${from} type integer using round(${from} * 100)::integer;
  alter table ${table} rename column ${from} to ${to};${
    options.defaultBps === undefined
      ? ""
      : `\n  alter table ${table} alter column ${to} set default ${String(options.defaultBps)};`
  }
${options
  .checks(to)
  .map((check) => `  alter table ${table} add check (${check});`)
  .join("\n")}
end $$;`;
}
