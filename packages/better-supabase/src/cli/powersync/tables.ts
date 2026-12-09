import type { BlockSqlFile } from "../../sql/index.ts";
import type { Projection } from "./projection.ts";

import { addedColumnTypes, declaredColumnTypes } from "../sql-facts.ts";

/** What the table readers need of the `powersync streams` input. */
export interface TablesInput {
  /** The rendered block files, from `renderBlocks`. */
  readonly files: readonly BlockSqlFile[];
  /** By instance key, the app's own tables it runs over, with column types. */
  readonly own?: ReadonlyMap<
    string,
    ReadonlyMap<string, ReadonlyMap<string, string>>
  >;
}

/** A synced table: `schema.table`, its stream query and its columns. */
export interface SyncedTable {
  readonly qualified: string;
  readonly name: string;
  readonly stream: string;
  readonly query: string;
  /** The stream's CTEs (`with:`), by name. */
  readonly with?: Readonly<Record<string, string>>;
  readonly columns: ReadonlyMap<string, string>;
}

export const sqlText = (text: string): string =>
  `'${text.replaceAll("'", "''")}'`;

const SAFE_IDENT = /^[a-z_][a-z0-9_]*$/;

export const ident = (name: string): string =>
  SAFE_IDENT.test(name) ? name : `"${name.replaceAll('"', '""')}"`;

export const qualifiedIdent = (qualified: string): string => {
  const dot = qualified.indexOf(".");

  return `${ident(qualified.slice(0, dot))}.${ident(qualified.slice(dot + 1))}`;
};

export const baseName = (qualified: string): string =>
  qualified.slice(qualified.indexOf(".") + 1);

const CREATE_TABLE =
  /create table (?:if not exists )?("(?:[^"]|"")+"|[a-z_][a-z0-9_$]*)\./gi;

const unquote = (name: string): string =>
  name.startsWith('"') ? name.slice(1, -1).replaceAll('""', '"') : name;

export function tablesOf(
  input: TablesInput,
  key: string,
): ReadonlyMap<string, ReadonlyMap<string, string>> {
  const files = input.files.flatMap((file) =>
    file.kind === "schema" && (file.instance ?? file.module) === key
      ? [{ text: file.contents }]
      : [],
  );

  const schemas = [
    ...new Set(
      files.flatMap(({ text }) =>
        [...text.matchAll(CREATE_TABLE)].map((match) => unquote(match[1]!)),
      ),
    ),
  ];

  const own: ReadonlyMap<string, ReadonlyMap<string, string>> = input.own?.get(
    key,
  ) ?? new Map();

  const added = addedColumnTypes(
    input.files.flatMap((file) =>
      file.kind === "schema" ? [{ text: file.contents }] : [],
    ),
    [
      ...schemas,
      ...[...own.keys()].map((table) => table.slice(0, table.indexOf("."))),
    ],
  );

  return new Map(
    [...declaredColumnTypes(files, schemas), ...own].map(([table, columns]) => [
      table,
      new Map([
        ...columns,
        ...[...(added.get(table) ?? [])].filter(
          ([column]) => !columns.has(column),
        ),
      ]),
    ]),
  );
}

const ROLE_SET_TABLE =
  /create table (?:if not exists )?((?:"(?:[^"]|"")+"|[a-z_][a-z0-9_$]*)\.(?:"(?:[^"]|"")+"|[a-z_][a-z0-9_$]*)) \((?:(?!\n\);)[\s\S])*primary key \([^)]*"?role"?\)/gi;

/**
 * The tables of `key` whose primary key ends in the `role` column, such as
 * `membership_roles`: one row per role a member holds.
 */
function roleSetTables(input: TablesInput, key: string): ReadonlySet<string> {
  const found = new Set<string>();

  for (const file of input.files) {
    if (file.kind !== "schema" || (file.instance ?? file.module) !== key) {
      continue;
    }

    for (const match of file.contents.matchAll(ROLE_SET_TABLE)) {
      found.add(
        match[1]!
          .split(".")
          .map((part) => unquote(part.trim()))
          .join("."),
      );
    }
  }

  return found;
}

/**
 * The memberships table: the one with `user_id` and `role` that is not a role
 * set (`membership_roles`).
 */
export function membershipsTable(
  input: TablesInput,
  key: string,
): readonly [string, ReadonlyMap<string, string>] | undefined {
  const roleSets = roleSetTables(input, key);

  return [...tablesOf(input, key)].find(
    ([table, declared]) =>
      !roleSets.has(table) && declared.has("user_id") && declared.has("role"),
  );
}

/** The role set table (`roles.many`), when the memberships block has one. */
export function roleSetTable(
  input: TablesInput,
  key: string,
): readonly [string, ReadonlyMap<string, string>] | undefined {
  const roleSets = roleSetTables(input, key);

  return [...tablesOf(input, key)].find(([table]) => roleSets.has(table));
}

/** `AND disabled_at IS NULL` when the memberships table can disable a member. */
export const active = (columns: ReadonlyMap<string, string>): string =>
  columns.has("disabled_at") ? " AND disabled_at IS NULL" : "";

/** The tenant column of the memberships table: its `*_id` besides `user_id`. */
export function membershipTenant(
  columns: ReadonlyMap<string, string>,
  what: string,
): string {
  const tenant = [...columns.keys()].find(
    (column) => column.endsWith("_id") && column !== "user_id",
  );

  if (tenant === undefined) {
    throw new Error(`gen.powersync: ${what} has no organization column`);
  }

  return tenant;
}

/** The authorization provider's version of a user's permissions, kept on a row. */
const VERSION_COLUMN = /^(?:authz|permissions?)_ver(?:sion)?$/;

const STAR = /^SELECT ((?:[^*]*?, )?)\* FROM /;

const isBigint = (type: string | undefined): boolean =>
  type === "bigint" || type === "int8";

/**
 * `table` with the provider's version column left out (the native client
 * refreshes on the provider's broadcast, ADR 0129), a bigint id sent as text,
 * and the columns and rows of the app's view over it when there is one. A
 * stream that already lists its columns stays as it is.
 */
export function streamedFrom(
  table: SyncedTable,
  projection: Projection | undefined,
): SyncedTable {
  const match = STAR.exec(table.query);

  const dropped = [...table.columns.keys()].some((column) =>
    VERSION_COLUMN.test(column),
  );

  const bigintId = isBigint(table.columns.get("id"));

  if (match === null || (!dropped && !bigintId && projection === undefined)) {
    return table;
  }

  const selected = (
    projection === undefined
      ? [...table.columns.keys()].map((column) => ({
          source: column,
          name: column,
        }))
      : projection.columns.filter((column) => table.columns.has(column.source))
  ).filter((column) => !VERSION_COLUMN.test(column.source));

  const list = selected.map((column) => {
    if (column.source === "id" && bigintId) {
      return `id::text AS ${ident(column.name)}`;
    }

    return column.source === column.name
      ? ident(column.source)
      : `${ident(column.source)} AS ${ident(column.name)}`;
  });

  // A table that has its own id streams it; the composite key only stands in
  // when the table has none.
  const prefix = selected.some((column) => column.name === "id")
    ? ""
    : match[1]!;

  const rest = table.query.slice(match[0].length);
  const where = projection?.where;

  const query = `SELECT ${prefix}${list.join(", ")} FROM ${rest}${
    where === undefined
      ? ""
      : /\sWHERE\s/.test(rest)
        ? ` AND (${where})`
        : ` WHERE (${where})`
  }`;

  return {
    ...table,
    query,
    columns: new Map(
      selected.map((column) => [
        column.name,
        table.columns.get(column.source)!,
      ]),
    ),
  };
}

export const yamlString = (text: string): string => JSON.stringify(text);

export const propertyName = (name: string): string =>
  /^[A-Za-z_$][\w$]*$/.test(name) ? name : JSON.stringify(name);
