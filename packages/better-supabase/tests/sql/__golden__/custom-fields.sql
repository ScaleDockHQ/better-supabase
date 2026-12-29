-- ==== alone: schema supabase/schemas/900_better_supabase_061_custom_fields.sql
-- better-supabase module: custom-fields
-- @bsb-block custom-fields@6 managed
-- @bsb-hash sha256:343df598048d1cd0586c4305d1549ff007e44605eb831ba520cd44593bf28462
-- Field definitions, options and typed values. A sensitive value is readable only with the field's permission. Inline layout stores the definition on the value row.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create or replace function "better_supabase"."bsb_valid_bsn"(value text)
returns boolean
language sql
immutable
strict
parallel safe
set search_path = ''
as $$
  select case
    when value !~ '^[0-9]{9}$' or value = '000000000' then false
    else (
      select sum(substr(value, i, 1)::integer * case when i = 9 then -1 else 10 - i end)
      from generate_series(1, 9) as i
    ) % 11 = 0
  end
$$;
revoke execute on function "better_supabase"."bsb_valid_bsn"(text) from public, anon;
grant execute on function "better_supabase"."bsb_valid_bsn"(text) to authenticated, service_role;
create or replace function "better_supabase"."bsb_valid_iban"(value text)
returns boolean
language sql
immutable
strict
parallel safe
set search_path = ''
as $$
  select case
    when value !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$' then false
    else (
      select string_agg(case when ascii(c.ch) between 65 and 90 then (ascii(c.ch) - 55)::text else c.ch end, '' order by c.n)
      from regexp_split_to_table(substr(value, 5) || substr(value, 1, 4), '') with ordinality as c(ch, n)
    )::numeric % 97 = 1
  end
$$;
revoke execute on function "better_supabase"."bsb_valid_iban"(text) from public, anon;
grant execute on function "better_supabase"."bsb_valid_iban"(text) to authenticated, service_role;
-- A sensitive value is returned only when the caller holds the field's
-- permission, or custom_fields.sensitive.read when the field names none.
create table "better_supabase"."field_definitions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "entity" text not null,
  "key" text not null,
  "label" text not null,
  "type" text not null,
  "required" boolean not null default false,
  "sensitive" boolean not null default false,
  "permission" text,
  "encrypted" boolean not null default false,
  "pack" text,
  "pack_version" integer,
  "scope_type" text,
  "scope_id" text,
  "rank" text collate "C" not null default 'V',
  unique ("tenant_id", "entity", "key")
);
alter table "better_supabase"."field_definitions" add constraint "bsb_field_definitions_type"
  check ("type" in ('text', 'number', 'date', 'bool', 'option', 'json', 'email', 'url', 'multi_option', 'user', 'rating', 'currency', 'bsn', 'iban', 'phone_e164'));
alter table "better_supabase"."field_definitions" enable row level security;
revoke all on "better_supabase"."field_definitions" from public, anon, authenticated;
grant select on "better_supabase"."field_definitions" to authenticated;
grant all on "better_supabase"."field_definitions" to service_role;
create table "better_supabase"."field_values" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "definition_id" uuid references "better_supabase"."field_definitions" ("id") on delete cascade,
  "subject_type" text not null,
  "subject_id" text not null,
  "value_text" text,
  "value_number" numeric,
  "value_date" date,
  "value_bool" boolean,
  "option_id" uuid,
  "value_json" jsonb
  , unique ("tenant_id", "subject_type", "subject_id", "definition_id")
);
alter table "better_supabase"."field_values" enable row level security;
revoke all on "better_supabase"."field_values" from public, anon, authenticated;
grant select on "better_supabase"."field_values" to authenticated;
grant all on "better_supabase"."field_values" to service_role;
create index field_values_definition_idx on "better_supabase"."field_values" ("definition_id");
alter table "better_supabase"."field_definitions" add column "archived_at" timestamptz;

create or replace function "better_supabase"."upsert_field_definition"(tenant uuid, entity text, key text, label text, type text, sensitive boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_inserted boolean;
  v_last text;
  v_rank text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', upsert_field_definition.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  select max(d."rank" collate "C") into v_last from "better_supabase"."field_definitions" d
    where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity;
  v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
  if exists (select 1 from "better_supabase"."field_definitions" d
    where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity
      and d."key" = upsert_field_definition.key and d."archived_at" is not null) then
    raise exception 'field is archived; restore it first' using errcode = '55000', hint = 'CUSTOM_FIELD_ARCHIVED';
  end if;
  if not (auth.role() = 'service_role') and not coalesce(upsert_field_definition.sensitive, false) and exists (select 1 from "better_supabase"."field_definitions" d
    where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity
      and d."key" = upsert_field_definition.key and d."sensitive"
      and not coalesce(better_supabase.can('tenant', upsert_field_definition.tenant, coalesce(d."permission", 'custom_fields.read_sensitive')), false)) then
    raise exception 'only a holder of the sensitive permission may make a field not sensitive' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  insert into "better_supabase"."field_definitions" ("tenant_id", "entity", "key", "label", "type", "sensitive", "rank")
  values (upsert_field_definition.tenant, upsert_field_definition.entity, upsert_field_definition.key, upsert_field_definition.label, upsert_field_definition.type, coalesce(upsert_field_definition.sensitive, false), v_rank)
  on conflict ("tenant_id", "entity", "key")
  do update set "label" = excluded."label", "sensitive" = excluded."sensitive"
  returning "id", xmax = 0 into v_id, v_inserted;
  if v_inserted then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "better_supabase"."upsert_field_definition"(uuid, text, text, text, text, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_field_definition"(uuid, text, text, text, text, boolean) to authenticated, service_role;
create or replace function "better_supabase"."get_field_values"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_values jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object('id', v."id", 'text', v."value_text")), '[]'::jsonb)
  into v_values
  from "better_supabase"."field_values" v
  left join "better_supabase"."field_definitions" d on d."id" = v."definition_id"
  where v."tenant_id" = get_field_values.tenant
    and v."subject_type" = get_field_values.subject_type
    and v."subject_id" = get_field_values.subject_id
    and d."scope_type" is null
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', get_field_values.tenant, 'custom_fields.read'), false))
    and (not coalesce(d."sensitive", false)
        or coalesce(better_supabase.can('tenant', v."tenant_id", coalesce(d."permission", 'custom_fields.read_sensitive')), false));
  return v_values;
end;
$$;
revoke execute on function "better_supabase"."get_field_values"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."get_field_values"(uuid, text, text) to authenticated, service_role;

-- Plain custom field values with definition metadata for up to 200 distinct
-- subjects of one type, keyed by subject id. Sensitive and encrypted fields are
-- excluded for every caller.

create or replace function "better_supabase"."get_field_values_for_subjects"(tenant uuid, subject_type text, subject_ids text[])
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ids text[];
  v_values jsonb;
begin
  select coalesce(array_agg(s.id), '{}'::text[]) into v_ids
  from (
    select distinct u as id
    from unnest(coalesce(get_field_values_for_subjects.subject_ids, '{}'::text[])) u
    where u is not null
    limit 201
  ) s;
  if cardinality(v_ids) > 200 then
    raise exception 'at most 200 distinct subject ids per batch' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if cardinality(v_ids) = 0 then
    return '{}'::jsonb;
  end if;
  with requested(id) as (
    select u from unnest(v_ids) u
  ),
  allowed as materialized (
    select req.id
    from requested req
    where auth.role() = 'service_role'
      or coalesce(better_supabase.can('tenant', get_field_values_for_subjects.tenant, 'custom_fields.read'), false)
  ),
  grouped as (
    select
      a.id as subject_id,
      jsonb_agg(
        jsonb_build_object(
          'id', v."id",
          'text', v."value_text",
          'definitionId', d."id",
          'key', d."key",
          'label', d."label",
          'type', d."type",
          'rank', d."rank"
        )
        order by d."rank" collate "C", d."key", v."id"
      ) as items
    from allowed a
    join "better_supabase"."field_values" v
      on v."tenant_id" = get_field_values_for_subjects.tenant
     and v."subject_type" = get_field_values_for_subjects.subject_type
     and v."subject_id" = a.id
    join "better_supabase"."field_definitions" d
      on d."id" = v."definition_id"
     and d."tenant_id" = get_field_values_for_subjects.tenant
     and d."entity" = get_field_values_for_subjects.subject_type
    where not coalesce(d."sensitive", false) and not coalesce(d."encrypted", false)
      and d."scope_type" is null
    group by a.id
  )
  select
    coalesce(jsonb_object_agg(req.id, coalesce(g.items, '[]'::jsonb)), '{}'::jsonb)
  into v_values
  from requested req
  left join grouped g on g.subject_id = req.id;
  return v_values;
end;
$$;
revoke execute on function "better_supabase"."get_field_values_for_subjects"(uuid, text, text[]) from public, anon;
grant execute on function "better_supabase"."get_field_values_for_subjects"(uuid, text, text[]) to authenticated, service_role;
create or replace function "better_supabase"."set_field_value"(tenant uuid, subject_type text, subject_id text, definition uuid, value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', set_field_value.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and d."archived_at" is not null) then
    raise exception 'field is archived; restore it first' using errcode = '55000', hint = 'CUSTOM_FIELD_ARCHIVED';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and not (case d."type" when 'bsn' then "better_supabase"."bsb_valid_bsn"(set_field_value.value) when 'iban' then "better_supabase"."bsb_valid_iban"(set_field_value.value) when 'phone_e164' then set_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and not (d."scope_type" is null)) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_MISMATCH';
  end if;
  insert into "better_supabase"."field_values" ("tenant_id", "definition_id", "subject_type", "subject_id", "value_text")
  values (set_field_value.tenant, set_field_value.definition, set_field_value.subject_type, set_field_value.subject_id, set_field_value.value)
  on conflict ("tenant_id", "subject_type", "subject_id", "definition_id")
  do update set "value_text" = excluded."value_text"
  returning "id" into v_id;
  null;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "better_supabase"."set_field_value"(uuid, text, text, uuid, text) from public, anon;
grant execute on function "better_supabase"."set_field_value"(uuid, text, text, uuid, text) to authenticated, service_role;

-- Changes the value of one field value row. The row's subject and field stay.
create or replace function "better_supabase"."update_field_value"(value_id uuid, value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_type text;
  v_subject text;
  v_definition uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."tenant_id", v."subject_type", v."subject_id", v."definition_id"
  into v_tenant, v_type, v_subject, v_definition
  from "better_supabase"."field_values" v where v."id" = update_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and not (case d."type" when 'bsn' then "better_supabase"."bsb_valid_bsn"(update_field_value.value) when 'iban' then "better_supabase"."bsb_valid_iban"(update_field_value.value) when 'phone_e164' then update_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and not (d."scope_type" is null)) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_MISMATCH';
  end if;
  update "better_supabase"."field_values" set "value_text" = update_field_value.value
  where "id" = update_field_value.value_id;
  null;
  return jsonb_build_object('id', update_field_value.value_id);
end;
$$;
revoke execute on function "better_supabase"."update_field_value"(uuid, text) from public, anon;
grant execute on function "better_supabase"."update_field_value"(uuid, text) to authenticated, service_role;

-- Removes one field value.
create or replace function "better_supabase"."delete_field_value"(value_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_type text;
  v_subject text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."tenant_id", v."subject_type", v."subject_id"
  into v_tenant, v_type, v_subject
  from "better_supabase"."field_values" v where v."id" = delete_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to delete this field value' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to delete fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  delete from "better_supabase"."field_values" where "id" = delete_field_value.value_id;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_field_value"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_field_value"(uuid) to authenticated, service_role;

-- Archives a field: it leaves list_field_definitions and upsert_field_definition and set_field_value refuse it. Its values stay and stay readable. Needs the manage key; archiving an archived field returns it unchanged.
create or replace function "better_supabase"."archive_field_definition"(definition uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_archived timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id", "archived_at" into v_tenant, v_archived from "better_supabase"."field_definitions" where "id" = archive_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (v_archived is not null) = true then
    return jsonb_build_object('id', archive_field_definition.definition, 'archivedAt', v_archived);
  end if;
  update "better_supabase"."field_definitions" set "archived_at" = now() where "id" = archive_field_definition.definition
  returning "archived_at" into v_archived;
  null;
  return jsonb_build_object('id', archive_field_definition.definition, 'archivedAt', v_archived);
end;
$$;
revoke execute on function "better_supabase"."archive_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_field_definition"(uuid) to authenticated, service_role;

-- Restores an archived field. Needs the manage key; restoring one that is not archived returns it unchanged.
create or replace function "better_supabase"."restore_field_definition"(definition uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_archived timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id", "archived_at" into v_tenant, v_archived from "better_supabase"."field_definitions" where "id" = restore_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (v_archived is not null) = false then
    return jsonb_build_object('id', restore_field_definition.definition, 'archivedAt', v_archived);
  end if;
  update "better_supabase"."field_definitions" set "archived_at" = null where "id" = restore_field_definition.definition
  returning "archived_at" into v_archived;
  null;
  return jsonb_build_object('id', restore_field_definition.definition, 'archivedAt', v_archived);
end;
$$;
revoke execute on function "better_supabase"."restore_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_field_definition"(uuid) to authenticated, service_role;

-- Deletes a field for good with every value stored under it; archive keeps
-- them. Needs 'custom_fields.manage', which falls back to the manage key.

create or replace function "better_supabase"."purge_field_definition"(definition uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id" into v_tenant from "better_supabase"."field_definitions" where "id" = purge_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to purge custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  delete from "better_supabase"."field_definitions" where "id" = purge_field_definition.definition;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."purge_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."purge_field_definition"(uuid) to authenticated, service_role;


-- The definitions of one entity in display order. Archived fields stay out
-- unless include_archived is true.

create or replace function "better_supabase"."list_field_definitions"(tenant uuid, entity text, include_archived boolean default false)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) order by d."rank" collate "C", d."key"), '[]'::jsonb)
  from "better_supabase"."field_definitions" d
  where d."tenant_id" = list_field_definitions.tenant
    and d."entity" = list_field_definitions.entity
    and (coalesce(list_field_definitions.include_archived, false) or d."archived_at" is null)
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_field_definitions.tenant, 'custom_fields.read'), false))
$$;
revoke execute on function "better_supabase"."list_field_definitions"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."list_field_definitions"(uuid, text, boolean) to authenticated, service_role;

-- One entity's definitions as a keyset page in display order (ADR 1077).
-- filters is { entity, type (each a value or a list), sensitive (true keeps
-- sensitive fields), archived (true adds archived fields), search (key,
-- label), sort (key, label, type${rank === "" ? "" : ", rank"}), direction, facet, count, limit, after,
-- paged, total, totalCap }.
create or replace function "better_supabase"."page_field_definitions"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_field_definitions.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', page_field_definitions.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('entity', 'type') then
      raise exception 'facet is one of entity, type' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
    end if;
    with s as (
      select (case v_facet when 'entity' then (d."entity")::text when 'type' then (d."type"::text)::text end) as v
      from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'label', 'type', 'rank') then
    raise exception 'sort is one of key, label, type, rank' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."rank" collate "C", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::text, (v_after ->> 3)::uuid))
      order by d."entity" asc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" > (v_after ->> 2)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" = (v_after ->> 2)::text and d."id" > (v_after ->> 3)::uuid))))
      order by d."entity" desc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by d."entity" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."key" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."key" = (v_after ->> 1)::text and d."id" > (v_after ->> 2)::uuid))))
      order by d."entity" desc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'label' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((lower(d."label"))::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (lower(d."label"), d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(d."label") asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'label' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((lower(d."label"))::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (lower(d."label") <= (v_after ->> 0)::text and ((lower(d."label") < (v_after ->> 0)::text) or (lower(d."label") = (v_after ->> 0)::text and d."id" > (v_after ->> 1)::uuid))))
      order by lower(d."label") desc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'type' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."type"::text)::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."type"::text, d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by d."type"::text asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'type' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."type"::text)::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."type"::text <= (v_after ->> 0)::text and ((d."type"::text < (v_after ->> 0)::text) or (d."type"::text = (v_after ->> 0)::text and d."id" > (v_after ->> 1)::uuid))))
      order by d."type"::text desc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'rank' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."rank" collate "C", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::text, (v_after ->> 3)::uuid))
      order by d."entity" asc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'rank' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" > (v_after ->> 2)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" = (v_after ->> 2)::text and d."id" > (v_after ->> 3)::uuid))))
      order by d."entity" desc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_field_definitions"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_field_definitions"(uuid, jsonb) to authenticated, service_role;

-- One definition the caller may read, or null.
create or replace function "better_supabase"."get_field_definition"(id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."field_definitions"%rowtype;
begin
  select * into v_row from "better_supabase"."field_definitions" d where d."id" = get_field_definition.id;
  if not found then
    return null;
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_fields.read'), false)) then
    return null;
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'entity', v_row."entity",
    'key', v_row."key",
    'label', v_row."label",
    'type', v_row."type",
    'required', v_row."required",
    'sensitive', v_row."sensitive",
    'encrypted', v_row."encrypted",
    'pack', v_row."pack",
    'packVersion', v_row."pack_version",
    'scopeType', v_row."scope_type",
    'scopeId', v_row."scope_id",
    'archivedAt', v_row."archived_at",
    'rank', v_row."rank"
  );
end;
$$;
revoke execute on function "better_supabase"."get_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."get_field_definition"(uuid) to authenticated, service_role;

-- Scopes a field to one parent record, such as one pipeline or one project, so
-- it applies only to the records of that parent. Both arguments null makes it
-- tenant-wide again. The record type must declare the scope type in
-- blocks.custom-fields.options.scopes.
create or replace function "better_supabase"."scope_field_definition"(definition uuid, scope_type text, scope_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_entity text;
  v_before text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select d."tenant_id", d."entity" into v_tenant, v_entity from "better_supabase"."field_definitions" d where d."id" = scope_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (scope_field_definition.scope_type is null) <> (scope_field_definition.scope_id is null) then
    raise exception 'a scope needs both a scope type and a scope id' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
  end if;
  if scope_field_definition.scope_type is not null then
    if btrim(scope_field_definition.scope_id) = '' then
      raise exception 'a scope needs a scope id' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
    end if;
    if not (false) then
      raise exception 'this record type has no scope of that type' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
    end if;
  end if;
  update "better_supabase"."field_definitions" set "scope_type" = scope_field_definition.scope_type, "scope_id" = scope_field_definition.scope_id
  where "id" = scope_field_definition.definition;
  null;
  return jsonb_build_object('id', scope_field_definition.definition);
end;
$$;
revoke execute on function "better_supabase"."scope_field_definition"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."scope_field_definition"(uuid, text, text) to authenticated, service_role;

-- The definitions that apply to one record: the tenant-wide ones of its type
-- and the ones scoped to a parent the record belongs to.
create or replace function "better_supabase"."list_subject_field_definitions"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) order by d."rank" collate "C", d."key"), '[]'::jsonb)
  from "better_supabase"."field_definitions" d
  where d."tenant_id" = list_subject_field_definitions.tenant
    and d."entity" = list_subject_field_definitions.subject_type
    and d."archived_at" is null
    and d."scope_type" is null
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_subject_field_definitions.tenant, 'custom_fields.read'), false))
$$;
revoke execute on function "better_supabase"."list_subject_field_definitions"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_subject_field_definitions"(uuid, text, text) to authenticated, service_role;

-- The ids of the records of one type whose custom fields hold the values in
-- fields ({ <key>: value or list }, every key must match). Sensitive and
-- encrypted fields never match. A list filters on this instead of reading the
-- tables, which only the block's functions can.
create or replace function "better_supabase"."field_filter_subjects"(tenant uuid, subject_type text, fields jsonb)
returns setof text
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_filter_subjects.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if jsonb_typeof(field_filter_subjects.fields) is distinct from 'object' then
    raise exception 'fields is an object of field key to value' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  return query
  select m.subject_id from (
    select y."subject_id" as subject_id, count(distinct f.key) as n
    from jsonb_each(field_filter_subjects.fields) f
    join "better_supabase"."field_definitions" d on d."tenant_id" = field_filter_subjects.tenant
      and d."entity" = field_filter_subjects.subject_type and d."key" = f.key and not d."sensitive" and not coalesce(d."encrypted", false)
    join "better_supabase"."field_values" y on y."definition_id" = d."id"
      and y."tenant_id" = field_filter_subjects.tenant
      and y."subject_type" = field_filter_subjects.subject_type
      and d."scope_type" is null
      and y."value_text" = any(case when jsonb_typeof(f.value) = 'array' then array(select jsonb_array_elements_text(f.value)) else array[f.value #>> '{}'] end)
    group by y."subject_id"
  ) m
  where m.n = (select count(*) from jsonb_each(field_filter_subjects.fields));
end;
$$;
revoke execute on function "better_supabase"."field_filter_subjects"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."field_filter_subjects"(uuid, text, jsonb) to authenticated, service_role;

-- The id of the field a list sorts by, or null when the type has no field with
-- this key that a list may show: a sensitive or encrypted field is never one.
create or replace function "better_supabase"."field_sort_definition"(tenant uuid, subject_type text, key text)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_sort_definition.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  select d."id" into v_id from "better_supabase"."field_definitions" d
  where d."tenant_id" = field_sort_definition.tenant and d."entity" = field_sort_definition.subject_type
    and d."key" = field_sort_definition.key and not d."sensitive" and not coalesce(d."encrypted", false);
  return v_id;
end;
$$;
revoke execute on function "better_supabase"."field_sort_definition"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."field_sort_definition"(uuid, text, text) to authenticated, service_role;

-- One record's value of a field, for a list that sorts by it. It reads one row
-- through the key of tenant, record type, record id and field, and answers
-- null for a sensitive or encrypted field or a caller who may not read fields.
create or replace function "better_supabase"."field_sort_value"(tenant uuid, subject_type text, subject_id text, definition uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select y."value_text" from "better_supabase"."field_values" y
  join "better_supabase"."field_definitions" d on d."id" = y."definition_id"
  where y."tenant_id" = field_sort_value.tenant and y."subject_type" = field_sort_value.subject_type
    and y."subject_id" = field_sort_value.subject_id and y."definition_id" = field_sort_value.definition
    and not d."sensitive" and not coalesce(d."encrypted", false)
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_sort_value.tenant, 'custom_fields.read'), false))
  limit 1
$$;
revoke execute on function "better_supabase"."field_sort_value"(uuid, text, text, uuid) from public, anon;
grant execute on function "better_supabase"."field_sort_value"(uuid, text, text, uuid) to authenticated, service_role;

-- Sets a field's rank key, from rankBetween over its neighbours' keys.
create or replace function "better_supabase"."rank_field_definition"(definition uuid, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_field_definition.rank is null or rank_field_definition.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'CUSTOM_FIELD_RANK_INVALID';
  end if;
  select "tenant_id" into v_tenant from "better_supabase"."field_definitions" where "id" = rank_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  update "better_supabase"."field_definitions" set "rank" = rank_field_definition.rank where "id" = rank_field_definition.definition;
  return true;
end;
$$;
revoke execute on function "better_supabase"."rank_field_definition"(uuid, text) from public, anon;
grant execute on function "better_supabase"."rank_field_definition"(uuid, text) to authenticated, service_role;

-- Installs a field pack (apiVersion 1): { key, version, subjects: { <type>:
-- [{ key, label, type, required?, sensitive?, permission? }] } }. A definition
-- is matched by (pack, key), so a second install changes nothing.
create or replace function "better_supabase"."install_field_pack"(tenant uuid, pack jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := install_field_pack.pack ->> 'key';
  v_version integer;
  v_entity text;
  v_fields jsonb;
  v_field jsonb;
  v_field_key text;
  v_label text;
  v_type text;
  v_required boolean;
  v_sensitive boolean;
  v_permission text;
  v_row record;
  v_id uuid;
  v_last text;
  v_rank text;
  v_created integer := 0;
  v_updated integer := 0;
  v_unchanged integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', install_field_pack.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if jsonb_typeof(install_field_pack.pack) is distinct from 'object' or install_field_pack.pack ->> 'apiVersion' is distinct from '1' then
    raise exception 'a field pack is an object with apiVersion 1' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_.-]{0,62}$' then
    raise exception 'a field pack needs a key in lower case' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  begin
    v_version := (install_field_pack.pack ->> 'version')::integer;
  exception when invalid_text_representation or numeric_value_out_of_range then
    v_version := null;
  end;
  if v_version is null or v_version < 1 then
    raise exception 'a field pack needs a version of 1 or more' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  if jsonb_typeof(install_field_pack.pack -> 'subjects') is distinct from 'object' then
    raise exception 'a field pack needs subjects: { <type>: fields }' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;

  for v_entity, v_fields in select s.key, s.value from jsonb_each(install_field_pack.pack -> 'subjects') s order by s.key loop
    
    if jsonb_typeof(v_fields) is distinct from 'array' then
      raise exception 'the fields of a subject type are a list' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
    end if;
    for v_field in select f.value from jsonb_array_elements(v_fields) f loop
      if jsonb_typeof(v_field) is distinct from 'object' then
        raise exception 'a field is an object of key, label and type' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      v_field_key := v_field ->> 'key';
      v_label := v_field ->> 'label';
      v_type := v_field ->> 'type';
      v_permission := nullif(v_field ->> 'permission', '');
      if v_field_key is null or v_field_key !~ '^[a-z][a-z0-9_.-]{0,62}$' or v_label is null or btrim(v_label) = '' then
        raise exception 'a field needs a key in lower case and a label' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      if v_type is null or v_type not in ('text', 'number', 'date', 'bool', 'option', 'json', 'email', 'url', 'multi_option', 'user', 'rating', 'currency', 'bsn', 'iban', 'phone_e164') then
        raise exception 'a field needs one of the custom field types' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      if (v_field ? 'required' and jsonb_typeof(v_field -> 'required') <> 'boolean') or (v_field ? 'sensitive' and jsonb_typeof(v_field -> 'sensitive') <> 'boolean') then
        raise exception 'required and sensitive are booleans' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      v_required := coalesce((v_field ->> 'required')::boolean, false);
      v_sensitive := coalesce((v_field ->> 'sensitive')::boolean, false);

      select d."id" as id, d."pack" as pack, d."pack_version" as version, d."label" as label, d."type" as type,
        d."required" as required, d."sensitive" as sensitive, d."permission" as permission
      into v_row
      from "better_supabase"."field_definitions" d
      where d."tenant_id" = install_field_pack.tenant and d."entity" = v_entity and d."key" = v_field_key;

      if not found then
        select max(d."rank" collate "C") into v_last from "better_supabase"."field_definitions" d
        where d."tenant_id" = install_field_pack.tenant and d."entity" = v_entity;
        v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
        insert into "better_supabase"."field_definitions" ("tenant_id", "entity", "key", "label", "type", "required", "sensitive", "permission", "pack", "pack_version", "rank")
        values (install_field_pack.tenant, v_entity, v_field_key, v_label, v_type, v_required, v_sensitive, v_permission, v_key, v_version, v_rank)
        returning "id" into v_id;
        v_created := v_created + 1;
        null;
      elsif v_row.pack is distinct from v_key then
        raise exception 'the field already exists and doesn''t belong to this pack' using errcode = '23505', hint = 'CUSTOM_FIELD_PACK_CONFLICT';
      elsif v_row.label = v_label and v_row.type = v_type and v_row.required = v_required and v_row.sensitive = v_sensitive
        and v_row.permission is not distinct from v_permission and v_row.version is not distinct from v_version then
        v_unchanged := v_unchanged + 1;
      else
        update "better_supabase"."field_definitions" set "label" = v_label, "type" = v_type, "required" = v_required, "sensitive" = v_sensitive,
          "permission" = v_permission, "pack_version" = v_version
        where "id" = v_row.id;
        v_updated := v_updated + 1;
        null;
      end if;
    end loop;
  end loop;
  return jsonb_build_object('pack', v_key, 'version', v_version, 'created', v_created, 'updated', v_updated, 'unchanged', v_unchanged);
end;
$$;
revoke execute on function "better_supabase"."install_field_pack"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."install_field_pack"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."field_definitions" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."field_definitions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."field_definitions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."field_definitions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."field_values" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."field_values" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."field_values" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."field_values" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What custom-fields declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_custom_fields"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"custom-fields","level":3,"operations":{"manage":"custom_fields.manage","read":"custom_fields.read","sensitive":"custom_fields.read_sensitive"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_custom_fields"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_custom_fields"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_061_custom_fields.sql
-- better-supabase module: custom-fields
-- @bsb-block-data custom-fields
-- @bsb-hash sha256:f7d12d0b0287e6c1c7a3759db1eedc75045691767e9b49c4425f0f8caf23375c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('custom-fields', 6, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_061_custom_fields.sql
-- better-supabase module: custom-fields
-- @bsb-block custom-fields@6 managed
-- @bsb-hash sha256:e2b1424fba21c70243851e1f0eaf2b236831e767d689ac8957d556719490f932
-- Field definitions, options and typed values. A sensitive value is readable only with the field's permission. Inline layout stores the definition on the value row.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create or replace function "better_supabase"."bsb_valid_bsn"(value text)
returns boolean
language sql
immutable
strict
parallel safe
set search_path = ''
as $$
  select case
    when value !~ '^[0-9]{9}$' or value = '000000000' then false
    else (
      select sum(substr(value, i, 1)::integer * case when i = 9 then -1 else 10 - i end)
      from generate_series(1, 9) as i
    ) % 11 = 0
  end
$$;
revoke execute on function "better_supabase"."bsb_valid_bsn"(text) from public, anon;
grant execute on function "better_supabase"."bsb_valid_bsn"(text) to authenticated, service_role;
create or replace function "better_supabase"."bsb_valid_iban"(value text)
returns boolean
language sql
immutable
strict
parallel safe
set search_path = ''
as $$
  select case
    when value !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$' then false
    else (
      select string_agg(case when ascii(c.ch) between 65 and 90 then (ascii(c.ch) - 55)::text else c.ch end, '' order by c.n)
      from regexp_split_to_table(substr(value, 5) || substr(value, 1, 4), '') with ordinality as c(ch, n)
    )::numeric % 97 = 1
  end
$$;
revoke execute on function "better_supabase"."bsb_valid_iban"(text) from public, anon;
grant execute on function "better_supabase"."bsb_valid_iban"(text) to authenticated, service_role;
-- A sensitive value is returned only when the caller holds the field's
-- permission, or custom_fields.sensitive.read when the field names none.
create table "better_supabase"."field_definitions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "entity" text not null,
  "key" text not null,
  "label" text not null,
  "type" text not null,
  "required" boolean not null default false,
  "sensitive" boolean not null default false,
  "permission" text,
  "encrypted" boolean not null default false,
  "pack" text,
  "pack_version" integer,
  "scope_type" text,
  "scope_id" text,
  "rank" text collate "C" not null default 'V',
  unique ("tenant_id", "entity", "key")
);
alter table "better_supabase"."field_definitions" add constraint "bsb_field_definitions_type"
  check ("type" in ('text', 'number', 'date', 'bool', 'option', 'json', 'email', 'url', 'multi_option', 'user', 'rating', 'currency', 'bsn', 'iban', 'phone_e164'));
alter table "better_supabase"."field_definitions" enable row level security;
revoke all on "better_supabase"."field_definitions" from public, anon, authenticated;
grant select on "better_supabase"."field_definitions" to authenticated;
grant all on "better_supabase"."field_definitions" to service_role;
create table "better_supabase"."field_values" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "definition_id" uuid references "better_supabase"."field_definitions" ("id") on delete cascade,
  "subject_type" text not null,
  "subject_id" text not null,
  "value_text" text,
  "value_number" numeric,
  "value_date" date,
  "value_bool" boolean,
  "option_id" uuid,
  "value_json" jsonb
  
);
alter table "better_supabase"."field_values" enable row level security;
revoke all on "better_supabase"."field_values" from public, anon, authenticated;
grant select on "better_supabase"."field_values" to authenticated;
grant all on "better_supabase"."field_values" to service_role;
create index field_values_definition_idx on "better_supabase"."field_values" ("definition_id");
alter table "better_supabase"."field_definitions" add column "archived_at" timestamptz;

create or replace function "better_supabase"."upsert_field_definition"(tenant uuid, entity text, key text, label text, type text, sensitive boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_inserted boolean;
  v_last text;
  v_rank text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', upsert_field_definition.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  select max(d."rank" collate "C") into v_last from "better_supabase"."field_definitions" d
    where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity;
  v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
  if exists (select 1 from "better_supabase"."field_definitions" d
    where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity
      and d."key" = upsert_field_definition.key and d."archived_at" is not null) then
    raise exception 'field is archived; restore it first' using errcode = '55000', hint = 'CUSTOM_FIELD_ARCHIVED';
  end if;
  if not (auth.role() = 'service_role') and not coalesce(upsert_field_definition.sensitive, false) and exists (select 1 from "better_supabase"."field_definitions" d
    where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity
      and d."key" = upsert_field_definition.key and d."sensitive"
      and not coalesce(better_supabase.can('tenant', upsert_field_definition.tenant, coalesce(d."permission", 'custom_fields.read_sensitive')), false)) then
    raise exception 'only a holder of the sensitive permission may make a field not sensitive' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  insert into "better_supabase"."field_definitions" ("tenant_id", "entity", "key", "label", "type", "sensitive", "rank")
  values (upsert_field_definition.tenant, upsert_field_definition.entity, upsert_field_definition.key, upsert_field_definition.label, upsert_field_definition.type, coalesce(upsert_field_definition.sensitive, false), v_rank)
  on conflict ("tenant_id", "entity", "key")
  do update set "label" = excluded."label", "sensitive" = excluded."sensitive"
  returning "id", xmax = 0 into v_id, v_inserted;
  if v_inserted then
    perform "better_supabase".emit_event('field_definition.created', jsonb_build_object('organizationId', upsert_field_definition.tenant, 'id', v_id, 'entity', upsert_field_definition.entity), 'custom-fields/' || coalesce(v_id::text, upsert_field_definition.key), (upsert_field_definition.tenant)::text, null, 'better-supabase/custom-fields');
  else
    perform "better_supabase".emit_event('field_definition.updated', jsonb_build_object('organizationId', upsert_field_definition.tenant, 'id', v_id, 'entity', upsert_field_definition.entity), 'custom-fields/' || coalesce(v_id::text, upsert_field_definition.key), (upsert_field_definition.tenant)::text, null, 'better-supabase/custom-fields');
  end if;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "better_supabase"."upsert_field_definition"(uuid, text, text, text, text, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_field_definition"(uuid, text, text, text, text, boolean) to authenticated, service_role;
create or replace function "better_supabase"."get_field_values"(tenant uuid, subject_type text, subject_id text, legal_entity uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_values jsonb;
  v_key text;
begin
  v_key := "better_supabase"."field_key"('tenant:' || get_field_values.tenant::text, false);
  select coalesce(jsonb_agg(jsonb_build_object('id', v."id", 'text', case when coalesce(d."encrypted", false) then "better_supabase"."field_open"(v_key, v."value_text") else v."value_text" end)), '[]'::jsonb)
  into v_values
  from (select distinct on (x."definition_id") x.* from "better_supabase"."field_values" x
    where x."tenant_id" = get_field_values.tenant
      and x."subject_type" = get_field_values.subject_type
      and x."subject_id" = get_field_values.subject_id
      and (x.legal_entity_id is null or x.legal_entity_id = get_field_values.legal_entity)
    order by x."definition_id", x.legal_entity_id nulls last) v
  left join "better_supabase"."field_definitions" d on d."id" = v."definition_id"
  where v."tenant_id" = get_field_values.tenant
    and v."subject_type" = get_field_values.subject_type
    and v."subject_id" = get_field_values.subject_id
    and d."scope_type" is null
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', get_field_values.tenant, 'custom_fields.read'), false))
    and (not coalesce(d."sensitive", false)
        or coalesce(better_supabase.can('tenant', v."tenant_id", coalesce(d."permission", 'custom_fields.read_sensitive')), false));
  return v_values;
end;
$$;
revoke execute on function "better_supabase"."get_field_values"(uuid, text, text, uuid) from public, anon;
grant execute on function "better_supabase"."get_field_values"(uuid, text, text, uuid) to authenticated, service_role;

-- Plain custom field values with definition metadata for up to 200 distinct
-- subjects of one type, keyed by subject id. Sensitive and encrypted fields are
-- excluded for every caller.

create or replace function "better_supabase"."get_field_values_for_subjects"(tenant uuid, subject_type text, subject_ids text[], legal_entity uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ids text[];
  v_values jsonb;
begin
  select coalesce(array_agg(s.id), '{}'::text[]) into v_ids
  from (
    select distinct u as id
    from unnest(coalesce(get_field_values_for_subjects.subject_ids, '{}'::text[])) u
    where u is not null
    limit 201
  ) s;
  if cardinality(v_ids) > 200 then
    raise exception 'at most 200 distinct subject ids per batch' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if cardinality(v_ids) = 0 then
    return '{}'::jsonb;
  end if;
  with requested(id) as (
    select u from unnest(v_ids) u
  ),
  allowed as materialized (
    select req.id
    from requested req
    where auth.role() = 'service_role'
      or coalesce(better_supabase.can('tenant', get_field_values_for_subjects.tenant, 'custom_fields.read'), false)
  ),
  grouped as (
    select
      a.id as subject_id,
      jsonb_agg(
        jsonb_build_object(
          'id', v."id",
          'text', v."value_text",
          'definitionId', d."id",
          'key', d."key",
          'label', d."label",
          'type', d."type",
          'rank', d."rank"
        )
        order by d."rank" collate "C", d."key", v."id"
      ) as items
    from (
      select distinct on (x."subject_id", x."definition_id") x.*
      from allowed a_le
      join "better_supabase"."field_values" x
        on x."tenant_id" = get_field_values_for_subjects.tenant
       and x."subject_type" = get_field_values_for_subjects.subject_type
       and x."subject_id" = a_le.id
      where x.legal_entity_id is null
         or x.legal_entity_id = get_field_values_for_subjects.legal_entity
      order by x."subject_id", x."definition_id", x.legal_entity_id nulls last
    ) v
    join allowed a on a.id = v."subject_id"
    join "better_supabase"."field_definitions" d
      on d."id" = v."definition_id"
     and d."tenant_id" = get_field_values_for_subjects.tenant
     and d."entity" = get_field_values_for_subjects.subject_type
    where not coalesce(d."sensitive", false) and not coalesce(d."encrypted", false)
      and d."scope_type" is null
    group by a.id
  )
  select
    coalesce(jsonb_object_agg(req.id, coalesce(g.items, '[]'::jsonb)), '{}'::jsonb)
  into v_values
  from requested req
  left join grouped g on g.subject_id = req.id;
  return v_values;
end;
$$;
revoke execute on function "better_supabase"."get_field_values_for_subjects"(uuid, text, text[], uuid) from public, anon;
grant execute on function "better_supabase"."get_field_values_for_subjects"(uuid, text, text[], uuid) to authenticated, service_role;
create or replace function "better_supabase"."set_field_value"(tenant uuid, subject_type text, subject_id text, definition uuid, value text, legal_entity uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', set_field_value.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and d."archived_at" is not null) then
    raise exception 'field is archived; restore it first' using errcode = '55000', hint = 'CUSTOM_FIELD_ARCHIVED';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and not (case d."type" when 'bsn' then "better_supabase"."bsb_valid_bsn"(set_field_value.value) when 'iban' then "better_supabase"."bsb_valid_iban"(set_field_value.value) when 'phone_e164' then set_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and not (d."scope_type" is null)) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_MISMATCH';
  end if;
  insert into "better_supabase"."field_values" ("tenant_id", "definition_id", "subject_type", "subject_id", "value_text", legal_entity_id)
  values (set_field_value.tenant, set_field_value.definition, set_field_value.subject_type, set_field_value.subject_id, case when exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and d."encrypted") then "better_supabase"."field_encrypt"('tenant:' || set_field_value.tenant::text, set_field_value.value) else set_field_value.value end, set_field_value.legal_entity)
  on conflict ("tenant_id", "subject_type", "subject_id", "definition_id", (coalesce(legal_entity_id, '00000000-0000-0000-0000-000000000000'::uuid)))
  do update set "value_text" = excluded."value_text"
  returning "id" into v_id;
  perform "better_supabase".emit_event('field_value.set', jsonb_build_object('organizationId', set_field_value.tenant, 'id', v_id, 'subjectType', set_field_value.subject_type, 'subjectId', set_field_value.subject_id), 'field-values/' || v_id::text, (set_field_value.tenant)::text, null, 'better-supabase/custom-fields');
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "better_supabase"."set_field_value"(uuid, text, text, uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."set_field_value"(uuid, text, text, uuid, text, uuid) to authenticated, service_role;

-- Changes the value of one field value row. The row's subject and field stay.
create or replace function "better_supabase"."update_field_value"(value_id uuid, value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_type text;
  v_subject text;
  v_definition uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."tenant_id", v."subject_type", v."subject_id", v."definition_id"
  into v_tenant, v_type, v_subject, v_definition
  from "better_supabase"."field_values" v where v."id" = update_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and not (case d."type" when 'bsn' then "better_supabase"."bsb_valid_bsn"(update_field_value.value) when 'iban' then "better_supabase"."bsb_valid_iban"(update_field_value.value) when 'phone_e164' then update_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and not (d."scope_type" is null)) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_MISMATCH';
  end if;
  update "better_supabase"."field_values" set "value_text" = case when exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and d."encrypted") then "better_supabase"."field_encrypt"('tenant:' || v_tenant::text, update_field_value.value) else update_field_value.value end
  where "id" = update_field_value.value_id;
  perform "better_supabase".emit_event('field_value.set', jsonb_build_object('organizationId', v_tenant, 'id', update_field_value.value_id, 'subjectType', v_type, 'subjectId', v_subject), 'field-values/' || update_field_value.value_id::text, (v_tenant)::text, null, 'better-supabase/custom-fields');
  return jsonb_build_object('id', update_field_value.value_id);
end;
$$;
revoke execute on function "better_supabase"."update_field_value"(uuid, text) from public, anon;
grant execute on function "better_supabase"."update_field_value"(uuid, text) to authenticated, service_role;

-- Removes one field value.
create or replace function "better_supabase"."delete_field_value"(value_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_type text;
  v_subject text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."tenant_id", v."subject_type", v."subject_id"
  into v_tenant, v_type, v_subject
  from "better_supabase"."field_values" v where v."id" = delete_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to delete this field value' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to delete fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  delete from "better_supabase"."field_values" where "id" = delete_field_value.value_id;
  perform "better_supabase".emit_event('field_value.deleted', jsonb_build_object('organizationId', v_tenant, 'id', delete_field_value.value_id, 'subjectType', v_type, 'subjectId', v_subject), 'field-values/' || delete_field_value.value_id::text, (v_tenant)::text, null, 'better-supabase/custom-fields');
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_field_value"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_field_value"(uuid) to authenticated, service_role;

-- Archives a field: it leaves list_field_definitions and upsert_field_definition and set_field_value refuse it. Its values stay and stay readable. Needs the manage key; archiving an archived field returns it unchanged.
create or replace function "better_supabase"."archive_field_definition"(definition uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_archived timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id", "archived_at" into v_tenant, v_archived from "better_supabase"."field_definitions" where "id" = archive_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (v_archived is not null) = true then
    return jsonb_build_object('id', archive_field_definition.definition, 'archivedAt', v_archived);
  end if;
  update "better_supabase"."field_definitions" set "archived_at" = now() where "id" = archive_field_definition.definition
  returning "archived_at" into v_archived;
  perform "better_supabase".emit_event('field_definition.archived', jsonb_build_object('organizationId', v_tenant, 'id', archive_field_definition.definition), 'custom-fields/' || archive_field_definition.definition::text, (v_tenant)::text, null, 'better-supabase/custom-fields');
  return jsonb_build_object('id', archive_field_definition.definition, 'archivedAt', v_archived);
end;
$$;
revoke execute on function "better_supabase"."archive_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_field_definition"(uuid) to authenticated, service_role;

-- Restores an archived field. Needs the manage key; restoring one that is not archived returns it unchanged.
create or replace function "better_supabase"."restore_field_definition"(definition uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_archived timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id", "archived_at" into v_tenant, v_archived from "better_supabase"."field_definitions" where "id" = restore_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (v_archived is not null) = false then
    return jsonb_build_object('id', restore_field_definition.definition, 'archivedAt', v_archived);
  end if;
  update "better_supabase"."field_definitions" set "archived_at" = null where "id" = restore_field_definition.definition
  returning "archived_at" into v_archived;
  perform "better_supabase".emit_event('field_definition.restored', jsonb_build_object('organizationId', v_tenant, 'id', restore_field_definition.definition), 'custom-fields/' || restore_field_definition.definition::text, (v_tenant)::text, null, 'better-supabase/custom-fields');
  return jsonb_build_object('id', restore_field_definition.definition, 'archivedAt', v_archived);
end;
$$;
revoke execute on function "better_supabase"."restore_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_field_definition"(uuid) to authenticated, service_role;

-- Deletes a field for good with every value stored under it; archive keeps
-- them. Needs 'custom_fields.manage', which falls back to the manage key.

create or replace function "better_supabase"."purge_field_definition"(definition uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id" into v_tenant from "better_supabase"."field_definitions" where "id" = purge_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to purge custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  delete from "better_supabase"."field_definitions" where "id" = purge_field_definition.definition;
  perform "better_supabase".emit_event('field_definition.purged', jsonb_build_object('organizationId', v_tenant, 'id', purge_field_definition.definition), 'custom-fields/' || purge_field_definition.definition::text, (v_tenant)::text, null, 'better-supabase/custom-fields');
  return true;
end;
$$;
revoke execute on function "better_supabase"."purge_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."purge_field_definition"(uuid) to authenticated, service_role;


-- The definitions of one entity in display order. Archived fields stay out
-- unless include_archived is true.

create or replace function "better_supabase"."list_field_definitions"(tenant uuid, entity text, include_archived boolean default false)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) order by d."rank" collate "C", d."key"), '[]'::jsonb)
  from "better_supabase"."field_definitions" d
  where d."tenant_id" = list_field_definitions.tenant
    and d."entity" = list_field_definitions.entity
    and (coalesce(list_field_definitions.include_archived, false) or d."archived_at" is null)
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_field_definitions.tenant, 'custom_fields.read'), false))
$$;
revoke execute on function "better_supabase"."list_field_definitions"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."list_field_definitions"(uuid, text, boolean) to authenticated, service_role;

-- One entity's definitions as a keyset page in display order (ADR 1077).
-- filters is { entity, type (each a value or a list), sensitive (true keeps
-- sensitive fields), archived (true adds archived fields), search (key,
-- label), sort (key, label, type${rank === "" ? "" : ", rank"}), direction, facet, count, limit, after,
-- paged, total, totalCap }.
create or replace function "better_supabase"."page_field_definitions"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_field_definitions.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', page_field_definitions.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('entity', 'type') then
      raise exception 'facet is one of entity, type' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
    end if;
    with s as (
      select (case v_facet when 'entity' then (d."entity")::text when 'type' then (d."type"::text)::text end) as v
      from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'label', 'type', 'rank') then
    raise exception 'sort is one of key, label, type, rank' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."rank" collate "C", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::text, (v_after ->> 3)::uuid))
      order by d."entity" asc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" > (v_after ->> 2)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" = (v_after ->> 2)::text and d."id" > (v_after ->> 3)::uuid))))
      order by d."entity" desc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by d."entity" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."key" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."key" = (v_after ->> 1)::text and d."id" > (v_after ->> 2)::uuid))))
      order by d."entity" desc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'label' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((lower(d."label"))::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (lower(d."label"), d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(d."label") asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'label' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((lower(d."label"))::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (lower(d."label") <= (v_after ->> 0)::text and ((lower(d."label") < (v_after ->> 0)::text) or (lower(d."label") = (v_after ->> 0)::text and d."id" > (v_after ->> 1)::uuid))))
      order by lower(d."label") desc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'type' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."type"::text)::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."type"::text, d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by d."type"::text asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'type' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."type"::text)::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."type"::text <= (v_after ->> 0)::text and ((d."type"::text < (v_after ->> 0)::text) or (d."type"::text = (v_after ->> 0)::text and d."id" > (v_after ->> 1)::uuid))))
      order by d."type"::text desc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'rank' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."rank" collate "C", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::text, (v_after ->> 3)::uuid))
      order by d."entity" asc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'rank' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" > (v_after ->> 2)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" = (v_after ->> 2)::text and d."id" > (v_after ->> 3)::uuid))))
      order by d."entity" desc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_field_definitions"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_field_definitions"(uuid, jsonb) to authenticated, service_role;

-- One definition the caller may read, or null.
create or replace function "better_supabase"."get_field_definition"(id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."field_definitions"%rowtype;
begin
  select * into v_row from "better_supabase"."field_definitions" d where d."id" = get_field_definition.id;
  if not found then
    return null;
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_fields.read'), false)) then
    return null;
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'entity', v_row."entity",
    'key', v_row."key",
    'label', v_row."label",
    'type', v_row."type",
    'required', v_row."required",
    'sensitive', v_row."sensitive",
    'encrypted', v_row."encrypted",
    'pack', v_row."pack",
    'packVersion', v_row."pack_version",
    'scopeType', v_row."scope_type",
    'scopeId', v_row."scope_id",
    'archivedAt', v_row."archived_at",
    'rank', v_row."rank"
  );
end;
$$;
revoke execute on function "better_supabase"."get_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."get_field_definition"(uuid) to authenticated, service_role;

-- Scopes a field to one parent record, such as one pipeline or one project, so
-- it applies only to the records of that parent. Both arguments null makes it
-- tenant-wide again. The record type must declare the scope type in
-- blocks.custom-fields.options.scopes.
create or replace function "better_supabase"."scope_field_definition"(definition uuid, scope_type text, scope_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_entity text;
  v_before text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select d."tenant_id", d."entity" into v_tenant, v_entity from "better_supabase"."field_definitions" d where d."id" = scope_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (scope_field_definition.scope_type is null) <> (scope_field_definition.scope_id is null) then
    raise exception 'a scope needs both a scope type and a scope id' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
  end if;
  if scope_field_definition.scope_type is not null then
    if btrim(scope_field_definition.scope_id) = '' then
      raise exception 'a scope needs a scope id' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
    end if;
    if not (false) then
      raise exception 'this record type has no scope of that type' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
    end if;
  end if;
  update "better_supabase"."field_definitions" set "scope_type" = scope_field_definition.scope_type, "scope_id" = scope_field_definition.scope_id
  where "id" = scope_field_definition.definition;
  perform "better_supabase".emit_event('field_definition.updated', jsonb_build_object('organizationId', v_tenant, 'id', scope_field_definition.definition, 'entity', v_entity), 'custom-fields/' || scope_field_definition.definition::text, (v_tenant)::text, null, 'better-supabase/custom-fields');
  return jsonb_build_object('id', scope_field_definition.definition);
end;
$$;
revoke execute on function "better_supabase"."scope_field_definition"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."scope_field_definition"(uuid, text, text) to authenticated, service_role;

-- The definitions that apply to one record: the tenant-wide ones of its type
-- and the ones scoped to a parent the record belongs to.
create or replace function "better_supabase"."list_subject_field_definitions"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) order by d."rank" collate "C", d."key"), '[]'::jsonb)
  from "better_supabase"."field_definitions" d
  where d."tenant_id" = list_subject_field_definitions.tenant
    and d."entity" = list_subject_field_definitions.subject_type
    and d."archived_at" is null
    and d."scope_type" is null
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_subject_field_definitions.tenant, 'custom_fields.read'), false))
$$;
revoke execute on function "better_supabase"."list_subject_field_definitions"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_subject_field_definitions"(uuid, text, text) to authenticated, service_role;

-- The ids of the records of one type whose custom fields hold the values in
-- fields ({ <key>: value or list }, every key must match). Sensitive and
-- encrypted fields never match. A list filters on this instead of reading the
-- tables, which only the block's functions can.
create or replace function "better_supabase"."field_filter_subjects"(tenant uuid, subject_type text, fields jsonb)
returns setof text
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_filter_subjects.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if jsonb_typeof(field_filter_subjects.fields) is distinct from 'object' then
    raise exception 'fields is an object of field key to value' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  return query
  select m.subject_id from (
    select y."subject_id" as subject_id, count(distinct f.key) as n
    from jsonb_each(field_filter_subjects.fields) f
    join "better_supabase"."field_definitions" d on d."tenant_id" = field_filter_subjects.tenant
      and d."entity" = field_filter_subjects.subject_type and d."key" = f.key and not d."sensitive" and not coalesce(d."encrypted", false)
    join "better_supabase"."field_values" y on y."definition_id" = d."id"
      and y."tenant_id" = field_filter_subjects.tenant
      and y."subject_type" = field_filter_subjects.subject_type
      and d."scope_type" is null
      and y."value_text" = any(case when jsonb_typeof(f.value) = 'array' then array(select jsonb_array_elements_text(f.value)) else array[f.value #>> '{}'] end)
    group by y."subject_id"
  ) m
  where m.n = (select count(*) from jsonb_each(field_filter_subjects.fields));
end;
$$;
revoke execute on function "better_supabase"."field_filter_subjects"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."field_filter_subjects"(uuid, text, jsonb) to authenticated, service_role;

-- The id of the field a list sorts by, or null when the type has no field with
-- this key that a list may show: a sensitive or encrypted field is never one.
create or replace function "better_supabase"."field_sort_definition"(tenant uuid, subject_type text, key text)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_sort_definition.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  select d."id" into v_id from "better_supabase"."field_definitions" d
  where d."tenant_id" = field_sort_definition.tenant and d."entity" = field_sort_definition.subject_type
    and d."key" = field_sort_definition.key and not d."sensitive" and not coalesce(d."encrypted", false);
  return v_id;
end;
$$;
revoke execute on function "better_supabase"."field_sort_definition"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."field_sort_definition"(uuid, text, text) to authenticated, service_role;

-- One record's value of a field, for a list that sorts by it. It reads one row
-- through the key of tenant, record type, record id and field, and answers
-- null for a sensitive or encrypted field or a caller who may not read fields.
create or replace function "better_supabase"."field_sort_value"(tenant uuid, subject_type text, subject_id text, definition uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select y."value_text" from "better_supabase"."field_values" y
  join "better_supabase"."field_definitions" d on d."id" = y."definition_id"
  where y."tenant_id" = field_sort_value.tenant and y."subject_type" = field_sort_value.subject_type
    and y."subject_id" = field_sort_value.subject_id and y."definition_id" = field_sort_value.definition
    and not d."sensitive" and not coalesce(d."encrypted", false)
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_sort_value.tenant, 'custom_fields.read'), false))
  limit 1
$$;
revoke execute on function "better_supabase"."field_sort_value"(uuid, text, text, uuid) from public, anon;
grant execute on function "better_supabase"."field_sort_value"(uuid, text, text, uuid) to authenticated, service_role;

-- Sets a field's rank key, from rankBetween over its neighbours' keys.
create or replace function "better_supabase"."rank_field_definition"(definition uuid, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_field_definition.rank is null or rank_field_definition.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'CUSTOM_FIELD_RANK_INVALID';
  end if;
  select "tenant_id" into v_tenant from "better_supabase"."field_definitions" where "id" = rank_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  update "better_supabase"."field_definitions" set "rank" = rank_field_definition.rank where "id" = rank_field_definition.definition;
  return true;
end;
$$;
revoke execute on function "better_supabase"."rank_field_definition"(uuid, text) from public, anon;
grant execute on function "better_supabase"."rank_field_definition"(uuid, text) to authenticated, service_role;

-- Encrypts a text field and the values it already has. It can't be undone.
create or replace function "better_supabase"."encrypt_field_definition"(definition uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_type text;
  v_key text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id", "type" into v_tenant, v_type from "better_supabase"."field_definitions" where "id" = encrypt_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if v_type not in ('text', 'email', 'url', 'bsn', 'iban', 'phone_e164') then
    raise exception 'only text fields can be encrypted' using errcode = '22023', hint = 'FIELD_NOT_ENCRYPTABLE';
  end if;
  v_key := "better_supabase"."field_key"('tenant:' || v_tenant::text, true);
  update "better_supabase"."field_definitions" set "encrypted" = true where "id" = encrypt_field_definition.definition;
  update "better_supabase"."field_values" set "value_text" = "better_supabase"."field_seal"(v_key, "value_text")
  where "definition_id" = encrypt_field_definition.definition
    and "value_text" is not null
    and left("value_text", 5) <> 'bsf1:';
  return true;
end;
$$;
revoke execute on function "better_supabase"."encrypt_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."encrypt_field_definition"(uuid) to authenticated, service_role;

-- Installs a field pack (apiVersion 1): { key, version, subjects: { <type>:
-- [{ key, label, type, required?, sensitive?, permission? }] } }. A definition
-- is matched by (pack, key), so a second install changes nothing.
create or replace function "better_supabase"."install_field_pack"(tenant uuid, pack jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := install_field_pack.pack ->> 'key';
  v_version integer;
  v_entity text;
  v_fields jsonb;
  v_field jsonb;
  v_field_key text;
  v_label text;
  v_type text;
  v_required boolean;
  v_sensitive boolean;
  v_permission text;
  v_row record;
  v_id uuid;
  v_last text;
  v_rank text;
  v_created integer := 0;
  v_updated integer := 0;
  v_unchanged integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', install_field_pack.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if jsonb_typeof(install_field_pack.pack) is distinct from 'object' or install_field_pack.pack ->> 'apiVersion' is distinct from '1' then
    raise exception 'a field pack is an object with apiVersion 1' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_.-]{0,62}$' then
    raise exception 'a field pack needs a key in lower case' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  begin
    v_version := (install_field_pack.pack ->> 'version')::integer;
  exception when invalid_text_representation or numeric_value_out_of_range then
    v_version := null;
  end;
  if v_version is null or v_version < 1 then
    raise exception 'a field pack needs a version of 1 or more' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  if jsonb_typeof(install_field_pack.pack -> 'subjects') is distinct from 'object' then
    raise exception 'a field pack needs subjects: { <type>: fields }' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;

  for v_entity, v_fields in select s.key, s.value from jsonb_each(install_field_pack.pack -> 'subjects') s order by s.key loop
    
    if jsonb_typeof(v_fields) is distinct from 'array' then
      raise exception 'the fields of a subject type are a list' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
    end if;
    for v_field in select f.value from jsonb_array_elements(v_fields) f loop
      if jsonb_typeof(v_field) is distinct from 'object' then
        raise exception 'a field is an object of key, label and type' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      v_field_key := v_field ->> 'key';
      v_label := v_field ->> 'label';
      v_type := v_field ->> 'type';
      v_permission := nullif(v_field ->> 'permission', '');
      if v_field_key is null or v_field_key !~ '^[a-z][a-z0-9_.-]{0,62}$' or v_label is null or btrim(v_label) = '' then
        raise exception 'a field needs a key in lower case and a label' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      if v_type is null or v_type not in ('text', 'number', 'date', 'bool', 'option', 'json', 'email', 'url', 'multi_option', 'user', 'rating', 'currency', 'bsn', 'iban', 'phone_e164') then
        raise exception 'a field needs one of the custom field types' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      if (v_field ? 'required' and jsonb_typeof(v_field -> 'required') <> 'boolean') or (v_field ? 'sensitive' and jsonb_typeof(v_field -> 'sensitive') <> 'boolean') then
        raise exception 'required and sensitive are booleans' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      v_required := coalesce((v_field ->> 'required')::boolean, false);
      v_sensitive := coalesce((v_field ->> 'sensitive')::boolean, false);

      select d."id" as id, d."pack" as pack, d."pack_version" as version, d."label" as label, d."type" as type,
        d."required" as required, d."sensitive" as sensitive, d."permission" as permission
      into v_row
      from "better_supabase"."field_definitions" d
      where d."tenant_id" = install_field_pack.tenant and d."entity" = v_entity and d."key" = v_field_key;

      if not found then
        select max(d."rank" collate "C") into v_last from "better_supabase"."field_definitions" d
        where d."tenant_id" = install_field_pack.tenant and d."entity" = v_entity;
        v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
        insert into "better_supabase"."field_definitions" ("tenant_id", "entity", "key", "label", "type", "required", "sensitive", "permission", "pack", "pack_version", "rank")
        values (install_field_pack.tenant, v_entity, v_field_key, v_label, v_type, v_required, v_sensitive, v_permission, v_key, v_version, v_rank)
        returning "id" into v_id;
        v_created := v_created + 1;
        perform "better_supabase".emit_event('field_definition.created', jsonb_build_object('organizationId', install_field_pack.tenant, 'id', v_id, 'entity', v_entity), 'custom-fields/' || v_id::text, (install_field_pack.tenant)::text, null, 'better-supabase/custom-fields');
      elsif v_row.pack is distinct from v_key then
        raise exception 'the field already exists and doesn''t belong to this pack' using errcode = '23505', hint = 'CUSTOM_FIELD_PACK_CONFLICT';
      elsif v_row.label = v_label and v_row.type = v_type and v_row.required = v_required and v_row.sensitive = v_sensitive
        and v_row.permission is not distinct from v_permission and v_row.version is not distinct from v_version then
        v_unchanged := v_unchanged + 1;
      else
        update "better_supabase"."field_definitions" set "label" = v_label, "type" = v_type, "required" = v_required, "sensitive" = v_sensitive,
          "permission" = v_permission, "pack_version" = v_version
        where "id" = v_row.id;
        v_updated := v_updated + 1;
        perform "better_supabase".emit_event('field_definition.updated', jsonb_build_object('organizationId', install_field_pack.tenant, 'id', v_row.id, 'entity', v_entity), 'custom-fields/' || v_row.id::text, (install_field_pack.tenant)::text, null, 'better-supabase/custom-fields');
      end if;
    end loop;
  end loop;
  return jsonb_build_object('pack', v_key, 'version', v_version, 'created', v_created, 'updated', v_updated, 'unchanged', v_unchanged);
end;
$$;
revoke execute on function "better_supabase"."install_field_pack"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."install_field_pack"(uuid, jsonb) to authenticated, service_role;

-- The import target of the field_value entity (ADR 0156). A subject is named by
-- its external key in the run's source, so the value follows the record the
-- import record map holds.
create or replace function "better_supabase"."import_field_value"(run uuid, item jsonb, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid := (import_field_value.item ->> 'tenant')::uuid;
  v_scope text := coalesce(import_field_value.item ->> 'scope', '');
  v_data jsonb := import_field_value.item -> 'data';
  v_reference jsonb := v_data -> 'subject';
  v_type text := nullif(v_data ->> 'subjectType', '');
  v_subject text := nullif(v_data ->> 'subjectId', '');
  v_field text := v_data ->> 'field';
  v_value text;
  v_definition uuid;
  v_field_type text;
  v_entity uuid;
  v_row uuid;
begin
  if jsonb_typeof(v_data -> 'value') in ('object', 'array', 'null') or (v_data -> 'value') is null then
    raise exception 'a field value needs a value of text, a number or a boolean' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  v_value := v_data ->> 'value';
  if v_field is null or v_field = '' then
    raise exception 'a field value needs the key of its field' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  begin
    v_entity := nullif(v_data ->> 'legalEntityId', '')::uuid;
  exception when invalid_text_representation then
    raise exception 'legalEntityId must be a uuid' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end;
  if v_reference is not null then
    if jsonb_typeof(v_reference) is distinct from 'object' then
      raise exception 'subject is { entity, key }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    select x."subject_type", x."subject_id" into v_type, v_subject
    from "better_supabase"."import_records" x
    join "better_supabase"."import_runs" u on u."id" = import_field_value.run
    where x."tenant_id" = v_tenant and x."source" = u."source"
      and x."scope" = v_scope
      and x."entity" = v_reference ->> 'entity' and x."external_key" = v_reference ->> 'key'
      and x."role" = 'primary';
    if not found then
      raise exception 'the record isn''t in the import record map; import it first' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
  end if;
  if v_type is null or v_subject is null then
    raise exception 'a field value needs a subject: { entity, key }, or subjectType and subjectId' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  
  select d."id", d."type" into v_definition, v_field_type
  from "better_supabase"."field_definitions" d
  where d."tenant_id" = v_tenant and d."entity" = v_type and d."key" = v_field;
  if not found then
    raise exception 'no field definition with this key on the subject type' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if not (case v_field_type when 'bsn' then "better_supabase"."bsb_valid_bsn"(v_value) when 'iban' then "better_supabase"."bsb_valid_iban"(v_value) when 'phone_e164' then v_value ~* '^\+[1-9][0-9]{1,14}$' else true end) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and not (d."scope_type" is null)) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  select y."id" into v_row from "better_supabase"."field_values" y
  where y."tenant_id" = v_tenant and y."subject_type" = v_type and y."subject_id" = v_subject and y."definition_id" = v_definition
    and coalesce(y.legal_entity_id, '00000000-0000-0000-0000-000000000000'::uuid) = coalesce(v_entity, '00000000-0000-0000-0000-000000000000'::uuid);
  if found then
    update "better_supabase"."field_values" set "value_text" = case when exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and d."encrypted") then "better_supabase"."field_encrypt"('tenant:' || v_tenant::text, v_value) else v_value end where "id" = v_row;
  else
    insert into "better_supabase"."field_values" ("tenant_id", "definition_id", "subject_type", "subject_id", "value_text", legal_entity_id)
    values (v_tenant, v_definition, v_type, v_subject, case when exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and d."encrypted") then "better_supabase"."field_encrypt"('tenant:' || v_tenant::text, v_value) else v_value end, v_entity)
    returning "id" into v_row;
  end if;
  perform "better_supabase".emit_event('field_value.set', jsonb_build_object('organizationId', v_tenant, 'id', v_row, 'subjectType', v_type, 'subjectId', v_subject), 'field-values/' || v_row::text, (v_tenant)::text, null, 'better-supabase/custom-fields');
  return jsonb_build_object('subjectId', v_row::text, 'subjectType', 'field_value');
end;
$$;
revoke execute on function "better_supabase"."import_field_value"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."import_field_value"(uuid, jsonb, text) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."field_definitions" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."field_definitions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."field_definitions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."field_definitions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."field_values" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."field_values" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."field_values" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."field_values" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "field_values_tenant_idx" on "better_supabase"."field_values" ("tenant_id");

-- What custom-fields declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_custom_fields"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"custom-fields","level":3,"operations":{"manage":"custom_fields.manage","read":"custom_fields.read","sensitive":"custom_fields.read_sensitive"},"tables":[
  {"name":"better_supabase.field_definitions","table":"\"better_supabase\".\"field_definitions\"","tenant":"tenant_id"},
  {"name":"better_supabase.field_values","table":"\"better_supabase\".\"field_values\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_custom_fields"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_custom_fields"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.field_definitions deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"field_definition","event_prefix":"field_definition","archive_column":"archived_at"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_061_custom_fields.sql
-- better-supabase module: custom-fields
-- @bsb-block-data custom-fields
-- @bsb-hash sha256:f7d12d0b0287e6c1c7a3759db1eedc75045691767e9b49c4425f0f8caf23375c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('custom-fields', 6, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_061_custom_fields.sql
-- better-supabase module: custom-fields
-- @bsb-block custom-fields@6 managed
-- @bsb-hash sha256:599381576380baaad117fd155229b13a521429d07043532eee8dece884e91390
-- Field definitions, options and typed values. A sensitive value is readable only with the field's permission. Inline layout stores the definition on the value row.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
create or replace function "app_private"."bsb_valid_bsn"(value text)
returns boolean
language sql
immutable
strict
parallel safe
set search_path = ''
as $$
  select case
    when value !~ '^[0-9]{9}$' or value = '000000000' then false
    else (
      select sum(substr(value, i, 1)::integer * case when i = 9 then -1 else 10 - i end)
      from generate_series(1, 9) as i
    ) % 11 = 0
  end
$$;
revoke execute on function "app_private"."bsb_valid_bsn"(text) from public, anon;
grant execute on function "app_private"."bsb_valid_bsn"(text) to authenticated, service_role;
create or replace function "app_private"."bsb_valid_iban"(value text)
returns boolean
language sql
immutable
strict
parallel safe
set search_path = ''
as $$
  select case
    when value !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$' then false
    else (
      select string_agg(case when ascii(c.ch) between 65 and 90 then (ascii(c.ch) - 55)::text else c.ch end, '' order by c.n)
      from regexp_split_to_table(substr(value, 5) || substr(value, 1, 4), '') with ordinality as c(ch, n)
    )::numeric % 97 = 1
  end
$$;
revoke execute on function "app_private"."bsb_valid_iban"(text) from public, anon;
grant execute on function "app_private"."bsb_valid_iban"(text) to authenticated, service_role;
-- A sensitive value is returned only when the caller holds the field's
-- permission, or custom_fields.sensitive.read when the field names none.
create table "app_private"."field_definitions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "entity" text not null,
  "key" text not null,
  "label" text not null,
  "type" text not null,
  "required" boolean not null default false,
  "sensitive" boolean not null default false,
  "permission" text,
  "encrypted" boolean not null default false,
  "pack" text,
  "pack_version" integer,
  "scope_type" text,
  "scope_id" text,
  "rank" text collate "C" not null default 'V',
  unique ("tenant_id", "entity", "key")
);
alter table "app_private"."field_definitions" add constraint "bsb_field_definitions_type"
  check ("type" in ('text', 'number', 'date', 'bool', 'option', 'json', 'email', 'url', 'multi_option', 'user', 'rating', 'currency', 'bsn', 'iban', 'phone_e164'));
alter table "app_private"."field_definitions" enable row level security;
revoke all on "app_private"."field_definitions" from public, anon, authenticated;
grant select on "app_private"."field_definitions" to authenticated;
grant all on "app_private"."field_definitions" to service_role;
create table "app_private"."field_values" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "definition_id" uuid references "app_private"."field_definitions" ("id") on delete cascade,
  "subject_type" text not null,
  "subject_id" text not null,
  "value_text" text,
  "value_number" numeric,
  "value_date" date,
  "value_bool" boolean,
  "option_id" uuid,
  "value_json" jsonb
  , unique ("tenant_id", "subject_type", "subject_id", "definition_id")
);
alter table "app_private"."field_values" enable row level security;
revoke all on "app_private"."field_values" from public, anon, authenticated;
grant select on "app_private"."field_values" to authenticated;
grant all on "app_private"."field_values" to service_role;
create index field_values_definition_idx on "app_private"."field_values" ("definition_id");
alter table "app_private"."field_definitions" add column "archived_at" timestamptz;

create or replace function "app_private"."upsert_field_definition"(tenant uuid, entity text, key text, label text, type text, sensitive boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_inserted boolean;
  v_last text;
  v_rank text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', upsert_field_definition.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  select max(d."rank" collate "C") into v_last from "app_private"."field_definitions" d
    where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity;
  v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
  if exists (select 1 from "app_private"."field_definitions" d
    where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity
      and d."key" = upsert_field_definition.key and d."archived_at" is not null) then
    raise exception 'field is archived; restore it first' using errcode = '55000', hint = 'CUSTOM_FIELD_ARCHIVED';
  end if;
  if not (auth.role() = 'service_role') and not coalesce(upsert_field_definition.sensitive, false) and exists (select 1 from "app_private"."field_definitions" d
    where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity
      and d."key" = upsert_field_definition.key and d."sensitive"
      and not coalesce(better_supabase.can('tenant', upsert_field_definition.tenant, coalesce(d."permission", 'custom_fields.read_sensitive')), false)) then
    raise exception 'only a holder of the sensitive permission may make a field not sensitive' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  insert into "app_private"."field_definitions" ("tenant_id", "entity", "key", "label", "type", "sensitive", "rank")
  values (upsert_field_definition.tenant, upsert_field_definition.entity, upsert_field_definition.key, upsert_field_definition.label, upsert_field_definition.type, coalesce(upsert_field_definition.sensitive, false), v_rank)
  on conflict ("tenant_id", "entity", "key")
  do update set "label" = excluded."label", "sensitive" = excluded."sensitive"
  returning "id", xmax = 0 into v_id, v_inserted;
  if v_inserted then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "app_private"."upsert_field_definition"(uuid, text, text, text, text, boolean) from public, anon;
grant execute on function "app_private"."upsert_field_definition"(uuid, text, text, text, text, boolean) to authenticated, service_role;
create or replace function "app_private"."get_field_values"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_values jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object('id', v."id", 'text', v."value_text")), '[]'::jsonb)
  into v_values
  from "app_private"."field_values" v
  left join "app_private"."field_definitions" d on d."id" = v."definition_id"
  where v."tenant_id" = get_field_values.tenant
    and v."subject_type" = get_field_values.subject_type
    and v."subject_id" = get_field_values.subject_id
    and d."scope_type" is null
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', get_field_values.tenant, 'custom_fields.read'), false))
    and (not coalesce(d."sensitive", false)
        or coalesce(better_supabase.can('tenant', v."tenant_id", coalesce(d."permission", 'custom_fields.read_sensitive')), false));
  return v_values;
end;
$$;
revoke execute on function "app_private"."get_field_values"(uuid, text, text) from public, anon;
grant execute on function "app_private"."get_field_values"(uuid, text, text) to authenticated, service_role;

-- Plain custom field values with definition metadata for up to 200 distinct
-- subjects of one type, keyed by subject id. Sensitive and encrypted fields are
-- excluded for every caller.

create or replace function "app_private"."get_field_values_for_subjects"(tenant uuid, subject_type text, subject_ids text[])
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ids text[];
  v_values jsonb;
begin
  select coalesce(array_agg(s.id), '{}'::text[]) into v_ids
  from (
    select distinct u as id
    from unnest(coalesce(get_field_values_for_subjects.subject_ids, '{}'::text[])) u
    where u is not null
    limit 201
  ) s;
  if cardinality(v_ids) > 200 then
    raise exception 'at most 200 distinct subject ids per batch' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if cardinality(v_ids) = 0 then
    return '{}'::jsonb;
  end if;
  with requested(id) as (
    select u from unnest(v_ids) u
  ),
  allowed as materialized (
    select req.id
    from requested req
    where auth.role() = 'service_role'
      or coalesce(better_supabase.can('tenant', get_field_values_for_subjects.tenant, 'custom_fields.read'), false)
  ),
  grouped as (
    select
      a.id as subject_id,
      jsonb_agg(
        jsonb_build_object(
          'id', v."id",
          'text', v."value_text",
          'definitionId', d."id",
          'key', d."key",
          'label', d."label",
          'type', d."type",
          'rank', d."rank"
        )
        order by d."rank" collate "C", d."key", v."id"
      ) as items
    from allowed a
    join "app_private"."field_values" v
      on v."tenant_id" = get_field_values_for_subjects.tenant
     and v."subject_type" = get_field_values_for_subjects.subject_type
     and v."subject_id" = a.id
    join "app_private"."field_definitions" d
      on d."id" = v."definition_id"
     and d."tenant_id" = get_field_values_for_subjects.tenant
     and d."entity" = get_field_values_for_subjects.subject_type
    where not coalesce(d."sensitive", false) and not coalesce(d."encrypted", false)
      and d."scope_type" is null
    group by a.id
  )
  select
    coalesce(jsonb_object_agg(req.id, coalesce(g.items, '[]'::jsonb)), '{}'::jsonb)
  into v_values
  from requested req
  left join grouped g on g.subject_id = req.id;
  return v_values;
end;
$$;
revoke execute on function "app_private"."get_field_values_for_subjects"(uuid, text, text[]) from public, anon;
grant execute on function "app_private"."get_field_values_for_subjects"(uuid, text, text[]) to authenticated, service_role;
create or replace function "app_private"."set_field_value"(tenant uuid, subject_type text, subject_id text, definition uuid, value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', set_field_value.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "app_private"."field_definitions" d where d."id" = set_field_value.definition and d."archived_at" is not null) then
    raise exception 'field is archived; restore it first' using errcode = '55000', hint = 'CUSTOM_FIELD_ARCHIVED';
  end if;
  if exists (select 1 from "app_private"."field_definitions" d where d."id" = set_field_value.definition and not (case d."type" when 'bsn' then "app_private"."bsb_valid_bsn"(set_field_value.value) when 'iban' then "app_private"."bsb_valid_iban"(set_field_value.value) when 'phone_e164' then set_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  if exists (select 1 from "app_private"."field_definitions" d where d."id" = set_field_value.definition and not (d."scope_type" is null)) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_MISMATCH';
  end if;
  insert into "app_private"."field_values" ("tenant_id", "definition_id", "subject_type", "subject_id", "value_text")
  values (set_field_value.tenant, set_field_value.definition, set_field_value.subject_type, set_field_value.subject_id, set_field_value.value)
  on conflict ("tenant_id", "subject_type", "subject_id", "definition_id")
  do update set "value_text" = excluded."value_text"
  returning "id" into v_id;
  null;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "app_private"."set_field_value"(uuid, text, text, uuid, text) from public, anon;
grant execute on function "app_private"."set_field_value"(uuid, text, text, uuid, text) to authenticated, service_role;

-- Changes the value of one field value row. The row's subject and field stay.
create or replace function "app_private"."update_field_value"(value_id uuid, value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_type text;
  v_subject text;
  v_definition uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."tenant_id", v."subject_type", v."subject_id", v."definition_id"
  into v_tenant, v_type, v_subject, v_definition
  from "app_private"."field_values" v where v."id" = update_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "app_private"."field_definitions" d where d."id" = v_definition and not (case d."type" when 'bsn' then "app_private"."bsb_valid_bsn"(update_field_value.value) when 'iban' then "app_private"."bsb_valid_iban"(update_field_value.value) when 'phone_e164' then update_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  if exists (select 1 from "app_private"."field_definitions" d where d."id" = v_definition and not (d."scope_type" is null)) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_MISMATCH';
  end if;
  update "app_private"."field_values" set "value_text" = update_field_value.value
  where "id" = update_field_value.value_id;
  null;
  return jsonb_build_object('id', update_field_value.value_id);
end;
$$;
revoke execute on function "app_private"."update_field_value"(uuid, text) from public, anon;
grant execute on function "app_private"."update_field_value"(uuid, text) to authenticated, service_role;

-- Removes one field value.
create or replace function "app_private"."delete_field_value"(value_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_type text;
  v_subject text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."tenant_id", v."subject_type", v."subject_id"
  into v_tenant, v_type, v_subject
  from "app_private"."field_values" v where v."id" = delete_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to delete this field value' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to delete fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  delete from "app_private"."field_values" where "id" = delete_field_value.value_id;
  null;
  return true;
end;
$$;
revoke execute on function "app_private"."delete_field_value"(uuid) from public, anon;
grant execute on function "app_private"."delete_field_value"(uuid) to authenticated, service_role;

-- Archives a field: it leaves list_field_definitions and upsert_field_definition and set_field_value refuse it. Its values stay and stay readable. Needs the manage key; archiving an archived field returns it unchanged.
create or replace function "app_private"."archive_field_definition"(definition uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_archived timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id", "archived_at" into v_tenant, v_archived from "app_private"."field_definitions" where "id" = archive_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (v_archived is not null) = true then
    return jsonb_build_object('id', archive_field_definition.definition, 'archivedAt', v_archived);
  end if;
  update "app_private"."field_definitions" set "archived_at" = now() where "id" = archive_field_definition.definition
  returning "archived_at" into v_archived;
  null;
  return jsonb_build_object('id', archive_field_definition.definition, 'archivedAt', v_archived);
end;
$$;
revoke execute on function "app_private"."archive_field_definition"(uuid) from public, anon;
grant execute on function "app_private"."archive_field_definition"(uuid) to authenticated, service_role;

-- Restores an archived field. Needs the manage key; restoring one that is not archived returns it unchanged.
create or replace function "app_private"."restore_field_definition"(definition uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_archived timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id", "archived_at" into v_tenant, v_archived from "app_private"."field_definitions" where "id" = restore_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (v_archived is not null) = false then
    return jsonb_build_object('id', restore_field_definition.definition, 'archivedAt', v_archived);
  end if;
  update "app_private"."field_definitions" set "archived_at" = null where "id" = restore_field_definition.definition
  returning "archived_at" into v_archived;
  null;
  return jsonb_build_object('id', restore_field_definition.definition, 'archivedAt', v_archived);
end;
$$;
revoke execute on function "app_private"."restore_field_definition"(uuid) from public, anon;
grant execute on function "app_private"."restore_field_definition"(uuid) to authenticated, service_role;

-- Deletes a field for good with every value stored under it; archive keeps
-- them. Needs 'custom_fields.manage', which falls back to the manage key.

create or replace function "app_private"."purge_field_definition"(definition uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id" into v_tenant from "app_private"."field_definitions" where "id" = purge_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to purge custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  delete from "app_private"."field_definitions" where "id" = purge_field_definition.definition;
  null;
  return true;
end;
$$;
revoke execute on function "app_private"."purge_field_definition"(uuid) from public, anon;
grant execute on function "app_private"."purge_field_definition"(uuid) to authenticated, service_role;


-- The definitions of one entity in display order. Archived fields stay out
-- unless include_archived is true.

create or replace function "app_private"."list_field_definitions"(tenant uuid, entity text, include_archived boolean default false)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) order by d."rank" collate "C", d."key"), '[]'::jsonb)
  from "app_private"."field_definitions" d
  where d."tenant_id" = list_field_definitions.tenant
    and d."entity" = list_field_definitions.entity
    and (coalesce(list_field_definitions.include_archived, false) or d."archived_at" is null)
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_field_definitions.tenant, 'custom_fields.read'), false))
$$;
revoke execute on function "app_private"."list_field_definitions"(uuid, text, boolean) from public, anon;
grant execute on function "app_private"."list_field_definitions"(uuid, text, boolean) to authenticated, service_role;

-- One entity's definitions as a keyset page in display order (ADR 1077).
-- filters is { entity, type (each a value or a list), sensitive (true keeps
-- sensitive fields), archived (true adds archived fields), search (key,
-- label), sort (key, label, type${rank === "" ? "" : ", rank"}), direction, facet, count, limit, after,
-- paged, total, totalCap }.
create or replace function "app_private"."page_field_definitions"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_field_definitions.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', page_field_definitions.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('entity', 'type') then
      raise exception 'facet is one of entity, type' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
    end if;
    with s as (
      select (case v_facet when 'entity' then (d."entity")::text when 'type' then (d."type"::text)::text end) as v
      from "app_private"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "app_private"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'label', 'type', 'rank') then
    raise exception 'sort is one of key, label, type, rank' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "app_private"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."rank" collate "C", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::text, (v_after ->> 3)::uuid))
      order by d."entity" asc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "app_private"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" > (v_after ->> 2)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" = (v_after ->> 2)::text and d."id" > (v_after ->> 3)::uuid))))
      order by d."entity" desc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "app_private"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by d."entity" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "app_private"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."key" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."key" = (v_after ->> 1)::text and d."id" > (v_after ->> 2)::uuid))))
      order by d."entity" desc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'label' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((lower(d."label"))::text, (d."id")::text) as k
    from (
      select * from "app_private"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (lower(d."label"), d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(d."label") asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'label' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((lower(d."label"))::text, (d."id")::text) as k
    from (
      select * from "app_private"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (lower(d."label") <= (v_after ->> 0)::text and ((lower(d."label") < (v_after ->> 0)::text) or (lower(d."label") = (v_after ->> 0)::text and d."id" > (v_after ->> 1)::uuid))))
      order by lower(d."label") desc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'type' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."type"::text)::text, (d."id")::text) as k
    from (
      select * from "app_private"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."type"::text, d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by d."type"::text asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'type' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."type"::text)::text, (d."id")::text) as k
    from (
      select * from "app_private"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."type"::text <= (v_after ->> 0)::text and ((d."type"::text < (v_after ->> 0)::text) or (d."type"::text = (v_after ->> 0)::text and d."id" > (v_after ->> 1)::uuid))))
      order by d."type"::text desc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'rank' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "app_private"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."rank" collate "C", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::text, (v_after ->> 3)::uuid))
      order by d."entity" asc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'rank' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "app_private"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" > (v_after ->> 2)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" = (v_after ->> 2)::text and d."id" > (v_after ->> 3)::uuid))))
      order by d."entity" desc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_field_definitions"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_field_definitions"(uuid, jsonb) to authenticated, service_role;

-- One definition the caller may read, or null.
create or replace function "app_private"."get_field_definition"(id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."field_definitions"%rowtype;
begin
  select * into v_row from "app_private"."field_definitions" d where d."id" = get_field_definition.id;
  if not found then
    return null;
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_fields.read'), false)) then
    return null;
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'entity', v_row."entity",
    'key', v_row."key",
    'label', v_row."label",
    'type', v_row."type",
    'required', v_row."required",
    'sensitive', v_row."sensitive",
    'encrypted', v_row."encrypted",
    'pack', v_row."pack",
    'packVersion', v_row."pack_version",
    'scopeType', v_row."scope_type",
    'scopeId', v_row."scope_id",
    'archivedAt', v_row."archived_at",
    'rank', v_row."rank"
  );
end;
$$;
revoke execute on function "app_private"."get_field_definition"(uuid) from public, anon;
grant execute on function "app_private"."get_field_definition"(uuid) to authenticated, service_role;

-- Scopes a field to one parent record, such as one pipeline or one project, so
-- it applies only to the records of that parent. Both arguments null makes it
-- tenant-wide again. The record type must declare the scope type in
-- blocks.custom-fields.options.scopes.
create or replace function "app_private"."scope_field_definition"(definition uuid, scope_type text, scope_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_entity text;
  v_before text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select d."tenant_id", d."entity" into v_tenant, v_entity from "app_private"."field_definitions" d where d."id" = scope_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (scope_field_definition.scope_type is null) <> (scope_field_definition.scope_id is null) then
    raise exception 'a scope needs both a scope type and a scope id' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
  end if;
  if scope_field_definition.scope_type is not null then
    if btrim(scope_field_definition.scope_id) = '' then
      raise exception 'a scope needs a scope id' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
    end if;
    if not (false) then
      raise exception 'this record type has no scope of that type' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
    end if;
  end if;
  update "app_private"."field_definitions" set "scope_type" = scope_field_definition.scope_type, "scope_id" = scope_field_definition.scope_id
  where "id" = scope_field_definition.definition;
  null;
  return jsonb_build_object('id', scope_field_definition.definition);
end;
$$;
revoke execute on function "app_private"."scope_field_definition"(uuid, text, text) from public, anon;
grant execute on function "app_private"."scope_field_definition"(uuid, text, text) to authenticated, service_role;

-- The definitions that apply to one record: the tenant-wide ones of its type
-- and the ones scoped to a parent the record belongs to.
create or replace function "app_private"."list_subject_field_definitions"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) order by d."rank" collate "C", d."key"), '[]'::jsonb)
  from "app_private"."field_definitions" d
  where d."tenant_id" = list_subject_field_definitions.tenant
    and d."entity" = list_subject_field_definitions.subject_type
    and d."archived_at" is null
    and d."scope_type" is null
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_subject_field_definitions.tenant, 'custom_fields.read'), false))
$$;
revoke execute on function "app_private"."list_subject_field_definitions"(uuid, text, text) from public, anon;
grant execute on function "app_private"."list_subject_field_definitions"(uuid, text, text) to authenticated, service_role;

-- The ids of the records of one type whose custom fields hold the values in
-- fields ({ <key>: value or list }, every key must match). Sensitive and
-- encrypted fields never match. A list filters on this instead of reading the
-- tables, which only the block's functions can.
create or replace function "app_private"."field_filter_subjects"(tenant uuid, subject_type text, fields jsonb)
returns setof text
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_filter_subjects.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if jsonb_typeof(field_filter_subjects.fields) is distinct from 'object' then
    raise exception 'fields is an object of field key to value' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  return query
  select m.subject_id from (
    select y."subject_id" as subject_id, count(distinct f.key) as n
    from jsonb_each(field_filter_subjects.fields) f
    join "app_private"."field_definitions" d on d."tenant_id" = field_filter_subjects.tenant
      and d."entity" = field_filter_subjects.subject_type and d."key" = f.key and not d."sensitive" and not coalesce(d."encrypted", false)
    join "app_private"."field_values" y on y."definition_id" = d."id"
      and y."tenant_id" = field_filter_subjects.tenant
      and y."subject_type" = field_filter_subjects.subject_type
      and d."scope_type" is null
      and y."value_text" = any(case when jsonb_typeof(f.value) = 'array' then array(select jsonb_array_elements_text(f.value)) else array[f.value #>> '{}'] end)
    group by y."subject_id"
  ) m
  where m.n = (select count(*) from jsonb_each(field_filter_subjects.fields));
end;
$$;
revoke execute on function "app_private"."field_filter_subjects"(uuid, text, jsonb) from public, anon;
grant execute on function "app_private"."field_filter_subjects"(uuid, text, jsonb) to authenticated, service_role;

-- The id of the field a list sorts by, or null when the type has no field with
-- this key that a list may show: a sensitive or encrypted field is never one.
create or replace function "app_private"."field_sort_definition"(tenant uuid, subject_type text, key text)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_sort_definition.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  select d."id" into v_id from "app_private"."field_definitions" d
  where d."tenant_id" = field_sort_definition.tenant and d."entity" = field_sort_definition.subject_type
    and d."key" = field_sort_definition.key and not d."sensitive" and not coalesce(d."encrypted", false);
  return v_id;
end;
$$;
revoke execute on function "app_private"."field_sort_definition"(uuid, text, text) from public, anon;
grant execute on function "app_private"."field_sort_definition"(uuid, text, text) to authenticated, service_role;

-- One record's value of a field, for a list that sorts by it. It reads one row
-- through the key of tenant, record type, record id and field, and answers
-- null for a sensitive or encrypted field or a caller who may not read fields.
create or replace function "app_private"."field_sort_value"(tenant uuid, subject_type text, subject_id text, definition uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select y."value_text" from "app_private"."field_values" y
  join "app_private"."field_definitions" d on d."id" = y."definition_id"
  where y."tenant_id" = field_sort_value.tenant and y."subject_type" = field_sort_value.subject_type
    and y."subject_id" = field_sort_value.subject_id and y."definition_id" = field_sort_value.definition
    and not d."sensitive" and not coalesce(d."encrypted", false)
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_sort_value.tenant, 'custom_fields.read'), false))
  limit 1
$$;
revoke execute on function "app_private"."field_sort_value"(uuid, text, text, uuid) from public, anon;
grant execute on function "app_private"."field_sort_value"(uuid, text, text, uuid) to authenticated, service_role;

-- Sets a field's rank key, from rankBetween over its neighbours' keys.
create or replace function "app_private"."rank_field_definition"(definition uuid, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_field_definition.rank is null or rank_field_definition.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'CUSTOM_FIELD_RANK_INVALID';
  end if;
  select "tenant_id" into v_tenant from "app_private"."field_definitions" where "id" = rank_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  update "app_private"."field_definitions" set "rank" = rank_field_definition.rank where "id" = rank_field_definition.definition;
  return true;
end;
$$;
revoke execute on function "app_private"."rank_field_definition"(uuid, text) from public, anon;
grant execute on function "app_private"."rank_field_definition"(uuid, text) to authenticated, service_role;

-- Installs a field pack (apiVersion 1): { key, version, subjects: { <type>:
-- [{ key, label, type, required?, sensitive?, permission? }] } }. A definition
-- is matched by (pack, key), so a second install changes nothing.
create or replace function "app_private"."install_field_pack"(tenant uuid, pack jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := install_field_pack.pack ->> 'key';
  v_version integer;
  v_entity text;
  v_fields jsonb;
  v_field jsonb;
  v_field_key text;
  v_label text;
  v_type text;
  v_required boolean;
  v_sensitive boolean;
  v_permission text;
  v_row record;
  v_id uuid;
  v_last text;
  v_rank text;
  v_created integer := 0;
  v_updated integer := 0;
  v_unchanged integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', install_field_pack.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if jsonb_typeof(install_field_pack.pack) is distinct from 'object' or install_field_pack.pack ->> 'apiVersion' is distinct from '1' then
    raise exception 'a field pack is an object with apiVersion 1' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_.-]{0,62}$' then
    raise exception 'a field pack needs a key in lower case' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  begin
    v_version := (install_field_pack.pack ->> 'version')::integer;
  exception when invalid_text_representation or numeric_value_out_of_range then
    v_version := null;
  end;
  if v_version is null or v_version < 1 then
    raise exception 'a field pack needs a version of 1 or more' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  if jsonb_typeof(install_field_pack.pack -> 'subjects') is distinct from 'object' then
    raise exception 'a field pack needs subjects: { <type>: fields }' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;

  for v_entity, v_fields in select s.key, s.value from jsonb_each(install_field_pack.pack -> 'subjects') s order by s.key loop
    
    if jsonb_typeof(v_fields) is distinct from 'array' then
      raise exception 'the fields of a subject type are a list' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
    end if;
    for v_field in select f.value from jsonb_array_elements(v_fields) f loop
      if jsonb_typeof(v_field) is distinct from 'object' then
        raise exception 'a field is an object of key, label and type' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      v_field_key := v_field ->> 'key';
      v_label := v_field ->> 'label';
      v_type := v_field ->> 'type';
      v_permission := nullif(v_field ->> 'permission', '');
      if v_field_key is null or v_field_key !~ '^[a-z][a-z0-9_.-]{0,62}$' or v_label is null or btrim(v_label) = '' then
        raise exception 'a field needs a key in lower case and a label' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      if v_type is null or v_type not in ('text', 'number', 'date', 'bool', 'option', 'json', 'email', 'url', 'multi_option', 'user', 'rating', 'currency', 'bsn', 'iban', 'phone_e164') then
        raise exception 'a field needs one of the custom field types' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      if (v_field ? 'required' and jsonb_typeof(v_field -> 'required') <> 'boolean') or (v_field ? 'sensitive' and jsonb_typeof(v_field -> 'sensitive') <> 'boolean') then
        raise exception 'required and sensitive are booleans' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      v_required := coalesce((v_field ->> 'required')::boolean, false);
      v_sensitive := coalesce((v_field ->> 'sensitive')::boolean, false);

      select d."id" as id, d."pack" as pack, d."pack_version" as version, d."label" as label, d."type" as type,
        d."required" as required, d."sensitive" as sensitive, d."permission" as permission
      into v_row
      from "app_private"."field_definitions" d
      where d."tenant_id" = install_field_pack.tenant and d."entity" = v_entity and d."key" = v_field_key;

      if not found then
        select max(d."rank" collate "C") into v_last from "app_private"."field_definitions" d
        where d."tenant_id" = install_field_pack.tenant and d."entity" = v_entity;
        v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
        insert into "app_private"."field_definitions" ("tenant_id", "entity", "key", "label", "type", "required", "sensitive", "permission", "pack", "pack_version", "rank")
        values (install_field_pack.tenant, v_entity, v_field_key, v_label, v_type, v_required, v_sensitive, v_permission, v_key, v_version, v_rank)
        returning "id" into v_id;
        v_created := v_created + 1;
        null;
      elsif v_row.pack is distinct from v_key then
        raise exception 'the field already exists and doesn''t belong to this pack' using errcode = '23505', hint = 'CUSTOM_FIELD_PACK_CONFLICT';
      elsif v_row.label = v_label and v_row.type = v_type and v_row.required = v_required and v_row.sensitive = v_sensitive
        and v_row.permission is not distinct from v_permission and v_row.version is not distinct from v_version then
        v_unchanged := v_unchanged + 1;
      else
        update "app_private"."field_definitions" set "label" = v_label, "type" = v_type, "required" = v_required, "sensitive" = v_sensitive,
          "permission" = v_permission, "pack_version" = v_version
        where "id" = v_row.id;
        v_updated := v_updated + 1;
        null;
      end if;
    end loop;
  end loop;
  return jsonb_build_object('pack', v_key, 'version', v_version, 'created', v_created, 'updated', v_updated, 'unchanged', v_unchanged);
end;
$$;
revoke execute on function "app_private"."install_field_pack"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."install_field_pack"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."field_definitions" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "app_private"."field_definitions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."field_definitions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."field_definitions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."field_values" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "app_private"."field_values" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."field_values" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."field_values" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What custom-fields declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_custom_fields"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"custom-fields","level":3,"operations":{"manage":"custom_fields.manage","read":"custom_fields.read","sensitive":"custom_fields.read_sensitive"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_custom_fields"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_custom_fields"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_061_custom_fields.sql
-- better-supabase module: custom-fields
-- @bsb-block-data custom-fields
-- @bsb-hash sha256:f7d12d0b0287e6c1c7a3759db1eedc75045691767e9b49c4425f0f8caf23375c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('custom-fields', 6, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_061_custom_fields.sql
-- better-supabase module: custom-fields
-- @bsb-block custom-fields@6 managed
-- @bsb-hash sha256:7b892e703e86d8b08b8d4f37224f6dfca83e349d730122cd0298ea53e27dee07
-- Field definitions, options and typed values. A sensitive value is readable only with the field's permission. Inline layout stores the definition on the value row.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create or replace function "better_supabase"."bsb_valid_bsn"(value text)
returns boolean
language sql
immutable
strict
parallel safe
set search_path = ''
as $$
  select case
    when value !~ '^[0-9]{9}$' or value = '000000000' then false
    else (
      select sum(substr(value, i, 1)::integer * case when i = 9 then -1 else 10 - i end)
      from generate_series(1, 9) as i
    ) % 11 = 0
  end
$$;
revoke execute on function "better_supabase"."bsb_valid_bsn"(text) from public, anon;
grant execute on function "better_supabase"."bsb_valid_bsn"(text) to authenticated, service_role;
create or replace function "better_supabase"."bsb_valid_iban"(value text)
returns boolean
language sql
immutable
strict
parallel safe
set search_path = ''
as $$
  select case
    when value !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$' then false
    else (
      select string_agg(case when ascii(c.ch) between 65 and 90 then (ascii(c.ch) - 55)::text else c.ch end, '' order by c.n)
      from regexp_split_to_table(substr(value, 5) || substr(value, 1, 4), '') with ordinality as c(ch, n)
    )::numeric % 97 = 1
  end
$$;
revoke execute on function "better_supabase"."bsb_valid_iban"(text) from public, anon;
grant execute on function "better_supabase"."bsb_valid_iban"(text) to authenticated, service_role;
-- A sensitive value is returned only when the caller holds the field's
-- permission, or custom_fields.sensitive.read when the field names none.
create table "better_supabase"."field_definitions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "entity" text not null,
  "key" text not null,
  "label" text not null,
  "type" text not null,
  "required" boolean not null default false,
  "sensitive" boolean not null default false,
  "permission" text,
  "encrypted" boolean not null default false,
  "pack" text,
  "pack_version" integer,
  "scope_type" text,
  "scope_id" text,
  "rank" text collate "C" not null default 'V',
  unique ("tenant_id", "entity", "key")
);
alter table "better_supabase"."field_definitions" add constraint "bsb_field_definitions_type"
  check ("type" in ('text', 'number', 'date', 'bool', 'option', 'json', 'email', 'url', 'multi_option', 'user', 'rating', 'currency', 'bsn', 'iban', 'phone_e164'));
alter table "better_supabase"."field_definitions" enable row level security;
revoke all on "better_supabase"."field_definitions" from public, anon, authenticated;
grant select on "better_supabase"."field_definitions" to authenticated;
grant all on "better_supabase"."field_definitions" to service_role;
create table "better_supabase"."field_values" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "definition_id" uuid references "better_supabase"."field_definitions" ("id") on delete cascade,
  "subject_type" text not null,
  "subject_id" text not null,
  "value_text" text,
  "value_number" numeric,
  "value_date" date,
  "value_bool" boolean,
  "option_id" uuid,
  "value_json" jsonb
  , unique ("tenant_id", "subject_type", "subject_id", "definition_id")
);
alter table "better_supabase"."field_values" enable row level security;
revoke all on "better_supabase"."field_values" from public, anon, authenticated;
grant select on "better_supabase"."field_values" to authenticated;
grant all on "better_supabase"."field_values" to service_role;
create index field_values_definition_idx on "better_supabase"."field_values" ("definition_id");
alter table "better_supabase"."field_definitions" add column "archived_at" timestamptz;

create or replace function "better_supabase"."upsert_field_definition"(tenant uuid, entity text, key text, label text, type text, sensitive boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_inserted boolean;
  v_last text;
  v_rank text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', upsert_field_definition.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  select max(d."rank" collate "C") into v_last from "better_supabase"."field_definitions" d
    where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity;
  v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
  if exists (select 1 from "better_supabase"."field_definitions" d
    where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity
      and d."key" = upsert_field_definition.key and d."archived_at" is not null) then
    raise exception 'field is archived; restore it first' using errcode = '55000', hint = 'CUSTOM_FIELD_ARCHIVED';
  end if;
  if not (auth.role() = 'service_role') and not coalesce(upsert_field_definition.sensitive, false) and exists (select 1 from "better_supabase"."field_definitions" d
    where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity
      and d."key" = upsert_field_definition.key and d."sensitive"
      and not coalesce(better_supabase.can('tenant', upsert_field_definition.tenant, coalesce(d."permission", 'custom_fields.read_sensitive')), false)) then
    raise exception 'only a holder of the sensitive permission may make a field not sensitive' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  insert into "better_supabase"."field_definitions" ("tenant_id", "entity", "key", "label", "type", "sensitive", "rank")
  values (upsert_field_definition.tenant, upsert_field_definition.entity, upsert_field_definition.key, upsert_field_definition.label, upsert_field_definition.type, coalesce(upsert_field_definition.sensitive, false), v_rank)
  on conflict ("tenant_id", "entity", "key")
  do update set "label" = excluded."label", "sensitive" = excluded."sensitive"
  returning "id", xmax = 0 into v_id, v_inserted;
  if v_inserted then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "better_supabase"."upsert_field_definition"(uuid, text, text, text, text, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_field_definition"(uuid, text, text, text, text, boolean) to authenticated, service_role;
create or replace function "better_supabase"."get_field_values"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_values jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object('id', v."id", 'text', v."value_text")), '[]'::jsonb)
  into v_values
  from "better_supabase"."field_values" v
  left join "better_supabase"."field_definitions" d on d."id" = v."definition_id"
  where v."tenant_id" = get_field_values.tenant
    and v."subject_type" = get_field_values.subject_type
    and v."subject_id" = get_field_values.subject_id
    and d."scope_type" is null
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', get_field_values.tenant, 'custom_fields.read'), false))
    and (not coalesce(d."sensitive", false)
        or coalesce(better_supabase.can('tenant', v."tenant_id", coalesce(d."permission", 'custom_fields.read_sensitive')), false));
  return v_values;
end;
$$;
revoke execute on function "better_supabase"."get_field_values"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."get_field_values"(uuid, text, text) to authenticated, service_role;

-- Plain custom field values with definition metadata for up to 200 distinct
-- subjects of one type, keyed by subject id. Sensitive and encrypted fields are
-- excluded for every caller.

create or replace function "better_supabase"."get_field_values_for_subjects"(tenant uuid, subject_type text, subject_ids text[])
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ids text[];
  v_values jsonb;
begin
  select coalesce(array_agg(s.id), '{}'::text[]) into v_ids
  from (
    select distinct u as id
    from unnest(coalesce(get_field_values_for_subjects.subject_ids, '{}'::text[])) u
    where u is not null
    limit 201
  ) s;
  if cardinality(v_ids) > 200 then
    raise exception 'at most 200 distinct subject ids per batch' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if cardinality(v_ids) = 0 then
    return '{}'::jsonb;
  end if;
  with requested(id) as (
    select u from unnest(v_ids) u
  ),
  allowed as materialized (
    select req.id
    from requested req
    where auth.role() = 'service_role'
      or coalesce(better_supabase.can('tenant', get_field_values_for_subjects.tenant, 'custom_fields.read'), false)
  ),
  grouped as (
    select
      a.id as subject_id,
      jsonb_agg(
        jsonb_build_object(
          'id', v."id",
          'text', v."value_text",
          'definitionId', d."id",
          'key', d."key",
          'label', d."label",
          'type', d."type",
          'rank', d."rank"
        )
        order by d."rank" collate "C", d."key", v."id"
      ) as items
    from allowed a
    join "better_supabase"."field_values" v
      on v."tenant_id" = get_field_values_for_subjects.tenant
     and v."subject_type" = get_field_values_for_subjects.subject_type
     and v."subject_id" = a.id
    join "better_supabase"."field_definitions" d
      on d."id" = v."definition_id"
     and d."tenant_id" = get_field_values_for_subjects.tenant
     and d."entity" = get_field_values_for_subjects.subject_type
    where not coalesce(d."sensitive", false) and not coalesce(d."encrypted", false)
      and d."scope_type" is null
    group by a.id
  )
  select
    coalesce(jsonb_object_agg(req.id, coalesce(g.items, '[]'::jsonb)), '{}'::jsonb)
  into v_values
  from requested req
  left join grouped g on g.subject_id = req.id;
  return v_values;
end;
$$;
revoke execute on function "better_supabase"."get_field_values_for_subjects"(uuid, text, text[]) from public, anon;
grant execute on function "better_supabase"."get_field_values_for_subjects"(uuid, text, text[]) to authenticated, service_role;
create or replace function "better_supabase"."set_field_value"(tenant uuid, subject_type text, subject_id text, definition uuid, value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', set_field_value.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and d."archived_at" is not null) then
    raise exception 'field is archived; restore it first' using errcode = '55000', hint = 'CUSTOM_FIELD_ARCHIVED';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and not (case d."type" when 'bsn' then "better_supabase"."bsb_valid_bsn"(set_field_value.value) when 'iban' then "better_supabase"."bsb_valid_iban"(set_field_value.value) when 'phone_e164' then set_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and not (d."scope_type" is null)) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_MISMATCH';
  end if;
  insert into "better_supabase"."field_values" ("tenant_id", "definition_id", "subject_type", "subject_id", "value_text")
  values (set_field_value.tenant, set_field_value.definition, set_field_value.subject_type, set_field_value.subject_id, set_field_value.value)
  on conflict ("tenant_id", "subject_type", "subject_id", "definition_id")
  do update set "value_text" = excluded."value_text"
  returning "id" into v_id;
  null;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "better_supabase"."set_field_value"(uuid, text, text, uuid, text) from public, anon;
grant execute on function "better_supabase"."set_field_value"(uuid, text, text, uuid, text) to authenticated, service_role;

-- Changes the value of one field value row. The row's subject and field stay.
create or replace function "better_supabase"."update_field_value"(value_id uuid, value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_type text;
  v_subject text;
  v_definition uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."tenant_id", v."subject_type", v."subject_id", v."definition_id"
  into v_tenant, v_type, v_subject, v_definition
  from "better_supabase"."field_values" v where v."id" = update_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and not (case d."type" when 'bsn' then "better_supabase"."bsb_valid_bsn"(update_field_value.value) when 'iban' then "better_supabase"."bsb_valid_iban"(update_field_value.value) when 'phone_e164' then update_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and not (d."scope_type" is null)) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_MISMATCH';
  end if;
  update "better_supabase"."field_values" set "value_text" = update_field_value.value
  where "id" = update_field_value.value_id;
  null;
  return jsonb_build_object('id', update_field_value.value_id);
end;
$$;
revoke execute on function "better_supabase"."update_field_value"(uuid, text) from public, anon;
grant execute on function "better_supabase"."update_field_value"(uuid, text) to authenticated, service_role;

-- Removes one field value.
create or replace function "better_supabase"."delete_field_value"(value_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_type text;
  v_subject text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."tenant_id", v."subject_type", v."subject_id"
  into v_tenant, v_type, v_subject
  from "better_supabase"."field_values" v where v."id" = delete_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to delete this field value' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to delete fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  delete from "better_supabase"."field_values" where "id" = delete_field_value.value_id;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_field_value"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_field_value"(uuid) to authenticated, service_role;

-- Archives a field: it leaves list_field_definitions and upsert_field_definition and set_field_value refuse it. Its values stay and stay readable. Needs the manage key; archiving an archived field returns it unchanged.
create or replace function "better_supabase"."archive_field_definition"(definition uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_archived timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id", "archived_at" into v_tenant, v_archived from "better_supabase"."field_definitions" where "id" = archive_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (v_archived is not null) = true then
    return jsonb_build_object('id', archive_field_definition.definition, 'archivedAt', v_archived);
  end if;
  update "better_supabase"."field_definitions" set "archived_at" = now() where "id" = archive_field_definition.definition
  returning "archived_at" into v_archived;
  null;
  return jsonb_build_object('id', archive_field_definition.definition, 'archivedAt', v_archived);
end;
$$;
revoke execute on function "better_supabase"."archive_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_field_definition"(uuid) to authenticated, service_role;

-- Restores an archived field. Needs the manage key; restoring one that is not archived returns it unchanged.
create or replace function "better_supabase"."restore_field_definition"(definition uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_archived timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id", "archived_at" into v_tenant, v_archived from "better_supabase"."field_definitions" where "id" = restore_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (v_archived is not null) = false then
    return jsonb_build_object('id', restore_field_definition.definition, 'archivedAt', v_archived);
  end if;
  update "better_supabase"."field_definitions" set "archived_at" = null where "id" = restore_field_definition.definition
  returning "archived_at" into v_archived;
  null;
  return jsonb_build_object('id', restore_field_definition.definition, 'archivedAt', v_archived);
end;
$$;
revoke execute on function "better_supabase"."restore_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_field_definition"(uuid) to authenticated, service_role;

-- Deletes a field for good with every value stored under it; archive keeps
-- them. Needs 'custom_fields.manage', which falls back to the manage key.

create or replace function "better_supabase"."purge_field_definition"(definition uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id" into v_tenant from "better_supabase"."field_definitions" where "id" = purge_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to purge custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  delete from "better_supabase"."field_definitions" where "id" = purge_field_definition.definition;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."purge_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."purge_field_definition"(uuid) to authenticated, service_role;


-- The definitions of one entity in display order. Archived fields stay out
-- unless include_archived is true.

create or replace function "better_supabase"."list_field_definitions"(tenant uuid, entity text, include_archived boolean default false)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) order by d."rank" collate "C", d."key"), '[]'::jsonb)
  from "better_supabase"."field_definitions" d
  where d."tenant_id" = list_field_definitions.tenant
    and d."entity" = list_field_definitions.entity
    and (coalesce(list_field_definitions.include_archived, false) or d."archived_at" is null)
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_field_definitions.tenant, 'custom_fields.read'), false))
$$;
revoke execute on function "better_supabase"."list_field_definitions"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."list_field_definitions"(uuid, text, boolean) to authenticated, service_role;

-- One entity's definitions as a keyset page in display order (ADR 1077).
-- filters is { entity, type (each a value or a list), sensitive (true keeps
-- sensitive fields), archived (true adds archived fields), search (key,
-- label), sort (key, label, type${rank === "" ? "" : ", rank"}), direction, facet, count, limit, after,
-- paged, total, totalCap }.
create or replace function "better_supabase"."page_field_definitions"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_field_definitions.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', page_field_definitions.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('entity', 'type') then
      raise exception 'facet is one of entity, type' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
    end if;
    with s as (
      select (case v_facet when 'entity' then (d."entity")::text when 'type' then (d."type"::text)::text end) as v
      from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'label', 'type', 'rank') then
    raise exception 'sort is one of key, label, type, rank' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."rank" collate "C", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::text, (v_after ->> 3)::uuid))
      order by d."entity" asc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" > (v_after ->> 2)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" = (v_after ->> 2)::text and d."id" > (v_after ->> 3)::uuid))))
      order by d."entity" desc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by d."entity" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."key" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."key" = (v_after ->> 1)::text and d."id" > (v_after ->> 2)::uuid))))
      order by d."entity" desc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'label' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((lower(d."label"))::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (lower(d."label"), d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(d."label") asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'label' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((lower(d."label"))::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (lower(d."label") <= (v_after ->> 0)::text and ((lower(d."label") < (v_after ->> 0)::text) or (lower(d."label") = (v_after ->> 0)::text and d."id" > (v_after ->> 1)::uuid))))
      order by lower(d."label") desc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'type' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."type"::text)::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."type"::text, d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by d."type"::text asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'type' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."type"::text)::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."type"::text <= (v_after ->> 0)::text and ((d."type"::text < (v_after ->> 0)::text) or (d."type"::text = (v_after ->> 0)::text and d."id" > (v_after ->> 1)::uuid))))
      order by d."type"::text desc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'rank' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."rank" collate "C", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::text, (v_after ->> 3)::uuid))
      order by d."entity" asc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'rank' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" > (v_after ->> 2)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" = (v_after ->> 2)::text and d."id" > (v_after ->> 3)::uuid))))
      order by d."entity" desc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_field_definitions"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_field_definitions"(uuid, jsonb) to authenticated, service_role;

-- One definition the caller may read, or null.
create or replace function "better_supabase"."get_field_definition"(id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."field_definitions"%rowtype;
begin
  select * into v_row from "better_supabase"."field_definitions" d where d."id" = get_field_definition.id;
  if not found then
    return null;
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_fields.read'), false)) then
    return null;
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'entity', v_row."entity",
    'key', v_row."key",
    'label', v_row."label",
    'type', v_row."type",
    'required', v_row."required",
    'sensitive', v_row."sensitive",
    'encrypted', v_row."encrypted",
    'pack', v_row."pack",
    'packVersion', v_row."pack_version",
    'scopeType', v_row."scope_type",
    'scopeId', v_row."scope_id",
    'archivedAt', v_row."archived_at",
    'rank', v_row."rank"
  );
end;
$$;
revoke execute on function "better_supabase"."get_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."get_field_definition"(uuid) to authenticated, service_role;

-- Scopes a field to one parent record, such as one pipeline or one project, so
-- it applies only to the records of that parent. Both arguments null makes it
-- tenant-wide again. The record type must declare the scope type in
-- blocks.custom-fields.options.scopes.
create or replace function "better_supabase"."scope_field_definition"(definition uuid, scope_type text, scope_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_entity text;
  v_before text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select d."tenant_id", d."entity" into v_tenant, v_entity from "better_supabase"."field_definitions" d where d."id" = scope_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (scope_field_definition.scope_type is null) <> (scope_field_definition.scope_id is null) then
    raise exception 'a scope needs both a scope type and a scope id' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
  end if;
  if scope_field_definition.scope_type is not null then
    if btrim(scope_field_definition.scope_id) = '' then
      raise exception 'a scope needs a scope id' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
    end if;
    if not (false) then
      raise exception 'this record type has no scope of that type' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
    end if;
  end if;
  update "better_supabase"."field_definitions" set "scope_type" = scope_field_definition.scope_type, "scope_id" = scope_field_definition.scope_id
  where "id" = scope_field_definition.definition;
  null;
  return jsonb_build_object('id', scope_field_definition.definition);
end;
$$;
revoke execute on function "better_supabase"."scope_field_definition"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."scope_field_definition"(uuid, text, text) to authenticated, service_role;

-- The definitions that apply to one record: the tenant-wide ones of its type
-- and the ones scoped to a parent the record belongs to.
create or replace function "better_supabase"."list_subject_field_definitions"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) order by d."rank" collate "C", d."key"), '[]'::jsonb)
  from "better_supabase"."field_definitions" d
  where d."tenant_id" = list_subject_field_definitions.tenant
    and d."entity" = list_subject_field_definitions.subject_type
    and d."archived_at" is null
    and d."scope_type" is null
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_subject_field_definitions.tenant, 'custom_fields.read'), false))
$$;
revoke execute on function "better_supabase"."list_subject_field_definitions"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_subject_field_definitions"(uuid, text, text) to authenticated, service_role;

-- The ids of the records of one type whose custom fields hold the values in
-- fields ({ <key>: value or list }, every key must match). Sensitive and
-- encrypted fields never match. A list filters on this instead of reading the
-- tables, which only the block's functions can.
create or replace function "better_supabase"."field_filter_subjects"(tenant uuid, subject_type text, fields jsonb)
returns setof text
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_filter_subjects.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if jsonb_typeof(field_filter_subjects.fields) is distinct from 'object' then
    raise exception 'fields is an object of field key to value' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  return query
  select m.subject_id from (
    select y."subject_id" as subject_id, count(distinct f.key) as n
    from jsonb_each(field_filter_subjects.fields) f
    join "better_supabase"."field_definitions" d on d."tenant_id" = field_filter_subjects.tenant
      and d."entity" = field_filter_subjects.subject_type and d."key" = f.key and not d."sensitive" and not coalesce(d."encrypted", false)
    join "better_supabase"."field_values" y on y."definition_id" = d."id"
      and y."tenant_id" = field_filter_subjects.tenant
      and y."subject_type" = field_filter_subjects.subject_type
      and d."scope_type" is null
      and y."value_text" = any(case when jsonb_typeof(f.value) = 'array' then array(select jsonb_array_elements_text(f.value)) else array[f.value #>> '{}'] end)
    group by y."subject_id"
  ) m
  where m.n = (select count(*) from jsonb_each(field_filter_subjects.fields));
end;
$$;
revoke execute on function "better_supabase"."field_filter_subjects"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."field_filter_subjects"(uuid, text, jsonb) to authenticated, service_role;

-- The id of the field a list sorts by, or null when the type has no field with
-- this key that a list may show: a sensitive or encrypted field is never one.
create or replace function "better_supabase"."field_sort_definition"(tenant uuid, subject_type text, key text)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_sort_definition.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  select d."id" into v_id from "better_supabase"."field_definitions" d
  where d."tenant_id" = field_sort_definition.tenant and d."entity" = field_sort_definition.subject_type
    and d."key" = field_sort_definition.key and not d."sensitive" and not coalesce(d."encrypted", false);
  return v_id;
end;
$$;
revoke execute on function "better_supabase"."field_sort_definition"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."field_sort_definition"(uuid, text, text) to authenticated, service_role;

-- One record's value of a field, for a list that sorts by it. It reads one row
-- through the key of tenant, record type, record id and field, and answers
-- null for a sensitive or encrypted field or a caller who may not read fields.
create or replace function "better_supabase"."field_sort_value"(tenant uuid, subject_type text, subject_id text, definition uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select y."value_text" from "better_supabase"."field_values" y
  join "better_supabase"."field_definitions" d on d."id" = y."definition_id"
  where y."tenant_id" = field_sort_value.tenant and y."subject_type" = field_sort_value.subject_type
    and y."subject_id" = field_sort_value.subject_id and y."definition_id" = field_sort_value.definition
    and not d."sensitive" and not coalesce(d."encrypted", false)
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_sort_value.tenant, 'custom_fields.read'), false))
  limit 1
$$;
revoke execute on function "better_supabase"."field_sort_value"(uuid, text, text, uuid) from public, anon;
grant execute on function "better_supabase"."field_sort_value"(uuid, text, text, uuid) to authenticated, service_role;

-- Sets a field's rank key, from rankBetween over its neighbours' keys.
create or replace function "better_supabase"."rank_field_definition"(definition uuid, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_field_definition.rank is null or rank_field_definition.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'CUSTOM_FIELD_RANK_INVALID';
  end if;
  select "tenant_id" into v_tenant from "better_supabase"."field_definitions" where "id" = rank_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  update "better_supabase"."field_definitions" set "rank" = rank_field_definition.rank where "id" = rank_field_definition.definition;
  return true;
end;
$$;
revoke execute on function "better_supabase"."rank_field_definition"(uuid, text) from public, anon;
grant execute on function "better_supabase"."rank_field_definition"(uuid, text) to authenticated, service_role;

-- Installs a field pack (apiVersion 1): { key, version, subjects: { <type>:
-- [{ key, label, type, required?, sensitive?, permission? }] } }. A definition
-- is matched by (pack, key), so a second install changes nothing.
create or replace function "better_supabase"."install_field_pack"(tenant uuid, pack jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := install_field_pack.pack ->> 'key';
  v_version integer;
  v_entity text;
  v_fields jsonb;
  v_field jsonb;
  v_field_key text;
  v_label text;
  v_type text;
  v_required boolean;
  v_sensitive boolean;
  v_permission text;
  v_row record;
  v_id uuid;
  v_last text;
  v_rank text;
  v_created integer := 0;
  v_updated integer := 0;
  v_unchanged integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', install_field_pack.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if jsonb_typeof(install_field_pack.pack) is distinct from 'object' or install_field_pack.pack ->> 'apiVersion' is distinct from '1' then
    raise exception 'a field pack is an object with apiVersion 1' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_.-]{0,62}$' then
    raise exception 'a field pack needs a key in lower case' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  begin
    v_version := (install_field_pack.pack ->> 'version')::integer;
  exception when invalid_text_representation or numeric_value_out_of_range then
    v_version := null;
  end;
  if v_version is null or v_version < 1 then
    raise exception 'a field pack needs a version of 1 or more' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  if jsonb_typeof(install_field_pack.pack -> 'subjects') is distinct from 'object' then
    raise exception 'a field pack needs subjects: { <type>: fields }' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;

  for v_entity, v_fields in select s.key, s.value from jsonb_each(install_field_pack.pack -> 'subjects') s order by s.key loop
    
    if jsonb_typeof(v_fields) is distinct from 'array' then
      raise exception 'the fields of a subject type are a list' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
    end if;
    for v_field in select f.value from jsonb_array_elements(v_fields) f loop
      if jsonb_typeof(v_field) is distinct from 'object' then
        raise exception 'a field is an object of key, label and type' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      v_field_key := v_field ->> 'key';
      v_label := v_field ->> 'label';
      v_type := v_field ->> 'type';
      v_permission := nullif(v_field ->> 'permission', '');
      if v_field_key is null or v_field_key !~ '^[a-z][a-z0-9_.-]{0,62}$' or v_label is null or btrim(v_label) = '' then
        raise exception 'a field needs a key in lower case and a label' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      if v_type is null or v_type not in ('text', 'number', 'date', 'bool', 'option', 'json', 'email', 'url', 'multi_option', 'user', 'rating', 'currency', 'bsn', 'iban', 'phone_e164') then
        raise exception 'a field needs one of the custom field types' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      if (v_field ? 'required' and jsonb_typeof(v_field -> 'required') <> 'boolean') or (v_field ? 'sensitive' and jsonb_typeof(v_field -> 'sensitive') <> 'boolean') then
        raise exception 'required and sensitive are booleans' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      v_required := coalesce((v_field ->> 'required')::boolean, false);
      v_sensitive := coalesce((v_field ->> 'sensitive')::boolean, false);

      select d."id" as id, d."pack" as pack, d."pack_version" as version, d."label" as label, d."type" as type,
        d."required" as required, d."sensitive" as sensitive, d."permission" as permission
      into v_row
      from "better_supabase"."field_definitions" d
      where d."tenant_id" = install_field_pack.tenant and d."entity" = v_entity and d."key" = v_field_key;

      if not found then
        select max(d."rank" collate "C") into v_last from "better_supabase"."field_definitions" d
        where d."tenant_id" = install_field_pack.tenant and d."entity" = v_entity;
        v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
        insert into "better_supabase"."field_definitions" ("tenant_id", "entity", "key", "label", "type", "required", "sensitive", "permission", "pack", "pack_version", "rank")
        values (install_field_pack.tenant, v_entity, v_field_key, v_label, v_type, v_required, v_sensitive, v_permission, v_key, v_version, v_rank)
        returning "id" into v_id;
        v_created := v_created + 1;
        null;
      elsif v_row.pack is distinct from v_key then
        raise exception 'the field already exists and doesn''t belong to this pack' using errcode = '23505', hint = 'CUSTOM_FIELD_PACK_CONFLICT';
      elsif v_row.label = v_label and v_row.type = v_type and v_row.required = v_required and v_row.sensitive = v_sensitive
        and v_row.permission is not distinct from v_permission and v_row.version is not distinct from v_version then
        v_unchanged := v_unchanged + 1;
      else
        update "better_supabase"."field_definitions" set "label" = v_label, "type" = v_type, "required" = v_required, "sensitive" = v_sensitive,
          "permission" = v_permission, "pack_version" = v_version
        where "id" = v_row.id;
        v_updated := v_updated + 1;
        null;
      end if;
    end loop;
  end loop;
  return jsonb_build_object('pack', v_key, 'version', v_version, 'created', v_created, 'updated', v_updated, 'unchanged', v_unchanged);
end;
$$;
revoke execute on function "better_supabase"."install_field_pack"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."install_field_pack"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."field_definitions" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."field_definitions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."field_definitions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."field_definitions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."field_values" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."field_values" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."field_values" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."field_values" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What custom-fields declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_custom_fields"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"custom-fields","level":3,"operations":{"manage":"custom_fields.manage","read":"custom_fields.read","sensitive":"custom_fields.read_sensitive"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_custom_fields"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_custom_fields"() to service_role;

-- blocks.custom-fields.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."bsb_valid_bsn"(value text)
returns boolean
language sql
immutable
security invoker
set search_path = ''
as $$ select "better_supabase"."bsb_valid_bsn"($1) $$;
revoke execute on function "api"."bsb_valid_bsn"(text) from public, anon;
grant execute on function "api"."bsb_valid_bsn"(text) to authenticated, service_role;

create or replace function "api"."bsb_valid_iban"(value text)
returns boolean
language sql
immutable
security invoker
set search_path = ''
as $$ select "better_supabase"."bsb_valid_iban"($1) $$;
revoke execute on function "api"."bsb_valid_iban"(text) from public, anon;
grant execute on function "api"."bsb_valid_iban"(text) to authenticated, service_role;

create or replace function "api"."upsert_field_definition"(tenant uuid, entity text, key text, label text, type text, sensitive boolean)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_field_definition"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."upsert_field_definition"(uuid, text, text, text, text, boolean) from public, anon;
grant execute on function "api"."upsert_field_definition"(uuid, text, text, text, text, boolean) to authenticated, service_role;

create or replace function "api"."get_field_values"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_field_values"($1, $2, $3) $$;
revoke execute on function "api"."get_field_values"(uuid, text, text) from public, anon;
grant execute on function "api"."get_field_values"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."get_field_values_for_subjects"(tenant uuid, subject_type text, subject_ids text[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_field_values_for_subjects"($1, $2, $3) $$;
revoke execute on function "api"."get_field_values_for_subjects"(uuid, text, text[]) from public, anon;
grant execute on function "api"."get_field_values_for_subjects"(uuid, text, text[]) to authenticated, service_role;

create or replace function "api"."set_field_value"(tenant uuid, subject_type text, subject_id text, definition uuid, value text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_field_value"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."set_field_value"(uuid, text, text, uuid, text) from public, anon;
grant execute on function "api"."set_field_value"(uuid, text, text, uuid, text) to authenticated, service_role;

create or replace function "api"."update_field_value"(value_id uuid, value text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."update_field_value"($1, $2) $$;
revoke execute on function "api"."update_field_value"(uuid, text) from public, anon;
grant execute on function "api"."update_field_value"(uuid, text) to authenticated, service_role;

create or replace function "api"."delete_field_value"(value_id uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_field_value"($1) $$;
revoke execute on function "api"."delete_field_value"(uuid) from public, anon;
grant execute on function "api"."delete_field_value"(uuid) to authenticated, service_role;

create or replace function "api"."archive_field_definition"(definition uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."archive_field_definition"($1) $$;
revoke execute on function "api"."archive_field_definition"(uuid) from public, anon;
grant execute on function "api"."archive_field_definition"(uuid) to authenticated, service_role;

create or replace function "api"."restore_field_definition"(definition uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."restore_field_definition"($1) $$;
revoke execute on function "api"."restore_field_definition"(uuid) from public, anon;
grant execute on function "api"."restore_field_definition"(uuid) to authenticated, service_role;

create or replace function "api"."purge_field_definition"(definition uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."purge_field_definition"($1) $$;
revoke execute on function "api"."purge_field_definition"(uuid) from public, anon;
grant execute on function "api"."purge_field_definition"(uuid) to authenticated, service_role;

create or replace function "api"."list_field_definitions"(tenant uuid, entity text, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_field_definitions"($1, $2, $3) $$;
revoke execute on function "api"."list_field_definitions"(uuid, text, boolean) from public, anon;
grant execute on function "api"."list_field_definitions"(uuid, text, boolean) to authenticated, service_role;

create or replace function "api"."page_field_definitions"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_field_definitions"($1, $2) $$;
revoke execute on function "api"."page_field_definitions"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_field_definitions"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_field_definition"(id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_field_definition"($1) $$;
revoke execute on function "api"."get_field_definition"(uuid) from public, anon;
grant execute on function "api"."get_field_definition"(uuid) to authenticated, service_role;

create or replace function "api"."scope_field_definition"(definition uuid, scope_type text, scope_id text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."scope_field_definition"($1, $2, $3) $$;
revoke execute on function "api"."scope_field_definition"(uuid, text, text) from public, anon;
grant execute on function "api"."scope_field_definition"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."list_subject_field_definitions"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_subject_field_definitions"($1, $2, $3) $$;
revoke execute on function "api"."list_subject_field_definitions"(uuid, text, text) from public, anon;
grant execute on function "api"."list_subject_field_definitions"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."field_filter_subjects"(tenant uuid, subject_type text, fields jsonb)
returns setof text
language sql
stable
security invoker
set search_path = ''
as $$ select * from "better_supabase"."field_filter_subjects"($1, $2, $3) $$;
revoke execute on function "api"."field_filter_subjects"(uuid, text, jsonb) from public, anon;
grant execute on function "api"."field_filter_subjects"(uuid, text, jsonb) to authenticated, service_role;

create or replace function "api"."field_sort_definition"(tenant uuid, subject_type text, key text)
returns uuid
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."field_sort_definition"($1, $2, $3) $$;
revoke execute on function "api"."field_sort_definition"(uuid, text, text) from public, anon;
grant execute on function "api"."field_sort_definition"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."field_sort_value"(tenant uuid, subject_type text, subject_id text, definition uuid)
returns text
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."field_sort_value"($1, $2, $3, $4) $$;
revoke execute on function "api"."field_sort_value"(uuid, text, text, uuid) from public, anon;
grant execute on function "api"."field_sort_value"(uuid, text, text, uuid) to authenticated, service_role;

create or replace function "api"."rank_field_definition"(definition uuid, rank text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."rank_field_definition"($1, $2) $$;
revoke execute on function "api"."rank_field_definition"(uuid, text) from public, anon;
grant execute on function "api"."rank_field_definition"(uuid, text) to authenticated, service_role;

create or replace function "api"."install_field_pack"(tenant uuid, pack jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."install_field_pack"($1, $2) $$;
revoke execute on function "api"."install_field_pack"(uuid, jsonb) from public, anon;
grant execute on function "api"."install_field_pack"(uuid, jsonb) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_061_custom_fields.sql
-- better-supabase module: custom-fields
-- @bsb-block-data custom-fields
-- @bsb-hash sha256:f7d12d0b0287e6c1c7a3759db1eedc75045691767e9b49c4425f0f8caf23375c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('custom-fields', 6, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_061_custom_fields.sql
-- better-supabase module: custom-fields
-- @bsb-block custom-fields@6 managed
-- @bsb-hash sha256:5bb6afe1e3f23d52ea6c6bbd5ef4e92031fb0265690393838118f9b7fc539bc8
-- Field definitions, options and typed values. A sensitive value is readable only with the field's permission. Inline layout stores the definition on the value row.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create or replace function "better_supabase"."bsb_valid_bsn"(value text)
returns boolean
language sql
immutable
strict
parallel safe
set search_path = ''
as $$
  select case
    when value !~ '^[0-9]{9}$' or value = '000000000' then false
    else (
      select sum(substr(value, i, 1)::integer * case when i = 9 then -1 else 10 - i end)
      from generate_series(1, 9) as i
    ) % 11 = 0
  end
$$;
revoke execute on function "better_supabase"."bsb_valid_bsn"(text) from public, anon;
grant execute on function "better_supabase"."bsb_valid_bsn"(text) to authenticated, service_role;
create or replace function "better_supabase"."bsb_valid_iban"(value text)
returns boolean
language sql
immutable
strict
parallel safe
set search_path = ''
as $$
  select case
    when value !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$' then false
    else (
      select string_agg(case when ascii(c.ch) between 65 and 90 then (ascii(c.ch) - 55)::text else c.ch end, '' order by c.n)
      from regexp_split_to_table(substr(value, 5) || substr(value, 1, 4), '') with ordinality as c(ch, n)
    )::numeric % 97 = 1
  end
$$;
revoke execute on function "better_supabase"."bsb_valid_iban"(text) from public, anon;
grant execute on function "better_supabase"."bsb_valid_iban"(text) to authenticated, service_role;
-- A sensitive value is returned only when the caller holds the field's
-- permission, or custom_fields.sensitive.read when the field names none.
-- better_supabase.field_definitions is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."field_definitions" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."field_definitions" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."field_definitions" add column if not exists "entity" text;
alter table "better_supabase"."field_definitions" add column if not exists "key" text;
alter table "better_supabase"."field_definitions" add column if not exists "label" text;
alter table "better_supabase"."field_definitions" add column if not exists "type" text;
alter table "better_supabase"."field_definitions" add column if not exists "required" boolean not null default false;
alter table "better_supabase"."field_definitions" add column if not exists "sensitive" boolean not null default false;
alter table "better_supabase"."field_definitions" add column if not exists "permission" text;
alter table "better_supabase"."field_definitions" add column if not exists "encrypted" boolean not null default false;
alter table "better_supabase"."field_definitions" add column if not exists "pack" text;
alter table "better_supabase"."field_definitions" add column if not exists "pack_version" integer;
alter table "better_supabase"."field_definitions" add column if not exists "scope_type" text;
alter table "better_supabase"."field_definitions" add column if not exists "scope_id" text;
alter table "better_supabase"."field_definitions" add column if not exists "rank" text collate "C" not null default 'V';
create index if not exists "field_definitions_id_idx" on "better_supabase"."field_definitions" ("id");
alter table "better_supabase"."field_definitions" enable row level security;
grant select on "better_supabase"."field_definitions" to authenticated;
grant all on "better_supabase"."field_definitions" to service_role;
-- better_supabase.field_values is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."field_values" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."field_values" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."field_values" add column if not exists "definition_id" uuid references "better_supabase"."field_definitions" ("id") on delete cascade;
alter table "better_supabase"."field_values" add column if not exists "subject_type" text;
alter table "better_supabase"."field_values" add column if not exists "subject_id" text;
alter table "better_supabase"."field_values" add column if not exists "value_text" text;
alter table "better_supabase"."field_values" add column if not exists "value_number" numeric;
alter table "better_supabase"."field_values" add column if not exists "value_date" date;
alter table "better_supabase"."field_values" add column if not exists "value_bool" boolean;
alter table "better_supabase"."field_values" add column if not exists "option_id" uuid;
alter table "better_supabase"."field_values" add column if not exists "value_json" jsonb;
create index if not exists "field_values_id_idx" on "better_supabase"."field_values" ("id");
alter table "better_supabase"."field_values" enable row level security;
grant select on "better_supabase"."field_values" to authenticated;
grant all on "better_supabase"."field_values" to service_role;
create index if not exists field_values_definition_idx on "better_supabase"."field_values" ("definition_id");
alter table "better_supabase"."field_definitions" add column if not exists "archived_at" timestamptz;

create or replace function "better_supabase"."upsert_field_definition"(tenant uuid, entity text, key text, label text, type text, sensitive boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_inserted boolean;
  v_last text;
  v_rank text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', upsert_field_definition.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  select max(d."rank" collate "C") into v_last from "better_supabase"."field_definitions" d
    where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity;
  v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
  if exists (select 1 from "better_supabase"."field_definitions" d
    where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity
      and d."key" = upsert_field_definition.key and d."archived_at" is not null) then
    raise exception 'field is archived; restore it first' using errcode = '55000', hint = 'CUSTOM_FIELD_ARCHIVED';
  end if;
  if not (auth.role() = 'service_role') and not coalesce(upsert_field_definition.sensitive, false) and exists (select 1 from "better_supabase"."field_definitions" d
    where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity
      and d."key" = upsert_field_definition.key and d."sensitive"
      and not coalesce(better_supabase.can('tenant', upsert_field_definition.tenant, coalesce(d."permission", 'custom_fields.read_sensitive')), false)) then
    raise exception 'only a holder of the sensitive permission may make a field not sensitive' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  insert into "better_supabase"."field_definitions" ("tenant_id", "entity", "key", "label", "type", "sensitive", "rank")
  values (upsert_field_definition.tenant, upsert_field_definition.entity, upsert_field_definition.key, upsert_field_definition.label, upsert_field_definition.type, coalesce(upsert_field_definition.sensitive, false), v_rank)
  on conflict ("tenant_id", "entity", "key")
  do update set "label" = excluded."label", "sensitive" = excluded."sensitive"
  returning "id", xmax = 0 into v_id, v_inserted;
  if v_inserted then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "better_supabase"."upsert_field_definition"(uuid, text, text, text, text, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_field_definition"(uuid, text, text, text, text, boolean) to authenticated, service_role;
create or replace function "better_supabase"."get_field_values"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_values jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object('id', v."id", 'text', v."value_text")), '[]'::jsonb)
  into v_values
  from "better_supabase"."field_values" v
  left join "better_supabase"."field_definitions" d on d."id" = v."definition_id"
  where v."tenant_id" = get_field_values.tenant
    and v."subject_type" = get_field_values.subject_type
    and v."subject_id" = get_field_values.subject_id
    and d."scope_type" is null
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', get_field_values.tenant, 'custom_fields.read'), false))
    and (not coalesce(d."sensitive", false)
        or coalesce(better_supabase.can('tenant', v."tenant_id", coalesce(d."permission", 'custom_fields.read_sensitive')), false));
  return v_values;
end;
$$;
revoke execute on function "better_supabase"."get_field_values"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."get_field_values"(uuid, text, text) to authenticated, service_role;

-- Plain custom field values with definition metadata for up to 200 distinct
-- subjects of one type, keyed by subject id. Sensitive and encrypted fields are
-- excluded for every caller.

create or replace function "better_supabase"."get_field_values_for_subjects"(tenant uuid, subject_type text, subject_ids text[])
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ids text[];
  v_values jsonb;
begin
  select coalesce(array_agg(s.id), '{}'::text[]) into v_ids
  from (
    select distinct u as id
    from unnest(coalesce(get_field_values_for_subjects.subject_ids, '{}'::text[])) u
    where u is not null
    limit 201
  ) s;
  if cardinality(v_ids) > 200 then
    raise exception 'at most 200 distinct subject ids per batch' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if cardinality(v_ids) = 0 then
    return '{}'::jsonb;
  end if;
  with requested(id) as (
    select u from unnest(v_ids) u
  ),
  allowed as materialized (
    select req.id
    from requested req
    where auth.role() = 'service_role'
      or coalesce(better_supabase.can('tenant', get_field_values_for_subjects.tenant, 'custom_fields.read'), false)
  ),
  grouped as (
    select
      a.id as subject_id,
      jsonb_agg(
        jsonb_build_object(
          'id', v."id",
          'text', v."value_text",
          'definitionId', d."id",
          'key', d."key",
          'label', d."label",
          'type', d."type",
          'rank', d."rank"
        )
        order by d."rank" collate "C", d."key", v."id"
      ) as items
    from allowed a
    join "better_supabase"."field_values" v
      on v."tenant_id" = get_field_values_for_subjects.tenant
     and v."subject_type" = get_field_values_for_subjects.subject_type
     and v."subject_id" = a.id
    join "better_supabase"."field_definitions" d
      on d."id" = v."definition_id"
     and d."tenant_id" = get_field_values_for_subjects.tenant
     and d."entity" = get_field_values_for_subjects.subject_type
    where not coalesce(d."sensitive", false) and not coalesce(d."encrypted", false)
      and d."scope_type" is null
    group by a.id
  )
  select
    coalesce(jsonb_object_agg(req.id, coalesce(g.items, '[]'::jsonb)), '{}'::jsonb)
  into v_values
  from requested req
  left join grouped g on g.subject_id = req.id;
  return v_values;
end;
$$;
revoke execute on function "better_supabase"."get_field_values_for_subjects"(uuid, text, text[]) from public, anon;
grant execute on function "better_supabase"."get_field_values_for_subjects"(uuid, text, text[]) to authenticated, service_role;
create or replace function "better_supabase"."set_field_value"(tenant uuid, subject_type text, subject_id text, definition uuid, value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', set_field_value.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and d."archived_at" is not null) then
    raise exception 'field is archived; restore it first' using errcode = '55000', hint = 'CUSTOM_FIELD_ARCHIVED';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and not (case d."type" when 'bsn' then "better_supabase"."bsb_valid_bsn"(set_field_value.value) when 'iban' then "better_supabase"."bsb_valid_iban"(set_field_value.value) when 'phone_e164' then set_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and not (d."scope_type" is null)) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_MISMATCH';
  end if;
  insert into "better_supabase"."field_values" ("tenant_id", "definition_id", "subject_type", "subject_id", "value_text")
  values (set_field_value.tenant, set_field_value.definition, set_field_value.subject_type, set_field_value.subject_id, set_field_value.value)
  on conflict ("tenant_id", "subject_type", "subject_id", "definition_id")
  do update set "value_text" = excluded."value_text"
  returning "id" into v_id;
  null;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "better_supabase"."set_field_value"(uuid, text, text, uuid, text) from public, anon;
grant execute on function "better_supabase"."set_field_value"(uuid, text, text, uuid, text) to authenticated, service_role;

-- Changes the value of one field value row. The row's subject and field stay.
create or replace function "better_supabase"."update_field_value"(value_id uuid, value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_type text;
  v_subject text;
  v_definition uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."tenant_id", v."subject_type", v."subject_id", v."definition_id"
  into v_tenant, v_type, v_subject, v_definition
  from "better_supabase"."field_values" v where v."id" = update_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and not (case d."type" when 'bsn' then "better_supabase"."bsb_valid_bsn"(update_field_value.value) when 'iban' then "better_supabase"."bsb_valid_iban"(update_field_value.value) when 'phone_e164' then update_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and not (d."scope_type" is null)) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_MISMATCH';
  end if;
  update "better_supabase"."field_values" set "value_text" = update_field_value.value
  where "id" = update_field_value.value_id;
  null;
  return jsonb_build_object('id', update_field_value.value_id);
end;
$$;
revoke execute on function "better_supabase"."update_field_value"(uuid, text) from public, anon;
grant execute on function "better_supabase"."update_field_value"(uuid, text) to authenticated, service_role;

-- Removes one field value.
create or replace function "better_supabase"."delete_field_value"(value_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_type text;
  v_subject text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."tenant_id", v."subject_type", v."subject_id"
  into v_tenant, v_type, v_subject
  from "better_supabase"."field_values" v where v."id" = delete_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to delete this field value' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to delete fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  delete from "better_supabase"."field_values" where "id" = delete_field_value.value_id;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_field_value"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_field_value"(uuid) to authenticated, service_role;

-- Archives a field: it leaves list_field_definitions and upsert_field_definition and set_field_value refuse it. Its values stay and stay readable. Needs the manage key; archiving an archived field returns it unchanged.
create or replace function "better_supabase"."archive_field_definition"(definition uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_archived timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id", "archived_at" into v_tenant, v_archived from "better_supabase"."field_definitions" where "id" = archive_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (v_archived is not null) = true then
    return jsonb_build_object('id', archive_field_definition.definition, 'archivedAt', v_archived);
  end if;
  update "better_supabase"."field_definitions" set "archived_at" = now() where "id" = archive_field_definition.definition
  returning "archived_at" into v_archived;
  null;
  return jsonb_build_object('id', archive_field_definition.definition, 'archivedAt', v_archived);
end;
$$;
revoke execute on function "better_supabase"."archive_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_field_definition"(uuid) to authenticated, service_role;

-- Restores an archived field. Needs the manage key; restoring one that is not archived returns it unchanged.
create or replace function "better_supabase"."restore_field_definition"(definition uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_archived timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id", "archived_at" into v_tenant, v_archived from "better_supabase"."field_definitions" where "id" = restore_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (v_archived is not null) = false then
    return jsonb_build_object('id', restore_field_definition.definition, 'archivedAt', v_archived);
  end if;
  update "better_supabase"."field_definitions" set "archived_at" = null where "id" = restore_field_definition.definition
  returning "archived_at" into v_archived;
  null;
  return jsonb_build_object('id', restore_field_definition.definition, 'archivedAt', v_archived);
end;
$$;
revoke execute on function "better_supabase"."restore_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_field_definition"(uuid) to authenticated, service_role;

-- Deletes a field for good with every value stored under it; archive keeps
-- them. Needs 'custom_fields.manage', which falls back to the manage key.

create or replace function "better_supabase"."purge_field_definition"(definition uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id" into v_tenant from "better_supabase"."field_definitions" where "id" = purge_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to purge custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  delete from "better_supabase"."field_definitions" where "id" = purge_field_definition.definition;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."purge_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."purge_field_definition"(uuid) to authenticated, service_role;


-- The definitions of one entity in display order. Archived fields stay out
-- unless include_archived is true.

create or replace function "better_supabase"."list_field_definitions"(tenant uuid, entity text, include_archived boolean default false)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) order by d."rank" collate "C", d."key"), '[]'::jsonb)
  from "better_supabase"."field_definitions" d
  where d."tenant_id" = list_field_definitions.tenant
    and d."entity" = list_field_definitions.entity
    and (coalesce(list_field_definitions.include_archived, false) or d."archived_at" is null)
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_field_definitions.tenant, 'custom_fields.read'), false))
$$;
revoke execute on function "better_supabase"."list_field_definitions"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."list_field_definitions"(uuid, text, boolean) to authenticated, service_role;

-- One entity's definitions as a keyset page in display order (ADR 1077).
-- filters is { entity, type (each a value or a list), sensitive (true keeps
-- sensitive fields), archived (true adds archived fields), search (key,
-- label), sort (key, label, type${rank === "" ? "" : ", rank"}), direction, facet, count, limit, after,
-- paged, total, totalCap }.
create or replace function "better_supabase"."page_field_definitions"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_field_definitions.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', page_field_definitions.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('entity', 'type') then
      raise exception 'facet is one of entity, type' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
    end if;
    with s as (
      select (case v_facet when 'entity' then (d."entity")::text when 'type' then (d."type"::text)::text end) as v
      from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'label', 'type', 'rank') then
    raise exception 'sort is one of key, label, type, rank' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."rank" collate "C", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::text, (v_after ->> 3)::uuid))
      order by d."entity" asc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" > (v_after ->> 2)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" = (v_after ->> 2)::text and d."id" > (v_after ->> 3)::uuid))))
      order by d."entity" desc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by d."entity" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."key" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."key" = (v_after ->> 1)::text and d."id" > (v_after ->> 2)::uuid))))
      order by d."entity" desc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'label' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((lower(d."label"))::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (lower(d."label"), d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(d."label") asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'label' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((lower(d."label"))::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (lower(d."label") <= (v_after ->> 0)::text and ((lower(d."label") < (v_after ->> 0)::text) or (lower(d."label") = (v_after ->> 0)::text and d."id" > (v_after ->> 1)::uuid))))
      order by lower(d."label") desc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'type' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."type"::text)::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."type"::text, d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by d."type"::text asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'type' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."type"::text)::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."type"::text <= (v_after ->> 0)::text and ((d."type"::text < (v_after ->> 0)::text) or (d."type"::text = (v_after ->> 0)::text and d."id" > (v_after ->> 1)::uuid))))
      order by d."type"::text desc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'rank' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."rank" collate "C", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::text, (v_after ->> 3)::uuid))
      order by d."entity" asc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'rank' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" > (v_after ->> 2)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" = (v_after ->> 2)::text and d."id" > (v_after ->> 3)::uuid))))
      order by d."entity" desc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_field_definitions"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_field_definitions"(uuid, jsonb) to authenticated, service_role;

-- One definition the caller may read, or null.
create or replace function "better_supabase"."get_field_definition"(id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."field_definitions"%rowtype;
begin
  select * into v_row from "better_supabase"."field_definitions" d where d."id" = get_field_definition.id;
  if not found then
    return null;
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_fields.read'), false)) then
    return null;
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'entity', v_row."entity",
    'key', v_row."key",
    'label', v_row."label",
    'type', v_row."type",
    'required', v_row."required",
    'sensitive', v_row."sensitive",
    'encrypted', v_row."encrypted",
    'pack', v_row."pack",
    'packVersion', v_row."pack_version",
    'scopeType', v_row."scope_type",
    'scopeId', v_row."scope_id",
    'archivedAt', v_row."archived_at",
    'rank', v_row."rank"
  );
end;
$$;
revoke execute on function "better_supabase"."get_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."get_field_definition"(uuid) to authenticated, service_role;

-- Scopes a field to one parent record, such as one pipeline or one project, so
-- it applies only to the records of that parent. Both arguments null makes it
-- tenant-wide again. The record type must declare the scope type in
-- blocks.custom-fields.options.scopes.
create or replace function "better_supabase"."scope_field_definition"(definition uuid, scope_type text, scope_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_entity text;
  v_before text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select d."tenant_id", d."entity" into v_tenant, v_entity from "better_supabase"."field_definitions" d where d."id" = scope_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (scope_field_definition.scope_type is null) <> (scope_field_definition.scope_id is null) then
    raise exception 'a scope needs both a scope type and a scope id' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
  end if;
  if scope_field_definition.scope_type is not null then
    if btrim(scope_field_definition.scope_id) = '' then
      raise exception 'a scope needs a scope id' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
    end if;
    if not (false) then
      raise exception 'this record type has no scope of that type' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
    end if;
  end if;
  update "better_supabase"."field_definitions" set "scope_type" = scope_field_definition.scope_type, "scope_id" = scope_field_definition.scope_id
  where "id" = scope_field_definition.definition;
  null;
  return jsonb_build_object('id', scope_field_definition.definition);
end;
$$;
revoke execute on function "better_supabase"."scope_field_definition"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."scope_field_definition"(uuid, text, text) to authenticated, service_role;

-- The definitions that apply to one record: the tenant-wide ones of its type
-- and the ones scoped to a parent the record belongs to.
create or replace function "better_supabase"."list_subject_field_definitions"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) order by d."rank" collate "C", d."key"), '[]'::jsonb)
  from "better_supabase"."field_definitions" d
  where d."tenant_id" = list_subject_field_definitions.tenant
    and d."entity" = list_subject_field_definitions.subject_type
    and d."archived_at" is null
    and d."scope_type" is null
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_subject_field_definitions.tenant, 'custom_fields.read'), false))
$$;
revoke execute on function "better_supabase"."list_subject_field_definitions"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_subject_field_definitions"(uuid, text, text) to authenticated, service_role;

-- The ids of the records of one type whose custom fields hold the values in
-- fields ({ <key>: value or list }, every key must match). Sensitive and
-- encrypted fields never match. A list filters on this instead of reading the
-- tables, which only the block's functions can.
create or replace function "better_supabase"."field_filter_subjects"(tenant uuid, subject_type text, fields jsonb)
returns setof text
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_filter_subjects.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if jsonb_typeof(field_filter_subjects.fields) is distinct from 'object' then
    raise exception 'fields is an object of field key to value' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  return query
  select m.subject_id from (
    select y."subject_id" as subject_id, count(distinct f.key) as n
    from jsonb_each(field_filter_subjects.fields) f
    join "better_supabase"."field_definitions" d on d."tenant_id" = field_filter_subjects.tenant
      and d."entity" = field_filter_subjects.subject_type and d."key" = f.key and not d."sensitive" and not coalesce(d."encrypted", false)
    join "better_supabase"."field_values" y on y."definition_id" = d."id"
      and y."tenant_id" = field_filter_subjects.tenant
      and y."subject_type" = field_filter_subjects.subject_type
      and d."scope_type" is null
      and y."value_text" = any(case when jsonb_typeof(f.value) = 'array' then array(select jsonb_array_elements_text(f.value)) else array[f.value #>> '{}'] end)
    group by y."subject_id"
  ) m
  where m.n = (select count(*) from jsonb_each(field_filter_subjects.fields));
end;
$$;
revoke execute on function "better_supabase"."field_filter_subjects"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."field_filter_subjects"(uuid, text, jsonb) to authenticated, service_role;

-- The id of the field a list sorts by, or null when the type has no field with
-- this key that a list may show: a sensitive or encrypted field is never one.
create or replace function "better_supabase"."field_sort_definition"(tenant uuid, subject_type text, key text)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_sort_definition.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  select d."id" into v_id from "better_supabase"."field_definitions" d
  where d."tenant_id" = field_sort_definition.tenant and d."entity" = field_sort_definition.subject_type
    and d."key" = field_sort_definition.key and not d."sensitive" and not coalesce(d."encrypted", false);
  return v_id;
end;
$$;
revoke execute on function "better_supabase"."field_sort_definition"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."field_sort_definition"(uuid, text, text) to authenticated, service_role;

-- One record's value of a field, for a list that sorts by it. It reads one row
-- through the key of tenant, record type, record id and field, and answers
-- null for a sensitive or encrypted field or a caller who may not read fields.
create or replace function "better_supabase"."field_sort_value"(tenant uuid, subject_type text, subject_id text, definition uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select y."value_text" from "better_supabase"."field_values" y
  join "better_supabase"."field_definitions" d on d."id" = y."definition_id"
  where y."tenant_id" = field_sort_value.tenant and y."subject_type" = field_sort_value.subject_type
    and y."subject_id" = field_sort_value.subject_id and y."definition_id" = field_sort_value.definition
    and not d."sensitive" and not coalesce(d."encrypted", false)
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_sort_value.tenant, 'custom_fields.read'), false))
  limit 1
$$;
revoke execute on function "better_supabase"."field_sort_value"(uuid, text, text, uuid) from public, anon;
grant execute on function "better_supabase"."field_sort_value"(uuid, text, text, uuid) to authenticated, service_role;

-- Sets a field's rank key, from rankBetween over its neighbours' keys.
create or replace function "better_supabase"."rank_field_definition"(definition uuid, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_field_definition.rank is null or rank_field_definition.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'CUSTOM_FIELD_RANK_INVALID';
  end if;
  select "tenant_id" into v_tenant from "better_supabase"."field_definitions" where "id" = rank_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  update "better_supabase"."field_definitions" set "rank" = rank_field_definition.rank where "id" = rank_field_definition.definition;
  return true;
end;
$$;
revoke execute on function "better_supabase"."rank_field_definition"(uuid, text) from public, anon;
grant execute on function "better_supabase"."rank_field_definition"(uuid, text) to authenticated, service_role;

-- Installs a field pack (apiVersion 1): { key, version, subjects: { <type>:
-- [{ key, label, type, required?, sensitive?, permission? }] } }. A definition
-- is matched by (pack, key), so a second install changes nothing.
create or replace function "better_supabase"."install_field_pack"(tenant uuid, pack jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := install_field_pack.pack ->> 'key';
  v_version integer;
  v_entity text;
  v_fields jsonb;
  v_field jsonb;
  v_field_key text;
  v_label text;
  v_type text;
  v_required boolean;
  v_sensitive boolean;
  v_permission text;
  v_row record;
  v_id uuid;
  v_last text;
  v_rank text;
  v_created integer := 0;
  v_updated integer := 0;
  v_unchanged integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', install_field_pack.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if jsonb_typeof(install_field_pack.pack) is distinct from 'object' or install_field_pack.pack ->> 'apiVersion' is distinct from '1' then
    raise exception 'a field pack is an object with apiVersion 1' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_.-]{0,62}$' then
    raise exception 'a field pack needs a key in lower case' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  begin
    v_version := (install_field_pack.pack ->> 'version')::integer;
  exception when invalid_text_representation or numeric_value_out_of_range then
    v_version := null;
  end;
  if v_version is null or v_version < 1 then
    raise exception 'a field pack needs a version of 1 or more' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  if jsonb_typeof(install_field_pack.pack -> 'subjects') is distinct from 'object' then
    raise exception 'a field pack needs subjects: { <type>: fields }' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;

  for v_entity, v_fields in select s.key, s.value from jsonb_each(install_field_pack.pack -> 'subjects') s order by s.key loop
    
    if jsonb_typeof(v_fields) is distinct from 'array' then
      raise exception 'the fields of a subject type are a list' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
    end if;
    for v_field in select f.value from jsonb_array_elements(v_fields) f loop
      if jsonb_typeof(v_field) is distinct from 'object' then
        raise exception 'a field is an object of key, label and type' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      v_field_key := v_field ->> 'key';
      v_label := v_field ->> 'label';
      v_type := v_field ->> 'type';
      v_permission := nullif(v_field ->> 'permission', '');
      if v_field_key is null or v_field_key !~ '^[a-z][a-z0-9_.-]{0,62}$' or v_label is null or btrim(v_label) = '' then
        raise exception 'a field needs a key in lower case and a label' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      if v_type is null or v_type not in ('text', 'number', 'date', 'bool', 'option', 'json', 'email', 'url', 'multi_option', 'user', 'rating', 'currency', 'bsn', 'iban', 'phone_e164') then
        raise exception 'a field needs one of the custom field types' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      if (v_field ? 'required' and jsonb_typeof(v_field -> 'required') <> 'boolean') or (v_field ? 'sensitive' and jsonb_typeof(v_field -> 'sensitive') <> 'boolean') then
        raise exception 'required and sensitive are booleans' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      v_required := coalesce((v_field ->> 'required')::boolean, false);
      v_sensitive := coalesce((v_field ->> 'sensitive')::boolean, false);

      select d."id" as id, d."pack" as pack, d."pack_version" as version, d."label" as label, d."type" as type,
        d."required" as required, d."sensitive" as sensitive, d."permission" as permission
      into v_row
      from "better_supabase"."field_definitions" d
      where d."tenant_id" = install_field_pack.tenant and d."entity" = v_entity and d."key" = v_field_key;

      if not found then
        select max(d."rank" collate "C") into v_last from "better_supabase"."field_definitions" d
        where d."tenant_id" = install_field_pack.tenant and d."entity" = v_entity;
        v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
        insert into "better_supabase"."field_definitions" ("tenant_id", "entity", "key", "label", "type", "required", "sensitive", "permission", "pack", "pack_version", "rank")
        values (install_field_pack.tenant, v_entity, v_field_key, v_label, v_type, v_required, v_sensitive, v_permission, v_key, v_version, v_rank)
        returning "id" into v_id;
        v_created := v_created + 1;
        null;
      elsif v_row.pack is distinct from v_key then
        raise exception 'the field already exists and doesn''t belong to this pack' using errcode = '23505', hint = 'CUSTOM_FIELD_PACK_CONFLICT';
      elsif v_row.label = v_label and v_row.type = v_type and v_row.required = v_required and v_row.sensitive = v_sensitive
        and v_row.permission is not distinct from v_permission and v_row.version is not distinct from v_version then
        v_unchanged := v_unchanged + 1;
      else
        update "better_supabase"."field_definitions" set "label" = v_label, "type" = v_type, "required" = v_required, "sensitive" = v_sensitive,
          "permission" = v_permission, "pack_version" = v_version
        where "id" = v_row.id;
        v_updated := v_updated + 1;
        null;
      end if;
    end loop;
  end loop;
  return jsonb_build_object('pack', v_key, 'version', v_version, 'created', v_created, 'updated', v_updated, 'unchanged', v_unchanged);
end;
$$;
revoke execute on function "better_supabase"."install_field_pack"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."install_field_pack"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."field_definitions" as restrictive
  for select to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_insert on "better_supabase"."field_definitions" as restrictive
  for insert to public
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_update on "better_supabase"."field_definitions" as restrictive
  for update to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()))
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_delete on "better_supabase"."field_definitions" as restrictive
  for delete to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_select on "better_supabase"."field_values" as restrictive
  for select to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_insert on "better_supabase"."field_values" as restrictive
  for insert to public
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_update on "better_supabase"."field_values" as restrictive
  for update to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()))
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_delete on "better_supabase"."field_values" as restrictive
  for delete to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()));

-- What custom-fields declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_custom_fields"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"custom-fields","level":3,"operations":{"manage":"custom_fields.manage","read":"custom_fields.read","sensitive":"custom_fields.read_sensitive"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_custom_fields"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_custom_fields"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_061_custom_fields.sql
-- better-supabase module: custom-fields
-- @bsb-block-data custom-fields
-- @bsb-hash sha256:f7d12d0b0287e6c1c7a3759db1eedc75045691767e9b49c4425f0f8caf23375c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('custom-fields', 6, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_061_custom_fields.sql
-- better-supabase module: custom-fields
-- @bsb-block custom-fields@6 managed
-- @bsb-hash sha256:bfb71df9d255a7e1e7ddfba8210c284a2054bdc2a4320c340828804018b81e38
-- Field definitions, options and typed values. A sensitive value is readable only with the field's permission. Inline layout stores the definition on the value row.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create or replace function "better_supabase"."bsb_valid_bsn"(value text)
returns boolean
language sql
immutable
strict
parallel safe
set search_path = ''
as $$
  select case
    when value !~ '^[0-9]{9}$' or value = '000000000' then false
    else (
      select sum(substr(value, i, 1)::integer * case when i = 9 then -1 else 10 - i end)
      from generate_series(1, 9) as i
    ) % 11 = 0
  end
$$;
revoke execute on function "better_supabase"."bsb_valid_bsn"(text) from public, anon;
grant execute on function "better_supabase"."bsb_valid_bsn"(text) to authenticated, service_role;
create or replace function "better_supabase"."bsb_valid_iban"(value text)
returns boolean
language sql
immutable
strict
parallel safe
set search_path = ''
as $$
  select case
    when value !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$' then false
    else (
      select string_agg(case when ascii(c.ch) between 65 and 90 then (ascii(c.ch) - 55)::text else c.ch end, '' order by c.n)
      from regexp_split_to_table(substr(value, 5) || substr(value, 1, 4), '') with ordinality as c(ch, n)
    )::numeric % 97 = 1
  end
$$;
revoke execute on function "better_supabase"."bsb_valid_iban"(text) from public, anon;
grant execute on function "better_supabase"."bsb_valid_iban"(text) to authenticated, service_role;
-- A sensitive value is returned only when the caller holds the field's
-- permission, or custom_fields.sensitive.read when the field names none.
create table "better_supabase"."field_definitions" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "entity" text not null,
  "key" text not null,
  "label" text not null,
  "type" text not null,
  "required" boolean not null default false,
  "sensitive" boolean not null default false,
  "permission" text,
  "encrypted" boolean not null default false,
  "pack" text,
  "pack_version" integer,
  "scope_type" text,
  "scope_id" text,
  "rank" text collate "C" not null default 'V',
  unique ("org_id", "entity", "key")
);
alter table "better_supabase"."field_definitions" add constraint "bsb_field_definitions_type"
  check ("type" in ('text', 'number', 'date', 'bool', 'option', 'json', 'email', 'url', 'multi_option', 'user', 'rating', 'currency', 'bsn', 'iban', 'phone_e164'));
alter table "better_supabase"."field_definitions" enable row level security;
revoke all on "better_supabase"."field_definitions" from public, anon, authenticated;
grant select on "better_supabase"."field_definitions" to authenticated;
grant all on "better_supabase"."field_definitions" to service_role;
create table "better_supabase"."field_values" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "definition_id" uuid references "better_supabase"."field_definitions" ("id") on delete cascade,
  "subject_type" text not null,
  "subject_id" text not null,
  "value_text" text,
  "value_number" numeric,
  "value_date" date,
  "value_bool" boolean,
  "option_id" uuid,
  "value_json" jsonb
  , unique ("org_id", "subject_type", "subject_id", "definition_id")
);
alter table "better_supabase"."field_values" enable row level security;
revoke all on "better_supabase"."field_values" from public, anon, authenticated;
grant select on "better_supabase"."field_values" to authenticated;
grant all on "better_supabase"."field_values" to service_role;
create index field_values_definition_idx on "better_supabase"."field_values" ("definition_id");
alter table "better_supabase"."field_definitions" add column "archived_at" timestamptz;

create or replace function "better_supabase"."upsert_field_definition"(tenant uuid, entity text, key text, label text, type text, sensitive boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_inserted boolean;
  v_last text;
  v_rank text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', upsert_field_definition.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  select max(d."rank" collate "C") into v_last from "better_supabase"."field_definitions" d
    where d."org_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity;
  v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
  if exists (select 1 from "better_supabase"."field_definitions" d
    where d."org_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity
      and d."key" = upsert_field_definition.key and d."archived_at" is not null) then
    raise exception 'field is archived; restore it first' using errcode = '55000', hint = 'CUSTOM_FIELD_ARCHIVED';
  end if;
  if not (auth.role() = 'service_role') and not coalesce(upsert_field_definition.sensitive, false) and exists (select 1 from "better_supabase"."field_definitions" d
    where d."org_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity
      and d."key" = upsert_field_definition.key and d."sensitive"
      and not coalesce(better_supabase.can('tenant', upsert_field_definition.tenant, coalesce(d."permission", 'custom_fields.read_sensitive')), false)) then
    raise exception 'only a holder of the sensitive permission may make a field not sensitive' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  insert into "better_supabase"."field_definitions" ("org_id", "entity", "key", "label", "type", "sensitive", "rank")
  values (upsert_field_definition.tenant, upsert_field_definition.entity, upsert_field_definition.key, upsert_field_definition.label, upsert_field_definition.type, coalesce(upsert_field_definition.sensitive, false), v_rank)
  on conflict ("org_id", "entity", "key")
  do update set "label" = excluded."label", "sensitive" = excluded."sensitive"
  returning "id", xmax = 0 into v_id, v_inserted;
  if v_inserted then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "better_supabase"."upsert_field_definition"(uuid, text, text, text, text, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_field_definition"(uuid, text, text, text, text, boolean) to authenticated, service_role;
create or replace function "better_supabase"."get_field_values"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_values jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object('id', v."id", 'text', v."value_text")), '[]'::jsonb)
  into v_values
  from "better_supabase"."field_values" v
  left join "better_supabase"."field_definitions" d on d."id" = v."definition_id"
  where v."org_id" = get_field_values.tenant
    and v."subject_type" = get_field_values.subject_type
    and v."subject_id" = get_field_values.subject_id
    and d."scope_type" is null
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', get_field_values.tenant, 'custom_fields.read'), false))
    and (not coalesce(d."sensitive", false)
        or coalesce(better_supabase.can('tenant', v."org_id", coalesce(d."permission", 'custom_fields.read_sensitive')), false));
  return v_values;
end;
$$;
revoke execute on function "better_supabase"."get_field_values"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."get_field_values"(uuid, text, text) to authenticated, service_role;

-- Plain custom field values with definition metadata for up to 200 distinct
-- subjects of one type, keyed by subject id. Sensitive and encrypted fields are
-- excluded for every caller.

create or replace function "better_supabase"."get_field_values_for_subjects"(tenant uuid, subject_type text, subject_ids text[])
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ids text[];
  v_values jsonb;
begin
  select coalesce(array_agg(s.id), '{}'::text[]) into v_ids
  from (
    select distinct u as id
    from unnest(coalesce(get_field_values_for_subjects.subject_ids, '{}'::text[])) u
    where u is not null
    limit 201
  ) s;
  if cardinality(v_ids) > 200 then
    raise exception 'at most 200 distinct subject ids per batch' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if cardinality(v_ids) = 0 then
    return '{}'::jsonb;
  end if;
  with requested(id) as (
    select u from unnest(v_ids) u
  ),
  allowed as materialized (
    select req.id
    from requested req
    where auth.role() = 'service_role'
      or coalesce(better_supabase.can('tenant', get_field_values_for_subjects.tenant, 'custom_fields.read'), false)
  ),
  grouped as (
    select
      a.id as subject_id,
      jsonb_agg(
        jsonb_build_object(
          'id', v."id",
          'text', v."value_text",
          'definitionId', d."id",
          'key', d."key",
          'label', d."label",
          'type', d."type",
          'rank', d."rank"
        )
        order by d."rank" collate "C", d."key", v."id"
      ) as items
    from allowed a
    join "better_supabase"."field_values" v
      on v."org_id" = get_field_values_for_subjects.tenant
     and v."subject_type" = get_field_values_for_subjects.subject_type
     and v."subject_id" = a.id
    join "better_supabase"."field_definitions" d
      on d."id" = v."definition_id"
     and d."org_id" = get_field_values_for_subjects.tenant
     and d."entity" = get_field_values_for_subjects.subject_type
    where not coalesce(d."sensitive", false) and not coalesce(d."encrypted", false)
      and d."scope_type" is null
    group by a.id
  )
  select
    coalesce(jsonb_object_agg(req.id, coalesce(g.items, '[]'::jsonb)), '{}'::jsonb)
  into v_values
  from requested req
  left join grouped g on g.subject_id = req.id;
  return v_values;
end;
$$;
revoke execute on function "better_supabase"."get_field_values_for_subjects"(uuid, text, text[]) from public, anon;
grant execute on function "better_supabase"."get_field_values_for_subjects"(uuid, text, text[]) to authenticated, service_role;
create or replace function "better_supabase"."set_field_value"(tenant uuid, subject_type text, subject_id text, definition uuid, value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', set_field_value.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and d."archived_at" is not null) then
    raise exception 'field is archived; restore it first' using errcode = '55000', hint = 'CUSTOM_FIELD_ARCHIVED';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and not (case d."type" when 'bsn' then "better_supabase"."bsb_valid_bsn"(set_field_value.value) when 'iban' then "better_supabase"."bsb_valid_iban"(set_field_value.value) when 'phone_e164' then set_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and not (d."scope_type" is null)) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_MISMATCH';
  end if;
  insert into "better_supabase"."field_values" ("org_id", "definition_id", "subject_type", "subject_id", "value_text")
  values (set_field_value.tenant, set_field_value.definition, set_field_value.subject_type, set_field_value.subject_id, set_field_value.value)
  on conflict ("org_id", "subject_type", "subject_id", "definition_id")
  do update set "value_text" = excluded."value_text"
  returning "id" into v_id;
  null;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "better_supabase"."set_field_value"(uuid, text, text, uuid, text) from public, anon;
grant execute on function "better_supabase"."set_field_value"(uuid, text, text, uuid, text) to authenticated, service_role;

-- Changes the value of one field value row. The row's subject and field stay.
create or replace function "better_supabase"."update_field_value"(value_id uuid, value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_type text;
  v_subject text;
  v_definition uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."org_id", v."subject_type", v."subject_id", v."definition_id"
  into v_tenant, v_type, v_subject, v_definition
  from "better_supabase"."field_values" v where v."id" = update_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and not (case d."type" when 'bsn' then "better_supabase"."bsb_valid_bsn"(update_field_value.value) when 'iban' then "better_supabase"."bsb_valid_iban"(update_field_value.value) when 'phone_e164' then update_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and not (d."scope_type" is null)) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_MISMATCH';
  end if;
  update "better_supabase"."field_values" set "value_text" = update_field_value.value
  where "id" = update_field_value.value_id;
  null;
  return jsonb_build_object('id', update_field_value.value_id);
end;
$$;
revoke execute on function "better_supabase"."update_field_value"(uuid, text) from public, anon;
grant execute on function "better_supabase"."update_field_value"(uuid, text) to authenticated, service_role;

-- Removes one field value.
create or replace function "better_supabase"."delete_field_value"(value_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_type text;
  v_subject text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."org_id", v."subject_type", v."subject_id"
  into v_tenant, v_type, v_subject
  from "better_supabase"."field_values" v where v."id" = delete_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to delete this field value' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to delete fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  delete from "better_supabase"."field_values" where "id" = delete_field_value.value_id;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_field_value"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_field_value"(uuid) to authenticated, service_role;

-- Archives a field: it leaves list_field_definitions and upsert_field_definition and set_field_value refuse it. Its values stay and stay readable. Needs the manage key; archiving an archived field returns it unchanged.
create or replace function "better_supabase"."archive_field_definition"(definition uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_archived timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "org_id", "archived_at" into v_tenant, v_archived from "better_supabase"."field_definitions" where "id" = archive_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (v_archived is not null) = true then
    return jsonb_build_object('id', archive_field_definition.definition, 'archivedAt', v_archived);
  end if;
  update "better_supabase"."field_definitions" set "archived_at" = now() where "id" = archive_field_definition.definition
  returning "archived_at" into v_archived;
  null;
  return jsonb_build_object('id', archive_field_definition.definition, 'archivedAt', v_archived);
end;
$$;
revoke execute on function "better_supabase"."archive_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_field_definition"(uuid) to authenticated, service_role;

-- Restores an archived field. Needs the manage key; restoring one that is not archived returns it unchanged.
create or replace function "better_supabase"."restore_field_definition"(definition uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_archived timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "org_id", "archived_at" into v_tenant, v_archived from "better_supabase"."field_definitions" where "id" = restore_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (v_archived is not null) = false then
    return jsonb_build_object('id', restore_field_definition.definition, 'archivedAt', v_archived);
  end if;
  update "better_supabase"."field_definitions" set "archived_at" = null where "id" = restore_field_definition.definition
  returning "archived_at" into v_archived;
  null;
  return jsonb_build_object('id', restore_field_definition.definition, 'archivedAt', v_archived);
end;
$$;
revoke execute on function "better_supabase"."restore_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_field_definition"(uuid) to authenticated, service_role;

-- Deletes a field for good with every value stored under it; archive keeps
-- them. Needs 'custom_fields.manage', which falls back to the manage key.

create or replace function "better_supabase"."purge_field_definition"(definition uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "org_id" into v_tenant from "better_supabase"."field_definitions" where "id" = purge_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to purge custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  delete from "better_supabase"."field_definitions" where "id" = purge_field_definition.definition;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."purge_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."purge_field_definition"(uuid) to authenticated, service_role;


-- The definitions of one entity in display order. Archived fields stay out
-- unless include_archived is true.

create or replace function "better_supabase"."list_field_definitions"(tenant uuid, entity text, include_archived boolean default false)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) order by d."rank" collate "C", d."key"), '[]'::jsonb)
  from "better_supabase"."field_definitions" d
  where d."org_id" = list_field_definitions.tenant
    and d."entity" = list_field_definitions.entity
    and (coalesce(list_field_definitions.include_archived, false) or d."archived_at" is null)
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_field_definitions.tenant, 'custom_fields.read'), false))
$$;
revoke execute on function "better_supabase"."list_field_definitions"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."list_field_definitions"(uuid, text, boolean) to authenticated, service_role;

-- One entity's definitions as a keyset page in display order (ADR 1077).
-- filters is { entity, type (each a value or a list), sensitive (true keeps
-- sensitive fields), archived (true adds archived fields), search (key,
-- label), sort (key, label, type${rank === "" ? "" : ", rank"}), direction, facet, count, limit, after,
-- paged, total, totalCap }.
create or replace function "better_supabase"."page_field_definitions"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_field_definitions.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', page_field_definitions.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('entity', 'type') then
      raise exception 'facet is one of entity, type' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
    end if;
    with s as (
      select (case v_facet when 'entity' then (d."entity")::text when 'type' then (d."type"::text)::text end) as v
      from "better_supabase"."field_definitions" d
      where d."org_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."field_definitions" d
      where d."org_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'label', 'type', 'rank') then
    raise exception 'sort is one of key, label, type, rank' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."org_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."rank" collate "C", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::text, (v_after ->> 3)::uuid))
      order by d."entity" asc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."org_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" > (v_after ->> 2)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" = (v_after ->> 2)::text and d."id" > (v_after ->> 3)::uuid))))
      order by d."entity" desc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."org_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by d."entity" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."org_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."key" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."key" = (v_after ->> 1)::text and d."id" > (v_after ->> 2)::uuid))))
      order by d."entity" desc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'label' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((lower(d."label"))::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."org_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (lower(d."label"), d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(d."label") asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'label' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((lower(d."label"))::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."org_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (lower(d."label") <= (v_after ->> 0)::text and ((lower(d."label") < (v_after ->> 0)::text) or (lower(d."label") = (v_after ->> 0)::text and d."id" > (v_after ->> 1)::uuid))))
      order by lower(d."label") desc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'type' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."type"::text)::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."org_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."type"::text, d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by d."type"::text asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'type' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."type"::text)::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."org_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."type"::text <= (v_after ->> 0)::text and ((d."type"::text < (v_after ->> 0)::text) or (d."type"::text = (v_after ->> 0)::text and d."id" > (v_after ->> 1)::uuid))))
      order by d."type"::text desc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'rank' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."org_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."rank" collate "C", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::text, (v_after ->> 3)::uuid))
      order by d."entity" asc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort = 'rank' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."org_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" > (v_after ->> 2)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" = (v_after ->> 2)::text and d."id" > (v_after ->> 3)::uuid))))
      order by d."entity" desc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."field_definitions" d
      where d."org_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_field_definitions"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_field_definitions"(uuid, jsonb) to authenticated, service_role;

-- One definition the caller may read, or null.
create or replace function "better_supabase"."get_field_definition"(id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."field_definitions"%rowtype;
begin
  select * into v_row from "better_supabase"."field_definitions" d where d."id" = get_field_definition.id;
  if not found then
    return null;
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row."org_id", 'custom_fields.read'), false)) then
    return null;
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'entity', v_row."entity",
    'key', v_row."key",
    'label', v_row."label",
    'type', v_row."type",
    'required', v_row."required",
    'sensitive', v_row."sensitive",
    'encrypted', v_row."encrypted",
    'pack', v_row."pack",
    'packVersion', v_row."pack_version",
    'scopeType', v_row."scope_type",
    'scopeId', v_row."scope_id",
    'archivedAt', v_row."archived_at",
    'rank', v_row."rank"
  );
end;
$$;
revoke execute on function "better_supabase"."get_field_definition"(uuid) from public, anon;
grant execute on function "better_supabase"."get_field_definition"(uuid) to authenticated, service_role;

-- Scopes a field to one parent record, such as one pipeline or one project, so
-- it applies only to the records of that parent. Both arguments null makes it
-- tenant-wide again. The record type must declare the scope type in
-- blocks.custom-fields.options.scopes.
create or replace function "better_supabase"."scope_field_definition"(definition uuid, scope_type text, scope_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_entity text;
  v_before text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select d."org_id", d."entity" into v_tenant, v_entity from "better_supabase"."field_definitions" d where d."id" = scope_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (scope_field_definition.scope_type is null) <> (scope_field_definition.scope_id is null) then
    raise exception 'a scope needs both a scope type and a scope id' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
  end if;
  if scope_field_definition.scope_type is not null then
    if btrim(scope_field_definition.scope_id) = '' then
      raise exception 'a scope needs a scope id' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
    end if;
    if not (false) then
      raise exception 'this record type has no scope of that type' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
    end if;
  end if;
  update "better_supabase"."field_definitions" set "scope_type" = scope_field_definition.scope_type, "scope_id" = scope_field_definition.scope_id
  where "id" = scope_field_definition.definition;
  null;
  return jsonb_build_object('id', scope_field_definition.definition);
end;
$$;
revoke execute on function "better_supabase"."scope_field_definition"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."scope_field_definition"(uuid, text, text) to authenticated, service_role;

-- The definitions that apply to one record: the tenant-wide ones of its type
-- and the ones scoped to a parent the record belongs to.
create or replace function "better_supabase"."list_subject_field_definitions"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) order by d."rank" collate "C", d."key"), '[]'::jsonb)
  from "better_supabase"."field_definitions" d
  where d."org_id" = list_subject_field_definitions.tenant
    and d."entity" = list_subject_field_definitions.subject_type
    and d."archived_at" is null
    and d."scope_type" is null
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_subject_field_definitions.tenant, 'custom_fields.read'), false))
$$;
revoke execute on function "better_supabase"."list_subject_field_definitions"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_subject_field_definitions"(uuid, text, text) to authenticated, service_role;

-- The ids of the records of one type whose custom fields hold the values in
-- fields ({ <key>: value or list }, every key must match). Sensitive and
-- encrypted fields never match. A list filters on this instead of reading the
-- tables, which only the block's functions can.
create or replace function "better_supabase"."field_filter_subjects"(tenant uuid, subject_type text, fields jsonb)
returns setof text
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_filter_subjects.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if jsonb_typeof(field_filter_subjects.fields) is distinct from 'object' then
    raise exception 'fields is an object of field key to value' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  return query
  select m.subject_id from (
    select y."subject_id" as subject_id, count(distinct f.key) as n
    from jsonb_each(field_filter_subjects.fields) f
    join "better_supabase"."field_definitions" d on d."org_id" = field_filter_subjects.tenant
      and d."entity" = field_filter_subjects.subject_type and d."key" = f.key and not d."sensitive" and not coalesce(d."encrypted", false)
    join "better_supabase"."field_values" y on y."definition_id" = d."id"
      and y."org_id" = field_filter_subjects.tenant
      and y."subject_type" = field_filter_subjects.subject_type
      and d."scope_type" is null
      and y."value_text" = any(case when jsonb_typeof(f.value) = 'array' then array(select jsonb_array_elements_text(f.value)) else array[f.value #>> '{}'] end)
    group by y."subject_id"
  ) m
  where m.n = (select count(*) from jsonb_each(field_filter_subjects.fields));
end;
$$;
revoke execute on function "better_supabase"."field_filter_subjects"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."field_filter_subjects"(uuid, text, jsonb) to authenticated, service_role;

-- The id of the field a list sorts by, or null when the type has no field with
-- this key that a list may show: a sensitive or encrypted field is never one.
create or replace function "better_supabase"."field_sort_definition"(tenant uuid, subject_type text, key text)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_sort_definition.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  select d."id" into v_id from "better_supabase"."field_definitions" d
  where d."org_id" = field_sort_definition.tenant and d."entity" = field_sort_definition.subject_type
    and d."key" = field_sort_definition.key and not d."sensitive" and not coalesce(d."encrypted", false);
  return v_id;
end;
$$;
revoke execute on function "better_supabase"."field_sort_definition"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."field_sort_definition"(uuid, text, text) to authenticated, service_role;

-- One record's value of a field, for a list that sorts by it. It reads one row
-- through the key of tenant, record type, record id and field, and answers
-- null for a sensitive or encrypted field or a caller who may not read fields.
create or replace function "better_supabase"."field_sort_value"(tenant uuid, subject_type text, subject_id text, definition uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select y."value_text" from "better_supabase"."field_values" y
  join "better_supabase"."field_definitions" d on d."id" = y."definition_id"
  where y."org_id" = field_sort_value.tenant and y."subject_type" = field_sort_value.subject_type
    and y."subject_id" = field_sort_value.subject_id and y."definition_id" = field_sort_value.definition
    and not d."sensitive" and not coalesce(d."encrypted", false)
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_sort_value.tenant, 'custom_fields.read'), false))
  limit 1
$$;
revoke execute on function "better_supabase"."field_sort_value"(uuid, text, text, uuid) from public, anon;
grant execute on function "better_supabase"."field_sort_value"(uuid, text, text, uuid) to authenticated, service_role;

-- Sets a field's rank key, from rankBetween over its neighbours' keys.
create or replace function "better_supabase"."rank_field_definition"(definition uuid, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_field_definition.rank is null or rank_field_definition.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'CUSTOM_FIELD_RANK_INVALID';
  end if;
  select "org_id" into v_tenant from "better_supabase"."field_definitions" where "id" = rank_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  update "better_supabase"."field_definitions" set "rank" = rank_field_definition.rank where "id" = rank_field_definition.definition;
  return true;
end;
$$;
revoke execute on function "better_supabase"."rank_field_definition"(uuid, text) from public, anon;
grant execute on function "better_supabase"."rank_field_definition"(uuid, text) to authenticated, service_role;

-- Installs a field pack (apiVersion 1): { key, version, subjects: { <type>:
-- [{ key, label, type, required?, sensitive?, permission? }] } }. A definition
-- is matched by (pack, key), so a second install changes nothing.
create or replace function "better_supabase"."install_field_pack"(tenant uuid, pack jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := install_field_pack.pack ->> 'key';
  v_version integer;
  v_entity text;
  v_fields jsonb;
  v_field jsonb;
  v_field_key text;
  v_label text;
  v_type text;
  v_required boolean;
  v_sensitive boolean;
  v_permission text;
  v_row record;
  v_id uuid;
  v_last text;
  v_rank text;
  v_created integer := 0;
  v_updated integer := 0;
  v_unchanged integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', install_field_pack.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if jsonb_typeof(install_field_pack.pack) is distinct from 'object' or install_field_pack.pack ->> 'apiVersion' is distinct from '1' then
    raise exception 'a field pack is an object with apiVersion 1' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_.-]{0,62}$' then
    raise exception 'a field pack needs a key in lower case' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  begin
    v_version := (install_field_pack.pack ->> 'version')::integer;
  exception when invalid_text_representation or numeric_value_out_of_range then
    v_version := null;
  end;
  if v_version is null or v_version < 1 then
    raise exception 'a field pack needs a version of 1 or more' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;
  if jsonb_typeof(install_field_pack.pack -> 'subjects') is distinct from 'object' then
    raise exception 'a field pack needs subjects: { <type>: fields }' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
  end if;

  for v_entity, v_fields in select s.key, s.value from jsonb_each(install_field_pack.pack -> 'subjects') s order by s.key loop
    
    if jsonb_typeof(v_fields) is distinct from 'array' then
      raise exception 'the fields of a subject type are a list' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
    end if;
    for v_field in select f.value from jsonb_array_elements(v_fields) f loop
      if jsonb_typeof(v_field) is distinct from 'object' then
        raise exception 'a field is an object of key, label and type' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      v_field_key := v_field ->> 'key';
      v_label := v_field ->> 'label';
      v_type := v_field ->> 'type';
      v_permission := nullif(v_field ->> 'permission', '');
      if v_field_key is null or v_field_key !~ '^[a-z][a-z0-9_.-]{0,62}$' or v_label is null or btrim(v_label) = '' then
        raise exception 'a field needs a key in lower case and a label' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      if v_type is null or v_type not in ('text', 'number', 'date', 'bool', 'option', 'json', 'email', 'url', 'multi_option', 'user', 'rating', 'currency', 'bsn', 'iban', 'phone_e164') then
        raise exception 'a field needs one of the custom field types' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      if (v_field ? 'required' and jsonb_typeof(v_field -> 'required') <> 'boolean') or (v_field ? 'sensitive' and jsonb_typeof(v_field -> 'sensitive') <> 'boolean') then
        raise exception 'required and sensitive are booleans' using errcode = '22023', hint = 'CUSTOM_FIELD_PACK_INVALID';
      end if;
      v_required := coalesce((v_field ->> 'required')::boolean, false);
      v_sensitive := coalesce((v_field ->> 'sensitive')::boolean, false);

      select d."id" as id, d."pack" as pack, d."pack_version" as version, d."label" as label, d."type" as type,
        d."required" as required, d."sensitive" as sensitive, d."permission" as permission
      into v_row
      from "better_supabase"."field_definitions" d
      where d."org_id" = install_field_pack.tenant and d."entity" = v_entity and d."key" = v_field_key;

      if not found then
        select max(d."rank" collate "C") into v_last from "better_supabase"."field_definitions" d
        where d."org_id" = install_field_pack.tenant and d."entity" = v_entity;
        v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
        insert into "better_supabase"."field_definitions" ("org_id", "entity", "key", "label", "type", "required", "sensitive", "permission", "pack", "pack_version", "rank")
        values (install_field_pack.tenant, v_entity, v_field_key, v_label, v_type, v_required, v_sensitive, v_permission, v_key, v_version, v_rank)
        returning "id" into v_id;
        v_created := v_created + 1;
        null;
      elsif v_row.pack is distinct from v_key then
        raise exception 'the field already exists and doesn''t belong to this pack' using errcode = '23505', hint = 'CUSTOM_FIELD_PACK_CONFLICT';
      elsif v_row.label = v_label and v_row.type = v_type and v_row.required = v_required and v_row.sensitive = v_sensitive
        and v_row.permission is not distinct from v_permission and v_row.version is not distinct from v_version then
        v_unchanged := v_unchanged + 1;
      else
        update "better_supabase"."field_definitions" set "label" = v_label, "type" = v_type, "required" = v_required, "sensitive" = v_sensitive,
          "permission" = v_permission, "pack_version" = v_version
        where "id" = v_row.id;
        v_updated := v_updated + 1;
        null;
      end if;
    end loop;
  end loop;
  return jsonb_build_object('pack', v_key, 'version', v_version, 'created', v_created, 'updated', v_updated, 'unchanged', v_unchanged);
end;
$$;
revoke execute on function "better_supabase"."install_field_pack"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."install_field_pack"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."field_definitions" as restrictive
  for select to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."field_definitions" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."field_definitions" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."field_definitions" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."field_values" as restrictive
  for select to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."field_values" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."field_values" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."field_values" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- What custom-fields declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_custom_fields"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"custom-fields","level":3,"operations":{"manage":"custom_fields.manage","read":"custom_fields.read","sensitive":"custom_fields.read_sensitive"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_custom_fields"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_custom_fields"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_061_custom_fields.sql
-- better-supabase module: custom-fields
-- @bsb-block-data custom-fields
-- @bsb-hash sha256:f7d12d0b0287e6c1c7a3759db1eedc75045691767e9b49c4425f0f8caf23375c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('custom-fields', 6, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
