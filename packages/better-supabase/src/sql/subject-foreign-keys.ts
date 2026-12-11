import type { BlockSqlContext } from "./context.ts";

import { isRecord } from "../core/guards.ts";
import { SUBJECT_TYPE_PATTERN } from "../core/subject-type.ts";
import { sqlIdent, sqlString } from "../core/template.ts";
import { quotedTable, splitTable } from "./shared.ts";

const COLUMN = /^[a-z_][a-z0-9_]{0,62}$/u;
const ID_TYPES = ["uuid", "bigint", "integer", "text"] as const;
const ON_DELETE = ["cascade", "restrict"] as const;

const KEYS = new Set([
  "column",
  "table",
  "id",
  "idType",
  "onDelete",
  "sameTenant",
]);

type IdType = (typeof ID_TYPES)[number];

/** One checked `blocks.<name>.subjectColumns.<table>.<type>` entry. */
export interface SubjectColumn {
  readonly type: string;
  readonly column: string;
  /** The subject table, quoted. */
  readonly target: string;
  readonly id: string;
  readonly idType: IdType;
  readonly onDelete: (typeof ON_DELETE)[number];
  /** The subject table's tenant column, when the key pairs the tenants. */
  readonly targetTenant: string | undefined;
}

const isIdType = (value: unknown): value is IdType =>
  ID_TYPES.some((type) => type === value);

const isOnDelete = (value: unknown): value is SubjectColumn["onDelete"] =>
  ON_DELETE.some((each) => each === value);

/** The id type the app's schema files declare for `table`'s `id` column. */
function declaredIdType(
  ctx: BlockSqlContext,
  table: string,
  id: string,
): IdType | undefined {
  const [schema, name] = splitTable(table);
  const declared = ctx.idTypes[`${schema}.${name}`]?.[id];

  return isIdType(declared) ? declared : undefined;
}

function entryOf(
  ctx: BlockSqlContext,
  where: string,
  type: string,
  raw: unknown,
): SubjectColumn {
  if (!SUBJECT_TYPE_PATTERN.test(type)) {
    throw new TypeError(
      `${where}: "${type}" must be lowercase letters, digits, hyphens and underscores`,
    );
  }

  const at = `${where}.${type}`;
  const entry = typeof raw === "string" ? { column: raw } : raw;

  if (!isRecord(entry)) {
    throw new TypeError(
      `${at} must be a column name or { column, table?, id?, idType?, onDelete?, sameTenant? }`,
    );
  }

  for (const key of Object.keys(entry)) {
    if (!KEYS.has(key)) {
      throw new TypeError(
        `${at}.${key} is not an option. Options: ${[...KEYS].join(", ")}`,
      );
    }
  }

  const column = entry["column"];

  if (typeof column !== "string" || !COLUMN.test(column)) {
    throw new TypeError(`${at}.column must be a lowercase column name`);
  }

  const registered = Object.hasOwn(ctx.subjects, type)
    ? ctx.subjects[type]
    : undefined;

  const table = entry["table"] ?? registered?.table;

  if (typeof table !== "string" || table.length === 0) {
    throw new TypeError(
      `${at}.table is needed: "${type}" is not a type in config.recordTypes`,
    );
  }

  const id = entry["id"] ?? registered?.id ?? "id";

  if (typeof id !== "string" || !COLUMN.test(id)) {
    throw new TypeError(`${at}.id must be a column name`);
  }

  const idType =
    entry["idType"] ?? registered?.idType ?? declaredIdType(ctx, table, id);

  if (idType === undefined) {
    throw new TypeError(
      `${at}.idType is needed: the schema files don't declare the type of ${table}.${id}. Set uuid, bigint, integer or text.`,
    );
  }

  if (!isIdType(idType)) {
    throw new TypeError(`${at}.idType must be uuid, bigint, integer or text`);
  }

  const onDelete =
    entry["onDelete"] ??
    (registered?.cascade === true ? "cascade" : "restrict");

  if (!isOnDelete(onDelete)) {
    throw new TypeError(`${at}.onDelete must be "cascade" or "restrict"`);
  }

  const sameTenant = entry["sameTenant"] ?? false;

  if (typeof sameTenant !== "boolean") {
    throw new TypeError(`${at}.sameTenant must be true or false`);
  }

  const tenant = registered?.tenant;

  if (sameTenant && tenant === false) {
    throw new TypeError(
      `${at}.sameTenant needs a subject with a tenant; config.recordTypes.${type}.tenant is false`,
    );
  }

  return {
    type,
    column,
    target: quotedTable(table),
    id,
    idType,
    onDelete,
    targetTenant: sameTenant
      ? typeof tenant === "string"
        ? tenant
        : ctx.naming.rename("organization_id")
      : undefined,
  };
}

/**
 * The checked entries of `blocks.<name>.subjectColumns`, by logical table. A
 * table must be one the block creates with a `subjectType` and `subjectId`
 * column.
 */
export function subjectColumnsOf(
  ctx: BlockSqlContext,
): readonly (readonly [string, readonly SubjectColumn[]])[] {
  const raw = ctx.config.subjectColumns;

  if (raw === undefined) {
    return [];
  }

  const where = `blocks.${ctx.instance}.subjectColumns`;

  if (!isRecord(raw)) {
    throw new TypeError(
      `${where} must map a logical table to subject type to a column`,
    );
  }

  const eligible = Object.entries(ctx.names.tables)
    .filter(
      ([, spec]) =>
        spec.columns["subjectType"] !== undefined &&
        spec.columns["subjectId"] !== undefined,
    )
    .map(([logical]) => logical);

  return Object.entries(raw).map(([logical, types]) => {
    if (!eligible.includes(logical)) {
      throw new TypeError(
        `${where}.${logical}: the block has no table "${logical}" with a subject type and id. Tables: ${eligible.join(", ") || "none"}`,
      );
    }

    if (
      !ctx.hasTable(logical) ||
      !ctx.has(logical, "subjectType") ||
      !ctx.has(logical, "subjectId")
    ) {
      throw new TypeError(
        `${where}.${logical}: the table is off or maps subjectType or subjectId to null`,
      );
    }

    if (!ctx.owns(logical)) {
      throw new TypeError(
        `${where}.${logical}: the block runs over your own table there; add the typed column and its foreign key to your table instead`,
      );
    }

    if (!isRecord(types) || Object.keys(types).length === 0) {
      throw new TypeError(
        `${where}.${logical} must map at least one subject type to a column`,
      );
    }

    const entries = Object.entries(types).map(([type, entry]) =>
      entryOf(ctx, `${where}.${logical}`, type, entry),
    );

    const taken = new Set([
      ...Object.values(ctx.names.tables[logical]?.columns ?? {}),
    ]);

    const seen = new Set<string>();

    for (const entry of entries) {
      if (taken.has(entry.column) || seen.has(entry.column)) {
        throw new TypeError(
          `${where}.${logical}.${entry.type}.column: the table already has a column "${entry.column}"`,
        );
      }

      seen.add(entry.column);

      if (entry.targetTenant !== undefined && !ctx.has(logical, "tenant")) {
        throw new TypeError(
          `${where}.${logical}.${entry.type}.sameTenant needs a table with a tenant column`,
        );
      }
    }

    return [logical, entries] as const;
  });
}

/**
 * The typed subject columns `blocks.<name>.subjectColumns` adds: per entry a
 * stored generated column that holds the subject id while the row's subject is
 * of that type, a foreign key to the subject table and a partial index. A
 * malformed id fails the cast on write, and an id of no row fails the key.
 */
export function subjectColumnsSql(ctx: BlockSqlContext): string {
  const tables = subjectColumnsOf(ctx);

  if (tables.length === 0) {
    return "";
  }

  const statements = tables.flatMap(([logical, entries]) => {
    const table = ctx.table(logical);
    const { name } = ctx.tableName(logical);
    const type = ctx.col(logical, "subjectType");
    const id = ctx.col(logical, "subjectId");

    return entries.map((entry) => {
      const column = sqlIdent(entry.column);
      const key = sqlIdent(`${name}_${entry.column}_fkey`.slice(0, 63));
      const index = sqlIdent(`${name}_${entry.column}_idx`.slice(0, 63));
      const target = sqlIdent(entry.id);

      const [columns, references, indexed] =
        entry.targetTenant === undefined
          ? [column, target, column]
          : [
              `${ctx.col(logical, "tenant")}, ${column}`,
              `${sqlIdent(entry.targetTenant)}, ${target}`,
              `${ctx.col(logical, "tenant")}, ${column}`,
            ];

      return `-- subjectColumns: rows with subject type ${sqlString(entry.type)} keep its id in ${entry.column}.
alter table ${table} add column if not exists ${column} ${entry.idType} generated always as (case when ${type} = ${sqlString(entry.type)} then (${id})::${entry.idType} end) stored;
alter table ${table} drop constraint if exists ${key};
alter table ${table} add constraint ${key} foreign key (${columns}) references ${entry.target} (${references}) on delete ${entry.onDelete};
create index if not exists ${index} on ${table} (${indexed}) where ${column} is not null;`;
    });
  });

  return `\n\n${statements.join("\n\n")}\n`;
}
