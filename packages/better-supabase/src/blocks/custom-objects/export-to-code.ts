import type { CustomObject, CustomObjectField } from "./custom-objects.ts";
import type { CustomObjectFieldType } from "./field-types.ts";

/** What `customObjectSql` writes. */
export interface CustomObjectSqlInput {
  /** The object, as `getObject` returns it. Archived fields are left out. */
  readonly object: CustomObject;
  /** The table's schema. Default `public`. */
  readonly schema?: string;
  /** The table name. Default the object's key with an `s`. */
  readonly table?: string;
}

const COLUMN_TYPES: Readonly<Record<CustomObjectFieldType, string>> = {
  text: "text",
  long_text: "text",
  email: "text",
  url: "text",
  number: "numeric",
  // Minor units; the currency sits in a `<key>_currency` column.
  money: "bigint",
  date: "date",
  datetime: "timestamptz",
  boolean: "boolean",
  select: "text",
  multi_select: "text[]",
  relation: "uuid",
  user: "uuid",
};

const ident = (name: string): string => `"${name.replaceAll('"', '""')}"`;

const literal = (text: string): string => `'${text.replaceAll("'", "''")}'`;

function columnsOf(field: CustomObjectField): string[] {
  const column = ident(field.key);
  const notNull = field.required ? " not null" : "";
  const columns = [`  ${column} ${COLUMN_TYPES[field.type]}${notNull}`];

  if (field.type === "money") {
    const currency = field.settings.currency;

    columns.push(
      `  ${ident(`${field.key}_currency`)} text${notNull}${
        currency === undefined
          ? ` check (${ident(`${field.key}_currency`)} ~ '^[A-Z]{3}$')`
          : ` default ${literal(currency)} check (${ident(`${field.key}_currency`)} = ${literal(currency)})`
      }`,
    );
  }

  return columns;
}

function checkOf(field: CustomObjectField): string | undefined {
  const options = field.settings.options?.map((option) =>
    literal(option.value),
  );

  if (options === undefined || options.length === 0) {
    return undefined;
  }

  const list = options.join(", ");

  return field.type === "multi_select"
    ? `  check (${ident(field.key)} <@ array[${list}]::text[])`
    : `  check (${ident(field.key)} in (${list}))`;
}

/**
 * Turns a custom object's definition into declarative SQL for a real table, for
 * when an object outgrows runtime definition and moves into `supabase/schemas`.
 * One column per live field, `not null` for required ones, a check for select
 * options, a unique constraint per unique field and an index per indexed one.
 * Relations become `uuid` columns without a foreign key; add one when the
 * target is a table. Review the output, then add RLS the way the app's other
 * tables have it, and copy the records over in a data migration.
 */
export function customObjectSql(input: CustomObjectSqlInput): string {
  const { object } = input;
  const schema = input.schema ?? "public";
  const name = input.table ?? `${object.key}s`;
  const table = `${ident(schema)}.${ident(name)}`;

  const fields = object.fields.filter(
    (field) => field.archivedAt === undefined,
  );

  const body = [
    "  id uuid primary key default gen_random_uuid()",
    "  organization_id uuid not null",
    ...fields.flatMap(columnsOf),
    "  created_at timestamptz not null default now()",
    "  updated_at timestamptz not null default now()",
    ...fields.flatMap((field) => {
      const check = checkOf(field);

      return check === undefined ? [] : [check];
    }),
    ...fields
      .filter((field) => field.unique)
      .map((field) => `  unique (organization_id, ${ident(field.key)})`),
  ];

  const indexes = [
    `create index ${ident(`${name}_organization_id_idx`)} on ${table} (organization_id, created_at);`,
    ...fields
      .filter((field) => field.indexed && !field.unique)
      .map(
        (field) =>
          `create index ${ident(`${name}_${field.key}_idx`)} on ${table} (organization_id, ${ident(field.key)});`,
      ),
  ];

  const comments = [
    `comment on table ${table} is ${literal(`${object.pluralLabel}: exported from custom object ${object.key} at version ${String(object.version)}.`)};`,
    ...fields.map(
      (field) =>
        `comment on column ${table}.${ident(field.key)} is ${literal(
          field.target === undefined
            ? field.label
            : `${field.label}: relation to ${field.target}`,
        )};`,
    ),
  ];

  return [
    `create table ${table} (\n${body.join(",\n")}\n);`,
    "",
    ...indexes,
    "",
    `alter table ${table} enable row level security;`,
    "",
    ...comments,
    "",
  ].join("\n");
}
