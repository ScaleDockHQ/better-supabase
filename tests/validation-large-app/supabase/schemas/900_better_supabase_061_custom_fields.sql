-- better-supabase module: custom-fields
-- @bsb-block custom-fields@6 managed
-- @bsb-hash sha256:a8683fdf3f359b2732a4ef0aba8a1d481ec12c89ce1ee4cbd0ed84fee91f958c
-- Field definitions, options and typed values. A sensitive value is readable only with the field's permission. Inline layout stores the definition on the value row.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create or replace function "better_supabase"."bsb_valid_bsn" (
  value text
)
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

create or replace function "better_supabase"."bsb_valid_iban" (
  value text
)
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
-- large_app.field_definitions is the app's table, and it has every column this block needs.
alter table "large_app"."field_definitions"
  enable row level security;

grant select on "large_app"."field_definitions" to authenticated;

grant all on "large_app"."field_definitions" to service_role;

-- large_app.field_values is the app's table, and it has every column this block needs.
alter table "large_app"."field_values"
  enable row level security;

grant select on "large_app"."field_values" to authenticated;

grant all on "large_app"."field_values" to service_role;

create index if not exists field_values_definition_idx
  on "large_app"."field_values" ("definition_id");

create or replace function "better_supabase"."upsert_field_definition" (
  tenant    uuid,
  entity    text,
  key       text,
  label     text,
  type      text,
  sensitive boolean
)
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
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', upsert_field_definition.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if upsert_field_definition.entity is null or upsert_field_definition.entity <> all (array['message', 'conversation', 'file_node', 'task', 'project', 'customer']::text[]) then
    raise exception 'the entity is not a registered subject type' using errcode = '22023', hint = 'CUSTOM_FIELD_ENTITY_UNKNOWN';
  end if;
  if not (auth.role() = 'service_role') and not coalesce(upsert_field_definition.sensitive, false) and exists (select 1 from "large_app"."field_definitions" d
    where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity
      and d."key" = upsert_field_definition.key and d."sensitive"
      and not coalesce(better_supabase.can('tenant', upsert_field_definition.tenant, coalesce(d."permission", 'custom_fields.read_sensitive')), false)) then
    raise exception 'only a holder of the sensitive permission may make a field not sensitive' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  insert into "large_app"."field_definitions" ("tenant_id", "entity", "key", "label", "type", "sensitive")
  values (upsert_field_definition.tenant, upsert_field_definition.entity, upsert_field_definition.key, upsert_field_definition.label, upsert_field_definition.type, coalesce(upsert_field_definition.sensitive, false))
  on conflict ("tenant_id", "entity", "key")
  do update set "label" = excluded."label", "sensitive" = excluded."sensitive"
  returning "id", xmax = 0 into v_id, v_inserted;
  if v_inserted then
    perform "better_supabase".emit_event('field_definition.created', jsonb_build_object('organizationId', upsert_field_definition.tenant, 'id', v_id, 'entity', upsert_field_definition.entity), 'custom-fields/' || coalesce(v_id::text, upsert_field_definition.key), (upsert_field_definition.tenant)::text, null, 'domain');
  else
    perform "better_supabase".emit_event('field_definition.updated', jsonb_build_object('organizationId', upsert_field_definition.tenant, 'id', v_id, 'entity', upsert_field_definition.entity), 'custom-fields/' || coalesce(v_id::text, upsert_field_definition.key), (upsert_field_definition.tenant)::text, null, 'domain');
  end if;
  return jsonb_build_object('id', v_id);
end;
$$;

revoke execute
  on function "better_supabase"."upsert_field_definition"(uuid, text, text, text, text, boolean)
  from public, anon;

grant execute
  on function "better_supabase"."upsert_field_definition"(uuid, text, text, text, text, boolean)
  to authenticated, service_role;

create or replace function "better_supabase"."get_field_values" (
  tenant       uuid,
  subject_type text,
  subject_id   text
)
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
  from "large_app"."field_values" v
  left join "large_app"."field_definitions" d on d."id" = v."definition_id"
  where v."tenant_id" = get_field_values.tenant
    and v."subject_type" = get_field_values.subject_type
    and v."subject_id" = get_field_values.subject_id
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', get_field_values.tenant, 'custom_fields.read'), false))
    and (not coalesce(d."sensitive", false)
        or coalesce(better_supabase.can('tenant', v."tenant_id", coalesce(d."permission", 'custom_fields.read_sensitive')), false));
  return v_values;
end;
$$;

revoke execute on function "better_supabase"."get_field_values"(uuid, text, text) from public, anon;

grant execute
  on function "better_supabase"."get_field_values"(uuid, text, text)
  to authenticated, service_role;

-- Plain custom field values with definition metadata for up to 200 distinct
-- subjects of one type, keyed by subject id. Sensitive and encrypted fields are
-- excluded for every caller.

create or replace function "better_supabase"."get_field_values_for_subjects" (
  tenant       uuid,
  subject_type text,
  subject_ids  text[]
)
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
          'type', d."type"
        )
        order by d."key", v."id"
      ) as items
    from allowed a
    join "large_app"."field_values" v
      on v."tenant_id" = get_field_values_for_subjects.tenant
     and v."subject_type" = get_field_values_for_subjects.subject_type
     and v."subject_id" = a.id
    join "large_app"."field_definitions" d
      on d."id" = v."definition_id"
     and d."tenant_id" = get_field_values_for_subjects.tenant
     and d."entity" = get_field_values_for_subjects.subject_type
    where not coalesce(d."sensitive", false) and not coalesce(d."encrypted", false)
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

revoke execute
  on function "better_supabase"."get_field_values_for_subjects"(uuid, text, text[])
  from public, anon;

grant execute
  on function "better_supabase"."get_field_values_for_subjects"(uuid, text, text[])
  to authenticated, service_role;

create or replace function "better_supabase"."set_field_value" (
  tenant       uuid,
  subject_type text,
  subject_id   text,
  definition   uuid,
  value        text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_id uuid;
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', set_field_value.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or case set_field_value.subject_type
    when 'message' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'conversation' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)
    when 'customer' then coalesce(better_supabase.can('tenant', set_field_value.tenant, 'custom_fields.manage'), false)
    when 'file_node' then coalesce(better_supabase.can('tenant', set_field_value.tenant, 'custom_fields.manage'), false)
    when 'project' then coalesce(better_supabase.can('tenant', set_field_value.tenant, 'custom_fields.manage'), false)
    when 'task' then coalesce(better_supabase.can('tenant', set_field_value.tenant, 'tasks.write'), false)
    else false
  end) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "large_app"."field_definitions" d where d."id" = set_field_value.definition and not (case d."type" when 'bsn' then "better_supabase"."bsb_valid_bsn"(set_field_value.value) when 'iban' then "better_supabase"."bsb_valid_iban"(set_field_value.value) when 'phone_e164' then set_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  insert into "large_app"."field_values" ("tenant_id", "definition_id", "subject_type", "subject_id", "value_text")
  values (set_field_value.tenant, set_field_value.definition, set_field_value.subject_type, set_field_value.subject_id, set_field_value.value)
  on conflict ("tenant_id", "subject_type", "subject_id", "definition_id")
  do update set "value_text" = excluded."value_text"
  returning "id" into v_id;
  perform "better_supabase".emit_event('field_value.set', jsonb_build_object('organizationId', set_field_value.tenant, 'id', v_id, 'subjectType', set_field_value.subject_type, 'subjectId', set_field_value.subject_id), 'field-values/' || v_id::text, (set_field_value.tenant)::text, null, 'domain');
  return jsonb_build_object('id', v_id);
end;
$$;

revoke execute
  on function "better_supabase"."set_field_value"(uuid, text, text, uuid, text)
  from public, anon;

grant execute
  on function "better_supabase"."set_field_value"(uuid, text, text, uuid, text)
  to authenticated, service_role;

-- Changes the value of one field value row. The row's subject and field stay.
create or replace function "better_supabase"."update_field_value" (
  value_id uuid,
  value    text
)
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
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."tenant_id", v."subject_type", v."subject_id", v."definition_id"
  into v_tenant, v_type, v_subject, v_definition
  from "large_app"."field_values" v where v."id" = update_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or case v_type
    when 'message' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'conversation' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'customer' then coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)
    when 'file_node' then coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)
    when 'project' then coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)
    when 'task' then coalesce(better_supabase.can('tenant', v_tenant, 'tasks.write'), false)
    else false
  end) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "large_app"."field_definitions" d where d."id" = v_definition and not (case d."type" when 'bsn' then "better_supabase"."bsb_valid_bsn"(update_field_value.value) when 'iban' then "better_supabase"."bsb_valid_iban"(update_field_value.value) when 'phone_e164' then update_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  update "large_app"."field_values" set "value_text" = update_field_value.value
  where "id" = update_field_value.value_id;
  perform "better_supabase".emit_event('field_value.set', jsonb_build_object('organizationId', v_tenant, 'id', update_field_value.value_id, 'subjectType', v_type, 'subjectId', v_subject), 'field-values/' || update_field_value.value_id::text, (v_tenant)::text, null, 'domain');
  return jsonb_build_object('id', update_field_value.value_id);
end;
$$;

revoke execute on function "better_supabase"."update_field_value"(uuid, text) from public, anon;

grant execute
  on function "better_supabase"."update_field_value"(uuid, text)
  to authenticated, service_role;

-- Removes one field value.
create or replace function "better_supabase"."delete_field_value" (
  value_id uuid
)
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
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."tenant_id", v."subject_type", v."subject_id"
  into v_tenant, v_type, v_subject
  from "large_app"."field_values" v where v."id" = delete_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to delete this field value' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (auth.role() = 'service_role' or case v_type
    when 'message' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'conversation' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    when 'customer' then coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)
    when 'file_node' then coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)
    when 'project' then coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)
    when 'task' then coalesce(better_supabase.can('tenant', v_tenant, 'tasks.write'), false)
    else false
  end) then
    raise exception 'not allowed to delete fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  delete from "large_app"."field_values" where "id" = delete_field_value.value_id;
  perform "better_supabase".emit_event('field_value.deleted', jsonb_build_object('organizationId', v_tenant, 'id', delete_field_value.value_id, 'subjectType', v_type, 'subjectId', v_subject), 'field-values/' || delete_field_value.value_id::text, (v_tenant)::text, null, 'domain');
  return true;
end;
$$;

revoke execute on function "better_supabase"."delete_field_value"(uuid) from public, anon;

grant execute
  on function "better_supabase"."delete_field_value"(uuid)
  to authenticated, service_role;

-- Deletes a field for good with every value stored under it; archive keeps
-- them. Needs 'custom_fields.manage', which falls back to the manage key.

create or replace function "better_supabase"."purge_field_definition" (
  definition uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_tenant uuid;
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select "tenant_id" into v_tenant from "large_app"."field_definitions" where "id" = purge_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to purge custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  delete from "large_app"."field_definitions" where "id" = purge_field_definition.definition;
  perform "better_supabase".emit_event('field_definition.purged', jsonb_build_object('organizationId', v_tenant, 'id', purge_field_definition.definition), 'custom-fields/' || purge_field_definition.definition::text, (v_tenant)::text, null, 'domain');
  return true;
end;
$$;

revoke execute on function "better_supabase"."purge_field_definition"(uuid) from public, anon;

grant execute
  on function "better_supabase"."purge_field_definition"(uuid)
  to authenticated, service_role;

-- The definitions of one entity in display order. Archived fields stay out
-- unless include_archived is true.
create or replace function "better_supabase"."list_field_definitions" (
  tenant uuid,
  entity text
)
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
    'rank', null
  ) order by d."key"), '[]'::jsonb)
  from "large_app"."field_definitions" d
  where d."tenant_id" = list_field_definitions.tenant
    and d."entity" = list_field_definitions.entity
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_field_definitions.tenant, 'custom_fields.read'), false))
$$;

revoke execute on function "better_supabase"."list_field_definitions"(uuid, text) from public, anon;

grant execute
  on function "better_supabase"."list_field_definitions"(uuid, text)
  to authenticated, service_role;

-- One entity's definitions as a keyset page in display order (ADR 1077).
-- filters is { entity, type (each a value or a list), sensitive (true keeps
-- sensitive fields), archived (true adds archived fields), search (key,
-- label), sort (key, label, type${rank === "" ? "" : ", rank"}), direction, facet, count, limit, after,
-- paged, total, totalCap }.
create or replace function "better_supabase"."page_field_definitions" (
  tenant  uuid,
  filters jsonb default '{}'
)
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
      from "large_app"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and true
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
      select 1 from "large_app"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and true
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'label', 'type') then
    raise exception 'sort is one of key, label, type' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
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
    'rank', null
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "large_app"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and true
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by d."entity" asc, d."key" asc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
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
    'rank', null
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "large_app"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and true
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."key" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."key" = (v_after ->> 1)::text and d."id" > (v_after ->> 2)::uuid))))
      order by d."entity" desc, d."key" asc, d."id" asc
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
    'rank', null
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "large_app"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and true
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
    'rank', null
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "large_app"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and true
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
    'rank', null
  ) as j, jsonb_build_array((lower(d."label"))::text, (d."id")::text) as k
    from (
      select * from "large_app"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and true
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
    'rank', null
  ) as j, jsonb_build_array((lower(d."label"))::text, (d."id")::text) as k
    from (
      select * from "large_app"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and true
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
    'rank', null
  ) as j, jsonb_build_array((d."type"::text)::text, (d."id")::text) as k
    from (
      select * from "large_app"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and true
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
    'rank', null
  ) as j, jsonb_build_array((d."type"::text)::text, (d."id")::text) as k
    from (
      select * from "large_app"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and true
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."type"::text <= (v_after ->> 0)::text and ((d."type"::text < (v_after ->> 0)::text) or (d."type"::text = (v_after ->> 0)::text and d."id" > (v_after ->> 1)::uuid))))
      order by d."type"::text desc, d."id" asc
      limit v_limit + 1
    ) d
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "large_app"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and true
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

grant execute
  on function "better_supabase"."page_field_definitions"(uuid, jsonb)
  to authenticated, service_role;

-- One definition the caller may read, or null.
create or replace function "better_supabase"."get_field_definition" (
  id uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_row "large_app"."field_definitions"%rowtype;
begin
  select * into v_row from "large_app"."field_definitions" d where d."id" = get_field_definition.id;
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
    'rank', null
  );
end;
$$;

revoke execute on function "better_supabase"."get_field_definition"(uuid) from public, anon;

grant execute
  on function "better_supabase"."get_field_definition"(uuid)
  to authenticated, service_role;

-- The ids of the records of one type whose custom fields hold the values in
-- fields ({ <key>: value or list }, every key must match). Sensitive and
-- encrypted fields never match. A list filters on this instead of reading the
-- tables, which only the block's functions can.
create or replace function "better_supabase"."field_filter_subjects" (
  tenant       uuid,
  subject_type text,
  fields       jsonb
)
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
    join "large_app"."field_definitions" d on d."tenant_id" = field_filter_subjects.tenant
      and d."entity" = field_filter_subjects.subject_type and d."key" = f.key and not d."sensitive" and not coalesce(d."encrypted", false)
    join "large_app"."field_values" y on y."definition_id" = d."id"
      and y."tenant_id" = field_filter_subjects.tenant
      and y."subject_type" = field_filter_subjects.subject_type
      and y."value_text" = any(case when jsonb_typeof(f.value) = 'array' then array(select jsonb_array_elements_text(f.value)) else array[f.value #>> '{}'] end)
    group by y."subject_id"
  ) m
  where m.n = (select count(*) from jsonb_each(field_filter_subjects.fields));
end;
$$;

revoke execute
  on function "better_supabase"."field_filter_subjects"(uuid, text, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."field_filter_subjects"(uuid, text, jsonb)
  to authenticated, service_role;

-- The id of the field a list sorts by, or null when the type has no field with
-- this key that a list may show: a sensitive or encrypted field is never one.
create or replace function "better_supabase"."field_sort_definition" (
  tenant       uuid,
  subject_type text,
  key          text
)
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
  select d."id" into v_id from "large_app"."field_definitions" d
  where d."tenant_id" = field_sort_definition.tenant and d."entity" = field_sort_definition.subject_type
    and d."key" = field_sort_definition.key and not d."sensitive" and not coalesce(d."encrypted", false);
  return v_id;
end;
$$;

revoke execute
  on function "better_supabase"."field_sort_definition"(uuid, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."field_sort_definition"(uuid, text, text)
  to authenticated, service_role;

-- One record's value of a field, for a list that sorts by it. It reads one row
-- through the key of tenant, record type, record id and field, and answers
-- null for a sensitive or encrypted field or a caller who may not read fields.
create or replace function "better_supabase"."field_sort_value" (
  tenant       uuid,
  subject_type text,
  subject_id   text,
  definition   uuid
)
  returns text
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select y."value_text" from "large_app"."field_values" y
  join "large_app"."field_definitions" d on d."id" = y."definition_id"
  where y."tenant_id" = field_sort_value.tenant and y."subject_type" = field_sort_value.subject_type
    and y."subject_id" = field_sort_value.subject_id and y."definition_id" = field_sort_value.definition
    and not d."sensitive" and not coalesce(d."encrypted", false)
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_sort_value.tenant, 'custom_fields.read'), false))
  limit 1
$$;

revoke execute
  on function "better_supabase"."field_sort_value"(uuid, text, text, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."field_sort_value"(uuid, text, text, uuid)
  to authenticated, service_role;

-- Installs a field pack (apiVersion 1): { key, version, subjects: { <type>:
-- [{ key, label, type, required?, sensitive?, permission? }] } }. A definition
-- is matched by (pack, key), so a second install changes nothing.
create or replace function "better_supabase"."install_field_pack" (
  tenant uuid,
  pack   jsonb
)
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
  if not (large_app.authz_actor_may_write()) then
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
    if v_entity is null or v_entity <> all (array['message', 'conversation', 'file_node', 'task', 'project', 'customer']::text[]) then
    raise exception 'the entity is not a registered subject type' using errcode = '22023', hint = 'CUSTOM_FIELD_ENTITY_UNKNOWN';
  end if;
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
      from "large_app"."field_definitions" d
      where d."tenant_id" = install_field_pack.tenant and d."entity" = v_entity and d."key" = v_field_key;

      if not found then
        insert into "large_app"."field_definitions" ("tenant_id", "entity", "key", "label", "type", "required", "sensitive", "permission", "pack", "pack_version")
        values (install_field_pack.tenant, v_entity, v_field_key, v_label, v_type, v_required, v_sensitive, v_permission, v_key, v_version)
        returning "id" into v_id;
        v_created := v_created + 1;
        perform "better_supabase".emit_event('field_definition.created', jsonb_build_object('organizationId', install_field_pack.tenant, 'id', v_id, 'entity', v_entity), 'custom-fields/' || v_id::text, (install_field_pack.tenant)::text, null, 'domain');
      elsif v_row.pack is distinct from v_key then
        raise exception 'the field already exists and doesn''t belong to this pack' using errcode = '23505', hint = 'CUSTOM_FIELD_PACK_CONFLICT';
      elsif v_row.label = v_label and v_row.type = v_type and v_row.required = v_required and v_row.sensitive = v_sensitive
        and v_row.permission is not distinct from v_permission and v_row.version is not distinct from v_version then
        v_unchanged := v_unchanged + 1;
      else
        update "large_app"."field_definitions" set "label" = v_label, "type" = v_type, "required" = v_required, "sensitive" = v_sensitive,
          "permission" = v_permission, "pack_version" = v_version
        where "id" = v_row.id;
        v_updated := v_updated + 1;
        perform "better_supabase".emit_event('field_definition.updated', jsonb_build_object('organizationId', install_field_pack.tenant, 'id', v_row.id, 'entity', v_entity), 'custom-fields/' || v_row.id::text, (install_field_pack.tenant)::text, null, 'domain');
      end if;
    end loop;
  end loop;
  return jsonb_build_object('pack', v_key, 'version', v_version, 'created', v_created, 'updated', v_updated, 'unchanged', v_unchanged);
end;
$$;

revoke execute on function "better_supabase"."install_field_pack"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."install_field_pack"(uuid, jsonb)
  to authenticated, service_role;

-- The import target of the field_value entity (ADR 0156). A subject is named by
-- its external key in the run's source, so the value follows the record the
-- import record map holds.
create or replace function "better_supabase"."import_field_value" (
  run        uuid,
  item       jsonb,
  subject_id text
)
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
  exception when invalid_text_representation then
    raise exception 'legalEntityId must be a uuid' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end;
  if v_data ? 'legalEntityId' then
    raise exception 'values per legal entity need the legal-entities block' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if v_reference is not null then
    if jsonb_typeof(v_reference) is distinct from 'object' then
      raise exception 'subject is { entity, key }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    select x."subject_type", x."subject_id" into v_type, v_subject
    from "better_supabase"."import_records" x
    join "large_app"."import_runs" u on u."id" = import_field_value.run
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
  if v_type is null or v_type <> all (array['message', 'conversation', 'file_node', 'task', 'project', 'customer']::text[]) then
    raise exception 'the entity is not a registered subject type' using errcode = '22023', hint = 'CUSTOM_FIELD_ENTITY_UNKNOWN';
  end if;
  select d."id", d."type" into v_definition, v_field_type
  from "large_app"."field_definitions" d
  where d."tenant_id" = v_tenant and d."entity" = v_type and d."key" = v_field;
  if not found then
    raise exception 'no field definition with this key on the subject type' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if not (case v_field_type when 'bsn' then "better_supabase"."bsb_valid_bsn"(v_value) when 'iban' then "better_supabase"."bsb_valid_iban"(v_value) when 'phone_e164' then v_value ~* '^\+[1-9][0-9]{1,14}$' else true end) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  
  select y."id" into v_row from "large_app"."field_values" y
  where y."tenant_id" = v_tenant and y."subject_type" = v_type and y."subject_id" = v_subject and y."definition_id" = v_definition;
  if found then
    update "large_app"."field_values" set "value_text" = v_value where "id" = v_row;
  else
    insert into "large_app"."field_values" ("tenant_id", "definition_id", "subject_type", "subject_id", "value_text")
    values (v_tenant, v_definition, v_type, v_subject, v_value)
    returning "id" into v_row;
  end if;
  perform "better_supabase".emit_event('field_value.set', jsonb_build_object('organizationId', v_tenant, 'id', v_row, 'subjectType', v_type, 'subjectId', v_subject), 'field-values/' || v_row::text, (v_tenant)::text, null, 'domain');
  return jsonb_build_object('subjectId', v_row::text, 'subjectType', 'field_value');
end;
$$;

revoke execute
  on function "better_supabase"."import_field_value"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute on function "better_supabase"."import_field_value"(uuid, jsonb, text) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "large_app"."field_definitions"
  as restrictive
  for select
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_insert on "large_app"."field_definitions"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "large_app"."field_definitions"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "large_app"."field_definitions"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "large_app"."field_values"
  as restrictive
  for select
  to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()));

create policy bsb_tenant_scope_insert on "large_app"."field_values"
  as restrictive
  for insert
  to public
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));

create policy bsb_tenant_scope_update on "large_app"."field_values"
  as restrictive
  for update
  to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()))
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));

create policy bsb_tenant_scope_delete on "large_app"."field_values"
  as restrictive
  for delete
  to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()));

-- What custom-fields declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_custom_fields"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"custom-fields","level":3,"operations":{"manage":"custom_fields.manage","read":"custom_fields.read","sensitive":"custom_fields.read_sensitive"},"tables":[
  {"name":"large_app.field_definitions","table":"\"large_app\".\"field_definitions\"","tenant":"tenant_id"},
  {"name":"large_app.field_values","table":"\"large_app\".\"field_values\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_custom_fields"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_custom_fields"() to service_role;
