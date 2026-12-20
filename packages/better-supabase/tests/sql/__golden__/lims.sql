-- ==== alone: schema supabase/schemas/900_better_supabase_165_lims.sql
-- better-supabase module: lims
-- @bsb-block lims@1 managed
-- @bsb-hash sha256:e5251fb904ec54e839f2541bb9196348b7da51529eacc224bab9354a95a7d3e7
-- Samples, test methods with specification limits, results through forms, a nonconformity case for every out of specification result and instruments from assets that must hold a valid qualification.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- A laboratory information system: samples, test methods with specification
-- limits, results and the instruments that produced them.

-- What a laboratory measures: a key, a unit and the specification limits a
-- result must stay within. form_id names the form that captures the readings.
create table "better_supabase"."lims_methods" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_lims_methods_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,40}$'),
  "name" text not null constraint bsb_lims_methods_name_check check (length("name") >= 1 and length("name") <= 200),
  "unit" text constraint bsb_lims_methods_unit_check check ("unit" is null or length("unit") <= 40),
  "lower_limit" numeric,
  "upper_limit" numeric,
  "form_id" uuid,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key"),
  constraint bsb_lims_methods_check check ("lower_limit" is null or "upper_limit" is null or "lower_limit" <= "upper_limit")
);
alter table "better_supabase"."lims_methods" enable row level security;
revoke all on "better_supabase"."lims_methods" from public, anon, authenticated;
grant select on "better_supabase"."lims_methods" to authenticated;
grant all on "better_supabase"."lims_methods" to service_role;
create policy bsb_lims_methods_read on "better_supabase"."lims_methods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));

-- A sample received for testing. The number is SMP-1, SMP-2 and so on, or the
-- numbering block's format.
create table "better_supabase"."lims_samples" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "number" text not null,
  "sequence" bigint not null,
  "title" text not null constraint bsb_lims_samples_title_check check (length("title") >= 1 and length("title") <= 200),
  "kind" text constraint bsb_lims_samples_kind_check check ("kind" is null or length("kind") <= 100),
  "lot" text constraint bsb_lims_samples_lot_check check ("lot" is null or length("lot") <= 100),
  "received_on" date not null default current_date,
  "status" text not null default 'registered' constraint bsb_lims_samples_status_check check ("status" in ('registered', 'in_testing', 'completed', 'released', 'rejected')),
  "notes" text constraint bsb_lims_samples_notes_check check ("notes" is null or length("notes") <= 4000),
  "rejection_reason" text constraint bsb_lims_samples_rejection_reason_check check ("rejection_reason" is null or length("rejection_reason") <= 500),
  "completed_at" timestamptz,
  "released_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "sequence")
);
create index "lims_samples_list_idx" on "better_supabase"."lims_samples" ("tenant_id", "sequence" desc, "id");
create index "lims_samples_status_idx" on "better_supabase"."lims_samples" ("tenant_id", "status");
alter table "better_supabase"."lims_samples" enable row level security;
revoke all on "better_supabase"."lims_samples" from public, anon, authenticated;
grant select on "better_supabase"."lims_samples" to authenticated;
grant all on "better_supabase"."lims_samples" to service_role;
create policy bsb_lims_samples_read on "better_supabase"."lims_samples"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));

-- One measurement of a method on a sample. outcome is decided from the
-- method's limits when the result is recorded; a retest adds a row and the
-- latest per method counts. instrument_id is an asset, submission_id the form
-- submission with the readings, case_id the nonconformity an out of
-- specification result raised.
create table "better_supabase"."lims_results" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "sample_id" uuid not null,
  "method_id" uuid not null,
  "value" numeric not null,
  "outcome" text not null constraint bsb_lims_results_outcome_check check ("outcome" in ('in_spec', 'out_of_spec')),
  "instrument_id" uuid,
  "submission_id" uuid,
  "case_id" uuid,
  "note" text constraint bsb_lims_results_note_check check ("note" is null or length("note") <= 2000),
  "tested_by" uuid,
  "tested_at" timestamptz not null default now(),
  "created_at" timestamptz not null default now()
);
create index "lims_results_sample_idx" on "better_supabase"."lims_results" ("sample_id", "method_id", "tested_at" desc);
alter table "better_supabase"."lims_results" enable row level security;
revoke all on "better_supabase"."lims_results" from public, anon, authenticated;
grant select on "better_supabase"."lims_results" to authenticated;
grant all on "better_supabase"."lims_results" to service_role;
create policy bsb_lims_results_read on "better_supabase"."lims_results"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));


-- Creates or updates a test method: what is measured, its unit and its specification limits.
-- input is { key, name, unit, lowerLimit, upperLimit, formId }; key is
-- lowercase letters, digits and underscores and cannot change once saved.
-- A result below lowerLimit or above upperLimit is out of specification. formId
-- names the form that captures the raw readings. Pass method_id to update.
-- Needs lims.manage.
create or replace function "better_supabase"."upsert_lims_method"(tenant uuid, input jsonb, method_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_methods";
  v_input jsonb := coalesce(upsert_lims_method.input, '{}'::jsonb);
  v_created boolean := upsert_lims_method.method_id is null;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_lims_method.tenant is not null and coalesce(better_supabase.can('tenant', upsert_lims_method.tenant, 'lims.manage'), false))) then
    raise exception 'not allowed to save test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_input ->> 'formId' is not null then
    raise exception 'formId needs the forms block' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  begin
    if upsert_lims_method.method_id is null then
      insert into "better_supabase"."lims_methods" ("tenant_id", "key", "name", "unit", "lower_limit", "upper_limit", "form_id")
      values (upsert_lims_method.tenant, v_input ->> 'key', trim(v_input ->> 'name'), nullif(trim(v_input ->> 'unit'), ''),
        (v_input ->> 'lowerLimit')::numeric, (v_input ->> 'upperLimit')::numeric, (v_input ->> 'formId')::uuid)
      returning * into v_row;
    else
      update "better_supabase"."lims_methods" x set "name" = trim(v_input ->> 'name'), "unit" = nullif(trim(v_input ->> 'unit'), ''),
        "lower_limit" = (v_input ->> 'lowerLimit')::numeric, "upper_limit" = (v_input ->> 'upperLimit')::numeric,
        "form_id" = (v_input ->> 'formId')::uuid, "updated_at" = now()
      where x."id" = upsert_lims_method.method_id and x."tenant_id" = upsert_lims_method.tenant
      returning * into v_row;
      if not found then
        raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
      end if;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a method needs a key of lowercase letters, digits and underscores, a name of 1 to 200 characters and a lowerLimit not above the upperLimit' using errcode = '22023', hint = 'LIMS_INVALID';
  when unique_violation then
    raise exception 'this organization already has a method with that key' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_created then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_lims_method"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_lims_method"(uuid, jsonb, uuid) to authenticated, service_role;

-- Archives a method so no new result can use it. Its results stay. Needs
-- lims.manage.
create or replace function "better_supabase"."archive_lims_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_methods";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_methods" x where x."id" = archive_lims_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to archive test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  update "better_supabase"."lims_methods" x set "archived_at" = coalesce(x."archived_at", now()), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_lims_method"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_lims_method"(uuid) to authenticated, service_role;

-- Restores an archived method: results can name it again.
create or replace function "better_supabase"."restore_lims_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_methods";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_methods" x where x."id" = restore_lims_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to restore test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    update "better_supabase"."lims_methods" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_lims_method"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_lims_method"(uuid) to authenticated, service_role;

-- The organization's test methods by key; archived ones only with
-- include_archived.
create or replace function "better_supabase"."list_lims_methods"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_lims_methods.tenant is not null and coalesce(better_supabase.can('tenant', list_lims_methods.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key")
    from "better_supabase"."lims_methods" x
    where x."tenant_id" = list_lims_methods.tenant
      and (coalesce(list_lims_methods.include_archived, false) or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_lims_methods"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_lims_methods"(uuid, boolean) to authenticated, service_role;

-- The organization's test methods as a keyset page, by key unless sort says
-- otherwise (ADR 1077). filters may hold unit (a value or a list),
-- includeArchived, search, sort (key, name, createdAt), direction, facet,
-- count, limit and after.
create or replace function "better_supabase"."page_lims_methods"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_lims_methods.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_lims_methods.tenant is not null and coalesce(better_supabase.can('tenant', page_lims_methods.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('unit') then
      raise exception 'facet is one of unit' using errcode = '22023', hint = 'LIMS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'unit' then (coalesce(x."unit", ''))::text end) as v
      from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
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
      select 1 from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'name', 'createdAt') then
    raise exception 'sort is one of key, name, createdAt' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."key") <= (v_after ->> 0)::text
          and (
            (lower(x."key") < (v_after ->> 0)::text)
            or (lower(x."key") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."key") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."key") <= (v_after ->> 0)::text
          and (
            (lower(x."key") < (v_after ->> 0)::text)
            or (lower(x."key") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."key") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_lims_methods"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_lims_methods"(uuid, jsonb) to authenticated, service_role;

-- One test method the caller may read, or null.
create or replace function "better_supabase"."get_lims_method"(method_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_row jsonb;
begin
  select x."tenant_id", jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at")
    into v_tenant, v_row
    from "better_supabase"."lims_methods" x
    where x."id" = get_lims_method.method_id;
  if v_row is null then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'lims.read'), false))) then
    return null;
  end if;
  return v_row;
end;
$$;
revoke execute on function "better_supabase"."get_lims_method"(uuid) from public, anon;
grant execute on function "better_supabase"."get_lims_method"(uuid) to authenticated, service_role;

-- Registers a sample as received and numbers it (SMP-1, or the numbering
-- block's format for lims_sample). input is { title, kind, lot, receivedOn,
-- notes }. Needs lims.write.
create or replace function "better_supabase"."register_sample"(tenant uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
  v_seq bigint;
  v_number text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (register_sample.tenant is not null and coalesce(better_supabase.can('tenant', register_sample.tenant, 'lims.write'), false))) then
    raise exception 'not allowed to register samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if jsonb_typeof(register_sample.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_lims_sample_register"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using register_sample.tenant, register_sample.input;
    end if;
  end;
  if (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'lims_sample' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end) is not null then
    v_number := (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'lims_sample' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end);
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_number from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from "better_supabase"."lims_samples" x where x."tenant_id" = register_sample.tenant and x."sequence" = v_seq) then
      perform set_config('better_supabase.number_reassigned', v_number, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(register_sample.tenant::text || ':lims_sample', 0));
      select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."lims_samples" x where x."tenant_id" = register_sample.tenant;
      v_number := 'SMP-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(register_sample.tenant::text || ':lims_sample', 0));
  select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."lims_samples" x where x."tenant_id" = register_sample.tenant;
  v_number := 'SMP-' || v_seq::text;
  end if;
  begin
    insert into "better_supabase"."lims_samples" ("tenant_id", "number", "sequence", "title", "kind", "lot", "received_on", "notes", "created_by")
    values (register_sample.tenant, v_number, v_seq, trim(register_sample.input ->> 'title'),
      nullif(trim(register_sample.input ->> 'kind'), ''), nullif(trim(register_sample.input ->> 'lot'), ''),
      coalesce((register_sample.input ->> 'receivedOn')::date, current_date),
      nullif(trim(register_sample.input ->> 'notes'), ''), auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a sample needs a title of 1 to 200 characters, a kind and lot of up to 100 and notes of up to 4000' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_lims_sample_register"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."register_sample"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."register_sample"(uuid, jsonb) to authenticated, service_role;

-- One sample with its results, newest first.
create or replace function "better_supabase"."get_sample"(sample_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
begin
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = get_sample.sample_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('results', coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'sampleId', y."sample_id", 'methodId', y."method_id", 'value', y."value", 'outcome', y."outcome", 'instrumentId', y."instrument_id", 'submissionId', y."submission_id", 'caseId', y."case_id", 'note', y."note", 'testedBy', y."tested_by", 'testedAt', y."tested_at", 'createdAt', y."created_at") order by y."tested_at" desc, y."id")
    from "better_supabase"."lims_results" y where y."sample_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_sample"(uuid) from public, anon;
grant execute on function "better_supabase"."get_sample"(uuid) to authenticated, service_role;

-- Samples, newest first. filters is { status, kind (each a value or a list of
-- them), sort, direction, facet, count, limit, after, paged, total,
-- totalCap } (ADR 0749).
create or replace function "better_supabase"."list_samples"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_samples.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_samples.tenant is not null and coalesce(better_supabase.can('tenant', list_samples.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'LIMS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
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
      select 1 from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('number', 'receivedOn') then
    raise exception 'sort is one of number, receivedOn' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."received_on")::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."received_on" >= (v_after ->> 0)::date
          and (
            (x."received_on" > (v_after ->> 0)::date)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" < (v_after ->> 1)::bigint)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."received_on" asc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."received_on")::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."received_on" <= (v_after ->> 0)::date
          and (
            (x."received_on" < (v_after ->> 0)::date)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" < (v_after ->> 1)::bigint)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."received_on" desc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_samples"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_samples"(uuid, jsonb) to authenticated, service_role;

-- Marks testing as done. The sample needs a result and must be in testing.
-- Needs lims.write.
create or replace function "better_supabase"."complete_sample"(sample_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = complete_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.write'), false))) then
    raise exception 'not allowed to complete samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."status" <> 'in_testing' then
    raise exception 'only a sample in testing can be completed' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "better_supabase"."lims_samples" x set "status" = 'completed', "completed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."complete_sample"(uuid) from public, anon;
grant execute on function "better_supabase"."complete_sample"(uuid) to authenticated, service_role;

-- Releases a completed sample. Refused while the latest result of any method is
-- out of specification: record a passing retest first. Needs lims.manage.
-- @bsb-human-only
create or replace function "better_supabase"."release_sample"(sample_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = release_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to release samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."status" <> 'completed' then
    raise exception 'only a completed sample can be released' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if exists (
    select 1 from (
      select distinct on (y."method_id") y."outcome" as outcome
      from "better_supabase"."lims_results" y where y."sample_id" = v_row."id"
      order by y."method_id", y."tested_at" desc, y."id" desc
    ) latest where latest.outcome = 'out_of_spec'
  ) then
    raise exception 'a method has an out of specification result; record a passing retest first' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "better_supabase"."lims_samples" x set "status" = 'released', "released_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."release_sample"(uuid) from public, anon;
grant execute on function "better_supabase"."release_sample"(uuid) to authenticated, service_role;

-- Rejects a sample that is not released yet, with a reason of up to 500
-- characters. Needs lims.manage.
create or replace function "better_supabase"."reject_sample"(sample_id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
  v_reason text := trim(reject_sample.reason);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = reject_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to reject samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_reason is null or length(v_reason) not between 1 and 500 then
    raise exception 'a rejection needs a reason of 1 to 500 characters' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_row."status" not in ('registered', 'in_testing', 'completed') then
    raise exception 'a released or rejected sample cannot be rejected' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "better_supabase"."lims_samples" x set "status" = 'rejected', "rejection_reason" = v_reason, "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."reject_sample"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reject_sample"(uuid, text) to authenticated, service_role;

-- Records a result of a test method on a sample, as input { value, instrumentId,
-- submissionId, testedAt, note }. The result is checked against the method's
-- limits and an out of specification result raises the nonconformity case
-- (options.nonconformityKind) when the cases block is installed. The first
-- result moves the sample into testing. With options.instrumentQualification
-- the instrument must hold that qualification on the test date. Retests add
-- results; the latest per method counts. Needs lims.write.
create or replace function "better_supabase"."record_lims_result"(sample_id uuid, method_id uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_sample "better_supabase"."lims_samples";
  v_method "better_supabase"."lims_methods";
  v_row "better_supabase"."lims_results";
  v_input jsonb := coalesce(record_lims_result.input, '{}'::jsonb);
  v_value numeric;
  v_instrument uuid;
  v_submission uuid;
  v_tested timestamptz;
  v_outcome text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_sample from "better_supabase"."lims_samples" x where x."id" = record_lims_result.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_sample."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_sample."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_sample."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_sample."tenant_id", 'lims.write'), false))) then
    raise exception 'not allowed to record results' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_sample."status" not in ('registered', 'in_testing') then
    raise exception 'results can only be recorded while a sample is registered or in testing' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select * into v_method from "better_supabase"."lims_methods" x
  where x."id" = record_lims_result.method_id and x."tenant_id" = v_sample."tenant_id";
  if not found then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if v_method."archived_at" is not null then
    raise exception 'this method is archived' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  begin
    v_value := (v_input ->> 'value')::numeric;
    v_instrument := (v_input ->> 'instrumentId')::uuid;
    v_submission := (v_input ->> 'submissionId')::uuid;
    v_tested := coalesce((v_input ->> 'testedAt')::timestamptz, now());
  exception when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
    raise exception 'value is a number, instrumentId and submissionId are ids and testedAt is a timestamp' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_value is null or v_value = 'NaN'::numeric then
    raise exception 'a result needs a value' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  
  if v_instrument is not null then
    raise exception 'instrumentId needs the assets block' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_submission is not null then
    raise exception 'submissionId needs the forms block' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_lims_result_record"(uuid, uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::jsonb)', v_hook::oid::regproc)
        using record_lims_result.sample_id, record_lims_result.method_id, record_lims_result.input;
    end if;
  end;
  v_outcome := case
    when (v_method."lower_limit" is not null and v_value < v_method."lower_limit")
      or (v_method."upper_limit" is not null and v_value > v_method."upper_limit") then 'out_of_spec'
    else 'in_spec'
  end;
  begin
    insert into "better_supabase"."lims_results" ("tenant_id", "sample_id", "method_id", "value", "outcome", "instrument_id", "submission_id", "note", "tested_by", "tested_at")
    values (v_sample."tenant_id", v_sample."id", v_method."id", v_value, v_outcome, v_instrument, v_submission,
      nullif(trim(v_input ->> 'note'), ''), auth.uid(), v_tested)
    returning * into v_row;
  exception when check_violation then
    raise exception 'a note is at most 2000 characters' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_sample."status" = 'registered' then
    update "better_supabase"."lims_samples" x set "status" = 'in_testing', "updated_at" = now() where x."id" = v_sample."id";
  end if;
  null;
  if v_outcome = 'out_of_spec' then
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_lims_result_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'sampleId', v_row."sample_id", 'methodId', v_row."method_id", 'value', v_row."value", 'outcome', v_row."outcome", 'instrumentId', v_row."instrument_id", 'submissionId', v_row."submission_id", 'caseId', v_row."case_id", 'note', v_row."note", 'testedBy', v_row."tested_by", 'testedAt', v_row."tested_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."record_lims_result"(uuid, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."record_lims_result"(uuid, uuid, jsonb) to authenticated, service_role;

-- Whether an instrument (an asset) may be used on a day. Without
-- options.instrumentQualification every instrument may. Returns { instrumentId,
-- required, qualified }.
create or replace function "better_supabase"."instrument_status"(tenant uuid, asset_id uuid, on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (instrument_status.tenant is not null and coalesce(better_supabase.can('tenant', instrument_status.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read instruments' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return jsonb_build_object('instrumentId', instrument_status.asset_id, 'required', false, 'qualified', true);
end;
$$;
revoke execute on function "better_supabase"."instrument_status"(uuid, uuid, date) from public, anon;
grant execute on function "better_supabase"."instrument_status"(uuid, uuid, date) to authenticated, service_role;

-- The instruments (asset ids) that may be used on a day: the holders of
-- options.instrumentQualification, or an empty array without the option. The
-- list that a result form offers, in one call instead of one instrument_status
-- per asset.
create or replace function "better_supabase"."list_qualified_instruments"(tenant uuid, on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_qualified_instruments.tenant is not null and coalesce(better_supabase.can('tenant', list_qualified_instruments.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read instruments' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return '[]'::jsonb;
end;
$$;
revoke execute on function "better_supabase"."list_qualified_instruments"(uuid, date) from public, anon;
grant execute on function "better_supabase"."list_qualified_instruments"(uuid, date) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."lims_methods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lims_methods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lims_methods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lims_methods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."lims_samples" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lims_samples" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lims_samples" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lims_samples" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."lims_results" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lims_results" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lims_results" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lims_results" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "lims_results_tenant_idx" on "better_supabase"."lims_results" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."lims_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."lims_samples"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_165_lims.sql
-- better-supabase module: lims
-- @bsb-block-data lims
-- @bsb-hash sha256:7b7e412cabd4be556c915fdce87de40880f85a2850a13ec2253ba8cffc91fa5e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('lims', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_165_lims.sql
-- better-supabase module: lims
-- @bsb-block lims@1 managed
-- @bsb-hash sha256:bcb27bd8d558ec0afb8494503cd3c6204aec5a4ad93d1c8cd67be4b67e99498b
-- Samples, test methods with specification limits, results through forms, a nonconformity case for every out of specification result and instruments from assets that must hold a valid qualification.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- A laboratory information system: samples, test methods with specification
-- limits, results and the instruments that produced them.

-- What a laboratory measures: a key, a unit and the specification limits a
-- result must stay within. form_id names the form that captures the readings.
create table "better_supabase"."lims_methods" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_lims_methods_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,40}$'),
  "name" text not null constraint bsb_lims_methods_name_check check (length("name") >= 1 and length("name") <= 200),
  "unit" text constraint bsb_lims_methods_unit_check check ("unit" is null or length("unit") <= 40),
  "lower_limit" numeric,
  "upper_limit" numeric,
  "form_id" uuid,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key"),
  constraint bsb_lims_methods_check check ("lower_limit" is null or "upper_limit" is null or "lower_limit" <= "upper_limit")
);
alter table "better_supabase"."lims_methods" enable row level security;
revoke all on "better_supabase"."lims_methods" from public, anon, authenticated;
grant select on "better_supabase"."lims_methods" to authenticated;
grant all on "better_supabase"."lims_methods" to service_role;
create policy bsb_lims_methods_read on "better_supabase"."lims_methods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));

-- A sample received for testing. The number is SMP-1, SMP-2 and so on, or the
-- numbering block's format.
create table "better_supabase"."lims_samples" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "number" text not null,
  "sequence" bigint not null,
  "title" text not null constraint bsb_lims_samples_title_check check (length("title") >= 1 and length("title") <= 200),
  "kind" text constraint bsb_lims_samples_kind_check check ("kind" is null or length("kind") <= 100),
  "lot" text constraint bsb_lims_samples_lot_check check ("lot" is null or length("lot") <= 100),
  "received_on" date not null default current_date,
  "status" text not null default 'registered' constraint bsb_lims_samples_status_check check ("status" in ('registered', 'in_testing', 'completed', 'released', 'rejected')),
  "notes" text constraint bsb_lims_samples_notes_check check ("notes" is null or length("notes") <= 4000),
  "rejection_reason" text constraint bsb_lims_samples_rejection_reason_check check ("rejection_reason" is null or length("rejection_reason") <= 500),
  "completed_at" timestamptz,
  "released_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "sequence")
);
create index "lims_samples_list_idx" on "better_supabase"."lims_samples" ("tenant_id", "sequence" desc, "id");
create index "lims_samples_status_idx" on "better_supabase"."lims_samples" ("tenant_id", "status");
alter table "better_supabase"."lims_samples" enable row level security;
revoke all on "better_supabase"."lims_samples" from public, anon, authenticated;
grant select on "better_supabase"."lims_samples" to authenticated;
grant all on "better_supabase"."lims_samples" to service_role;
create policy bsb_lims_samples_read on "better_supabase"."lims_samples"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));

-- One measurement of a method on a sample. outcome is decided from the
-- method's limits when the result is recorded; a retest adds a row and the
-- latest per method counts. instrument_id is an asset, submission_id the form
-- submission with the readings, case_id the nonconformity an out of
-- specification result raised.
create table "better_supabase"."lims_results" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "sample_id" uuid not null,
  "method_id" uuid not null,
  "value" numeric not null,
  "outcome" text not null constraint bsb_lims_results_outcome_check check ("outcome" in ('in_spec', 'out_of_spec')),
  "instrument_id" uuid,
  "submission_id" uuid,
  "case_id" uuid,
  "note" text constraint bsb_lims_results_note_check check ("note" is null or length("note") <= 2000),
  "tested_by" uuid,
  "tested_at" timestamptz not null default now(),
  "created_at" timestamptz not null default now()
);
create index "lims_results_sample_idx" on "better_supabase"."lims_results" ("sample_id", "method_id", "tested_at" desc);
alter table "better_supabase"."lims_results" enable row level security;
revoke all on "better_supabase"."lims_results" from public, anon, authenticated;
grant select on "better_supabase"."lims_results" to authenticated;
grant all on "better_supabase"."lims_results" to service_role;
create policy bsb_lims_results_read on "better_supabase"."lims_results"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));


-- Creates or updates a test method: what is measured, its unit and its specification limits.
-- input is { key, name, unit, lowerLimit, upperLimit, formId }; key is
-- lowercase letters, digits and underscores and cannot change once saved.
-- A result below lowerLimit or above upperLimit is out of specification. formId
-- names the form that captures the raw readings. Pass method_id to update.
-- Needs lims.manage.
create or replace function "better_supabase"."upsert_lims_method"(tenant uuid, input jsonb, method_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_methods";
  v_input jsonb := coalesce(upsert_lims_method.input, '{}'::jsonb);
  v_created boolean := upsert_lims_method.method_id is null;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_lims_method.tenant is not null and coalesce(better_supabase.can('tenant', upsert_lims_method.tenant, 'lims.manage'), false))) then
    raise exception 'not allowed to save test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_input ->> 'formId' is not null and not exists (
    select 1 from "better_supabase"."forms" y
    where y."id" = (v_input ->> 'formId')::uuid
      and y."tenant_id" = better_supabase.try_column_type(upsert_lims_method.tenant::text, (null::"better_supabase"."forms")."tenant_id")
  ) then
    raise exception 'the form is not a form of this organization' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  begin
    if upsert_lims_method.method_id is null then
      insert into "better_supabase"."lims_methods" ("tenant_id", "key", "name", "unit", "lower_limit", "upper_limit", "form_id")
      values (upsert_lims_method.tenant, v_input ->> 'key', trim(v_input ->> 'name'), nullif(trim(v_input ->> 'unit'), ''),
        (v_input ->> 'lowerLimit')::numeric, (v_input ->> 'upperLimit')::numeric, (v_input ->> 'formId')::uuid)
      returning * into v_row;
    else
      update "better_supabase"."lims_methods" x set "name" = trim(v_input ->> 'name'), "unit" = nullif(trim(v_input ->> 'unit'), ''),
        "lower_limit" = (v_input ->> 'lowerLimit')::numeric, "upper_limit" = (v_input ->> 'upperLimit')::numeric,
        "form_id" = (v_input ->> 'formId')::uuid, "updated_at" = now()
      where x."id" = upsert_lims_method.method_id and x."tenant_id" = upsert_lims_method.tenant
      returning * into v_row;
      if not found then
        raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
      end if;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a method needs a key of lowercase letters, digits and underscores, a name of 1 to 200 characters and a lowerLimit not above the upperLimit' using errcode = '22023', hint = 'LIMS_INVALID';
  when unique_violation then
    raise exception 'this organization already has a method with that key' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_created then
    perform "better_supabase".emit_event(
    'lims_method.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key"),
    'lims-methods/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/lims'
  );
  else
    perform "better_supabase".emit_event(
    'lims_method.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key"),
    'lims-methods/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/lims'
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_lims_method"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_lims_method"(uuid, jsonb, uuid) to authenticated, service_role;

-- Archives a method so no new result can use it. Its results stay. Needs
-- lims.manage.
create or replace function "better_supabase"."archive_lims_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_methods";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_methods" x where x."id" = archive_lims_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to archive test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  update "better_supabase"."lims_methods" x set "archived_at" = coalesce(x."archived_at", now()), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  perform "better_supabase".emit_event(
    'lims_method.archived',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key"),
    'lims-methods/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/lims'
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_lims_method"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_lims_method"(uuid) to authenticated, service_role;

-- Restores an archived method: results can name it again.
create or replace function "better_supabase"."restore_lims_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_methods";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_methods" x where x."id" = restore_lims_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to restore test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    update "better_supabase"."lims_methods" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
    perform "better_supabase".emit_event(
    'lims_method.restored',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key"),
    'lims-methods/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/lims'
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_lims_method"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_lims_method"(uuid) to authenticated, service_role;

-- The organization's test methods by key; archived ones only with
-- include_archived.
create or replace function "better_supabase"."list_lims_methods"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_lims_methods.tenant is not null and coalesce(better_supabase.can('tenant', list_lims_methods.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key")
    from "better_supabase"."lims_methods" x
    where x."tenant_id" = list_lims_methods.tenant
      and (coalesce(list_lims_methods.include_archived, false) or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_lims_methods"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_lims_methods"(uuid, boolean) to authenticated, service_role;

-- The organization's test methods as a keyset page, by key unless sort says
-- otherwise (ADR 1077). filters may hold unit (a value or a list),
-- includeArchived, search, sort (key, name, createdAt), direction, facet,
-- count, limit and after.
create or replace function "better_supabase"."page_lims_methods"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_lims_methods.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_lims_methods.tenant is not null and coalesce(better_supabase.can('tenant', page_lims_methods.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('unit') then
      raise exception 'facet is one of unit' using errcode = '22023', hint = 'LIMS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'unit' then (coalesce(x."unit", ''))::text end) as v
      from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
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
      select 1 from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'name', 'createdAt') then
    raise exception 'sort is one of key, name, createdAt' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."key") <= (v_after ->> 0)::text
          and (
            (lower(x."key") < (v_after ->> 0)::text)
            or (lower(x."key") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."key") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."key") <= (v_after ->> 0)::text
          and (
            (lower(x."key") < (v_after ->> 0)::text)
            or (lower(x."key") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."key") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_lims_methods"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_lims_methods"(uuid, jsonb) to authenticated, service_role;

-- One test method the caller may read, or null.
create or replace function "better_supabase"."get_lims_method"(method_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_row jsonb;
begin
  select x."tenant_id", jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at")
    into v_tenant, v_row
    from "better_supabase"."lims_methods" x
    where x."id" = get_lims_method.method_id;
  if v_row is null then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'lims.read'), false))) then
    return null;
  end if;
  return v_row;
end;
$$;
revoke execute on function "better_supabase"."get_lims_method"(uuid) from public, anon;
grant execute on function "better_supabase"."get_lims_method"(uuid) to authenticated, service_role;

-- Registers a sample as received and numbers it (SMP-1, or the numbering
-- block's format for lims_sample). input is { title, kind, lot, receivedOn,
-- notes }. Needs lims.write.
create or replace function "better_supabase"."register_sample"(tenant uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
  v_seq bigint;
  v_number text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (register_sample.tenant is not null and coalesce(better_supabase.can('tenant', register_sample.tenant, 'lims.write'), false))) then
    raise exception 'not allowed to register samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if jsonb_typeof(register_sample.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_lims_sample_register"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using register_sample.tenant, register_sample.input;
    end if;
  end;
  if (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'lims_sample' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end) is not null then
    v_number := (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'lims_sample' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end);
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_number from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from "better_supabase"."lims_samples" x where x."tenant_id" = register_sample.tenant and x."sequence" = v_seq) then
      perform set_config('better_supabase.number_reassigned', v_number, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(register_sample.tenant::text || ':lims_sample', 0));
      select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."lims_samples" x where x."tenant_id" = register_sample.tenant;
      v_number := 'SMP-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(register_sample.tenant::text || ':lims_sample', 0));
  select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."lims_samples" x where x."tenant_id" = register_sample.tenant;
  v_number := 'SMP-' || v_seq::text;
  end if;
  begin
    insert into "better_supabase"."lims_samples" ("tenant_id", "number", "sequence", "title", "kind", "lot", "received_on", "notes", "created_by")
    values (register_sample.tenant, v_number, v_seq, trim(register_sample.input ->> 'title'),
      nullif(trim(register_sample.input ->> 'kind'), ''), nullif(trim(register_sample.input ->> 'lot'), ''),
      coalesce((register_sample.input ->> 'receivedOn')::date, current_date),
      nullif(trim(register_sample.input ->> 'notes'), ''), auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a sample needs a title of 1 to 200 characters, a kind and lot of up to 100 and notes of up to 4000' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  perform "better_supabase".emit_event(
    'lims_sample.registered',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status"),
    'lims-samples/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/lims'
  );
  perform better_supabase.audit_event(
    event_type => 'lims_sample.registered',
    category => 'data',
    target_type => 'lims_sample',
    record_id => v_row."id"::text,
    target_label => v_row."number",
    summary => 'sample registered',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_lims_sample_register"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."register_sample"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."register_sample"(uuid, jsonb) to authenticated, service_role;

-- One sample with its results, newest first.
create or replace function "better_supabase"."get_sample"(sample_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
begin
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = get_sample.sample_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('results', coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'sampleId', y."sample_id", 'methodId', y."method_id", 'value', y."value", 'outcome', y."outcome", 'instrumentId', y."instrument_id", 'submissionId', y."submission_id", 'caseId', y."case_id", 'note', y."note", 'testedBy', y."tested_by", 'testedAt', y."tested_at", 'createdAt', y."created_at") order by y."tested_at" desc, y."id")
    from "better_supabase"."lims_results" y where y."sample_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_sample"(uuid) from public, anon;
grant execute on function "better_supabase"."get_sample"(uuid) to authenticated, service_role;

-- Samples, newest first. filters is { status, kind (each a value or a list of
-- them), sort, direction, facet, count, limit, after, paged, total,
-- totalCap } (ADR 0749).
create or replace function "better_supabase"."list_samples"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_samples.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_samples.tenant is not null and coalesce(better_supabase.can('tenant', list_samples.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'LIMS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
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
      select 1 from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('number', 'receivedOn') then
    raise exception 'sort is one of number, receivedOn' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."received_on")::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."received_on" >= (v_after ->> 0)::date
          and (
            (x."received_on" > (v_after ->> 0)::date)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" < (v_after ->> 1)::bigint)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."received_on" asc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."received_on")::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."received_on" <= (v_after ->> 0)::date
          and (
            (x."received_on" < (v_after ->> 0)::date)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" < (v_after ->> 1)::bigint)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."received_on" desc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_samples"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_samples"(uuid, jsonb) to authenticated, service_role;

-- Marks testing as done. The sample needs a result and must be in testing.
-- Needs lims.write.
create or replace function "better_supabase"."complete_sample"(sample_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = complete_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.write'), false))) then
    raise exception 'not allowed to complete samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."status" <> 'in_testing' then
    raise exception 'only a sample in testing can be completed' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "better_supabase"."lims_samples" x set "status" = 'completed', "completed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  perform "better_supabase".emit_event(
    'lims_sample.completed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status"),
    'lims-samples/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/lims'
  );
  perform better_supabase.audit_event(
    event_type => 'lims_sample.completed',
    category => 'data',
    target_type => 'lims_sample',
    record_id => v_row."id"::text,
    target_label => v_row."number",
    summary => 'sample testing completed',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."complete_sample"(uuid) from public, anon;
grant execute on function "better_supabase"."complete_sample"(uuid) to authenticated, service_role;

-- Releases a completed sample. Refused while the latest result of any method is
-- out of specification: record a passing retest first. Needs lims.manage.
-- @bsb-human-only
create or replace function "better_supabase"."release_sample"(sample_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = release_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to release samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."status" <> 'completed' then
    raise exception 'only a completed sample can be released' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if exists (
    select 1 from (
      select distinct on (y."method_id") y."outcome" as outcome
      from "better_supabase"."lims_results" y where y."sample_id" = v_row."id"
      order by y."method_id", y."tested_at" desc, y."id" desc
    ) latest where latest.outcome = 'out_of_spec'
  ) then
    raise exception 'a method has an out of specification result; record a passing retest first' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "better_supabase"."lims_samples" x set "status" = 'released', "released_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  perform "better_supabase".emit_event(
    'lims_sample.released',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status"),
    'lims-samples/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/lims'
  );
  perform better_supabase.audit_event(
    event_type => 'lims_sample.released',
    category => 'data',
    target_type => 'lims_sample',
    record_id => v_row."id"::text,
    target_label => v_row."number",
    summary => 'sample released',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."release_sample"(uuid) from public, anon;
grant execute on function "better_supabase"."release_sample"(uuid) to authenticated, service_role;

-- Rejects a sample that is not released yet, with a reason of up to 500
-- characters. Needs lims.manage.
create or replace function "better_supabase"."reject_sample"(sample_id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
  v_reason text := trim(reject_sample.reason);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = reject_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to reject samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_reason is null or length(v_reason) not between 1 and 500 then
    raise exception 'a rejection needs a reason of 1 to 500 characters' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_row."status" not in ('registered', 'in_testing', 'completed') then
    raise exception 'a released or rejected sample cannot be rejected' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "better_supabase"."lims_samples" x set "status" = 'rejected', "rejection_reason" = v_reason, "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  perform "better_supabase".emit_event(
    'lims_sample.rejected',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status"),
    'lims-samples/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/lims'
  );
  perform better_supabase.audit_event(
    event_type => 'lims_sample.rejected',
    category => 'data',
    target_type => 'lims_sample',
    record_id => v_row."id"::text,
    target_label => v_row."number",
    summary => 'sample rejected',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."reject_sample"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reject_sample"(uuid, text) to authenticated, service_role;

-- Records a result of a test method on a sample, as input { value, instrumentId,
-- submissionId, testedAt, note }. The result is checked against the method's
-- limits and an out of specification result raises the nonconformity case
-- (options.nonconformityKind) when the cases block is installed. The first
-- result moves the sample into testing. With options.instrumentQualification
-- the instrument must hold that qualification on the test date. Retests add
-- results; the latest per method counts. Needs lims.write.
create or replace function "better_supabase"."record_lims_result"(sample_id uuid, method_id uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_sample "better_supabase"."lims_samples";
  v_method "better_supabase"."lims_methods";
  v_row "better_supabase"."lims_results";
  v_input jsonb := coalesce(record_lims_result.input, '{}'::jsonb);
  v_value numeric;
  v_instrument uuid;
  v_submission uuid;
  v_tested timestamptz;
  v_outcome text;
  v_kind uuid;
  v_case "better_supabase"."cases";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_sample from "better_supabase"."lims_samples" x where x."id" = record_lims_result.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_sample."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_sample."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_sample."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_sample."tenant_id", 'lims.write'), false))) then
    raise exception 'not allowed to record results' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_sample."status" not in ('registered', 'in_testing') then
    raise exception 'results can only be recorded while a sample is registered or in testing' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select * into v_method from "better_supabase"."lims_methods" x
  where x."id" = record_lims_result.method_id and x."tenant_id" = v_sample."tenant_id";
  if not found then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if v_method."archived_at" is not null then
    raise exception 'this method is archived' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  begin
    v_value := (v_input ->> 'value')::numeric;
    v_instrument := (v_input ->> 'instrumentId')::uuid;
    v_submission := (v_input ->> 'submissionId')::uuid;
    v_tested := coalesce((v_input ->> 'testedAt')::timestamptz, now());
  exception when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
    raise exception 'value is a number, instrumentId and submissionId are ids and testedAt is a timestamp' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_value is null or v_value = 'NaN'::numeric then
    raise exception 'a result needs a value' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  
  if v_instrument is not null then
    if not exists (
      select 1 from "better_supabase"."assets" y
      where y."id" = v_instrument
        and y."tenant_id" = better_supabase.try_column_type(v_sample."tenant_id"::text, (null::"better_supabase"."assets")."tenant_id")
    ) then
      raise exception 'the instrument is not an asset of this organization' using errcode = '22023', hint = 'LIMS_INVALID';
    end if;
  end if;
  if v_submission is not null and not exists (
    select 1 from "better_supabase"."form_submissions" y
    where y."id" = v_submission
      and y."tenant_id" = better_supabase.try_column_type(v_sample."tenant_id"::text, (null::"better_supabase"."form_submissions")."tenant_id")
      and (v_method."form_id" is null or y."form_id" = v_method."form_id")
  ) then
    raise exception 'the submission is not a submission of the method''s form in this organization' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_lims_result_record"(uuid, uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::jsonb)', v_hook::oid::regproc)
        using record_lims_result.sample_id, record_lims_result.method_id, record_lims_result.input;
    end if;
  end;
  v_outcome := case
    when (v_method."lower_limit" is not null and v_value < v_method."lower_limit")
      or (v_method."upper_limit" is not null and v_value > v_method."upper_limit") then 'out_of_spec'
    else 'in_spec'
  end;
  begin
    insert into "better_supabase"."lims_results" ("tenant_id", "sample_id", "method_id", "value", "outcome", "instrument_id", "submission_id", "note", "tested_by", "tested_at")
    values (v_sample."tenant_id", v_sample."id", v_method."id", v_value, v_outcome, v_instrument, v_submission,
      nullif(trim(v_input ->> 'note'), ''), auth.uid(), v_tested)
    returning * into v_row;
  exception when check_violation then
    raise exception 'a note is at most 2000 characters' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_sample."status" = 'registered' then
    update "better_supabase"."lims_samples" x set "status" = 'in_testing', "updated_at" = now() where x."id" = v_sample."id";
  end if;
  perform "better_supabase".emit_event(
    'lims_result.recorded',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'sampleId', v_row."sample_id", 'methodId', v_row."method_id", 'value', v_row."value", 'outcome', v_row."outcome", 'caseId', v_row."case_id"),
    'lims-samples/' || v_row."sample_id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/lims'
  );
  perform better_supabase.audit_event(
    event_type => 'lims_result.recorded',
    category => 'data',
    target_type => 'lims_sample',
    record_id => v_row."sample_id"::text,
    target_label => v_sample."number",
    summary => 'result recorded',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'sampleId', v_row."sample_id", 'methodId', v_row."method_id", 'value', v_row."value", 'outcome', v_row."outcome", 'caseId', v_row."case_id")
  );
  if v_outcome = 'out_of_spec' then
    select y."id" into v_kind from "better_supabase"."case_kinds" y
    where y."tenant_id" = better_supabase.try_column_type(v_sample."tenant_id"::text, (null::"better_supabase"."case_kinds")."tenant_id") and y."key" = 'nonconformity' and y."archived_at" is null;
    if v_kind is null then
      perform "better_supabase"."ensure_case_kinds"(v_sample."tenant_id");
      select y."id" into v_kind from "better_supabase"."case_kinds" y
    where y."tenant_id" = better_supabase.try_column_type(v_sample."tenant_id"::text, (null::"better_supabase"."case_kinds")."tenant_id") and y."key" = 'nonconformity' and y."archived_at" is null;
    end if;
    if v_kind is not null then
      v_case := "better_supabase"."open_case_as"(v_kind, jsonb_build_object(
        'title', left(v_sample."number" || ': ' || v_method."name" || ' out of specification', 200),
        'description', 'Result ' || v_value::text || coalesce(' ' || v_method."unit", '') || ' for ' || v_method."name" || ', limits ' || coalesce(v_method."lower_limit"::text, 'none') || ' to ' || coalesce(v_method."upper_limit"::text, 'none'),
        'source', 'internal',
        'occurredAt', v_tested,
        'originType', 'lims_sample',
        'originId', v_sample."id"::text
      ), auth.uid());
      update "better_supabase"."lims_results" x set "case_id" = v_case."id" where x."id" = v_row."id" returning * into v_row;
    end if;
    perform "better_supabase".emit_event(
    'lims_result.flagged',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'sampleId', v_row."sample_id", 'methodId', v_row."method_id", 'value', v_row."value", 'outcome', v_row."outcome", 'caseId', v_row."case_id"),
    'lims-samples/' || v_row."sample_id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/lims'
  );
  perform better_supabase.audit_event(
    event_type => 'lims_result.flagged',
    category => 'data',
    target_type => 'lims_sample',
    record_id => v_row."sample_id"::text,
    target_label => v_sample."number",
    summary => 'result out of specification',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'sampleId', v_row."sample_id", 'methodId', v_row."method_id", 'value', v_row."value", 'outcome', v_row."outcome", 'caseId', v_row."case_id")
  );
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_lims_result_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'sampleId', v_row."sample_id", 'methodId', v_row."method_id", 'value', v_row."value", 'outcome', v_row."outcome", 'instrumentId', v_row."instrument_id", 'submissionId', v_row."submission_id", 'caseId', v_row."case_id", 'note', v_row."note", 'testedBy', v_row."tested_by", 'testedAt', v_row."tested_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."record_lims_result"(uuid, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."record_lims_result"(uuid, uuid, jsonb) to authenticated, service_role;

-- Whether an instrument (an asset) may be used on a day. Without
-- options.instrumentQualification every instrument may. Returns { instrumentId,
-- required, qualified }.
create or replace function "better_supabase"."instrument_status"(tenant uuid, asset_id uuid, on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (instrument_status.tenant is not null and coalesce(better_supabase.can('tenant', instrument_status.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read instruments' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return jsonb_build_object('instrumentId', instrument_status.asset_id, 'required', false, 'qualified', true);
end;
$$;
revoke execute on function "better_supabase"."instrument_status"(uuid, uuid, date) from public, anon;
grant execute on function "better_supabase"."instrument_status"(uuid, uuid, date) to authenticated, service_role;

-- The instruments (asset ids) that may be used on a day: the holders of
-- options.instrumentQualification, or an empty array without the option. The
-- list that a result form offers, in one call instead of one instrument_status
-- per asset.
create or replace function "better_supabase"."list_qualified_instruments"(tenant uuid, on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_qualified_instruments.tenant is not null and coalesce(better_supabase.can('tenant', list_qualified_instruments.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read instruments' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return '[]'::jsonb;
end;
$$;
revoke execute on function "better_supabase"."list_qualified_instruments"(uuid, date) from public, anon;
grant execute on function "better_supabase"."list_qualified_instruments"(uuid, date) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."lims_methods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lims_methods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lims_methods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lims_methods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."lims_samples" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lims_samples" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lims_samples" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lims_samples" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."lims_results" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lims_results" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lims_results" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lims_results" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "lims_results_tenant_idx" on "better_supabase"."lims_results" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."lims_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."lims_samples"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.lims_samples deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"lims_sample","event_prefix":"lims_sample"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.lims_methods deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"lims_method","event_prefix":"lims_method","archive_column":"archived_at"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.lims_results deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"lims_result","event_prefix":"lims_result"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_165_lims.sql
-- better-supabase module: lims
-- @bsb-block-data lims
-- @bsb-hash sha256:7b7e412cabd4be556c915fdce87de40880f85a2850a13ec2253ba8cffc91fa5e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('lims', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_165_lims.sql
-- better-supabase module: lims
-- @bsb-block lims@1 managed
-- @bsb-hash sha256:f30725fc13919079cb4bbf1aafffb74e297499edfc463b1f8047691c68980a2c
-- Samples, test methods with specification limits, results through forms, a nonconformity case for every out of specification result and instruments from assets that must hold a valid qualification.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- A laboratory information system: samples, test methods with specification
-- limits, results and the instruments that produced them.

-- What a laboratory measures: a key, a unit and the specification limits a
-- result must stay within. form_id names the form that captures the readings.
create table "app_private"."lims_methods" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_lims_methods_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,40}$'),
  "name" text not null constraint bsb_lims_methods_name_check check (length("name") >= 1 and length("name") <= 200),
  "unit" text constraint bsb_lims_methods_unit_check check ("unit" is null or length("unit") <= 40),
  "lower_limit" numeric,
  "upper_limit" numeric,
  "form_id" uuid,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key"),
  constraint bsb_lims_methods_check check ("lower_limit" is null or "upper_limit" is null or "lower_limit" <= "upper_limit")
);
alter table "app_private"."lims_methods" enable row level security;
revoke all on "app_private"."lims_methods" from public, anon, authenticated;
grant select on "app_private"."lims_methods" to authenticated;
grant all on "app_private"."lims_methods" to service_role;
create policy bsb_lims_methods_read on "app_private"."lims_methods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));

-- A sample received for testing. The number is SMP-1, SMP-2 and so on, or the
-- numbering block's format.
create table "app_private"."lims_samples" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "number" text not null,
  "sequence" bigint not null,
  "title" text not null constraint bsb_lims_samples_title_check check (length("title") >= 1 and length("title") <= 200),
  "kind" text constraint bsb_lims_samples_kind_check check ("kind" is null or length("kind") <= 100),
  "lot" text constraint bsb_lims_samples_lot_check check ("lot" is null or length("lot") <= 100),
  "received_on" date not null default current_date,
  "status" text not null default 'registered' constraint bsb_lims_samples_status_check check ("status" in ('registered', 'in_testing', 'completed', 'released', 'rejected')),
  "notes" text constraint bsb_lims_samples_notes_check check ("notes" is null or length("notes") <= 4000),
  "rejection_reason" text constraint bsb_lims_samples_rejection_reason_check check ("rejection_reason" is null or length("rejection_reason") <= 500),
  "completed_at" timestamptz,
  "released_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "sequence")
);
create index "lims_samples_list_idx" on "app_private"."lims_samples" ("tenant_id", "sequence" desc, "id");
create index "lims_samples_status_idx" on "app_private"."lims_samples" ("tenant_id", "status");
alter table "app_private"."lims_samples" enable row level security;
revoke all on "app_private"."lims_samples" from public, anon, authenticated;
grant select on "app_private"."lims_samples" to authenticated;
grant all on "app_private"."lims_samples" to service_role;
create policy bsb_lims_samples_read on "app_private"."lims_samples"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));

-- One measurement of a method on a sample. outcome is decided from the
-- method's limits when the result is recorded; a retest adds a row and the
-- latest per method counts. instrument_id is an asset, submission_id the form
-- submission with the readings, case_id the nonconformity an out of
-- specification result raised.
create table "app_private"."lims_results" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "sample_id" uuid not null,
  "method_id" uuid not null,
  "value" numeric not null,
  "outcome" text not null constraint bsb_lims_results_outcome_check check ("outcome" in ('in_spec', 'out_of_spec')),
  "instrument_id" uuid,
  "submission_id" uuid,
  "case_id" uuid,
  "note" text constraint bsb_lims_results_note_check check ("note" is null or length("note") <= 2000),
  "tested_by" uuid,
  "tested_at" timestamptz not null default now(),
  "created_at" timestamptz not null default now()
);
create index "lims_results_sample_idx" on "app_private"."lims_results" ("sample_id", "method_id", "tested_at" desc);
alter table "app_private"."lims_results" enable row level security;
revoke all on "app_private"."lims_results" from public, anon, authenticated;
grant select on "app_private"."lims_results" to authenticated;
grant all on "app_private"."lims_results" to service_role;
create policy bsb_lims_results_read on "app_private"."lims_results"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));


-- Creates or updates a test method: what is measured, its unit and its specification limits.
-- input is { key, name, unit, lowerLimit, upperLimit, formId }; key is
-- lowercase letters, digits and underscores and cannot change once saved.
-- A result below lowerLimit or above upperLimit is out of specification. formId
-- names the form that captures the raw readings. Pass method_id to update.
-- Needs lims.manage.
create or replace function "app_private"."upsert_lims_method"(tenant uuid, input jsonb, method_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."lims_methods";
  v_input jsonb := coalesce(upsert_lims_method.input, '{}'::jsonb);
  v_created boolean := upsert_lims_method.method_id is null;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_lims_method.tenant is not null and coalesce(better_supabase.can('tenant', upsert_lims_method.tenant, 'lims.manage'), false))) then
    raise exception 'not allowed to save test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_input ->> 'formId' is not null then
    raise exception 'formId needs the forms block' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  begin
    if upsert_lims_method.method_id is null then
      insert into "app_private"."lims_methods" ("tenant_id", "key", "name", "unit", "lower_limit", "upper_limit", "form_id")
      values (upsert_lims_method.tenant, v_input ->> 'key', trim(v_input ->> 'name'), nullif(trim(v_input ->> 'unit'), ''),
        (v_input ->> 'lowerLimit')::numeric, (v_input ->> 'upperLimit')::numeric, (v_input ->> 'formId')::uuid)
      returning * into v_row;
    else
      update "app_private"."lims_methods" x set "name" = trim(v_input ->> 'name'), "unit" = nullif(trim(v_input ->> 'unit'), ''),
        "lower_limit" = (v_input ->> 'lowerLimit')::numeric, "upper_limit" = (v_input ->> 'upperLimit')::numeric,
        "form_id" = (v_input ->> 'formId')::uuid, "updated_at" = now()
      where x."id" = upsert_lims_method.method_id and x."tenant_id" = upsert_lims_method.tenant
      returning * into v_row;
      if not found then
        raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
      end if;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a method needs a key of lowercase letters, digits and underscores, a name of 1 to 200 characters and a lowerLimit not above the upperLimit' using errcode = '22023', hint = 'LIMS_INVALID';
  when unique_violation then
    raise exception 'this organization already has a method with that key' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_created then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."upsert_lims_method"(uuid, jsonb, uuid) from public, anon;
grant execute on function "app_private"."upsert_lims_method"(uuid, jsonb, uuid) to authenticated, service_role;

-- Archives a method so no new result can use it. Its results stay. Needs
-- lims.manage.
create or replace function "app_private"."archive_lims_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."lims_methods";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."lims_methods" x where x."id" = archive_lims_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to archive test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  update "app_private"."lims_methods" x set "archived_at" = coalesce(x."archived_at", now()), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."archive_lims_method"(uuid) from public, anon;
grant execute on function "app_private"."archive_lims_method"(uuid) to authenticated, service_role;

-- Restores an archived method: results can name it again.
create or replace function "app_private"."restore_lims_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."lims_methods";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."lims_methods" x where x."id" = restore_lims_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to restore test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    update "app_private"."lims_methods" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."restore_lims_method"(uuid) from public, anon;
grant execute on function "app_private"."restore_lims_method"(uuid) to authenticated, service_role;

-- The organization's test methods by key; archived ones only with
-- include_archived.
create or replace function "app_private"."list_lims_methods"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_lims_methods.tenant is not null and coalesce(better_supabase.can('tenant', list_lims_methods.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key")
    from "app_private"."lims_methods" x
    where x."tenant_id" = list_lims_methods.tenant
      and (coalesce(list_lims_methods.include_archived, false) or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_lims_methods"(uuid, boolean) from public, anon;
grant execute on function "app_private"."list_lims_methods"(uuid, boolean) to authenticated, service_role;

-- The organization's test methods as a keyset page, by key unless sort says
-- otherwise (ADR 1077). filters may hold unit (a value or a list),
-- includeArchived, search, sort (key, name, createdAt), direction, facet,
-- count, limit and after.
create or replace function "app_private"."page_lims_methods"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_lims_methods.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_lims_methods.tenant is not null and coalesce(better_supabase.can('tenant', page_lims_methods.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('unit') then
      raise exception 'facet is one of unit' using errcode = '22023', hint = 'LIMS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'unit' then (coalesce(x."unit", ''))::text end) as v
      from "app_private"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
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
      select 1 from "app_private"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'name', 'createdAt') then
    raise exception 'sort is one of key, name, createdAt' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."key") <= (v_after ->> 0)::text
          and (
            (lower(x."key") < (v_after ->> 0)::text)
            or (lower(x."key") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."key") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."key") <= (v_after ->> 0)::text
          and (
            (lower(x."key") < (v_after ->> 0)::text)
            or (lower(x."key") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."key") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_lims_methods"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_lims_methods"(uuid, jsonb) to authenticated, service_role;

-- One test method the caller may read, or null.
create or replace function "app_private"."get_lims_method"(method_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_row jsonb;
begin
  select x."tenant_id", jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at")
    into v_tenant, v_row
    from "app_private"."lims_methods" x
    where x."id" = get_lims_method.method_id;
  if v_row is null then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'lims.read'), false))) then
    return null;
  end if;
  return v_row;
end;
$$;
revoke execute on function "app_private"."get_lims_method"(uuid) from public, anon;
grant execute on function "app_private"."get_lims_method"(uuid) to authenticated, service_role;

-- Registers a sample as received and numbers it (SMP-1, or the numbering
-- block's format for lims_sample). input is { title, kind, lot, receivedOn,
-- notes }. Needs lims.write.
create or replace function "app_private"."register_sample"(tenant uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."lims_samples";
  v_seq bigint;
  v_number text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (register_sample.tenant is not null and coalesce(better_supabase.can('tenant', register_sample.tenant, 'lims.write'), false))) then
    raise exception 'not allowed to register samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if jsonb_typeof(register_sample.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_lims_sample_register"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using register_sample.tenant, register_sample.input;
    end if;
  end;
  if (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'lims_sample' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end) is not null then
    v_number := (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'lims_sample' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end);
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_number from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from "app_private"."lims_samples" x where x."tenant_id" = register_sample.tenant and x."sequence" = v_seq) then
      perform set_config('better_supabase.number_reassigned', v_number, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(register_sample.tenant::text || ':lims_sample', 0));
      select coalesce(max(x."sequence"), 0) + 1 into v_seq from "app_private"."lims_samples" x where x."tenant_id" = register_sample.tenant;
      v_number := 'SMP-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(register_sample.tenant::text || ':lims_sample', 0));
  select coalesce(max(x."sequence"), 0) + 1 into v_seq from "app_private"."lims_samples" x where x."tenant_id" = register_sample.tenant;
  v_number := 'SMP-' || v_seq::text;
  end if;
  begin
    insert into "app_private"."lims_samples" ("tenant_id", "number", "sequence", "title", "kind", "lot", "received_on", "notes", "created_by")
    values (register_sample.tenant, v_number, v_seq, trim(register_sample.input ->> 'title'),
      nullif(trim(register_sample.input ->> 'kind'), ''), nullif(trim(register_sample.input ->> 'lot'), ''),
      coalesce((register_sample.input ->> 'receivedOn')::date, current_date),
      nullif(trim(register_sample.input ->> 'notes'), ''), auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a sample needs a title of 1 to 200 characters, a kind and lot of up to 100 and notes of up to 4000' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_lims_sample_register"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."register_sample"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."register_sample"(uuid, jsonb) to authenticated, service_role;

-- One sample with its results, newest first.
create or replace function "app_private"."get_sample"(sample_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."lims_samples";
begin
  select * into v_row from "app_private"."lims_samples" x where x."id" = get_sample.sample_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('results', coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'sampleId', y."sample_id", 'methodId', y."method_id", 'value', y."value", 'outcome', y."outcome", 'instrumentId', y."instrument_id", 'submissionId', y."submission_id", 'caseId', y."case_id", 'note', y."note", 'testedBy', y."tested_by", 'testedAt', y."tested_at", 'createdAt', y."created_at") order by y."tested_at" desc, y."id")
    from "app_private"."lims_results" y where y."sample_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."get_sample"(uuid) from public, anon;
grant execute on function "app_private"."get_sample"(uuid) to authenticated, service_role;

-- Samples, newest first. filters is { status, kind (each a value or a list of
-- them), sort, direction, facet, count, limit, after, paged, total,
-- totalCap } (ADR 0749).
create or replace function "app_private"."list_samples"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_samples.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_samples.tenant is not null and coalesce(better_supabase.can('tenant', list_samples.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'LIMS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text end) as v
      from "app_private"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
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
      select 1 from "app_private"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('number', 'receivedOn') then
    raise exception 'sort is one of number, receivedOn' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "app_private"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "app_private"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "app_private"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "app_private"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."received_on")::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "app_private"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."received_on" >= (v_after ->> 0)::date
          and (
            (x."received_on" > (v_after ->> 0)::date)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" < (v_after ->> 1)::bigint)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."received_on" asc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."received_on")::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "app_private"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."received_on" <= (v_after ->> 0)::date
          and (
            (x."received_on" < (v_after ->> 0)::date)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" < (v_after ->> 1)::bigint)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."received_on" desc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."list_samples"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_samples"(uuid, jsonb) to authenticated, service_role;

-- Marks testing as done. The sample needs a result and must be in testing.
-- Needs lims.write.
create or replace function "app_private"."complete_sample"(sample_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."lims_samples";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."lims_samples" x where x."id" = complete_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.write'), false))) then
    raise exception 'not allowed to complete samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."status" <> 'in_testing' then
    raise exception 'only a sample in testing can be completed' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "app_private"."lims_samples" x set "status" = 'completed', "completed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."complete_sample"(uuid) from public, anon;
grant execute on function "app_private"."complete_sample"(uuid) to authenticated, service_role;

-- Releases a completed sample. Refused while the latest result of any method is
-- out of specification: record a passing retest first. Needs lims.manage.
-- @bsb-human-only
create or replace function "app_private"."release_sample"(sample_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."lims_samples";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."lims_samples" x where x."id" = release_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to release samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."status" <> 'completed' then
    raise exception 'only a completed sample can be released' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if exists (
    select 1 from (
      select distinct on (y."method_id") y."outcome" as outcome
      from "app_private"."lims_results" y where y."sample_id" = v_row."id"
      order by y."method_id", y."tested_at" desc, y."id" desc
    ) latest where latest.outcome = 'out_of_spec'
  ) then
    raise exception 'a method has an out of specification result; record a passing retest first' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "app_private"."lims_samples" x set "status" = 'released', "released_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."release_sample"(uuid) from public, anon;
grant execute on function "app_private"."release_sample"(uuid) to authenticated, service_role;

-- Rejects a sample that is not released yet, with a reason of up to 500
-- characters. Needs lims.manage.
create or replace function "app_private"."reject_sample"(sample_id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."lims_samples";
  v_reason text := trim(reject_sample.reason);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."lims_samples" x where x."id" = reject_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to reject samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_reason is null or length(v_reason) not between 1 and 500 then
    raise exception 'a rejection needs a reason of 1 to 500 characters' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_row."status" not in ('registered', 'in_testing', 'completed') then
    raise exception 'a released or rejected sample cannot be rejected' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "app_private"."lims_samples" x set "status" = 'rejected', "rejection_reason" = v_reason, "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."reject_sample"(uuid, text) from public, anon;
grant execute on function "app_private"."reject_sample"(uuid, text) to authenticated, service_role;

-- Records a result of a test method on a sample, as input { value, instrumentId,
-- submissionId, testedAt, note }. The result is checked against the method's
-- limits and an out of specification result raises the nonconformity case
-- (options.nonconformityKind) when the cases block is installed. The first
-- result moves the sample into testing. With options.instrumentQualification
-- the instrument must hold that qualification on the test date. Retests add
-- results; the latest per method counts. Needs lims.write.
create or replace function "app_private"."record_lims_result"(sample_id uuid, method_id uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_sample "app_private"."lims_samples";
  v_method "app_private"."lims_methods";
  v_row "app_private"."lims_results";
  v_input jsonb := coalesce(record_lims_result.input, '{}'::jsonb);
  v_value numeric;
  v_instrument uuid;
  v_submission uuid;
  v_tested timestamptz;
  v_outcome text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_sample from "app_private"."lims_samples" x where x."id" = record_lims_result.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_sample."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_sample."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_sample."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_sample."tenant_id", 'lims.write'), false))) then
    raise exception 'not allowed to record results' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_sample."status" not in ('registered', 'in_testing') then
    raise exception 'results can only be recorded while a sample is registered or in testing' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select * into v_method from "app_private"."lims_methods" x
  where x."id" = record_lims_result.method_id and x."tenant_id" = v_sample."tenant_id";
  if not found then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if v_method."archived_at" is not null then
    raise exception 'this method is archived' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  begin
    v_value := (v_input ->> 'value')::numeric;
    v_instrument := (v_input ->> 'instrumentId')::uuid;
    v_submission := (v_input ->> 'submissionId')::uuid;
    v_tested := coalesce((v_input ->> 'testedAt')::timestamptz, now());
  exception when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
    raise exception 'value is a number, instrumentId and submissionId are ids and testedAt is a timestamp' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_value is null or v_value = 'NaN'::numeric then
    raise exception 'a result needs a value' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  
  if v_instrument is not null then
    raise exception 'instrumentId needs the assets block' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_submission is not null then
    raise exception 'submissionId needs the forms block' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_lims_result_record"(uuid, uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::jsonb)', v_hook::oid::regproc)
        using record_lims_result.sample_id, record_lims_result.method_id, record_lims_result.input;
    end if;
  end;
  v_outcome := case
    when (v_method."lower_limit" is not null and v_value < v_method."lower_limit")
      or (v_method."upper_limit" is not null and v_value > v_method."upper_limit") then 'out_of_spec'
    else 'in_spec'
  end;
  begin
    insert into "app_private"."lims_results" ("tenant_id", "sample_id", "method_id", "value", "outcome", "instrument_id", "submission_id", "note", "tested_by", "tested_at")
    values (v_sample."tenant_id", v_sample."id", v_method."id", v_value, v_outcome, v_instrument, v_submission,
      nullif(trim(v_input ->> 'note'), ''), auth.uid(), v_tested)
    returning * into v_row;
  exception when check_violation then
    raise exception 'a note is at most 2000 characters' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_sample."status" = 'registered' then
    update "app_private"."lims_samples" x set "status" = 'in_testing', "updated_at" = now() where x."id" = v_sample."id";
  end if;
  null;
  if v_outcome = 'out_of_spec' then
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_lims_result_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'sampleId', v_row."sample_id", 'methodId', v_row."method_id", 'value', v_row."value", 'outcome', v_row."outcome", 'instrumentId', v_row."instrument_id", 'submissionId', v_row."submission_id", 'caseId', v_row."case_id", 'note', v_row."note", 'testedBy', v_row."tested_by", 'testedAt', v_row."tested_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."record_lims_result"(uuid, uuid, jsonb) from public, anon;
grant execute on function "app_private"."record_lims_result"(uuid, uuid, jsonb) to authenticated, service_role;

-- Whether an instrument (an asset) may be used on a day. Without
-- options.instrumentQualification every instrument may. Returns { instrumentId,
-- required, qualified }.
create or replace function "app_private"."instrument_status"(tenant uuid, asset_id uuid, on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (instrument_status.tenant is not null and coalesce(better_supabase.can('tenant', instrument_status.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read instruments' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return jsonb_build_object('instrumentId', instrument_status.asset_id, 'required', false, 'qualified', true);
end;
$$;
revoke execute on function "app_private"."instrument_status"(uuid, uuid, date) from public, anon;
grant execute on function "app_private"."instrument_status"(uuid, uuid, date) to authenticated, service_role;

-- The instruments (asset ids) that may be used on a day: the holders of
-- options.instrumentQualification, or an empty array without the option. The
-- list that a result form offers, in one call instead of one instrument_status
-- per asset.
create or replace function "app_private"."list_qualified_instruments"(tenant uuid, on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_qualified_instruments.tenant is not null and coalesce(better_supabase.can('tenant', list_qualified_instruments.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read instruments' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return '[]'::jsonb;
end;
$$;
revoke execute on function "app_private"."list_qualified_instruments"(uuid, date) from public, anon;
grant execute on function "app_private"."list_qualified_instruments"(uuid, date) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."lims_methods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."lims_methods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."lims_methods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."lims_methods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."lims_samples" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."lims_samples" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."lims_samples" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."lims_samples" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."lims_results" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."lims_results" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."lims_results" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."lims_results" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "lims_results_tenant_idx" on "app_private"."lims_results" ("tenant_id");

create trigger bsb_updated_at before update on "app_private"."lims_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."lims_samples"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_165_lims.sql
-- better-supabase module: lims
-- @bsb-block-data lims
-- @bsb-hash sha256:7b7e412cabd4be556c915fdce87de40880f85a2850a13ec2253ba8cffc91fa5e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('lims', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_165_lims.sql
-- better-supabase module: lims
-- @bsb-block lims@1 managed
-- @bsb-hash sha256:7c7d2d6d353659efe3a9a35b5499c3cedfd969a7c334d46159e9f5ed267074ab
-- Samples, test methods with specification limits, results through forms, a nonconformity case for every out of specification result and instruments from assets that must hold a valid qualification.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- A laboratory information system: samples, test methods with specification
-- limits, results and the instruments that produced them.

-- What a laboratory measures: a key, a unit and the specification limits a
-- result must stay within. form_id names the form that captures the readings.
create table "better_supabase"."lims_methods" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_lims_methods_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,40}$'),
  "name" text not null constraint bsb_lims_methods_name_check check (length("name") >= 1 and length("name") <= 200),
  "unit" text constraint bsb_lims_methods_unit_check check ("unit" is null or length("unit") <= 40),
  "lower_limit" numeric,
  "upper_limit" numeric,
  "form_id" uuid,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key"),
  constraint bsb_lims_methods_check check ("lower_limit" is null or "upper_limit" is null or "lower_limit" <= "upper_limit")
);
alter table "better_supabase"."lims_methods" enable row level security;
revoke all on "better_supabase"."lims_methods" from public, anon, authenticated;
grant select on "better_supabase"."lims_methods" to authenticated;
grant all on "better_supabase"."lims_methods" to service_role;
create policy bsb_lims_methods_read on "better_supabase"."lims_methods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));

-- A sample received for testing. The number is SMP-1, SMP-2 and so on, or the
-- numbering block's format.
create table "better_supabase"."lims_samples" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "number" text not null,
  "sequence" bigint not null,
  "title" text not null constraint bsb_lims_samples_title_check check (length("title") >= 1 and length("title") <= 200),
  "kind" text constraint bsb_lims_samples_kind_check check ("kind" is null or length("kind") <= 100),
  "lot" text constraint bsb_lims_samples_lot_check check ("lot" is null or length("lot") <= 100),
  "received_on" date not null default current_date,
  "status" text not null default 'registered' constraint bsb_lims_samples_status_check check ("status" in ('registered', 'in_testing', 'completed', 'released', 'rejected')),
  "notes" text constraint bsb_lims_samples_notes_check check ("notes" is null or length("notes") <= 4000),
  "rejection_reason" text constraint bsb_lims_samples_rejection_reason_check check ("rejection_reason" is null or length("rejection_reason") <= 500),
  "completed_at" timestamptz,
  "released_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "sequence")
);
create index "lims_samples_list_idx" on "better_supabase"."lims_samples" ("tenant_id", "sequence" desc, "id");
create index "lims_samples_status_idx" on "better_supabase"."lims_samples" ("tenant_id", "status");
alter table "better_supabase"."lims_samples" enable row level security;
revoke all on "better_supabase"."lims_samples" from public, anon, authenticated;
grant select on "better_supabase"."lims_samples" to authenticated;
grant all on "better_supabase"."lims_samples" to service_role;
create policy bsb_lims_samples_read on "better_supabase"."lims_samples"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));

-- One measurement of a method on a sample. outcome is decided from the
-- method's limits when the result is recorded; a retest adds a row and the
-- latest per method counts. instrument_id is an asset, submission_id the form
-- submission with the readings, case_id the nonconformity an out of
-- specification result raised.
create table "better_supabase"."lims_results" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "sample_id" uuid not null,
  "method_id" uuid not null,
  "value" numeric not null,
  "outcome" text not null constraint bsb_lims_results_outcome_check check ("outcome" in ('in_spec', 'out_of_spec')),
  "instrument_id" uuid,
  "submission_id" uuid,
  "case_id" uuid,
  "note" text constraint bsb_lims_results_note_check check ("note" is null or length("note") <= 2000),
  "tested_by" uuid,
  "tested_at" timestamptz not null default now(),
  "created_at" timestamptz not null default now()
);
create index "lims_results_sample_idx" on "better_supabase"."lims_results" ("sample_id", "method_id", "tested_at" desc);
alter table "better_supabase"."lims_results" enable row level security;
revoke all on "better_supabase"."lims_results" from public, anon, authenticated;
grant select on "better_supabase"."lims_results" to authenticated;
grant all on "better_supabase"."lims_results" to service_role;
create policy bsb_lims_results_read on "better_supabase"."lims_results"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));


-- Creates or updates a test method: what is measured, its unit and its specification limits.
-- input is { key, name, unit, lowerLimit, upperLimit, formId }; key is
-- lowercase letters, digits and underscores and cannot change once saved.
-- A result below lowerLimit or above upperLimit is out of specification. formId
-- names the form that captures the raw readings. Pass method_id to update.
-- Needs lims.manage.
create or replace function "better_supabase"."upsert_lims_method"(tenant uuid, input jsonb, method_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_methods";
  v_input jsonb := coalesce(upsert_lims_method.input, '{}'::jsonb);
  v_created boolean := upsert_lims_method.method_id is null;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_lims_method.tenant is not null and coalesce(better_supabase.can('tenant', upsert_lims_method.tenant, 'lims.manage'), false))) then
    raise exception 'not allowed to save test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_input ->> 'formId' is not null then
    raise exception 'formId needs the forms block' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  begin
    if upsert_lims_method.method_id is null then
      insert into "better_supabase"."lims_methods" ("tenant_id", "key", "name", "unit", "lower_limit", "upper_limit", "form_id")
      values (upsert_lims_method.tenant, v_input ->> 'key', trim(v_input ->> 'name'), nullif(trim(v_input ->> 'unit'), ''),
        (v_input ->> 'lowerLimit')::numeric, (v_input ->> 'upperLimit')::numeric, (v_input ->> 'formId')::uuid)
      returning * into v_row;
    else
      update "better_supabase"."lims_methods" x set "name" = trim(v_input ->> 'name'), "unit" = nullif(trim(v_input ->> 'unit'), ''),
        "lower_limit" = (v_input ->> 'lowerLimit')::numeric, "upper_limit" = (v_input ->> 'upperLimit')::numeric,
        "form_id" = (v_input ->> 'formId')::uuid, "updated_at" = now()
      where x."id" = upsert_lims_method.method_id and x."tenant_id" = upsert_lims_method.tenant
      returning * into v_row;
      if not found then
        raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
      end if;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a method needs a key of lowercase letters, digits and underscores, a name of 1 to 200 characters and a lowerLimit not above the upperLimit' using errcode = '22023', hint = 'LIMS_INVALID';
  when unique_violation then
    raise exception 'this organization already has a method with that key' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_created then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_lims_method"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_lims_method"(uuid, jsonb, uuid) to authenticated, service_role;

-- Archives a method so no new result can use it. Its results stay. Needs
-- lims.manage.
create or replace function "better_supabase"."archive_lims_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_methods";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_methods" x where x."id" = archive_lims_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to archive test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  update "better_supabase"."lims_methods" x set "archived_at" = coalesce(x."archived_at", now()), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_lims_method"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_lims_method"(uuid) to authenticated, service_role;

-- Restores an archived method: results can name it again.
create or replace function "better_supabase"."restore_lims_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_methods";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_methods" x where x."id" = restore_lims_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to restore test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    update "better_supabase"."lims_methods" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_lims_method"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_lims_method"(uuid) to authenticated, service_role;

-- The organization's test methods by key; archived ones only with
-- include_archived.
create or replace function "better_supabase"."list_lims_methods"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_lims_methods.tenant is not null and coalesce(better_supabase.can('tenant', list_lims_methods.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key")
    from "better_supabase"."lims_methods" x
    where x."tenant_id" = list_lims_methods.tenant
      and (coalesce(list_lims_methods.include_archived, false) or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_lims_methods"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_lims_methods"(uuid, boolean) to authenticated, service_role;

-- The organization's test methods as a keyset page, by key unless sort says
-- otherwise (ADR 1077). filters may hold unit (a value or a list),
-- includeArchived, search, sort (key, name, createdAt), direction, facet,
-- count, limit and after.
create or replace function "better_supabase"."page_lims_methods"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_lims_methods.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_lims_methods.tenant is not null and coalesce(better_supabase.can('tenant', page_lims_methods.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('unit') then
      raise exception 'facet is one of unit' using errcode = '22023', hint = 'LIMS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'unit' then (coalesce(x."unit", ''))::text end) as v
      from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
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
      select 1 from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'name', 'createdAt') then
    raise exception 'sort is one of key, name, createdAt' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."key") <= (v_after ->> 0)::text
          and (
            (lower(x."key") < (v_after ->> 0)::text)
            or (lower(x."key") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."key") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."key") <= (v_after ->> 0)::text
          and (
            (lower(x."key") < (v_after ->> 0)::text)
            or (lower(x."key") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."key") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_lims_methods"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_lims_methods"(uuid, jsonb) to authenticated, service_role;

-- One test method the caller may read, or null.
create or replace function "better_supabase"."get_lims_method"(method_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_row jsonb;
begin
  select x."tenant_id", jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at")
    into v_tenant, v_row
    from "better_supabase"."lims_methods" x
    where x."id" = get_lims_method.method_id;
  if v_row is null then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'lims.read'), false))) then
    return null;
  end if;
  return v_row;
end;
$$;
revoke execute on function "better_supabase"."get_lims_method"(uuid) from public, anon;
grant execute on function "better_supabase"."get_lims_method"(uuid) to authenticated, service_role;

-- Registers a sample as received and numbers it (SMP-1, or the numbering
-- block's format for lims_sample). input is { title, kind, lot, receivedOn,
-- notes }. Needs lims.write.
create or replace function "better_supabase"."register_sample"(tenant uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
  v_seq bigint;
  v_number text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (register_sample.tenant is not null and coalesce(better_supabase.can('tenant', register_sample.tenant, 'lims.write'), false))) then
    raise exception 'not allowed to register samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if jsonb_typeof(register_sample.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_lims_sample_register"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using register_sample.tenant, register_sample.input;
    end if;
  end;
  if (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'lims_sample' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end) is not null then
    v_number := (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'lims_sample' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end);
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_number from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from "better_supabase"."lims_samples" x where x."tenant_id" = register_sample.tenant and x."sequence" = v_seq) then
      perform set_config('better_supabase.number_reassigned', v_number, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(register_sample.tenant::text || ':lims_sample', 0));
      select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."lims_samples" x where x."tenant_id" = register_sample.tenant;
      v_number := 'SMP-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(register_sample.tenant::text || ':lims_sample', 0));
  select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."lims_samples" x where x."tenant_id" = register_sample.tenant;
  v_number := 'SMP-' || v_seq::text;
  end if;
  begin
    insert into "better_supabase"."lims_samples" ("tenant_id", "number", "sequence", "title", "kind", "lot", "received_on", "notes", "created_by")
    values (register_sample.tenant, v_number, v_seq, trim(register_sample.input ->> 'title'),
      nullif(trim(register_sample.input ->> 'kind'), ''), nullif(trim(register_sample.input ->> 'lot'), ''),
      coalesce((register_sample.input ->> 'receivedOn')::date, current_date),
      nullif(trim(register_sample.input ->> 'notes'), ''), auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a sample needs a title of 1 to 200 characters, a kind and lot of up to 100 and notes of up to 4000' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_lims_sample_register"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."register_sample"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."register_sample"(uuid, jsonb) to authenticated, service_role;

-- One sample with its results, newest first.
create or replace function "better_supabase"."get_sample"(sample_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
begin
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = get_sample.sample_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('results', coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'sampleId', y."sample_id", 'methodId', y."method_id", 'value', y."value", 'outcome', y."outcome", 'instrumentId', y."instrument_id", 'submissionId', y."submission_id", 'caseId', y."case_id", 'note', y."note", 'testedBy', y."tested_by", 'testedAt', y."tested_at", 'createdAt', y."created_at") order by y."tested_at" desc, y."id")
    from "better_supabase"."lims_results" y where y."sample_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_sample"(uuid) from public, anon;
grant execute on function "better_supabase"."get_sample"(uuid) to authenticated, service_role;

-- Samples, newest first. filters is { status, kind (each a value or a list of
-- them), sort, direction, facet, count, limit, after, paged, total,
-- totalCap } (ADR 0749).
create or replace function "better_supabase"."list_samples"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_samples.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_samples.tenant is not null and coalesce(better_supabase.can('tenant', list_samples.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'LIMS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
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
      select 1 from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('number', 'receivedOn') then
    raise exception 'sort is one of number, receivedOn' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."received_on")::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."received_on" >= (v_after ->> 0)::date
          and (
            (x."received_on" > (v_after ->> 0)::date)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" < (v_after ->> 1)::bigint)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."received_on" asc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."received_on")::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."received_on" <= (v_after ->> 0)::date
          and (
            (x."received_on" < (v_after ->> 0)::date)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" < (v_after ->> 1)::bigint)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."received_on" desc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_samples"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_samples"(uuid, jsonb) to authenticated, service_role;

-- Marks testing as done. The sample needs a result and must be in testing.
-- Needs lims.write.
create or replace function "better_supabase"."complete_sample"(sample_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = complete_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.write'), false))) then
    raise exception 'not allowed to complete samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."status" <> 'in_testing' then
    raise exception 'only a sample in testing can be completed' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "better_supabase"."lims_samples" x set "status" = 'completed', "completed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."complete_sample"(uuid) from public, anon;
grant execute on function "better_supabase"."complete_sample"(uuid) to authenticated, service_role;

-- Releases a completed sample. Refused while the latest result of any method is
-- out of specification: record a passing retest first. Needs lims.manage.
-- @bsb-human-only
create or replace function "better_supabase"."release_sample"(sample_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = release_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to release samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."status" <> 'completed' then
    raise exception 'only a completed sample can be released' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if exists (
    select 1 from (
      select distinct on (y."method_id") y."outcome" as outcome
      from "better_supabase"."lims_results" y where y."sample_id" = v_row."id"
      order by y."method_id", y."tested_at" desc, y."id" desc
    ) latest where latest.outcome = 'out_of_spec'
  ) then
    raise exception 'a method has an out of specification result; record a passing retest first' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "better_supabase"."lims_samples" x set "status" = 'released', "released_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."release_sample"(uuid) from public, anon;
grant execute on function "better_supabase"."release_sample"(uuid) to authenticated, service_role;

-- Rejects a sample that is not released yet, with a reason of up to 500
-- characters. Needs lims.manage.
create or replace function "better_supabase"."reject_sample"(sample_id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
  v_reason text := trim(reject_sample.reason);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = reject_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to reject samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_reason is null or length(v_reason) not between 1 and 500 then
    raise exception 'a rejection needs a reason of 1 to 500 characters' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_row."status" not in ('registered', 'in_testing', 'completed') then
    raise exception 'a released or rejected sample cannot be rejected' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "better_supabase"."lims_samples" x set "status" = 'rejected', "rejection_reason" = v_reason, "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."reject_sample"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reject_sample"(uuid, text) to authenticated, service_role;

-- Records a result of a test method on a sample, as input { value, instrumentId,
-- submissionId, testedAt, note }. The result is checked against the method's
-- limits and an out of specification result raises the nonconformity case
-- (options.nonconformityKind) when the cases block is installed. The first
-- result moves the sample into testing. With options.instrumentQualification
-- the instrument must hold that qualification on the test date. Retests add
-- results; the latest per method counts. Needs lims.write.
create or replace function "better_supabase"."record_lims_result"(sample_id uuid, method_id uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_sample "better_supabase"."lims_samples";
  v_method "better_supabase"."lims_methods";
  v_row "better_supabase"."lims_results";
  v_input jsonb := coalesce(record_lims_result.input, '{}'::jsonb);
  v_value numeric;
  v_instrument uuid;
  v_submission uuid;
  v_tested timestamptz;
  v_outcome text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_sample from "better_supabase"."lims_samples" x where x."id" = record_lims_result.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_sample."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_sample."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_sample."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_sample."tenant_id", 'lims.write'), false))) then
    raise exception 'not allowed to record results' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_sample."status" not in ('registered', 'in_testing') then
    raise exception 'results can only be recorded while a sample is registered or in testing' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select * into v_method from "better_supabase"."lims_methods" x
  where x."id" = record_lims_result.method_id and x."tenant_id" = v_sample."tenant_id";
  if not found then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if v_method."archived_at" is not null then
    raise exception 'this method is archived' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  begin
    v_value := (v_input ->> 'value')::numeric;
    v_instrument := (v_input ->> 'instrumentId')::uuid;
    v_submission := (v_input ->> 'submissionId')::uuid;
    v_tested := coalesce((v_input ->> 'testedAt')::timestamptz, now());
  exception when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
    raise exception 'value is a number, instrumentId and submissionId are ids and testedAt is a timestamp' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_value is null or v_value = 'NaN'::numeric then
    raise exception 'a result needs a value' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  
  if v_instrument is not null then
    raise exception 'instrumentId needs the assets block' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_submission is not null then
    raise exception 'submissionId needs the forms block' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_lims_result_record"(uuid, uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::jsonb)', v_hook::oid::regproc)
        using record_lims_result.sample_id, record_lims_result.method_id, record_lims_result.input;
    end if;
  end;
  v_outcome := case
    when (v_method."lower_limit" is not null and v_value < v_method."lower_limit")
      or (v_method."upper_limit" is not null and v_value > v_method."upper_limit") then 'out_of_spec'
    else 'in_spec'
  end;
  begin
    insert into "better_supabase"."lims_results" ("tenant_id", "sample_id", "method_id", "value", "outcome", "instrument_id", "submission_id", "note", "tested_by", "tested_at")
    values (v_sample."tenant_id", v_sample."id", v_method."id", v_value, v_outcome, v_instrument, v_submission,
      nullif(trim(v_input ->> 'note'), ''), auth.uid(), v_tested)
    returning * into v_row;
  exception when check_violation then
    raise exception 'a note is at most 2000 characters' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_sample."status" = 'registered' then
    update "better_supabase"."lims_samples" x set "status" = 'in_testing', "updated_at" = now() where x."id" = v_sample."id";
  end if;
  null;
  if v_outcome = 'out_of_spec' then
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_lims_result_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'sampleId', v_row."sample_id", 'methodId', v_row."method_id", 'value', v_row."value", 'outcome', v_row."outcome", 'instrumentId', v_row."instrument_id", 'submissionId', v_row."submission_id", 'caseId', v_row."case_id", 'note', v_row."note", 'testedBy', v_row."tested_by", 'testedAt', v_row."tested_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."record_lims_result"(uuid, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."record_lims_result"(uuid, uuid, jsonb) to authenticated, service_role;

-- Whether an instrument (an asset) may be used on a day. Without
-- options.instrumentQualification every instrument may. Returns { instrumentId,
-- required, qualified }.
create or replace function "better_supabase"."instrument_status"(tenant uuid, asset_id uuid, on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (instrument_status.tenant is not null and coalesce(better_supabase.can('tenant', instrument_status.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read instruments' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return jsonb_build_object('instrumentId', instrument_status.asset_id, 'required', false, 'qualified', true);
end;
$$;
revoke execute on function "better_supabase"."instrument_status"(uuid, uuid, date) from public, anon;
grant execute on function "better_supabase"."instrument_status"(uuid, uuid, date) to authenticated, service_role;

-- The instruments (asset ids) that may be used on a day: the holders of
-- options.instrumentQualification, or an empty array without the option. The
-- list that a result form offers, in one call instead of one instrument_status
-- per asset.
create or replace function "better_supabase"."list_qualified_instruments"(tenant uuid, on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_qualified_instruments.tenant is not null and coalesce(better_supabase.can('tenant', list_qualified_instruments.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read instruments' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return '[]'::jsonb;
end;
$$;
revoke execute on function "better_supabase"."list_qualified_instruments"(uuid, date) from public, anon;
grant execute on function "better_supabase"."list_qualified_instruments"(uuid, date) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."lims_methods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lims_methods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lims_methods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lims_methods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."lims_samples" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lims_samples" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lims_samples" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lims_samples" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."lims_results" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lims_results" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lims_results" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lims_results" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "lims_results_tenant_idx" on "better_supabase"."lims_results" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."lims_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."lims_samples"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.lims.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."upsert_lims_method"(tenant uuid, input jsonb, method_id uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_lims_method"($1, $2, $3) $$;
revoke execute on function "api"."upsert_lims_method"(uuid, jsonb, uuid) from public, anon;
grant execute on function "api"."upsert_lims_method"(uuid, jsonb, uuid) to authenticated, service_role;

create or replace function "api"."archive_lims_method"(method_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."archive_lims_method"($1) $$;
revoke execute on function "api"."archive_lims_method"(uuid) from public, anon;
grant execute on function "api"."archive_lims_method"(uuid) to authenticated, service_role;

create or replace function "api"."restore_lims_method"(method_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."restore_lims_method"($1) $$;
revoke execute on function "api"."restore_lims_method"(uuid) from public, anon;
grant execute on function "api"."restore_lims_method"(uuid) to authenticated, service_role;

create or replace function "api"."list_lims_methods"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_lims_methods"($1, $2) $$;
revoke execute on function "api"."list_lims_methods"(uuid, boolean) from public, anon;
grant execute on function "api"."list_lims_methods"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."page_lims_methods"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_lims_methods"($1, $2) $$;
revoke execute on function "api"."page_lims_methods"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_lims_methods"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_lims_method"(method_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_lims_method"($1) $$;
revoke execute on function "api"."get_lims_method"(uuid) from public, anon;
grant execute on function "api"."get_lims_method"(uuid) to authenticated, service_role;

create or replace function "api"."register_sample"(tenant uuid, input jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."register_sample"($1, $2) $$;
revoke execute on function "api"."register_sample"(uuid, jsonb) from public, anon;
grant execute on function "api"."register_sample"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_sample"(sample_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_sample"($1) $$;
revoke execute on function "api"."get_sample"(uuid) from public, anon;
grant execute on function "api"."get_sample"(uuid) to authenticated, service_role;

create or replace function "api"."list_samples"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_samples"($1, $2) $$;
revoke execute on function "api"."list_samples"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_samples"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."complete_sample"(sample_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."complete_sample"($1) $$;
revoke execute on function "api"."complete_sample"(uuid) from public, anon;
grant execute on function "api"."complete_sample"(uuid) to authenticated, service_role;

create or replace function "api"."release_sample"(sample_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."release_sample"($1) $$;
revoke execute on function "api"."release_sample"(uuid) from public, anon;
grant execute on function "api"."release_sample"(uuid) to authenticated, service_role;

create or replace function "api"."reject_sample"(sample_id uuid, reason text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."reject_sample"($1, $2) $$;
revoke execute on function "api"."reject_sample"(uuid, text) from public, anon;
grant execute on function "api"."reject_sample"(uuid, text) to authenticated, service_role;

create or replace function "api"."record_lims_result"(sample_id uuid, method_id uuid, input jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_lims_result"($1, $2, $3) $$;
revoke execute on function "api"."record_lims_result"(uuid, uuid, jsonb) from public, anon;
grant execute on function "api"."record_lims_result"(uuid, uuid, jsonb) to authenticated, service_role;

create or replace function "api"."instrument_status"(tenant uuid, asset_id uuid, on_date date default current_date)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."instrument_status"($1, $2, $3) $$;
revoke execute on function "api"."instrument_status"(uuid, uuid, date) from public, anon;
grant execute on function "api"."instrument_status"(uuid, uuid, date) to authenticated, service_role;

create or replace function "api"."list_qualified_instruments"(tenant uuid, on_date date default current_date)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_qualified_instruments"($1, $2) $$;
revoke execute on function "api"."list_qualified_instruments"(uuid, date) from public, anon;
grant execute on function "api"."list_qualified_instruments"(uuid, date) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_165_lims.sql
-- better-supabase module: lims
-- @bsb-block-data lims
-- @bsb-hash sha256:7b7e412cabd4be556c915fdce87de40880f85a2850a13ec2253ba8cffc91fa5e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('lims', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_165_lims.sql
-- better-supabase module: lims
-- @bsb-block lims@1 managed
-- @bsb-hash sha256:2d1466796bc50fa644ff9658cc437907200bbab2516978fade38aff784bc62e1
-- Samples, test methods with specification limits, results through forms, a nonconformity case for every out of specification result and instruments from assets that must hold a valid qualification.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- A laboratory information system: samples, test methods with specification
-- limits, results and the instruments that produced them.

-- What a laboratory measures: a key, a unit and the specification limits a
-- result must stay within. form_id names the form that captures the readings.
-- better_supabase.lims_methods is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."lims_methods" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."lims_methods" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."lims_methods" add column if not exists "key" text constraint bsb_lims_methods_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,40}$');
alter table "better_supabase"."lims_methods" add column if not exists "name" text constraint bsb_lims_methods_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."lims_methods" add column if not exists "unit" text constraint bsb_lims_methods_unit_check check ("unit" is null or length("unit") <= 40);
alter table "better_supabase"."lims_methods" add column if not exists "lower_limit" numeric;
alter table "better_supabase"."lims_methods" add column if not exists "upper_limit" numeric;
alter table "better_supabase"."lims_methods" add column if not exists "form_id" uuid;
alter table "better_supabase"."lims_methods" add column if not exists "archived_at" timestamptz;
alter table "better_supabase"."lims_methods" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."lims_methods" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "lims_methods_id_idx" on "better_supabase"."lims_methods" ("id");
create unique index if not exists "bsb_lims_methods_tenant_key_key" on "better_supabase"."lims_methods" ("tenant_id", "key");
alter table "better_supabase"."lims_methods" enable row level security;
grant select on "better_supabase"."lims_methods" to authenticated;
grant all on "better_supabase"."lims_methods" to service_role;
create policy bsb_lims_methods_read on "better_supabase"."lims_methods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));

-- A sample received for testing. The number is SMP-1, SMP-2 and so on, or the
-- numbering block's format.
-- better_supabase.lims_samples is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."lims_samples" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."lims_samples" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."lims_samples" add column if not exists "number" text;
alter table "better_supabase"."lims_samples" add column if not exists "sequence" bigint;
alter table "better_supabase"."lims_samples" add column if not exists "title" text constraint bsb_lims_samples_title_check check (length("title") >= 1 and length("title") <= 200);
alter table "better_supabase"."lims_samples" add column if not exists "kind" text constraint bsb_lims_samples_kind_check check ("kind" is null or length("kind") <= 100);
alter table "better_supabase"."lims_samples" add column if not exists "lot" text constraint bsb_lims_samples_lot_check check ("lot" is null or length("lot") <= 100);
alter table "better_supabase"."lims_samples" add column if not exists "received_on" date not null default current_date;
alter table "better_supabase"."lims_samples" add column if not exists "status" text not null default 'registered' constraint bsb_lims_samples_status_check check ("status" in ('registered', 'in_testing', 'completed', 'released', 'rejected'));
alter table "better_supabase"."lims_samples" add column if not exists "notes" text constraint bsb_lims_samples_notes_check check ("notes" is null or length("notes") <= 4000);
alter table "better_supabase"."lims_samples" add column if not exists "rejection_reason" text constraint bsb_lims_samples_rejection_reason_check check ("rejection_reason" is null or length("rejection_reason") <= 500);
alter table "better_supabase"."lims_samples" add column if not exists "completed_at" timestamptz;
alter table "better_supabase"."lims_samples" add column if not exists "released_at" timestamptz;
alter table "better_supabase"."lims_samples" add column if not exists "created_by" uuid;
alter table "better_supabase"."lims_samples" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."lims_samples" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "lims_samples_id_idx" on "better_supabase"."lims_samples" ("id");
create unique index if not exists "bsb_lims_samples_tenant_id_key" on "better_supabase"."lims_samples" ("tenant_id", "id");
create index if not exists "lims_samples_list_idx" on "better_supabase"."lims_samples" ("tenant_id", "sequence" desc, "id");
create index if not exists "lims_samples_status_idx" on "better_supabase"."lims_samples" ("tenant_id", "status");
alter table "better_supabase"."lims_samples" enable row level security;
grant select on "better_supabase"."lims_samples" to authenticated;
grant all on "better_supabase"."lims_samples" to service_role;
create policy bsb_lims_samples_read on "better_supabase"."lims_samples"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));

-- One measurement of a method on a sample. outcome is decided from the
-- method's limits when the result is recorded; a retest adds a row and the
-- latest per method counts. instrument_id is an asset, submission_id the form
-- submission with the readings, case_id the nonconformity an out of
-- specification result raised.
-- better_supabase.lims_results is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."lims_results" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."lims_results" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."lims_results" add column if not exists "sample_id" uuid;
alter table "better_supabase"."lims_results" add column if not exists "method_id" uuid;
alter table "better_supabase"."lims_results" add column if not exists "value" numeric;
alter table "better_supabase"."lims_results" add column if not exists "outcome" text constraint bsb_lims_results_outcome_check check ("outcome" in ('in_spec', 'out_of_spec'));
alter table "better_supabase"."lims_results" add column if not exists "instrument_id" uuid;
alter table "better_supabase"."lims_results" add column if not exists "submission_id" uuid;
alter table "better_supabase"."lims_results" add column if not exists "case_id" uuid;
alter table "better_supabase"."lims_results" add column if not exists "note" text constraint bsb_lims_results_note_check check ("note" is null or length("note") <= 2000);
alter table "better_supabase"."lims_results" add column if not exists "tested_by" uuid;
alter table "better_supabase"."lims_results" add column if not exists "tested_at" timestamptz not null default now();
alter table "better_supabase"."lims_results" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "lims_results_id_idx" on "better_supabase"."lims_results" ("id");
create unique index if not exists "bsb_lims_results_tenant_id_key" on "better_supabase"."lims_results" ("tenant_id", "id");
create index if not exists "lims_results_sample_idx" on "better_supabase"."lims_results" ("sample_id", "method_id", "tested_at" desc);
alter table "better_supabase"."lims_results" enable row level security;
grant select on "better_supabase"."lims_results" to authenticated;
grant all on "better_supabase"."lims_results" to service_role;
create policy bsb_lims_results_read on "better_supabase"."lims_results"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));


-- Creates or updates a test method: what is measured, its unit and its specification limits.
-- input is { key, name, unit, lowerLimit, upperLimit, formId }; key is
-- lowercase letters, digits and underscores and cannot change once saved.
-- A result below lowerLimit or above upperLimit is out of specification. formId
-- names the form that captures the raw readings. Pass method_id to update.
-- Needs lims.manage.
create or replace function "better_supabase"."upsert_lims_method"(tenant uuid, input jsonb, method_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_methods";
  v_input jsonb := coalesce(upsert_lims_method.input, '{}'::jsonb);
  v_created boolean := upsert_lims_method.method_id is null;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_lims_method.tenant is not null and coalesce(better_supabase.can('tenant', upsert_lims_method.tenant, 'lims.manage'), false))) then
    raise exception 'not allowed to save test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_input ->> 'formId' is not null then
    raise exception 'formId needs the forms block' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  begin
    if upsert_lims_method.method_id is null then
      insert into "better_supabase"."lims_methods" ("tenant_id", "key", "name", "unit", "lower_limit", "upper_limit", "form_id")
      values (upsert_lims_method.tenant, v_input ->> 'key', trim(v_input ->> 'name'), nullif(trim(v_input ->> 'unit'), ''),
        (v_input ->> 'lowerLimit')::numeric, (v_input ->> 'upperLimit')::numeric, (v_input ->> 'formId')::uuid)
      returning * into v_row;
    else
      update "better_supabase"."lims_methods" x set "name" = trim(v_input ->> 'name'), "unit" = nullif(trim(v_input ->> 'unit'), ''),
        "lower_limit" = (v_input ->> 'lowerLimit')::numeric, "upper_limit" = (v_input ->> 'upperLimit')::numeric,
        "form_id" = (v_input ->> 'formId')::uuid, "updated_at" = now()
      where x."id" = upsert_lims_method.method_id and x."tenant_id" = upsert_lims_method.tenant
      returning * into v_row;
      if not found then
        raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
      end if;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a method needs a key of lowercase letters, digits and underscores, a name of 1 to 200 characters and a lowerLimit not above the upperLimit' using errcode = '22023', hint = 'LIMS_INVALID';
  when unique_violation then
    raise exception 'this organization already has a method with that key' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_created then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_lims_method"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_lims_method"(uuid, jsonb, uuid) to authenticated, service_role;

-- Archives a method so no new result can use it. Its results stay. Needs
-- lims.manage.
create or replace function "better_supabase"."archive_lims_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_methods";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_methods" x where x."id" = archive_lims_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to archive test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  update "better_supabase"."lims_methods" x set "archived_at" = coalesce(x."archived_at", now()), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_lims_method"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_lims_method"(uuid) to authenticated, service_role;

-- Restores an archived method: results can name it again.
create or replace function "better_supabase"."restore_lims_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_methods";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_methods" x where x."id" = restore_lims_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to restore test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    update "better_supabase"."lims_methods" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_lims_method"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_lims_method"(uuid) to authenticated, service_role;

-- The organization's test methods by key; archived ones only with
-- include_archived.
create or replace function "better_supabase"."list_lims_methods"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_lims_methods.tenant is not null and coalesce(better_supabase.can('tenant', list_lims_methods.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key")
    from "better_supabase"."lims_methods" x
    where x."tenant_id" = list_lims_methods.tenant
      and (coalesce(list_lims_methods.include_archived, false) or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_lims_methods"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_lims_methods"(uuid, boolean) to authenticated, service_role;

-- The organization's test methods as a keyset page, by key unless sort says
-- otherwise (ADR 1077). filters may hold unit (a value or a list),
-- includeArchived, search, sort (key, name, createdAt), direction, facet,
-- count, limit and after.
create or replace function "better_supabase"."page_lims_methods"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_lims_methods.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_lims_methods.tenant is not null and coalesce(better_supabase.can('tenant', page_lims_methods.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('unit') then
      raise exception 'facet is one of unit' using errcode = '22023', hint = 'LIMS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'unit' then (coalesce(x."unit", ''))::text end) as v
      from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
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
      select 1 from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'name', 'createdAt') then
    raise exception 'sort is one of key, name, createdAt' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."key") <= (v_after ->> 0)::text
          and (
            (lower(x."key") < (v_after ->> 0)::text)
            or (lower(x."key") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."key") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."key") <= (v_after ->> 0)::text
          and (
            (lower(x."key") < (v_after ->> 0)::text)
            or (lower(x."key") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."key") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lims_methods" x
      where x."tenant_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_lims_methods"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_lims_methods"(uuid, jsonb) to authenticated, service_role;

-- One test method the caller may read, or null.
create or replace function "better_supabase"."get_lims_method"(method_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_row jsonb;
begin
  select x."tenant_id", jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at")
    into v_tenant, v_row
    from "better_supabase"."lims_methods" x
    where x."id" = get_lims_method.method_id;
  if v_row is null then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'lims.read'), false))) then
    return null;
  end if;
  return v_row;
end;
$$;
revoke execute on function "better_supabase"."get_lims_method"(uuid) from public, anon;
grant execute on function "better_supabase"."get_lims_method"(uuid) to authenticated, service_role;

-- Registers a sample as received and numbers it (SMP-1, or the numbering
-- block's format for lims_sample). input is { title, kind, lot, receivedOn,
-- notes }. Needs lims.write.
create or replace function "better_supabase"."register_sample"(tenant uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
  v_seq bigint;
  v_number text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (register_sample.tenant is not null and coalesce(better_supabase.can('tenant', register_sample.tenant, 'lims.write'), false))) then
    raise exception 'not allowed to register samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if jsonb_typeof(register_sample.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_lims_sample_register"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using register_sample.tenant, register_sample.input;
    end if;
  end;
  if (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'lims_sample' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end) is not null then
    v_number := (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'lims_sample' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end);
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_number from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from "better_supabase"."lims_samples" x where x."tenant_id" = register_sample.tenant and x."sequence" = v_seq) then
      perform set_config('better_supabase.number_reassigned', v_number, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(register_sample.tenant::text || ':lims_sample', 0));
      select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."lims_samples" x where x."tenant_id" = register_sample.tenant;
      v_number := 'SMP-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(register_sample.tenant::text || ':lims_sample', 0));
  select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."lims_samples" x where x."tenant_id" = register_sample.tenant;
  v_number := 'SMP-' || v_seq::text;
  end if;
  begin
    insert into "better_supabase"."lims_samples" ("tenant_id", "number", "sequence", "title", "kind", "lot", "received_on", "notes", "created_by")
    values (register_sample.tenant, v_number, v_seq, trim(register_sample.input ->> 'title'),
      nullif(trim(register_sample.input ->> 'kind'), ''), nullif(trim(register_sample.input ->> 'lot'), ''),
      coalesce((register_sample.input ->> 'receivedOn')::date, current_date),
      nullif(trim(register_sample.input ->> 'notes'), ''), auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a sample needs a title of 1 to 200 characters, a kind and lot of up to 100 and notes of up to 4000' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_lims_sample_register"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."register_sample"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."register_sample"(uuid, jsonb) to authenticated, service_role;

-- One sample with its results, newest first.
create or replace function "better_supabase"."get_sample"(sample_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
begin
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = get_sample.sample_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('results', coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'sampleId', y."sample_id", 'methodId', y."method_id", 'value', y."value", 'outcome', y."outcome", 'instrumentId', y."instrument_id", 'submissionId', y."submission_id", 'caseId', y."case_id", 'note', y."note", 'testedBy', y."tested_by", 'testedAt', y."tested_at", 'createdAt', y."created_at") order by y."tested_at" desc, y."id")
    from "better_supabase"."lims_results" y where y."sample_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_sample"(uuid) from public, anon;
grant execute on function "better_supabase"."get_sample"(uuid) to authenticated, service_role;

-- Samples, newest first. filters is { status, kind (each a value or a list of
-- them), sort, direction, facet, count, limit, after, paged, total,
-- totalCap } (ADR 0749).
create or replace function "better_supabase"."list_samples"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_samples.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_samples.tenant is not null and coalesce(better_supabase.can('tenant', list_samples.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'LIMS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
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
      select 1 from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('number', 'receivedOn') then
    raise exception 'sort is one of number, receivedOn' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."received_on")::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."received_on" >= (v_after ->> 0)::date
          and (
            (x."received_on" > (v_after ->> 0)::date)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" < (v_after ->> 1)::bigint)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."received_on" asc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."received_on")::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."received_on" <= (v_after ->> 0)::date
          and (
            (x."received_on" < (v_after ->> 0)::date)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" < (v_after ->> 1)::bigint)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."received_on" desc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lims_samples" x
      where x."tenant_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_samples"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_samples"(uuid, jsonb) to authenticated, service_role;

-- Marks testing as done. The sample needs a result and must be in testing.
-- Needs lims.write.
create or replace function "better_supabase"."complete_sample"(sample_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = complete_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.write'), false))) then
    raise exception 'not allowed to complete samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."status" <> 'in_testing' then
    raise exception 'only a sample in testing can be completed' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "better_supabase"."lims_samples" x set "status" = 'completed', "completed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."complete_sample"(uuid) from public, anon;
grant execute on function "better_supabase"."complete_sample"(uuid) to authenticated, service_role;

-- Releases a completed sample. Refused while the latest result of any method is
-- out of specification: record a passing retest first. Needs lims.manage.
-- @bsb-human-only
create or replace function "better_supabase"."release_sample"(sample_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = release_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to release samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."status" <> 'completed' then
    raise exception 'only a completed sample can be released' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if exists (
    select 1 from (
      select distinct on (y."method_id") y."outcome" as outcome
      from "better_supabase"."lims_results" y where y."sample_id" = v_row."id"
      order by y."method_id", y."tested_at" desc, y."id" desc
    ) latest where latest.outcome = 'out_of_spec'
  ) then
    raise exception 'a method has an out of specification result; record a passing retest first' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "better_supabase"."lims_samples" x set "status" = 'released', "released_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."release_sample"(uuid) from public, anon;
grant execute on function "better_supabase"."release_sample"(uuid) to authenticated, service_role;

-- Rejects a sample that is not released yet, with a reason of up to 500
-- characters. Needs lims.manage.
create or replace function "better_supabase"."reject_sample"(sample_id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
  v_reason text := trim(reject_sample.reason);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = reject_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'lims.manage'), false))) then
    raise exception 'not allowed to reject samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_reason is null or length(v_reason) not between 1 and 500 then
    raise exception 'a rejection needs a reason of 1 to 500 characters' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_row."status" not in ('registered', 'in_testing', 'completed') then
    raise exception 'a released or rejected sample cannot be rejected' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "better_supabase"."lims_samples" x set "status" = 'rejected', "rejection_reason" = v_reason, "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."reject_sample"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reject_sample"(uuid, text) to authenticated, service_role;

-- Records a result of a test method on a sample, as input { value, instrumentId,
-- submissionId, testedAt, note }. The result is checked against the method's
-- limits and an out of specification result raises the nonconformity case
-- (options.nonconformityKind) when the cases block is installed. The first
-- result moves the sample into testing. With options.instrumentQualification
-- the instrument must hold that qualification on the test date. Retests add
-- results; the latest per method counts. Needs lims.write.
create or replace function "better_supabase"."record_lims_result"(sample_id uuid, method_id uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_sample "better_supabase"."lims_samples";
  v_method "better_supabase"."lims_methods";
  v_row "better_supabase"."lims_results";
  v_input jsonb := coalesce(record_lims_result.input, '{}'::jsonb);
  v_value numeric;
  v_instrument uuid;
  v_submission uuid;
  v_tested timestamptz;
  v_outcome text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_sample from "better_supabase"."lims_samples" x where x."id" = record_lims_result.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_sample."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_sample."tenant_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_sample."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_sample."tenant_id", 'lims.write'), false))) then
    raise exception 'not allowed to record results' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_sample."status" not in ('registered', 'in_testing') then
    raise exception 'results can only be recorded while a sample is registered or in testing' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select * into v_method from "better_supabase"."lims_methods" x
  where x."id" = record_lims_result.method_id and x."tenant_id" = v_sample."tenant_id";
  if not found then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if v_method."archived_at" is not null then
    raise exception 'this method is archived' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  begin
    v_value := (v_input ->> 'value')::numeric;
    v_instrument := (v_input ->> 'instrumentId')::uuid;
    v_submission := (v_input ->> 'submissionId')::uuid;
    v_tested := coalesce((v_input ->> 'testedAt')::timestamptz, now());
  exception when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
    raise exception 'value is a number, instrumentId and submissionId are ids and testedAt is a timestamp' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_value is null or v_value = 'NaN'::numeric then
    raise exception 'a result needs a value' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  
  if v_instrument is not null then
    raise exception 'instrumentId needs the assets block' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_submission is not null then
    raise exception 'submissionId needs the forms block' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_lims_result_record"(uuid, uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::jsonb)', v_hook::oid::regproc)
        using record_lims_result.sample_id, record_lims_result.method_id, record_lims_result.input;
    end if;
  end;
  v_outcome := case
    when (v_method."lower_limit" is not null and v_value < v_method."lower_limit")
      or (v_method."upper_limit" is not null and v_value > v_method."upper_limit") then 'out_of_spec'
    else 'in_spec'
  end;
  begin
    insert into "better_supabase"."lims_results" ("tenant_id", "sample_id", "method_id", "value", "outcome", "instrument_id", "submission_id", "note", "tested_by", "tested_at")
    values (v_sample."tenant_id", v_sample."id", v_method."id", v_value, v_outcome, v_instrument, v_submission,
      nullif(trim(v_input ->> 'note'), ''), auth.uid(), v_tested)
    returning * into v_row;
  exception when check_violation then
    raise exception 'a note is at most 2000 characters' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_sample."status" = 'registered' then
    update "better_supabase"."lims_samples" x set "status" = 'in_testing', "updated_at" = now() where x."id" = v_sample."id";
  end if;
  null;
  if v_outcome = 'out_of_spec' then
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_lims_result_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'sampleId', v_row."sample_id", 'methodId', v_row."method_id", 'value', v_row."value", 'outcome', v_row."outcome", 'instrumentId', v_row."instrument_id", 'submissionId', v_row."submission_id", 'caseId', v_row."case_id", 'note', v_row."note", 'testedBy', v_row."tested_by", 'testedAt', v_row."tested_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."record_lims_result"(uuid, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."record_lims_result"(uuid, uuid, jsonb) to authenticated, service_role;

-- Whether an instrument (an asset) may be used on a day. Without
-- options.instrumentQualification every instrument may. Returns { instrumentId,
-- required, qualified }.
create or replace function "better_supabase"."instrument_status"(tenant uuid, asset_id uuid, on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (instrument_status.tenant is not null and coalesce(better_supabase.can('tenant', instrument_status.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read instruments' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return jsonb_build_object('instrumentId', instrument_status.asset_id, 'required', false, 'qualified', true);
end;
$$;
revoke execute on function "better_supabase"."instrument_status"(uuid, uuid, date) from public, anon;
grant execute on function "better_supabase"."instrument_status"(uuid, uuid, date) to authenticated, service_role;

-- The instruments (asset ids) that may be used on a day: the holders of
-- options.instrumentQualification, or an empty array without the option. The
-- list that a result form offers, in one call instead of one instrument_status
-- per asset.
create or replace function "better_supabase"."list_qualified_instruments"(tenant uuid, on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_qualified_instruments.tenant is not null and coalesce(better_supabase.can('tenant', list_qualified_instruments.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read instruments' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return '[]'::jsonb;
end;
$$;
revoke execute on function "better_supabase"."list_qualified_instruments"(uuid, date) from public, anon;
grant execute on function "better_supabase"."list_qualified_instruments"(uuid, date) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."lims_methods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lims_methods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lims_methods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lims_methods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."lims_samples" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lims_samples" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lims_samples" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lims_samples" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."lims_results" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lims_results" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lims_results" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lims_results" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."lims_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."lims_samples"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_165_lims.sql
-- better-supabase module: lims
-- @bsb-block-data lims
-- @bsb-hash sha256:7b7e412cabd4be556c915fdce87de40880f85a2850a13ec2253ba8cffc91fa5e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('lims', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_165_lims.sql
-- better-supabase module: lims
-- @bsb-block lims@1 managed
-- @bsb-hash sha256:fcc8402dd72097d850c8871a2adf67ce16451db64374bf6d9b02806384023353
-- Samples, test methods with specification limits, results through forms, a nonconformity case for every out of specification result and instruments from assets that must hold a valid qualification.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- A laboratory information system: samples, test methods with specification
-- limits, results and the instruments that produced them.

-- What a laboratory measures: a key, a unit and the specification limits a
-- result must stay within. form_id names the form that captures the readings.
create table "better_supabase"."lims_methods" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "key" text not null constraint bsb_lims_methods_key_check check ("key" ~ '^[a-z][a-z0-9_]{0,40}$'),
  "name" text not null constraint bsb_lims_methods_name_check check (length("name") >= 1 and length("name") <= 200),
  "unit" text constraint bsb_lims_methods_unit_check check ("unit" is null or length("unit") <= 40),
  "lower_limit" numeric,
  "upper_limit" numeric,
  "form_id" uuid,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "key"),
  constraint bsb_lims_methods_check check ("lower_limit" is null or "upper_limit" is null or "lower_limit" <= "upper_limit")
);
alter table "better_supabase"."lims_methods" enable row level security;
revoke all on "better_supabase"."lims_methods" from public, anon, authenticated;
grant select on "better_supabase"."lims_methods" to authenticated;
grant all on "better_supabase"."lims_methods" to service_role;
create policy bsb_lims_methods_read on "better_supabase"."lims_methods"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));

-- A sample received for testing. The number is SMP-1, SMP-2 and so on, or the
-- numbering block's format.
create table "better_supabase"."lims_samples" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "number" text not null,
  "sequence" bigint not null,
  "title" text not null constraint bsb_lims_samples_title_check check (length("title") >= 1 and length("title") <= 200),
  "kind" text constraint bsb_lims_samples_kind_check check ("kind" is null or length("kind") <= 100),
  "lot" text constraint bsb_lims_samples_lot_check check ("lot" is null or length("lot") <= 100),
  "received_on" date not null default current_date,
  "status" text not null default 'registered' constraint bsb_lims_samples_status_check check ("status" in ('registered', 'in_testing', 'completed', 'released', 'rejected')),
  "notes" text constraint bsb_lims_samples_notes_check check ("notes" is null or length("notes") <= 4000),
  "rejection_reason" text constraint bsb_lims_samples_rejection_reason_check check ("rejection_reason" is null or length("rejection_reason") <= 500),
  "completed_at" timestamptz,
  "released_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "sequence")
);
create index "lims_samples_list_idx" on "better_supabase"."lims_samples" ("org_id", "sequence" desc, "id");
create index "lims_samples_status_idx" on "better_supabase"."lims_samples" ("org_id", "status");
alter table "better_supabase"."lims_samples" enable row level security;
revoke all on "better_supabase"."lims_samples" from public, anon, authenticated;
grant select on "better_supabase"."lims_samples" to authenticated;
grant all on "better_supabase"."lims_samples" to service_role;
create policy bsb_lims_samples_read on "better_supabase"."lims_samples"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));

-- One measurement of a method on a sample. outcome is decided from the
-- method's limits when the result is recorded; a retest adds a row and the
-- latest per method counts. instrument_id is an asset, submission_id the form
-- submission with the readings, case_id the nonconformity an out of
-- specification result raised.
create table "better_supabase"."lims_results" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "sample_id" uuid not null,
  "method_id" uuid not null,
  "value" numeric not null,
  "outcome" text not null constraint bsb_lims_results_outcome_check check ("outcome" in ('in_spec', 'out_of_spec')),
  "instrument_id" uuid,
  "submission_id" uuid,
  "case_id" uuid,
  "note" text constraint bsb_lims_results_note_check check ("note" is null or length("note") <= 2000),
  "tested_by" uuid,
  "tested_at" timestamptz not null default now(),
  "created_at" timestamptz not null default now()
);
create index "lims_results_sample_idx" on "better_supabase"."lims_results" ("sample_id", "method_id", "tested_at" desc);
alter table "better_supabase"."lims_results" enable row level security;
revoke all on "better_supabase"."lims_results" from public, anon, authenticated;
grant select on "better_supabase"."lims_results" to authenticated;
grant all on "better_supabase"."lims_results" to service_role;
create policy bsb_lims_results_read on "better_supabase"."lims_results"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))));


-- Creates or updates a test method: what is measured, its unit and its specification limits.
-- input is { key, name, unit, lowerLimit, upperLimit, formId }; key is
-- lowercase letters, digits and underscores and cannot change once saved.
-- A result below lowerLimit or above upperLimit is out of specification. formId
-- names the form that captures the raw readings. Pass method_id to update.
-- Needs lims.manage.
create or replace function "better_supabase"."upsert_lims_method"(tenant uuid, input jsonb, method_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_methods";
  v_input jsonb := coalesce(upsert_lims_method.input, '{}'::jsonb);
  v_created boolean := upsert_lims_method.method_id is null;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_lims_method.tenant is not null and coalesce(better_supabase.can('tenant', upsert_lims_method.tenant, 'lims.manage'), false))) then
    raise exception 'not allowed to save test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_input ->> 'formId' is not null then
    raise exception 'formId needs the forms block' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  begin
    if upsert_lims_method.method_id is null then
      insert into "better_supabase"."lims_methods" ("org_id", "key", "name", "unit", "lower_limit", "upper_limit", "form_id")
      values (upsert_lims_method.tenant, v_input ->> 'key', trim(v_input ->> 'name'), nullif(trim(v_input ->> 'unit'), ''),
        (v_input ->> 'lowerLimit')::numeric, (v_input ->> 'upperLimit')::numeric, (v_input ->> 'formId')::uuid)
      returning * into v_row;
    else
      update "better_supabase"."lims_methods" x set "name" = trim(v_input ->> 'name'), "unit" = nullif(trim(v_input ->> 'unit'), ''),
        "lower_limit" = (v_input ->> 'lowerLimit')::numeric, "upper_limit" = (v_input ->> 'upperLimit')::numeric,
        "form_id" = (v_input ->> 'formId')::uuid, "updated_at" = now()
      where x."id" = upsert_lims_method.method_id and x."org_id" = upsert_lims_method.tenant
      returning * into v_row;
      if not found then
        raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
      end if;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a method needs a key of lowercase letters, digits and underscores, a name of 1 to 200 characters and a lowerLimit not above the upperLimit' using errcode = '22023', hint = 'LIMS_INVALID';
  when unique_violation then
    raise exception 'this organization already has a method with that key' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_created then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_lims_method"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_lims_method"(uuid, jsonb, uuid) to authenticated, service_role;

-- Archives a method so no new result can use it. Its results stay. Needs
-- lims.manage.
create or replace function "better_supabase"."archive_lims_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_methods";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_methods" x where x."id" = archive_lims_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'lims.read'), false))) then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'lims.manage'), false))) then
    raise exception 'not allowed to archive test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  update "better_supabase"."lims_methods" x set "archived_at" = coalesce(x."archived_at", now()), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_lims_method"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_lims_method"(uuid) to authenticated, service_role;

-- Restores an archived method: results can name it again.
create or replace function "better_supabase"."restore_lims_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_methods";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_methods" x where x."id" = restore_lims_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'lims.read'), false))) then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'lims.manage'), false))) then
    raise exception 'not allowed to restore test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    update "better_supabase"."lims_methods" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'name', v_row."name", 'unit', v_row."unit", 'lowerLimit', v_row."lower_limit", 'upperLimit', v_row."upper_limit", 'formId', v_row."form_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_lims_method"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_lims_method"(uuid) to authenticated, service_role;

-- The organization's test methods by key; archived ones only with
-- include_archived.
create or replace function "better_supabase"."list_lims_methods"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_lims_methods.tenant is not null and coalesce(better_supabase.can('tenant', list_lims_methods.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key")
    from "better_supabase"."lims_methods" x
    where x."org_id" = list_lims_methods.tenant
      and (coalesce(list_lims_methods.include_archived, false) or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_lims_methods"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_lims_methods"(uuid, boolean) to authenticated, service_role;

-- The organization's test methods as a keyset page, by key unless sort says
-- otherwise (ADR 1077). filters may hold unit (a value or a list),
-- includeArchived, search, sort (key, name, createdAt), direction, facet,
-- count, limit and after.
create or replace function "better_supabase"."page_lims_methods"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_lims_methods.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_lims_methods.tenant is not null and coalesce(better_supabase.can('tenant', page_lims_methods.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read test methods' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('unit') then
      raise exception 'facet is one of unit' using errcode = '22023', hint = 'LIMS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'unit' then (coalesce(x."unit", ''))::text end) as v
      from "better_supabase"."lims_methods" x
      where x."org_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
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
      select 1 from "better_supabase"."lims_methods" x
      where x."org_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'name', 'createdAt') then
    raise exception 'sort is one of key, name, createdAt' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."org_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."org_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."key") <= (v_after ->> 0)::text
          and (
            (lower(x."key") < (v_after ->> 0)::text)
            or (lower(x."key") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."key") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."org_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."org_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."key") <= (v_after ->> 0)::text
          and (
            (lower(x."key") < (v_after ->> 0)::text)
            or (lower(x."key") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."key") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."org_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."org_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."org_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_methods" x
      where x."org_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lims_methods" x
      where x."org_id" = page_lims_methods.tenant
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (coalesce(x."unit", ''))::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."key" ilike v_search or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_lims_methods"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_lims_methods"(uuid, jsonb) to authenticated, service_role;

-- One test method the caller may read, or null.
create or replace function "better_supabase"."get_lims_method"(method_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_row jsonb;
begin
  select x."org_id", jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'unit', x."unit", 'lowerLimit', x."lower_limit", 'upperLimit', x."upper_limit", 'formId', x."form_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at")
    into v_tenant, v_row
    from "better_supabase"."lims_methods" x
    where x."id" = get_lims_method.method_id;
  if v_row is null then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'lims.read'), false))) then
    return null;
  end if;
  return v_row;
end;
$$;
revoke execute on function "better_supabase"."get_lims_method"(uuid) from public, anon;
grant execute on function "better_supabase"."get_lims_method"(uuid) to authenticated, service_role;

-- Registers a sample as received and numbers it (SMP-1, or the numbering
-- block's format for lims_sample). input is { title, kind, lot, receivedOn,
-- notes }. Needs lims.write.
create or replace function "better_supabase"."register_sample"(tenant uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
  v_seq bigint;
  v_number text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (register_sample.tenant is not null and coalesce(better_supabase.can('tenant', register_sample.tenant, 'lims.write'), false))) then
    raise exception 'not allowed to register samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if jsonb_typeof(register_sample.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_lims_sample_register"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using register_sample.tenant, register_sample.input;
    end if;
  end;
  if (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'lims_sample' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end) is not null then
    v_number := (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'lims_sample' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end);
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_number from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from "better_supabase"."lims_samples" x where x."org_id" = register_sample.tenant and x."sequence" = v_seq) then
      perform set_config('better_supabase.number_reassigned', v_number, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(register_sample.tenant::text || ':lims_sample', 0));
      select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."lims_samples" x where x."org_id" = register_sample.tenant;
      v_number := 'SMP-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(register_sample.tenant::text || ':lims_sample', 0));
  select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."lims_samples" x where x."org_id" = register_sample.tenant;
  v_number := 'SMP-' || v_seq::text;
  end if;
  begin
    insert into "better_supabase"."lims_samples" ("org_id", "number", "sequence", "title", "kind", "lot", "received_on", "notes", "created_by")
    values (register_sample.tenant, v_number, v_seq, trim(register_sample.input ->> 'title'),
      nullif(trim(register_sample.input ->> 'kind'), ''), nullif(trim(register_sample.input ->> 'lot'), ''),
      coalesce((register_sample.input ->> 'receivedOn')::date, current_date),
      nullif(trim(register_sample.input ->> 'notes'), ''), auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a sample needs a title of 1 to 200 characters, a kind and lot of up to 100 and notes of up to 4000' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_lims_sample_register"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."register_sample"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."register_sample"(uuid, jsonb) to authenticated, service_role;

-- One sample with its results, newest first.
create or replace function "better_supabase"."get_sample"(sample_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
begin
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = get_sample.sample_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('results', coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'sampleId', y."sample_id", 'methodId', y."method_id", 'value', y."value", 'outcome', y."outcome", 'instrumentId', y."instrument_id", 'submissionId', y."submission_id", 'caseId', y."case_id", 'note', y."note", 'testedBy', y."tested_by", 'testedAt', y."tested_at", 'createdAt', y."created_at") order by y."tested_at" desc, y."id")
    from "better_supabase"."lims_results" y where y."sample_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_sample"(uuid) from public, anon;
grant execute on function "better_supabase"."get_sample"(uuid) to authenticated, service_role;

-- Samples, newest first. filters is { status, kind (each a value or a list of
-- them), sort, direction, facet, count, limit, after, paged, total,
-- totalCap } (ADR 0749).
create or replace function "better_supabase"."list_samples"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_samples.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_samples.tenant is not null and coalesce(better_supabase.can('tenant', list_samples.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'LIMS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."lims_samples" x
      where x."org_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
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
      select 1 from "better_supabase"."lims_samples" x
      where x."org_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('number', 'receivedOn') then
    raise exception 'sort is one of number, receivedOn' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."org_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."org_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."org_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."org_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."received_on")::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."org_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."received_on" >= (v_after ->> 0)::date
          and (
            (x."received_on" > (v_after ->> 0)::date)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" < (v_after ->> 1)::bigint)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."received_on" asc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'number', x."number", 'title', x."title", 'kind', x."kind", 'lot', x."lot", 'receivedOn', x."received_on", 'status', x."status", 'notes', x."notes", 'rejectionReason', x."rejection_reason", 'completedAt', x."completed_at", 'releasedAt', x."released_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."received_on")::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lims_samples" x
      where x."org_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
        and (v_after is null or (
          x."received_on" <= (v_after ->> 0)::date
          and (
            (x."received_on" < (v_after ->> 0)::date)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" < (v_after ->> 1)::bigint)
            or (x."received_on" = (v_after ->> 0)::date and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."received_on" desc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lims_samples" x
      where x."org_id" = list_samples.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search or coalesce(x."lot", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_samples"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_samples"(uuid, jsonb) to authenticated, service_role;

-- Marks testing as done. The sample needs a result and must be in testing.
-- Needs lims.write.
create or replace function "better_supabase"."complete_sample"(sample_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = complete_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'lims.write'), false))) then
    raise exception 'not allowed to complete samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."status" <> 'in_testing' then
    raise exception 'only a sample in testing can be completed' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "better_supabase"."lims_samples" x set "status" = 'completed', "completed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."complete_sample"(uuid) from public, anon;
grant execute on function "better_supabase"."complete_sample"(uuid) to authenticated, service_role;

-- Releases a completed sample. Refused while the latest result of any method is
-- out of specification: record a passing retest first. Needs lims.manage.
-- @bsb-human-only
create or replace function "better_supabase"."release_sample"(sample_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = release_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'lims.manage'), false))) then
    raise exception 'not allowed to release samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_row."status" <> 'completed' then
    raise exception 'only a completed sample can be released' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if exists (
    select 1 from (
      select distinct on (y."method_id") y."outcome" as outcome
      from "better_supabase"."lims_results" y where y."sample_id" = v_row."id"
      order by y."method_id", y."tested_at" desc, y."id" desc
    ) latest where latest.outcome = 'out_of_spec'
  ) then
    raise exception 'a method has an out of specification result; record a passing retest first' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "better_supabase"."lims_samples" x set "status" = 'released', "released_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."release_sample"(uuid) from public, anon;
grant execute on function "better_supabase"."release_sample"(uuid) to authenticated, service_role;

-- Rejects a sample that is not released yet, with a reason of up to 500
-- characters. Needs lims.manage.
create or replace function "better_supabase"."reject_sample"(sample_id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."lims_samples";
  v_reason text := trim(reject_sample.reason);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."lims_samples" x where x."id" = reject_sample.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'lims.manage'), false))) then
    raise exception 'not allowed to reject samples' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_reason is null or length(v_reason) not between 1 and 500 then
    raise exception 'a rejection needs a reason of 1 to 500 characters' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_row."status" not in ('registered', 'in_testing', 'completed') then
    raise exception 'a released or rejected sample cannot be rejected' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  update "better_supabase"."lims_samples" x set "status" = 'rejected', "rejection_reason" = v_reason, "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'lot', v_row."lot", 'receivedOn', v_row."received_on", 'status', v_row."status", 'notes', v_row."notes", 'rejectionReason', v_row."rejection_reason", 'completedAt', v_row."completed_at", 'releasedAt', v_row."released_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."reject_sample"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reject_sample"(uuid, text) to authenticated, service_role;

-- Records a result of a test method on a sample, as input { value, instrumentId,
-- submissionId, testedAt, note }. The result is checked against the method's
-- limits and an out of specification result raises the nonconformity case
-- (options.nonconformityKind) when the cases block is installed. The first
-- result moves the sample into testing. With options.instrumentQualification
-- the instrument must hold that qualification on the test date. Retests add
-- results; the latest per method counts. Needs lims.write.
create or replace function "better_supabase"."record_lims_result"(sample_id uuid, method_id uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_sample "better_supabase"."lims_samples";
  v_method "better_supabase"."lims_methods";
  v_row "better_supabase"."lims_results";
  v_input jsonb := coalesce(record_lims_result.input, '{}'::jsonb);
  v_value numeric;
  v_instrument uuid;
  v_submission uuid;
  v_tested timestamptz;
  v_outcome text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_sample from "better_supabase"."lims_samples" x where x."id" = record_lims_result.sample_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_sample."org_id" is not null and coalesce(better_supabase.can('tenant', v_sample."org_id", 'lims.read'), false))) then
    raise exception 'no such sample' using errcode = 'P0002', hint = 'LIMS_SAMPLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_sample."org_id" is not null and coalesce(better_supabase.can('tenant', v_sample."org_id", 'lims.write'), false))) then
    raise exception 'not allowed to record results' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  if v_sample."status" not in ('registered', 'in_testing') then
    raise exception 'results can only be recorded while a sample is registered or in testing' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  select * into v_method from "better_supabase"."lims_methods" x
  where x."id" = record_lims_result.method_id and x."org_id" = v_sample."org_id";
  if not found then
    raise exception 'no such test method' using errcode = 'P0002', hint = 'LIMS_METHOD_NOT_FOUND';
  end if;
  if v_method."archived_at" is not null then
    raise exception 'this method is archived' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  begin
    v_value := (v_input ->> 'value')::numeric;
    v_instrument := (v_input ->> 'instrumentId')::uuid;
    v_submission := (v_input ->> 'submissionId')::uuid;
    v_tested := coalesce((v_input ->> 'testedAt')::timestamptz, now());
  exception when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
    raise exception 'value is a number, instrumentId and submissionId are ids and testedAt is a timestamp' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_value is null or v_value = 'NaN'::numeric then
    raise exception 'a result needs a value' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  
  if v_instrument is not null then
    raise exception 'instrumentId needs the assets block' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  if v_submission is not null then
    raise exception 'submissionId needs the forms block' using errcode = '22023', hint = 'LIMS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_lims_result_record"(uuid, uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::jsonb)', v_hook::oid::regproc)
        using record_lims_result.sample_id, record_lims_result.method_id, record_lims_result.input;
    end if;
  end;
  v_outcome := case
    when (v_method."lower_limit" is not null and v_value < v_method."lower_limit")
      or (v_method."upper_limit" is not null and v_value > v_method."upper_limit") then 'out_of_spec'
    else 'in_spec'
  end;
  begin
    insert into "better_supabase"."lims_results" ("org_id", "sample_id", "method_id", "value", "outcome", "instrument_id", "submission_id", "note", "tested_by", "tested_at")
    values (v_sample."org_id", v_sample."id", v_method."id", v_value, v_outcome, v_instrument, v_submission,
      nullif(trim(v_input ->> 'note'), ''), auth.uid(), v_tested)
    returning * into v_row;
  exception when check_violation then
    raise exception 'a note is at most 2000 characters' using errcode = '22023', hint = 'LIMS_INVALID';
  end;
  if v_sample."status" = 'registered' then
    update "better_supabase"."lims_samples" x set "status" = 'in_testing', "updated_at" = now() where x."id" = v_sample."id";
  end if;
  null;
  if v_outcome = 'out_of_spec' then
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_lims_result_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'sampleId', v_row."sample_id", 'methodId', v_row."method_id", 'value', v_row."value", 'outcome', v_row."outcome", 'instrumentId', v_row."instrument_id", 'submissionId', v_row."submission_id", 'caseId', v_row."case_id", 'note', v_row."note", 'testedBy', v_row."tested_by", 'testedAt', v_row."tested_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."record_lims_result"(uuid, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."record_lims_result"(uuid, uuid, jsonb) to authenticated, service_role;

-- Whether an instrument (an asset) may be used on a day. Without
-- options.instrumentQualification every instrument may. Returns { instrumentId,
-- required, qualified }.
create or replace function "better_supabase"."instrument_status"(tenant uuid, asset_id uuid, on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (instrument_status.tenant is not null and coalesce(better_supabase.can('tenant', instrument_status.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read instruments' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return jsonb_build_object('instrumentId', instrument_status.asset_id, 'required', false, 'qualified', true);
end;
$$;
revoke execute on function "better_supabase"."instrument_status"(uuid, uuid, date) from public, anon;
grant execute on function "better_supabase"."instrument_status"(uuid, uuid, date) to authenticated, service_role;

-- The instruments (asset ids) that may be used on a day: the holders of
-- options.instrumentQualification, or an empty array without the option. The
-- list that a result form offers, in one call instead of one instrument_status
-- per asset.
create or replace function "better_supabase"."list_qualified_instruments"(tenant uuid, on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_qualified_instruments.tenant is not null and coalesce(better_supabase.can('tenant', list_qualified_instruments.tenant, 'lims.read'), false))) then
    raise exception 'not allowed to read instruments' using errcode = '42501', hint = 'LIMS_FORBIDDEN';
  end if;
  return '[]'::jsonb;
end;
$$;
revoke execute on function "better_supabase"."list_qualified_instruments"(uuid, date) from public, anon;
grant execute on function "better_supabase"."list_qualified_instruments"(uuid, date) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."lims_methods" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lims_methods" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lims_methods" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lims_methods" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."lims_samples" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lims_samples" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lims_samples" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lims_samples" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."lims_results" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('lims.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lims_results" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lims_results" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lims_results" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "lims_results_tenant_idx" on "better_supabase"."lims_results" ("org_id");

create trigger bsb_updated_at before update on "better_supabase"."lims_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."lims_samples"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_165_lims.sql
-- better-supabase module: lims
-- @bsb-block-data lims
-- @bsb-hash sha256:7b7e412cabd4be556c915fdce87de40880f85a2850a13ec2253ba8cffc91fa5e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('lims', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
