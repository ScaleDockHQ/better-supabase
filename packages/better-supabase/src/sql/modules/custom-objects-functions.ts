import type { BlockSqlContext } from "../context.ts";

import {
  CUSTOM_OBJECT_FIELD_TYPES,
  CUSTOM_OBJECT_INDEXED_TYPES,
  CUSTOM_OBJECT_KEY_PATTERN,
  CUSTOM_OBJECT_OPTIONS_MAX,
  CUSTOM_OBJECT_TITLE_TYPES,
  CUSTOM_OBJECT_UNIQUE_TYPES,
  CUSTOM_OBJECT_WIDENING_CHANGES,
} from "../../blocks/custom-objects/field-types.ts";
import { STALE_WRITE, STALE_WRITE_SQLSTATE } from "../../core/stale-write.ts";
import { sqlString } from "../../core/template.ts";
import { fail, raise, serviceGrant, userGrant } from "../shared.ts";
import { registeredSubjects } from "../subject-registry.ts";
import {
  customObjectAccess,
  keyText,
  sqlList,
} from "./custom-objects-access.ts";

/** The most objects and fields when the options leave them out. */
const MAX_OBJECTS = 50;
const MAX_FIELDS = 200;

function limitOf(ctx: BlockSqlContext, name: string, fallback: number): number {
  const value = ctx.number(name, fallback);

  if (!Number.isInteger(value) || value < 1 || value > 10_000) {
    throw new TypeError(
      `blocks.custom-objects.options.${name} must be a whole number from 1 to 10000`,
    );
  }

  return value;
}

/** The SQL that builds one object's JSON, with its fields, over row `row`. */
function objectJson(ctx: BlockSqlContext, row: string): string {
  const o = (column: string): string => ctx.col("objects", column);
  const f = (column: string): string => ctx.col("fields", column);

  const field = `jsonb_build_object('id', y.${f("id")}, 'key', y.${f("key")}, 'label', y.${f("label")}, 'type', y.${f("type")}, 'settings', y.${f("settings")}, 'target', y.${f("target")}, 'required', y.${f("required")}, 'unique', y.${f("unique")}, 'indexed', y.${f("indexed")}, 'position', y.${f("position")}, 'archivedAt', y.${f("archivedAt")}, 'createdAt', y.${f("createdAt")}, 'updatedAt', y.${f("updatedAt")})`;

  return `jsonb_build_object('id', ${row}.${o("id")}, 'organizationId', ${row}.${o("tenant")}, 'key', ${row}.${o("key")}, 'singularLabel', ${row}.${o("singularLabel")}, 'pluralLabel', ${row}.${o("pluralLabel")}, 'icon', ${row}.${o("icon")}, 'titleField', ${row}.${o("titleField")}, 'version', ${row}.${o("version")}, 'archivedAt', ${row}.${o("archivedAt")}, 'createdBy', ${row}.${o("createdBy")}, 'createdAt', ${row}.${o("createdAt")}, 'updatedAt', ${row}.${o("updatedAt")}, 'fields', coalesce((select jsonb_agg(${field} order by y.${f("position")}, y.${f("key")}) from ${ctx.table("fields")} y where y.${f("object")} = ${row}.${o("id")}), '[]'::jsonb))`;
}

/**
 * The object and field functions: define, change, archive and restore an object
 * and its fields, read one and list them. Every change to a field raises the
 * object's version and records `custom_object.updated`.
 */
export function customObjectDefinitionFunctions(ctx: BlockSqlContext): string {
  const fn = (name: string): string => ctx.fn(name);
  const id = ctx.idType;
  const access = customObjectAccess(ctx);
  const maxObjects = limitOf(ctx, "maxObjects", MAX_OBJECTS);
  const maxFields = limitOf(ctx, "maxFields", MAX_FIELDS);
  const objects = ctx.table("objects");
  const fields = ctx.table("fields");
  const records = ctx.table("records");
  const o = (column: string): string => ctx.col("objects", column);
  const f = (column: string): string => ctx.col("fields", column);
  const r = (column: string): string => ctx.col("records", column);
  const key = sqlString(CUSTOM_OBJECT_KEY_PATTERN);
  const manageText = keyText(access.manage);

  const recordTypes = registeredSubjects(ctx.subjects, ctx.naming)
    .filter((subject) => subject.tenant !== undefined)
    .map((subject) => subject.type);

  const widening = Object.entries(CUSTOM_OBJECT_WIDENING_CHANGES).flatMap(
    ([from, to]) => to.map((type) => `${from}>${type}`),
  );

  const invalidField = (message: string, ...args: string[]): string =>
    raise(message, "22023", "CUSTOM_OBJECT_FIELD_INVALID", ...args);

  const refused = (message: string, ...args: string[]): string =>
    raise(message, "PT409", "CUSTOM_OBJECT_FIELD_CHANGE_REFUSED", ...args);

  const event = (type: string, row: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${o("tenant")}, 'id', ${row}.${o("id")}, 'key', ${row}.${o("key")}, 'version', ${row}.${o("version")})`,
      subject: `'custom-objects/' || ${row}.${o("id")}::text`,
      tenant: `${row}.${o("tenant")}::text`,
      audit: {
        category: "configuration",
        targetType: "custom_object",
        recordId: `${row}.${o("id")}::text`,
        targetLabel: `${row}.${o("key")}`,
      },
    });

  // Loads the object for a definition change: locked, held by a manager, not
  // archived, and unchanged since expected_version when it is given.
  const lockObject = (
    object: string,
    expected: string,
  ): string => `select * into v_object from ${objects} x where x.${o("id")} = ${object} for update;
  if v_object.${o("id")} is null or not ${access.can(`v_object.${o("tenant")}`, `v_object.${o("id")}`, access.read)} then
    ${fail("CUSTOM_OBJECT_NOT_FOUND", "No custom object has this id", "P0002")}
  end if;
  ${access.require(`v_object.${o("tenant")}`, `v_object.${o("id")}`, access.manage, `You need ${manageText} to change a custom object`)}
  if ${expected} is not null and v_object.${o("updatedAt")} is distinct from ${expected} then
    ${fail(STALE_WRITE, "The custom object changed since it was read", STALE_WRITE_SQLSTATE)}
  end if;`;

  const live = `if v_object.${o("archivedAt")} is not null then
    ${raise("The custom object is archived; restore it first", "PT409", "CUSTOM_OBJECT_ARCHIVED")}
  end if;`;

  // Raises the version after a field change and records the change.
  const bump = `update ${objects} x set ${o("version")} = x.${o("version")} + 1, ${o("updatedAt")} = now()
  where x.${o("id")} = v_object.${o("id")}
  returning * into v_object;
  ${event("custom_object.updated", "v_object")}`;

  const loadField = (
    object: string,
    field: string,
  ): string => `select * into v_field from ${fields} x
  where x.${f("object")} = ${object} and x.${f("key")} = ${field}
  for update;
  if v_field.${f("id")} is null then
    ${fail("CUSTOM_OBJECT_FIELD_NOT_FOUND", "The custom object has no such field", "P0002")}
  end if;`;

  const liveRecords = (alias: string): string =>
    `${alias}.${r("tenant")} = v_field.${f("tenant")} and ${alias}.${r("object")} = v_field.${f("object")} and ${alias}.${r("archivedAt")} is null`;

  return `
-- Checks a field definition before it is stored: its key, label and type, the
-- settings its type takes, the target of a relation, and that unique and
-- indexed suit the type.
create or replace function ${fn("custom_object_check_field")}(field ${fields})
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_allowed text[];
  v_options jsonb;
begin
  if field.${f("key")} is null or field.${f("key")} !~ ${key} then
    ${invalidField("A field key is lower case letters, digits and underscores, starting with a letter")}
  end if;
  if field.${f("label")} is null or length(field.${f("label")}) not between 1 and 200 then
    ${invalidField("%: a field needs a label of 1 to 200 characters", `field.${f("key")}`)}
  end if;
  if field.${f("type")} is null or field.${f("type")} not in (${sqlList(CUSTOM_OBJECT_FIELD_TYPES)}) then
    ${invalidField(`%: the type must be one of ${CUSTOM_OBJECT_FIELD_TYPES.join(", ")}`, `field.${f("key")}`)}
  end if;
  if field.${f("settings")} is null or jsonb_typeof(field.${f("settings")}) <> 'object' then
    ${invalidField("%: settings must be an object", `field.${f("key")}`)}
  end if;
  v_allowed := case field.${f("type")}
    when 'select' then array['options']
    when 'multi_select' then array['options']
    when 'number' then array['scale']
    when 'money' then array['currency']
    else array[]::text[]
  end;
  if exists (select 1 from jsonb_object_keys(field.${f("settings")}) k where k <> all (v_allowed)) then
    ${invalidField("%: a % field takes only these settings: %", `field.${f("key")}`, `field.${f("type")}`, "array_to_string(v_allowed, ', ')")}
  end if;
  if field.${f("type")} in ('select', 'multi_select') then
    v_options := field.${f("settings")} -> 'options';
    if v_options is null or jsonb_typeof(v_options) <> 'array'
      or jsonb_array_length(v_options) not between 1 and ${String(CUSTOM_OBJECT_OPTIONS_MAX)}
      or exists (
        select 1 from jsonb_array_elements(v_options) e
        where jsonb_typeof(e) <> 'object' or jsonb_typeof(e -> 'value') is distinct from 'string'
          or length(e ->> 'value') not between 1 and 100
          or (e ? 'label' and jsonb_typeof(e -> 'label') <> 'string')
      )
      or (select count(distinct e ->> 'value') from jsonb_array_elements(v_options) e) <> jsonb_array_length(v_options) then
      ${invalidField(`%: options is a list of 1 to ${String(CUSTOM_OBJECT_OPTIONS_MAX)} distinct { value, label }`, `field.${f("key")}`)}
    end if;
  end if;
  if field.${f("settings")} ? 'scale' and (
    jsonb_typeof(field.${f("settings")} -> 'scale') <> 'number'
    or (field.${f("settings")} ->> 'scale') !~ '^[0-9]+$'
    or (field.${f("settings")} ->> 'scale')::integer > 10
  ) then
    ${invalidField("%: scale is a whole number of decimals from 0 to 10", `field.${f("key")}`)}
  end if;
  if field.${f("settings")} ? 'currency' and coalesce(field.${f("settings")} ->> 'currency', '') !~ '^[A-Z]{3}$' then
    ${invalidField("%: currency is an ISO 4217 code", `field.${f("key")}`)}
  end if;
  if field.${f("type")} = 'relation' then
    if field.${f("target")} is null then
      ${invalidField("%: a relation needs a target: a record type, or object:<key>", `field.${f("key")}`)}
    end if;
    if field.${f("target")} like 'object:%' then
      if not exists (
        select 1 from ${objects} x
        where x.${o("tenant")} = field.${f("tenant")} and x.${o("key")} = substr(field.${f("target")}, 8)
      ) then
        ${invalidField("%: the target names no custom object of this organization", `field.${f("key")}`)}
      end if;
    elsif field.${f("target")} <> all (${recordTypes.length === 0 ? "array[]::text[]" : `array[${sqlList(recordTypes)}]`}) then
      ${invalidField("%: the target is not a record type with a tenant", `field.${f("key")}`)}
    end if;
  elsif field.${f("target")} is not null then
    ${invalidField("%: only a relation has a target", `field.${f("key")}`)}
  end if;
  if field.${f("unique")} and field.${f("type")} not in (${sqlList(CUSTOM_OBJECT_UNIQUE_TYPES)}) then
    ${invalidField("%: a % field cannot be unique", `field.${f("key")}`, `field.${f("type")}`)}
  end if;
  if field.${f("indexed")} and field.${f("type")} not in (${sqlList(CUSTOM_OBJECT_INDEXED_TYPES)}) then
    ${invalidField("%: a % field cannot be indexed", `field.${f("key")}`, `field.${f("type")}`)}
  end if;
end;
$$;
${serviceGrant(`${fn("custom_object_check_field")}(${fields})`)}

-- Adds one field from its JSON spec { key, label, type, settings, target,
-- required, unique, indexed, position } to a live object, within the cap. A
-- required field needs an object without live records.
create or replace function ${fn("custom_object_add_field")}(object uuid, spec jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object ${objects};
  v_field ${fields};
begin
  select * into v_object from ${objects} x where x.${o("id")} = custom_object_add_field.object;
  if custom_object_add_field.spec is null or jsonb_typeof(custom_object_add_field.spec) <> 'object' then
    ${invalidField("A field is an object { key, label, type, ... }")}
  end if;
  if exists (
    select 1 from jsonb_object_keys(custom_object_add_field.spec) k
    where k not in ('key', 'label', 'type', 'settings', 'target', 'required', 'unique', 'indexed', 'position')
  ) then
    ${invalidField("A field takes key, label, type, settings, target, required, unique, indexed and position")}
  end if;
  if (select count(*) from ${fields} x where x.${f("object")} = v_object.${o("id")}) >= ${String(maxFields)} then
    ${raise(`A custom object has at most ${String(maxFields)} fields, archived ones included`, "PT409", "CUSTOM_OBJECT_LIMIT_REACHED")}
  end if;
  v_field.${f("id")} := gen_random_uuid();
  v_field.${f("tenant")} := v_object.${o("tenant")};
  v_field.${f("object")} := v_object.${o("id")};
  v_field.${f("key")} := custom_object_add_field.spec ->> 'key';
  v_field.${f("label")} := custom_object_add_field.spec ->> 'label';
  v_field.${f("type")} := custom_object_add_field.spec ->> 'type';
  v_field.${f("settings")} := coalesce(custom_object_add_field.spec -> 'settings', '{}'::jsonb);
  v_field.${f("target")} := custom_object_add_field.spec ->> 'target';
  v_field.${f("required")} := coalesce((custom_object_add_field.spec ->> 'required')::boolean, false);
  v_field.${f("unique")} := coalesce((custom_object_add_field.spec ->> 'unique')::boolean, false);
  v_field.${f("indexed")} := coalesce((custom_object_add_field.spec ->> 'indexed')::boolean, false);
  v_field.${f("position")} := coalesce((custom_object_add_field.spec ->> 'position')::integer,
    (select coalesce(max(x.${f("position")}) + 1, 0) from ${fields} x where x.${f("object")} = v_object.${o("id")}));
  v_field.${f("createdAt")} := now();
  v_field.${f("updatedAt")} := now();
  perform ${fn("custom_object_check_field")}(v_field);
  if exists (select 1 from ${fields} x where x.${f("object")} = v_object.${o("id")} and x.${f("key")} = v_field.${f("key")}) then
    ${raise("%: the object has a field with this key, maybe archived", "PT409", "CUSTOM_OBJECT_FIELD_KEY_TAKEN", `v_field.${f("key")}`)}
  end if;
  if v_field.${f("required")} and exists (select 1 from ${records} x where ${liveRecords("x")}) then
    ${refused("%: a new field on an object with records cannot be required; add it, fill it in, then require it", `v_field.${f("key")}`)}
  end if;
  insert into ${fields} values (v_field.*);
  if v_field.${f("indexed")} then
    perform ${fn("custom_object_refill_field")}(v_field.${f("id")});
  end if;
end;
$$;
${serviceGrant(`${fn("custom_object_add_field")}(uuid, jsonb)`)}

-- Defines an object in tenant with its first fields. key never changes; it
-- names the object in URLs, relations and code. Needs ${manageText}.
create or replace function ${fn("create_custom_object")}(tenant ${id}, key text, singular_label text, plural_label text, icon text default null, title_field text default null, fields jsonb default '[]')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object ${objects};
  v_spec jsonb;
begin
  ${access.require("create_custom_object.tenant", "null::uuid", access.manage, `You need ${manageText} to define a custom object`)}
  if create_custom_object.key is null or create_custom_object.key !~ ${key} then
    ${fail("CUSTOM_OBJECT_INVALID", "An object key is lower case letters, digits and underscores, starting with a letter", "22023")}
  end if;
  if coalesce(length(create_custom_object.singular_label), 0) not between 1 and 100
    or coalesce(length(create_custom_object.plural_label), 0) not between 1 and 100 then
    ${fail("CUSTOM_OBJECT_INVALID", "An object needs singular and plural labels of 1 to 100 characters", "22023")}
  end if;
  if create_custom_object.fields is null or jsonb_typeof(create_custom_object.fields) <> 'array' then
    ${fail("CUSTOM_OBJECT_INVALID", "fields must be a list", "22023")}
  end if;
  perform pg_advisory_xact_lock(hashtextextended('custom_objects:' || create_custom_object.tenant::text, 0));
  if (select count(*) from ${objects} x where x.${o("tenant")} = create_custom_object.tenant and x.${o("archivedAt")} is null) >= ${String(maxObjects)} then
    ${raise(`An organization has at most ${String(maxObjects)} live custom objects`, "PT409", "CUSTOM_OBJECT_LIMIT_REACHED")}
  end if;
  if exists (select 1 from ${objects} x where x.${o("tenant")} = create_custom_object.tenant and x.${o("key")} = create_custom_object.key) then
    ${raise("The organization has a custom object with this key, maybe archived", "PT409", "CUSTOM_OBJECT_KEY_TAKEN")}
  end if;
  insert into ${objects} (${o("tenant")}, ${o("key")}, ${o("singularLabel")}, ${o("pluralLabel")}, ${o("icon")}, ${o("createdBy")})
  values (create_custom_object.tenant, create_custom_object.key, create_custom_object.singular_label, create_custom_object.plural_label, create_custom_object.icon, auth.uid())
  returning * into v_object;
  for v_spec in select e from jsonb_array_elements(create_custom_object.fields) e loop
    perform ${fn("custom_object_add_field")}(v_object.${o("id")}, v_spec);
  end loop;
  if create_custom_object.title_field is not null then
    if not exists (
      select 1 from ${fields} x
      where x.${f("object")} = v_object.${o("id")} and x.${f("key")} = create_custom_object.title_field
        and x.${f("type")} in (${sqlList(CUSTOM_OBJECT_TITLE_TYPES)})
    ) then
      ${fail("CUSTOM_OBJECT_INVALID", `title_field must name a field of type ${CUSTOM_OBJECT_TITLE_TYPES.join(", ")}`, "22023")}
    end if;
    update ${objects} x set ${o("titleField")} = create_custom_object.title_field
    where x.${o("id")} = v_object.${o("id")}
    returning * into v_object;
  end if;
  ${event("custom_object.created", "v_object")}
  return ${objectJson(ctx, "v_object")};
end;
$$;
${userGrant(`${fn("create_custom_object")}(${id}, text, text, text, text, text, jsonb)`)}

-- Changes an object's singularLabel, pluralLabel, icon or titleField (null
-- clears it). The key never changes. Titles of the records follow.
create or replace function ${fn("update_custom_object")}(object uuid, changes jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object ${objects};
  v_title text;
begin
  ${lockObject("update_custom_object.object", "update_custom_object.expected_version")}
  ${live}
  if update_custom_object.changes is null or jsonb_typeof(update_custom_object.changes) <> 'object'
    or exists (
      select 1 from jsonb_object_keys(update_custom_object.changes) k
      where k not in ('singularLabel', 'pluralLabel', 'icon', 'titleField')
    ) then
    ${fail("CUSTOM_OBJECT_INVALID", "changes takes singularLabel, pluralLabel, icon and titleField; the key never changes", "22023")}
  end if;
  v_title := case when update_custom_object.changes ? 'titleField'
    then update_custom_object.changes ->> 'titleField' else v_object.${o("titleField")} end;
  if v_title is not null and not exists (
    select 1 from ${fields} x
    where x.${f("object")} = v_object.${o("id")} and x.${f("key")} = v_title and x.${f("archivedAt")} is null
      and x.${f("type")} in (${sqlList(CUSTOM_OBJECT_TITLE_TYPES)})
  ) then
    ${fail("CUSTOM_OBJECT_INVALID", `titleField must name a live field of type ${CUSTOM_OBJECT_TITLE_TYPES.join(", ")}`, "22023")}
  end if;
  update ${objects} x set
    ${o("singularLabel")} = coalesce(update_custom_object.changes ->> 'singularLabel', x.${o("singularLabel")}),
    ${o("pluralLabel")} = coalesce(update_custom_object.changes ->> 'pluralLabel', x.${o("pluralLabel")}),
    ${o("icon")} = case when update_custom_object.changes ? 'icon' then update_custom_object.changes ->> 'icon' else x.${o("icon")} end,
    ${o("titleField")} = v_title,
    ${o("version")} = x.${o("version")} + 1,
    ${o("updatedAt")} = now()
  where x.${o("id")} = v_object.${o("id")}
  returning * into v_object;
  -- The before trigger recomputes each title; the data stays as it is.
  update ${records} x set ${r("updatedAt")} = x.${r("updatedAt")}
  where x.${r("tenant")} = v_object.${o("tenant")} and x.${r("object")} = v_object.${o("id")};
  ${event("custom_object.updated", "v_object")}
  return ${objectJson(ctx, "v_object")};
end;
$$;
${userGrant(`${fn("update_custom_object")}(uuid, jsonb, timestamptz)`)}

-- Archives an object: its definition and records stay, new records and
-- changes are refused, and it leaves the cap. restore_custom_object undoes it.
create or replace function ${fn("archive_custom_object")}(object uuid, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object ${objects};
begin
  ${lockObject("archive_custom_object.object", "archive_custom_object.expected_version")}
  if v_object.${o("archivedAt")} is null then
    update ${objects} x set ${o("archivedAt")} = now(), ${o("updatedAt")} = now()
    where x.${o("id")} = v_object.${o("id")}
    returning * into v_object;
    ${event("custom_object.archived", "v_object")}
  end if;
  return ${objectJson(ctx, "v_object")};
end;
$$;
${userGrant(`${fn("archive_custom_object")}(uuid, timestamptz)`)}

create or replace function ${fn("restore_custom_object")}(object uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object ${objects};
begin
  ${lockObject("restore_custom_object.object", "null::timestamptz")}
  if v_object.${o("archivedAt")} is not null then
    if (select count(*) from ${objects} x where x.${o("tenant")} = v_object.${o("tenant")} and x.${o("archivedAt")} is null) >= ${String(maxObjects)} then
      ${raise(`An organization has at most ${String(maxObjects)} live custom objects`, "PT409", "CUSTOM_OBJECT_LIMIT_REACHED")}
    end if;
    update ${objects} x set ${o("archivedAt")} = null, ${o("updatedAt")} = now()
    where x.${o("id")} = v_object.${o("id")}
    returning * into v_object;
    ${event("custom_object.restored", "v_object")}
  end if;
  return ${objectJson(ctx, "v_object")};
end;
$$;
${userGrant(`${fn("restore_custom_object")}(uuid)`)}

-- One object by key, with every field (archived ones carry archivedAt), or
-- null when the caller cannot read it.
create or replace function ${fn("get_custom_object")}(tenant ${id}, key text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select ${objectJson(ctx, "x")}
  from ${objects} x
  where x.${o("tenant")} = get_custom_object.tenant and x.${o("key")} = get_custom_object.key
    and ${access.can(`x.${o("tenant")}`, `x.${o("id")}`, access.read)}
$$;
${userGrant(`${fn("get_custom_object")}(${id}, text)`)}

-- The objects of tenant the caller can read, by plural label. The cap keeps
-- the list short, so it has no pages.
create or replace function ${fn("list_custom_objects")}(tenant ${id}, include_archived boolean default false)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(${objectJson(ctx, "x")} order by lower(x.${o("pluralLabel")}), x.${o("key")}), '[]'::jsonb)
  from ${objects} x
  where x.${o("tenant")} = list_custom_objects.tenant
    and (list_custom_objects.include_archived or x.${o("archivedAt")} is null)
    and ${access.can(`x.${o("tenant")}`, `x.${o("id")}`, access.read)}
$$;
${userGrant(`${fn("list_custom_objects")}(${id}, boolean)`)}

-- Adds a field to an object. expected_version is the object's updatedAt.
create or replace function ${fn("create_custom_object_field")}(object uuid, field jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object ${objects};
begin
  ${lockObject("create_custom_object_field.object", "create_custom_object_field.expected_version")}
  ${live}
  perform ${fn("custom_object_add_field")}(v_object.${o("id")}, create_custom_object_field.field);
  ${bump}
  return ${objectJson(ctx, "v_object")};
end;
$$;
${userGrant(`${fn("create_custom_object_field")}(uuid, jsonb, timestamptz)`)}

-- Changes a field's label, type, settings, target, required, unique, indexed
-- or position. A change of type, settings or target re-checks every stored
-- value unless it only widens (${widening.join(", ")}), and is refused when
-- one fails. required needs every live record to hold a value, and unique
-- needs the values to differ.
create or replace function ${fn("update_custom_object_field")}(object uuid, key text, changes jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object ${objects};
  v_field ${fields};
  v_old ${fields};
  v_bad uuid;
begin
  ${lockObject("update_custom_object_field.object", "update_custom_object_field.expected_version")}
  ${live}
  ${loadField(`v_object.${o("id")}`, "update_custom_object_field.key")}
  if v_field.${f("archivedAt")} is not null then
    ${refused("%: the field is archived; restore it first", `v_field.${f("key")}`)}
  end if;
  if update_custom_object_field.changes is null or jsonb_typeof(update_custom_object_field.changes) <> 'object'
    or exists (
      select 1 from jsonb_object_keys(update_custom_object_field.changes) k
      where k not in ('label', 'type', 'settings', 'target', 'required', 'unique', 'indexed', 'position')
    ) then
    ${invalidField("changes takes label, type, settings, target, required, unique, indexed and position; the key never changes")}
  end if;
  v_old := v_field;
  v_field.${f("label")} := coalesce(update_custom_object_field.changes ->> 'label', v_field.${f("label")});
  v_field.${f("type")} := coalesce(update_custom_object_field.changes ->> 'type', v_field.${f("type")});
  v_field.${f("settings")} := coalesce(update_custom_object_field.changes -> 'settings', v_field.${f("settings")});
  v_field.${f("target")} := case when update_custom_object_field.changes ? 'target'
    then update_custom_object_field.changes ->> 'target' else v_field.${f("target")} end;
  v_field.${f("required")} := coalesce((update_custom_object_field.changes ->> 'required')::boolean, v_field.${f("required")});
  v_field.${f("unique")} := coalesce((update_custom_object_field.changes ->> 'unique')::boolean, v_field.${f("unique")});
  v_field.${f("indexed")} := coalesce((update_custom_object_field.changes ->> 'indexed')::boolean, v_field.${f("indexed")});
  v_field.${f("position")} := coalesce((update_custom_object_field.changes ->> 'position')::integer, v_field.${f("position")});
  perform ${fn("custom_object_check_field")}(v_field);
  if v_object.${o("titleField")} = v_field.${f("key")} and v_field.${f("type")} not in (${sqlList(CUSTOM_OBJECT_TITLE_TYPES)}) then
    ${refused("%: the title field must keep a type a title can show", `v_field.${f("key")}`)}
  end if;
  if (v_field.${f("type")}, v_field.${f("settings")}, v_field.${f("target")}) is distinct from (v_old.${f("type")}, v_old.${f("settings")}, v_old.${f("target")})
    and not (
      v_field.${f("settings")} = v_old.${f("settings")}
      and v_field.${f("target")} is not distinct from v_old.${f("target")}
      and (v_old.${f("type")} || '>' || v_field.${f("type")}) in (${widening.length === 0 ? "''" : sqlList(widening)})
    ) then
    select x.${r("id")} into v_bad from ${records} x
    where ${liveRecords("x")} and x.${r("data")} ? v_field.${f("key")}
      and ${fn("custom_object_value_error")}(x.${r("tenant")}, v_field.${f("type")}, v_field.${f("settings")}, v_field.${f("target")}, x.${r("data")} -> v_field.${f("key")}) is not null
    limit 1;
    if v_bad is not null then
      ${refused("%: record % holds a value the changed field would refuse", `v_field.${f("key")}`, "v_bad")}
    end if;
  end if;
  if v_field.${f("required")} and not v_old.${f("required")} and exists (
    select 1 from ${records} x where ${liveRecords("x")} and not (x.${r("data")} ? v_field.${f("key")})
  ) then
    ${refused("%: some records hold no value, so the field cannot be required yet", `v_field.${f("key")}`)}
  end if;
  update ${fields} x set
    ${f("label")} = v_field.${f("label")},
    ${f("type")} = v_field.${f("type")},
    ${f("settings")} = v_field.${f("settings")},
    ${f("target")} = v_field.${f("target")},
    ${f("required")} = v_field.${f("required")},
    ${f("unique")} = v_field.${f("unique")},
    ${f("indexed")} = v_field.${f("indexed")},
    ${f("position")} = v_field.${f("position")},
    ${f("updatedAt")} = now()
  where x.${f("id")} = v_field.${f("id")};
  if (v_field.${f("type")}, v_field.${f("unique")}, v_field.${f("indexed")}) is distinct from (v_old.${f("type")}, v_old.${f("unique")}, v_old.${f("indexed")}) then
    perform ${fn("custom_object_refill_field")}(v_field.${f("id")});
  end if;
  ${bump}
  return ${objectJson(ctx, "v_object")};
end;
$$;
${userGrant(`${fn("update_custom_object_field")}(uuid, text, jsonb, timestamptz)`)}

-- Archives a field: new writes may not set it, its stored values stay, and it
-- no longer checks, sorts or keeps values unique. The title field cannot go.
create or replace function ${fn("archive_custom_object_field")}(object uuid, key text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object ${objects};
  v_field ${fields};
begin
  ${lockObject("archive_custom_object_field.object", "archive_custom_object_field.expected_version")}
  ${live}
  ${loadField(`v_object.${o("id")}`, "archive_custom_object_field.key")}
  if v_object.${o("titleField")} = v_field.${f("key")} then
    ${refused("%: the field is the title field; pick another title field first", `v_field.${f("key")}`)}
  end if;
  if v_field.${f("archivedAt")} is null then
    update ${fields} x set ${f("archivedAt")} = now(), ${f("updatedAt")} = now() where x.${f("id")} = v_field.${f("id")};
    perform ${fn("custom_object_refill_field")}(v_field.${f("id")});
    ${bump}
  end if;
  return ${objectJson(ctx, "v_object")};
end;
$$;
${userGrant(`${fn("archive_custom_object_field")}(uuid, text, timestamptz)`)}

-- Restores an archived field with the values records kept. A required field
-- needs a value in every live record, and a unique one distinct values.
create or replace function ${fn("restore_custom_object_field")}(object uuid, key text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object ${objects};
  v_field ${fields};
begin
  ${lockObject("restore_custom_object_field.object", "restore_custom_object_field.expected_version")}
  ${live}
  ${loadField(`v_object.${o("id")}`, "restore_custom_object_field.key")}
  if v_field.${f("archivedAt")} is not null then
    if v_field.${f("required")} and exists (
      select 1 from ${records} x where ${liveRecords("x")} and not (x.${r("data")} ? v_field.${f("key")})
    ) then
      ${refused("%: records written while the field was archived hold no value for it", `v_field.${f("key")}`)}
    end if;
    update ${fields} x set ${f("archivedAt")} = null, ${f("updatedAt")} = now() where x.${f("id")} = v_field.${f("id")};
    perform ${fn("custom_object_refill_field")}(v_field.${f("id")});
    ${bump}
  end if;
  return ${objectJson(ctx, "v_object")};
end;
$$;
${userGrant(`${fn("restore_custom_object_field")}(uuid, text, timestamptz)`)}
`;
}
