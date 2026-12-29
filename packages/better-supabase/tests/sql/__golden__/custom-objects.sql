-- ==== alone: schema supabase/schemas/900_better_supabase_211_custom_objects.sql
-- better-supabase module: custom-objects
-- @bsb-block custom-objects@1 managed
-- @bsb-hash sha256:e5673a787ae2f25458b865103d15f8816ef736cab4f7ece1a2ce8a3676983474
-- Entity types an organization defines at runtime: object and field definitions as rows, records in one shared table with every value checked in the database against the fields, unique and indexed fields through value tables, keyset lists with filters and sorts on field values, and records that register as one record type for comments, attachments, timeline and search.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Custom objects: entity types an organization defines at runtime, stored as
-- definitions and records in shared tables, with every value checked in the
-- database against the object's fields.

-- The object types an organization defines at runtime: a horse, a wedding, a
-- legal matter. Definitions are rows; no table is created per object.
create table "better_supabase"."custom_objects" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_custom_objects_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "singular_label" text not null constraint bsb_custom_objects_singular_label_check check (length("singular_label") >= 1 and length("singular_label") <= 100),
  "plural_label" text not null constraint bsb_custom_objects_plural_label_check check (length("plural_label") >= 1 and length("plural_label") <= 100),
  "icon" text constraint bsb_custom_objects_icon_check check ("icon" is null or length("icon") <= 100),
  "title_field" text constraint bsb_custom_objects_title_field_check check ("title_field" is null or "title_field" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "version" integer not null default 1 constraint bsb_custom_objects_version_check check ("version" >= 1),
  "archived_at" timestamptz,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key"),
  unique ("tenant_id", "id")
);
create index "custom_objects_created_by_idx" on "better_supabase"."custom_objects" ("created_by") where "created_by" is not null;
alter table "better_supabase"."custom_objects" enable row level security;
revoke all on "better_supabase"."custom_objects" from public, anon, authenticated;
grant select on "better_supabase"."custom_objects" to authenticated;
grant all on "better_supabase"."custom_objects" to service_role;
create policy bsb_custom_objects_read on "better_supabase"."custom_objects"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- The fields of an object, from a closed set of types. settings holds the
-- options of a select, the scale of a number or the currency of money; target
-- names what a relation points at: a record type, or object:<key>.
create table "better_supabase"."custom_object_fields" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "object_id" uuid not null,
  "key" text not null constraint bsb_custom_object_fields_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "label" text not null constraint bsb_custom_object_fields_label_check check (length("label") >= 1 and length("label") <= 200),
  "type" text not null constraint bsb_custom_object_fields_type_check check ("type" in ('text', 'long_text', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'multi_select', 'relation', 'user', 'email', 'url')),
  "settings" jsonb not null default '{}'::jsonb constraint bsb_custom_object_fields_settings_check check (jsonb_typeof("settings") = 'object'),
  "target" text constraint bsb_custom_object_fields_target_check check ("target" is null or length("target") <= 100),
  "required" boolean not null default false,
  "is_unique" boolean not null default false,
  "indexed" boolean not null default false,
  "position" integer not null default 0,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_custom_object_fields_check check (("type" = 'relation') = ("target" is not null)),
  foreign key ("tenant_id", "object_id") references "better_supabase"."custom_objects" ("tenant_id", "id") on delete cascade,
  unique ("object_id", "key")
);
create index "custom_object_fields_object_idx" on "better_supabase"."custom_object_fields" ("tenant_id", "object_id", "position");
alter table "better_supabase"."custom_object_fields" enable row level security;
revoke all on "better_supabase"."custom_object_fields" from public, anon, authenticated;
grant select on "better_supabase"."custom_object_fields" to authenticated;
grant all on "better_supabase"."custom_object_fields" to service_role;
create policy bsb_custom_object_fields_read on "better_supabase"."custom_object_fields"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- The records of every object in one table. data holds the values by field
-- key, checked against the fields on every write; title follows the object's
-- title field. object_key repeats the object's key, which never changes, so a
-- provider can narrow a grant to one object type by a column.
create table "better_supabase"."custom_object_records" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "object_id" uuid not null,
  "object_key" text not null,
  "data" jsonb not null default '{}'::jsonb constraint bsb_custom_object_records_data_check check (jsonb_typeof("data") = 'object' and pg_column_size("data") <= 262144),
  "title" text not null default '',
  "created_by" uuid references auth.users (id) on delete set null,
  "updated_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  "archived_at" timestamptz,
  foreign key ("tenant_id", "object_id") references "better_supabase"."custom_objects" ("tenant_id", "id") on delete cascade,
  unique ("tenant_id", "id")
);
create index "custom_object_records_object_idx" on "better_supabase"."custom_object_records" ("tenant_id", "object_id", "created_at", "id");
create index "custom_object_records_title_idx" on "better_supabase"."custom_object_records" ("tenant_id", "object_id", "title", "id") where "archived_at" is null;
create index "custom_object_records_object_key_idx" on "better_supabase"."custom_object_records" ("tenant_id", "object_key");
create index "custom_object_records_data_idx" on "better_supabase"."custom_object_records" using gin ("data" jsonb_path_ops);
create index "custom_object_records_created_by_idx" on "better_supabase"."custom_object_records" ("created_by") where "created_by" is not null;
create index "custom_object_records_updated_by_idx" on "better_supabase"."custom_object_records" ("updated_by") where "updated_by" is not null;
alter table "better_supabase"."custom_object_records" enable row level security;
revoke all on "better_supabase"."custom_object_records" from public, anon, authenticated;
grant select on "better_supabase"."custom_object_records" to authenticated;
grant all on "better_supabase"."custom_object_records" to service_role;
create policy bsb_custom_object_records_read on "better_supabase"."custom_object_records"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- One row per live record and unique field: the normalized value. Its primary
-- key refuses a second record with the same value, with no index per object.
create table "better_supabase"."custom_object_unique_values" (
  "tenant_id" uuid not null,
  "field_id" uuid not null references "better_supabase"."custom_object_fields" ("id") on delete cascade,
  "value" text not null,
  "record_id" uuid not null references "better_supabase"."custom_object_records" ("id") on delete cascade,
  primary key ("tenant_id", "field_id", "value")
);
create index "custom_object_unique_values_field_idx" on "better_supabase"."custom_object_unique_values" ("field_id");
create index "custom_object_unique_values_record_idx" on "better_supabase"."custom_object_unique_values" ("record_id");
alter table "better_supabase"."custom_object_unique_values" enable row level security;
revoke all on "better_supabase"."custom_object_unique_values" from public, anon, authenticated;
grant all on "better_supabase"."custom_object_unique_values" to service_role;

-- One row per live record and indexed field, empty values included, so a list
-- sorts and range-filters by a field through a btree on (field, value).
create table "better_supabase"."custom_object_index_values" (
  "tenant_id" uuid not null,
  "field_id" uuid not null references "better_supabase"."custom_object_fields" ("id") on delete cascade,
  "record_id" uuid not null references "better_supabase"."custom_object_records" ("id") on delete cascade,
  "value_text" text,
  "value_number" numeric,
  "value_at" timestamptz,
  primary key ("record_id", "field_id")
);
create index "custom_object_index_values_text_idx" on "better_supabase"."custom_object_index_values" ("field_id", "value_text", "record_id");
create index "custom_object_index_values_number_idx" on "better_supabase"."custom_object_index_values" ("field_id", "value_number", "record_id");
create index "custom_object_index_values_time_idx" on "better_supabase"."custom_object_index_values" ("field_id", "value_at", "record_id");
alter table "better_supabase"."custom_object_index_values" enable row level security;
revoke all on "better_supabase"."custom_object_index_values" from public, anon, authenticated;
grant all on "better_supabase"."custom_object_index_values" to service_role;

-- Why one value does not fit a field of type, settings and target, or null
-- when it fits. Relations and users are looked up in the tenant.
create or replace function "better_supabase"."custom_object_value_error"(tenant uuid, type text, settings jsonb, target text, value jsonb)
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
      v_text := custom_object_value_error.value #>> '{}';
      if custom_object_value_error.type = 'long_text' then
        if length(v_text) > 100000 then
          return 'must be at most 100000 characters';
        end if;
      elsif length(v_text) > 1000 then
        return 'must be at most 1000 characters';
      end if;
      if custom_object_value_error.type = 'email' and not (custom_object_value_error.value #>> '{}' ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$') then
        return 'must be an email address';
      end if;
      if custom_object_value_error.type = 'url' and not (custom_object_value_error.value #>> '{}' ~* '^https?://\S+$') then
        return 'must be an http or https URL';
      end if;
    when 'number' then
      if jsonb_typeof(custom_object_value_error.value) <> 'number' then
        return 'must be a number';
      end if;
      if custom_object_value_error.settings ? 'scale'
        and scale((custom_object_value_error.value #>> '{}')::numeric) > (custom_object_value_error.settings ->> 'scale')::integer then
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
        or custom_object_value_error.value #>> '{}' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'date') then
        return 'must be a date as YYYY-MM-DD';
      end if;
    when 'datetime' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or custom_object_value_error.value #>> '{}' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2}(\.[0-9]{1,6})?)?(Z|[+-][0-9]{2}:[0-9]{2})$'
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'timestamptz') then
        return 'must be an ISO 8601 date and time with an offset';
      end if;
    when 'boolean' then
      if jsonb_typeof(custom_object_value_error.value) <> 'boolean' then
        return 'must be true or false';
      end if;
    when 'select' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or not exists (select 1 from jsonb_array_elements(v_options) x where x ->> 'value' = custom_object_value_error.value #>> '{}') then
        return 'must be one of the options';
      end if;
    when 'multi_select' then
      if jsonb_typeof(custom_object_value_error.value) <> 'array' then
        return 'must be a list of options';
      end if;
      if jsonb_array_length(custom_object_value_error.value) > 200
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
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'uuid')
        or not exists (
          select 1 from "better_supabase"."memberships" mm
          where mm."organization_id" = custom_object_value_error.tenant
            and mm."user_id" = (custom_object_value_error.value #>> '{}')::uuid and mm."disabled_at" is null
        ) then
        return 'must be a member of the organization';
      end if;
    when 'relation' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or not "better_supabase"."custom_object_relation_exists"(custom_object_value_error.tenant, custom_object_value_error.target, custom_object_value_error.value #>> '{}') then
        return format('must be the id of a %s in the organization', custom_object_value_error.target);
      end if;
    else
      return format('has the unknown type %s', custom_object_value_error.type);
  end case;
  return null;
end;
$$;
revoke execute on function "better_supabase"."custom_object_value_error"(uuid, text, jsonb, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_value_error"(uuid, text, jsonb, text, jsonb) to service_role;

-- Whether value is the id of a live record of target in tenant: a record type
-- of config.recordTypes, or object:<key> for a custom object's record.
create or replace function "better_supabase"."custom_object_relation_exists"(tenant uuid, target text, value text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if custom_object_relation_exists.target like 'object:%' then
    return pg_input_is_valid(custom_object_relation_exists.value, 'uuid') and exists (
      select 1 from "better_supabase"."custom_object_records" x
      where x."id" = custom_object_relation_exists.value::uuid
        and x."tenant_id" = custom_object_relation_exists.tenant
        and x."object_key" = substr(custom_object_relation_exists.target, 8)
        and x."archived_at" is null
    );
  end if;
  case custom_object_relation_exists.target
    when '' then return false;
    else
      return false;
  end case;
end;
$$;
revoke execute on function "better_supabase"."custom_object_relation_exists"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_relation_exists"(uuid, text, text) to service_role;

-- The text a unique field compares: case and surrounding space folded for
-- text, the number without trailing zeros, the instant in UTC. Long text is
-- hashed so the key fits a btree entry.
create or replace function "better_supabase"."custom_object_unique_key"(type text, value jsonb)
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
revoke execute on function "better_supabase"."custom_object_unique_key"(text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_unique_key"(text, jsonb) to service_role;

-- Checks data for a record of object: an object, only active fields (a value
-- an archived field kept from previous may stay), every required field set,
-- every value fitting its field. Unchanged values are not checked again.
-- Returns data without its null values.
create or replace function "better_supabase"."custom_object_check_data"(object uuid, tenant uuid, data jsonb, previous jsonb default null)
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
    raise exception 'data must be a JSON object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) into v_data
  from jsonb_each(custom_object_check_data.data) e
  where e.value <> 'null'::jsonb;
  for v_key in select k from jsonb_object_keys(v_data) k loop
    if not exists (
      select 1 from "better_supabase"."custom_object_fields" x
      where x."object_id" = custom_object_check_data.object and x."key" = v_key and x."archived_at" is null
    ) and (custom_object_check_data.previous -> v_key) is distinct from (v_data -> v_key) then
      raise exception '%: the object has no such field', v_key using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
    end if;
  end loop;
  for v_field in
    select x."key" as key, x."type" as type, x."settings" as settings, x."target" as target, x."required" as required
    from "better_supabase"."custom_object_fields" x
    where x."object_id" = custom_object_check_data.object and x."archived_at" is null
  loop
    v_value := v_data -> v_field.key;
    if v_value is null then
      if v_field.required then
        raise exception '%: a value is required', v_field.key using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
      end if;
      continue;
    end if;
    if (custom_object_check_data.previous -> v_field.key) = v_value then
      continue;
    end if;
    v_error := "better_supabase"."custom_object_value_error"(custom_object_check_data.tenant, v_field.type, v_field.settings, v_field.target, v_value);
    if v_error is not null then
      raise exception '%: %', v_field.key, v_error using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
    end if;
  end loop;
  return v_data;
end;
$$;
revoke execute on function "better_supabase"."custom_object_check_data"(uuid, uuid, jsonb, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_check_data"(uuid, uuid, jsonb, jsonb) to service_role;

-- Before a record is written: its object is live and in the record's tenant,
-- its data fits the fields, and object_key and title follow the object.
create or replace function "better_supabase"."custom_object_record_check"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  select * into v_object from "better_supabase"."custom_objects" x
  where x."id" = new."object_id" and x."tenant_id" = new."tenant_id";
  if v_object."id" is null then
    raise exception 'The custom object does not exist in this organization' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if tg_op = 'UPDATE' and new."object_id" <> old."object_id" then
    raise exception 'A record stays with its object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  if tg_op = 'INSERT' or new."data" is distinct from old."data" then
    if v_object."archived_at" is not null then
      raise exception 'The custom object is archived; restore it to change its records' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
    end if;
    new."data" := "better_supabase"."custom_object_check_data"(new."object_id", new."tenant_id", new."data", case when tg_op = 'UPDATE' then old."data" end);
  end if;
  new."object_key" := v_object."key";
  new."title" := coalesce(
    nullif(left(new."data" ->> v_object."title_field", 500), ''),
    v_object."singular_label" || ' ' || left(new."id"::text, 8)
  );
  return new;
end;
$$;
revoke execute on function "better_supabase"."custom_object_record_check"() from public, anon, authenticated;
create trigger "bsb_custom_object_record_check" before insert or update on "better_supabase"."custom_object_records"
  for each row execute function "better_supabase"."custom_object_record_check"();

-- Rewrites the unique and index rows of one field for every live record of
-- its object. A repeated value of a unique field refuses the change.
create or replace function "better_supabase"."custom_object_refill_field"(field uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_field "better_supabase"."custom_object_fields";
begin
  select * into v_field from "better_supabase"."custom_object_fields" x where x."id" = custom_object_refill_field.field;
  delete from "better_supabase"."custom_object_unique_values" x where x."field_id" = v_field."id";
  delete from "better_supabase"."custom_object_index_values" x where x."field_id" = v_field."id";
  if v_field."archived_at" is not null then
    return;
  end if;
  if v_field."is_unique" then
    begin
      insert into "better_supabase"."custom_object_unique_values" ("tenant_id", "field_id", "value", "record_id")
      select x."tenant_id", v_field."id", "better_supabase"."custom_object_unique_key"(v_field."type", x."data" -> v_field."key"), x."id"
      from "better_supabase"."custom_object_records" x
      where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id"
        and x."archived_at" is null and x."data" ? v_field."key";
    exception when unique_violation then
      raise exception '%: two records hold the same value, so the field cannot be unique', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_VALUE_TAKEN';
    end;
  end if;
  if v_field."indexed" then
    insert into "better_supabase"."custom_object_index_values" ("tenant_id", "field_id", "record_id", "value_text", "value_number", "value_at")
    select x."tenant_id", v_field."id", x."id", i.value_text, i.value_number, i.value_at
    from "better_supabase"."custom_object_records" x
    cross join lateral "better_supabase"."custom_object_index_value"(v_field."type", x."data" -> v_field."key") i
    where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id"
      and x."archived_at" is null;
  end if;
end;
$$;
revoke execute on function "better_supabase"."custom_object_refill_field"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_refill_field"(uuid) to service_role;

-- The columns of an index row for one value of type: a number or a money
-- amount, an instant, or text (dates sort as YYYY-MM-DD).
create or replace function "better_supabase"."custom_object_index_value"(type text, value jsonb, out value_text text, out value_number numeric, out value_at timestamptz)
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
revoke execute on function "better_supabase"."custom_object_index_value"(text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_index_value"(text, jsonb) to service_role;

-- After a record is written: its unique and index rows follow its data, and a
-- deleted record holds none, so its unique values are free again.
create or replace function "better_supabase"."custom_object_record_sync"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_field record;
  v_value jsonb;
begin
  if tg_op = 'UPDATE' and new."data" = old."data"
    and new."archived_at" is not distinct from old."archived_at" then
    return null;
  end if;
  delete from "better_supabase"."custom_object_unique_values" x where x."record_id" = new."id";
  delete from "better_supabase"."custom_object_index_values" x where x."record_id" = new."id";
  if new."archived_at" is not null then
    return null;
  end if;
  for v_field in
    select x."id" as id, x."key" as key, x."type" as type, x."is_unique" as is_unique, x."indexed" as indexed
    from "better_supabase"."custom_object_fields" x
    where x."object_id" = new."object_id" and x."archived_at" is null
      and (x."is_unique" or x."indexed")
  loop
    v_value := new."data" -> v_field.key;
    if v_field.is_unique and v_value is not null then
      begin
        insert into "better_supabase"."custom_object_unique_values" ("tenant_id", "field_id", "value", "record_id")
        values (new."tenant_id", v_field.id, "better_supabase"."custom_object_unique_key"(v_field.type, v_value), new."id");
      exception when unique_violation then
        raise exception '%: another record holds this value', v_field.key using errcode = 'PT409', hint = 'CUSTOM_OBJECT_VALUE_TAKEN';
      end;
    end if;
    if v_field.indexed then
      insert into "better_supabase"."custom_object_index_values" ("tenant_id", "field_id", "record_id", "value_text", "value_number", "value_at")
      select new."tenant_id", v_field.id, new."id", i.value_text, i.value_number, i.value_at
      from "better_supabase"."custom_object_index_value"(v_field.type, v_value) i;
    end if;
  end loop;
  return null;
end;
$$;
revoke execute on function "better_supabase"."custom_object_record_sync"() from public, anon, authenticated;
create trigger "bsb_custom_object_record_sync" after insert or update on "better_supabase"."custom_object_records"
  for each row execute function "better_supabase"."custom_object_record_sync"();

-- Checks a field definition before it is stored: its key, label and type, the
-- settings its type takes, the target of a relation, and that unique and
-- indexed suit the type.
create or replace function "better_supabase"."custom_object_check_field"(field "better_supabase"."custom_object_fields")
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
  if field."key" is null or field."key" !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'A field key is lower case letters, digits and underscores, starting with a letter' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."label" is null or length(field."label") not between 1 and 200 then
    raise exception '%: a field needs a label of 1 to 200 characters', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" is null or field."type" not in ('text', 'long_text', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'multi_select', 'relation', 'user', 'email', 'url') then
    raise exception '%: the type must be one of text, long_text, number, money, date, datetime, boolean, select, multi_select, relation, user, email, url', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."settings" is null or jsonb_typeof(field."settings") <> 'object' then
    raise exception '%: settings must be an object', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  v_allowed := case field."type"
    when 'select' then array['options']
    when 'multi_select' then array['options']
    when 'number' then array['scale']
    when 'money' then array['currency']
    else array[]::text[]
  end;
  if exists (select 1 from jsonb_object_keys(field."settings") k where k <> all (v_allowed)) then
    raise exception '%: a % field takes only these settings: %', field."key", field."type", array_to_string(v_allowed, ', ') using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" in ('select', 'multi_select') then
    v_options := field."settings" -> 'options';
    if v_options is null or jsonb_typeof(v_options) <> 'array'
      or jsonb_array_length(v_options) not between 1 and 200
      or exists (
        select 1 from jsonb_array_elements(v_options) e
        where jsonb_typeof(e) <> 'object' or jsonb_typeof(e -> 'value') is distinct from 'string'
          or length(e ->> 'value') not between 1 and 100
          or (e ? 'label' and jsonb_typeof(e -> 'label') <> 'string')
      )
      or (select count(distinct e ->> 'value') from jsonb_array_elements(v_options) e) <> jsonb_array_length(v_options) then
      raise exception '%: options is a list of 1 to 200 distinct { value, label }', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
  end if;
  if field."settings" ? 'scale' and (
    jsonb_typeof(field."settings" -> 'scale') <> 'number'
    or (field."settings" ->> 'scale') !~ '^[0-9]+$'
    or (field."settings" ->> 'scale')::integer > 10
  ) then
    raise exception '%: scale is a whole number of decimals from 0 to 10', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."settings" ? 'currency' and coalesce(field."settings" ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception '%: currency is an ISO 4217 code', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" = 'relation' then
    if field."target" is null then
      raise exception '%: a relation needs a target: a record type, or object:<key>', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
    if field."target" like 'object:%' then
      if not exists (
        select 1 from "better_supabase"."custom_objects" x
        where x."tenant_id" = field."tenant_id" and x."key" = substr(field."target", 8)
      ) then
        raise exception '%: the target names no custom object of this organization', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
      end if;
    elsif field."target" <> all (array[]::text[]) then
      raise exception '%: the target is not a record type with a tenant', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
  elsif field."target" is not null then
    raise exception '%: only a relation has a target', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."is_unique" and field."type" not in ('text', 'email', 'url', 'number', 'date', 'datetime') then
    raise exception '%: a % field cannot be unique', field."key", field."type" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."indexed" and field."type" not in ('text', 'email', 'url', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'relation', 'user') then
    raise exception '%: a % field cannot be indexed', field."key", field."type" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
end;
$$;
revoke execute on function "better_supabase"."custom_object_check_field"("better_supabase"."custom_object_fields") from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_check_field"("better_supabase"."custom_object_fields") to service_role;

-- Adds one field from its JSON spec { key, label, type, settings, target,
-- required, unique, indexed, position } to a live object, within the cap. A
-- required field needs an object without live records.
create or replace function "better_supabase"."custom_object_add_field"(object uuid, spec jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
begin
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = custom_object_add_field.object;
  if custom_object_add_field.spec is null or jsonb_typeof(custom_object_add_field.spec) <> 'object' then
    raise exception 'A field is an object { key, label, type, ... }' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if exists (
    select 1 from jsonb_object_keys(custom_object_add_field.spec) k
    where k not in ('key', 'label', 'type', 'settings', 'target', 'required', 'unique', 'indexed', 'position')
  ) then
    raise exception 'A field takes key, label, type, settings, target, required, unique, indexed and position' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if (select count(*) from "better_supabase"."custom_object_fields" x where x."object_id" = v_object."id") >= 200 then
    raise exception 'A custom object has at most 200 fields, archived ones included' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
  end if;
  v_field."id" := gen_random_uuid();
  v_field."tenant_id" := v_object."tenant_id";
  v_field."object_id" := v_object."id";
  v_field."key" := custom_object_add_field.spec ->> 'key';
  v_field."label" := custom_object_add_field.spec ->> 'label';
  v_field."type" := custom_object_add_field.spec ->> 'type';
  v_field."settings" := coalesce(custom_object_add_field.spec -> 'settings', '{}'::jsonb);
  v_field."target" := custom_object_add_field.spec ->> 'target';
  v_field."required" := coalesce((custom_object_add_field.spec ->> 'required')::boolean, false);
  v_field."is_unique" := coalesce((custom_object_add_field.spec ->> 'unique')::boolean, false);
  v_field."indexed" := coalesce((custom_object_add_field.spec ->> 'indexed')::boolean, false);
  v_field."position" := coalesce((custom_object_add_field.spec ->> 'position')::integer,
    (select coalesce(max(x."position") + 1, 0) from "better_supabase"."custom_object_fields" x where x."object_id" = v_object."id"));
  v_field."created_at" := now();
  v_field."updated_at" := now();
  perform "better_supabase"."custom_object_check_field"(v_field);
  if exists (select 1 from "better_supabase"."custom_object_fields" x where x."object_id" = v_object."id" and x."key" = v_field."key") then
    raise exception '%: the object has a field with this key, maybe archived', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_KEY_TAKEN';
  end if;
  if v_field."required" and exists (select 1 from "better_supabase"."custom_object_records" x where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null) then
    raise exception '%: a new field on an object with records cannot be required; add it, fill it in, then require it', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  insert into "better_supabase"."custom_object_fields" values (v_field.*);
  if v_field."indexed" then
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
  end if;
end;
$$;
revoke execute on function "better_supabase"."custom_object_add_field"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_add_field"(uuid, jsonb) to service_role;

-- Defines an object in tenant with its first fields. key never changes; it
-- names the object in URLs, relations and code. Needs custom_objects.manage.
create or replace function "better_supabase"."create_custom_object"(tenant uuid, key text, singular_label text, plural_label text, icon text default null, title_field text default null, fields jsonb default '[]')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_spec jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_custom_object.tenant, 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to define a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if create_custom_object.key is null or create_custom_object.key !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'An object key is lower case letters, digits and underscores, starting with a letter' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  if coalesce(length(create_custom_object.singular_label), 0) not between 1 and 100
    or coalesce(length(create_custom_object.plural_label), 0) not between 1 and 100 then
    raise exception 'An object needs singular and plural labels of 1 to 100 characters' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  if create_custom_object.fields is null or jsonb_typeof(create_custom_object.fields) <> 'array' then
    raise exception 'fields must be a list' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('custom_objects:' || create_custom_object.tenant::text, 0));
  if (select count(*) from "better_supabase"."custom_objects" x where x."tenant_id" = create_custom_object.tenant and x."archived_at" is null) >= 50 then
    raise exception 'An organization has at most 50 live custom objects' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
  end if;
  if exists (select 1 from "better_supabase"."custom_objects" x where x."tenant_id" = create_custom_object.tenant and x."key" = create_custom_object.key) then
    raise exception 'The organization has a custom object with this key, maybe archived' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_KEY_TAKEN';
  end if;
  insert into "better_supabase"."custom_objects" ("tenant_id", "key", "singular_label", "plural_label", "icon", "created_by")
  values (create_custom_object.tenant, create_custom_object.key, create_custom_object.singular_label, create_custom_object.plural_label, create_custom_object.icon, auth.uid())
  returning * into v_object;
  for v_spec in select e from jsonb_array_elements(create_custom_object.fields) e loop
    perform "better_supabase"."custom_object_add_field"(v_object."id", v_spec);
  end loop;
  if create_custom_object.title_field is not null then
    if not exists (
      select 1 from "better_supabase"."custom_object_fields" x
      where x."object_id" = v_object."id" and x."key" = create_custom_object.title_field
        and x."type" in ('text', 'email', 'url', 'number', 'date', 'select')
    ) then
      raise exception 'title_field must name a field of type text, email, url, number, date, select' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
    end if;
    update "better_supabase"."custom_objects" x set "title_field" = create_custom_object.title_field
    where x."id" = v_object."id"
    returning * into v_object;
  end if;
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_custom_object"(uuid, text, text, text, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_custom_object"(uuid, text, text, text, text, text, jsonb) to authenticated, service_role;

-- Changes an object's singularLabel, pluralLabel, icon or titleField (null
-- clears it). The key never changes. Titles of the records follow.
create or replace function "better_supabase"."update_custom_object"(object uuid, changes jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_title text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = update_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object.expected_version is not null and v_object."updated_at" is distinct from update_custom_object.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  if update_custom_object.changes is null or jsonb_typeof(update_custom_object.changes) <> 'object'
    or exists (
      select 1 from jsonb_object_keys(update_custom_object.changes) k
      where k not in ('singularLabel', 'pluralLabel', 'icon', 'titleField')
    ) then
    raise exception 'changes takes singularLabel, pluralLabel, icon and titleField; the key never changes' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  v_title := case when update_custom_object.changes ? 'titleField'
    then update_custom_object.changes ->> 'titleField' else v_object."title_field" end;
  if v_title is not null and not exists (
    select 1 from "better_supabase"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = v_title and x."archived_at" is null
      and x."type" in ('text', 'email', 'url', 'number', 'date', 'select')
  ) then
    raise exception 'titleField must name a live field of type text, email, url, number, date, select' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  update "better_supabase"."custom_objects" x set
    "singular_label" = coalesce(update_custom_object.changes ->> 'singularLabel', x."singular_label"),
    "plural_label" = coalesce(update_custom_object.changes ->> 'pluralLabel', x."plural_label"),
    "icon" = case when update_custom_object.changes ? 'icon' then update_custom_object.changes ->> 'icon' else x."icon" end,
    "title_field" = v_title,
    "version" = x."version" + 1,
    "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  -- The before trigger recomputes each title; the data stays as it is.
  update "better_supabase"."custom_object_records" x set "updated_at" = x."updated_at"
  where x."tenant_id" = v_object."tenant_id" and x."object_id" = v_object."id";
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."update_custom_object"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."update_custom_object"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Archives an object: its definition and records stay, new records and
-- changes are refused, and it leaves the cap. restore_custom_object undoes it.
create or replace function "better_supabase"."archive_custom_object"(object uuid, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = archive_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if archive_custom_object.expected_version is not null and v_object."updated_at" is distinct from archive_custom_object.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is null then
    update "better_supabase"."custom_objects" x set "archived_at" = now(), "updated_at" = now()
    where x."id" = v_object."id"
    returning * into v_object;
    null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."archive_custom_object"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."archive_custom_object"(uuid, timestamptz) to authenticated, service_role;

create or replace function "better_supabase"."restore_custom_object"(object uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = restore_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if null::timestamptz is not null and v_object."updated_at" is distinct from null::timestamptz then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    if (select count(*) from "better_supabase"."custom_objects" x where x."tenant_id" = v_object."tenant_id" and x."archived_at" is null) >= 50 then
      raise exception 'An organization has at most 50 live custom objects' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
    end if;
    update "better_supabase"."custom_objects" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_object."id"
    returning * into v_object;
    null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."restore_custom_object"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_custom_object"(uuid) to authenticated, service_role;

-- One object by key, with every field (archived ones carry archivedAt), or
-- null when the caller cannot read it.
create or replace function "better_supabase"."get_custom_object"(tenant uuid, key text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'singularLabel', x."singular_label", 'pluralLabel', x."plural_label", 'icon', x."icon", 'titleField', x."title_field", 'version', x."version", 'archivedAt', x."archived_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = x."id"), '[]'::jsonb))
  from "better_supabase"."custom_objects" x
  where x."tenant_id" = get_custom_object.tenant and x."key" = get_custom_object.key
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'custom_objects.read'), false))
$$;
revoke execute on function "better_supabase"."get_custom_object"(uuid, text) from public, anon;
grant execute on function "better_supabase"."get_custom_object"(uuid, text) to authenticated, service_role;

-- The objects of tenant the caller can read, by plural label. The cap keeps
-- the list short, so it has no pages.
create or replace function "better_supabase"."list_custom_objects"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'singularLabel', x."singular_label", 'pluralLabel', x."plural_label", 'icon', x."icon", 'titleField', x."title_field", 'version', x."version", 'archivedAt', x."archived_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = x."id"), '[]'::jsonb)) order by lower(x."plural_label"), x."key"), '[]'::jsonb)
  from "better_supabase"."custom_objects" x
  where x."tenant_id" = list_custom_objects.tenant
    and (list_custom_objects.include_archived or x."archived_at" is null)
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'custom_objects.read'), false))
$$;
revoke execute on function "better_supabase"."list_custom_objects"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_custom_objects"(uuid, boolean) to authenticated, service_role;

-- Adds a field to an object. expected_version is the object's updatedAt.
create or replace function "better_supabase"."create_custom_object_field"(object uuid, field jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = create_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if create_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from create_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  perform "better_supabase"."custom_object_add_field"(v_object."id", create_custom_object_field.field);
  update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_custom_object_field"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."create_custom_object_field"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Changes a field's label, type, settings, target, required, unique, indexed
-- or position. A change of type, settings or target re-checks every stored
-- value unless it only widens (text>long_text, email>text, email>long_text, url>text, url>long_text), and is refused when
-- one fails. required needs every live record to hold a value, and unique
-- needs the values to differ.
create or replace function "better_supabase"."update_custom_object_field"(object uuid, key text, changes jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
  v_old "better_supabase"."custom_object_fields";
  v_bad uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = update_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from update_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "better_supabase"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = update_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_field."archived_at" is not null then
    raise exception '%: the field is archived; restore it first', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if update_custom_object_field.changes is null or jsonb_typeof(update_custom_object_field.changes) <> 'object'
    or exists (
      select 1 from jsonb_object_keys(update_custom_object_field.changes) k
      where k not in ('label', 'type', 'settings', 'target', 'required', 'unique', 'indexed', 'position')
    ) then
    raise exception 'changes takes label, type, settings, target, required, unique, indexed and position; the key never changes' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  v_old := v_field;
  v_field."label" := coalesce(update_custom_object_field.changes ->> 'label', v_field."label");
  v_field."type" := coalesce(update_custom_object_field.changes ->> 'type', v_field."type");
  v_field."settings" := coalesce(update_custom_object_field.changes -> 'settings', v_field."settings");
  v_field."target" := case when update_custom_object_field.changes ? 'target'
    then update_custom_object_field.changes ->> 'target' else v_field."target" end;
  v_field."required" := coalesce((update_custom_object_field.changes ->> 'required')::boolean, v_field."required");
  v_field."is_unique" := coalesce((update_custom_object_field.changes ->> 'unique')::boolean, v_field."is_unique");
  v_field."indexed" := coalesce((update_custom_object_field.changes ->> 'indexed')::boolean, v_field."indexed");
  v_field."position" := coalesce((update_custom_object_field.changes ->> 'position')::integer, v_field."position");
  perform "better_supabase"."custom_object_check_field"(v_field);
  if v_object."title_field" = v_field."key" and v_field."type" not in ('text', 'email', 'url', 'number', 'date', 'select') then
    raise exception '%: the title field must keep a type a title can show', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if (v_field."type", v_field."settings", v_field."target") is distinct from (v_old."type", v_old."settings", v_old."target")
    and not (
      v_field."settings" = v_old."settings"
      and v_field."target" is not distinct from v_old."target"
      and (v_old."type" || '>' || v_field."type") in ('text>long_text', 'email>text', 'email>long_text', 'url>text', 'url>long_text')
    ) then
    select x."id" into v_bad from "better_supabase"."custom_object_records" x
    where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and x."data" ? v_field."key"
      and "better_supabase"."custom_object_value_error"(x."tenant_id", v_field."type", v_field."settings", v_field."target", x."data" -> v_field."key") is not null
    limit 1;
    if v_bad is not null then
      raise exception '%: record % holds a value the changed field would refuse', v_field."key", v_bad using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
    end if;
  end if;
  if v_field."required" and not v_old."required" and exists (
    select 1 from "better_supabase"."custom_object_records" x where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and not (x."data" ? v_field."key")
  ) then
    raise exception '%: some records hold no value, so the field cannot be required yet', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  update "better_supabase"."custom_object_fields" x set
    "label" = v_field."label",
    "type" = v_field."type",
    "settings" = v_field."settings",
    "target" = v_field."target",
    "required" = v_field."required",
    "is_unique" = v_field."is_unique",
    "indexed" = v_field."indexed",
    "position" = v_field."position",
    "updated_at" = now()
  where x."id" = v_field."id";
  if (v_field."type", v_field."is_unique", v_field."indexed") is distinct from (v_old."type", v_old."is_unique", v_old."indexed") then
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
  end if;
  update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."update_custom_object_field"(uuid, text, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."update_custom_object_field"(uuid, text, jsonb, timestamptz) to authenticated, service_role;

-- Archives a field: new writes may not set it, its stored values stay, and it
-- no longer checks, sorts or keeps values unique. The title field cannot go.
create or replace function "better_supabase"."archive_custom_object_field"(object uuid, key text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = archive_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if archive_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from archive_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "better_supabase"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = archive_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_object."title_field" = v_field."key" then
    raise exception '%: the field is the title field; pick another title field first', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if v_field."archived_at" is null then
    update "better_supabase"."custom_object_fields" x set "archived_at" = now(), "updated_at" = now() where x."id" = v_field."id";
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
    update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."archive_custom_object_field"(uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."archive_custom_object_field"(uuid, text, timestamptz) to authenticated, service_role;

-- Restores an archived field with the values records kept. A required field
-- needs a value in every live record, and a unique one distinct values.
create or replace function "better_supabase"."restore_custom_object_field"(object uuid, key text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = restore_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if restore_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from restore_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "better_supabase"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = restore_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_field."archived_at" is not null then
    if v_field."required" and exists (
      select 1 from "better_supabase"."custom_object_records" x where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and not (x."data" ? v_field."key")
    ) then
      raise exception '%: records written while the field was archived hold no value for it', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
    end if;
    update "better_supabase"."custom_object_fields" x set "archived_at" = null, "updated_at" = now() where x."id" = v_field."id";
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
    update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."restore_custom_object_field"(uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."restore_custom_object_field"(uuid, text, timestamptz) to authenticated, service_role;

-- Adds a record to the object with key object in tenant. The database checks
-- data against the object's fields. Needs custom_objects.write.
create or replace function "better_supabase"."create_custom_object_record"(tenant uuid, object text, data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_row "better_supabase"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x
  where x."tenant_id" = create_custom_object_record.tenant and x."key" = create_custom_object_record.object;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'The organization has no custom object with this key' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to add a record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  insert into "better_supabase"."custom_object_records" ("tenant_id", "object_id", "object_key", "data", "created_by", "updated_by")
  values (v_object."tenant_id", v_object."id", v_object."key", coalesce(create_custom_object_record.data, '{}'::jsonb), auth.uid(), auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key", 'title', v_row."title", 'data', v_row."data", 'createdBy', v_row."created_by", 'updatedBy', v_row."updated_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_custom_object_record"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_custom_object_record"(uuid, text, jsonb) to authenticated, service_role;

-- Changes the fields data names; a null value clears a field, and fields it
-- leaves out keep their values. expected_version is the updatedAt the caller
-- read.
create or replace function "better_supabase"."update_custom_object_record"(record uuid, data jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."custom_object_records" x where x."id" = update_custom_object_record.record for update;
  if v_row."id" is null or v_row."archived_at" is not null
    or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No record has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_RECORD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to change this record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object_record.expected_version is not null and v_row."updated_at" is distinct from update_custom_object_record.expected_version then
    raise exception 'The record changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if update_custom_object_record.data is null or jsonb_typeof(update_custom_object_record.data) <> 'object' then
    raise exception 'data must be a JSON object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  update "better_supabase"."custom_object_records" x set
    "data" = x."data" || update_custom_object_record.data,
    "updated_by" = auth.uid(),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key", 'title', v_row."title", 'data', v_row."data", 'createdBy', v_row."created_by", 'updatedBy', v_row."updated_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_custom_object_record"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."update_custom_object_record"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Deletes a record softly: it leaves lists and frees its unique values. false
-- when there is no such live record.
create or replace function "better_supabase"."delete_custom_object_record"(record uuid, expected_version timestamptz default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."custom_object_records" x where x."id" = delete_custom_object_record.record for update;
  if v_row."id" is null or v_row."archived_at" is not null
    or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.read'), false)) then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to change this record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if delete_custom_object_record.expected_version is not null and v_row."updated_at" is distinct from delete_custom_object_record.expected_version then
    raise exception 'The record changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  update "better_supabase"."custom_object_records" x set "archived_at" = now(), "updated_by" = auth.uid()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_custom_object_record"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."delete_custom_object_record"(uuid, timestamptz) to authenticated, service_role;

-- One live record the caller can read, or null.
create or replace function "better_supabase"."get_custom_object_record"(record uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'objectId', x."object_id", 'objectKey', x."object_key", 'title', x."title", 'data', x."data", 'createdBy', x."created_by", 'updatedBy', x."updated_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at")
  from "better_supabase"."custom_object_records" x
  where x."id" = get_custom_object_record.record and x."archived_at" is null
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'custom_objects.read'), false))
$$;
revoke execute on function "better_supabase"."get_custom_object_record"(uuid) from public, anon;
grant execute on function "better_supabase"."get_custom_object_record"(uuid) to authenticated, service_role;

-- A keyset page of the live records of the object with key object in tenant:
-- { items, hasMore, nextCursor }. filters is a list of { field, op, value }
-- with op one of eq, in, empty, gt, gte, lt, lte: eq and in match through the
-- GIN index on data, empty matches a field without a value, and gt, gte, lt, lte
-- need an indexed field. sort is createdAt (the default, newest first), title or
-- an indexed field, direction asc or desc; records without a value for a sort
-- field come last ascending and first descending. q matches the title. after
-- is the nextCursor of the page before. Needs custom_objects.read.
create or replace function "better_supabase"."list_custom_object_records"(tenant uuid, object text, filters jsonb default '[]', sort text default null, direction text default null, after text[] default null, page_size integer default 50, q text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
  v_sort "better_supabase"."custom_object_fields";
  v_filter jsonb;
  v_op text;
  v_ref text;
  v_cast text;
  v_column text;
  v_where text := '';
  v_i integer := 0;
  v_desc boolean;
  v_from text;
  v_value text;
  v_id text;
  v_keyset text := '';
  v_order text;
  v_outer text;
  v_pattern text;
  v_rows jsonb;
  v_more boolean;
  v_last jsonb;
  v_limit integer := least(greatest(coalesce(list_custom_object_records.page_size, 50), 1), 200);
begin
  select * into v_object from "better_supabase"."custom_objects" x
  where x."tenant_id" = list_custom_object_records.tenant and x."key" = list_custom_object_records.object;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'The organization has no custom object with this key' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if list_custom_object_records.filters is null or jsonb_typeof(list_custom_object_records.filters) <> 'array'
    or jsonb_array_length(list_custom_object_records.filters) > 20 then
    raise exception 'filters is a list of at most 20 { field, op, value }' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
  end if;
  for v_filter in select e from jsonb_array_elements(list_custom_object_records.filters) e loop
    select * into v_field from "better_supabase"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = v_filter ->> 'field' and x."archived_at" is null;
    if v_field."id" is null then
      raise exception '%: the object has no such field', v_filter ->> 'field' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end if;
    v_op := coalesce(v_filter ->> 'op', 'eq');
    v_ref := format('($3 -> %s -> ''value'')', v_i);
    case v_op
      when 'eq' then
        if coalesce(v_filter -> 'value', 'null'::jsonb) = 'null'::jsonb then
          raise exception '%: eq needs a value; use empty for a field without one', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and r."data" @> jsonb_build_object(%L, %s)', v_field."key",
          case when v_field."type" = 'multi_select' then 'jsonb_build_array(' || v_ref || ')' else v_ref end);
      when 'in' then
        if jsonb_typeof(v_filter -> 'value') is distinct from 'array'
          or jsonb_array_length(v_filter -> 'value') not between 1 and 100 then
          raise exception '%: in needs a list of 1 to 100 values', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and r."data" @> any (array(select jsonb_build_object(%L, %s) from jsonb_array_elements(%s) e))', v_field."key",
          case when v_field."type" = 'multi_select' then 'jsonb_build_array(e.value)' else 'e.value' end, v_ref);
      when 'empty' then
        if jsonb_typeof(coalesce(v_filter -> 'value', 'true'::jsonb)) <> 'boolean' then
          raise exception '%: empty takes true or false', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(case when coalesce((v_filter ->> 'value')::boolean, true)
          then ' and not (r."data" ? %L)' else ' and r."data" ? %L' end, v_field."key");
      when 'gt', 'gte', 'lt', 'lte' then
        if not v_field."indexed" then
          raise exception '%: % needs an indexed field', v_field."key", v_op using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_column := case when v_field."type" in ('number', 'money') then '"value_number"'
          when v_field."type" = 'datetime' then '"value_at"' else '"value_text"' end;
        v_cast := case when v_field."type" in ('number', 'money') then 'numeric'
          when v_field."type" = 'datetime' then 'timestamptz' else 'text' end;
        if jsonb_typeof(v_filter -> 'value') not in ('string', 'number')
          or not pg_input_is_valid(v_filter ->> 'value', v_cast) then
          raise exception '%: % needs a % value', v_field."key", v_op, v_cast using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and exists (select 1 from "better_supabase"."custom_object_index_values" w where w."record_id" = r."id" and w."field_id" = %L and w.%s %s (%s #>> ''{}'')::%s)',
          v_field."id", v_column,
          case v_op when 'gt' then '>' when 'gte' then '>=' when 'lt' then '<' else '<=' end,
          v_ref, v_cast);
      else
        raise exception '%: op must be one of eq, in, empty, gt, gte, lt, lte', v_op using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end case;
    v_i := v_i + 1;
  end loop;
  if list_custom_object_records.q is not null and btrim(list_custom_object_records.q) <> '' then
    v_pattern := '%' || replace(replace(replace(btrim(list_custom_object_records.q), '\', '\\'), '%', '\%'), '_', '\_') || '%';
    v_where := v_where || ' and r."title" ilike $7';
  end if;
  if list_custom_object_records.direction is not null and list_custom_object_records.direction not in ('asc', 'desc') then
    raise exception 'direction must be asc or desc' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
  end if;
  if list_custom_object_records.sort is null or list_custom_object_records.sort in ('createdAt', 'title') then
    v_desc := coalesce(list_custom_object_records.direction, case when list_custom_object_records.sort = 'title' then 'asc' else 'desc' end) = 'desc';
    v_column := case when list_custom_object_records.sort = 'title' then 'r."title"' else 'r."created_at"' end;
    v_cast := case when list_custom_object_records.sort = 'title' then 'text' else 'timestamptz' end;
    v_from := '"better_supabase"."custom_object_records" r';
    v_id := 'r."id"';
  else
    select * into v_sort from "better_supabase"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = list_custom_object_records.sort and x."archived_at" is null;
    if v_sort."id" is null or not v_sort."indexed" then
      raise exception 'sort must be createdAt, title or an indexed field' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end if;
    v_desc := coalesce(list_custom_object_records.direction, 'asc') = 'desc';
    v_column := 's.' || case when v_sort."type" in ('number', 'money') then '"value_number"'
      when v_sort."type" = 'datetime' then '"value_at"' else '"value_text"' end;
    v_cast := case when v_sort."type" in ('number', 'money') then 'numeric'
      when v_sort."type" = 'datetime' then 'timestamptz' else 'text' end;
    v_from := '"better_supabase"."custom_object_records" r join "better_supabase"."custom_object_index_values" s on s."record_id" = r."id" and s."field_id" = $6';
    v_id := 's."record_id"';
  end if;
  if list_custom_object_records.after is not null then
    if cardinality(list_custom_object_records.after) <> 3
      or list_custom_object_records.after[1] not in ('v', 'n')
      or not pg_input_is_valid(list_custom_object_records.after[3], 'uuid')
      or (list_custom_object_records.after[1] = 'v' and not pg_input_is_valid(list_custom_object_records.after[2], v_cast)) then
      raise exception 'The cursor is not one a page returned' using errcode = '22023', hint = 'CUSTOM_OBJECT_CURSOR_INVALID';
    end if;
    v_value := format('$4[2]::%s', v_cast);
    if list_custom_object_records.after[1] = 'n' then
      v_keyset := case when v_desc
        then format(' and ((%1$s is null and %2$s < $4[3]::uuid) or %1$s is not null)', v_column, v_id)
        else format(' and (%1$s is null and %2$s > $4[3]::uuid)', v_column, v_id) end;
    else
      v_keyset := case when v_desc
        then format(' and (%1$s < %3$s or (%1$s = %3$s and %2$s < $4[3]::uuid))', v_column, v_id, v_value)
        else format(' and (%1$s > %3$s or (%1$s = %3$s and %2$s > $4[3]::uuid) or %1$s is null)', v_column, v_id, v_value) end;
    end if;
  end if;
  v_order := case when v_desc then format('%s desc nulls first, %s desc', v_column, v_id)
    else format('%s asc nulls last, %s asc', v_column, v_id) end;
  v_outer := case when v_desc then 'p.sv desc nulls first, p.rid desc' else 'p.sv asc nulls last, p.rid asc' end;
  execute format(
    'select coalesce(jsonb_agg(jsonb_build_object(''item'', p.item, ''key'', p.sv::text, ''id'', p.rid) order by %s), ''[]''::jsonb) from (select jsonb_build_object(''id'', r."id", ''organizationId'', r."tenant_id", ''objectId'', r."object_id", ''objectKey'', r."object_key", ''title'', r."title", ''data'', r."data", ''createdBy'', r."created_by", ''updatedBy'', r."updated_by", ''createdAt'', r."created_at", ''updatedAt'', r."updated_at") as item, %s as sv, %s as rid from %s where r."tenant_id" = $1 and r."object_id" = $2 and r."archived_at" is null%s%s order by %s limit $5) p',
    v_outer, v_column, v_id, v_from, v_where, v_keyset, v_order)
  into v_rows
  using list_custom_object_records.tenant, v_object."id", list_custom_object_records.filters, list_custom_object_records.after, v_limit + 1, v_sort."id", v_pattern;
  v_more := jsonb_array_length(v_rows) > v_limit;
  if v_more then
    v_rows := v_rows - v_limit;
  end if;
  v_last := v_rows -> (jsonb_array_length(v_rows) - 1);
  return jsonb_build_object(
    'items', coalesce((select jsonb_agg(e.value -> 'item' order by e.n) from jsonb_array_elements(v_rows) with ordinality e(value, n)), '[]'::jsonb),
    'hasMore', v_more,
    'nextCursor', case when v_more then jsonb_build_array(
      case when v_last ->> 'key' is null then 'n' else 'v' end,
      coalesce(v_last ->> 'key', ''),
      v_last ->> 'id'
    ) end
  );
end;
$$;
revoke execute on function "better_supabase"."list_custom_object_records"(uuid, text, jsonb, text, text, text[], integer, text) from public, anon;
grant execute on function "better_supabase"."list_custom_object_records"(uuid, text, jsonb, text, text, text[], integer, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."custom_objects" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."custom_objects" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."custom_objects" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."custom_objects" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."custom_object_fields" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."custom_object_fields" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."custom_object_fields" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."custom_object_fields" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."custom_object_records" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."custom_object_records" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."custom_object_records" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."custom_object_records" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."custom_objects"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."custom_object_fields"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."custom_object_records"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What custom-objects declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_custom_objects"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"custom-objects","level":3,"operations":{"read":"custom_objects.read","write":"custom_objects.write","manage":"custom_objects.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_custom_objects"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_custom_objects"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_211_custom_objects.sql
-- better-supabase module: custom-objects
-- @bsb-block-data custom-objects
-- @bsb-hash sha256:0869695e254e6af815907b524c5c5de96878261ebd3f72d3545d4c1f8a34038c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('custom-objects', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_211_custom_objects.sql
-- better-supabase module: custom-objects
-- @bsb-block custom-objects@1 managed
-- @bsb-hash sha256:d22ffd874ed7e377456463ae7f5c4821ee3a2094f8397e8de7d800625b0515c1
-- Entity types an organization defines at runtime: object and field definitions as rows, records in one shared table with every value checked in the database against the fields, unique and indexed fields through value tables, keyset lists with filters and sorts on field values, and records that register as one record type for comments, attachments, timeline and search.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Custom objects: entity types an organization defines at runtime, stored as
-- definitions and records in shared tables, with every value checked in the
-- database against the object's fields.

-- The object types an organization defines at runtime: a horse, a wedding, a
-- legal matter. Definitions are rows; no table is created per object.
create table "better_supabase"."custom_objects" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_custom_objects_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "singular_label" text not null constraint bsb_custom_objects_singular_label_check check (length("singular_label") >= 1 and length("singular_label") <= 100),
  "plural_label" text not null constraint bsb_custom_objects_plural_label_check check (length("plural_label") >= 1 and length("plural_label") <= 100),
  "icon" text constraint bsb_custom_objects_icon_check check ("icon" is null or length("icon") <= 100),
  "title_field" text constraint bsb_custom_objects_title_field_check check ("title_field" is null or "title_field" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "version" integer not null default 1 constraint bsb_custom_objects_version_check check ("version" >= 1),
  "archived_at" timestamptz,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key"),
  unique ("tenant_id", "id")
);
create index "custom_objects_created_by_idx" on "better_supabase"."custom_objects" ("created_by") where "created_by" is not null;
alter table "better_supabase"."custom_objects" enable row level security;
revoke all on "better_supabase"."custom_objects" from public, anon, authenticated;
grant select on "better_supabase"."custom_objects" to authenticated;
grant all on "better_supabase"."custom_objects" to service_role;
create policy bsb_custom_objects_read on "better_supabase"."custom_objects"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- The fields of an object, from a closed set of types. settings holds the
-- options of a select, the scale of a number or the currency of money; target
-- names what a relation points at: a record type, or object:<key>.
create table "better_supabase"."custom_object_fields" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "object_id" uuid not null,
  "key" text not null constraint bsb_custom_object_fields_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "label" text not null constraint bsb_custom_object_fields_label_check check (length("label") >= 1 and length("label") <= 200),
  "type" text not null constraint bsb_custom_object_fields_type_check check ("type" in ('text', 'long_text', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'multi_select', 'relation', 'user', 'email', 'url')),
  "settings" jsonb not null default '{}'::jsonb constraint bsb_custom_object_fields_settings_check check (jsonb_typeof("settings") = 'object'),
  "target" text constraint bsb_custom_object_fields_target_check check ("target" is null or length("target") <= 100),
  "required" boolean not null default false,
  "is_unique" boolean not null default false,
  "indexed" boolean not null default false,
  "position" integer not null default 0,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_custom_object_fields_check check (("type" = 'relation') = ("target" is not null)),
  foreign key ("tenant_id", "object_id") references "better_supabase"."custom_objects" ("tenant_id", "id") on delete cascade,
  unique ("object_id", "key")
);
create index "custom_object_fields_object_idx" on "better_supabase"."custom_object_fields" ("tenant_id", "object_id", "position");
alter table "better_supabase"."custom_object_fields" enable row level security;
revoke all on "better_supabase"."custom_object_fields" from public, anon, authenticated;
grant select on "better_supabase"."custom_object_fields" to authenticated;
grant all on "better_supabase"."custom_object_fields" to service_role;
create policy bsb_custom_object_fields_read on "better_supabase"."custom_object_fields"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- The records of every object in one table. data holds the values by field
-- key, checked against the fields on every write; title follows the object's
-- title field. object_key repeats the object's key, which never changes, so a
-- provider can narrow a grant to one object type by a column.
create table "better_supabase"."custom_object_records" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "object_id" uuid not null,
  "object_key" text not null,
  "data" jsonb not null default '{}'::jsonb constraint bsb_custom_object_records_data_check check (jsonb_typeof("data") = 'object' and pg_column_size("data") <= 262144),
  "title" text not null default '',
  "created_by" uuid references auth.users (id) on delete set null,
  "updated_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  "archived_at" timestamptz,
  foreign key ("tenant_id", "object_id") references "better_supabase"."custom_objects" ("tenant_id", "id") on delete cascade,
  unique ("tenant_id", "id")
);
create index "custom_object_records_object_idx" on "better_supabase"."custom_object_records" ("tenant_id", "object_id", "created_at", "id");
create index "custom_object_records_title_idx" on "better_supabase"."custom_object_records" ("tenant_id", "object_id", "title", "id") where "archived_at" is null;
create index "custom_object_records_object_key_idx" on "better_supabase"."custom_object_records" ("tenant_id", "object_key");
create index "custom_object_records_data_idx" on "better_supabase"."custom_object_records" using gin ("data" jsonb_path_ops);
create index "custom_object_records_created_by_idx" on "better_supabase"."custom_object_records" ("created_by") where "created_by" is not null;
create index "custom_object_records_updated_by_idx" on "better_supabase"."custom_object_records" ("updated_by") where "updated_by" is not null;
alter table "better_supabase"."custom_object_records" enable row level security;
revoke all on "better_supabase"."custom_object_records" from public, anon, authenticated;
grant select on "better_supabase"."custom_object_records" to authenticated;
grant all on "better_supabase"."custom_object_records" to service_role;
create policy bsb_custom_object_records_read on "better_supabase"."custom_object_records"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- One row per live record and unique field: the normalized value. Its primary
-- key refuses a second record with the same value, with no index per object.
create table "better_supabase"."custom_object_unique_values" (
  "tenant_id" uuid not null,
  "field_id" uuid not null references "better_supabase"."custom_object_fields" ("id") on delete cascade,
  "value" text not null,
  "record_id" uuid not null references "better_supabase"."custom_object_records" ("id") on delete cascade,
  primary key ("tenant_id", "field_id", "value")
);
create index "custom_object_unique_values_field_idx" on "better_supabase"."custom_object_unique_values" ("field_id");
create index "custom_object_unique_values_record_idx" on "better_supabase"."custom_object_unique_values" ("record_id");
alter table "better_supabase"."custom_object_unique_values" enable row level security;
revoke all on "better_supabase"."custom_object_unique_values" from public, anon, authenticated;
grant all on "better_supabase"."custom_object_unique_values" to service_role;

-- One row per live record and indexed field, empty values included, so a list
-- sorts and range-filters by a field through a btree on (field, value).
create table "better_supabase"."custom_object_index_values" (
  "tenant_id" uuid not null,
  "field_id" uuid not null references "better_supabase"."custom_object_fields" ("id") on delete cascade,
  "record_id" uuid not null references "better_supabase"."custom_object_records" ("id") on delete cascade,
  "value_text" text,
  "value_number" numeric,
  "value_at" timestamptz,
  primary key ("record_id", "field_id")
);
create index "custom_object_index_values_text_idx" on "better_supabase"."custom_object_index_values" ("field_id", "value_text", "record_id");
create index "custom_object_index_values_number_idx" on "better_supabase"."custom_object_index_values" ("field_id", "value_number", "record_id");
create index "custom_object_index_values_time_idx" on "better_supabase"."custom_object_index_values" ("field_id", "value_at", "record_id");
alter table "better_supabase"."custom_object_index_values" enable row level security;
revoke all on "better_supabase"."custom_object_index_values" from public, anon, authenticated;
grant all on "better_supabase"."custom_object_index_values" to service_role;

-- Why one value does not fit a field of type, settings and target, or null
-- when it fits. Relations and users are looked up in the tenant.
create or replace function "better_supabase"."custom_object_value_error"(tenant uuid, type text, settings jsonb, target text, value jsonb)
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
      v_text := custom_object_value_error.value #>> '{}';
      if custom_object_value_error.type = 'long_text' then
        if length(v_text) > 100000 then
          return 'must be at most 100000 characters';
        end if;
      elsif length(v_text) > 1000 then
        return 'must be at most 1000 characters';
      end if;
      if custom_object_value_error.type = 'email' and not (custom_object_value_error.value #>> '{}' ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$') then
        return 'must be an email address';
      end if;
      if custom_object_value_error.type = 'url' and not (custom_object_value_error.value #>> '{}' ~* '^https?://\S+$') then
        return 'must be an http or https URL';
      end if;
    when 'number' then
      if jsonb_typeof(custom_object_value_error.value) <> 'number' then
        return 'must be a number';
      end if;
      if custom_object_value_error.settings ? 'scale'
        and scale((custom_object_value_error.value #>> '{}')::numeric) > (custom_object_value_error.settings ->> 'scale')::integer then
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
        or custom_object_value_error.value #>> '{}' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'date') then
        return 'must be a date as YYYY-MM-DD';
      end if;
    when 'datetime' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or custom_object_value_error.value #>> '{}' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2}(\.[0-9]{1,6})?)?(Z|[+-][0-9]{2}:[0-9]{2})$'
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'timestamptz') then
        return 'must be an ISO 8601 date and time with an offset';
      end if;
    when 'boolean' then
      if jsonb_typeof(custom_object_value_error.value) <> 'boolean' then
        return 'must be true or false';
      end if;
    when 'select' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or not exists (select 1 from jsonb_array_elements(v_options) x where x ->> 'value' = custom_object_value_error.value #>> '{}') then
        return 'must be one of the options';
      end if;
    when 'multi_select' then
      if jsonb_typeof(custom_object_value_error.value) <> 'array' then
        return 'must be a list of options';
      end if;
      if jsonb_array_length(custom_object_value_error.value) > 200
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
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'uuid')
        or not exists (
          select 1 from "better_supabase"."memberships" mm
          where mm."organization_id" = custom_object_value_error.tenant
            and mm."user_id" = (custom_object_value_error.value #>> '{}')::uuid and mm."disabled_at" is null
        ) then
        return 'must be a member of the organization';
      end if;
    when 'relation' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or not "better_supabase"."custom_object_relation_exists"(custom_object_value_error.tenant, custom_object_value_error.target, custom_object_value_error.value #>> '{}') then
        return format('must be the id of a %s in the organization', custom_object_value_error.target);
      end if;
    else
      return format('has the unknown type %s', custom_object_value_error.type);
  end case;
  return null;
end;
$$;
revoke execute on function "better_supabase"."custom_object_value_error"(uuid, text, jsonb, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_value_error"(uuid, text, jsonb, text, jsonb) to service_role;

-- Whether value is the id of a live record of target in tenant: a record type
-- of config.recordTypes, or object:<key> for a custom object's record.
create or replace function "better_supabase"."custom_object_relation_exists"(tenant uuid, target text, value text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if custom_object_relation_exists.target like 'object:%' then
    return pg_input_is_valid(custom_object_relation_exists.value, 'uuid') and exists (
      select 1 from "better_supabase"."custom_object_records" x
      where x."id" = custom_object_relation_exists.value::uuid
        and x."tenant_id" = custom_object_relation_exists.tenant
        and x."object_key" = substr(custom_object_relation_exists.target, 8)
        and x."archived_at" is null
    );
  end if;
  case custom_object_relation_exists.target
    when '' then return false;
    else
      return false;
  end case;
end;
$$;
revoke execute on function "better_supabase"."custom_object_relation_exists"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_relation_exists"(uuid, text, text) to service_role;

-- The text a unique field compares: case and surrounding space folded for
-- text, the number without trailing zeros, the instant in UTC. Long text is
-- hashed so the key fits a btree entry.
create or replace function "better_supabase"."custom_object_unique_key"(type text, value jsonb)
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
revoke execute on function "better_supabase"."custom_object_unique_key"(text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_unique_key"(text, jsonb) to service_role;

-- Checks data for a record of object: an object, only active fields (a value
-- an archived field kept from previous may stay), every required field set,
-- every value fitting its field. Unchanged values are not checked again.
-- Returns data without its null values.
create or replace function "better_supabase"."custom_object_check_data"(object uuid, tenant uuid, data jsonb, previous jsonb default null)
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
    raise exception 'data must be a JSON object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) into v_data
  from jsonb_each(custom_object_check_data.data) e
  where e.value <> 'null'::jsonb;
  for v_key in select k from jsonb_object_keys(v_data) k loop
    if not exists (
      select 1 from "better_supabase"."custom_object_fields" x
      where x."object_id" = custom_object_check_data.object and x."key" = v_key and x."archived_at" is null
    ) and (custom_object_check_data.previous -> v_key) is distinct from (v_data -> v_key) then
      raise exception '%: the object has no such field', v_key using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
    end if;
  end loop;
  for v_field in
    select x."key" as key, x."type" as type, x."settings" as settings, x."target" as target, x."required" as required
    from "better_supabase"."custom_object_fields" x
    where x."object_id" = custom_object_check_data.object and x."archived_at" is null
  loop
    v_value := v_data -> v_field.key;
    if v_value is null then
      if v_field.required then
        raise exception '%: a value is required', v_field.key using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
      end if;
      continue;
    end if;
    if (custom_object_check_data.previous -> v_field.key) = v_value then
      continue;
    end if;
    v_error := "better_supabase"."custom_object_value_error"(custom_object_check_data.tenant, v_field.type, v_field.settings, v_field.target, v_value);
    if v_error is not null then
      raise exception '%: %', v_field.key, v_error using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
    end if;
  end loop;
  return v_data;
end;
$$;
revoke execute on function "better_supabase"."custom_object_check_data"(uuid, uuid, jsonb, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_check_data"(uuid, uuid, jsonb, jsonb) to service_role;

-- Before a record is written: its object is live and in the record's tenant,
-- its data fits the fields, and object_key and title follow the object.
create or replace function "better_supabase"."custom_object_record_check"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  select * into v_object from "better_supabase"."custom_objects" x
  where x."id" = new."object_id" and x."tenant_id" = new."tenant_id";
  if v_object."id" is null then
    raise exception 'The custom object does not exist in this organization' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if tg_op = 'UPDATE' and new."object_id" <> old."object_id" then
    raise exception 'A record stays with its object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  if tg_op = 'INSERT' or new."data" is distinct from old."data" then
    if v_object."archived_at" is not null then
      raise exception 'The custom object is archived; restore it to change its records' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
    end if;
    new."data" := "better_supabase"."custom_object_check_data"(new."object_id", new."tenant_id", new."data", case when tg_op = 'UPDATE' then old."data" end);
  end if;
  new."object_key" := v_object."key";
  new."title" := coalesce(
    nullif(left(new."data" ->> v_object."title_field", 500), ''),
    v_object."singular_label" || ' ' || left(new."id"::text, 8)
  );
  return new;
end;
$$;
revoke execute on function "better_supabase"."custom_object_record_check"() from public, anon, authenticated;
create trigger "bsb_custom_object_record_check" before insert or update on "better_supabase"."custom_object_records"
  for each row execute function "better_supabase"."custom_object_record_check"();

-- Rewrites the unique and index rows of one field for every live record of
-- its object. A repeated value of a unique field refuses the change.
create or replace function "better_supabase"."custom_object_refill_field"(field uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_field "better_supabase"."custom_object_fields";
begin
  select * into v_field from "better_supabase"."custom_object_fields" x where x."id" = custom_object_refill_field.field;
  delete from "better_supabase"."custom_object_unique_values" x where x."field_id" = v_field."id";
  delete from "better_supabase"."custom_object_index_values" x where x."field_id" = v_field."id";
  if v_field."archived_at" is not null then
    return;
  end if;
  if v_field."is_unique" then
    begin
      insert into "better_supabase"."custom_object_unique_values" ("tenant_id", "field_id", "value", "record_id")
      select x."tenant_id", v_field."id", "better_supabase"."custom_object_unique_key"(v_field."type", x."data" -> v_field."key"), x."id"
      from "better_supabase"."custom_object_records" x
      where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id"
        and x."archived_at" is null and x."data" ? v_field."key";
    exception when unique_violation then
      raise exception '%: two records hold the same value, so the field cannot be unique', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_VALUE_TAKEN';
    end;
  end if;
  if v_field."indexed" then
    insert into "better_supabase"."custom_object_index_values" ("tenant_id", "field_id", "record_id", "value_text", "value_number", "value_at")
    select x."tenant_id", v_field."id", x."id", i.value_text, i.value_number, i.value_at
    from "better_supabase"."custom_object_records" x
    cross join lateral "better_supabase"."custom_object_index_value"(v_field."type", x."data" -> v_field."key") i
    where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id"
      and x."archived_at" is null;
  end if;
end;
$$;
revoke execute on function "better_supabase"."custom_object_refill_field"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_refill_field"(uuid) to service_role;

-- The columns of an index row for one value of type: a number or a money
-- amount, an instant, or text (dates sort as YYYY-MM-DD).
create or replace function "better_supabase"."custom_object_index_value"(type text, value jsonb, out value_text text, out value_number numeric, out value_at timestamptz)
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
revoke execute on function "better_supabase"."custom_object_index_value"(text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_index_value"(text, jsonb) to service_role;

-- After a record is written: its unique and index rows follow its data, and a
-- deleted record holds none, so its unique values are free again.
create or replace function "better_supabase"."custom_object_record_sync"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_field record;
  v_value jsonb;
begin
  if tg_op = 'UPDATE' and new."data" = old."data"
    and new."archived_at" is not distinct from old."archived_at" then
    return null;
  end if;
  delete from "better_supabase"."custom_object_unique_values" x where x."record_id" = new."id";
  delete from "better_supabase"."custom_object_index_values" x where x."record_id" = new."id";
  if new."archived_at" is not null then
    return null;
  end if;
  for v_field in
    select x."id" as id, x."key" as key, x."type" as type, x."is_unique" as is_unique, x."indexed" as indexed
    from "better_supabase"."custom_object_fields" x
    where x."object_id" = new."object_id" and x."archived_at" is null
      and (x."is_unique" or x."indexed")
  loop
    v_value := new."data" -> v_field.key;
    if v_field.is_unique and v_value is not null then
      begin
        insert into "better_supabase"."custom_object_unique_values" ("tenant_id", "field_id", "value", "record_id")
        values (new."tenant_id", v_field.id, "better_supabase"."custom_object_unique_key"(v_field.type, v_value), new."id");
      exception when unique_violation then
        raise exception '%: another record holds this value', v_field.key using errcode = 'PT409', hint = 'CUSTOM_OBJECT_VALUE_TAKEN';
      end;
    end if;
    if v_field.indexed then
      insert into "better_supabase"."custom_object_index_values" ("tenant_id", "field_id", "record_id", "value_text", "value_number", "value_at")
      select new."tenant_id", v_field.id, new."id", i.value_text, i.value_number, i.value_at
      from "better_supabase"."custom_object_index_value"(v_field.type, v_value) i;
    end if;
  end loop;
  return null;
end;
$$;
revoke execute on function "better_supabase"."custom_object_record_sync"() from public, anon, authenticated;
create trigger "bsb_custom_object_record_sync" after insert or update on "better_supabase"."custom_object_records"
  for each row execute function "better_supabase"."custom_object_record_sync"();

-- Checks a field definition before it is stored: its key, label and type, the
-- settings its type takes, the target of a relation, and that unique and
-- indexed suit the type.
create or replace function "better_supabase"."custom_object_check_field"(field "better_supabase"."custom_object_fields")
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
  if field."key" is null or field."key" !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'A field key is lower case letters, digits and underscores, starting with a letter' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."label" is null or length(field."label") not between 1 and 200 then
    raise exception '%: a field needs a label of 1 to 200 characters', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" is null or field."type" not in ('text', 'long_text', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'multi_select', 'relation', 'user', 'email', 'url') then
    raise exception '%: the type must be one of text, long_text, number, money, date, datetime, boolean, select, multi_select, relation, user, email, url', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."settings" is null or jsonb_typeof(field."settings") <> 'object' then
    raise exception '%: settings must be an object', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  v_allowed := case field."type"
    when 'select' then array['options']
    when 'multi_select' then array['options']
    when 'number' then array['scale']
    when 'money' then array['currency']
    else array[]::text[]
  end;
  if exists (select 1 from jsonb_object_keys(field."settings") k where k <> all (v_allowed)) then
    raise exception '%: a % field takes only these settings: %', field."key", field."type", array_to_string(v_allowed, ', ') using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" in ('select', 'multi_select') then
    v_options := field."settings" -> 'options';
    if v_options is null or jsonb_typeof(v_options) <> 'array'
      or jsonb_array_length(v_options) not between 1 and 200
      or exists (
        select 1 from jsonb_array_elements(v_options) e
        where jsonb_typeof(e) <> 'object' or jsonb_typeof(e -> 'value') is distinct from 'string'
          or length(e ->> 'value') not between 1 and 100
          or (e ? 'label' and jsonb_typeof(e -> 'label') <> 'string')
      )
      or (select count(distinct e ->> 'value') from jsonb_array_elements(v_options) e) <> jsonb_array_length(v_options) then
      raise exception '%: options is a list of 1 to 200 distinct { value, label }', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
  end if;
  if field."settings" ? 'scale' and (
    jsonb_typeof(field."settings" -> 'scale') <> 'number'
    or (field."settings" ->> 'scale') !~ '^[0-9]+$'
    or (field."settings" ->> 'scale')::integer > 10
  ) then
    raise exception '%: scale is a whole number of decimals from 0 to 10', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."settings" ? 'currency' and coalesce(field."settings" ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception '%: currency is an ISO 4217 code', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" = 'relation' then
    if field."target" is null then
      raise exception '%: a relation needs a target: a record type, or object:<key>', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
    if field."target" like 'object:%' then
      if not exists (
        select 1 from "better_supabase"."custom_objects" x
        where x."tenant_id" = field."tenant_id" and x."key" = substr(field."target", 8)
      ) then
        raise exception '%: the target names no custom object of this organization', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
      end if;
    elsif field."target" <> all (array[]::text[]) then
      raise exception '%: the target is not a record type with a tenant', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
  elsif field."target" is not null then
    raise exception '%: only a relation has a target', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."is_unique" and field."type" not in ('text', 'email', 'url', 'number', 'date', 'datetime') then
    raise exception '%: a % field cannot be unique', field."key", field."type" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."indexed" and field."type" not in ('text', 'email', 'url', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'relation', 'user') then
    raise exception '%: a % field cannot be indexed', field."key", field."type" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
end;
$$;
revoke execute on function "better_supabase"."custom_object_check_field"("better_supabase"."custom_object_fields") from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_check_field"("better_supabase"."custom_object_fields") to service_role;

-- Adds one field from its JSON spec { key, label, type, settings, target,
-- required, unique, indexed, position } to a live object, within the cap. A
-- required field needs an object without live records.
create or replace function "better_supabase"."custom_object_add_field"(object uuid, spec jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
begin
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = custom_object_add_field.object;
  if custom_object_add_field.spec is null or jsonb_typeof(custom_object_add_field.spec) <> 'object' then
    raise exception 'A field is an object { key, label, type, ... }' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if exists (
    select 1 from jsonb_object_keys(custom_object_add_field.spec) k
    where k not in ('key', 'label', 'type', 'settings', 'target', 'required', 'unique', 'indexed', 'position')
  ) then
    raise exception 'A field takes key, label, type, settings, target, required, unique, indexed and position' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if (select count(*) from "better_supabase"."custom_object_fields" x where x."object_id" = v_object."id") >= 200 then
    raise exception 'A custom object has at most 200 fields, archived ones included' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
  end if;
  v_field."id" := gen_random_uuid();
  v_field."tenant_id" := v_object."tenant_id";
  v_field."object_id" := v_object."id";
  v_field."key" := custom_object_add_field.spec ->> 'key';
  v_field."label" := custom_object_add_field.spec ->> 'label';
  v_field."type" := custom_object_add_field.spec ->> 'type';
  v_field."settings" := coalesce(custom_object_add_field.spec -> 'settings', '{}'::jsonb);
  v_field."target" := custom_object_add_field.spec ->> 'target';
  v_field."required" := coalesce((custom_object_add_field.spec ->> 'required')::boolean, false);
  v_field."is_unique" := coalesce((custom_object_add_field.spec ->> 'unique')::boolean, false);
  v_field."indexed" := coalesce((custom_object_add_field.spec ->> 'indexed')::boolean, false);
  v_field."position" := coalesce((custom_object_add_field.spec ->> 'position')::integer,
    (select coalesce(max(x."position") + 1, 0) from "better_supabase"."custom_object_fields" x where x."object_id" = v_object."id"));
  v_field."created_at" := now();
  v_field."updated_at" := now();
  perform "better_supabase"."custom_object_check_field"(v_field);
  if exists (select 1 from "better_supabase"."custom_object_fields" x where x."object_id" = v_object."id" and x."key" = v_field."key") then
    raise exception '%: the object has a field with this key, maybe archived', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_KEY_TAKEN';
  end if;
  if v_field."required" and exists (select 1 from "better_supabase"."custom_object_records" x where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null) then
    raise exception '%: a new field on an object with records cannot be required; add it, fill it in, then require it', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  insert into "better_supabase"."custom_object_fields" values (v_field.*);
  if v_field."indexed" then
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
  end if;
end;
$$;
revoke execute on function "better_supabase"."custom_object_add_field"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_add_field"(uuid, jsonb) to service_role;

-- Defines an object in tenant with its first fields. key never changes; it
-- names the object in URLs, relations and code. Needs custom_objects.manage.
create or replace function "better_supabase"."create_custom_object"(tenant uuid, key text, singular_label text, plural_label text, icon text default null, title_field text default null, fields jsonb default '[]')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_spec jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_custom_object.tenant, 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to define a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if create_custom_object.key is null or create_custom_object.key !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'An object key is lower case letters, digits and underscores, starting with a letter' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  if coalesce(length(create_custom_object.singular_label), 0) not between 1 and 100
    or coalesce(length(create_custom_object.plural_label), 0) not between 1 and 100 then
    raise exception 'An object needs singular and plural labels of 1 to 100 characters' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  if create_custom_object.fields is null or jsonb_typeof(create_custom_object.fields) <> 'array' then
    raise exception 'fields must be a list' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('custom_objects:' || create_custom_object.tenant::text, 0));
  if (select count(*) from "better_supabase"."custom_objects" x where x."tenant_id" = create_custom_object.tenant and x."archived_at" is null) >= 50 then
    raise exception 'An organization has at most 50 live custom objects' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
  end if;
  if exists (select 1 from "better_supabase"."custom_objects" x where x."tenant_id" = create_custom_object.tenant and x."key" = create_custom_object.key) then
    raise exception 'The organization has a custom object with this key, maybe archived' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_KEY_TAKEN';
  end if;
  insert into "better_supabase"."custom_objects" ("tenant_id", "key", "singular_label", "plural_label", "icon", "created_by")
  values (create_custom_object.tenant, create_custom_object.key, create_custom_object.singular_label, create_custom_object.plural_label, create_custom_object.icon, auth.uid())
  returning * into v_object;
  for v_spec in select e from jsonb_array_elements(create_custom_object.fields) e loop
    perform "better_supabase"."custom_object_add_field"(v_object."id", v_spec);
  end loop;
  if create_custom_object.title_field is not null then
    if not exists (
      select 1 from "better_supabase"."custom_object_fields" x
      where x."object_id" = v_object."id" and x."key" = create_custom_object.title_field
        and x."type" in ('text', 'email', 'url', 'number', 'date', 'select')
    ) then
      raise exception 'title_field must name a field of type text, email, url, number, date, select' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
    end if;
    update "better_supabase"."custom_objects" x set "title_field" = create_custom_object.title_field
    where x."id" = v_object."id"
    returning * into v_object;
  end if;
  perform "better_supabase".emit_event('custom_object.created', jsonb_build_object('organizationId', v_object."tenant_id", 'id', v_object."id", 'key', v_object."key", 'version', v_object."version"), 'custom-objects/' || v_object."id"::text, (v_object."tenant_id"::text)::text, null, 'better-supabase/custom-objects');
  perform better_supabase.audit_event(
    event_type => 'custom_object.created',
    category => 'configuration',
    target_type => 'custom_object',
    record_id => v_object."id"::text,
    target_label => v_object."key",
    tenant => (v_object."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_object."tenant_id", 'id', v_object."id", 'key', v_object."key", 'version', v_object."version")
  );
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_custom_object"(uuid, text, text, text, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_custom_object"(uuid, text, text, text, text, text, jsonb) to authenticated, service_role;

-- Changes an object's singularLabel, pluralLabel, icon or titleField (null
-- clears it). The key never changes. Titles of the records follow.
create or replace function "better_supabase"."update_custom_object"(object uuid, changes jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_title text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = update_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object.expected_version is not null and v_object."updated_at" is distinct from update_custom_object.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  if update_custom_object.changes is null or jsonb_typeof(update_custom_object.changes) <> 'object'
    or exists (
      select 1 from jsonb_object_keys(update_custom_object.changes) k
      where k not in ('singularLabel', 'pluralLabel', 'icon', 'titleField')
    ) then
    raise exception 'changes takes singularLabel, pluralLabel, icon and titleField; the key never changes' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  v_title := case when update_custom_object.changes ? 'titleField'
    then update_custom_object.changes ->> 'titleField' else v_object."title_field" end;
  if v_title is not null and not exists (
    select 1 from "better_supabase"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = v_title and x."archived_at" is null
      and x."type" in ('text', 'email', 'url', 'number', 'date', 'select')
  ) then
    raise exception 'titleField must name a live field of type text, email, url, number, date, select' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  update "better_supabase"."custom_objects" x set
    "singular_label" = coalesce(update_custom_object.changes ->> 'singularLabel', x."singular_label"),
    "plural_label" = coalesce(update_custom_object.changes ->> 'pluralLabel', x."plural_label"),
    "icon" = case when update_custom_object.changes ? 'icon' then update_custom_object.changes ->> 'icon' else x."icon" end,
    "title_field" = v_title,
    "version" = x."version" + 1,
    "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  -- The before trigger recomputes each title; the data stays as it is.
  update "better_supabase"."custom_object_records" x set "updated_at" = x."updated_at"
  where x."tenant_id" = v_object."tenant_id" and x."object_id" = v_object."id";
  perform "better_supabase".emit_event('custom_object.updated', jsonb_build_object('organizationId', v_object."tenant_id", 'id', v_object."id", 'key', v_object."key", 'version', v_object."version"), 'custom-objects/' || v_object."id"::text, (v_object."tenant_id"::text)::text, null, 'better-supabase/custom-objects');
  perform better_supabase.audit_event(
    event_type => 'custom_object.updated',
    category => 'configuration',
    target_type => 'custom_object',
    record_id => v_object."id"::text,
    target_label => v_object."key",
    tenant => (v_object."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_object."tenant_id", 'id', v_object."id", 'key', v_object."key", 'version', v_object."version")
  );
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."update_custom_object"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."update_custom_object"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Archives an object: its definition and records stay, new records and
-- changes are refused, and it leaves the cap. restore_custom_object undoes it.
create or replace function "better_supabase"."archive_custom_object"(object uuid, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = archive_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if archive_custom_object.expected_version is not null and v_object."updated_at" is distinct from archive_custom_object.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is null then
    update "better_supabase"."custom_objects" x set "archived_at" = now(), "updated_at" = now()
    where x."id" = v_object."id"
    returning * into v_object;
    perform "better_supabase".emit_event('custom_object.archived', jsonb_build_object('organizationId', v_object."tenant_id", 'id', v_object."id", 'key', v_object."key", 'version', v_object."version"), 'custom-objects/' || v_object."id"::text, (v_object."tenant_id"::text)::text, null, 'better-supabase/custom-objects');
  perform better_supabase.audit_event(
    event_type => 'custom_object.archived',
    category => 'configuration',
    target_type => 'custom_object',
    record_id => v_object."id"::text,
    target_label => v_object."key",
    tenant => (v_object."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_object."tenant_id", 'id', v_object."id", 'key', v_object."key", 'version', v_object."version")
  );
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."archive_custom_object"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."archive_custom_object"(uuid, timestamptz) to authenticated, service_role;

create or replace function "better_supabase"."restore_custom_object"(object uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = restore_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if null::timestamptz is not null and v_object."updated_at" is distinct from null::timestamptz then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    if (select count(*) from "better_supabase"."custom_objects" x where x."tenant_id" = v_object."tenant_id" and x."archived_at" is null) >= 50 then
      raise exception 'An organization has at most 50 live custom objects' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
    end if;
    update "better_supabase"."custom_objects" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_object."id"
    returning * into v_object;
    perform "better_supabase".emit_event('custom_object.restored', jsonb_build_object('organizationId', v_object."tenant_id", 'id', v_object."id", 'key', v_object."key", 'version', v_object."version"), 'custom-objects/' || v_object."id"::text, (v_object."tenant_id"::text)::text, null, 'better-supabase/custom-objects');
  perform better_supabase.audit_event(
    event_type => 'custom_object.restored',
    category => 'configuration',
    target_type => 'custom_object',
    record_id => v_object."id"::text,
    target_label => v_object."key",
    tenant => (v_object."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_object."tenant_id", 'id', v_object."id", 'key', v_object."key", 'version', v_object."version")
  );
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."restore_custom_object"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_custom_object"(uuid) to authenticated, service_role;

-- One object by key, with every field (archived ones carry archivedAt), or
-- null when the caller cannot read it.
create or replace function "better_supabase"."get_custom_object"(tenant uuid, key text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'singularLabel', x."singular_label", 'pluralLabel', x."plural_label", 'icon', x."icon", 'titleField', x."title_field", 'version', x."version", 'archivedAt', x."archived_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = x."id"), '[]'::jsonb))
  from "better_supabase"."custom_objects" x
  where x."tenant_id" = get_custom_object.tenant and x."key" = get_custom_object.key
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'custom_objects.read'), false))
$$;
revoke execute on function "better_supabase"."get_custom_object"(uuid, text) from public, anon;
grant execute on function "better_supabase"."get_custom_object"(uuid, text) to authenticated, service_role;

-- The objects of tenant the caller can read, by plural label. The cap keeps
-- the list short, so it has no pages.
create or replace function "better_supabase"."list_custom_objects"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'singularLabel', x."singular_label", 'pluralLabel', x."plural_label", 'icon', x."icon", 'titleField', x."title_field", 'version', x."version", 'archivedAt', x."archived_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = x."id"), '[]'::jsonb)) order by lower(x."plural_label"), x."key"), '[]'::jsonb)
  from "better_supabase"."custom_objects" x
  where x."tenant_id" = list_custom_objects.tenant
    and (list_custom_objects.include_archived or x."archived_at" is null)
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'custom_objects.read'), false))
$$;
revoke execute on function "better_supabase"."list_custom_objects"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_custom_objects"(uuid, boolean) to authenticated, service_role;

-- Adds a field to an object. expected_version is the object's updatedAt.
create or replace function "better_supabase"."create_custom_object_field"(object uuid, field jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = create_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if create_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from create_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  perform "better_supabase"."custom_object_add_field"(v_object."id", create_custom_object_field.field);
  update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  perform "better_supabase".emit_event('custom_object.updated', jsonb_build_object('organizationId', v_object."tenant_id", 'id', v_object."id", 'key', v_object."key", 'version', v_object."version"), 'custom-objects/' || v_object."id"::text, (v_object."tenant_id"::text)::text, null, 'better-supabase/custom-objects');
  perform better_supabase.audit_event(
    event_type => 'custom_object.updated',
    category => 'configuration',
    target_type => 'custom_object',
    record_id => v_object."id"::text,
    target_label => v_object."key",
    tenant => (v_object."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_object."tenant_id", 'id', v_object."id", 'key', v_object."key", 'version', v_object."version")
  );
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_custom_object_field"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."create_custom_object_field"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Changes a field's label, type, settings, target, required, unique, indexed
-- or position. A change of type, settings or target re-checks every stored
-- value unless it only widens (text>long_text, email>text, email>long_text, url>text, url>long_text), and is refused when
-- one fails. required needs every live record to hold a value, and unique
-- needs the values to differ.
create or replace function "better_supabase"."update_custom_object_field"(object uuid, key text, changes jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
  v_old "better_supabase"."custom_object_fields";
  v_bad uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = update_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from update_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "better_supabase"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = update_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_field."archived_at" is not null then
    raise exception '%: the field is archived; restore it first', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if update_custom_object_field.changes is null or jsonb_typeof(update_custom_object_field.changes) <> 'object'
    or exists (
      select 1 from jsonb_object_keys(update_custom_object_field.changes) k
      where k not in ('label', 'type', 'settings', 'target', 'required', 'unique', 'indexed', 'position')
    ) then
    raise exception 'changes takes label, type, settings, target, required, unique, indexed and position; the key never changes' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  v_old := v_field;
  v_field."label" := coalesce(update_custom_object_field.changes ->> 'label', v_field."label");
  v_field."type" := coalesce(update_custom_object_field.changes ->> 'type', v_field."type");
  v_field."settings" := coalesce(update_custom_object_field.changes -> 'settings', v_field."settings");
  v_field."target" := case when update_custom_object_field.changes ? 'target'
    then update_custom_object_field.changes ->> 'target' else v_field."target" end;
  v_field."required" := coalesce((update_custom_object_field.changes ->> 'required')::boolean, v_field."required");
  v_field."is_unique" := coalesce((update_custom_object_field.changes ->> 'unique')::boolean, v_field."is_unique");
  v_field."indexed" := coalesce((update_custom_object_field.changes ->> 'indexed')::boolean, v_field."indexed");
  v_field."position" := coalesce((update_custom_object_field.changes ->> 'position')::integer, v_field."position");
  perform "better_supabase"."custom_object_check_field"(v_field);
  if v_object."title_field" = v_field."key" and v_field."type" not in ('text', 'email', 'url', 'number', 'date', 'select') then
    raise exception '%: the title field must keep a type a title can show', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if (v_field."type", v_field."settings", v_field."target") is distinct from (v_old."type", v_old."settings", v_old."target")
    and not (
      v_field."settings" = v_old."settings"
      and v_field."target" is not distinct from v_old."target"
      and (v_old."type" || '>' || v_field."type") in ('text>long_text', 'email>text', 'email>long_text', 'url>text', 'url>long_text')
    ) then
    select x."id" into v_bad from "better_supabase"."custom_object_records" x
    where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and x."data" ? v_field."key"
      and "better_supabase"."custom_object_value_error"(x."tenant_id", v_field."type", v_field."settings", v_field."target", x."data" -> v_field."key") is not null
    limit 1;
    if v_bad is not null then
      raise exception '%: record % holds a value the changed field would refuse', v_field."key", v_bad using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
    end if;
  end if;
  if v_field."required" and not v_old."required" and exists (
    select 1 from "better_supabase"."custom_object_records" x where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and not (x."data" ? v_field."key")
  ) then
    raise exception '%: some records hold no value, so the field cannot be required yet', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  update "better_supabase"."custom_object_fields" x set
    "label" = v_field."label",
    "type" = v_field."type",
    "settings" = v_field."settings",
    "target" = v_field."target",
    "required" = v_field."required",
    "is_unique" = v_field."is_unique",
    "indexed" = v_field."indexed",
    "position" = v_field."position",
    "updated_at" = now()
  where x."id" = v_field."id";
  if (v_field."type", v_field."is_unique", v_field."indexed") is distinct from (v_old."type", v_old."is_unique", v_old."indexed") then
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
  end if;
  update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  perform "better_supabase".emit_event('custom_object.updated', jsonb_build_object('organizationId', v_object."tenant_id", 'id', v_object."id", 'key', v_object."key", 'version', v_object."version"), 'custom-objects/' || v_object."id"::text, (v_object."tenant_id"::text)::text, null, 'better-supabase/custom-objects');
  perform better_supabase.audit_event(
    event_type => 'custom_object.updated',
    category => 'configuration',
    target_type => 'custom_object',
    record_id => v_object."id"::text,
    target_label => v_object."key",
    tenant => (v_object."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_object."tenant_id", 'id', v_object."id", 'key', v_object."key", 'version', v_object."version")
  );
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."update_custom_object_field"(uuid, text, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."update_custom_object_field"(uuid, text, jsonb, timestamptz) to authenticated, service_role;

-- Archives a field: new writes may not set it, its stored values stay, and it
-- no longer checks, sorts or keeps values unique. The title field cannot go.
create or replace function "better_supabase"."archive_custom_object_field"(object uuid, key text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = archive_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if archive_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from archive_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "better_supabase"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = archive_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_object."title_field" = v_field."key" then
    raise exception '%: the field is the title field; pick another title field first', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if v_field."archived_at" is null then
    update "better_supabase"."custom_object_fields" x set "archived_at" = now(), "updated_at" = now() where x."id" = v_field."id";
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
    update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  perform "better_supabase".emit_event('custom_object.updated', jsonb_build_object('organizationId', v_object."tenant_id", 'id', v_object."id", 'key', v_object."key", 'version', v_object."version"), 'custom-objects/' || v_object."id"::text, (v_object."tenant_id"::text)::text, null, 'better-supabase/custom-objects');
  perform better_supabase.audit_event(
    event_type => 'custom_object.updated',
    category => 'configuration',
    target_type => 'custom_object',
    record_id => v_object."id"::text,
    target_label => v_object."key",
    tenant => (v_object."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_object."tenant_id", 'id', v_object."id", 'key', v_object."key", 'version', v_object."version")
  );
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."archive_custom_object_field"(uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."archive_custom_object_field"(uuid, text, timestamptz) to authenticated, service_role;

-- Restores an archived field with the values records kept. A required field
-- needs a value in every live record, and a unique one distinct values.
create or replace function "better_supabase"."restore_custom_object_field"(object uuid, key text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = restore_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if restore_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from restore_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "better_supabase"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = restore_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_field."archived_at" is not null then
    if v_field."required" and exists (
      select 1 from "better_supabase"."custom_object_records" x where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and not (x."data" ? v_field."key")
    ) then
      raise exception '%: records written while the field was archived hold no value for it', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
    end if;
    update "better_supabase"."custom_object_fields" x set "archived_at" = null, "updated_at" = now() where x."id" = v_field."id";
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
    update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  perform "better_supabase".emit_event('custom_object.updated', jsonb_build_object('organizationId', v_object."tenant_id", 'id', v_object."id", 'key', v_object."key", 'version', v_object."version"), 'custom-objects/' || v_object."id"::text, (v_object."tenant_id"::text)::text, null, 'better-supabase/custom-objects');
  perform better_supabase.audit_event(
    event_type => 'custom_object.updated',
    category => 'configuration',
    target_type => 'custom_object',
    record_id => v_object."id"::text,
    target_label => v_object."key",
    tenant => (v_object."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_object."tenant_id", 'id', v_object."id", 'key', v_object."key", 'version', v_object."version")
  );
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."restore_custom_object_field"(uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."restore_custom_object_field"(uuid, text, timestamptz) to authenticated, service_role;

-- Adds a record to the object with key object in tenant. The database checks
-- data against the object's fields. Needs custom_objects.write.
create or replace function "better_supabase"."create_custom_object_record"(tenant uuid, object text, data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_row "better_supabase"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x
  where x."tenant_id" = create_custom_object_record.tenant and x."key" = create_custom_object_record.object;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'The organization has no custom object with this key' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to add a record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  insert into "better_supabase"."custom_object_records" ("tenant_id", "object_id", "object_key", "data", "created_by", "updated_by")
  values (v_object."tenant_id", v_object."id", v_object."key", coalesce(create_custom_object_record.data, '{}'::jsonb), auth.uid(), auth.uid())
  returning * into v_row;
  perform "better_supabase".emit_event('custom_object_record.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key"), 'custom-object-records/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/custom-objects');
  perform better_supabase.audit_event(
    event_type => 'custom_object_record.created',
    category => 'data',
    target_type => 'custom_object_record',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key", 'title', v_row."title", 'data', v_row."data", 'createdBy', v_row."created_by", 'updatedBy', v_row."updated_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_custom_object_record"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_custom_object_record"(uuid, text, jsonb) to authenticated, service_role;

-- Changes the fields data names; a null value clears a field, and fields it
-- leaves out keep their values. expected_version is the updatedAt the caller
-- read.
create or replace function "better_supabase"."update_custom_object_record"(record uuid, data jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."custom_object_records" x where x."id" = update_custom_object_record.record for update;
  if v_row."id" is null or v_row."archived_at" is not null
    or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No record has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_RECORD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to change this record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object_record.expected_version is not null and v_row."updated_at" is distinct from update_custom_object_record.expected_version then
    raise exception 'The record changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if update_custom_object_record.data is null or jsonb_typeof(update_custom_object_record.data) <> 'object' then
    raise exception 'data must be a JSON object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  update "better_supabase"."custom_object_records" x set
    "data" = x."data" || update_custom_object_record.data,
    "updated_by" = auth.uid(),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('custom_object_record.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key"), 'custom-object-records/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/custom-objects');
  perform better_supabase.audit_event(
    event_type => 'custom_object_record.updated',
    category => 'data',
    target_type => 'custom_object_record',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key", 'title', v_row."title", 'data', v_row."data", 'createdBy', v_row."created_by", 'updatedBy', v_row."updated_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_custom_object_record"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."update_custom_object_record"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Deletes a record softly: it leaves lists and frees its unique values. false
-- when there is no such live record.
create or replace function "better_supabase"."delete_custom_object_record"(record uuid, expected_version timestamptz default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."custom_object_records" x where x."id" = delete_custom_object_record.record for update;
  if v_row."id" is null or v_row."archived_at" is not null
    or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.read'), false)) then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to change this record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if delete_custom_object_record.expected_version is not null and v_row."updated_at" is distinct from delete_custom_object_record.expected_version then
    raise exception 'The record changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  update "better_supabase"."custom_object_records" x set "archived_at" = now(), "updated_by" = auth.uid()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('custom_object_record.deleted', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key"), 'custom-object-records/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/custom-objects');
  perform better_supabase.audit_event(
    event_type => 'custom_object_record.deleted',
    category => 'data',
    target_type => 'custom_object_record',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key")
  );
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_custom_object_record"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."delete_custom_object_record"(uuid, timestamptz) to authenticated, service_role;

-- One live record the caller can read, or null.
create or replace function "better_supabase"."get_custom_object_record"(record uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'objectId', x."object_id", 'objectKey', x."object_key", 'title', x."title", 'data', x."data", 'createdBy', x."created_by", 'updatedBy', x."updated_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at")
  from "better_supabase"."custom_object_records" x
  where x."id" = get_custom_object_record.record and x."archived_at" is null
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'custom_objects.read'), false))
$$;
revoke execute on function "better_supabase"."get_custom_object_record"(uuid) from public, anon;
grant execute on function "better_supabase"."get_custom_object_record"(uuid) to authenticated, service_role;

-- A keyset page of the live records of the object with key object in tenant:
-- { items, hasMore, nextCursor }. filters is a list of { field, op, value }
-- with op one of eq, in, empty, gt, gte, lt, lte: eq and in match through the
-- GIN index on data, empty matches a field without a value, and gt, gte, lt, lte
-- need an indexed field. sort is createdAt (the default, newest first), title or
-- an indexed field, direction asc or desc; records without a value for a sort
-- field come last ascending and first descending. q matches the title. after
-- is the nextCursor of the page before. Needs custom_objects.read.
create or replace function "better_supabase"."list_custom_object_records"(tenant uuid, object text, filters jsonb default '[]', sort text default null, direction text default null, after text[] default null, page_size integer default 50, q text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
  v_sort "better_supabase"."custom_object_fields";
  v_filter jsonb;
  v_op text;
  v_ref text;
  v_cast text;
  v_column text;
  v_where text := '';
  v_i integer := 0;
  v_desc boolean;
  v_from text;
  v_value text;
  v_id text;
  v_keyset text := '';
  v_order text;
  v_outer text;
  v_pattern text;
  v_rows jsonb;
  v_more boolean;
  v_last jsonb;
  v_limit integer := least(greatest(coalesce(list_custom_object_records.page_size, 50), 1), 200);
begin
  select * into v_object from "better_supabase"."custom_objects" x
  where x."tenant_id" = list_custom_object_records.tenant and x."key" = list_custom_object_records.object;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'The organization has no custom object with this key' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if list_custom_object_records.filters is null or jsonb_typeof(list_custom_object_records.filters) <> 'array'
    or jsonb_array_length(list_custom_object_records.filters) > 20 then
    raise exception 'filters is a list of at most 20 { field, op, value }' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
  end if;
  for v_filter in select e from jsonb_array_elements(list_custom_object_records.filters) e loop
    select * into v_field from "better_supabase"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = v_filter ->> 'field' and x."archived_at" is null;
    if v_field."id" is null then
      raise exception '%: the object has no such field', v_filter ->> 'field' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end if;
    v_op := coalesce(v_filter ->> 'op', 'eq');
    v_ref := format('($3 -> %s -> ''value'')', v_i);
    case v_op
      when 'eq' then
        if coalesce(v_filter -> 'value', 'null'::jsonb) = 'null'::jsonb then
          raise exception '%: eq needs a value; use empty for a field without one', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and r."data" @> jsonb_build_object(%L, %s)', v_field."key",
          case when v_field."type" = 'multi_select' then 'jsonb_build_array(' || v_ref || ')' else v_ref end);
      when 'in' then
        if jsonb_typeof(v_filter -> 'value') is distinct from 'array'
          or jsonb_array_length(v_filter -> 'value') not between 1 and 100 then
          raise exception '%: in needs a list of 1 to 100 values', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and r."data" @> any (array(select jsonb_build_object(%L, %s) from jsonb_array_elements(%s) e))', v_field."key",
          case when v_field."type" = 'multi_select' then 'jsonb_build_array(e.value)' else 'e.value' end, v_ref);
      when 'empty' then
        if jsonb_typeof(coalesce(v_filter -> 'value', 'true'::jsonb)) <> 'boolean' then
          raise exception '%: empty takes true or false', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(case when coalesce((v_filter ->> 'value')::boolean, true)
          then ' and not (r."data" ? %L)' else ' and r."data" ? %L' end, v_field."key");
      when 'gt', 'gte', 'lt', 'lte' then
        if not v_field."indexed" then
          raise exception '%: % needs an indexed field', v_field."key", v_op using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_column := case when v_field."type" in ('number', 'money') then '"value_number"'
          when v_field."type" = 'datetime' then '"value_at"' else '"value_text"' end;
        v_cast := case when v_field."type" in ('number', 'money') then 'numeric'
          when v_field."type" = 'datetime' then 'timestamptz' else 'text' end;
        if jsonb_typeof(v_filter -> 'value') not in ('string', 'number')
          or not pg_input_is_valid(v_filter ->> 'value', v_cast) then
          raise exception '%: % needs a % value', v_field."key", v_op, v_cast using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and exists (select 1 from "better_supabase"."custom_object_index_values" w where w."record_id" = r."id" and w."field_id" = %L and w.%s %s (%s #>> ''{}'')::%s)',
          v_field."id", v_column,
          case v_op when 'gt' then '>' when 'gte' then '>=' when 'lt' then '<' else '<=' end,
          v_ref, v_cast);
      else
        raise exception '%: op must be one of eq, in, empty, gt, gte, lt, lte', v_op using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end case;
    v_i := v_i + 1;
  end loop;
  if list_custom_object_records.q is not null and btrim(list_custom_object_records.q) <> '' then
    v_pattern := '%' || replace(replace(replace(btrim(list_custom_object_records.q), '\', '\\'), '%', '\%'), '_', '\_') || '%';
    v_where := v_where || ' and r."title" ilike $7';
  end if;
  if list_custom_object_records.direction is not null and list_custom_object_records.direction not in ('asc', 'desc') then
    raise exception 'direction must be asc or desc' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
  end if;
  if list_custom_object_records.sort is null or list_custom_object_records.sort in ('createdAt', 'title') then
    v_desc := coalesce(list_custom_object_records.direction, case when list_custom_object_records.sort = 'title' then 'asc' else 'desc' end) = 'desc';
    v_column := case when list_custom_object_records.sort = 'title' then 'r."title"' else 'r."created_at"' end;
    v_cast := case when list_custom_object_records.sort = 'title' then 'text' else 'timestamptz' end;
    v_from := '"better_supabase"."custom_object_records" r';
    v_id := 'r."id"';
  else
    select * into v_sort from "better_supabase"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = list_custom_object_records.sort and x."archived_at" is null;
    if v_sort."id" is null or not v_sort."indexed" then
      raise exception 'sort must be createdAt, title or an indexed field' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end if;
    v_desc := coalesce(list_custom_object_records.direction, 'asc') = 'desc';
    v_column := 's.' || case when v_sort."type" in ('number', 'money') then '"value_number"'
      when v_sort."type" = 'datetime' then '"value_at"' else '"value_text"' end;
    v_cast := case when v_sort."type" in ('number', 'money') then 'numeric'
      when v_sort."type" = 'datetime' then 'timestamptz' else 'text' end;
    v_from := '"better_supabase"."custom_object_records" r join "better_supabase"."custom_object_index_values" s on s."record_id" = r."id" and s."field_id" = $6';
    v_id := 's."record_id"';
  end if;
  if list_custom_object_records.after is not null then
    if cardinality(list_custom_object_records.after) <> 3
      or list_custom_object_records.after[1] not in ('v', 'n')
      or not pg_input_is_valid(list_custom_object_records.after[3], 'uuid')
      or (list_custom_object_records.after[1] = 'v' and not pg_input_is_valid(list_custom_object_records.after[2], v_cast)) then
      raise exception 'The cursor is not one a page returned' using errcode = '22023', hint = 'CUSTOM_OBJECT_CURSOR_INVALID';
    end if;
    v_value := format('$4[2]::%s', v_cast);
    if list_custom_object_records.after[1] = 'n' then
      v_keyset := case when v_desc
        then format(' and ((%1$s is null and %2$s < $4[3]::uuid) or %1$s is not null)', v_column, v_id)
        else format(' and (%1$s is null and %2$s > $4[3]::uuid)', v_column, v_id) end;
    else
      v_keyset := case when v_desc
        then format(' and (%1$s < %3$s or (%1$s = %3$s and %2$s < $4[3]::uuid))', v_column, v_id, v_value)
        else format(' and (%1$s > %3$s or (%1$s = %3$s and %2$s > $4[3]::uuid) or %1$s is null)', v_column, v_id, v_value) end;
    end if;
  end if;
  v_order := case when v_desc then format('%s desc nulls first, %s desc', v_column, v_id)
    else format('%s asc nulls last, %s asc', v_column, v_id) end;
  v_outer := case when v_desc then 'p.sv desc nulls first, p.rid desc' else 'p.sv asc nulls last, p.rid asc' end;
  execute format(
    'select coalesce(jsonb_agg(jsonb_build_object(''item'', p.item, ''key'', p.sv::text, ''id'', p.rid) order by %s), ''[]''::jsonb) from (select jsonb_build_object(''id'', r."id", ''organizationId'', r."tenant_id", ''objectId'', r."object_id", ''objectKey'', r."object_key", ''title'', r."title", ''data'', r."data", ''createdBy'', r."created_by", ''updatedBy'', r."updated_by", ''createdAt'', r."created_at", ''updatedAt'', r."updated_at") as item, %s as sv, %s as rid from %s where r."tenant_id" = $1 and r."object_id" = $2 and r."archived_at" is null%s%s order by %s limit $5) p',
    v_outer, v_column, v_id, v_from, v_where, v_keyset, v_order)
  into v_rows
  using list_custom_object_records.tenant, v_object."id", list_custom_object_records.filters, list_custom_object_records.after, v_limit + 1, v_sort."id", v_pattern;
  v_more := jsonb_array_length(v_rows) > v_limit;
  if v_more then
    v_rows := v_rows - v_limit;
  end if;
  v_last := v_rows -> (jsonb_array_length(v_rows) - 1);
  return jsonb_build_object(
    'items', coalesce((select jsonb_agg(e.value -> 'item' order by e.n) from jsonb_array_elements(v_rows) with ordinality e(value, n)), '[]'::jsonb),
    'hasMore', v_more,
    'nextCursor', case when v_more then jsonb_build_array(
      case when v_last ->> 'key' is null then 'n' else 'v' end,
      coalesce(v_last ->> 'key', ''),
      v_last ->> 'id'
    ) end
  );
end;
$$;
revoke execute on function "better_supabase"."list_custom_object_records"(uuid, text, jsonb, text, text, text[], integer, text) from public, anon;
grant execute on function "better_supabase"."list_custom_object_records"(uuid, text, jsonb, text, text, text[], integer, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."custom_objects" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."custom_objects" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."custom_objects" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."custom_objects" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."custom_object_fields" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."custom_object_fields" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."custom_object_fields" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."custom_object_fields" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."custom_object_records" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."custom_object_records" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."custom_object_records" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."custom_object_records" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."custom_objects"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."custom_object_fields"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."custom_object_records"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What custom-objects declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_custom_objects"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"custom-objects","level":3,"operations":{"read":"custom_objects.read","write":"custom_objects.write","manage":"custom_objects.manage"},"tables":[
  {"name":"better_supabase.custom_objects","table":"\"better_supabase\".\"custom_objects\"","tenant":"tenant_id"},
  {"name":"better_supabase.custom_object_fields","table":"\"better_supabase\".\"custom_object_fields\"","tenant":"tenant_id"},
  {"name":"better_supabase.custom_object_records","table":"\"better_supabase\".\"custom_object_records\"","tenant":"tenant_id"},
  {"name":"better_supabase.custom_object_unique_values","table":"\"better_supabase\".\"custom_object_unique_values\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.custom_object_index_values","table":"\"better_supabase\".\"custom_object_index_values\"","tenant":"tenant_id","export":false}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_custom_objects"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_custom_objects"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.custom_objects deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"custom_object","event_prefix":"custom_object","archive_column":"archived_at"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.custom_object_fields deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"custom_object_field","event_prefix":"custom_object_field","archive_column":"archived_at"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.custom_object_records deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"custom_object_record","event_prefix":"custom_object_record","archive_column":"archived_at"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_211_custom_objects.sql
-- better-supabase module: custom-objects
-- @bsb-block-data custom-objects
-- @bsb-hash sha256:0869695e254e6af815907b524c5c5de96878261ebd3f72d3545d4c1f8a34038c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('custom-objects', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_211_custom_objects.sql
-- better-supabase module: custom-objects
-- @bsb-block custom-objects@1 managed
-- @bsb-hash sha256:0ee1f9fca00c893fbdc3d3df329f94c1bf8e862dd27941efedc74f4147b4934e
-- Entity types an organization defines at runtime: object and field definitions as rows, records in one shared table with every value checked in the database against the fields, unique and indexed fields through value tables, keyset lists with filters and sorts on field values, and records that register as one record type for comments, attachments, timeline and search.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Custom objects: entity types an organization defines at runtime, stored as
-- definitions and records in shared tables, with every value checked in the
-- database against the object's fields.

-- The object types an organization defines at runtime: a horse, a wedding, a
-- legal matter. Definitions are rows; no table is created per object.
create table "app_private"."custom_objects" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_custom_objects_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "singular_label" text not null constraint bsb_custom_objects_singular_label_check check (length("singular_label") >= 1 and length("singular_label") <= 100),
  "plural_label" text not null constraint bsb_custom_objects_plural_label_check check (length("plural_label") >= 1 and length("plural_label") <= 100),
  "icon" text constraint bsb_custom_objects_icon_check check ("icon" is null or length("icon") <= 100),
  "title_field" text constraint bsb_custom_objects_title_field_check check ("title_field" is null or "title_field" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "version" integer not null default 1 constraint bsb_custom_objects_version_check check ("version" >= 1),
  "archived_at" timestamptz,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key"),
  unique ("tenant_id", "id")
);
create index "custom_objects_created_by_idx" on "app_private"."custom_objects" ("created_by") where "created_by" is not null;
alter table "app_private"."custom_objects" enable row level security;
revoke all on "app_private"."custom_objects" from public, anon, authenticated;
grant select on "app_private"."custom_objects" to authenticated;
grant all on "app_private"."custom_objects" to service_role;
create policy bsb_custom_objects_read on "app_private"."custom_objects"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- The fields of an object, from a closed set of types. settings holds the
-- options of a select, the scale of a number or the currency of money; target
-- names what a relation points at: a record type, or object:<key>.
create table "app_private"."custom_object_fields" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "object_id" uuid not null,
  "key" text not null constraint bsb_custom_object_fields_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "label" text not null constraint bsb_custom_object_fields_label_check check (length("label") >= 1 and length("label") <= 200),
  "type" text not null constraint bsb_custom_object_fields_type_check check ("type" in ('text', 'long_text', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'multi_select', 'relation', 'user', 'email', 'url')),
  "settings" jsonb not null default '{}'::jsonb constraint bsb_custom_object_fields_settings_check check (jsonb_typeof("settings") = 'object'),
  "target" text constraint bsb_custom_object_fields_target_check check ("target" is null or length("target") <= 100),
  "required" boolean not null default false,
  "is_unique" boolean not null default false,
  "indexed" boolean not null default false,
  "position" integer not null default 0,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_custom_object_fields_check check (("type" = 'relation') = ("target" is not null)),
  foreign key ("tenant_id", "object_id") references "app_private"."custom_objects" ("tenant_id", "id") on delete cascade,
  unique ("object_id", "key")
);
create index "custom_object_fields_object_idx" on "app_private"."custom_object_fields" ("tenant_id", "object_id", "position");
alter table "app_private"."custom_object_fields" enable row level security;
revoke all on "app_private"."custom_object_fields" from public, anon, authenticated;
grant select on "app_private"."custom_object_fields" to authenticated;
grant all on "app_private"."custom_object_fields" to service_role;
create policy bsb_custom_object_fields_read on "app_private"."custom_object_fields"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- The records of every object in one table. data holds the values by field
-- key, checked against the fields on every write; title follows the object's
-- title field. object_key repeats the object's key, which never changes, so a
-- provider can narrow a grant to one object type by a column.
create table "app_private"."custom_object_records" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "object_id" uuid not null,
  "object_key" text not null,
  "data" jsonb not null default '{}'::jsonb constraint bsb_custom_object_records_data_check check (jsonb_typeof("data") = 'object' and pg_column_size("data") <= 262144),
  "title" text not null default '',
  "created_by" uuid references auth.users (id) on delete set null,
  "updated_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  "archived_at" timestamptz,
  foreign key ("tenant_id", "object_id") references "app_private"."custom_objects" ("tenant_id", "id") on delete cascade,
  unique ("tenant_id", "id")
);
create index "custom_object_records_object_idx" on "app_private"."custom_object_records" ("tenant_id", "object_id", "created_at", "id");
create index "custom_object_records_title_idx" on "app_private"."custom_object_records" ("tenant_id", "object_id", "title", "id") where "archived_at" is null;
create index "custom_object_records_object_key_idx" on "app_private"."custom_object_records" ("tenant_id", "object_key");
create index "custom_object_records_data_idx" on "app_private"."custom_object_records" using gin ("data" jsonb_path_ops);
create index "custom_object_records_created_by_idx" on "app_private"."custom_object_records" ("created_by") where "created_by" is not null;
create index "custom_object_records_updated_by_idx" on "app_private"."custom_object_records" ("updated_by") where "updated_by" is not null;
alter table "app_private"."custom_object_records" enable row level security;
revoke all on "app_private"."custom_object_records" from public, anon, authenticated;
grant select on "app_private"."custom_object_records" to authenticated;
grant all on "app_private"."custom_object_records" to service_role;
create policy bsb_custom_object_records_read on "app_private"."custom_object_records"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- One row per live record and unique field: the normalized value. Its primary
-- key refuses a second record with the same value, with no index per object.
create table "app_private"."custom_object_unique_values" (
  "tenant_id" uuid not null,
  "field_id" uuid not null references "app_private"."custom_object_fields" ("id") on delete cascade,
  "value" text not null,
  "record_id" uuid not null references "app_private"."custom_object_records" ("id") on delete cascade,
  primary key ("tenant_id", "field_id", "value")
);
create index "custom_object_unique_values_field_idx" on "app_private"."custom_object_unique_values" ("field_id");
create index "custom_object_unique_values_record_idx" on "app_private"."custom_object_unique_values" ("record_id");
alter table "app_private"."custom_object_unique_values" enable row level security;
revoke all on "app_private"."custom_object_unique_values" from public, anon, authenticated;
grant all on "app_private"."custom_object_unique_values" to service_role;

-- One row per live record and indexed field, empty values included, so a list
-- sorts and range-filters by a field through a btree on (field, value).
create table "app_private"."custom_object_index_values" (
  "tenant_id" uuid not null,
  "field_id" uuid not null references "app_private"."custom_object_fields" ("id") on delete cascade,
  "record_id" uuid not null references "app_private"."custom_object_records" ("id") on delete cascade,
  "value_text" text,
  "value_number" numeric,
  "value_at" timestamptz,
  primary key ("record_id", "field_id")
);
create index "custom_object_index_values_text_idx" on "app_private"."custom_object_index_values" ("field_id", "value_text", "record_id");
create index "custom_object_index_values_number_idx" on "app_private"."custom_object_index_values" ("field_id", "value_number", "record_id");
create index "custom_object_index_values_time_idx" on "app_private"."custom_object_index_values" ("field_id", "value_at", "record_id");
alter table "app_private"."custom_object_index_values" enable row level security;
revoke all on "app_private"."custom_object_index_values" from public, anon, authenticated;
grant all on "app_private"."custom_object_index_values" to service_role;

-- Why one value does not fit a field of type, settings and target, or null
-- when it fits. Relations and users are looked up in the tenant.
create or replace function "app_private"."custom_object_value_error"(tenant uuid, type text, settings jsonb, target text, value jsonb)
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
      v_text := custom_object_value_error.value #>> '{}';
      if custom_object_value_error.type = 'long_text' then
        if length(v_text) > 100000 then
          return 'must be at most 100000 characters';
        end if;
      elsif length(v_text) > 1000 then
        return 'must be at most 1000 characters';
      end if;
      if custom_object_value_error.type = 'email' and not (custom_object_value_error.value #>> '{}' ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$') then
        return 'must be an email address';
      end if;
      if custom_object_value_error.type = 'url' and not (custom_object_value_error.value #>> '{}' ~* '^https?://\S+$') then
        return 'must be an http or https URL';
      end if;
    when 'number' then
      if jsonb_typeof(custom_object_value_error.value) <> 'number' then
        return 'must be a number';
      end if;
      if custom_object_value_error.settings ? 'scale'
        and scale((custom_object_value_error.value #>> '{}')::numeric) > (custom_object_value_error.settings ->> 'scale')::integer then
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
        or custom_object_value_error.value #>> '{}' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'date') then
        return 'must be a date as YYYY-MM-DD';
      end if;
    when 'datetime' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or custom_object_value_error.value #>> '{}' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2}(\.[0-9]{1,6})?)?(Z|[+-][0-9]{2}:[0-9]{2})$'
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'timestamptz') then
        return 'must be an ISO 8601 date and time with an offset';
      end if;
    when 'boolean' then
      if jsonb_typeof(custom_object_value_error.value) <> 'boolean' then
        return 'must be true or false';
      end if;
    when 'select' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or not exists (select 1 from jsonb_array_elements(v_options) x where x ->> 'value' = custom_object_value_error.value #>> '{}') then
        return 'must be one of the options';
      end if;
    when 'multi_select' then
      if jsonb_typeof(custom_object_value_error.value) <> 'array' then
        return 'must be a list of options';
      end if;
      if jsonb_array_length(custom_object_value_error.value) > 200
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
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'uuid')
        or not exists (
          select 1 from "better_supabase"."memberships" mm
          where mm."organization_id" = custom_object_value_error.tenant
            and mm."user_id" = (custom_object_value_error.value #>> '{}')::uuid and mm."disabled_at" is null
        ) then
        return 'must be a member of the organization';
      end if;
    when 'relation' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or not "app_private"."custom_object_relation_exists"(custom_object_value_error.tenant, custom_object_value_error.target, custom_object_value_error.value #>> '{}') then
        return format('must be the id of a %s in the organization', custom_object_value_error.target);
      end if;
    else
      return format('has the unknown type %s', custom_object_value_error.type);
  end case;
  return null;
end;
$$;
revoke execute on function "app_private"."custom_object_value_error"(uuid, text, jsonb, text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."custom_object_value_error"(uuid, text, jsonb, text, jsonb) to service_role;

-- Whether value is the id of a live record of target in tenant: a record type
-- of config.recordTypes, or object:<key> for a custom object's record.
create or replace function "app_private"."custom_object_relation_exists"(tenant uuid, target text, value text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if custom_object_relation_exists.target like 'object:%' then
    return pg_input_is_valid(custom_object_relation_exists.value, 'uuid') and exists (
      select 1 from "app_private"."custom_object_records" x
      where x."id" = custom_object_relation_exists.value::uuid
        and x."tenant_id" = custom_object_relation_exists.tenant
        and x."object_key" = substr(custom_object_relation_exists.target, 8)
        and x."archived_at" is null
    );
  end if;
  case custom_object_relation_exists.target
    when '' then return false;
    else
      return false;
  end case;
end;
$$;
revoke execute on function "app_private"."custom_object_relation_exists"(uuid, text, text) from public, anon, authenticated;
grant execute on function "app_private"."custom_object_relation_exists"(uuid, text, text) to service_role;

-- The text a unique field compares: case and surrounding space folded for
-- text, the number without trailing zeros, the instant in UTC. Long text is
-- hashed so the key fits a btree entry.
create or replace function "app_private"."custom_object_unique_key"(type text, value jsonb)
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
revoke execute on function "app_private"."custom_object_unique_key"(text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."custom_object_unique_key"(text, jsonb) to service_role;

-- Checks data for a record of object: an object, only active fields (a value
-- an archived field kept from previous may stay), every required field set,
-- every value fitting its field. Unchanged values are not checked again.
-- Returns data without its null values.
create or replace function "app_private"."custom_object_check_data"(object uuid, tenant uuid, data jsonb, previous jsonb default null)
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
    raise exception 'data must be a JSON object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) into v_data
  from jsonb_each(custom_object_check_data.data) e
  where e.value <> 'null'::jsonb;
  for v_key in select k from jsonb_object_keys(v_data) k loop
    if not exists (
      select 1 from "app_private"."custom_object_fields" x
      where x."object_id" = custom_object_check_data.object and x."key" = v_key and x."archived_at" is null
    ) and (custom_object_check_data.previous -> v_key) is distinct from (v_data -> v_key) then
      raise exception '%: the object has no such field', v_key using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
    end if;
  end loop;
  for v_field in
    select x."key" as key, x."type" as type, x."settings" as settings, x."target" as target, x."required" as required
    from "app_private"."custom_object_fields" x
    where x."object_id" = custom_object_check_data.object and x."archived_at" is null
  loop
    v_value := v_data -> v_field.key;
    if v_value is null then
      if v_field.required then
        raise exception '%: a value is required', v_field.key using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
      end if;
      continue;
    end if;
    if (custom_object_check_data.previous -> v_field.key) = v_value then
      continue;
    end if;
    v_error := "app_private"."custom_object_value_error"(custom_object_check_data.tenant, v_field.type, v_field.settings, v_field.target, v_value);
    if v_error is not null then
      raise exception '%: %', v_field.key, v_error using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
    end if;
  end loop;
  return v_data;
end;
$$;
revoke execute on function "app_private"."custom_object_check_data"(uuid, uuid, jsonb, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."custom_object_check_data"(uuid, uuid, jsonb, jsonb) to service_role;

-- Before a record is written: its object is live and in the record's tenant,
-- its data fits the fields, and object_key and title follow the object.
create or replace function "app_private"."custom_object_record_check"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "app_private"."custom_objects";
begin
  select * into v_object from "app_private"."custom_objects" x
  where x."id" = new."object_id" and x."tenant_id" = new."tenant_id";
  if v_object."id" is null then
    raise exception 'The custom object does not exist in this organization' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if tg_op = 'UPDATE' and new."object_id" <> old."object_id" then
    raise exception 'A record stays with its object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  if tg_op = 'INSERT' or new."data" is distinct from old."data" then
    if v_object."archived_at" is not null then
      raise exception 'The custom object is archived; restore it to change its records' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
    end if;
    new."data" := "app_private"."custom_object_check_data"(new."object_id", new."tenant_id", new."data", case when tg_op = 'UPDATE' then old."data" end);
  end if;
  new."object_key" := v_object."key";
  new."title" := coalesce(
    nullif(left(new."data" ->> v_object."title_field", 500), ''),
    v_object."singular_label" || ' ' || left(new."id"::text, 8)
  );
  return new;
end;
$$;
revoke execute on function "app_private"."custom_object_record_check"() from public, anon, authenticated;
create trigger "bsb_custom_object_record_check" before insert or update on "app_private"."custom_object_records"
  for each row execute function "app_private"."custom_object_record_check"();

-- Rewrites the unique and index rows of one field for every live record of
-- its object. A repeated value of a unique field refuses the change.
create or replace function "app_private"."custom_object_refill_field"(field uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_field "app_private"."custom_object_fields";
begin
  select * into v_field from "app_private"."custom_object_fields" x where x."id" = custom_object_refill_field.field;
  delete from "app_private"."custom_object_unique_values" x where x."field_id" = v_field."id";
  delete from "app_private"."custom_object_index_values" x where x."field_id" = v_field."id";
  if v_field."archived_at" is not null then
    return;
  end if;
  if v_field."is_unique" then
    begin
      insert into "app_private"."custom_object_unique_values" ("tenant_id", "field_id", "value", "record_id")
      select x."tenant_id", v_field."id", "app_private"."custom_object_unique_key"(v_field."type", x."data" -> v_field."key"), x."id"
      from "app_private"."custom_object_records" x
      where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id"
        and x."archived_at" is null and x."data" ? v_field."key";
    exception when unique_violation then
      raise exception '%: two records hold the same value, so the field cannot be unique', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_VALUE_TAKEN';
    end;
  end if;
  if v_field."indexed" then
    insert into "app_private"."custom_object_index_values" ("tenant_id", "field_id", "record_id", "value_text", "value_number", "value_at")
    select x."tenant_id", v_field."id", x."id", i.value_text, i.value_number, i.value_at
    from "app_private"."custom_object_records" x
    cross join lateral "app_private"."custom_object_index_value"(v_field."type", x."data" -> v_field."key") i
    where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id"
      and x."archived_at" is null;
  end if;
end;
$$;
revoke execute on function "app_private"."custom_object_refill_field"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."custom_object_refill_field"(uuid) to service_role;

-- The columns of an index row for one value of type: a number or a money
-- amount, an instant, or text (dates sort as YYYY-MM-DD).
create or replace function "app_private"."custom_object_index_value"(type text, value jsonb, out value_text text, out value_number numeric, out value_at timestamptz)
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
revoke execute on function "app_private"."custom_object_index_value"(text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."custom_object_index_value"(text, jsonb) to service_role;

-- After a record is written: its unique and index rows follow its data, and a
-- deleted record holds none, so its unique values are free again.
create or replace function "app_private"."custom_object_record_sync"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_field record;
  v_value jsonb;
begin
  if tg_op = 'UPDATE' and new."data" = old."data"
    and new."archived_at" is not distinct from old."archived_at" then
    return null;
  end if;
  delete from "app_private"."custom_object_unique_values" x where x."record_id" = new."id";
  delete from "app_private"."custom_object_index_values" x where x."record_id" = new."id";
  if new."archived_at" is not null then
    return null;
  end if;
  for v_field in
    select x."id" as id, x."key" as key, x."type" as type, x."is_unique" as is_unique, x."indexed" as indexed
    from "app_private"."custom_object_fields" x
    where x."object_id" = new."object_id" and x."archived_at" is null
      and (x."is_unique" or x."indexed")
  loop
    v_value := new."data" -> v_field.key;
    if v_field.is_unique and v_value is not null then
      begin
        insert into "app_private"."custom_object_unique_values" ("tenant_id", "field_id", "value", "record_id")
        values (new."tenant_id", v_field.id, "app_private"."custom_object_unique_key"(v_field.type, v_value), new."id");
      exception when unique_violation then
        raise exception '%: another record holds this value', v_field.key using errcode = 'PT409', hint = 'CUSTOM_OBJECT_VALUE_TAKEN';
      end;
    end if;
    if v_field.indexed then
      insert into "app_private"."custom_object_index_values" ("tenant_id", "field_id", "record_id", "value_text", "value_number", "value_at")
      select new."tenant_id", v_field.id, new."id", i.value_text, i.value_number, i.value_at
      from "app_private"."custom_object_index_value"(v_field.type, v_value) i;
    end if;
  end loop;
  return null;
end;
$$;
revoke execute on function "app_private"."custom_object_record_sync"() from public, anon, authenticated;
create trigger "bsb_custom_object_record_sync" after insert or update on "app_private"."custom_object_records"
  for each row execute function "app_private"."custom_object_record_sync"();

-- Checks a field definition before it is stored: its key, label and type, the
-- settings its type takes, the target of a relation, and that unique and
-- indexed suit the type.
create or replace function "app_private"."custom_object_check_field"(field "app_private"."custom_object_fields")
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
  if field."key" is null or field."key" !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'A field key is lower case letters, digits and underscores, starting with a letter' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."label" is null or length(field."label") not between 1 and 200 then
    raise exception '%: a field needs a label of 1 to 200 characters', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" is null or field."type" not in ('text', 'long_text', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'multi_select', 'relation', 'user', 'email', 'url') then
    raise exception '%: the type must be one of text, long_text, number, money, date, datetime, boolean, select, multi_select, relation, user, email, url', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."settings" is null or jsonb_typeof(field."settings") <> 'object' then
    raise exception '%: settings must be an object', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  v_allowed := case field."type"
    when 'select' then array['options']
    when 'multi_select' then array['options']
    when 'number' then array['scale']
    when 'money' then array['currency']
    else array[]::text[]
  end;
  if exists (select 1 from jsonb_object_keys(field."settings") k where k <> all (v_allowed)) then
    raise exception '%: a % field takes only these settings: %', field."key", field."type", array_to_string(v_allowed, ', ') using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" in ('select', 'multi_select') then
    v_options := field."settings" -> 'options';
    if v_options is null or jsonb_typeof(v_options) <> 'array'
      or jsonb_array_length(v_options) not between 1 and 200
      or exists (
        select 1 from jsonb_array_elements(v_options) e
        where jsonb_typeof(e) <> 'object' or jsonb_typeof(e -> 'value') is distinct from 'string'
          or length(e ->> 'value') not between 1 and 100
          or (e ? 'label' and jsonb_typeof(e -> 'label') <> 'string')
      )
      or (select count(distinct e ->> 'value') from jsonb_array_elements(v_options) e) <> jsonb_array_length(v_options) then
      raise exception '%: options is a list of 1 to 200 distinct { value, label }', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
  end if;
  if field."settings" ? 'scale' and (
    jsonb_typeof(field."settings" -> 'scale') <> 'number'
    or (field."settings" ->> 'scale') !~ '^[0-9]+$'
    or (field."settings" ->> 'scale')::integer > 10
  ) then
    raise exception '%: scale is a whole number of decimals from 0 to 10', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."settings" ? 'currency' and coalesce(field."settings" ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception '%: currency is an ISO 4217 code', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" = 'relation' then
    if field."target" is null then
      raise exception '%: a relation needs a target: a record type, or object:<key>', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
    if field."target" like 'object:%' then
      if not exists (
        select 1 from "app_private"."custom_objects" x
        where x."tenant_id" = field."tenant_id" and x."key" = substr(field."target", 8)
      ) then
        raise exception '%: the target names no custom object of this organization', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
      end if;
    elsif field."target" <> all (array[]::text[]) then
      raise exception '%: the target is not a record type with a tenant', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
  elsif field."target" is not null then
    raise exception '%: only a relation has a target', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."is_unique" and field."type" not in ('text', 'email', 'url', 'number', 'date', 'datetime') then
    raise exception '%: a % field cannot be unique', field."key", field."type" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."indexed" and field."type" not in ('text', 'email', 'url', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'relation', 'user') then
    raise exception '%: a % field cannot be indexed', field."key", field."type" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
end;
$$;
revoke execute on function "app_private"."custom_object_check_field"("app_private"."custom_object_fields") from public, anon, authenticated;
grant execute on function "app_private"."custom_object_check_field"("app_private"."custom_object_fields") to service_role;

-- Adds one field from its JSON spec { key, label, type, settings, target,
-- required, unique, indexed, position } to a live object, within the cap. A
-- required field needs an object without live records.
create or replace function "app_private"."custom_object_add_field"(object uuid, spec jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "app_private"."custom_objects";
  v_field "app_private"."custom_object_fields";
begin
  select * into v_object from "app_private"."custom_objects" x where x."id" = custom_object_add_field.object;
  if custom_object_add_field.spec is null or jsonb_typeof(custom_object_add_field.spec) <> 'object' then
    raise exception 'A field is an object { key, label, type, ... }' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if exists (
    select 1 from jsonb_object_keys(custom_object_add_field.spec) k
    where k not in ('key', 'label', 'type', 'settings', 'target', 'required', 'unique', 'indexed', 'position')
  ) then
    raise exception 'A field takes key, label, type, settings, target, required, unique, indexed and position' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if (select count(*) from "app_private"."custom_object_fields" x where x."object_id" = v_object."id") >= 200 then
    raise exception 'A custom object has at most 200 fields, archived ones included' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
  end if;
  v_field."id" := gen_random_uuid();
  v_field."tenant_id" := v_object."tenant_id";
  v_field."object_id" := v_object."id";
  v_field."key" := custom_object_add_field.spec ->> 'key';
  v_field."label" := custom_object_add_field.spec ->> 'label';
  v_field."type" := custom_object_add_field.spec ->> 'type';
  v_field."settings" := coalesce(custom_object_add_field.spec -> 'settings', '{}'::jsonb);
  v_field."target" := custom_object_add_field.spec ->> 'target';
  v_field."required" := coalesce((custom_object_add_field.spec ->> 'required')::boolean, false);
  v_field."is_unique" := coalesce((custom_object_add_field.spec ->> 'unique')::boolean, false);
  v_field."indexed" := coalesce((custom_object_add_field.spec ->> 'indexed')::boolean, false);
  v_field."position" := coalesce((custom_object_add_field.spec ->> 'position')::integer,
    (select coalesce(max(x."position") + 1, 0) from "app_private"."custom_object_fields" x where x."object_id" = v_object."id"));
  v_field."created_at" := now();
  v_field."updated_at" := now();
  perform "app_private"."custom_object_check_field"(v_field);
  if exists (select 1 from "app_private"."custom_object_fields" x where x."object_id" = v_object."id" and x."key" = v_field."key") then
    raise exception '%: the object has a field with this key, maybe archived', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_KEY_TAKEN';
  end if;
  if v_field."required" and exists (select 1 from "app_private"."custom_object_records" x where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null) then
    raise exception '%: a new field on an object with records cannot be required; add it, fill it in, then require it', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  insert into "app_private"."custom_object_fields" values (v_field.*);
  if v_field."indexed" then
    perform "app_private"."custom_object_refill_field"(v_field."id");
  end if;
end;
$$;
revoke execute on function "app_private"."custom_object_add_field"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."custom_object_add_field"(uuid, jsonb) to service_role;

-- Defines an object in tenant with its first fields. key never changes; it
-- names the object in URLs, relations and code. Needs custom_objects.manage.
create or replace function "app_private"."create_custom_object"(tenant uuid, key text, singular_label text, plural_label text, icon text default null, title_field text default null, fields jsonb default '[]')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "app_private"."custom_objects";
  v_spec jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_custom_object.tenant, 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to define a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if create_custom_object.key is null or create_custom_object.key !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'An object key is lower case letters, digits and underscores, starting with a letter' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  if coalesce(length(create_custom_object.singular_label), 0) not between 1 and 100
    or coalesce(length(create_custom_object.plural_label), 0) not between 1 and 100 then
    raise exception 'An object needs singular and plural labels of 1 to 100 characters' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  if create_custom_object.fields is null or jsonb_typeof(create_custom_object.fields) <> 'array' then
    raise exception 'fields must be a list' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('custom_objects:' || create_custom_object.tenant::text, 0));
  if (select count(*) from "app_private"."custom_objects" x where x."tenant_id" = create_custom_object.tenant and x."archived_at" is null) >= 50 then
    raise exception 'An organization has at most 50 live custom objects' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
  end if;
  if exists (select 1 from "app_private"."custom_objects" x where x."tenant_id" = create_custom_object.tenant and x."key" = create_custom_object.key) then
    raise exception 'The organization has a custom object with this key, maybe archived' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_KEY_TAKEN';
  end if;
  insert into "app_private"."custom_objects" ("tenant_id", "key", "singular_label", "plural_label", "icon", "created_by")
  values (create_custom_object.tenant, create_custom_object.key, create_custom_object.singular_label, create_custom_object.plural_label, create_custom_object.icon, auth.uid())
  returning * into v_object;
  for v_spec in select e from jsonb_array_elements(create_custom_object.fields) e loop
    perform "app_private"."custom_object_add_field"(v_object."id", v_spec);
  end loop;
  if create_custom_object.title_field is not null then
    if not exists (
      select 1 from "app_private"."custom_object_fields" x
      where x."object_id" = v_object."id" and x."key" = create_custom_object.title_field
        and x."type" in ('text', 'email', 'url', 'number', 'date', 'select')
    ) then
      raise exception 'title_field must name a field of type text, email, url, number, date, select' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
    end if;
    update "app_private"."custom_objects" x set "title_field" = create_custom_object.title_field
    where x."id" = v_object."id"
    returning * into v_object;
  end if;
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "app_private"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."create_custom_object"(uuid, text, text, text, text, text, jsonb) from public, anon;
grant execute on function "app_private"."create_custom_object"(uuid, text, text, text, text, text, jsonb) to authenticated, service_role;

-- Changes an object's singularLabel, pluralLabel, icon or titleField (null
-- clears it). The key never changes. Titles of the records follow.
create or replace function "app_private"."update_custom_object"(object uuid, changes jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "app_private"."custom_objects";
  v_title text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "app_private"."custom_objects" x where x."id" = update_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object.expected_version is not null and v_object."updated_at" is distinct from update_custom_object.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  if update_custom_object.changes is null or jsonb_typeof(update_custom_object.changes) <> 'object'
    or exists (
      select 1 from jsonb_object_keys(update_custom_object.changes) k
      where k not in ('singularLabel', 'pluralLabel', 'icon', 'titleField')
    ) then
    raise exception 'changes takes singularLabel, pluralLabel, icon and titleField; the key never changes' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  v_title := case when update_custom_object.changes ? 'titleField'
    then update_custom_object.changes ->> 'titleField' else v_object."title_field" end;
  if v_title is not null and not exists (
    select 1 from "app_private"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = v_title and x."archived_at" is null
      and x."type" in ('text', 'email', 'url', 'number', 'date', 'select')
  ) then
    raise exception 'titleField must name a live field of type text, email, url, number, date, select' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  update "app_private"."custom_objects" x set
    "singular_label" = coalesce(update_custom_object.changes ->> 'singularLabel', x."singular_label"),
    "plural_label" = coalesce(update_custom_object.changes ->> 'pluralLabel', x."plural_label"),
    "icon" = case when update_custom_object.changes ? 'icon' then update_custom_object.changes ->> 'icon' else x."icon" end,
    "title_field" = v_title,
    "version" = x."version" + 1,
    "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  -- The before trigger recomputes each title; the data stays as it is.
  update "app_private"."custom_object_records" x set "updated_at" = x."updated_at"
  where x."tenant_id" = v_object."tenant_id" and x."object_id" = v_object."id";
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "app_private"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."update_custom_object"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "app_private"."update_custom_object"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Archives an object: its definition and records stay, new records and
-- changes are refused, and it leaves the cap. restore_custom_object undoes it.
create or replace function "app_private"."archive_custom_object"(object uuid, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "app_private"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "app_private"."custom_objects" x where x."id" = archive_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if archive_custom_object.expected_version is not null and v_object."updated_at" is distinct from archive_custom_object.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is null then
    update "app_private"."custom_objects" x set "archived_at" = now(), "updated_at" = now()
    where x."id" = v_object."id"
    returning * into v_object;
    null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "app_private"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."archive_custom_object"(uuid, timestamptz) from public, anon;
grant execute on function "app_private"."archive_custom_object"(uuid, timestamptz) to authenticated, service_role;

create or replace function "app_private"."restore_custom_object"(object uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "app_private"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "app_private"."custom_objects" x where x."id" = restore_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if null::timestamptz is not null and v_object."updated_at" is distinct from null::timestamptz then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    if (select count(*) from "app_private"."custom_objects" x where x."tenant_id" = v_object."tenant_id" and x."archived_at" is null) >= 50 then
      raise exception 'An organization has at most 50 live custom objects' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
    end if;
    update "app_private"."custom_objects" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_object."id"
    returning * into v_object;
    null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "app_private"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."restore_custom_object"(uuid) from public, anon;
grant execute on function "app_private"."restore_custom_object"(uuid) to authenticated, service_role;

-- One object by key, with every field (archived ones carry archivedAt), or
-- null when the caller cannot read it.
create or replace function "app_private"."get_custom_object"(tenant uuid, key text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'singularLabel', x."singular_label", 'pluralLabel', x."plural_label", 'icon', x."icon", 'titleField', x."title_field", 'version', x."version", 'archivedAt', x."archived_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "app_private"."custom_object_fields" y where y."object_id" = x."id"), '[]'::jsonb))
  from "app_private"."custom_objects" x
  where x."tenant_id" = get_custom_object.tenant and x."key" = get_custom_object.key
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'custom_objects.read'), false))
$$;
revoke execute on function "app_private"."get_custom_object"(uuid, text) from public, anon;
grant execute on function "app_private"."get_custom_object"(uuid, text) to authenticated, service_role;

-- The objects of tenant the caller can read, by plural label. The cap keeps
-- the list short, so it has no pages.
create or replace function "app_private"."list_custom_objects"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'singularLabel', x."singular_label", 'pluralLabel', x."plural_label", 'icon', x."icon", 'titleField', x."title_field", 'version', x."version", 'archivedAt', x."archived_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "app_private"."custom_object_fields" y where y."object_id" = x."id"), '[]'::jsonb)) order by lower(x."plural_label"), x."key"), '[]'::jsonb)
  from "app_private"."custom_objects" x
  where x."tenant_id" = list_custom_objects.tenant
    and (list_custom_objects.include_archived or x."archived_at" is null)
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'custom_objects.read'), false))
$$;
revoke execute on function "app_private"."list_custom_objects"(uuid, boolean) from public, anon;
grant execute on function "app_private"."list_custom_objects"(uuid, boolean) to authenticated, service_role;

-- Adds a field to an object. expected_version is the object's updatedAt.
create or replace function "app_private"."create_custom_object_field"(object uuid, field jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "app_private"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "app_private"."custom_objects" x where x."id" = create_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if create_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from create_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  perform "app_private"."custom_object_add_field"(v_object."id", create_custom_object_field.field);
  update "app_private"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "app_private"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."create_custom_object_field"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "app_private"."create_custom_object_field"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Changes a field's label, type, settings, target, required, unique, indexed
-- or position. A change of type, settings or target re-checks every stored
-- value unless it only widens (text>long_text, email>text, email>long_text, url>text, url>long_text), and is refused when
-- one fails. required needs every live record to hold a value, and unique
-- needs the values to differ.
create or replace function "app_private"."update_custom_object_field"(object uuid, key text, changes jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "app_private"."custom_objects";
  v_field "app_private"."custom_object_fields";
  v_old "app_private"."custom_object_fields";
  v_bad uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "app_private"."custom_objects" x where x."id" = update_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from update_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "app_private"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = update_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_field."archived_at" is not null then
    raise exception '%: the field is archived; restore it first', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if update_custom_object_field.changes is null or jsonb_typeof(update_custom_object_field.changes) <> 'object'
    or exists (
      select 1 from jsonb_object_keys(update_custom_object_field.changes) k
      where k not in ('label', 'type', 'settings', 'target', 'required', 'unique', 'indexed', 'position')
    ) then
    raise exception 'changes takes label, type, settings, target, required, unique, indexed and position; the key never changes' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  v_old := v_field;
  v_field."label" := coalesce(update_custom_object_field.changes ->> 'label', v_field."label");
  v_field."type" := coalesce(update_custom_object_field.changes ->> 'type', v_field."type");
  v_field."settings" := coalesce(update_custom_object_field.changes -> 'settings', v_field."settings");
  v_field."target" := case when update_custom_object_field.changes ? 'target'
    then update_custom_object_field.changes ->> 'target' else v_field."target" end;
  v_field."required" := coalesce((update_custom_object_field.changes ->> 'required')::boolean, v_field."required");
  v_field."is_unique" := coalesce((update_custom_object_field.changes ->> 'unique')::boolean, v_field."is_unique");
  v_field."indexed" := coalesce((update_custom_object_field.changes ->> 'indexed')::boolean, v_field."indexed");
  v_field."position" := coalesce((update_custom_object_field.changes ->> 'position')::integer, v_field."position");
  perform "app_private"."custom_object_check_field"(v_field);
  if v_object."title_field" = v_field."key" and v_field."type" not in ('text', 'email', 'url', 'number', 'date', 'select') then
    raise exception '%: the title field must keep a type a title can show', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if (v_field."type", v_field."settings", v_field."target") is distinct from (v_old."type", v_old."settings", v_old."target")
    and not (
      v_field."settings" = v_old."settings"
      and v_field."target" is not distinct from v_old."target"
      and (v_old."type" || '>' || v_field."type") in ('text>long_text', 'email>text', 'email>long_text', 'url>text', 'url>long_text')
    ) then
    select x."id" into v_bad from "app_private"."custom_object_records" x
    where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and x."data" ? v_field."key"
      and "app_private"."custom_object_value_error"(x."tenant_id", v_field."type", v_field."settings", v_field."target", x."data" -> v_field."key") is not null
    limit 1;
    if v_bad is not null then
      raise exception '%: record % holds a value the changed field would refuse', v_field."key", v_bad using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
    end if;
  end if;
  if v_field."required" and not v_old."required" and exists (
    select 1 from "app_private"."custom_object_records" x where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and not (x."data" ? v_field."key")
  ) then
    raise exception '%: some records hold no value, so the field cannot be required yet', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  update "app_private"."custom_object_fields" x set
    "label" = v_field."label",
    "type" = v_field."type",
    "settings" = v_field."settings",
    "target" = v_field."target",
    "required" = v_field."required",
    "is_unique" = v_field."is_unique",
    "indexed" = v_field."indexed",
    "position" = v_field."position",
    "updated_at" = now()
  where x."id" = v_field."id";
  if (v_field."type", v_field."is_unique", v_field."indexed") is distinct from (v_old."type", v_old."is_unique", v_old."indexed") then
    perform "app_private"."custom_object_refill_field"(v_field."id");
  end if;
  update "app_private"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "app_private"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."update_custom_object_field"(uuid, text, jsonb, timestamptz) from public, anon;
grant execute on function "app_private"."update_custom_object_field"(uuid, text, jsonb, timestamptz) to authenticated, service_role;

-- Archives a field: new writes may not set it, its stored values stay, and it
-- no longer checks, sorts or keeps values unique. The title field cannot go.
create or replace function "app_private"."archive_custom_object_field"(object uuid, key text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "app_private"."custom_objects";
  v_field "app_private"."custom_object_fields";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "app_private"."custom_objects" x where x."id" = archive_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if archive_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from archive_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "app_private"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = archive_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_object."title_field" = v_field."key" then
    raise exception '%: the field is the title field; pick another title field first', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if v_field."archived_at" is null then
    update "app_private"."custom_object_fields" x set "archived_at" = now(), "updated_at" = now() where x."id" = v_field."id";
    perform "app_private"."custom_object_refill_field"(v_field."id");
    update "app_private"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "app_private"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."archive_custom_object_field"(uuid, text, timestamptz) from public, anon;
grant execute on function "app_private"."archive_custom_object_field"(uuid, text, timestamptz) to authenticated, service_role;

-- Restores an archived field with the values records kept. A required field
-- needs a value in every live record, and a unique one distinct values.
create or replace function "app_private"."restore_custom_object_field"(object uuid, key text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "app_private"."custom_objects";
  v_field "app_private"."custom_object_fields";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "app_private"."custom_objects" x where x."id" = restore_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if restore_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from restore_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "app_private"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = restore_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_field."archived_at" is not null then
    if v_field."required" and exists (
      select 1 from "app_private"."custom_object_records" x where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and not (x."data" ? v_field."key")
    ) then
      raise exception '%: records written while the field was archived hold no value for it', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
    end if;
    update "app_private"."custom_object_fields" x set "archived_at" = null, "updated_at" = now() where x."id" = v_field."id";
    perform "app_private"."custom_object_refill_field"(v_field."id");
    update "app_private"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "app_private"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."restore_custom_object_field"(uuid, text, timestamptz) from public, anon;
grant execute on function "app_private"."restore_custom_object_field"(uuid, text, timestamptz) to authenticated, service_role;

-- Adds a record to the object with key object in tenant. The database checks
-- data against the object's fields. Needs custom_objects.write.
create or replace function "app_private"."create_custom_object_record"(tenant uuid, object text, data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "app_private"."custom_objects";
  v_row "app_private"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "app_private"."custom_objects" x
  where x."tenant_id" = create_custom_object_record.tenant and x."key" = create_custom_object_record.object;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'The organization has no custom object with this key' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to add a record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  insert into "app_private"."custom_object_records" ("tenant_id", "object_id", "object_key", "data", "created_by", "updated_by")
  values (v_object."tenant_id", v_object."id", v_object."key", coalesce(create_custom_object_record.data, '{}'::jsonb), auth.uid(), auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key", 'title', v_row."title", 'data', v_row."data", 'createdBy', v_row."created_by", 'updatedBy', v_row."updated_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."create_custom_object_record"(uuid, text, jsonb) from public, anon;
grant execute on function "app_private"."create_custom_object_record"(uuid, text, jsonb) to authenticated, service_role;

-- Changes the fields data names; a null value clears a field, and fields it
-- leaves out keep their values. expected_version is the updatedAt the caller
-- read.
create or replace function "app_private"."update_custom_object_record"(record uuid, data jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."custom_object_records" x where x."id" = update_custom_object_record.record for update;
  if v_row."id" is null or v_row."archived_at" is not null
    or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No record has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_RECORD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to change this record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object_record.expected_version is not null and v_row."updated_at" is distinct from update_custom_object_record.expected_version then
    raise exception 'The record changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if update_custom_object_record.data is null or jsonb_typeof(update_custom_object_record.data) <> 'object' then
    raise exception 'data must be a JSON object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  update "app_private"."custom_object_records" x set
    "data" = x."data" || update_custom_object_record.data,
    "updated_by" = auth.uid(),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key", 'title', v_row."title", 'data', v_row."data", 'createdBy', v_row."created_by", 'updatedBy', v_row."updated_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."update_custom_object_record"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "app_private"."update_custom_object_record"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Deletes a record softly: it leaves lists and frees its unique values. false
-- when there is no such live record.
create or replace function "app_private"."delete_custom_object_record"(record uuid, expected_version timestamptz default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."custom_object_records" x where x."id" = delete_custom_object_record.record for update;
  if v_row."id" is null or v_row."archived_at" is not null
    or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.read'), false)) then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to change this record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if delete_custom_object_record.expected_version is not null and v_row."updated_at" is distinct from delete_custom_object_record.expected_version then
    raise exception 'The record changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  update "app_private"."custom_object_records" x set "archived_at" = now(), "updated_by" = auth.uid()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return true;
end;
$$;
revoke execute on function "app_private"."delete_custom_object_record"(uuid, timestamptz) from public, anon;
grant execute on function "app_private"."delete_custom_object_record"(uuid, timestamptz) to authenticated, service_role;

-- One live record the caller can read, or null.
create or replace function "app_private"."get_custom_object_record"(record uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'objectId', x."object_id", 'objectKey', x."object_key", 'title', x."title", 'data', x."data", 'createdBy', x."created_by", 'updatedBy', x."updated_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at")
  from "app_private"."custom_object_records" x
  where x."id" = get_custom_object_record.record and x."archived_at" is null
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'custom_objects.read'), false))
$$;
revoke execute on function "app_private"."get_custom_object_record"(uuid) from public, anon;
grant execute on function "app_private"."get_custom_object_record"(uuid) to authenticated, service_role;

-- A keyset page of the live records of the object with key object in tenant:
-- { items, hasMore, nextCursor }. filters is a list of { field, op, value }
-- with op one of eq, in, empty, gt, gte, lt, lte: eq and in match through the
-- GIN index on data, empty matches a field without a value, and gt, gte, lt, lte
-- need an indexed field. sort is createdAt (the default, newest first), title or
-- an indexed field, direction asc or desc; records without a value for a sort
-- field come last ascending and first descending. q matches the title. after
-- is the nextCursor of the page before. Needs custom_objects.read.
create or replace function "app_private"."list_custom_object_records"(tenant uuid, object text, filters jsonb default '[]', sort text default null, direction text default null, after text[] default null, page_size integer default 50, q text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_object "app_private"."custom_objects";
  v_field "app_private"."custom_object_fields";
  v_sort "app_private"."custom_object_fields";
  v_filter jsonb;
  v_op text;
  v_ref text;
  v_cast text;
  v_column text;
  v_where text := '';
  v_i integer := 0;
  v_desc boolean;
  v_from text;
  v_value text;
  v_id text;
  v_keyset text := '';
  v_order text;
  v_outer text;
  v_pattern text;
  v_rows jsonb;
  v_more boolean;
  v_last jsonb;
  v_limit integer := least(greatest(coalesce(list_custom_object_records.page_size, 50), 1), 200);
begin
  select * into v_object from "app_private"."custom_objects" x
  where x."tenant_id" = list_custom_object_records.tenant and x."key" = list_custom_object_records.object;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'The organization has no custom object with this key' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if list_custom_object_records.filters is null or jsonb_typeof(list_custom_object_records.filters) <> 'array'
    or jsonb_array_length(list_custom_object_records.filters) > 20 then
    raise exception 'filters is a list of at most 20 { field, op, value }' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
  end if;
  for v_filter in select e from jsonb_array_elements(list_custom_object_records.filters) e loop
    select * into v_field from "app_private"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = v_filter ->> 'field' and x."archived_at" is null;
    if v_field."id" is null then
      raise exception '%: the object has no such field', v_filter ->> 'field' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end if;
    v_op := coalesce(v_filter ->> 'op', 'eq');
    v_ref := format('($3 -> %s -> ''value'')', v_i);
    case v_op
      when 'eq' then
        if coalesce(v_filter -> 'value', 'null'::jsonb) = 'null'::jsonb then
          raise exception '%: eq needs a value; use empty for a field without one', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and r."data" @> jsonb_build_object(%L, %s)', v_field."key",
          case when v_field."type" = 'multi_select' then 'jsonb_build_array(' || v_ref || ')' else v_ref end);
      when 'in' then
        if jsonb_typeof(v_filter -> 'value') is distinct from 'array'
          or jsonb_array_length(v_filter -> 'value') not between 1 and 100 then
          raise exception '%: in needs a list of 1 to 100 values', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and r."data" @> any (array(select jsonb_build_object(%L, %s) from jsonb_array_elements(%s) e))', v_field."key",
          case when v_field."type" = 'multi_select' then 'jsonb_build_array(e.value)' else 'e.value' end, v_ref);
      when 'empty' then
        if jsonb_typeof(coalesce(v_filter -> 'value', 'true'::jsonb)) <> 'boolean' then
          raise exception '%: empty takes true or false', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(case when coalesce((v_filter ->> 'value')::boolean, true)
          then ' and not (r."data" ? %L)' else ' and r."data" ? %L' end, v_field."key");
      when 'gt', 'gte', 'lt', 'lte' then
        if not v_field."indexed" then
          raise exception '%: % needs an indexed field', v_field."key", v_op using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_column := case when v_field."type" in ('number', 'money') then '"value_number"'
          when v_field."type" = 'datetime' then '"value_at"' else '"value_text"' end;
        v_cast := case when v_field."type" in ('number', 'money') then 'numeric'
          when v_field."type" = 'datetime' then 'timestamptz' else 'text' end;
        if jsonb_typeof(v_filter -> 'value') not in ('string', 'number')
          or not pg_input_is_valid(v_filter ->> 'value', v_cast) then
          raise exception '%: % needs a % value', v_field."key", v_op, v_cast using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and exists (select 1 from "app_private"."custom_object_index_values" w where w."record_id" = r."id" and w."field_id" = %L and w.%s %s (%s #>> ''{}'')::%s)',
          v_field."id", v_column,
          case v_op when 'gt' then '>' when 'gte' then '>=' when 'lt' then '<' else '<=' end,
          v_ref, v_cast);
      else
        raise exception '%: op must be one of eq, in, empty, gt, gte, lt, lte', v_op using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end case;
    v_i := v_i + 1;
  end loop;
  if list_custom_object_records.q is not null and btrim(list_custom_object_records.q) <> '' then
    v_pattern := '%' || replace(replace(replace(btrim(list_custom_object_records.q), '\', '\\'), '%', '\%'), '_', '\_') || '%';
    v_where := v_where || ' and r."title" ilike $7';
  end if;
  if list_custom_object_records.direction is not null and list_custom_object_records.direction not in ('asc', 'desc') then
    raise exception 'direction must be asc or desc' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
  end if;
  if list_custom_object_records.sort is null or list_custom_object_records.sort in ('createdAt', 'title') then
    v_desc := coalesce(list_custom_object_records.direction, case when list_custom_object_records.sort = 'title' then 'asc' else 'desc' end) = 'desc';
    v_column := case when list_custom_object_records.sort = 'title' then 'r."title"' else 'r."created_at"' end;
    v_cast := case when list_custom_object_records.sort = 'title' then 'text' else 'timestamptz' end;
    v_from := '"app_private"."custom_object_records" r';
    v_id := 'r."id"';
  else
    select * into v_sort from "app_private"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = list_custom_object_records.sort and x."archived_at" is null;
    if v_sort."id" is null or not v_sort."indexed" then
      raise exception 'sort must be createdAt, title or an indexed field' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end if;
    v_desc := coalesce(list_custom_object_records.direction, 'asc') = 'desc';
    v_column := 's.' || case when v_sort."type" in ('number', 'money') then '"value_number"'
      when v_sort."type" = 'datetime' then '"value_at"' else '"value_text"' end;
    v_cast := case when v_sort."type" in ('number', 'money') then 'numeric'
      when v_sort."type" = 'datetime' then 'timestamptz' else 'text' end;
    v_from := '"app_private"."custom_object_records" r join "app_private"."custom_object_index_values" s on s."record_id" = r."id" and s."field_id" = $6';
    v_id := 's."record_id"';
  end if;
  if list_custom_object_records.after is not null then
    if cardinality(list_custom_object_records.after) <> 3
      or list_custom_object_records.after[1] not in ('v', 'n')
      or not pg_input_is_valid(list_custom_object_records.after[3], 'uuid')
      or (list_custom_object_records.after[1] = 'v' and not pg_input_is_valid(list_custom_object_records.after[2], v_cast)) then
      raise exception 'The cursor is not one a page returned' using errcode = '22023', hint = 'CUSTOM_OBJECT_CURSOR_INVALID';
    end if;
    v_value := format('$4[2]::%s', v_cast);
    if list_custom_object_records.after[1] = 'n' then
      v_keyset := case when v_desc
        then format(' and ((%1$s is null and %2$s < $4[3]::uuid) or %1$s is not null)', v_column, v_id)
        else format(' and (%1$s is null and %2$s > $4[3]::uuid)', v_column, v_id) end;
    else
      v_keyset := case when v_desc
        then format(' and (%1$s < %3$s or (%1$s = %3$s and %2$s < $4[3]::uuid))', v_column, v_id, v_value)
        else format(' and (%1$s > %3$s or (%1$s = %3$s and %2$s > $4[3]::uuid) or %1$s is null)', v_column, v_id, v_value) end;
    end if;
  end if;
  v_order := case when v_desc then format('%s desc nulls first, %s desc', v_column, v_id)
    else format('%s asc nulls last, %s asc', v_column, v_id) end;
  v_outer := case when v_desc then 'p.sv desc nulls first, p.rid desc' else 'p.sv asc nulls last, p.rid asc' end;
  execute format(
    'select coalesce(jsonb_agg(jsonb_build_object(''item'', p.item, ''key'', p.sv::text, ''id'', p.rid) order by %s), ''[]''::jsonb) from (select jsonb_build_object(''id'', r."id", ''organizationId'', r."tenant_id", ''objectId'', r."object_id", ''objectKey'', r."object_key", ''title'', r."title", ''data'', r."data", ''createdBy'', r."created_by", ''updatedBy'', r."updated_by", ''createdAt'', r."created_at", ''updatedAt'', r."updated_at") as item, %s as sv, %s as rid from %s where r."tenant_id" = $1 and r."object_id" = $2 and r."archived_at" is null%s%s order by %s limit $5) p',
    v_outer, v_column, v_id, v_from, v_where, v_keyset, v_order)
  into v_rows
  using list_custom_object_records.tenant, v_object."id", list_custom_object_records.filters, list_custom_object_records.after, v_limit + 1, v_sort."id", v_pattern;
  v_more := jsonb_array_length(v_rows) > v_limit;
  if v_more then
    v_rows := v_rows - v_limit;
  end if;
  v_last := v_rows -> (jsonb_array_length(v_rows) - 1);
  return jsonb_build_object(
    'items', coalesce((select jsonb_agg(e.value -> 'item' order by e.n) from jsonb_array_elements(v_rows) with ordinality e(value, n)), '[]'::jsonb),
    'hasMore', v_more,
    'nextCursor', case when v_more then jsonb_build_array(
      case when v_last ->> 'key' is null then 'n' else 'v' end,
      coalesce(v_last ->> 'key', ''),
      v_last ->> 'id'
    ) end
  );
end;
$$;
revoke execute on function "app_private"."list_custom_object_records"(uuid, text, jsonb, text, text, text[], integer, text) from public, anon;
grant execute on function "app_private"."list_custom_object_records"(uuid, text, jsonb, text, text, text[], integer, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."custom_objects" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."custom_objects" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."custom_objects" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."custom_objects" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."custom_object_fields" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."custom_object_fields" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."custom_object_fields" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."custom_object_fields" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."custom_object_records" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."custom_object_records" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."custom_object_records" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."custom_object_records" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."custom_objects"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."custom_object_fields"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."custom_object_records"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What custom-objects declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_custom_objects"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"custom-objects","level":3,"operations":{"read":"custom_objects.read","write":"custom_objects.write","manage":"custom_objects.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_custom_objects"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_custom_objects"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_211_custom_objects.sql
-- better-supabase module: custom-objects
-- @bsb-block-data custom-objects
-- @bsb-hash sha256:0869695e254e6af815907b524c5c5de96878261ebd3f72d3545d4c1f8a34038c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('custom-objects', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_211_custom_objects.sql
-- better-supabase module: custom-objects
-- @bsb-block custom-objects@1 managed
-- @bsb-hash sha256:7615b4a93041383f2fcea8ed17408f5addfe0737ac1f633ac53c7c207a000863
-- Entity types an organization defines at runtime: object and field definitions as rows, records in one shared table with every value checked in the database against the fields, unique and indexed fields through value tables, keyset lists with filters and sorts on field values, and records that register as one record type for comments, attachments, timeline and search.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Custom objects: entity types an organization defines at runtime, stored as
-- definitions and records in shared tables, with every value checked in the
-- database against the object's fields.

-- The object types an organization defines at runtime: a horse, a wedding, a
-- legal matter. Definitions are rows; no table is created per object.
create table "better_supabase"."custom_objects" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_custom_objects_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "singular_label" text not null constraint bsb_custom_objects_singular_label_check check (length("singular_label") >= 1 and length("singular_label") <= 100),
  "plural_label" text not null constraint bsb_custom_objects_plural_label_check check (length("plural_label") >= 1 and length("plural_label") <= 100),
  "icon" text constraint bsb_custom_objects_icon_check check ("icon" is null or length("icon") <= 100),
  "title_field" text constraint bsb_custom_objects_title_field_check check ("title_field" is null or "title_field" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "version" integer not null default 1 constraint bsb_custom_objects_version_check check ("version" >= 1),
  "archived_at" timestamptz,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key"),
  unique ("tenant_id", "id")
);
create index "custom_objects_created_by_idx" on "better_supabase"."custom_objects" ("created_by") where "created_by" is not null;
alter table "better_supabase"."custom_objects" enable row level security;
revoke all on "better_supabase"."custom_objects" from public, anon, authenticated;
grant select on "better_supabase"."custom_objects" to authenticated;
grant all on "better_supabase"."custom_objects" to service_role;
create policy bsb_custom_objects_read on "better_supabase"."custom_objects"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- The fields of an object, from a closed set of types. settings holds the
-- options of a select, the scale of a number or the currency of money; target
-- names what a relation points at: a record type, or object:<key>.
create table "better_supabase"."custom_object_fields" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "object_id" uuid not null,
  "key" text not null constraint bsb_custom_object_fields_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "label" text not null constraint bsb_custom_object_fields_label_check check (length("label") >= 1 and length("label") <= 200),
  "type" text not null constraint bsb_custom_object_fields_type_check check ("type" in ('text', 'long_text', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'multi_select', 'relation', 'user', 'email', 'url')),
  "settings" jsonb not null default '{}'::jsonb constraint bsb_custom_object_fields_settings_check check (jsonb_typeof("settings") = 'object'),
  "target" text constraint bsb_custom_object_fields_target_check check ("target" is null or length("target") <= 100),
  "required" boolean not null default false,
  "is_unique" boolean not null default false,
  "indexed" boolean not null default false,
  "position" integer not null default 0,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_custom_object_fields_check check (("type" = 'relation') = ("target" is not null)),
  foreign key ("tenant_id", "object_id") references "better_supabase"."custom_objects" ("tenant_id", "id") on delete cascade,
  unique ("object_id", "key")
);
create index "custom_object_fields_object_idx" on "better_supabase"."custom_object_fields" ("tenant_id", "object_id", "position");
alter table "better_supabase"."custom_object_fields" enable row level security;
revoke all on "better_supabase"."custom_object_fields" from public, anon, authenticated;
grant select on "better_supabase"."custom_object_fields" to authenticated;
grant all on "better_supabase"."custom_object_fields" to service_role;
create policy bsb_custom_object_fields_read on "better_supabase"."custom_object_fields"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- The records of every object in one table. data holds the values by field
-- key, checked against the fields on every write; title follows the object's
-- title field. object_key repeats the object's key, which never changes, so a
-- provider can narrow a grant to one object type by a column.
create table "better_supabase"."custom_object_records" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "object_id" uuid not null,
  "object_key" text not null,
  "data" jsonb not null default '{}'::jsonb constraint bsb_custom_object_records_data_check check (jsonb_typeof("data") = 'object' and pg_column_size("data") <= 262144),
  "title" text not null default '',
  "created_by" uuid references auth.users (id) on delete set null,
  "updated_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  "archived_at" timestamptz,
  foreign key ("tenant_id", "object_id") references "better_supabase"."custom_objects" ("tenant_id", "id") on delete cascade,
  unique ("tenant_id", "id")
);
create index "custom_object_records_object_idx" on "better_supabase"."custom_object_records" ("tenant_id", "object_id", "created_at", "id");
create index "custom_object_records_title_idx" on "better_supabase"."custom_object_records" ("tenant_id", "object_id", "title", "id") where "archived_at" is null;
create index "custom_object_records_object_key_idx" on "better_supabase"."custom_object_records" ("tenant_id", "object_key");
create index "custom_object_records_data_idx" on "better_supabase"."custom_object_records" using gin ("data" jsonb_path_ops);
create index "custom_object_records_created_by_idx" on "better_supabase"."custom_object_records" ("created_by") where "created_by" is not null;
create index "custom_object_records_updated_by_idx" on "better_supabase"."custom_object_records" ("updated_by") where "updated_by" is not null;
alter table "better_supabase"."custom_object_records" enable row level security;
revoke all on "better_supabase"."custom_object_records" from public, anon, authenticated;
grant select on "better_supabase"."custom_object_records" to authenticated;
grant all on "better_supabase"."custom_object_records" to service_role;
create policy bsb_custom_object_records_read on "better_supabase"."custom_object_records"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- One row per live record and unique field: the normalized value. Its primary
-- key refuses a second record with the same value, with no index per object.
create table "better_supabase"."custom_object_unique_values" (
  "tenant_id" uuid not null,
  "field_id" uuid not null references "better_supabase"."custom_object_fields" ("id") on delete cascade,
  "value" text not null,
  "record_id" uuid not null references "better_supabase"."custom_object_records" ("id") on delete cascade,
  primary key ("tenant_id", "field_id", "value")
);
create index "custom_object_unique_values_field_idx" on "better_supabase"."custom_object_unique_values" ("field_id");
create index "custom_object_unique_values_record_idx" on "better_supabase"."custom_object_unique_values" ("record_id");
alter table "better_supabase"."custom_object_unique_values" enable row level security;
revoke all on "better_supabase"."custom_object_unique_values" from public, anon, authenticated;
grant all on "better_supabase"."custom_object_unique_values" to service_role;

-- One row per live record and indexed field, empty values included, so a list
-- sorts and range-filters by a field through a btree on (field, value).
create table "better_supabase"."custom_object_index_values" (
  "tenant_id" uuid not null,
  "field_id" uuid not null references "better_supabase"."custom_object_fields" ("id") on delete cascade,
  "record_id" uuid not null references "better_supabase"."custom_object_records" ("id") on delete cascade,
  "value_text" text,
  "value_number" numeric,
  "value_at" timestamptz,
  primary key ("record_id", "field_id")
);
create index "custom_object_index_values_text_idx" on "better_supabase"."custom_object_index_values" ("field_id", "value_text", "record_id");
create index "custom_object_index_values_number_idx" on "better_supabase"."custom_object_index_values" ("field_id", "value_number", "record_id");
create index "custom_object_index_values_time_idx" on "better_supabase"."custom_object_index_values" ("field_id", "value_at", "record_id");
alter table "better_supabase"."custom_object_index_values" enable row level security;
revoke all on "better_supabase"."custom_object_index_values" from public, anon, authenticated;
grant all on "better_supabase"."custom_object_index_values" to service_role;

-- Why one value does not fit a field of type, settings and target, or null
-- when it fits. Relations and users are looked up in the tenant.
create or replace function "better_supabase"."custom_object_value_error"(tenant uuid, type text, settings jsonb, target text, value jsonb)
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
      v_text := custom_object_value_error.value #>> '{}';
      if custom_object_value_error.type = 'long_text' then
        if length(v_text) > 100000 then
          return 'must be at most 100000 characters';
        end if;
      elsif length(v_text) > 1000 then
        return 'must be at most 1000 characters';
      end if;
      if custom_object_value_error.type = 'email' and not (custom_object_value_error.value #>> '{}' ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$') then
        return 'must be an email address';
      end if;
      if custom_object_value_error.type = 'url' and not (custom_object_value_error.value #>> '{}' ~* '^https?://\S+$') then
        return 'must be an http or https URL';
      end if;
    when 'number' then
      if jsonb_typeof(custom_object_value_error.value) <> 'number' then
        return 'must be a number';
      end if;
      if custom_object_value_error.settings ? 'scale'
        and scale((custom_object_value_error.value #>> '{}')::numeric) > (custom_object_value_error.settings ->> 'scale')::integer then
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
        or custom_object_value_error.value #>> '{}' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'date') then
        return 'must be a date as YYYY-MM-DD';
      end if;
    when 'datetime' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or custom_object_value_error.value #>> '{}' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2}(\.[0-9]{1,6})?)?(Z|[+-][0-9]{2}:[0-9]{2})$'
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'timestamptz') then
        return 'must be an ISO 8601 date and time with an offset';
      end if;
    when 'boolean' then
      if jsonb_typeof(custom_object_value_error.value) <> 'boolean' then
        return 'must be true or false';
      end if;
    when 'select' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or not exists (select 1 from jsonb_array_elements(v_options) x where x ->> 'value' = custom_object_value_error.value #>> '{}') then
        return 'must be one of the options';
      end if;
    when 'multi_select' then
      if jsonb_typeof(custom_object_value_error.value) <> 'array' then
        return 'must be a list of options';
      end if;
      if jsonb_array_length(custom_object_value_error.value) > 200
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
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'uuid')
        or not exists (
          select 1 from "better_supabase"."memberships" mm
          where mm."organization_id" = custom_object_value_error.tenant
            and mm."user_id" = (custom_object_value_error.value #>> '{}')::uuid and mm."disabled_at" is null
        ) then
        return 'must be a member of the organization';
      end if;
    when 'relation' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or not "better_supabase"."custom_object_relation_exists"(custom_object_value_error.tenant, custom_object_value_error.target, custom_object_value_error.value #>> '{}') then
        return format('must be the id of a %s in the organization', custom_object_value_error.target);
      end if;
    else
      return format('has the unknown type %s', custom_object_value_error.type);
  end case;
  return null;
end;
$$;
revoke execute on function "better_supabase"."custom_object_value_error"(uuid, text, jsonb, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_value_error"(uuid, text, jsonb, text, jsonb) to service_role;

-- Whether value is the id of a live record of target in tenant: a record type
-- of config.recordTypes, or object:<key> for a custom object's record.
create or replace function "better_supabase"."custom_object_relation_exists"(tenant uuid, target text, value text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if custom_object_relation_exists.target like 'object:%' then
    return pg_input_is_valid(custom_object_relation_exists.value, 'uuid') and exists (
      select 1 from "better_supabase"."custom_object_records" x
      where x."id" = custom_object_relation_exists.value::uuid
        and x."tenant_id" = custom_object_relation_exists.tenant
        and x."object_key" = substr(custom_object_relation_exists.target, 8)
        and x."archived_at" is null
    );
  end if;
  case custom_object_relation_exists.target
    when '' then return false;
    else
      return false;
  end case;
end;
$$;
revoke execute on function "better_supabase"."custom_object_relation_exists"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_relation_exists"(uuid, text, text) to service_role;

-- The text a unique field compares: case and surrounding space folded for
-- text, the number without trailing zeros, the instant in UTC. Long text is
-- hashed so the key fits a btree entry.
create or replace function "better_supabase"."custom_object_unique_key"(type text, value jsonb)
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
revoke execute on function "better_supabase"."custom_object_unique_key"(text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_unique_key"(text, jsonb) to service_role;

-- Checks data for a record of object: an object, only active fields (a value
-- an archived field kept from previous may stay), every required field set,
-- every value fitting its field. Unchanged values are not checked again.
-- Returns data without its null values.
create or replace function "better_supabase"."custom_object_check_data"(object uuid, tenant uuid, data jsonb, previous jsonb default null)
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
    raise exception 'data must be a JSON object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) into v_data
  from jsonb_each(custom_object_check_data.data) e
  where e.value <> 'null'::jsonb;
  for v_key in select k from jsonb_object_keys(v_data) k loop
    if not exists (
      select 1 from "better_supabase"."custom_object_fields" x
      where x."object_id" = custom_object_check_data.object and x."key" = v_key and x."archived_at" is null
    ) and (custom_object_check_data.previous -> v_key) is distinct from (v_data -> v_key) then
      raise exception '%: the object has no such field', v_key using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
    end if;
  end loop;
  for v_field in
    select x."key" as key, x."type" as type, x."settings" as settings, x."target" as target, x."required" as required
    from "better_supabase"."custom_object_fields" x
    where x."object_id" = custom_object_check_data.object and x."archived_at" is null
  loop
    v_value := v_data -> v_field.key;
    if v_value is null then
      if v_field.required then
        raise exception '%: a value is required', v_field.key using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
      end if;
      continue;
    end if;
    if (custom_object_check_data.previous -> v_field.key) = v_value then
      continue;
    end if;
    v_error := "better_supabase"."custom_object_value_error"(custom_object_check_data.tenant, v_field.type, v_field.settings, v_field.target, v_value);
    if v_error is not null then
      raise exception '%: %', v_field.key, v_error using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
    end if;
  end loop;
  return v_data;
end;
$$;
revoke execute on function "better_supabase"."custom_object_check_data"(uuid, uuid, jsonb, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_check_data"(uuid, uuid, jsonb, jsonb) to service_role;

-- Before a record is written: its object is live and in the record's tenant,
-- its data fits the fields, and object_key and title follow the object.
create or replace function "better_supabase"."custom_object_record_check"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  select * into v_object from "better_supabase"."custom_objects" x
  where x."id" = new."object_id" and x."tenant_id" = new."tenant_id";
  if v_object."id" is null then
    raise exception 'The custom object does not exist in this organization' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if tg_op = 'UPDATE' and new."object_id" <> old."object_id" then
    raise exception 'A record stays with its object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  if tg_op = 'INSERT' or new."data" is distinct from old."data" then
    if v_object."archived_at" is not null then
      raise exception 'The custom object is archived; restore it to change its records' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
    end if;
    new."data" := "better_supabase"."custom_object_check_data"(new."object_id", new."tenant_id", new."data", case when tg_op = 'UPDATE' then old."data" end);
  end if;
  new."object_key" := v_object."key";
  new."title" := coalesce(
    nullif(left(new."data" ->> v_object."title_field", 500), ''),
    v_object."singular_label" || ' ' || left(new."id"::text, 8)
  );
  return new;
end;
$$;
revoke execute on function "better_supabase"."custom_object_record_check"() from public, anon, authenticated;
create trigger "bsb_custom_object_record_check" before insert or update on "better_supabase"."custom_object_records"
  for each row execute function "better_supabase"."custom_object_record_check"();

-- Rewrites the unique and index rows of one field for every live record of
-- its object. A repeated value of a unique field refuses the change.
create or replace function "better_supabase"."custom_object_refill_field"(field uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_field "better_supabase"."custom_object_fields";
begin
  select * into v_field from "better_supabase"."custom_object_fields" x where x."id" = custom_object_refill_field.field;
  delete from "better_supabase"."custom_object_unique_values" x where x."field_id" = v_field."id";
  delete from "better_supabase"."custom_object_index_values" x where x."field_id" = v_field."id";
  if v_field."archived_at" is not null then
    return;
  end if;
  if v_field."is_unique" then
    begin
      insert into "better_supabase"."custom_object_unique_values" ("tenant_id", "field_id", "value", "record_id")
      select x."tenant_id", v_field."id", "better_supabase"."custom_object_unique_key"(v_field."type", x."data" -> v_field."key"), x."id"
      from "better_supabase"."custom_object_records" x
      where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id"
        and x."archived_at" is null and x."data" ? v_field."key";
    exception when unique_violation then
      raise exception '%: two records hold the same value, so the field cannot be unique', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_VALUE_TAKEN';
    end;
  end if;
  if v_field."indexed" then
    insert into "better_supabase"."custom_object_index_values" ("tenant_id", "field_id", "record_id", "value_text", "value_number", "value_at")
    select x."tenant_id", v_field."id", x."id", i.value_text, i.value_number, i.value_at
    from "better_supabase"."custom_object_records" x
    cross join lateral "better_supabase"."custom_object_index_value"(v_field."type", x."data" -> v_field."key") i
    where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id"
      and x."archived_at" is null;
  end if;
end;
$$;
revoke execute on function "better_supabase"."custom_object_refill_field"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_refill_field"(uuid) to service_role;

-- The columns of an index row for one value of type: a number or a money
-- amount, an instant, or text (dates sort as YYYY-MM-DD).
create or replace function "better_supabase"."custom_object_index_value"(type text, value jsonb, out value_text text, out value_number numeric, out value_at timestamptz)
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
revoke execute on function "better_supabase"."custom_object_index_value"(text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_index_value"(text, jsonb) to service_role;

-- After a record is written: its unique and index rows follow its data, and a
-- deleted record holds none, so its unique values are free again.
create or replace function "better_supabase"."custom_object_record_sync"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_field record;
  v_value jsonb;
begin
  if tg_op = 'UPDATE' and new."data" = old."data"
    and new."archived_at" is not distinct from old."archived_at" then
    return null;
  end if;
  delete from "better_supabase"."custom_object_unique_values" x where x."record_id" = new."id";
  delete from "better_supabase"."custom_object_index_values" x where x."record_id" = new."id";
  if new."archived_at" is not null then
    return null;
  end if;
  for v_field in
    select x."id" as id, x."key" as key, x."type" as type, x."is_unique" as is_unique, x."indexed" as indexed
    from "better_supabase"."custom_object_fields" x
    where x."object_id" = new."object_id" and x."archived_at" is null
      and (x."is_unique" or x."indexed")
  loop
    v_value := new."data" -> v_field.key;
    if v_field.is_unique and v_value is not null then
      begin
        insert into "better_supabase"."custom_object_unique_values" ("tenant_id", "field_id", "value", "record_id")
        values (new."tenant_id", v_field.id, "better_supabase"."custom_object_unique_key"(v_field.type, v_value), new."id");
      exception when unique_violation then
        raise exception '%: another record holds this value', v_field.key using errcode = 'PT409', hint = 'CUSTOM_OBJECT_VALUE_TAKEN';
      end;
    end if;
    if v_field.indexed then
      insert into "better_supabase"."custom_object_index_values" ("tenant_id", "field_id", "record_id", "value_text", "value_number", "value_at")
      select new."tenant_id", v_field.id, new."id", i.value_text, i.value_number, i.value_at
      from "better_supabase"."custom_object_index_value"(v_field.type, v_value) i;
    end if;
  end loop;
  return null;
end;
$$;
revoke execute on function "better_supabase"."custom_object_record_sync"() from public, anon, authenticated;
create trigger "bsb_custom_object_record_sync" after insert or update on "better_supabase"."custom_object_records"
  for each row execute function "better_supabase"."custom_object_record_sync"();

-- Checks a field definition before it is stored: its key, label and type, the
-- settings its type takes, the target of a relation, and that unique and
-- indexed suit the type.
create or replace function "better_supabase"."custom_object_check_field"(field "better_supabase"."custom_object_fields")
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
  if field."key" is null or field."key" !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'A field key is lower case letters, digits and underscores, starting with a letter' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."label" is null or length(field."label") not between 1 and 200 then
    raise exception '%: a field needs a label of 1 to 200 characters', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" is null or field."type" not in ('text', 'long_text', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'multi_select', 'relation', 'user', 'email', 'url') then
    raise exception '%: the type must be one of text, long_text, number, money, date, datetime, boolean, select, multi_select, relation, user, email, url', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."settings" is null or jsonb_typeof(field."settings") <> 'object' then
    raise exception '%: settings must be an object', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  v_allowed := case field."type"
    when 'select' then array['options']
    when 'multi_select' then array['options']
    when 'number' then array['scale']
    when 'money' then array['currency']
    else array[]::text[]
  end;
  if exists (select 1 from jsonb_object_keys(field."settings") k where k <> all (v_allowed)) then
    raise exception '%: a % field takes only these settings: %', field."key", field."type", array_to_string(v_allowed, ', ') using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" in ('select', 'multi_select') then
    v_options := field."settings" -> 'options';
    if v_options is null or jsonb_typeof(v_options) <> 'array'
      or jsonb_array_length(v_options) not between 1 and 200
      or exists (
        select 1 from jsonb_array_elements(v_options) e
        where jsonb_typeof(e) <> 'object' or jsonb_typeof(e -> 'value') is distinct from 'string'
          or length(e ->> 'value') not between 1 and 100
          or (e ? 'label' and jsonb_typeof(e -> 'label') <> 'string')
      )
      or (select count(distinct e ->> 'value') from jsonb_array_elements(v_options) e) <> jsonb_array_length(v_options) then
      raise exception '%: options is a list of 1 to 200 distinct { value, label }', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
  end if;
  if field."settings" ? 'scale' and (
    jsonb_typeof(field."settings" -> 'scale') <> 'number'
    or (field."settings" ->> 'scale') !~ '^[0-9]+$'
    or (field."settings" ->> 'scale')::integer > 10
  ) then
    raise exception '%: scale is a whole number of decimals from 0 to 10', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."settings" ? 'currency' and coalesce(field."settings" ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception '%: currency is an ISO 4217 code', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" = 'relation' then
    if field."target" is null then
      raise exception '%: a relation needs a target: a record type, or object:<key>', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
    if field."target" like 'object:%' then
      if not exists (
        select 1 from "better_supabase"."custom_objects" x
        where x."tenant_id" = field."tenant_id" and x."key" = substr(field."target", 8)
      ) then
        raise exception '%: the target names no custom object of this organization', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
      end if;
    elsif field."target" <> all (array[]::text[]) then
      raise exception '%: the target is not a record type with a tenant', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
  elsif field."target" is not null then
    raise exception '%: only a relation has a target', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."is_unique" and field."type" not in ('text', 'email', 'url', 'number', 'date', 'datetime') then
    raise exception '%: a % field cannot be unique', field."key", field."type" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."indexed" and field."type" not in ('text', 'email', 'url', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'relation', 'user') then
    raise exception '%: a % field cannot be indexed', field."key", field."type" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
end;
$$;
revoke execute on function "better_supabase"."custom_object_check_field"("better_supabase"."custom_object_fields") from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_check_field"("better_supabase"."custom_object_fields") to service_role;

-- Adds one field from its JSON spec { key, label, type, settings, target,
-- required, unique, indexed, position } to a live object, within the cap. A
-- required field needs an object without live records.
create or replace function "better_supabase"."custom_object_add_field"(object uuid, spec jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
begin
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = custom_object_add_field.object;
  if custom_object_add_field.spec is null or jsonb_typeof(custom_object_add_field.spec) <> 'object' then
    raise exception 'A field is an object { key, label, type, ... }' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if exists (
    select 1 from jsonb_object_keys(custom_object_add_field.spec) k
    where k not in ('key', 'label', 'type', 'settings', 'target', 'required', 'unique', 'indexed', 'position')
  ) then
    raise exception 'A field takes key, label, type, settings, target, required, unique, indexed and position' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if (select count(*) from "better_supabase"."custom_object_fields" x where x."object_id" = v_object."id") >= 200 then
    raise exception 'A custom object has at most 200 fields, archived ones included' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
  end if;
  v_field."id" := gen_random_uuid();
  v_field."tenant_id" := v_object."tenant_id";
  v_field."object_id" := v_object."id";
  v_field."key" := custom_object_add_field.spec ->> 'key';
  v_field."label" := custom_object_add_field.spec ->> 'label';
  v_field."type" := custom_object_add_field.spec ->> 'type';
  v_field."settings" := coalesce(custom_object_add_field.spec -> 'settings', '{}'::jsonb);
  v_field."target" := custom_object_add_field.spec ->> 'target';
  v_field."required" := coalesce((custom_object_add_field.spec ->> 'required')::boolean, false);
  v_field."is_unique" := coalesce((custom_object_add_field.spec ->> 'unique')::boolean, false);
  v_field."indexed" := coalesce((custom_object_add_field.spec ->> 'indexed')::boolean, false);
  v_field."position" := coalesce((custom_object_add_field.spec ->> 'position')::integer,
    (select coalesce(max(x."position") + 1, 0) from "better_supabase"."custom_object_fields" x where x."object_id" = v_object."id"));
  v_field."created_at" := now();
  v_field."updated_at" := now();
  perform "better_supabase"."custom_object_check_field"(v_field);
  if exists (select 1 from "better_supabase"."custom_object_fields" x where x."object_id" = v_object."id" and x."key" = v_field."key") then
    raise exception '%: the object has a field with this key, maybe archived', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_KEY_TAKEN';
  end if;
  if v_field."required" and exists (select 1 from "better_supabase"."custom_object_records" x where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null) then
    raise exception '%: a new field on an object with records cannot be required; add it, fill it in, then require it', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  insert into "better_supabase"."custom_object_fields" values (v_field.*);
  if v_field."indexed" then
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
  end if;
end;
$$;
revoke execute on function "better_supabase"."custom_object_add_field"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_add_field"(uuid, jsonb) to service_role;

-- Defines an object in tenant with its first fields. key never changes; it
-- names the object in URLs, relations and code. Needs custom_objects.manage.
create or replace function "better_supabase"."create_custom_object"(tenant uuid, key text, singular_label text, plural_label text, icon text default null, title_field text default null, fields jsonb default '[]')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_spec jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_custom_object.tenant, 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to define a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if create_custom_object.key is null or create_custom_object.key !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'An object key is lower case letters, digits and underscores, starting with a letter' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  if coalesce(length(create_custom_object.singular_label), 0) not between 1 and 100
    or coalesce(length(create_custom_object.plural_label), 0) not between 1 and 100 then
    raise exception 'An object needs singular and plural labels of 1 to 100 characters' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  if create_custom_object.fields is null or jsonb_typeof(create_custom_object.fields) <> 'array' then
    raise exception 'fields must be a list' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('custom_objects:' || create_custom_object.tenant::text, 0));
  if (select count(*) from "better_supabase"."custom_objects" x where x."tenant_id" = create_custom_object.tenant and x."archived_at" is null) >= 50 then
    raise exception 'An organization has at most 50 live custom objects' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
  end if;
  if exists (select 1 from "better_supabase"."custom_objects" x where x."tenant_id" = create_custom_object.tenant and x."key" = create_custom_object.key) then
    raise exception 'The organization has a custom object with this key, maybe archived' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_KEY_TAKEN';
  end if;
  insert into "better_supabase"."custom_objects" ("tenant_id", "key", "singular_label", "plural_label", "icon", "created_by")
  values (create_custom_object.tenant, create_custom_object.key, create_custom_object.singular_label, create_custom_object.plural_label, create_custom_object.icon, auth.uid())
  returning * into v_object;
  for v_spec in select e from jsonb_array_elements(create_custom_object.fields) e loop
    perform "better_supabase"."custom_object_add_field"(v_object."id", v_spec);
  end loop;
  if create_custom_object.title_field is not null then
    if not exists (
      select 1 from "better_supabase"."custom_object_fields" x
      where x."object_id" = v_object."id" and x."key" = create_custom_object.title_field
        and x."type" in ('text', 'email', 'url', 'number', 'date', 'select')
    ) then
      raise exception 'title_field must name a field of type text, email, url, number, date, select' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
    end if;
    update "better_supabase"."custom_objects" x set "title_field" = create_custom_object.title_field
    where x."id" = v_object."id"
    returning * into v_object;
  end if;
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_custom_object"(uuid, text, text, text, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_custom_object"(uuid, text, text, text, text, text, jsonb) to authenticated, service_role;

-- Changes an object's singularLabel, pluralLabel, icon or titleField (null
-- clears it). The key never changes. Titles of the records follow.
create or replace function "better_supabase"."update_custom_object"(object uuid, changes jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_title text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = update_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object.expected_version is not null and v_object."updated_at" is distinct from update_custom_object.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  if update_custom_object.changes is null or jsonb_typeof(update_custom_object.changes) <> 'object'
    or exists (
      select 1 from jsonb_object_keys(update_custom_object.changes) k
      where k not in ('singularLabel', 'pluralLabel', 'icon', 'titleField')
    ) then
    raise exception 'changes takes singularLabel, pluralLabel, icon and titleField; the key never changes' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  v_title := case when update_custom_object.changes ? 'titleField'
    then update_custom_object.changes ->> 'titleField' else v_object."title_field" end;
  if v_title is not null and not exists (
    select 1 from "better_supabase"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = v_title and x."archived_at" is null
      and x."type" in ('text', 'email', 'url', 'number', 'date', 'select')
  ) then
    raise exception 'titleField must name a live field of type text, email, url, number, date, select' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  update "better_supabase"."custom_objects" x set
    "singular_label" = coalesce(update_custom_object.changes ->> 'singularLabel', x."singular_label"),
    "plural_label" = coalesce(update_custom_object.changes ->> 'pluralLabel', x."plural_label"),
    "icon" = case when update_custom_object.changes ? 'icon' then update_custom_object.changes ->> 'icon' else x."icon" end,
    "title_field" = v_title,
    "version" = x."version" + 1,
    "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  -- The before trigger recomputes each title; the data stays as it is.
  update "better_supabase"."custom_object_records" x set "updated_at" = x."updated_at"
  where x."tenant_id" = v_object."tenant_id" and x."object_id" = v_object."id";
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."update_custom_object"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."update_custom_object"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Archives an object: its definition and records stay, new records and
-- changes are refused, and it leaves the cap. restore_custom_object undoes it.
create or replace function "better_supabase"."archive_custom_object"(object uuid, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = archive_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if archive_custom_object.expected_version is not null and v_object."updated_at" is distinct from archive_custom_object.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is null then
    update "better_supabase"."custom_objects" x set "archived_at" = now(), "updated_at" = now()
    where x."id" = v_object."id"
    returning * into v_object;
    null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."archive_custom_object"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."archive_custom_object"(uuid, timestamptz) to authenticated, service_role;

create or replace function "better_supabase"."restore_custom_object"(object uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = restore_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if null::timestamptz is not null and v_object."updated_at" is distinct from null::timestamptz then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    if (select count(*) from "better_supabase"."custom_objects" x where x."tenant_id" = v_object."tenant_id" and x."archived_at" is null) >= 50 then
      raise exception 'An organization has at most 50 live custom objects' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
    end if;
    update "better_supabase"."custom_objects" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_object."id"
    returning * into v_object;
    null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."restore_custom_object"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_custom_object"(uuid) to authenticated, service_role;

-- One object by key, with every field (archived ones carry archivedAt), or
-- null when the caller cannot read it.
create or replace function "better_supabase"."get_custom_object"(tenant uuid, key text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'singularLabel', x."singular_label", 'pluralLabel', x."plural_label", 'icon', x."icon", 'titleField', x."title_field", 'version', x."version", 'archivedAt', x."archived_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = x."id"), '[]'::jsonb))
  from "better_supabase"."custom_objects" x
  where x."tenant_id" = get_custom_object.tenant and x."key" = get_custom_object.key
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'custom_objects.read'), false))
$$;
revoke execute on function "better_supabase"."get_custom_object"(uuid, text) from public, anon;
grant execute on function "better_supabase"."get_custom_object"(uuid, text) to authenticated, service_role;

-- The objects of tenant the caller can read, by plural label. The cap keeps
-- the list short, so it has no pages.
create or replace function "better_supabase"."list_custom_objects"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'singularLabel', x."singular_label", 'pluralLabel', x."plural_label", 'icon', x."icon", 'titleField', x."title_field", 'version', x."version", 'archivedAt', x."archived_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = x."id"), '[]'::jsonb)) order by lower(x."plural_label"), x."key"), '[]'::jsonb)
  from "better_supabase"."custom_objects" x
  where x."tenant_id" = list_custom_objects.tenant
    and (list_custom_objects.include_archived or x."archived_at" is null)
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'custom_objects.read'), false))
$$;
revoke execute on function "better_supabase"."list_custom_objects"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_custom_objects"(uuid, boolean) to authenticated, service_role;

-- Adds a field to an object. expected_version is the object's updatedAt.
create or replace function "better_supabase"."create_custom_object_field"(object uuid, field jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = create_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if create_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from create_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  perform "better_supabase"."custom_object_add_field"(v_object."id", create_custom_object_field.field);
  update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_custom_object_field"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."create_custom_object_field"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Changes a field's label, type, settings, target, required, unique, indexed
-- or position. A change of type, settings or target re-checks every stored
-- value unless it only widens (text>long_text, email>text, email>long_text, url>text, url>long_text), and is refused when
-- one fails. required needs every live record to hold a value, and unique
-- needs the values to differ.
create or replace function "better_supabase"."update_custom_object_field"(object uuid, key text, changes jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
  v_old "better_supabase"."custom_object_fields";
  v_bad uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = update_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from update_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "better_supabase"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = update_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_field."archived_at" is not null then
    raise exception '%: the field is archived; restore it first', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if update_custom_object_field.changes is null or jsonb_typeof(update_custom_object_field.changes) <> 'object'
    or exists (
      select 1 from jsonb_object_keys(update_custom_object_field.changes) k
      where k not in ('label', 'type', 'settings', 'target', 'required', 'unique', 'indexed', 'position')
    ) then
    raise exception 'changes takes label, type, settings, target, required, unique, indexed and position; the key never changes' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  v_old := v_field;
  v_field."label" := coalesce(update_custom_object_field.changes ->> 'label', v_field."label");
  v_field."type" := coalesce(update_custom_object_field.changes ->> 'type', v_field."type");
  v_field."settings" := coalesce(update_custom_object_field.changes -> 'settings', v_field."settings");
  v_field."target" := case when update_custom_object_field.changes ? 'target'
    then update_custom_object_field.changes ->> 'target' else v_field."target" end;
  v_field."required" := coalesce((update_custom_object_field.changes ->> 'required')::boolean, v_field."required");
  v_field."is_unique" := coalesce((update_custom_object_field.changes ->> 'unique')::boolean, v_field."is_unique");
  v_field."indexed" := coalesce((update_custom_object_field.changes ->> 'indexed')::boolean, v_field."indexed");
  v_field."position" := coalesce((update_custom_object_field.changes ->> 'position')::integer, v_field."position");
  perform "better_supabase"."custom_object_check_field"(v_field);
  if v_object."title_field" = v_field."key" and v_field."type" not in ('text', 'email', 'url', 'number', 'date', 'select') then
    raise exception '%: the title field must keep a type a title can show', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if (v_field."type", v_field."settings", v_field."target") is distinct from (v_old."type", v_old."settings", v_old."target")
    and not (
      v_field."settings" = v_old."settings"
      and v_field."target" is not distinct from v_old."target"
      and (v_old."type" || '>' || v_field."type") in ('text>long_text', 'email>text', 'email>long_text', 'url>text', 'url>long_text')
    ) then
    select x."id" into v_bad from "better_supabase"."custom_object_records" x
    where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and x."data" ? v_field."key"
      and "better_supabase"."custom_object_value_error"(x."tenant_id", v_field."type", v_field."settings", v_field."target", x."data" -> v_field."key") is not null
    limit 1;
    if v_bad is not null then
      raise exception '%: record % holds a value the changed field would refuse', v_field."key", v_bad using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
    end if;
  end if;
  if v_field."required" and not v_old."required" and exists (
    select 1 from "better_supabase"."custom_object_records" x where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and not (x."data" ? v_field."key")
  ) then
    raise exception '%: some records hold no value, so the field cannot be required yet', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  update "better_supabase"."custom_object_fields" x set
    "label" = v_field."label",
    "type" = v_field."type",
    "settings" = v_field."settings",
    "target" = v_field."target",
    "required" = v_field."required",
    "is_unique" = v_field."is_unique",
    "indexed" = v_field."indexed",
    "position" = v_field."position",
    "updated_at" = now()
  where x."id" = v_field."id";
  if (v_field."type", v_field."is_unique", v_field."indexed") is distinct from (v_old."type", v_old."is_unique", v_old."indexed") then
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
  end if;
  update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."update_custom_object_field"(uuid, text, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."update_custom_object_field"(uuid, text, jsonb, timestamptz) to authenticated, service_role;

-- Archives a field: new writes may not set it, its stored values stay, and it
-- no longer checks, sorts or keeps values unique. The title field cannot go.
create or replace function "better_supabase"."archive_custom_object_field"(object uuid, key text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = archive_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if archive_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from archive_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "better_supabase"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = archive_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_object."title_field" = v_field."key" then
    raise exception '%: the field is the title field; pick another title field first', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if v_field."archived_at" is null then
    update "better_supabase"."custom_object_fields" x set "archived_at" = now(), "updated_at" = now() where x."id" = v_field."id";
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
    update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."archive_custom_object_field"(uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."archive_custom_object_field"(uuid, text, timestamptz) to authenticated, service_role;

-- Restores an archived field with the values records kept. A required field
-- needs a value in every live record, and a unique one distinct values.
create or replace function "better_supabase"."restore_custom_object_field"(object uuid, key text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = restore_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if restore_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from restore_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "better_supabase"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = restore_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_field."archived_at" is not null then
    if v_field."required" and exists (
      select 1 from "better_supabase"."custom_object_records" x where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and not (x."data" ? v_field."key")
    ) then
      raise exception '%: records written while the field was archived hold no value for it', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
    end if;
    update "better_supabase"."custom_object_fields" x set "archived_at" = null, "updated_at" = now() where x."id" = v_field."id";
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
    update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."restore_custom_object_field"(uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."restore_custom_object_field"(uuid, text, timestamptz) to authenticated, service_role;

-- Adds a record to the object with key object in tenant. The database checks
-- data against the object's fields. Needs custom_objects.write.
create or replace function "better_supabase"."create_custom_object_record"(tenant uuid, object text, data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_row "better_supabase"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x
  where x."tenant_id" = create_custom_object_record.tenant and x."key" = create_custom_object_record.object;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'The organization has no custom object with this key' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to add a record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  insert into "better_supabase"."custom_object_records" ("tenant_id", "object_id", "object_key", "data", "created_by", "updated_by")
  values (v_object."tenant_id", v_object."id", v_object."key", coalesce(create_custom_object_record.data, '{}'::jsonb), auth.uid(), auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key", 'title', v_row."title", 'data', v_row."data", 'createdBy', v_row."created_by", 'updatedBy', v_row."updated_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_custom_object_record"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_custom_object_record"(uuid, text, jsonb) to authenticated, service_role;

-- Changes the fields data names; a null value clears a field, and fields it
-- leaves out keep their values. expected_version is the updatedAt the caller
-- read.
create or replace function "better_supabase"."update_custom_object_record"(record uuid, data jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."custom_object_records" x where x."id" = update_custom_object_record.record for update;
  if v_row."id" is null or v_row."archived_at" is not null
    or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No record has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_RECORD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to change this record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object_record.expected_version is not null and v_row."updated_at" is distinct from update_custom_object_record.expected_version then
    raise exception 'The record changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if update_custom_object_record.data is null or jsonb_typeof(update_custom_object_record.data) <> 'object' then
    raise exception 'data must be a JSON object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  update "better_supabase"."custom_object_records" x set
    "data" = x."data" || update_custom_object_record.data,
    "updated_by" = auth.uid(),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key", 'title', v_row."title", 'data', v_row."data", 'createdBy', v_row."created_by", 'updatedBy', v_row."updated_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_custom_object_record"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."update_custom_object_record"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Deletes a record softly: it leaves lists and frees its unique values. false
-- when there is no such live record.
create or replace function "better_supabase"."delete_custom_object_record"(record uuid, expected_version timestamptz default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."custom_object_records" x where x."id" = delete_custom_object_record.record for update;
  if v_row."id" is null or v_row."archived_at" is not null
    or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.read'), false)) then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to change this record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if delete_custom_object_record.expected_version is not null and v_row."updated_at" is distinct from delete_custom_object_record.expected_version then
    raise exception 'The record changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  update "better_supabase"."custom_object_records" x set "archived_at" = now(), "updated_by" = auth.uid()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_custom_object_record"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."delete_custom_object_record"(uuid, timestamptz) to authenticated, service_role;

-- One live record the caller can read, or null.
create or replace function "better_supabase"."get_custom_object_record"(record uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'objectId', x."object_id", 'objectKey', x."object_key", 'title', x."title", 'data', x."data", 'createdBy', x."created_by", 'updatedBy', x."updated_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at")
  from "better_supabase"."custom_object_records" x
  where x."id" = get_custom_object_record.record and x."archived_at" is null
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'custom_objects.read'), false))
$$;
revoke execute on function "better_supabase"."get_custom_object_record"(uuid) from public, anon;
grant execute on function "better_supabase"."get_custom_object_record"(uuid) to authenticated, service_role;

-- A keyset page of the live records of the object with key object in tenant:
-- { items, hasMore, nextCursor }. filters is a list of { field, op, value }
-- with op one of eq, in, empty, gt, gte, lt, lte: eq and in match through the
-- GIN index on data, empty matches a field without a value, and gt, gte, lt, lte
-- need an indexed field. sort is createdAt (the default, newest first), title or
-- an indexed field, direction asc or desc; records without a value for a sort
-- field come last ascending and first descending. q matches the title. after
-- is the nextCursor of the page before. Needs custom_objects.read.
create or replace function "better_supabase"."list_custom_object_records"(tenant uuid, object text, filters jsonb default '[]', sort text default null, direction text default null, after text[] default null, page_size integer default 50, q text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
  v_sort "better_supabase"."custom_object_fields";
  v_filter jsonb;
  v_op text;
  v_ref text;
  v_cast text;
  v_column text;
  v_where text := '';
  v_i integer := 0;
  v_desc boolean;
  v_from text;
  v_value text;
  v_id text;
  v_keyset text := '';
  v_order text;
  v_outer text;
  v_pattern text;
  v_rows jsonb;
  v_more boolean;
  v_last jsonb;
  v_limit integer := least(greatest(coalesce(list_custom_object_records.page_size, 50), 1), 200);
begin
  select * into v_object from "better_supabase"."custom_objects" x
  where x."tenant_id" = list_custom_object_records.tenant and x."key" = list_custom_object_records.object;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'The organization has no custom object with this key' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if list_custom_object_records.filters is null or jsonb_typeof(list_custom_object_records.filters) <> 'array'
    or jsonb_array_length(list_custom_object_records.filters) > 20 then
    raise exception 'filters is a list of at most 20 { field, op, value }' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
  end if;
  for v_filter in select e from jsonb_array_elements(list_custom_object_records.filters) e loop
    select * into v_field from "better_supabase"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = v_filter ->> 'field' and x."archived_at" is null;
    if v_field."id" is null then
      raise exception '%: the object has no such field', v_filter ->> 'field' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end if;
    v_op := coalesce(v_filter ->> 'op', 'eq');
    v_ref := format('($3 -> %s -> ''value'')', v_i);
    case v_op
      when 'eq' then
        if coalesce(v_filter -> 'value', 'null'::jsonb) = 'null'::jsonb then
          raise exception '%: eq needs a value; use empty for a field without one', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and r."data" @> jsonb_build_object(%L, %s)', v_field."key",
          case when v_field."type" = 'multi_select' then 'jsonb_build_array(' || v_ref || ')' else v_ref end);
      when 'in' then
        if jsonb_typeof(v_filter -> 'value') is distinct from 'array'
          or jsonb_array_length(v_filter -> 'value') not between 1 and 100 then
          raise exception '%: in needs a list of 1 to 100 values', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and r."data" @> any (array(select jsonb_build_object(%L, %s) from jsonb_array_elements(%s) e))', v_field."key",
          case when v_field."type" = 'multi_select' then 'jsonb_build_array(e.value)' else 'e.value' end, v_ref);
      when 'empty' then
        if jsonb_typeof(coalesce(v_filter -> 'value', 'true'::jsonb)) <> 'boolean' then
          raise exception '%: empty takes true or false', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(case when coalesce((v_filter ->> 'value')::boolean, true)
          then ' and not (r."data" ? %L)' else ' and r."data" ? %L' end, v_field."key");
      when 'gt', 'gte', 'lt', 'lte' then
        if not v_field."indexed" then
          raise exception '%: % needs an indexed field', v_field."key", v_op using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_column := case when v_field."type" in ('number', 'money') then '"value_number"'
          when v_field."type" = 'datetime' then '"value_at"' else '"value_text"' end;
        v_cast := case when v_field."type" in ('number', 'money') then 'numeric'
          when v_field."type" = 'datetime' then 'timestamptz' else 'text' end;
        if jsonb_typeof(v_filter -> 'value') not in ('string', 'number')
          or not pg_input_is_valid(v_filter ->> 'value', v_cast) then
          raise exception '%: % needs a % value', v_field."key", v_op, v_cast using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and exists (select 1 from "better_supabase"."custom_object_index_values" w where w."record_id" = r."id" and w."field_id" = %L and w.%s %s (%s #>> ''{}'')::%s)',
          v_field."id", v_column,
          case v_op when 'gt' then '>' when 'gte' then '>=' when 'lt' then '<' else '<=' end,
          v_ref, v_cast);
      else
        raise exception '%: op must be one of eq, in, empty, gt, gte, lt, lte', v_op using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end case;
    v_i := v_i + 1;
  end loop;
  if list_custom_object_records.q is not null and btrim(list_custom_object_records.q) <> '' then
    v_pattern := '%' || replace(replace(replace(btrim(list_custom_object_records.q), '\', '\\'), '%', '\%'), '_', '\_') || '%';
    v_where := v_where || ' and r."title" ilike $7';
  end if;
  if list_custom_object_records.direction is not null and list_custom_object_records.direction not in ('asc', 'desc') then
    raise exception 'direction must be asc or desc' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
  end if;
  if list_custom_object_records.sort is null or list_custom_object_records.sort in ('createdAt', 'title') then
    v_desc := coalesce(list_custom_object_records.direction, case when list_custom_object_records.sort = 'title' then 'asc' else 'desc' end) = 'desc';
    v_column := case when list_custom_object_records.sort = 'title' then 'r."title"' else 'r."created_at"' end;
    v_cast := case when list_custom_object_records.sort = 'title' then 'text' else 'timestamptz' end;
    v_from := '"better_supabase"."custom_object_records" r';
    v_id := 'r."id"';
  else
    select * into v_sort from "better_supabase"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = list_custom_object_records.sort and x."archived_at" is null;
    if v_sort."id" is null or not v_sort."indexed" then
      raise exception 'sort must be createdAt, title or an indexed field' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end if;
    v_desc := coalesce(list_custom_object_records.direction, 'asc') = 'desc';
    v_column := 's.' || case when v_sort."type" in ('number', 'money') then '"value_number"'
      when v_sort."type" = 'datetime' then '"value_at"' else '"value_text"' end;
    v_cast := case when v_sort."type" in ('number', 'money') then 'numeric'
      when v_sort."type" = 'datetime' then 'timestamptz' else 'text' end;
    v_from := '"better_supabase"."custom_object_records" r join "better_supabase"."custom_object_index_values" s on s."record_id" = r."id" and s."field_id" = $6';
    v_id := 's."record_id"';
  end if;
  if list_custom_object_records.after is not null then
    if cardinality(list_custom_object_records.after) <> 3
      or list_custom_object_records.after[1] not in ('v', 'n')
      or not pg_input_is_valid(list_custom_object_records.after[3], 'uuid')
      or (list_custom_object_records.after[1] = 'v' and not pg_input_is_valid(list_custom_object_records.after[2], v_cast)) then
      raise exception 'The cursor is not one a page returned' using errcode = '22023', hint = 'CUSTOM_OBJECT_CURSOR_INVALID';
    end if;
    v_value := format('$4[2]::%s', v_cast);
    if list_custom_object_records.after[1] = 'n' then
      v_keyset := case when v_desc
        then format(' and ((%1$s is null and %2$s < $4[3]::uuid) or %1$s is not null)', v_column, v_id)
        else format(' and (%1$s is null and %2$s > $4[3]::uuid)', v_column, v_id) end;
    else
      v_keyset := case when v_desc
        then format(' and (%1$s < %3$s or (%1$s = %3$s and %2$s < $4[3]::uuid))', v_column, v_id, v_value)
        else format(' and (%1$s > %3$s or (%1$s = %3$s and %2$s > $4[3]::uuid) or %1$s is null)', v_column, v_id, v_value) end;
    end if;
  end if;
  v_order := case when v_desc then format('%s desc nulls first, %s desc', v_column, v_id)
    else format('%s asc nulls last, %s asc', v_column, v_id) end;
  v_outer := case when v_desc then 'p.sv desc nulls first, p.rid desc' else 'p.sv asc nulls last, p.rid asc' end;
  execute format(
    'select coalesce(jsonb_agg(jsonb_build_object(''item'', p.item, ''key'', p.sv::text, ''id'', p.rid) order by %s), ''[]''::jsonb) from (select jsonb_build_object(''id'', r."id", ''organizationId'', r."tenant_id", ''objectId'', r."object_id", ''objectKey'', r."object_key", ''title'', r."title", ''data'', r."data", ''createdBy'', r."created_by", ''updatedBy'', r."updated_by", ''createdAt'', r."created_at", ''updatedAt'', r."updated_at") as item, %s as sv, %s as rid from %s where r."tenant_id" = $1 and r."object_id" = $2 and r."archived_at" is null%s%s order by %s limit $5) p',
    v_outer, v_column, v_id, v_from, v_where, v_keyset, v_order)
  into v_rows
  using list_custom_object_records.tenant, v_object."id", list_custom_object_records.filters, list_custom_object_records.after, v_limit + 1, v_sort."id", v_pattern;
  v_more := jsonb_array_length(v_rows) > v_limit;
  if v_more then
    v_rows := v_rows - v_limit;
  end if;
  v_last := v_rows -> (jsonb_array_length(v_rows) - 1);
  return jsonb_build_object(
    'items', coalesce((select jsonb_agg(e.value -> 'item' order by e.n) from jsonb_array_elements(v_rows) with ordinality e(value, n)), '[]'::jsonb),
    'hasMore', v_more,
    'nextCursor', case when v_more then jsonb_build_array(
      case when v_last ->> 'key' is null then 'n' else 'v' end,
      coalesce(v_last ->> 'key', ''),
      v_last ->> 'id'
    ) end
  );
end;
$$;
revoke execute on function "better_supabase"."list_custom_object_records"(uuid, text, jsonb, text, text, text[], integer, text) from public, anon;
grant execute on function "better_supabase"."list_custom_object_records"(uuid, text, jsonb, text, text, text[], integer, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."custom_objects" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."custom_objects" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."custom_objects" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."custom_objects" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."custom_object_fields" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."custom_object_fields" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."custom_object_fields" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."custom_object_fields" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."custom_object_records" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."custom_object_records" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."custom_object_records" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."custom_object_records" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."custom_objects"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."custom_object_fields"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."custom_object_records"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What custom-objects declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_custom_objects"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"custom-objects","level":3,"operations":{"read":"custom_objects.read","write":"custom_objects.write","manage":"custom_objects.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_custom_objects"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_custom_objects"() to service_role;

-- blocks.custom-objects.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

-- Helpers for the module's policies and triggers have no entry point.


create or replace function "api"."create_custom_object"(tenant uuid, key text, singular_label text, plural_label text, icon text default null, title_field text default null, fields jsonb default '[]')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_custom_object"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."create_custom_object"(uuid, text, text, text, text, text, jsonb) from public, anon;
grant execute on function "api"."create_custom_object"(uuid, text, text, text, text, text, jsonb) to authenticated, service_role;

create or replace function "api"."update_custom_object"(object uuid, changes jsonb, expected_version timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."update_custom_object"($1, $2, $3) $$;
revoke execute on function "api"."update_custom_object"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "api"."update_custom_object"(uuid, jsonb, timestamptz) to authenticated, service_role;

create or replace function "api"."archive_custom_object"(object uuid, expected_version timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."archive_custom_object"($1, $2) $$;
revoke execute on function "api"."archive_custom_object"(uuid, timestamptz) from public, anon;
grant execute on function "api"."archive_custom_object"(uuid, timestamptz) to authenticated, service_role;

create or replace function "api"."restore_custom_object"(object uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."restore_custom_object"($1) $$;
revoke execute on function "api"."restore_custom_object"(uuid) from public, anon;
grant execute on function "api"."restore_custom_object"(uuid) to authenticated, service_role;

create or replace function "api"."get_custom_object"(tenant uuid, key text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_custom_object"($1, $2) $$;
revoke execute on function "api"."get_custom_object"(uuid, text) from public, anon;
grant execute on function "api"."get_custom_object"(uuid, text) to authenticated, service_role;

create or replace function "api"."list_custom_objects"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_custom_objects"($1, $2) $$;
revoke execute on function "api"."list_custom_objects"(uuid, boolean) from public, anon;
grant execute on function "api"."list_custom_objects"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."create_custom_object_field"(object uuid, field jsonb, expected_version timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_custom_object_field"($1, $2, $3) $$;
revoke execute on function "api"."create_custom_object_field"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "api"."create_custom_object_field"(uuid, jsonb, timestamptz) to authenticated, service_role;

create or replace function "api"."update_custom_object_field"(object uuid, key text, changes jsonb, expected_version timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."update_custom_object_field"($1, $2, $3, $4) $$;
revoke execute on function "api"."update_custom_object_field"(uuid, text, jsonb, timestamptz) from public, anon;
grant execute on function "api"."update_custom_object_field"(uuid, text, jsonb, timestamptz) to authenticated, service_role;

create or replace function "api"."archive_custom_object_field"(object uuid, key text, expected_version timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."archive_custom_object_field"($1, $2, $3) $$;
revoke execute on function "api"."archive_custom_object_field"(uuid, text, timestamptz) from public, anon;
grant execute on function "api"."archive_custom_object_field"(uuid, text, timestamptz) to authenticated, service_role;

create or replace function "api"."restore_custom_object_field"(object uuid, key text, expected_version timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."restore_custom_object_field"($1, $2, $3) $$;
revoke execute on function "api"."restore_custom_object_field"(uuid, text, timestamptz) from public, anon;
grant execute on function "api"."restore_custom_object_field"(uuid, text, timestamptz) to authenticated, service_role;

create or replace function "api"."create_custom_object_record"(tenant uuid, object text, data jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_custom_object_record"($1, $2, $3) $$;
revoke execute on function "api"."create_custom_object_record"(uuid, text, jsonb) from public, anon;
grant execute on function "api"."create_custom_object_record"(uuid, text, jsonb) to authenticated, service_role;

create or replace function "api"."update_custom_object_record"(record uuid, data jsonb, expected_version timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."update_custom_object_record"($1, $2, $3) $$;
revoke execute on function "api"."update_custom_object_record"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "api"."update_custom_object_record"(uuid, jsonb, timestamptz) to authenticated, service_role;

create or replace function "api"."delete_custom_object_record"(record uuid, expected_version timestamptz default null)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_custom_object_record"($1, $2) $$;
revoke execute on function "api"."delete_custom_object_record"(uuid, timestamptz) from public, anon;
grant execute on function "api"."delete_custom_object_record"(uuid, timestamptz) to authenticated, service_role;

create or replace function "api"."get_custom_object_record"(record uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_custom_object_record"($1) $$;
revoke execute on function "api"."get_custom_object_record"(uuid) from public, anon;
grant execute on function "api"."get_custom_object_record"(uuid) to authenticated, service_role;

create or replace function "api"."list_custom_object_records"(tenant uuid, object text, filters jsonb default '[]', sort text default null, direction text default null, after text[] default null, page_size integer default 50, q text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_custom_object_records"($1, $2, $3, $4, $5, $6, $7, $8) $$;
revoke execute on function "api"."list_custom_object_records"(uuid, text, jsonb, text, text, text[], integer, text) from public, anon;
grant execute on function "api"."list_custom_object_records"(uuid, text, jsonb, text, text, text[], integer, text) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_211_custom_objects.sql
-- better-supabase module: custom-objects
-- @bsb-block-data custom-objects
-- @bsb-hash sha256:0869695e254e6af815907b524c5c5de96878261ebd3f72d3545d4c1f8a34038c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('custom-objects', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_211_custom_objects.sql
-- better-supabase module: custom-objects
-- @bsb-block custom-objects@1 managed
-- @bsb-hash sha256:c5357fc1096b985676731ce42c0c68ccd31882edfcec0d80d80fe8d0ed16abe0
-- Entity types an organization defines at runtime: object and field definitions as rows, records in one shared table with every value checked in the database against the fields, unique and indexed fields through value tables, keyset lists with filters and sorts on field values, and records that register as one record type for comments, attachments, timeline and search.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Custom objects: entity types an organization defines at runtime, stored as
-- definitions and records in shared tables, with every value checked in the
-- database against the object's fields.

-- The object types an organization defines at runtime: a horse, a wedding, a
-- legal matter. Definitions are rows; no table is created per object.
-- better_supabase.custom_objects is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."custom_objects" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."custom_objects" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."custom_objects" add column if not exists "key" text constraint bsb_custom_objects_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,62}$');
alter table "better_supabase"."custom_objects" add column if not exists "singular_label" text constraint bsb_custom_objects_singular_label_check check (length("singular_label") >= 1 and length("singular_label") <= 100);
alter table "better_supabase"."custom_objects" add column if not exists "plural_label" text constraint bsb_custom_objects_plural_label_check check (length("plural_label") >= 1 and length("plural_label") <= 100);
alter table "better_supabase"."custom_objects" add column if not exists "icon" text constraint bsb_custom_objects_icon_check check ("icon" is null or length("icon") <= 100);
alter table "better_supabase"."custom_objects" add column if not exists "title_field" text constraint bsb_custom_objects_title_field_check check ("title_field" is null or "title_field" ~ '^[a-z][a-z0-9_]{0,62}$');
alter table "better_supabase"."custom_objects" add column if not exists "version" integer not null default 1 constraint bsb_custom_objects_version_check check ("version" >= 1);
alter table "better_supabase"."custom_objects" add column if not exists "archived_at" timestamptz;
alter table "better_supabase"."custom_objects" add column if not exists "created_by" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."custom_objects" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."custom_objects" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "custom_objects_id_idx" on "better_supabase"."custom_objects" ("id");
create index if not exists "custom_objects_created_by_idx" on "better_supabase"."custom_objects" ("created_by") where "created_by" is not null;
alter table "better_supabase"."custom_objects" enable row level security;
grant select on "better_supabase"."custom_objects" to authenticated;
grant all on "better_supabase"."custom_objects" to service_role;
create policy bsb_custom_objects_select on "better_supabase"."custom_objects"
  for select to authenticated
  using ("tenant_id" in (select better_supabase.tenant_ids_with('custom_objects.read')));

-- The fields of an object, from a closed set of types. settings holds the
-- options of a select, the scale of a number or the currency of money; target
-- names what a relation points at: a record type, or object:<key>.
-- better_supabase.custom_object_fields is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."custom_object_fields" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."custom_object_fields" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."custom_object_fields" add column if not exists "object_id" uuid;
alter table "better_supabase"."custom_object_fields" add column if not exists "key" text constraint bsb_custom_object_fields_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,62}$');
alter table "better_supabase"."custom_object_fields" add column if not exists "label" text constraint bsb_custom_object_fields_label_check check (length("label") >= 1 and length("label") <= 200);
alter table "better_supabase"."custom_object_fields" add column if not exists "type" text constraint bsb_custom_object_fields_type_check check ("type" in ('text', 'long_text', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'multi_select', 'relation', 'user', 'email', 'url'));
alter table "better_supabase"."custom_object_fields" add column if not exists "settings" jsonb not null default '{}'::jsonb constraint bsb_custom_object_fields_settings_check check (jsonb_typeof("settings") = 'object');
alter table "better_supabase"."custom_object_fields" add column if not exists "target" text constraint bsb_custom_object_fields_target_check check ("target" is null or length("target") <= 100);
alter table "better_supabase"."custom_object_fields" add column if not exists "required" boolean not null default false;
alter table "better_supabase"."custom_object_fields" add column if not exists "is_unique" boolean not null default false;
alter table "better_supabase"."custom_object_fields" add column if not exists "indexed" boolean not null default false;
alter table "better_supabase"."custom_object_fields" add column if not exists "position" integer not null default 0;
alter table "better_supabase"."custom_object_fields" add column if not exists "archived_at" timestamptz;
alter table "better_supabase"."custom_object_fields" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."custom_object_fields" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "custom_object_fields_id_idx" on "better_supabase"."custom_object_fields" ("id");
create index if not exists "custom_object_fields_object_idx" on "better_supabase"."custom_object_fields" ("tenant_id", "object_id", "position");
alter table "better_supabase"."custom_object_fields" enable row level security;
grant select on "better_supabase"."custom_object_fields" to authenticated;
grant all on "better_supabase"."custom_object_fields" to service_role;
create policy bsb_custom_object_fields_select on "better_supabase"."custom_object_fields"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- The records of every object in one table. data holds the values by field
-- key, checked against the fields on every write; title follows the object's
-- title field. object_key repeats the object's key, which never changes, so a
-- provider can narrow a grant to one object type by a column.
-- better_supabase.custom_object_records is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."custom_object_records" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."custom_object_records" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."custom_object_records" add column if not exists "object_id" uuid;
alter table "better_supabase"."custom_object_records" add column if not exists "object_key" text;
alter table "better_supabase"."custom_object_records" add column if not exists "data" jsonb not null default '{}'::jsonb constraint bsb_custom_object_records_data_check check (jsonb_typeof("data") = 'object' and pg_column_size("data") <= 262144);
alter table "better_supabase"."custom_object_records" add column if not exists "title" text not null default '';
alter table "better_supabase"."custom_object_records" add column if not exists "created_by" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."custom_object_records" add column if not exists "updated_by" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."custom_object_records" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."custom_object_records" add column if not exists "updated_at" timestamptz not null default now();
alter table "better_supabase"."custom_object_records" add column if not exists "archived_at" timestamptz;
create index if not exists "custom_object_records_id_idx" on "better_supabase"."custom_object_records" ("id");
create index if not exists "custom_object_records_object_idx" on "better_supabase"."custom_object_records" ("tenant_id", "object_id", "created_at", "id");
create index if not exists "custom_object_records_title_idx" on "better_supabase"."custom_object_records" ("tenant_id", "object_id", "title", "id") where "archived_at" is null;
create index if not exists "custom_object_records_object_key_idx" on "better_supabase"."custom_object_records" ("tenant_id", "object_key");
create index if not exists "custom_object_records_data_idx" on "better_supabase"."custom_object_records" using gin ("data" jsonb_path_ops);
create index if not exists "custom_object_records_created_by_idx" on "better_supabase"."custom_object_records" ("created_by") where "created_by" is not null;
create index if not exists "custom_object_records_updated_by_idx" on "better_supabase"."custom_object_records" ("updated_by") where "updated_by" is not null;
alter table "better_supabase"."custom_object_records" enable row level security;
grant select on "better_supabase"."custom_object_records" to authenticated;
grant all on "better_supabase"."custom_object_records" to service_role;
create policy bsb_custom_object_records_select on "better_supabase"."custom_object_records"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- One row per live record and unique field: the normalized value. Its primary
-- key refuses a second record with the same value, with no index per object.
-- better_supabase.custom_object_unique_values is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."custom_object_unique_values" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."custom_object_unique_values" add column if not exists "field_id" uuid references "better_supabase"."custom_object_fields" ("id") on delete cascade;
alter table "better_supabase"."custom_object_unique_values" add column if not exists "value" text;
alter table "better_supabase"."custom_object_unique_values" add column if not exists "record_id" uuid references "better_supabase"."custom_object_records" ("id") on delete cascade;
create index if not exists "custom_object_unique_values_field_idx" on "better_supabase"."custom_object_unique_values" ("field_id");
create index if not exists "custom_object_unique_values_record_idx" on "better_supabase"."custom_object_unique_values" ("record_id");
alter table "better_supabase"."custom_object_unique_values" enable row level security;
grant all on "better_supabase"."custom_object_unique_values" to service_role;

-- One row per live record and indexed field, empty values included, so a list
-- sorts and range-filters by a field through a btree on (field, value).
-- better_supabase.custom_object_index_values is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."custom_object_index_values" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."custom_object_index_values" add column if not exists "field_id" uuid references "better_supabase"."custom_object_fields" ("id") on delete cascade;
alter table "better_supabase"."custom_object_index_values" add column if not exists "record_id" uuid references "better_supabase"."custom_object_records" ("id") on delete cascade;
alter table "better_supabase"."custom_object_index_values" add column if not exists "value_text" text;
alter table "better_supabase"."custom_object_index_values" add column if not exists "value_number" numeric;
alter table "better_supabase"."custom_object_index_values" add column if not exists "value_at" timestamptz;
create index if not exists "custom_object_index_values_record_id_idx" on "better_supabase"."custom_object_index_values" ("record_id");
create index if not exists "custom_object_index_values_text_idx" on "better_supabase"."custom_object_index_values" ("field_id", "value_text", "record_id");
create index if not exists "custom_object_index_values_number_idx" on "better_supabase"."custom_object_index_values" ("field_id", "value_number", "record_id");
create index if not exists "custom_object_index_values_time_idx" on "better_supabase"."custom_object_index_values" ("field_id", "value_at", "record_id");
alter table "better_supabase"."custom_object_index_values" enable row level security;
grant all on "better_supabase"."custom_object_index_values" to service_role;

-- Why one value does not fit a field of type, settings and target, or null
-- when it fits. Relations and users are looked up in the tenant.
create or replace function "better_supabase"."custom_object_value_error"(tenant uuid, type text, settings jsonb, target text, value jsonb)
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
      v_text := custom_object_value_error.value #>> '{}';
      if custom_object_value_error.type = 'long_text' then
        if length(v_text) > 100000 then
          return 'must be at most 100000 characters';
        end if;
      elsif length(v_text) > 1000 then
        return 'must be at most 1000 characters';
      end if;
      if custom_object_value_error.type = 'email' and not (custom_object_value_error.value #>> '{}' ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$') then
        return 'must be an email address';
      end if;
      if custom_object_value_error.type = 'url' and not (custom_object_value_error.value #>> '{}' ~* '^https?://\S+$') then
        return 'must be an http or https URL';
      end if;
    when 'number' then
      if jsonb_typeof(custom_object_value_error.value) <> 'number' then
        return 'must be a number';
      end if;
      if custom_object_value_error.settings ? 'scale'
        and scale((custom_object_value_error.value #>> '{}')::numeric) > (custom_object_value_error.settings ->> 'scale')::integer then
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
        or custom_object_value_error.value #>> '{}' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'date') then
        return 'must be a date as YYYY-MM-DD';
      end if;
    when 'datetime' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or custom_object_value_error.value #>> '{}' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2}(\.[0-9]{1,6})?)?(Z|[+-][0-9]{2}:[0-9]{2})$'
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'timestamptz') then
        return 'must be an ISO 8601 date and time with an offset';
      end if;
    when 'boolean' then
      if jsonb_typeof(custom_object_value_error.value) <> 'boolean' then
        return 'must be true or false';
      end if;
    when 'select' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or not exists (select 1 from jsonb_array_elements(v_options) x where x ->> 'value' = custom_object_value_error.value #>> '{}') then
        return 'must be one of the options';
      end if;
    when 'multi_select' then
      if jsonb_typeof(custom_object_value_error.value) <> 'array' then
        return 'must be a list of options';
      end if;
      if jsonb_array_length(custom_object_value_error.value) > 200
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
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'uuid')
        or not exists (
          select 1 from "better_supabase"."memberships" mm
          where mm."organization_id" = custom_object_value_error.tenant
            and mm."user_id" = (custom_object_value_error.value #>> '{}')::uuid and mm."disabled_at" is null
        ) then
        return 'must be a member of the organization';
      end if;
    when 'relation' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or not "better_supabase"."custom_object_relation_exists"(custom_object_value_error.tenant, custom_object_value_error.target, custom_object_value_error.value #>> '{}') then
        return format('must be the id of a %s in the organization', custom_object_value_error.target);
      end if;
    else
      return format('has the unknown type %s', custom_object_value_error.type);
  end case;
  return null;
end;
$$;
revoke execute on function "better_supabase"."custom_object_value_error"(uuid, text, jsonb, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_value_error"(uuid, text, jsonb, text, jsonb) to service_role;

-- Whether value is the id of a live record of target in tenant: a record type
-- of config.recordTypes, or object:<key> for a custom object's record.
create or replace function "better_supabase"."custom_object_relation_exists"(tenant uuid, target text, value text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if custom_object_relation_exists.target like 'object:%' then
    return pg_input_is_valid(custom_object_relation_exists.value, 'uuid') and exists (
      select 1 from "better_supabase"."custom_object_records" x
      where x."id" = custom_object_relation_exists.value::uuid
        and x."tenant_id" = custom_object_relation_exists.tenant
        and x."object_key" = substr(custom_object_relation_exists.target, 8)
        and x."archived_at" is null
    );
  end if;
  case custom_object_relation_exists.target
    when '' then return false;
    else
      return false;
  end case;
end;
$$;
revoke execute on function "better_supabase"."custom_object_relation_exists"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_relation_exists"(uuid, text, text) to service_role;

-- The text a unique field compares: case and surrounding space folded for
-- text, the number without trailing zeros, the instant in UTC. Long text is
-- hashed so the key fits a btree entry.
create or replace function "better_supabase"."custom_object_unique_key"(type text, value jsonb)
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
revoke execute on function "better_supabase"."custom_object_unique_key"(text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_unique_key"(text, jsonb) to service_role;

-- Checks data for a record of object: an object, only active fields (a value
-- an archived field kept from previous may stay), every required field set,
-- every value fitting its field. Unchanged values are not checked again.
-- Returns data without its null values.
create or replace function "better_supabase"."custom_object_check_data"(object uuid, tenant uuid, data jsonb, previous jsonb default null)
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
    raise exception 'data must be a JSON object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) into v_data
  from jsonb_each(custom_object_check_data.data) e
  where e.value <> 'null'::jsonb;
  for v_key in select k from jsonb_object_keys(v_data) k loop
    if not exists (
      select 1 from "better_supabase"."custom_object_fields" x
      where x."object_id" = custom_object_check_data.object and x."key" = v_key and x."archived_at" is null
    ) and (custom_object_check_data.previous -> v_key) is distinct from (v_data -> v_key) then
      raise exception '%: the object has no such field', v_key using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
    end if;
  end loop;
  for v_field in
    select x."key" as key, x."type" as type, x."settings" as settings, x."target" as target, x."required" as required
    from "better_supabase"."custom_object_fields" x
    where x."object_id" = custom_object_check_data.object and x."archived_at" is null
  loop
    v_value := v_data -> v_field.key;
    if v_value is null then
      if v_field.required then
        raise exception '%: a value is required', v_field.key using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
      end if;
      continue;
    end if;
    if (custom_object_check_data.previous -> v_field.key) = v_value then
      continue;
    end if;
    v_error := "better_supabase"."custom_object_value_error"(custom_object_check_data.tenant, v_field.type, v_field.settings, v_field.target, v_value);
    if v_error is not null then
      raise exception '%: %', v_field.key, v_error using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
    end if;
  end loop;
  return v_data;
end;
$$;
revoke execute on function "better_supabase"."custom_object_check_data"(uuid, uuid, jsonb, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_check_data"(uuid, uuid, jsonb, jsonb) to service_role;

-- Before a record is written: its object is live and in the record's tenant,
-- its data fits the fields, and object_key and title follow the object.
create or replace function "better_supabase"."custom_object_record_check"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  select * into v_object from "better_supabase"."custom_objects" x
  where x."id" = new."object_id" and x."tenant_id" = new."tenant_id";
  if v_object."id" is null then
    raise exception 'The custom object does not exist in this organization' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if tg_op = 'UPDATE' and new."object_id" <> old."object_id" then
    raise exception 'A record stays with its object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  if tg_op = 'INSERT' or new."data" is distinct from old."data" then
    if v_object."archived_at" is not null then
      raise exception 'The custom object is archived; restore it to change its records' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
    end if;
    new."data" := "better_supabase"."custom_object_check_data"(new."object_id", new."tenant_id", new."data", case when tg_op = 'UPDATE' then old."data" end);
  end if;
  new."object_key" := v_object."key";
  new."title" := coalesce(
    nullif(left(new."data" ->> v_object."title_field", 500), ''),
    v_object."singular_label" || ' ' || left(new."id"::text, 8)
  );
  return new;
end;
$$;
revoke execute on function "better_supabase"."custom_object_record_check"() from public, anon, authenticated;
create trigger "bsb_custom_object_record_check" before insert or update on "better_supabase"."custom_object_records"
  for each row execute function "better_supabase"."custom_object_record_check"();

-- Rewrites the unique and index rows of one field for every live record of
-- its object. A repeated value of a unique field refuses the change.
create or replace function "better_supabase"."custom_object_refill_field"(field uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_field "better_supabase"."custom_object_fields";
begin
  select * into v_field from "better_supabase"."custom_object_fields" x where x."id" = custom_object_refill_field.field;
  delete from "better_supabase"."custom_object_unique_values" x where x."field_id" = v_field."id";
  delete from "better_supabase"."custom_object_index_values" x where x."field_id" = v_field."id";
  if v_field."archived_at" is not null then
    return;
  end if;
  if v_field."is_unique" then
    begin
      insert into "better_supabase"."custom_object_unique_values" ("tenant_id", "field_id", "value", "record_id")
      select x."tenant_id", v_field."id", "better_supabase"."custom_object_unique_key"(v_field."type", x."data" -> v_field."key"), x."id"
      from "better_supabase"."custom_object_records" x
      where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id"
        and x."archived_at" is null and x."data" ? v_field."key";
    exception when unique_violation then
      raise exception '%: two records hold the same value, so the field cannot be unique', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_VALUE_TAKEN';
    end;
  end if;
  if v_field."indexed" then
    insert into "better_supabase"."custom_object_index_values" ("tenant_id", "field_id", "record_id", "value_text", "value_number", "value_at")
    select x."tenant_id", v_field."id", x."id", i.value_text, i.value_number, i.value_at
    from "better_supabase"."custom_object_records" x
    cross join lateral "better_supabase"."custom_object_index_value"(v_field."type", x."data" -> v_field."key") i
    where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id"
      and x."archived_at" is null;
  end if;
end;
$$;
revoke execute on function "better_supabase"."custom_object_refill_field"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_refill_field"(uuid) to service_role;

-- The columns of an index row for one value of type: a number or a money
-- amount, an instant, or text (dates sort as YYYY-MM-DD).
create or replace function "better_supabase"."custom_object_index_value"(type text, value jsonb, out value_text text, out value_number numeric, out value_at timestamptz)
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
revoke execute on function "better_supabase"."custom_object_index_value"(text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_index_value"(text, jsonb) to service_role;

-- After a record is written: its unique and index rows follow its data, and a
-- deleted record holds none, so its unique values are free again.
create or replace function "better_supabase"."custom_object_record_sync"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_field record;
  v_value jsonb;
begin
  if tg_op = 'UPDATE' and new."data" = old."data"
    and new."archived_at" is not distinct from old."archived_at" then
    return null;
  end if;
  delete from "better_supabase"."custom_object_unique_values" x where x."record_id" = new."id";
  delete from "better_supabase"."custom_object_index_values" x where x."record_id" = new."id";
  if new."archived_at" is not null then
    return null;
  end if;
  for v_field in
    select x."id" as id, x."key" as key, x."type" as type, x."is_unique" as is_unique, x."indexed" as indexed
    from "better_supabase"."custom_object_fields" x
    where x."object_id" = new."object_id" and x."archived_at" is null
      and (x."is_unique" or x."indexed")
  loop
    v_value := new."data" -> v_field.key;
    if v_field.is_unique and v_value is not null then
      begin
        insert into "better_supabase"."custom_object_unique_values" ("tenant_id", "field_id", "value", "record_id")
        values (new."tenant_id", v_field.id, "better_supabase"."custom_object_unique_key"(v_field.type, v_value), new."id");
      exception when unique_violation then
        raise exception '%: another record holds this value', v_field.key using errcode = 'PT409', hint = 'CUSTOM_OBJECT_VALUE_TAKEN';
      end;
    end if;
    if v_field.indexed then
      insert into "better_supabase"."custom_object_index_values" ("tenant_id", "field_id", "record_id", "value_text", "value_number", "value_at")
      select new."tenant_id", v_field.id, new."id", i.value_text, i.value_number, i.value_at
      from "better_supabase"."custom_object_index_value"(v_field.type, v_value) i;
    end if;
  end loop;
  return null;
end;
$$;
revoke execute on function "better_supabase"."custom_object_record_sync"() from public, anon, authenticated;
create trigger "bsb_custom_object_record_sync" after insert or update on "better_supabase"."custom_object_records"
  for each row execute function "better_supabase"."custom_object_record_sync"();

-- Checks a field definition before it is stored: its key, label and type, the
-- settings its type takes, the target of a relation, and that unique and
-- indexed suit the type.
create or replace function "better_supabase"."custom_object_check_field"(field "better_supabase"."custom_object_fields")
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
  if field."key" is null or field."key" !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'A field key is lower case letters, digits and underscores, starting with a letter' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."label" is null or length(field."label") not between 1 and 200 then
    raise exception '%: a field needs a label of 1 to 200 characters', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" is null or field."type" not in ('text', 'long_text', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'multi_select', 'relation', 'user', 'email', 'url') then
    raise exception '%: the type must be one of text, long_text, number, money, date, datetime, boolean, select, multi_select, relation, user, email, url', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."settings" is null or jsonb_typeof(field."settings") <> 'object' then
    raise exception '%: settings must be an object', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  v_allowed := case field."type"
    when 'select' then array['options']
    when 'multi_select' then array['options']
    when 'number' then array['scale']
    when 'money' then array['currency']
    else array[]::text[]
  end;
  if exists (select 1 from jsonb_object_keys(field."settings") k where k <> all (v_allowed)) then
    raise exception '%: a % field takes only these settings: %', field."key", field."type", array_to_string(v_allowed, ', ') using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" in ('select', 'multi_select') then
    v_options := field."settings" -> 'options';
    if v_options is null or jsonb_typeof(v_options) <> 'array'
      or jsonb_array_length(v_options) not between 1 and 200
      or exists (
        select 1 from jsonb_array_elements(v_options) e
        where jsonb_typeof(e) <> 'object' or jsonb_typeof(e -> 'value') is distinct from 'string'
          or length(e ->> 'value') not between 1 and 100
          or (e ? 'label' and jsonb_typeof(e -> 'label') <> 'string')
      )
      or (select count(distinct e ->> 'value') from jsonb_array_elements(v_options) e) <> jsonb_array_length(v_options) then
      raise exception '%: options is a list of 1 to 200 distinct { value, label }', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
  end if;
  if field."settings" ? 'scale' and (
    jsonb_typeof(field."settings" -> 'scale') <> 'number'
    or (field."settings" ->> 'scale') !~ '^[0-9]+$'
    or (field."settings" ->> 'scale')::integer > 10
  ) then
    raise exception '%: scale is a whole number of decimals from 0 to 10', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."settings" ? 'currency' and coalesce(field."settings" ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception '%: currency is an ISO 4217 code', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" = 'relation' then
    if field."target" is null then
      raise exception '%: a relation needs a target: a record type, or object:<key>', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
    if field."target" like 'object:%' then
      if not exists (
        select 1 from "better_supabase"."custom_objects" x
        where x."tenant_id" = field."tenant_id" and x."key" = substr(field."target", 8)
      ) then
        raise exception '%: the target names no custom object of this organization', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
      end if;
    elsif field."target" <> all (array[]::text[]) then
      raise exception '%: the target is not a record type with a tenant', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
  elsif field."target" is not null then
    raise exception '%: only a relation has a target', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."is_unique" and field."type" not in ('text', 'email', 'url', 'number', 'date', 'datetime') then
    raise exception '%: a % field cannot be unique', field."key", field."type" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."indexed" and field."type" not in ('text', 'email', 'url', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'relation', 'user') then
    raise exception '%: a % field cannot be indexed', field."key", field."type" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
end;
$$;
revoke execute on function "better_supabase"."custom_object_check_field"("better_supabase"."custom_object_fields") from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_check_field"("better_supabase"."custom_object_fields") to service_role;

-- Adds one field from its JSON spec { key, label, type, settings, target,
-- required, unique, indexed, position } to a live object, within the cap. A
-- required field needs an object without live records.
create or replace function "better_supabase"."custom_object_add_field"(object uuid, spec jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
begin
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = custom_object_add_field.object;
  if custom_object_add_field.spec is null or jsonb_typeof(custom_object_add_field.spec) <> 'object' then
    raise exception 'A field is an object { key, label, type, ... }' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if exists (
    select 1 from jsonb_object_keys(custom_object_add_field.spec) k
    where k not in ('key', 'label', 'type', 'settings', 'target', 'required', 'unique', 'indexed', 'position')
  ) then
    raise exception 'A field takes key, label, type, settings, target, required, unique, indexed and position' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if (select count(*) from "better_supabase"."custom_object_fields" x where x."object_id" = v_object."id") >= 200 then
    raise exception 'A custom object has at most 200 fields, archived ones included' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
  end if;
  v_field."id" := gen_random_uuid();
  v_field."tenant_id" := v_object."tenant_id";
  v_field."object_id" := v_object."id";
  v_field."key" := custom_object_add_field.spec ->> 'key';
  v_field."label" := custom_object_add_field.spec ->> 'label';
  v_field."type" := custom_object_add_field.spec ->> 'type';
  v_field."settings" := coalesce(custom_object_add_field.spec -> 'settings', '{}'::jsonb);
  v_field."target" := custom_object_add_field.spec ->> 'target';
  v_field."required" := coalesce((custom_object_add_field.spec ->> 'required')::boolean, false);
  v_field."is_unique" := coalesce((custom_object_add_field.spec ->> 'unique')::boolean, false);
  v_field."indexed" := coalesce((custom_object_add_field.spec ->> 'indexed')::boolean, false);
  v_field."position" := coalesce((custom_object_add_field.spec ->> 'position')::integer,
    (select coalesce(max(x."position") + 1, 0) from "better_supabase"."custom_object_fields" x where x."object_id" = v_object."id"));
  v_field."created_at" := now();
  v_field."updated_at" := now();
  perform "better_supabase"."custom_object_check_field"(v_field);
  if exists (select 1 from "better_supabase"."custom_object_fields" x where x."object_id" = v_object."id" and x."key" = v_field."key") then
    raise exception '%: the object has a field with this key, maybe archived', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_KEY_TAKEN';
  end if;
  if v_field."required" and exists (select 1 from "better_supabase"."custom_object_records" x where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null) then
    raise exception '%: a new field on an object with records cannot be required; add it, fill it in, then require it', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  insert into "better_supabase"."custom_object_fields" values (v_field.*);
  if v_field."indexed" then
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
  end if;
end;
$$;
revoke execute on function "better_supabase"."custom_object_add_field"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_add_field"(uuid, jsonb) to service_role;

-- Defines an object in tenant with its first fields. key never changes; it
-- names the object in URLs, relations and code. Needs custom_objects.manage.
create or replace function "better_supabase"."create_custom_object"(tenant uuid, key text, singular_label text, plural_label text, icon text default null, title_field text default null, fields jsonb default '[]')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_spec jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_custom_object.tenant, 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to define a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if create_custom_object.key is null or create_custom_object.key !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'An object key is lower case letters, digits and underscores, starting with a letter' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  if coalesce(length(create_custom_object.singular_label), 0) not between 1 and 100
    or coalesce(length(create_custom_object.plural_label), 0) not between 1 and 100 then
    raise exception 'An object needs singular and plural labels of 1 to 100 characters' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  if create_custom_object.fields is null or jsonb_typeof(create_custom_object.fields) <> 'array' then
    raise exception 'fields must be a list' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('custom_objects:' || create_custom_object.tenant::text, 0));
  if (select count(*) from "better_supabase"."custom_objects" x where x."tenant_id" = create_custom_object.tenant and x."archived_at" is null) >= 50 then
    raise exception 'An organization has at most 50 live custom objects' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
  end if;
  if exists (select 1 from "better_supabase"."custom_objects" x where x."tenant_id" = create_custom_object.tenant and x."key" = create_custom_object.key) then
    raise exception 'The organization has a custom object with this key, maybe archived' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_KEY_TAKEN';
  end if;
  insert into "better_supabase"."custom_objects" ("tenant_id", "key", "singular_label", "plural_label", "icon", "created_by")
  values (create_custom_object.tenant, create_custom_object.key, create_custom_object.singular_label, create_custom_object.plural_label, create_custom_object.icon, auth.uid())
  returning * into v_object;
  for v_spec in select e from jsonb_array_elements(create_custom_object.fields) e loop
    perform "better_supabase"."custom_object_add_field"(v_object."id", v_spec);
  end loop;
  if create_custom_object.title_field is not null then
    if not exists (
      select 1 from "better_supabase"."custom_object_fields" x
      where x."object_id" = v_object."id" and x."key" = create_custom_object.title_field
        and x."type" in ('text', 'email', 'url', 'number', 'date', 'select')
    ) then
      raise exception 'title_field must name a field of type text, email, url, number, date, select' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
    end if;
    update "better_supabase"."custom_objects" x set "title_field" = create_custom_object.title_field
    where x."id" = v_object."id"
    returning * into v_object;
  end if;
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_custom_object"(uuid, text, text, text, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_custom_object"(uuid, text, text, text, text, text, jsonb) to authenticated, service_role;

-- Changes an object's singularLabel, pluralLabel, icon or titleField (null
-- clears it). The key never changes. Titles of the records follow.
create or replace function "better_supabase"."update_custom_object"(object uuid, changes jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_title text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = update_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object.expected_version is not null and v_object."updated_at" is distinct from update_custom_object.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  if update_custom_object.changes is null or jsonb_typeof(update_custom_object.changes) <> 'object'
    or exists (
      select 1 from jsonb_object_keys(update_custom_object.changes) k
      where k not in ('singularLabel', 'pluralLabel', 'icon', 'titleField')
    ) then
    raise exception 'changes takes singularLabel, pluralLabel, icon and titleField; the key never changes' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  v_title := case when update_custom_object.changes ? 'titleField'
    then update_custom_object.changes ->> 'titleField' else v_object."title_field" end;
  if v_title is not null and not exists (
    select 1 from "better_supabase"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = v_title and x."archived_at" is null
      and x."type" in ('text', 'email', 'url', 'number', 'date', 'select')
  ) then
    raise exception 'titleField must name a live field of type text, email, url, number, date, select' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  update "better_supabase"."custom_objects" x set
    "singular_label" = coalesce(update_custom_object.changes ->> 'singularLabel', x."singular_label"),
    "plural_label" = coalesce(update_custom_object.changes ->> 'pluralLabel', x."plural_label"),
    "icon" = case when update_custom_object.changes ? 'icon' then update_custom_object.changes ->> 'icon' else x."icon" end,
    "title_field" = v_title,
    "version" = x."version" + 1,
    "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  -- The before trigger recomputes each title; the data stays as it is.
  update "better_supabase"."custom_object_records" x set "updated_at" = x."updated_at"
  where x."tenant_id" = v_object."tenant_id" and x."object_id" = v_object."id";
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."update_custom_object"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."update_custom_object"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Archives an object: its definition and records stay, new records and
-- changes are refused, and it leaves the cap. restore_custom_object undoes it.
create or replace function "better_supabase"."archive_custom_object"(object uuid, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = archive_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if archive_custom_object.expected_version is not null and v_object."updated_at" is distinct from archive_custom_object.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is null then
    update "better_supabase"."custom_objects" x set "archived_at" = now(), "updated_at" = now()
    where x."id" = v_object."id"
    returning * into v_object;
    null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."archive_custom_object"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."archive_custom_object"(uuid, timestamptz) to authenticated, service_role;

create or replace function "better_supabase"."restore_custom_object"(object uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = restore_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if null::timestamptz is not null and v_object."updated_at" is distinct from null::timestamptz then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    if (select count(*) from "better_supabase"."custom_objects" x where x."tenant_id" = v_object."tenant_id" and x."archived_at" is null) >= 50 then
      raise exception 'An organization has at most 50 live custom objects' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
    end if;
    update "better_supabase"."custom_objects" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_object."id"
    returning * into v_object;
    null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."restore_custom_object"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_custom_object"(uuid) to authenticated, service_role;

-- One object by key, with every field (archived ones carry archivedAt), or
-- null when the caller cannot read it.
create or replace function "better_supabase"."get_custom_object"(tenant uuid, key text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'singularLabel', x."singular_label", 'pluralLabel', x."plural_label", 'icon', x."icon", 'titleField', x."title_field", 'version', x."version", 'archivedAt', x."archived_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = x."id"), '[]'::jsonb))
  from "better_supabase"."custom_objects" x
  where x."tenant_id" = get_custom_object.tenant and x."key" = get_custom_object.key
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'custom_objects.read'), false))
$$;
revoke execute on function "better_supabase"."get_custom_object"(uuid, text) from public, anon;
grant execute on function "better_supabase"."get_custom_object"(uuid, text) to authenticated, service_role;

-- The objects of tenant the caller can read, by plural label. The cap keeps
-- the list short, so it has no pages.
create or replace function "better_supabase"."list_custom_objects"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'singularLabel', x."singular_label", 'pluralLabel', x."plural_label", 'icon', x."icon", 'titleField', x."title_field", 'version', x."version", 'archivedAt', x."archived_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = x."id"), '[]'::jsonb)) order by lower(x."plural_label"), x."key"), '[]'::jsonb)
  from "better_supabase"."custom_objects" x
  where x."tenant_id" = list_custom_objects.tenant
    and (list_custom_objects.include_archived or x."archived_at" is null)
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'custom_objects.read'), false))
$$;
revoke execute on function "better_supabase"."list_custom_objects"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_custom_objects"(uuid, boolean) to authenticated, service_role;

-- Adds a field to an object. expected_version is the object's updatedAt.
create or replace function "better_supabase"."create_custom_object_field"(object uuid, field jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = create_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if create_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from create_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  perform "better_supabase"."custom_object_add_field"(v_object."id", create_custom_object_field.field);
  update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_custom_object_field"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."create_custom_object_field"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Changes a field's label, type, settings, target, required, unique, indexed
-- or position. A change of type, settings or target re-checks every stored
-- value unless it only widens (text>long_text, email>text, email>long_text, url>text, url>long_text), and is refused when
-- one fails. required needs every live record to hold a value, and unique
-- needs the values to differ.
create or replace function "better_supabase"."update_custom_object_field"(object uuid, key text, changes jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
  v_old "better_supabase"."custom_object_fields";
  v_bad uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = update_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from update_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "better_supabase"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = update_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_field."archived_at" is not null then
    raise exception '%: the field is archived; restore it first', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if update_custom_object_field.changes is null or jsonb_typeof(update_custom_object_field.changes) <> 'object'
    or exists (
      select 1 from jsonb_object_keys(update_custom_object_field.changes) k
      where k not in ('label', 'type', 'settings', 'target', 'required', 'unique', 'indexed', 'position')
    ) then
    raise exception 'changes takes label, type, settings, target, required, unique, indexed and position; the key never changes' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  v_old := v_field;
  v_field."label" := coalesce(update_custom_object_field.changes ->> 'label', v_field."label");
  v_field."type" := coalesce(update_custom_object_field.changes ->> 'type', v_field."type");
  v_field."settings" := coalesce(update_custom_object_field.changes -> 'settings', v_field."settings");
  v_field."target" := case when update_custom_object_field.changes ? 'target'
    then update_custom_object_field.changes ->> 'target' else v_field."target" end;
  v_field."required" := coalesce((update_custom_object_field.changes ->> 'required')::boolean, v_field."required");
  v_field."is_unique" := coalesce((update_custom_object_field.changes ->> 'unique')::boolean, v_field."is_unique");
  v_field."indexed" := coalesce((update_custom_object_field.changes ->> 'indexed')::boolean, v_field."indexed");
  v_field."position" := coalesce((update_custom_object_field.changes ->> 'position')::integer, v_field."position");
  perform "better_supabase"."custom_object_check_field"(v_field);
  if v_object."title_field" = v_field."key" and v_field."type" not in ('text', 'email', 'url', 'number', 'date', 'select') then
    raise exception '%: the title field must keep a type a title can show', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if (v_field."type", v_field."settings", v_field."target") is distinct from (v_old."type", v_old."settings", v_old."target")
    and not (
      v_field."settings" = v_old."settings"
      and v_field."target" is not distinct from v_old."target"
      and (v_old."type" || '>' || v_field."type") in ('text>long_text', 'email>text', 'email>long_text', 'url>text', 'url>long_text')
    ) then
    select x."id" into v_bad from "better_supabase"."custom_object_records" x
    where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and x."data" ? v_field."key"
      and "better_supabase"."custom_object_value_error"(x."tenant_id", v_field."type", v_field."settings", v_field."target", x."data" -> v_field."key") is not null
    limit 1;
    if v_bad is not null then
      raise exception '%: record % holds a value the changed field would refuse', v_field."key", v_bad using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
    end if;
  end if;
  if v_field."required" and not v_old."required" and exists (
    select 1 from "better_supabase"."custom_object_records" x where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and not (x."data" ? v_field."key")
  ) then
    raise exception '%: some records hold no value, so the field cannot be required yet', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  update "better_supabase"."custom_object_fields" x set
    "label" = v_field."label",
    "type" = v_field."type",
    "settings" = v_field."settings",
    "target" = v_field."target",
    "required" = v_field."required",
    "is_unique" = v_field."is_unique",
    "indexed" = v_field."indexed",
    "position" = v_field."position",
    "updated_at" = now()
  where x."id" = v_field."id";
  if (v_field."type", v_field."is_unique", v_field."indexed") is distinct from (v_old."type", v_old."is_unique", v_old."indexed") then
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
  end if;
  update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."update_custom_object_field"(uuid, text, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."update_custom_object_field"(uuid, text, jsonb, timestamptz) to authenticated, service_role;

-- Archives a field: new writes may not set it, its stored values stay, and it
-- no longer checks, sorts or keeps values unique. The title field cannot go.
create or replace function "better_supabase"."archive_custom_object_field"(object uuid, key text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = archive_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if archive_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from archive_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "better_supabase"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = archive_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_object."title_field" = v_field."key" then
    raise exception '%: the field is the title field; pick another title field first', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if v_field."archived_at" is null then
    update "better_supabase"."custom_object_fields" x set "archived_at" = now(), "updated_at" = now() where x."id" = v_field."id";
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
    update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."archive_custom_object_field"(uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."archive_custom_object_field"(uuid, text, timestamptz) to authenticated, service_role;

-- Restores an archived field with the values records kept. A required field
-- needs a value in every live record, and a unique one distinct values.
create or replace function "better_supabase"."restore_custom_object_field"(object uuid, key text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = restore_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if restore_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from restore_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "better_supabase"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = restore_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_field."archived_at" is not null then
    if v_field."required" and exists (
      select 1 from "better_supabase"."custom_object_records" x where x."tenant_id" = v_field."tenant_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and not (x."data" ? v_field."key")
    ) then
      raise exception '%: records written while the field was archived hold no value for it', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
    end if;
    update "better_supabase"."custom_object_fields" x set "archived_at" = null, "updated_at" = now() where x."id" = v_field."id";
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
    update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."tenant_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."restore_custom_object_field"(uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."restore_custom_object_field"(uuid, text, timestamptz) to authenticated, service_role;

-- Adds a record to the object with key object in tenant. The database checks
-- data against the object's fields. Needs custom_objects.write.
create or replace function "better_supabase"."create_custom_object_record"(tenant uuid, object text, data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_row "better_supabase"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x
  where x."tenant_id" = create_custom_object_record.tenant and x."key" = create_custom_object_record.object;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'The organization has no custom object with this key' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to add a record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  insert into "better_supabase"."custom_object_records" ("tenant_id", "object_id", "object_key", "data", "created_by", "updated_by")
  values (v_object."tenant_id", v_object."id", v_object."key", coalesce(create_custom_object_record.data, '{}'::jsonb), auth.uid(), auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key", 'title', v_row."title", 'data', v_row."data", 'createdBy', v_row."created_by", 'updatedBy', v_row."updated_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_custom_object_record"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_custom_object_record"(uuid, text, jsonb) to authenticated, service_role;

-- Changes the fields data names; a null value clears a field, and fields it
-- leaves out keep their values. expected_version is the updatedAt the caller
-- read.
create or replace function "better_supabase"."update_custom_object_record"(record uuid, data jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."custom_object_records" x where x."id" = update_custom_object_record.record for update;
  if v_row."id" is null or v_row."archived_at" is not null
    or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'No record has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_RECORD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to change this record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object_record.expected_version is not null and v_row."updated_at" is distinct from update_custom_object_record.expected_version then
    raise exception 'The record changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if update_custom_object_record.data is null or jsonb_typeof(update_custom_object_record.data) <> 'object' then
    raise exception 'data must be a JSON object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  update "better_supabase"."custom_object_records" x set
    "data" = x."data" || update_custom_object_record.data,
    "updated_by" = auth.uid(),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key", 'title', v_row."title", 'data', v_row."data", 'createdBy', v_row."created_by", 'updatedBy', v_row."updated_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_custom_object_record"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."update_custom_object_record"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Deletes a record softly: it leaves lists and frees its unique values. false
-- when there is no such live record.
create or replace function "better_supabase"."delete_custom_object_record"(record uuid, expected_version timestamptz default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."custom_object_records" x where x."id" = delete_custom_object_record.record for update;
  if v_row."id" is null or v_row."archived_at" is not null
    or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.read'), false)) then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to change this record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if delete_custom_object_record.expected_version is not null and v_row."updated_at" is distinct from delete_custom_object_record.expected_version then
    raise exception 'The record changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  update "better_supabase"."custom_object_records" x set "archived_at" = now(), "updated_by" = auth.uid()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_custom_object_record"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."delete_custom_object_record"(uuid, timestamptz) to authenticated, service_role;

-- One live record the caller can read, or null.
create or replace function "better_supabase"."get_custom_object_record"(record uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'objectId', x."object_id", 'objectKey', x."object_key", 'title', x."title", 'data', x."data", 'createdBy', x."created_by", 'updatedBy', x."updated_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at")
  from "better_supabase"."custom_object_records" x
  where x."id" = get_custom_object_record.record and x."archived_at" is null
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'custom_objects.read'), false))
$$;
revoke execute on function "better_supabase"."get_custom_object_record"(uuid) from public, anon;
grant execute on function "better_supabase"."get_custom_object_record"(uuid) to authenticated, service_role;

-- A keyset page of the live records of the object with key object in tenant:
-- { items, hasMore, nextCursor }. filters is a list of { field, op, value }
-- with op one of eq, in, empty, gt, gte, lt, lte: eq and in match through the
-- GIN index on data, empty matches a field without a value, and gt, gte, lt, lte
-- need an indexed field. sort is createdAt (the default, newest first), title or
-- an indexed field, direction asc or desc; records without a value for a sort
-- field come last ascending and first descending. q matches the title. after
-- is the nextCursor of the page before. Needs custom_objects.read.
create or replace function "better_supabase"."list_custom_object_records"(tenant uuid, object text, filters jsonb default '[]', sort text default null, direction text default null, after text[] default null, page_size integer default 50, q text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
  v_sort "better_supabase"."custom_object_fields";
  v_filter jsonb;
  v_op text;
  v_ref text;
  v_cast text;
  v_column text;
  v_where text := '';
  v_i integer := 0;
  v_desc boolean;
  v_from text;
  v_value text;
  v_id text;
  v_keyset text := '';
  v_order text;
  v_outer text;
  v_pattern text;
  v_rows jsonb;
  v_more boolean;
  v_last jsonb;
  v_limit integer := least(greatest(coalesce(list_custom_object_records.page_size, 50), 1), 200);
begin
  select * into v_object from "better_supabase"."custom_objects" x
  where x."tenant_id" = list_custom_object_records.tenant and x."key" = list_custom_object_records.object;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."tenant_id", 'custom_objects.read'), false)) then
    raise exception 'The organization has no custom object with this key' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if list_custom_object_records.filters is null or jsonb_typeof(list_custom_object_records.filters) <> 'array'
    or jsonb_array_length(list_custom_object_records.filters) > 20 then
    raise exception 'filters is a list of at most 20 { field, op, value }' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
  end if;
  for v_filter in select e from jsonb_array_elements(list_custom_object_records.filters) e loop
    select * into v_field from "better_supabase"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = v_filter ->> 'field' and x."archived_at" is null;
    if v_field."id" is null then
      raise exception '%: the object has no such field', v_filter ->> 'field' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end if;
    v_op := coalesce(v_filter ->> 'op', 'eq');
    v_ref := format('($3 -> %s -> ''value'')', v_i);
    case v_op
      when 'eq' then
        if coalesce(v_filter -> 'value', 'null'::jsonb) = 'null'::jsonb then
          raise exception '%: eq needs a value; use empty for a field without one', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and r."data" @> jsonb_build_object(%L, %s)', v_field."key",
          case when v_field."type" = 'multi_select' then 'jsonb_build_array(' || v_ref || ')' else v_ref end);
      when 'in' then
        if jsonb_typeof(v_filter -> 'value') is distinct from 'array'
          or jsonb_array_length(v_filter -> 'value') not between 1 and 100 then
          raise exception '%: in needs a list of 1 to 100 values', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and r."data" @> any (array(select jsonb_build_object(%L, %s) from jsonb_array_elements(%s) e))', v_field."key",
          case when v_field."type" = 'multi_select' then 'jsonb_build_array(e.value)' else 'e.value' end, v_ref);
      when 'empty' then
        if jsonb_typeof(coalesce(v_filter -> 'value', 'true'::jsonb)) <> 'boolean' then
          raise exception '%: empty takes true or false', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(case when coalesce((v_filter ->> 'value')::boolean, true)
          then ' and not (r."data" ? %L)' else ' and r."data" ? %L' end, v_field."key");
      when 'gt', 'gte', 'lt', 'lte' then
        if not v_field."indexed" then
          raise exception '%: % needs an indexed field', v_field."key", v_op using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_column := case when v_field."type" in ('number', 'money') then '"value_number"'
          when v_field."type" = 'datetime' then '"value_at"' else '"value_text"' end;
        v_cast := case when v_field."type" in ('number', 'money') then 'numeric'
          when v_field."type" = 'datetime' then 'timestamptz' else 'text' end;
        if jsonb_typeof(v_filter -> 'value') not in ('string', 'number')
          or not pg_input_is_valid(v_filter ->> 'value', v_cast) then
          raise exception '%: % needs a % value', v_field."key", v_op, v_cast using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and exists (select 1 from "better_supabase"."custom_object_index_values" w where w."record_id" = r."id" and w."field_id" = %L and w.%s %s (%s #>> ''{}'')::%s)',
          v_field."id", v_column,
          case v_op when 'gt' then '>' when 'gte' then '>=' when 'lt' then '<' else '<=' end,
          v_ref, v_cast);
      else
        raise exception '%: op must be one of eq, in, empty, gt, gte, lt, lte', v_op using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end case;
    v_i := v_i + 1;
  end loop;
  if list_custom_object_records.q is not null and btrim(list_custom_object_records.q) <> '' then
    v_pattern := '%' || replace(replace(replace(btrim(list_custom_object_records.q), '\', '\\'), '%', '\%'), '_', '\_') || '%';
    v_where := v_where || ' and r."title" ilike $7';
  end if;
  if list_custom_object_records.direction is not null and list_custom_object_records.direction not in ('asc', 'desc') then
    raise exception 'direction must be asc or desc' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
  end if;
  if list_custom_object_records.sort is null or list_custom_object_records.sort in ('createdAt', 'title') then
    v_desc := coalesce(list_custom_object_records.direction, case when list_custom_object_records.sort = 'title' then 'asc' else 'desc' end) = 'desc';
    v_column := case when list_custom_object_records.sort = 'title' then 'r."title"' else 'r."created_at"' end;
    v_cast := case when list_custom_object_records.sort = 'title' then 'text' else 'timestamptz' end;
    v_from := '"better_supabase"."custom_object_records" r';
    v_id := 'r."id"';
  else
    select * into v_sort from "better_supabase"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = list_custom_object_records.sort and x."archived_at" is null;
    if v_sort."id" is null or not v_sort."indexed" then
      raise exception 'sort must be createdAt, title or an indexed field' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end if;
    v_desc := coalesce(list_custom_object_records.direction, 'asc') = 'desc';
    v_column := 's.' || case when v_sort."type" in ('number', 'money') then '"value_number"'
      when v_sort."type" = 'datetime' then '"value_at"' else '"value_text"' end;
    v_cast := case when v_sort."type" in ('number', 'money') then 'numeric'
      when v_sort."type" = 'datetime' then 'timestamptz' else 'text' end;
    v_from := '"better_supabase"."custom_object_records" r join "better_supabase"."custom_object_index_values" s on s."record_id" = r."id" and s."field_id" = $6';
    v_id := 's."record_id"';
  end if;
  if list_custom_object_records.after is not null then
    if cardinality(list_custom_object_records.after) <> 3
      or list_custom_object_records.after[1] not in ('v', 'n')
      or not pg_input_is_valid(list_custom_object_records.after[3], 'uuid')
      or (list_custom_object_records.after[1] = 'v' and not pg_input_is_valid(list_custom_object_records.after[2], v_cast)) then
      raise exception 'The cursor is not one a page returned' using errcode = '22023', hint = 'CUSTOM_OBJECT_CURSOR_INVALID';
    end if;
    v_value := format('$4[2]::%s', v_cast);
    if list_custom_object_records.after[1] = 'n' then
      v_keyset := case when v_desc
        then format(' and ((%1$s is null and %2$s < $4[3]::uuid) or %1$s is not null)', v_column, v_id)
        else format(' and (%1$s is null and %2$s > $4[3]::uuid)', v_column, v_id) end;
    else
      v_keyset := case when v_desc
        then format(' and (%1$s < %3$s or (%1$s = %3$s and %2$s < $4[3]::uuid))', v_column, v_id, v_value)
        else format(' and (%1$s > %3$s or (%1$s = %3$s and %2$s > $4[3]::uuid) or %1$s is null)', v_column, v_id, v_value) end;
    end if;
  end if;
  v_order := case when v_desc then format('%s desc nulls first, %s desc', v_column, v_id)
    else format('%s asc nulls last, %s asc', v_column, v_id) end;
  v_outer := case when v_desc then 'p.sv desc nulls first, p.rid desc' else 'p.sv asc nulls last, p.rid asc' end;
  execute format(
    'select coalesce(jsonb_agg(jsonb_build_object(''item'', p.item, ''key'', p.sv::text, ''id'', p.rid) order by %s), ''[]''::jsonb) from (select jsonb_build_object(''id'', r."id", ''organizationId'', r."tenant_id", ''objectId'', r."object_id", ''objectKey'', r."object_key", ''title'', r."title", ''data'', r."data", ''createdBy'', r."created_by", ''updatedBy'', r."updated_by", ''createdAt'', r."created_at", ''updatedAt'', r."updated_at") as item, %s as sv, %s as rid from %s where r."tenant_id" = $1 and r."object_id" = $2 and r."archived_at" is null%s%s order by %s limit $5) p',
    v_outer, v_column, v_id, v_from, v_where, v_keyset, v_order)
  into v_rows
  using list_custom_object_records.tenant, v_object."id", list_custom_object_records.filters, list_custom_object_records.after, v_limit + 1, v_sort."id", v_pattern;
  v_more := jsonb_array_length(v_rows) > v_limit;
  if v_more then
    v_rows := v_rows - v_limit;
  end if;
  v_last := v_rows -> (jsonb_array_length(v_rows) - 1);
  return jsonb_build_object(
    'items', coalesce((select jsonb_agg(e.value -> 'item' order by e.n) from jsonb_array_elements(v_rows) with ordinality e(value, n)), '[]'::jsonb),
    'hasMore', v_more,
    'nextCursor', case when v_more then jsonb_build_array(
      case when v_last ->> 'key' is null then 'n' else 'v' end,
      coalesce(v_last ->> 'key', ''),
      v_last ->> 'id'
    ) end
  );
end;
$$;
revoke execute on function "better_supabase"."list_custom_object_records"(uuid, text, jsonb, text, text, text[], integer, text) from public, anon;
grant execute on function "better_supabase"."list_custom_object_records"(uuid, text, jsonb, text, text, text[], integer, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."custom_objects" as restrictive
  for select to public
  using (
    "tenant_id" in (select better_supabase.member_organization_ids())
    or ("tenant_id" in (select better_supabase.tenant_ids_with('custom_objects.read')))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."custom_objects" as restrictive
  for insert to public
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_update on "better_supabase"."custom_objects" as restrictive
  for update to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()))
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_delete on "better_supabase"."custom_objects" as restrictive
  for delete to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_select on "better_supabase"."custom_object_fields" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."custom_object_fields" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."custom_object_fields" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."custom_object_fields" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."custom_object_records" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."custom_object_records" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."custom_object_records" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."custom_object_records" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."custom_objects"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."custom_object_fields"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."custom_object_records"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What custom-objects declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_custom_objects"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"custom-objects","level":3,"operations":{"read":"custom_objects.read","write":"custom_objects.write","manage":"custom_objects.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_custom_objects"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_custom_objects"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_211_custom_objects.sql
-- better-supabase module: custom-objects
-- @bsb-block-data custom-objects
-- @bsb-hash sha256:0869695e254e6af815907b524c5c5de96878261ebd3f72d3545d4c1f8a34038c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('custom-objects', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_211_custom_objects.sql
-- better-supabase module: custom-objects
-- @bsb-block custom-objects@1 managed
-- @bsb-hash sha256:0f04d745055574f4fb9de0bb219bca8dfa8da51ef244218efef500c9439b19eb
-- Entity types an organization defines at runtime: object and field definitions as rows, records in one shared table with every value checked in the database against the fields, unique and indexed fields through value tables, keyset lists with filters and sorts on field values, and records that register as one record type for comments, attachments, timeline and search.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Custom objects: entity types an organization defines at runtime, stored as
-- definitions and records in shared tables, with every value checked in the
-- database against the object's fields.

-- The object types an organization defines at runtime: a horse, a wedding, a
-- legal matter. Definitions are rows; no table is created per object.
create table "better_supabase"."custom_objects" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "key" text not null constraint bsb_custom_objects_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "singular_label" text not null constraint bsb_custom_objects_singular_label_check check (length("singular_label") >= 1 and length("singular_label") <= 100),
  "plural_label" text not null constraint bsb_custom_objects_plural_label_check check (length("plural_label") >= 1 and length("plural_label") <= 100),
  "icon" text constraint bsb_custom_objects_icon_check check ("icon" is null or length("icon") <= 100),
  "title_field" text constraint bsb_custom_objects_title_field_check check ("title_field" is null or "title_field" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "version" integer not null default 1 constraint bsb_custom_objects_version_check check ("version" >= 1),
  "archived_at" timestamptz,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "key"),
  unique ("org_id", "id")
);
create index "custom_objects_created_by_idx" on "better_supabase"."custom_objects" ("created_by") where "created_by" is not null;
alter table "better_supabase"."custom_objects" enable row level security;
revoke all on "better_supabase"."custom_objects" from public, anon, authenticated;
grant select on "better_supabase"."custom_objects" to authenticated;
grant all on "better_supabase"."custom_objects" to service_role;
create policy bsb_custom_objects_read on "better_supabase"."custom_objects"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- The fields of an object, from a closed set of types. settings holds the
-- options of a select, the scale of a number or the currency of money; target
-- names what a relation points at: a record type, or object:<key>.
create table "better_supabase"."custom_object_fields" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "object_id" uuid not null,
  "key" text not null constraint bsb_custom_object_fields_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "label" text not null constraint bsb_custom_object_fields_label_check check (length("label") >= 1 and length("label") <= 200),
  "type" text not null constraint bsb_custom_object_fields_type_check check ("type" in ('text', 'long_text', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'multi_select', 'relation', 'user', 'email', 'url')),
  "settings" jsonb not null default '{}'::jsonb constraint bsb_custom_object_fields_settings_check check (jsonb_typeof("settings") = 'object'),
  "target" text constraint bsb_custom_object_fields_target_check check ("target" is null or length("target") <= 100),
  "required" boolean not null default false,
  "is_unique" boolean not null default false,
  "indexed" boolean not null default false,
  "position" integer not null default 0,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_custom_object_fields_check check (("type" = 'relation') = ("target" is not null)),
  foreign key ("org_id", "object_id") references "better_supabase"."custom_objects" ("org_id", "id") on delete cascade,
  unique ("object_id", "key")
);
create index "custom_object_fields_object_idx" on "better_supabase"."custom_object_fields" ("org_id", "object_id", "position");
alter table "better_supabase"."custom_object_fields" enable row level security;
revoke all on "better_supabase"."custom_object_fields" from public, anon, authenticated;
grant select on "better_supabase"."custom_object_fields" to authenticated;
grant all on "better_supabase"."custom_object_fields" to service_role;
create policy bsb_custom_object_fields_read on "better_supabase"."custom_object_fields"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- The records of every object in one table. data holds the values by field
-- key, checked against the fields on every write; title follows the object's
-- title field. object_key repeats the object's key, which never changes, so a
-- provider can narrow a grant to one object type by a column.
create table "better_supabase"."custom_object_records" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "object_id" uuid not null,
  "object_key" text not null,
  "data" jsonb not null default '{}'::jsonb constraint bsb_custom_object_records_data_check check (jsonb_typeof("data") = 'object' and pg_column_size("data") <= 262144),
  "title" text not null default '',
  "created_by" uuid references auth.users (id) on delete set null,
  "updated_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  "archived_at" timestamptz,
  foreign key ("org_id", "object_id") references "better_supabase"."custom_objects" ("org_id", "id") on delete cascade,
  unique ("org_id", "id")
);
create index "custom_object_records_object_idx" on "better_supabase"."custom_object_records" ("org_id", "object_id", "created_at", "id");
create index "custom_object_records_title_idx" on "better_supabase"."custom_object_records" ("org_id", "object_id", "title", "id") where "archived_at" is null;
create index "custom_object_records_object_key_idx" on "better_supabase"."custom_object_records" ("org_id", "object_key");
create index "custom_object_records_data_idx" on "better_supabase"."custom_object_records" using gin ("data" jsonb_path_ops);
create index "custom_object_records_created_by_idx" on "better_supabase"."custom_object_records" ("created_by") where "created_by" is not null;
create index "custom_object_records_updated_by_idx" on "better_supabase"."custom_object_records" ("updated_by") where "updated_by" is not null;
alter table "better_supabase"."custom_object_records" enable row level security;
revoke all on "better_supabase"."custom_object_records" from public, anon, authenticated;
grant select on "better_supabase"."custom_object_records" to authenticated;
grant all on "better_supabase"."custom_object_records" to service_role;
create policy bsb_custom_object_records_read on "better_supabase"."custom_object_records"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))));

-- One row per live record and unique field: the normalized value. Its primary
-- key refuses a second record with the same value, with no index per object.
create table "better_supabase"."custom_object_unique_values" (
  "org_id" uuid not null,
  "field_id" uuid not null references "better_supabase"."custom_object_fields" ("id") on delete cascade,
  "value" text not null,
  "record_id" uuid not null references "better_supabase"."custom_object_records" ("id") on delete cascade,
  primary key ("org_id", "field_id", "value")
);
create index "custom_object_unique_values_field_idx" on "better_supabase"."custom_object_unique_values" ("field_id");
create index "custom_object_unique_values_record_idx" on "better_supabase"."custom_object_unique_values" ("record_id");
alter table "better_supabase"."custom_object_unique_values" enable row level security;
revoke all on "better_supabase"."custom_object_unique_values" from public, anon, authenticated;
grant all on "better_supabase"."custom_object_unique_values" to service_role;

-- One row per live record and indexed field, empty values included, so a list
-- sorts and range-filters by a field through a btree on (field, value).
create table "better_supabase"."custom_object_index_values" (
  "org_id" uuid not null,
  "field_id" uuid not null references "better_supabase"."custom_object_fields" ("id") on delete cascade,
  "record_id" uuid not null references "better_supabase"."custom_object_records" ("id") on delete cascade,
  "value_text" text,
  "value_number" numeric,
  "value_at" timestamptz,
  primary key ("record_id", "field_id")
);
create index "custom_object_index_values_text_idx" on "better_supabase"."custom_object_index_values" ("field_id", "value_text", "record_id");
create index "custom_object_index_values_number_idx" on "better_supabase"."custom_object_index_values" ("field_id", "value_number", "record_id");
create index "custom_object_index_values_time_idx" on "better_supabase"."custom_object_index_values" ("field_id", "value_at", "record_id");
alter table "better_supabase"."custom_object_index_values" enable row level security;
revoke all on "better_supabase"."custom_object_index_values" from public, anon, authenticated;
grant all on "better_supabase"."custom_object_index_values" to service_role;

-- Why one value does not fit a field of type, settings and target, or null
-- when it fits. Relations and users are looked up in the tenant.
create or replace function "better_supabase"."custom_object_value_error"(tenant uuid, type text, settings jsonb, target text, value jsonb)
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
      v_text := custom_object_value_error.value #>> '{}';
      if custom_object_value_error.type = 'long_text' then
        if length(v_text) > 100000 then
          return 'must be at most 100000 characters';
        end if;
      elsif length(v_text) > 1000 then
        return 'must be at most 1000 characters';
      end if;
      if custom_object_value_error.type = 'email' and not (custom_object_value_error.value #>> '{}' ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$') then
        return 'must be an email address';
      end if;
      if custom_object_value_error.type = 'url' and not (custom_object_value_error.value #>> '{}' ~* '^https?://\S+$') then
        return 'must be an http or https URL';
      end if;
    when 'number' then
      if jsonb_typeof(custom_object_value_error.value) <> 'number' then
        return 'must be a number';
      end if;
      if custom_object_value_error.settings ? 'scale'
        and scale((custom_object_value_error.value #>> '{}')::numeric) > (custom_object_value_error.settings ->> 'scale')::integer then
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
        or custom_object_value_error.value #>> '{}' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'date') then
        return 'must be a date as YYYY-MM-DD';
      end if;
    when 'datetime' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or custom_object_value_error.value #>> '{}' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2}(\.[0-9]{1,6})?)?(Z|[+-][0-9]{2}:[0-9]{2})$'
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'timestamptz') then
        return 'must be an ISO 8601 date and time with an offset';
      end if;
    when 'boolean' then
      if jsonb_typeof(custom_object_value_error.value) <> 'boolean' then
        return 'must be true or false';
      end if;
    when 'select' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or not exists (select 1 from jsonb_array_elements(v_options) x where x ->> 'value' = custom_object_value_error.value #>> '{}') then
        return 'must be one of the options';
      end if;
    when 'multi_select' then
      if jsonb_typeof(custom_object_value_error.value) <> 'array' then
        return 'must be a list of options';
      end if;
      if jsonb_array_length(custom_object_value_error.value) > 200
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
        or not pg_input_is_valid(custom_object_value_error.value #>> '{}', 'uuid')
        or not exists (
          select 1 from "better_supabase"."memberships" mm
          where mm."org_id" = custom_object_value_error.tenant
            and mm."user_id" = (custom_object_value_error.value #>> '{}')::uuid and mm."disabled_at" is null
        ) then
        return 'must be a member of the organization';
      end if;
    when 'relation' then
      if jsonb_typeof(custom_object_value_error.value) <> 'string'
        or not "better_supabase"."custom_object_relation_exists"(custom_object_value_error.tenant, custom_object_value_error.target, custom_object_value_error.value #>> '{}') then
        return format('must be the id of a %s in the organization', custom_object_value_error.target);
      end if;
    else
      return format('has the unknown type %s', custom_object_value_error.type);
  end case;
  return null;
end;
$$;
revoke execute on function "better_supabase"."custom_object_value_error"(uuid, text, jsonb, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_value_error"(uuid, text, jsonb, text, jsonb) to service_role;

-- Whether value is the id of a live record of target in tenant: a record type
-- of config.recordTypes, or object:<key> for a custom object's record.
create or replace function "better_supabase"."custom_object_relation_exists"(tenant uuid, target text, value text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if custom_object_relation_exists.target like 'object:%' then
    return pg_input_is_valid(custom_object_relation_exists.value, 'uuid') and exists (
      select 1 from "better_supabase"."custom_object_records" x
      where x."id" = custom_object_relation_exists.value::uuid
        and x."org_id" = custom_object_relation_exists.tenant
        and x."object_key" = substr(custom_object_relation_exists.target, 8)
        and x."archived_at" is null
    );
  end if;
  case custom_object_relation_exists.target
    when '' then return false;
    else
      return false;
  end case;
end;
$$;
revoke execute on function "better_supabase"."custom_object_relation_exists"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_relation_exists"(uuid, text, text) to service_role;

-- The text a unique field compares: case and surrounding space folded for
-- text, the number without trailing zeros, the instant in UTC. Long text is
-- hashed so the key fits a btree entry.
create or replace function "better_supabase"."custom_object_unique_key"(type text, value jsonb)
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
revoke execute on function "better_supabase"."custom_object_unique_key"(text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_unique_key"(text, jsonb) to service_role;

-- Checks data for a record of object: an object, only active fields (a value
-- an archived field kept from previous may stay), every required field set,
-- every value fitting its field. Unchanged values are not checked again.
-- Returns data without its null values.
create or replace function "better_supabase"."custom_object_check_data"(object uuid, tenant uuid, data jsonb, previous jsonb default null)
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
    raise exception 'data must be a JSON object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) into v_data
  from jsonb_each(custom_object_check_data.data) e
  where e.value <> 'null'::jsonb;
  for v_key in select k from jsonb_object_keys(v_data) k loop
    if not exists (
      select 1 from "better_supabase"."custom_object_fields" x
      where x."object_id" = custom_object_check_data.object and x."key" = v_key and x."archived_at" is null
    ) and (custom_object_check_data.previous -> v_key) is distinct from (v_data -> v_key) then
      raise exception '%: the object has no such field', v_key using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
    end if;
  end loop;
  for v_field in
    select x."key" as key, x."type" as type, x."settings" as settings, x."target" as target, x."required" as required
    from "better_supabase"."custom_object_fields" x
    where x."object_id" = custom_object_check_data.object and x."archived_at" is null
  loop
    v_value := v_data -> v_field.key;
    if v_value is null then
      if v_field.required then
        raise exception '%: a value is required', v_field.key using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
      end if;
      continue;
    end if;
    if (custom_object_check_data.previous -> v_field.key) = v_value then
      continue;
    end if;
    v_error := "better_supabase"."custom_object_value_error"(custom_object_check_data.tenant, v_field.type, v_field.settings, v_field.target, v_value);
    if v_error is not null then
      raise exception '%: %', v_field.key, v_error using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
    end if;
  end loop;
  return v_data;
end;
$$;
revoke execute on function "better_supabase"."custom_object_check_data"(uuid, uuid, jsonb, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_check_data"(uuid, uuid, jsonb, jsonb) to service_role;

-- Before a record is written: its object is live and in the record's tenant,
-- its data fits the fields, and object_key and title follow the object.
create or replace function "better_supabase"."custom_object_record_check"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  select * into v_object from "better_supabase"."custom_objects" x
  where x."id" = new."object_id" and x."org_id" = new."org_id";
  if v_object."id" is null then
    raise exception 'The custom object does not exist in this organization' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if tg_op = 'UPDATE' and new."object_id" <> old."object_id" then
    raise exception 'A record stays with its object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  if tg_op = 'INSERT' or new."data" is distinct from old."data" then
    if v_object."archived_at" is not null then
      raise exception 'The custom object is archived; restore it to change its records' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
    end if;
    new."data" := "better_supabase"."custom_object_check_data"(new."object_id", new."org_id", new."data", case when tg_op = 'UPDATE' then old."data" end);
  end if;
  new."object_key" := v_object."key";
  new."title" := coalesce(
    nullif(left(new."data" ->> v_object."title_field", 500), ''),
    v_object."singular_label" || ' ' || left(new."id"::text, 8)
  );
  return new;
end;
$$;
revoke execute on function "better_supabase"."custom_object_record_check"() from public, anon, authenticated;
create trigger "bsb_custom_object_record_check" before insert or update on "better_supabase"."custom_object_records"
  for each row execute function "better_supabase"."custom_object_record_check"();

-- Rewrites the unique and index rows of one field for every live record of
-- its object. A repeated value of a unique field refuses the change.
create or replace function "better_supabase"."custom_object_refill_field"(field uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_field "better_supabase"."custom_object_fields";
begin
  select * into v_field from "better_supabase"."custom_object_fields" x where x."id" = custom_object_refill_field.field;
  delete from "better_supabase"."custom_object_unique_values" x where x."field_id" = v_field."id";
  delete from "better_supabase"."custom_object_index_values" x where x."field_id" = v_field."id";
  if v_field."archived_at" is not null then
    return;
  end if;
  if v_field."is_unique" then
    begin
      insert into "better_supabase"."custom_object_unique_values" ("org_id", "field_id", "value", "record_id")
      select x."org_id", v_field."id", "better_supabase"."custom_object_unique_key"(v_field."type", x."data" -> v_field."key"), x."id"
      from "better_supabase"."custom_object_records" x
      where x."org_id" = v_field."org_id" and x."object_id" = v_field."object_id"
        and x."archived_at" is null and x."data" ? v_field."key";
    exception when unique_violation then
      raise exception '%: two records hold the same value, so the field cannot be unique', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_VALUE_TAKEN';
    end;
  end if;
  if v_field."indexed" then
    insert into "better_supabase"."custom_object_index_values" ("org_id", "field_id", "record_id", "value_text", "value_number", "value_at")
    select x."org_id", v_field."id", x."id", i.value_text, i.value_number, i.value_at
    from "better_supabase"."custom_object_records" x
    cross join lateral "better_supabase"."custom_object_index_value"(v_field."type", x."data" -> v_field."key") i
    where x."org_id" = v_field."org_id" and x."object_id" = v_field."object_id"
      and x."archived_at" is null;
  end if;
end;
$$;
revoke execute on function "better_supabase"."custom_object_refill_field"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_refill_field"(uuid) to service_role;

-- The columns of an index row for one value of type: a number or a money
-- amount, an instant, or text (dates sort as YYYY-MM-DD).
create or replace function "better_supabase"."custom_object_index_value"(type text, value jsonb, out value_text text, out value_number numeric, out value_at timestamptz)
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
revoke execute on function "better_supabase"."custom_object_index_value"(text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_index_value"(text, jsonb) to service_role;

-- After a record is written: its unique and index rows follow its data, and a
-- deleted record holds none, so its unique values are free again.
create or replace function "better_supabase"."custom_object_record_sync"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_field record;
  v_value jsonb;
begin
  if tg_op = 'UPDATE' and new."data" = old."data"
    and new."archived_at" is not distinct from old."archived_at" then
    return null;
  end if;
  delete from "better_supabase"."custom_object_unique_values" x where x."record_id" = new."id";
  delete from "better_supabase"."custom_object_index_values" x where x."record_id" = new."id";
  if new."archived_at" is not null then
    return null;
  end if;
  for v_field in
    select x."id" as id, x."key" as key, x."type" as type, x."is_unique" as is_unique, x."indexed" as indexed
    from "better_supabase"."custom_object_fields" x
    where x."object_id" = new."object_id" and x."archived_at" is null
      and (x."is_unique" or x."indexed")
  loop
    v_value := new."data" -> v_field.key;
    if v_field.is_unique and v_value is not null then
      begin
        insert into "better_supabase"."custom_object_unique_values" ("org_id", "field_id", "value", "record_id")
        values (new."org_id", v_field.id, "better_supabase"."custom_object_unique_key"(v_field.type, v_value), new."id");
      exception when unique_violation then
        raise exception '%: another record holds this value', v_field.key using errcode = 'PT409', hint = 'CUSTOM_OBJECT_VALUE_TAKEN';
      end;
    end if;
    if v_field.indexed then
      insert into "better_supabase"."custom_object_index_values" ("org_id", "field_id", "record_id", "value_text", "value_number", "value_at")
      select new."org_id", v_field.id, new."id", i.value_text, i.value_number, i.value_at
      from "better_supabase"."custom_object_index_value"(v_field.type, v_value) i;
    end if;
  end loop;
  return null;
end;
$$;
revoke execute on function "better_supabase"."custom_object_record_sync"() from public, anon, authenticated;
create trigger "bsb_custom_object_record_sync" after insert or update on "better_supabase"."custom_object_records"
  for each row execute function "better_supabase"."custom_object_record_sync"();

-- Checks a field definition before it is stored: its key, label and type, the
-- settings its type takes, the target of a relation, and that unique and
-- indexed suit the type.
create or replace function "better_supabase"."custom_object_check_field"(field "better_supabase"."custom_object_fields")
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
  if field."key" is null or field."key" !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'A field key is lower case letters, digits and underscores, starting with a letter' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."label" is null or length(field."label") not between 1 and 200 then
    raise exception '%: a field needs a label of 1 to 200 characters', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" is null or field."type" not in ('text', 'long_text', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'multi_select', 'relation', 'user', 'email', 'url') then
    raise exception '%: the type must be one of text, long_text, number, money, date, datetime, boolean, select, multi_select, relation, user, email, url', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."settings" is null or jsonb_typeof(field."settings") <> 'object' then
    raise exception '%: settings must be an object', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  v_allowed := case field."type"
    when 'select' then array['options']
    when 'multi_select' then array['options']
    when 'number' then array['scale']
    when 'money' then array['currency']
    else array[]::text[]
  end;
  if exists (select 1 from jsonb_object_keys(field."settings") k where k <> all (v_allowed)) then
    raise exception '%: a % field takes only these settings: %', field."key", field."type", array_to_string(v_allowed, ', ') using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" in ('select', 'multi_select') then
    v_options := field."settings" -> 'options';
    if v_options is null or jsonb_typeof(v_options) <> 'array'
      or jsonb_array_length(v_options) not between 1 and 200
      or exists (
        select 1 from jsonb_array_elements(v_options) e
        where jsonb_typeof(e) <> 'object' or jsonb_typeof(e -> 'value') is distinct from 'string'
          or length(e ->> 'value') not between 1 and 100
          or (e ? 'label' and jsonb_typeof(e -> 'label') <> 'string')
      )
      or (select count(distinct e ->> 'value') from jsonb_array_elements(v_options) e) <> jsonb_array_length(v_options) then
      raise exception '%: options is a list of 1 to 200 distinct { value, label }', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
  end if;
  if field."settings" ? 'scale' and (
    jsonb_typeof(field."settings" -> 'scale') <> 'number'
    or (field."settings" ->> 'scale') !~ '^[0-9]+$'
    or (field."settings" ->> 'scale')::integer > 10
  ) then
    raise exception '%: scale is a whole number of decimals from 0 to 10', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."settings" ? 'currency' and coalesce(field."settings" ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception '%: currency is an ISO 4217 code', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."type" = 'relation' then
    if field."target" is null then
      raise exception '%: a relation needs a target: a record type, or object:<key>', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
    if field."target" like 'object:%' then
      if not exists (
        select 1 from "better_supabase"."custom_objects" x
        where x."org_id" = field."org_id" and x."key" = substr(field."target", 8)
      ) then
        raise exception '%: the target names no custom object of this organization', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
      end if;
    elsif field."target" <> all (array[]::text[]) then
      raise exception '%: the target is not a record type with a tenant', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
    end if;
  elsif field."target" is not null then
    raise exception '%: only a relation has a target', field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."is_unique" and field."type" not in ('text', 'email', 'url', 'number', 'date', 'datetime') then
    raise exception '%: a % field cannot be unique', field."key", field."type" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if field."indexed" and field."type" not in ('text', 'email', 'url', 'number', 'money', 'date', 'datetime', 'boolean', 'select', 'relation', 'user') then
    raise exception '%: a % field cannot be indexed', field."key", field."type" using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
end;
$$;
revoke execute on function "better_supabase"."custom_object_check_field"("better_supabase"."custom_object_fields") from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_check_field"("better_supabase"."custom_object_fields") to service_role;

-- Adds one field from its JSON spec { key, label, type, settings, target,
-- required, unique, indexed, position } to a live object, within the cap. A
-- required field needs an object without live records.
create or replace function "better_supabase"."custom_object_add_field"(object uuid, spec jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
begin
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = custom_object_add_field.object;
  if custom_object_add_field.spec is null or jsonb_typeof(custom_object_add_field.spec) <> 'object' then
    raise exception 'A field is an object { key, label, type, ... }' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if exists (
    select 1 from jsonb_object_keys(custom_object_add_field.spec) k
    where k not in ('key', 'label', 'type', 'settings', 'target', 'required', 'unique', 'indexed', 'position')
  ) then
    raise exception 'A field takes key, label, type, settings, target, required, unique, indexed and position' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  if (select count(*) from "better_supabase"."custom_object_fields" x where x."object_id" = v_object."id") >= 200 then
    raise exception 'A custom object has at most 200 fields, archived ones included' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
  end if;
  v_field."id" := gen_random_uuid();
  v_field."org_id" := v_object."org_id";
  v_field."object_id" := v_object."id";
  v_field."key" := custom_object_add_field.spec ->> 'key';
  v_field."label" := custom_object_add_field.spec ->> 'label';
  v_field."type" := custom_object_add_field.spec ->> 'type';
  v_field."settings" := coalesce(custom_object_add_field.spec -> 'settings', '{}'::jsonb);
  v_field."target" := custom_object_add_field.spec ->> 'target';
  v_field."required" := coalesce((custom_object_add_field.spec ->> 'required')::boolean, false);
  v_field."is_unique" := coalesce((custom_object_add_field.spec ->> 'unique')::boolean, false);
  v_field."indexed" := coalesce((custom_object_add_field.spec ->> 'indexed')::boolean, false);
  v_field."position" := coalesce((custom_object_add_field.spec ->> 'position')::integer,
    (select coalesce(max(x."position") + 1, 0) from "better_supabase"."custom_object_fields" x where x."object_id" = v_object."id"));
  v_field."created_at" := now();
  v_field."updated_at" := now();
  perform "better_supabase"."custom_object_check_field"(v_field);
  if exists (select 1 from "better_supabase"."custom_object_fields" x where x."object_id" = v_object."id" and x."key" = v_field."key") then
    raise exception '%: the object has a field with this key, maybe archived', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_KEY_TAKEN';
  end if;
  if v_field."required" and exists (select 1 from "better_supabase"."custom_object_records" x where x."org_id" = v_field."org_id" and x."object_id" = v_field."object_id" and x."archived_at" is null) then
    raise exception '%: a new field on an object with records cannot be required; add it, fill it in, then require it', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  insert into "better_supabase"."custom_object_fields" values (v_field.*);
  if v_field."indexed" then
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
  end if;
end;
$$;
revoke execute on function "better_supabase"."custom_object_add_field"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."custom_object_add_field"(uuid, jsonb) to service_role;

-- Defines an object in tenant with its first fields. key never changes; it
-- names the object in URLs, relations and code. Needs custom_objects.manage.
create or replace function "better_supabase"."create_custom_object"(tenant uuid, key text, singular_label text, plural_label text, icon text default null, title_field text default null, fields jsonb default '[]')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_spec jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_custom_object.tenant, 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to define a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if create_custom_object.key is null or create_custom_object.key !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'An object key is lower case letters, digits and underscores, starting with a letter' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  if coalesce(length(create_custom_object.singular_label), 0) not between 1 and 100
    or coalesce(length(create_custom_object.plural_label), 0) not between 1 and 100 then
    raise exception 'An object needs singular and plural labels of 1 to 100 characters' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  if create_custom_object.fields is null or jsonb_typeof(create_custom_object.fields) <> 'array' then
    raise exception 'fields must be a list' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('custom_objects:' || create_custom_object.tenant::text, 0));
  if (select count(*) from "better_supabase"."custom_objects" x where x."org_id" = create_custom_object.tenant and x."archived_at" is null) >= 50 then
    raise exception 'An organization has at most 50 live custom objects' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
  end if;
  if exists (select 1 from "better_supabase"."custom_objects" x where x."org_id" = create_custom_object.tenant and x."key" = create_custom_object.key) then
    raise exception 'The organization has a custom object with this key, maybe archived' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_KEY_TAKEN';
  end if;
  insert into "better_supabase"."custom_objects" ("org_id", "key", "singular_label", "plural_label", "icon", "created_by")
  values (create_custom_object.tenant, create_custom_object.key, create_custom_object.singular_label, create_custom_object.plural_label, create_custom_object.icon, auth.uid())
  returning * into v_object;
  for v_spec in select e from jsonb_array_elements(create_custom_object.fields) e loop
    perform "better_supabase"."custom_object_add_field"(v_object."id", v_spec);
  end loop;
  if create_custom_object.title_field is not null then
    if not exists (
      select 1 from "better_supabase"."custom_object_fields" x
      where x."object_id" = v_object."id" and x."key" = create_custom_object.title_field
        and x."type" in ('text', 'email', 'url', 'number', 'date', 'select')
    ) then
      raise exception 'title_field must name a field of type text, email, url, number, date, select' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
    end if;
    update "better_supabase"."custom_objects" x set "title_field" = create_custom_object.title_field
    where x."id" = v_object."id"
    returning * into v_object;
  end if;
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."org_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_custom_object"(uuid, text, text, text, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_custom_object"(uuid, text, text, text, text, text, jsonb) to authenticated, service_role;

-- Changes an object's singularLabel, pluralLabel, icon or titleField (null
-- clears it). The key never changes. Titles of the records follow.
create or replace function "better_supabase"."update_custom_object"(object uuid, changes jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_title text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = update_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object.expected_version is not null and v_object."updated_at" is distinct from update_custom_object.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  if update_custom_object.changes is null or jsonb_typeof(update_custom_object.changes) <> 'object'
    or exists (
      select 1 from jsonb_object_keys(update_custom_object.changes) k
      where k not in ('singularLabel', 'pluralLabel', 'icon', 'titleField')
    ) then
    raise exception 'changes takes singularLabel, pluralLabel, icon and titleField; the key never changes' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  v_title := case when update_custom_object.changes ? 'titleField'
    then update_custom_object.changes ->> 'titleField' else v_object."title_field" end;
  if v_title is not null and not exists (
    select 1 from "better_supabase"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = v_title and x."archived_at" is null
      and x."type" in ('text', 'email', 'url', 'number', 'date', 'select')
  ) then
    raise exception 'titleField must name a live field of type text, email, url, number, date, select' using errcode = '22023', hint = 'CUSTOM_OBJECT_INVALID';
  end if;
  update "better_supabase"."custom_objects" x set
    "singular_label" = coalesce(update_custom_object.changes ->> 'singularLabel', x."singular_label"),
    "plural_label" = coalesce(update_custom_object.changes ->> 'pluralLabel', x."plural_label"),
    "icon" = case when update_custom_object.changes ? 'icon' then update_custom_object.changes ->> 'icon' else x."icon" end,
    "title_field" = v_title,
    "version" = x."version" + 1,
    "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  -- The before trigger recomputes each title; the data stays as it is.
  update "better_supabase"."custom_object_records" x set "updated_at" = x."updated_at"
  where x."org_id" = v_object."org_id" and x."object_id" = v_object."id";
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."org_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."update_custom_object"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."update_custom_object"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Archives an object: its definition and records stay, new records and
-- changes are refused, and it leaves the cap. restore_custom_object undoes it.
create or replace function "better_supabase"."archive_custom_object"(object uuid, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = archive_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if archive_custom_object.expected_version is not null and v_object."updated_at" is distinct from archive_custom_object.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is null then
    update "better_supabase"."custom_objects" x set "archived_at" = now(), "updated_at" = now()
    where x."id" = v_object."id"
    returning * into v_object;
    null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."org_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."archive_custom_object"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."archive_custom_object"(uuid, timestamptz) to authenticated, service_role;

create or replace function "better_supabase"."restore_custom_object"(object uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = restore_custom_object.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if null::timestamptz is not null and v_object."updated_at" is distinct from null::timestamptz then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    if (select count(*) from "better_supabase"."custom_objects" x where x."org_id" = v_object."org_id" and x."archived_at" is null) >= 50 then
      raise exception 'An organization has at most 50 live custom objects' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_LIMIT_REACHED';
    end if;
    update "better_supabase"."custom_objects" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_object."id"
    returning * into v_object;
    null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."org_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."restore_custom_object"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_custom_object"(uuid) to authenticated, service_role;

-- One object by key, with every field (archived ones carry archivedAt), or
-- null when the caller cannot read it.
create or replace function "better_supabase"."get_custom_object"(tenant uuid, key text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'singularLabel', x."singular_label", 'pluralLabel', x."plural_label", 'icon', x."icon", 'titleField', x."title_field", 'version', x."version", 'archivedAt', x."archived_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = x."id"), '[]'::jsonb))
  from "better_supabase"."custom_objects" x
  where x."org_id" = get_custom_object.tenant and x."key" = get_custom_object.key
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."org_id", 'custom_objects.read'), false))
$$;
revoke execute on function "better_supabase"."get_custom_object"(uuid, text) from public, anon;
grant execute on function "better_supabase"."get_custom_object"(uuid, text) to authenticated, service_role;

-- The objects of tenant the caller can read, by plural label. The cap keeps
-- the list short, so it has no pages.
create or replace function "better_supabase"."list_custom_objects"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'singularLabel', x."singular_label", 'pluralLabel', x."plural_label", 'icon', x."icon", 'titleField', x."title_field", 'version', x."version", 'archivedAt', x."archived_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = x."id"), '[]'::jsonb)) order by lower(x."plural_label"), x."key"), '[]'::jsonb)
  from "better_supabase"."custom_objects" x
  where x."org_id" = list_custom_objects.tenant
    and (list_custom_objects.include_archived or x."archived_at" is null)
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."org_id", 'custom_objects.read'), false))
$$;
revoke execute on function "better_supabase"."list_custom_objects"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_custom_objects"(uuid, boolean) to authenticated, service_role;

-- Adds a field to an object. expected_version is the object's updatedAt.
create or replace function "better_supabase"."create_custom_object_field"(object uuid, field jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = create_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if create_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from create_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  perform "better_supabase"."custom_object_add_field"(v_object."id", create_custom_object_field.field);
  update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."org_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_custom_object_field"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."create_custom_object_field"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Changes a field's label, type, settings, target, required, unique, indexed
-- or position. A change of type, settings or target re-checks every stored
-- value unless it only widens (text>long_text, email>text, email>long_text, url>text, url>long_text), and is refused when
-- one fails. required needs every live record to hold a value, and unique
-- needs the values to differ.
create or replace function "better_supabase"."update_custom_object_field"(object uuid, key text, changes jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
  v_old "better_supabase"."custom_object_fields";
  v_bad uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = update_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from update_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "better_supabase"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = update_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_field."archived_at" is not null then
    raise exception '%: the field is archived; restore it first', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if update_custom_object_field.changes is null or jsonb_typeof(update_custom_object_field.changes) <> 'object'
    or exists (
      select 1 from jsonb_object_keys(update_custom_object_field.changes) k
      where k not in ('label', 'type', 'settings', 'target', 'required', 'unique', 'indexed', 'position')
    ) then
    raise exception 'changes takes label, type, settings, target, required, unique, indexed and position; the key never changes' using errcode = '22023', hint = 'CUSTOM_OBJECT_FIELD_INVALID';
  end if;
  v_old := v_field;
  v_field."label" := coalesce(update_custom_object_field.changes ->> 'label', v_field."label");
  v_field."type" := coalesce(update_custom_object_field.changes ->> 'type', v_field."type");
  v_field."settings" := coalesce(update_custom_object_field.changes -> 'settings', v_field."settings");
  v_field."target" := case when update_custom_object_field.changes ? 'target'
    then update_custom_object_field.changes ->> 'target' else v_field."target" end;
  v_field."required" := coalesce((update_custom_object_field.changes ->> 'required')::boolean, v_field."required");
  v_field."is_unique" := coalesce((update_custom_object_field.changes ->> 'unique')::boolean, v_field."is_unique");
  v_field."indexed" := coalesce((update_custom_object_field.changes ->> 'indexed')::boolean, v_field."indexed");
  v_field."position" := coalesce((update_custom_object_field.changes ->> 'position')::integer, v_field."position");
  perform "better_supabase"."custom_object_check_field"(v_field);
  if v_object."title_field" = v_field."key" and v_field."type" not in ('text', 'email', 'url', 'number', 'date', 'select') then
    raise exception '%: the title field must keep a type a title can show', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if (v_field."type", v_field."settings", v_field."target") is distinct from (v_old."type", v_old."settings", v_old."target")
    and not (
      v_field."settings" = v_old."settings"
      and v_field."target" is not distinct from v_old."target"
      and (v_old."type" || '>' || v_field."type") in ('text>long_text', 'email>text', 'email>long_text', 'url>text', 'url>long_text')
    ) then
    select x."id" into v_bad from "better_supabase"."custom_object_records" x
    where x."org_id" = v_field."org_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and x."data" ? v_field."key"
      and "better_supabase"."custom_object_value_error"(x."org_id", v_field."type", v_field."settings", v_field."target", x."data" -> v_field."key") is not null
    limit 1;
    if v_bad is not null then
      raise exception '%: record % holds a value the changed field would refuse', v_field."key", v_bad using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
    end if;
  end if;
  if v_field."required" and not v_old."required" and exists (
    select 1 from "better_supabase"."custom_object_records" x where x."org_id" = v_field."org_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and not (x."data" ? v_field."key")
  ) then
    raise exception '%: some records hold no value, so the field cannot be required yet', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  update "better_supabase"."custom_object_fields" x set
    "label" = v_field."label",
    "type" = v_field."type",
    "settings" = v_field."settings",
    "target" = v_field."target",
    "required" = v_field."required",
    "is_unique" = v_field."is_unique",
    "indexed" = v_field."indexed",
    "position" = v_field."position",
    "updated_at" = now()
  where x."id" = v_field."id";
  if (v_field."type", v_field."is_unique", v_field."indexed") is distinct from (v_old."type", v_old."is_unique", v_old."indexed") then
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
  end if;
  update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."org_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."update_custom_object_field"(uuid, text, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."update_custom_object_field"(uuid, text, jsonb, timestamptz) to authenticated, service_role;

-- Archives a field: new writes may not set it, its stored values stay, and it
-- no longer checks, sorts or keeps values unique. The title field cannot go.
create or replace function "better_supabase"."archive_custom_object_field"(object uuid, key text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = archive_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if archive_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from archive_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "better_supabase"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = archive_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_object."title_field" = v_field."key" then
    raise exception '%: the field is the title field; pick another title field first', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
  end if;
  if v_field."archived_at" is null then
    update "better_supabase"."custom_object_fields" x set "archived_at" = now(), "updated_at" = now() where x."id" = v_field."id";
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
    update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."org_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."archive_custom_object_field"(uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."archive_custom_object_field"(uuid, text, timestamptz) to authenticated, service_role;

-- Restores an archived field with the values records kept. A required field
-- needs a value in every live record, and a unique one distinct values.
create or replace function "better_supabase"."restore_custom_object_field"(object uuid, key text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x where x."id" = restore_custom_object_field.object for update;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.read'), false)) then
    raise exception 'No custom object has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.manage'), false)) then
    raise exception 'You need custom_objects.manage to change a custom object' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if restore_custom_object_field.expected_version is not null and v_object."updated_at" is distinct from restore_custom_object_field.expected_version then
    raise exception 'The custom object changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_object."archived_at" is not null then
    raise exception 'The custom object is archived; restore it first' using errcode = 'PT409', hint = 'CUSTOM_OBJECT_ARCHIVED';
  end if;
  select * into v_field from "better_supabase"."custom_object_fields" x
  where x."object_id" = v_object."id" and x."key" = restore_custom_object_field.key
  for update;
  if v_field."id" is null then
    raise exception 'The custom object has no such field' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_FIELD_NOT_FOUND';
  end if;
  if v_field."archived_at" is not null then
    if v_field."required" and exists (
      select 1 from "better_supabase"."custom_object_records" x where x."org_id" = v_field."org_id" and x."object_id" = v_field."object_id" and x."archived_at" is null and not (x."data" ? v_field."key")
    ) then
      raise exception '%: records written while the field was archived hold no value for it', v_field."key" using errcode = 'PT409', hint = 'CUSTOM_OBJECT_FIELD_CHANGE_REFUSED';
    end if;
    update "better_supabase"."custom_object_fields" x set "archived_at" = null, "updated_at" = now() where x."id" = v_field."id";
    perform "better_supabase"."custom_object_refill_field"(v_field."id");
    update "better_supabase"."custom_objects" x set "version" = x."version" + 1, "updated_at" = now()
  where x."id" = v_object."id"
  returning * into v_object;
  null;
  end if;
  return jsonb_build_object('id', v_object."id", 'organizationId', v_object."org_id", 'key', v_object."key", 'singularLabel', v_object."singular_label", 'pluralLabel', v_object."plural_label", 'icon', v_object."icon", 'titleField', v_object."title_field", 'version', v_object."version", 'archivedAt', v_object."archived_at", 'createdBy', v_object."created_by", 'createdAt', v_object."created_at", 'updatedAt', v_object."updated_at", 'fields', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'key', y."key", 'label', y."label", 'type', y."type", 'settings', y."settings", 'target', y."target", 'required', y."required", 'unique', y."is_unique", 'indexed', y."indexed", 'position', y."position", 'archivedAt', y."archived_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."position", y."key") from "better_supabase"."custom_object_fields" y where y."object_id" = v_object."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."restore_custom_object_field"(uuid, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."restore_custom_object_field"(uuid, text, timestamptz) to authenticated, service_role;

-- Adds a record to the object with key object in tenant. The database checks
-- data against the object's fields. Needs custom_objects.write.
create or replace function "better_supabase"."create_custom_object_record"(tenant uuid, object text, data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_row "better_supabase"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_object from "better_supabase"."custom_objects" x
  where x."org_id" = create_custom_object_record.tenant and x."key" = create_custom_object_record.object;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.read'), false)) then
    raise exception 'The organization has no custom object with this key' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to add a record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  insert into "better_supabase"."custom_object_records" ("org_id", "object_id", "object_key", "data", "created_by", "updated_by")
  values (v_object."org_id", v_object."id", v_object."key", coalesce(create_custom_object_record.data, '{}'::jsonb), auth.uid(), auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key", 'title', v_row."title", 'data', v_row."data", 'createdBy', v_row."created_by", 'updatedBy', v_row."updated_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_custom_object_record"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_custom_object_record"(uuid, text, jsonb) to authenticated, service_role;

-- Changes the fields data names; a null value clears a field, and fields it
-- leaves out keep their values. expected_version is the updatedAt the caller
-- read.
create or replace function "better_supabase"."update_custom_object_record"(record uuid, data jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."custom_object_records" x where x."id" = update_custom_object_record.record for update;
  if v_row."id" is null or v_row."archived_at" is not null
    or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'custom_objects.read'), false)) then
    raise exception 'No record has this id' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_RECORD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to change this record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if update_custom_object_record.expected_version is not null and v_row."updated_at" is distinct from update_custom_object_record.expected_version then
    raise exception 'The record changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if update_custom_object_record.data is null or jsonb_typeof(update_custom_object_record.data) <> 'object' then
    raise exception 'data must be a JSON object' using errcode = '22023', hint = 'CUSTOM_OBJECT_DATA_INVALID';
  end if;
  update "better_supabase"."custom_object_records" x set
    "data" = x."data" || update_custom_object_record.data,
    "updated_by" = auth.uid(),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'objectId', v_row."object_id", 'objectKey', v_row."object_key", 'title', v_row."title", 'data', v_row."data", 'createdBy', v_row."created_by", 'updatedBy', v_row."updated_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_custom_object_record"(uuid, jsonb, timestamptz) from public, anon;
grant execute on function "better_supabase"."update_custom_object_record"(uuid, jsonb, timestamptz) to authenticated, service_role;

-- Deletes a record softly: it leaves lists and frees its unique values. false
-- when there is no such live record.
create or replace function "better_supabase"."delete_custom_object_record"(record uuid, expected_version timestamptz default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."custom_object_records";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."custom_object_records" x where x."id" = delete_custom_object_record.record for update;
  if v_row."id" is null or v_row."archived_at" is not null
    or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'custom_objects.read'), false)) then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'custom_objects.write'), false)) then
    raise exception 'You need custom_objects.write to change this record' using errcode = '42501', hint = 'CUSTOM_OBJECT_FORBIDDEN';
  end if;
  if delete_custom_object_record.expected_version is not null and v_row."updated_at" is distinct from delete_custom_object_record.expected_version then
    raise exception 'The record changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  update "better_supabase"."custom_object_records" x set "archived_at" = now(), "updated_by" = auth.uid()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_custom_object_record"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."delete_custom_object_record"(uuid, timestamptz) to authenticated, service_role;

-- One live record the caller can read, or null.
create or replace function "better_supabase"."get_custom_object_record"(record uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'objectId', x."object_id", 'objectKey', x."object_key", 'title', x."title", 'data', x."data", 'createdBy', x."created_by", 'updatedBy', x."updated_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at")
  from "better_supabase"."custom_object_records" x
  where x."id" = get_custom_object_record.record and x."archived_at" is null
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."org_id", 'custom_objects.read'), false))
$$;
revoke execute on function "better_supabase"."get_custom_object_record"(uuid) from public, anon;
grant execute on function "better_supabase"."get_custom_object_record"(uuid) to authenticated, service_role;

-- A keyset page of the live records of the object with key object in tenant:
-- { items, hasMore, nextCursor }. filters is a list of { field, op, value }
-- with op one of eq, in, empty, gt, gte, lt, lte: eq and in match through the
-- GIN index on data, empty matches a field without a value, and gt, gte, lt, lte
-- need an indexed field. sort is createdAt (the default, newest first), title or
-- an indexed field, direction asc or desc; records without a value for a sort
-- field come last ascending and first descending. q matches the title. after
-- is the nextCursor of the page before. Needs custom_objects.read.
create or replace function "better_supabase"."list_custom_object_records"(tenant uuid, object text, filters jsonb default '[]', sort text default null, direction text default null, after text[] default null, page_size integer default 50, q text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_object "better_supabase"."custom_objects";
  v_field "better_supabase"."custom_object_fields";
  v_sort "better_supabase"."custom_object_fields";
  v_filter jsonb;
  v_op text;
  v_ref text;
  v_cast text;
  v_column text;
  v_where text := '';
  v_i integer := 0;
  v_desc boolean;
  v_from text;
  v_value text;
  v_id text;
  v_keyset text := '';
  v_order text;
  v_outer text;
  v_pattern text;
  v_rows jsonb;
  v_more boolean;
  v_last jsonb;
  v_limit integer := least(greatest(coalesce(list_custom_object_records.page_size, 50), 1), 200);
begin
  select * into v_object from "better_supabase"."custom_objects" x
  where x."org_id" = list_custom_object_records.tenant and x."key" = list_custom_object_records.object;
  if v_object."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_object."org_id", 'custom_objects.read'), false)) then
    raise exception 'The organization has no custom object with this key' using errcode = 'P0002', hint = 'CUSTOM_OBJECT_NOT_FOUND';
  end if;
  if list_custom_object_records.filters is null or jsonb_typeof(list_custom_object_records.filters) <> 'array'
    or jsonb_array_length(list_custom_object_records.filters) > 20 then
    raise exception 'filters is a list of at most 20 { field, op, value }' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
  end if;
  for v_filter in select e from jsonb_array_elements(list_custom_object_records.filters) e loop
    select * into v_field from "better_supabase"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = v_filter ->> 'field' and x."archived_at" is null;
    if v_field."id" is null then
      raise exception '%: the object has no such field', v_filter ->> 'field' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end if;
    v_op := coalesce(v_filter ->> 'op', 'eq');
    v_ref := format('($3 -> %s -> ''value'')', v_i);
    case v_op
      when 'eq' then
        if coalesce(v_filter -> 'value', 'null'::jsonb) = 'null'::jsonb then
          raise exception '%: eq needs a value; use empty for a field without one', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and r."data" @> jsonb_build_object(%L, %s)', v_field."key",
          case when v_field."type" = 'multi_select' then 'jsonb_build_array(' || v_ref || ')' else v_ref end);
      when 'in' then
        if jsonb_typeof(v_filter -> 'value') is distinct from 'array'
          or jsonb_array_length(v_filter -> 'value') not between 1 and 100 then
          raise exception '%: in needs a list of 1 to 100 values', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and r."data" @> any (array(select jsonb_build_object(%L, %s) from jsonb_array_elements(%s) e))', v_field."key",
          case when v_field."type" = 'multi_select' then 'jsonb_build_array(e.value)' else 'e.value' end, v_ref);
      when 'empty' then
        if jsonb_typeof(coalesce(v_filter -> 'value', 'true'::jsonb)) <> 'boolean' then
          raise exception '%: empty takes true or false', v_field."key" using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(case when coalesce((v_filter ->> 'value')::boolean, true)
          then ' and not (r."data" ? %L)' else ' and r."data" ? %L' end, v_field."key");
      when 'gt', 'gte', 'lt', 'lte' then
        if not v_field."indexed" then
          raise exception '%: % needs an indexed field', v_field."key", v_op using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_column := case when v_field."type" in ('number', 'money') then '"value_number"'
          when v_field."type" = 'datetime' then '"value_at"' else '"value_text"' end;
        v_cast := case when v_field."type" in ('number', 'money') then 'numeric'
          when v_field."type" = 'datetime' then 'timestamptz' else 'text' end;
        if jsonb_typeof(v_filter -> 'value') not in ('string', 'number')
          or not pg_input_is_valid(v_filter ->> 'value', v_cast) then
          raise exception '%: % needs a % value', v_field."key", v_op, v_cast using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
        end if;
        v_where := v_where || format(' and exists (select 1 from "better_supabase"."custom_object_index_values" w where w."record_id" = r."id" and w."field_id" = %L and w.%s %s (%s #>> ''{}'')::%s)',
          v_field."id", v_column,
          case v_op when 'gt' then '>' when 'gte' then '>=' when 'lt' then '<' else '<=' end,
          v_ref, v_cast);
      else
        raise exception '%: op must be one of eq, in, empty, gt, gte, lt, lte', v_op using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end case;
    v_i := v_i + 1;
  end loop;
  if list_custom_object_records.q is not null and btrim(list_custom_object_records.q) <> '' then
    v_pattern := '%' || replace(replace(replace(btrim(list_custom_object_records.q), '\', '\\'), '%', '\%'), '_', '\_') || '%';
    v_where := v_where || ' and r."title" ilike $7';
  end if;
  if list_custom_object_records.direction is not null and list_custom_object_records.direction not in ('asc', 'desc') then
    raise exception 'direction must be asc or desc' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
  end if;
  if list_custom_object_records.sort is null or list_custom_object_records.sort in ('createdAt', 'title') then
    v_desc := coalesce(list_custom_object_records.direction, case when list_custom_object_records.sort = 'title' then 'asc' else 'desc' end) = 'desc';
    v_column := case when list_custom_object_records.sort = 'title' then 'r."title"' else 'r."created_at"' end;
    v_cast := case when list_custom_object_records.sort = 'title' then 'text' else 'timestamptz' end;
    v_from := '"better_supabase"."custom_object_records" r';
    v_id := 'r."id"';
  else
    select * into v_sort from "better_supabase"."custom_object_fields" x
    where x."object_id" = v_object."id" and x."key" = list_custom_object_records.sort and x."archived_at" is null;
    if v_sort."id" is null or not v_sort."indexed" then
      raise exception 'sort must be createdAt, title or an indexed field' using errcode = '22023', hint = 'CUSTOM_OBJECT_FILTER_INVALID';
    end if;
    v_desc := coalesce(list_custom_object_records.direction, 'asc') = 'desc';
    v_column := 's.' || case when v_sort."type" in ('number', 'money') then '"value_number"'
      when v_sort."type" = 'datetime' then '"value_at"' else '"value_text"' end;
    v_cast := case when v_sort."type" in ('number', 'money') then 'numeric'
      when v_sort."type" = 'datetime' then 'timestamptz' else 'text' end;
    v_from := '"better_supabase"."custom_object_records" r join "better_supabase"."custom_object_index_values" s on s."record_id" = r."id" and s."field_id" = $6';
    v_id := 's."record_id"';
  end if;
  if list_custom_object_records.after is not null then
    if cardinality(list_custom_object_records.after) <> 3
      or list_custom_object_records.after[1] not in ('v', 'n')
      or not pg_input_is_valid(list_custom_object_records.after[3], 'uuid')
      or (list_custom_object_records.after[1] = 'v' and not pg_input_is_valid(list_custom_object_records.after[2], v_cast)) then
      raise exception 'The cursor is not one a page returned' using errcode = '22023', hint = 'CUSTOM_OBJECT_CURSOR_INVALID';
    end if;
    v_value := format('$4[2]::%s', v_cast);
    if list_custom_object_records.after[1] = 'n' then
      v_keyset := case when v_desc
        then format(' and ((%1$s is null and %2$s < $4[3]::uuid) or %1$s is not null)', v_column, v_id)
        else format(' and (%1$s is null and %2$s > $4[3]::uuid)', v_column, v_id) end;
    else
      v_keyset := case when v_desc
        then format(' and (%1$s < %3$s or (%1$s = %3$s and %2$s < $4[3]::uuid))', v_column, v_id, v_value)
        else format(' and (%1$s > %3$s or (%1$s = %3$s and %2$s > $4[3]::uuid) or %1$s is null)', v_column, v_id, v_value) end;
    end if;
  end if;
  v_order := case when v_desc then format('%s desc nulls first, %s desc', v_column, v_id)
    else format('%s asc nulls last, %s asc', v_column, v_id) end;
  v_outer := case when v_desc then 'p.sv desc nulls first, p.rid desc' else 'p.sv asc nulls last, p.rid asc' end;
  execute format(
    'select coalesce(jsonb_agg(jsonb_build_object(''item'', p.item, ''key'', p.sv::text, ''id'', p.rid) order by %s), ''[]''::jsonb) from (select jsonb_build_object(''id'', r."id", ''organizationId'', r."org_id", ''objectId'', r."object_id", ''objectKey'', r."object_key", ''title'', r."title", ''data'', r."data", ''createdBy'', r."created_by", ''updatedBy'', r."updated_by", ''createdAt'', r."created_at", ''updatedAt'', r."updated_at") as item, %s as sv, %s as rid from %s where r."org_id" = $1 and r."object_id" = $2 and r."archived_at" is null%s%s order by %s limit $5) p',
    v_outer, v_column, v_id, v_from, v_where, v_keyset, v_order)
  into v_rows
  using list_custom_object_records.tenant, v_object."id", list_custom_object_records.filters, list_custom_object_records.after, v_limit + 1, v_sort."id", v_pattern;
  v_more := jsonb_array_length(v_rows) > v_limit;
  if v_more then
    v_rows := v_rows - v_limit;
  end if;
  v_last := v_rows -> (jsonb_array_length(v_rows) - 1);
  return jsonb_build_object(
    'items', coalesce((select jsonb_agg(e.value -> 'item' order by e.n) from jsonb_array_elements(v_rows) with ordinality e(value, n)), '[]'::jsonb),
    'hasMore', v_more,
    'nextCursor', case when v_more then jsonb_build_array(
      case when v_last ->> 'key' is null then 'n' else 'v' end,
      coalesce(v_last ->> 'key', ''),
      v_last ->> 'id'
    ) end
  );
end;
$$;
revoke execute on function "better_supabase"."list_custom_object_records"(uuid, text, jsonb, text, text, text[], integer, text) from public, anon;
grant execute on function "better_supabase"."list_custom_object_records"(uuid, text, jsonb, text, text, text[], integer, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."custom_objects" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."custom_objects" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."custom_objects" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."custom_objects" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."custom_object_fields" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."custom_object_fields" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."custom_object_fields" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."custom_object_fields" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."custom_object_records" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('custom_objects.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."custom_object_records" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."custom_object_records" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."custom_object_records" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."custom_objects"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."custom_object_fields"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."custom_object_records"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What custom-objects declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_custom_objects"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"custom-objects","level":3,"operations":{"read":"custom_objects.read","write":"custom_objects.write","manage":"custom_objects.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_custom_objects"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_custom_objects"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_211_custom_objects.sql
-- better-supabase module: custom-objects
-- @bsb-block-data custom-objects
-- @bsb-hash sha256:0869695e254e6af815907b524c5c5de96878261ebd3f72d3545d4c1f8a34038c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('custom-objects', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
