import type { BlockSqlContext } from "../context.ts";

import {
  CUSTOM_OBJECT_LONG_TEXT_MAX,
  CUSTOM_OBJECT_OPTIONS_MAX,
  CUSTOM_OBJECT_TEXT_MAX,
} from "../../blocks/custom-objects/field-types.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import { formatConditions } from "../format-checks.ts";
import {
  activeMembership,
  raise,
  serviceGrant,
  triggerGrant,
} from "../shared.ts";
import {
  registeredIdMatches,
  registeredSubjects,
} from "../subject-registry.ts";

/**
 * The record types a relation field can point at, with a tenant column: the
 * `exists` branch of `custom_object_relation_exists` for each.
 */
function subjectBranches(ctx: BlockSqlContext): string {
  const branches = registeredSubjects(ctx.subjects, ctx.naming).flatMap(
    (subject) => {
      if (subject.tenant === undefined) {
        return [];
      }

      const deleted =
        subject.config.deletedAt === undefined
          ? ""
          : ` and s.${sqlIdent(subject.config.deletedAt)} is null`;

      return [
        `    when ${sqlString(subject.type)} then
      return exists (select 1 from ${subject.qualified} s where ${registeredIdMatches(subject, "custom_object_relation_exists.value")} and s.${subject.tenant} = custom_object_relation_exists.tenant${deleted});`,
      ];
    },
  );

  return branches.length === 0
    ? "    when '' then return false;"
    : branches.join("\n");
}

/**
 * The functions that check a record's data against its object's fields, and the
 * triggers on the records table that run them on every write, keep the title in
 * step and maintain the unique and index value tables.
 */
export function customObjectValueFunctions(ctx: BlockSqlContext): string {
  const fn = (name: string): string => ctx.fn(name);
  const id = ctx.idType;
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
  const members = ctx.of("memberships");
  const m = (column: string): string => members.col("memberships", column);
  const text = "custom_object_value_error.value #>> '{}'";

  const email = formatConditions("email", text, ctx.schema).join(" and ");
  const url = formatConditions("url", text, ctx.schema).join(" and ");

  const invalid = (message: string, ...args: string[]): string =>
    raise(message, "22023", "CUSTOM_OBJECT_DATA_INVALID", ...args);

  return `
-- Why one value does not fit a field of type, settings and target, or null
-- when it fits. Relations and users are looked up in the tenant.
create or replace function ${fn("custom_object_value_error")}(tenant ${id}, type text, settings jsonb, target text, value jsonb)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_text text;
  v_item jsonb;
  v_options jsonb := coalesce(custom_object_value_error.settings -> 'options', '[]'::jsonb);
begin
  case custom_object_value_error.type
    when 'text', 'long_text', 'email', 'url' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string' then
        return 'must be text';
      end if;
      v_text := ${text};
      if custom_object_value_error.type = 'long_text' then
        if length(v_text) > ${String(CUSTOM_OBJECT_LONG_TEXT_MAX)} then
          return 'must be at most ${String(CUSTOM_OBJECT_LONG_TEXT_MAX)} characters';
        end if;
      elsif length(v_text) > ${String(CUSTOM_OBJECT_TEXT_MAX)} then
        return 'must be at most ${String(CUSTOM_OBJECT_TEXT_MAX)} characters';
      end if;
      if custom_object_value_error.type = 'email' and not (${email}) then
        return 'must be an email address';
      end if;
      if custom_object_value_error.type = 'url' and not (${url}) then
        return 'must be an http or https URL';
      end if;
    when 'number' then
      if jsonb_typeof(custom_object_value_error.value) <> 'number' then
        return 'must be a number';
      end if;
      if custom_object_value_error.settings ? 'scale'
        and scale((${text})::numeric) > (custom_object_value_error.settings ->> 'scale')::integer then
        return format('must have at most %s decimals', custom_object_value_error.settings ->> 'scale');
      end if;
    when 'money' then
      if jsonb_typeof(custom_object_value_error.value) <> 'object'
        or (select count(*) from jsonb_object_keys(custom_object_value_error.value)) <> 2
        or jsonb_typeof(custom_object_value_error.value -> 'amount') is distinct from 'string'
        or jsonb_typeof(custom_object_value_error.value -> 'currency') is distinct from 'string' then
        return 'must be { amount, currency } with the amount in minor units as text';
      end if;
      if (custom_object_value_error.value ->> 'amount') !~ '^-?[0-9]{1,18}$' then
        return 'amount must be a whole number of minor units as text';
      end if;
      if (custom_object_value_error.value ->> 'currency') !~ '^[A-Z]{3}$' then
        return 'currency must be an ISO 4217 code';
      end if;
      if custom_object_value_error.settings ? 'currency'
        and (custom_object_value_error.value ->> 'currency') <> (custom_object_value_error.settings ->> 'currency') then
        return format('must be in %s', custom_object_value_error.settings ->> 'currency');
      end if;
    when 'date' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or ${text} !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        or not pg_input_is_valid(${text}, 'date') then
        return 'must be a date as YYYY-MM-DD';
      end if;
    when 'datetime' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or ${text} !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2}(\\.[0-9]{1,6})?)?(Z|[+-][0-9]{2}:[0-9]{2})$'
        or not pg_input_is_valid(${text}, 'timestamptz') then
        return 'must be an ISO 8601 date and time with an offset';
      end if;
    when 'boolean' then
      if jsonb_typeof(custom_object_value_error.value) <> 'boolean' then
        return 'must be true or false';
      end if;
    when 'select' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or not exists (select 1 from jsonb_array_elements(v_options) x where x ->> 'value' = ${text}) then
        return 'must be one of the options';
      end if;
    when 'multi_select' then
      if jsonb_typeof(custom_object_value_error.value) <> 'array' then
        return 'must be a list of options';
      end if;
      if jsonb_array_length(custom_object_value_error.value) > ${String(CUSTOM_OBJECT_OPTIONS_MAX)}
        or (select count(distinct e) from jsonb_array_elements(custom_object_value_error.value) e)
          <> jsonb_array_length(custom_object_value_error.value) then
        return 'must list each option once';
      end if;
      for v_item in select e from jsonb_array_elements(custom_object_value_error.value) e loop
        if jsonb_typeof(v_item) <> 'string'
          or not exists (select 1 from jsonb_array_elements(v_options) x where x ->> 'value' = v_item #>> '{}') then
          return 'must list only the options';
        end if;
      end loop;
    when 'user' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or not pg_input_is_valid(${text}, 'uuid')
        or not exists (
          select 1 from ${members.table("memberships")} mm
          where mm.${m("tenant")} = custom_object_value_error.tenant
            and mm.${m("user")} = (${text})::uuid${activeMembership(ctx, "mm")}
        ) then
        return 'must be a member of the organization';
      end if;
    when 'relation' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or not ${fn("custom_object_relation_exists")}(custom_object_value_error.tenant, custom_object_value_error.target, ${text}) then
        return format('must be the id of a %s in the organization', custom_object_value_error.target);
      end if;
    else
      return format('has the unknown type %s', custom_object_value_error.type);
  end case;
  return null;
end;
$$;
${serviceGrant(`${fn("custom_object_value_error")}(${id}, text, jsonb, text, jsonb)`)}

-- Whether value is the id of a live record of target in tenant: a record type
-- of config.recordTypes, or object:<key> for a custom object's record.
create or replace function ${fn("custom_object_relation_exists")}(tenant ${id}, target text, value text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if custom_object_relation_exists.target like 'object:%' then
    return pg_input_is_valid(custom_object_relation_exists.value, 'uuid') and exists (
      select 1 from ${records} x
      where x.${r("id")} = custom_object_relation_exists.value::uuid
        and x.${r("tenant")} = custom_object_relation_exists.tenant
        and x.${r("objectKey")} = substr(custom_object_relation_exists.target, 8)
        and x.${r("archivedAt")} is null
    );
  end if;
  case custom_object_relation_exists.target
${subjectBranches(ctx)}
    else
      return false;
  end case;
end;
$$;
${serviceGrant(`${fn("custom_object_relation_exists")}(${id}, text, text)`)}

-- The text a unique field compares: case and surrounding space folded for
-- text, the number without trailing zeros, the instant in UTC. Long text is
-- hashed so the key fits a btree entry.
create or replace function ${fn("custom_object_unique_key")}(type text, value jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select case when length(k) > 200 then 'md5:' || md5(k) else k end
  from (select case custom_object_unique_key.type
    when 'number' then trim_scale((custom_object_unique_key.value #>> '{}')::numeric)::text
    when 'datetime' then to_char((custom_object_unique_key.value #>> '{}')::timestamptz at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US')
    when 'date' then custom_object_unique_key.value #>> '{}'
    else lower(btrim(custom_object_unique_key.value #>> '{}'))
  end as k) x
$$;
${serviceGrant(`${fn("custom_object_unique_key")}(text, jsonb)`)}

-- Checks data for a record of object: an object, only active fields (a value
-- an archived field kept from previous may stay), every required field set,
-- every value fitting its field. Unchanged values are not checked again.
-- Returns data without its null values.
create or replace function ${fn("custom_object_check_data")}(object uuid, tenant ${id}, data jsonb, previous jsonb default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_data jsonb;
  v_key text;
  v_field record;
  v_value jsonb;
  v_error text;
begin
  if custom_object_check_data.data is null or jsonb_typeof(custom_object_check_data.data) <> 'object' then
    ${invalid("data must be a JSON object")}
  end if;
  select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) into v_data
  from jsonb_each(custom_object_check_data.data) e
  where e.value <> 'null'::jsonb;
  for v_key in select k from jsonb_object_keys(v_data) k loop
    if not exists (
      select 1 from ${fields} x
      where x.${f("object")} = custom_object_check_data.object and x.${f("key")} = v_key and x.${f("archivedAt")} is null
    ) and (custom_object_check_data.previous -> v_key) is distinct from (v_data -> v_key) then
      ${invalid("%: the object has no such field", "v_key")}
    end if;
  end loop;
  for v_field in
    select x.${f("key")} as key, x.${f("type")} as type, x.${f("settings")} as settings, x.${f("target")} as target, x.${f("required")} as required
    from ${fields} x
    where x.${f("object")} = custom_object_check_data.object and x.${f("archivedAt")} is null
  loop
    v_value := v_data -> v_field.key;
    if v_value is null then
      if v_field.required then
        ${invalid("%: a value is required", "v_field.key")}
      end if;
      continue;
    end if;
    if (custom_object_check_data.previous -> v_field.key) = v_value then
      continue;
    end if;
    v_error := ${fn("custom_object_value_error")}(custom_object_check_data.tenant, v_field.type, v_field.settings, v_field.target, v_value);
    if v_error is not null then
      ${invalid("%: %", "v_field.key", "v_error")}
    end if;
  end loop;
  return v_data;
end;
$$;
${serviceGrant(`${fn("custom_object_check_data")}(uuid, ${id}, jsonb, jsonb)`)}

-- Before a record is written: its object is live and in the record's tenant,
-- its data fits the fields, and object_key and title follow the object.
create or replace function ${fn("custom_object_record_check")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object ${objects};
begin
  select * into v_object from ${objects} x
  where x.${o("id")} = new.${r("object")} and x.${o("tenant")} = new.${r("tenant")};
  if v_object.${o("id")} is null then
    ${raise("The custom object does not exist in this organization", "P0002", "CUSTOM_OBJECT_NOT_FOUND")}
  end if;
  if tg_op = 'UPDATE' and new.${r("object")} <> old.${r("object")} then
    ${raise("A record stays with its object", "22023", "CUSTOM_OBJECT_DATA_INVALID")}
  end if;
  if tg_op = 'INSERT' or new.${r("data")} is distinct from old.${r("data")} then
    if v_object.${o("archivedAt")} is not null then
      ${raise("The custom object is archived; restore it to change its records", "PT409", "CUSTOM_OBJECT_ARCHIVED")}
    end if;
    new.${r("data")} := ${fn("custom_object_check_data")}(new.${r("object")}, new.${r("tenant")}, new.${r("data")}, case when tg_op = 'UPDATE' then old.${r("data")} end);
  end if;
  new.${r("objectKey")} := v_object.${o("key")};
  new.${r("title")} := coalesce(
    nullif(left(new.${r("data")} ->> v_object.${o("titleField")}, 500), ''),
    v_object.${o("singularLabel")} || ' ' || left(new.${r("id")}::text, 8)
  );
  return new;
end;
$$;
${triggerGrant(`${fn("custom_object_record_check")}()`)}
drop trigger if exists ${ctx.trigger("custom_object_record_check")} on ${records};
create trigger ${ctx.trigger("custom_object_record_check")} before insert or update on ${records}
  for each row execute function ${fn("custom_object_record_check")}();

-- Rewrites the unique and index rows of one field for every live record of
-- its object. A repeated value of a unique field refuses the change.
create or replace function ${fn("custom_object_refill_field")}(field uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_field ${fields};
begin
  select * into v_field from ${fields} x where x.${f("id")} = custom_object_refill_field.field;
  delete from ${unique} x where x.${u("field")} = v_field.${f("id")};
  delete from ${indexed} x where x.${v("field")} = v_field.${f("id")};
  if v_field.${f("archivedAt")} is not null then
    return;
  end if;
  if v_field.${f("unique")} then
    begin
      insert into ${unique} (${u("tenant")}, ${u("field")}, ${u("value")}, ${u("record")})
      select x.${r("tenant")}, v_field.${f("id")}, ${fn("custom_object_unique_key")}(v_field.${f("type")}, x.${r("data")} -> v_field.${f("key")}), x.${r("id")}
      from ${records} x
      where x.${r("tenant")} = v_field.${f("tenant")} and x.${r("object")} = v_field.${f("object")}
        and x.${r("archivedAt")} is null and x.${r("data")} ? v_field.${f("key")};
    exception when unique_violation then
      ${raise("%: two records hold the same value, so the field cannot be unique", "PT409", "CUSTOM_OBJECT_VALUE_TAKEN", `v_field.${f("key")}`)}
    end;
  end if;
  if v_field.${f("indexed")} then
    insert into ${indexed} (${v("tenant")}, ${v("field")}, ${v("record")}, ${v("valueText")}, ${v("valueNumber")}, ${v("valueAt")})
    select x.${r("tenant")}, v_field.${f("id")}, x.${r("id")}, i.value_text, i.value_number, i.value_at
    from ${records} x
    cross join lateral ${fn("custom_object_index_value")}(v_field.${f("type")}, x.${r("data")} -> v_field.${f("key")}) i
    where x.${r("tenant")} = v_field.${f("tenant")} and x.${r("object")} = v_field.${f("object")}
      and x.${r("archivedAt")} is null;
  end if;
end;
$$;
${serviceGrant(`${fn("custom_object_refill_field")}(uuid)`)}

-- The columns of an index row for one value of type: a number or a money
-- amount, an instant, or text (dates sort as YYYY-MM-DD).
create or replace function ${fn("custom_object_index_value")}(type text, value jsonb, out value_text text, out value_number numeric, out value_at timestamptz)
language sql
immutable
set search_path = ''
as $$
  select
    case when custom_object_index_value.value is null or custom_object_index_value.type in ('number', 'money', 'datetime') then null
      else left(custom_object_index_value.value #>> '{}', 500) end,
    case custom_object_index_value.type
      when 'number' then (custom_object_index_value.value #>> '{}')::numeric
      when 'money' then (custom_object_index_value.value ->> 'amount')::numeric
    end,
    case when custom_object_index_value.type = 'datetime' then (custom_object_index_value.value #>> '{}')::timestamptz end
$$;
${serviceGrant(`${fn("custom_object_index_value")}(text, jsonb)`)}

-- After a record is written: its unique and index rows follow its data, and a
-- deleted record holds none, so its unique values are free again.
create or replace function ${fn("custom_object_record_sync")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_field record;
  v_value jsonb;
begin
  if tg_op = 'UPDATE' and new.${r("data")} = old.${r("data")}
    and new.${r("archivedAt")} is not distinct from old.${r("archivedAt")} then
    return null;
  end if;
  delete from ${unique} x where x.${u("record")} = new.${r("id")};
  delete from ${indexed} x where x.${v("record")} = new.${r("id")};
  if new.${r("archivedAt")} is not null then
    return null;
  end if;
  for v_field in
    select x.${f("id")} as id, x.${f("key")} as key, x.${f("type")} as type, x.${f("unique")} as is_unique, x.${f("indexed")} as indexed
    from ${fields} x
    where x.${f("object")} = new.${r("object")} and x.${f("archivedAt")} is null
      and (x.${f("unique")} or x.${f("indexed")})
  loop
    v_value := new.${r("data")} -> v_field.key;
    if v_field.is_unique and v_value is not null then
      begin
        insert into ${unique} (${u("tenant")}, ${u("field")}, ${u("value")}, ${u("record")})
        values (new.${r("tenant")}, v_field.id, ${fn("custom_object_unique_key")}(v_field.type, v_value), new.${r("id")});
      exception when unique_violation then
        ${raise("%: another record holds this value", "PT409", "CUSTOM_OBJECT_VALUE_TAKEN", "v_field.key")}
      end;
    end if;
    if v_field.indexed then
      insert into ${indexed} (${v("tenant")}, ${v("field")}, ${v("record")}, ${v("valueText")}, ${v("valueNumber")}, ${v("valueAt")})
      select new.${r("tenant")}, v_field.id, new.${r("id")}, i.value_text, i.value_number, i.value_at
      from ${fn("custom_object_index_value")}(v_field.type, v_value) i;
    end if;
  end loop;
  return null;
end;
$$;
${triggerGrant(`${fn("custom_object_record_sync")}()`)}
drop trigger if exists ${ctx.trigger("custom_object_record_sync")} on ${records};
create trigger ${ctx.trigger("custom_object_record_sync")} after insert or update on ${records}
  for each row execute function ${fn("custom_object_record_sync")}();
`;
}
