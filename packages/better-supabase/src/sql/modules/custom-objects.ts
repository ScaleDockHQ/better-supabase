import type { CustomObjectsEvents } from "../../blocks/custom-objects/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import {
  CUSTOM_OBJECT_FIELD_TYPES,
  CUSTOM_OBJECT_KEY_PATTERN,
} from "../../blocks/custom-objects/field-types.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { lockTable, schemaPreamble } from "../shared.ts";
import { customObjectAccess } from "./custom-objects-access.ts";
import { customObjectDefinitionFunctions } from "./custom-objects-functions.ts";
import { customObjectRecordFunctions } from "./custom-objects-records.ts";
import { customObjectValueFunctions } from "./custom-objects-values.ts";

const OBJECT_PAYLOAD = ["organizationId", "id", "key", "version"] as const;

const RECORD_PAYLOAD = [
  "organizationId",
  "id",
  "objectId",
  "objectKey",
] as const;

const EVENTS: BlockSqlEvents<CustomObjectsEvents> = {
  "custom_object.created": {
    subject: "custom-objects",
    payload: [...OBJECT_PAYLOAD],
  },
  "custom_object.updated": {
    subject: "custom-objects",
    payload: [...OBJECT_PAYLOAD],
  },
  "custom_object.archived": {
    subject: "custom-objects",
    payload: [...OBJECT_PAYLOAD],
  },
  "custom_object.restored": {
    subject: "custom-objects",
    payload: [...OBJECT_PAYLOAD],
  },
  "custom_object_record.created": {
    subject: "custom-object-records",
    payload: [...RECORD_PAYLOAD],
  },
  "custom_object_record.updated": {
    subject: "custom-object-records",
    payload: [...RECORD_PAYLOAD],
  },
  "custom_object_record.deleted": {
    subject: "custom-object-records",
    payload: [...RECORD_PAYLOAD],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    custom_object: {
      table: "objects",
      singular: "custom_object",
      primary: true,
    },
    custom_object_field: { table: "fields", singular: "custom_object_field" },
    custom_object_record: {
      table: "records",
      singular: "custom_object_record",
      subject: {
        title: "title",
        deletedAt: "archivedAt",
        permissions: { read: "read", write: "write" },
        search: { title: "title", body: [] },
      },
    },
  },
  events: EVENTS,
  options: ["maxObjects", "maxFields", "objectScope"],
  tables: {
    objects: {
      name: "custom_objects",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        key: "key",
        singularLabel: "singular_label",
        pluralLabel: "plural_label",
        icon: "icon",
        titleField: "title_field",
        version: "version",
        archivedAt: "archived_at",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    fields: {
      name: "custom_object_fields",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        object: "object_id",
        key: "key",
        label: "label",
        type: "type",
        settings: "settings",
        target: "target",
        required: "required",
        unique: "is_unique",
        indexed: "indexed",
        position: "position",
        archivedAt: "archived_at",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    records: {
      name: "custom_object_records",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        object: "object_id",
        objectKey: "object_key",
        data: "data",
        title: "title",
        createdBy: "created_by",
        updatedBy: "updated_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
        archivedAt: "archived_at",
      },
    },
    uniqueValues: {
      name: "custom_object_unique_values",
      app: {},
      lifecycle: { tenant: "tenant", export: false },
      columns: {
        tenant: "tenant_id",
        field: "field_id",
        value: "value",
        record: "record_id",
      },
    },
    indexValues: {
      name: "custom_object_index_values",
      app: {},
      lifecycle: { tenant: "tenant", export: false },
      columns: {
        tenant: "tenant_id",
        field: "field_id",
        record: "record_id",
        valueText: "value_text",
        valueNumber: "value_number",
        valueAt: "value_at",
      },
    },
  },
};

function tables(ctx: BlockSqlContext): string {
  const access = customObjectAccess(ctx);
  const objects = ctx.table("objects");
  const fields = ctx.table("fields");
  const records = ctx.table("records");
  const unique = ctx.table("uniqueValues");
  const indexed = ctx.table("indexValues");
  const o = (column: string): string => ctx.col("objects", column);
  const f = (column: string): string => ctx.col("fields", column);
  const r = (column: string): string => ctx.col("records", column);
  const u = (column: string): string => ctx.col("uniqueValues", column);
  const v = (column: string): string => ctx.col("indexValues", column);
  const id = ctx.idType;
  const key = sqlString(CUSTOM_OBJECT_KEY_PATTERN);

  const types = CUSTOM_OBJECT_FIELD_TYPES.map((type) => sqlString(type)).join(
    ", ",
  );

  const name = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, using: string): string =>
    renderPolicy(
      makePolicy({
        table: ctx.table(logical),
        name: name(logical, "read"),
        command: "select",
        roles: ["authenticated"],
        using,
      }),
      { target: ctx.table(logical) },
    );

  return `
-- The object types an organization defines at runtime: a horse, a wedding, a
-- legal matter. Definitions are rows; no table is created per object.
create table if not exists ${objects} (
  ${o("id")} uuid primary key default gen_random_uuid(),
  ${o("tenant")} ${id} not null,
  ${o("key")} text not null check (${o("key")} ~ ${key}),
  ${o("singularLabel")} text not null check (length(${o("singularLabel")}) between 1 and 100),
  ${o("pluralLabel")} text not null check (length(${o("pluralLabel")}) between 1 and 100),
  ${o("icon")} text check (${o("icon")} is null or length(${o("icon")}) <= 100),
  ${o("titleField")} text check (${o("titleField")} is null or ${o("titleField")} ~ ${key}),
  ${o("version")} integer not null default 1 check (${o("version")} >= 1),
  ${o("archivedAt")} timestamptz,
  ${o("createdBy")} uuid references auth.users (id) on delete set null,
  ${o("createdAt")} timestamptz not null default now(),
  ${o("updatedAt")} timestamptz not null default now(),
  unique (${o("tenant")}, ${o("key")}),
  unique (${o("tenant")}, ${o("id")})
);
create index if not exists ${name("objects", "created_by_idx")} on ${objects} (${o("createdBy")}) where ${o("createdBy")} is not null;
${lockTable(objects, { read: true })}
${readPolicy("objects", access.policy(o("tenant"), o("id"), access.read))}

-- The fields of an object, from a closed set of types. settings holds the
-- options of a select, the scale of a number or the currency of money; target
-- names what a relation points at: a record type, or object:<key>.
create table if not exists ${fields} (
  ${f("id")} uuid primary key default gen_random_uuid(),
  ${f("tenant")} ${id} not null,
  ${f("object")} uuid not null,
  ${f("key")} text not null check (${f("key")} ~ ${key}),
  ${f("label")} text not null check (length(${f("label")}) between 1 and 200),
  ${f("type")} text not null check (${f("type")} in (${types})),
  ${f("settings")} jsonb not null default '{}'::jsonb check (jsonb_typeof(${f("settings")}) = 'object'),
  ${f("target")} text check (${f("target")} is null or length(${f("target")}) <= 100),
  ${f("required")} boolean not null default false,
  ${f("unique")} boolean not null default false,
  ${f("indexed")} boolean not null default false,
  ${f("position")} integer not null default 0,
  ${f("archivedAt")} timestamptz,
  ${f("createdAt")} timestamptz not null default now(),
  ${f("updatedAt")} timestamptz not null default now(),
  check ((${f("type")} = 'relation') = (${f("target")} is not null)),
  foreign key (${f("tenant")}, ${f("object")}) references ${objects} (${o("tenant")}, ${o("id")}) on delete cascade,
  unique (${f("object")}, ${f("key")})
);
create index if not exists ${name("fields", "object_idx")} on ${fields} (${f("tenant")}, ${f("object")}, ${f("position")});
${lockTable(fields, { read: true })}
${readPolicy("fields", access.policy(f("tenant"), f("object"), access.read))}

-- The records of every object in one table. data holds the values by field
-- key, checked against the fields on every write; title follows the object's
-- title field. object_key repeats the object's key, which never changes, so a
-- provider can narrow a grant to one object type by a column.
create table if not exists ${records} (
  ${r("id")} uuid primary key default gen_random_uuid(),
  ${r("tenant")} ${id} not null,
  ${r("object")} uuid not null,
  ${r("objectKey")} text not null,
  ${r("data")} jsonb not null default '{}'::jsonb check (jsonb_typeof(${r("data")}) = 'object' and pg_column_size(${r("data")}) <= 262144),
  ${r("title")} text not null default '',
  ${r("createdBy")} uuid references auth.users (id) on delete set null,
  ${r("updatedBy")} uuid references auth.users (id) on delete set null,
  ${r("createdAt")} timestamptz not null default now(),
  ${r("updatedAt")} timestamptz not null default now(),
  ${r("archivedAt")} timestamptz,
  foreign key (${r("tenant")}, ${r("object")}) references ${objects} (${o("tenant")}, ${o("id")}) on delete cascade,
  unique (${r("tenant")}, ${r("id")})
);
create index if not exists ${name("records", "object_idx")} on ${records} (${r("tenant")}, ${r("object")}, ${r("createdAt")}, ${r("id")});
create index if not exists ${name("records", "title_idx")} on ${records} (${r("tenant")}, ${r("object")}, ${r("title")}, ${r("id")}) where ${r("archivedAt")} is null;
create index if not exists ${name("records", "object_key_idx")} on ${records} (${r("tenant")}, ${r("objectKey")});
create index if not exists ${name("records", "data_idx")} on ${records} using gin (${r("data")} jsonb_path_ops);
create index if not exists ${name("records", "created_by_idx")} on ${records} (${r("createdBy")}) where ${r("createdBy")} is not null;
create index if not exists ${name("records", "updated_by_idx")} on ${records} (${r("updatedBy")}) where ${r("updatedBy")} is not null;
${lockTable(records, { read: true })}
${readPolicy("records", access.policy(r("tenant"), r("object"), access.read))}

-- One row per live record and unique field: the normalized value. Its primary
-- key refuses a second record with the same value, with no index per object.
create table if not exists ${unique} (
  ${u("tenant")} ${id} not null,
  ${u("field")} uuid not null references ${fields} (${f("id")}) on delete cascade,
  ${u("value")} text not null,
  ${u("record")} uuid not null references ${records} (${r("id")}) on delete cascade,
  primary key (${u("tenant")}, ${u("field")}, ${u("value")})
);
create index if not exists ${name("uniqueValues", "field_idx")} on ${unique} (${u("field")});
create index if not exists ${name("uniqueValues", "record_idx")} on ${unique} (${u("record")});
${lockTable(unique)}

-- One row per live record and indexed field, empty values included, so a list
-- sorts and range-filters by a field through a btree on (field, value).
create table if not exists ${indexed} (
  ${v("tenant")} ${id} not null,
  ${v("field")} uuid not null references ${fields} (${f("id")}) on delete cascade,
  ${v("record")} uuid not null references ${records} (${r("id")}) on delete cascade,
  ${v("valueText")} text,
  ${v("valueNumber")} numeric,
  ${v("valueAt")} timestamptz,
  primary key (${v("record")}, ${v("field")})
);
create index if not exists ${name("indexValues", "text_idx")} on ${indexed} (${v("field")}, ${v("valueText")}, ${v("record")});
create index if not exists ${name("indexValues", "number_idx")} on ${indexed} (${v("field")}, ${v("valueNumber")}, ${v("record")});
create index if not exists ${name("indexValues", "time_idx")} on ${indexed} (${v("field")}, ${v("valueAt")}, ${v("record")});
${lockTable(indexed)}
`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  return `${schemaPreamble(ctx)}
-- Custom objects: entity types an organization defines at runtime, stored as
-- definitions and records in shared tables, with every value checked in the
-- database against the object's fields.
${tables(ctx)}${customObjectValueFunctions(ctx)}${customObjectDefinitionFunctions(ctx)}${customObjectRecordFunctions(ctx)}`;
}

function contract(): readonly BlockSqlContractFunction[] {
  const id = "{id}";

  return [
    {
      name: "create_custom_object",
      args: [id, "text", "text", "text", "text", "text", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "update_custom_object",
      args: ["uuid", "jsonb", "timestamptz"],
      returns: "jsonb",
    },
    {
      name: "archive_custom_object",
      args: ["uuid", "timestamptz"],
      returns: "jsonb",
    },
    { name: "restore_custom_object", args: ["uuid"], returns: "jsonb" },
    { name: "get_custom_object", args: [id, "text"], returns: "jsonb" },
    { name: "list_custom_objects", args: [id, "boolean"], returns: "jsonb" },
    {
      name: "create_custom_object_field",
      args: ["uuid", "jsonb", "timestamptz"],
      returns: "jsonb",
    },
    {
      name: "update_custom_object_field",
      args: ["uuid", "text", "jsonb", "timestamptz"],
      returns: "jsonb",
    },
    {
      name: "archive_custom_object_field",
      args: ["uuid", "text", "timestamptz"],
      returns: "jsonb",
    },
    {
      name: "restore_custom_object_field",
      args: ["uuid", "text", "timestamptz"],
      returns: "jsonb",
    },
    {
      name: "create_custom_object_record",
      args: [id, "text", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "update_custom_object_record",
      args: ["uuid", "jsonb", "timestamptz"],
      returns: "jsonb",
    },
    {
      name: "delete_custom_object_record",
      args: ["uuid", "timestamptz"],
      returns: "boolean",
    },
    { name: "get_custom_object_record", args: ["uuid"], returns: "jsonb" },
    {
      name: "list_custom_object_records",
      args: [id, "text", "jsonb", "text", "text", "text[]", "integer", "text"],
      returns: "jsonb",
    },
  ];
}

export const CUSTOM_OBJECTS: BlockSqlDefinition = {
  name: "custom-objects",
  scopes: ["tenant"],
  title: "Custom objects",
  description:
    "Entity types an organization defines at runtime: object and field definitions as rows, records in one shared table with every value checked in the database against the fields, unique and indexed fields through value tables, keyset lists with filters and sorts on field values, and records that register as one record type for comments, attachments, timeline and search.",
  requires: ["memberships", "permissions"],
  integrates: ["subjects", "outbox", "audit", "data-lifecycle"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  internal: [
    "custom_object_value_error",
    "custom_object_relation_exists",
    "custom_object_unique_key",
    "custom_object_check_data",
    "custom_object_refill_field",
    "custom_object_index_value",
    "custom_object_check_field",
    "custom_object_add_field",
  ],
  names: NAMES,
  contract,
  build,
};
