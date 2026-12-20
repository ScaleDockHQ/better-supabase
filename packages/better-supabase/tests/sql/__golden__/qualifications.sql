-- ==== alone: schema supabase/schemas/900_better_supabase_143_qualifications.sql
-- better-supabase module: qualifications
-- @bsb-block qualifications@1 managed
-- @bsb-hash sha256:842c571f7c6507dad8df84daa1595c40e82fd987db16f33646c9902831a6d782
-- Qualification types (certifications, licences, skills) with a validity in months and optional evidence, requirements naming who must hold them (a role, a team, a job title, an asset kind, a segment or one holder), holdings of members, companies and assets that expire, a gap report, the holders qualified on a date, expiry notifications, and holdings granted from course certificates.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Qualifications: types of certification, licence or skill, who must hold
-- them (requirements), and the holdings of members, companies and assets
-- with their expiry.

create table "better_supabase"."qualification_types" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_qualification_types_key_check check ("key" ~ '^[a-z0-9][a-z0-9_.-]{0,62}$'),
  "name" text not null constraint bsb_qualification_types_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_qualification_types_description_check check ("description" is null or length("description") <= 4000),
  -- The holders the type applies to: member, company or asset.
  "holder_types" text[] not null constraint bsb_qualification_types_holder_types_check check (cardinality("holder_types") > 0),
  -- A holding expires this many months after it is granted; null never expires.
  "valid_for_months" integer constraint bsb_qualification_types_valid_for_months_check check ("valid_for_months" is null or "valid_for_months" >= 1 and "valid_for_months" <= 240),
  "evidence_required" boolean not null default false,
  "course_id" uuid,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key"),
  unique ("tenant_id", "id")
);
create index "qualification_types_course_idx" on "better_supabase"."qualification_types" ("course_id") where "course_id" is not null;
alter table "better_supabase"."qualification_types" enable row level security;
revoke all on "better_supabase"."qualification_types" from public, anon, authenticated;
grant select on "better_supabase"."qualification_types" to authenticated;
grant all on "better_supabase"."qualification_types" to service_role;
create policy bsb_qualification_types_read on "better_supabase"."qualification_types"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())));

create table "better_supabase"."qualification_requirements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "type_id" uuid not null,
  -- Who must hold the type: a role, a team, a job title, an asset kind, a
  -- segment of companies, or one holder.
  "target_type" text not null constraint bsb_qualification_requirements_target_type_check check ("target_type" in ('role', 'team', 'job_title', 'asset_kind', 'segment', 'holder')),
  "target_value" text not null constraint bsb_qualification_requirements_target_value_check check (length("target_value") >= 1 and length("target_value") <= 200),
  "created_at" timestamptz not null default now(),
  unique ("type_id", "target_type", "target_value"),
  foreign key ("tenant_id", "type_id") references "better_supabase"."qualification_types" ("tenant_id", "id") on delete cascade
);
create index "qualification_requirements_tenant_idx" on "better_supabase"."qualification_requirements" ("tenant_id", "type_id");
alter table "better_supabase"."qualification_requirements" enable row level security;
revoke all on "better_supabase"."qualification_requirements" from public, anon, authenticated;
grant select on "better_supabase"."qualification_requirements" to authenticated;
grant all on "better_supabase"."qualification_requirements" to service_role;
create policy bsb_qualification_requirements_read on "better_supabase"."qualification_requirements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())));

create table "better_supabase"."qualifications" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "type_id" uuid not null,
  "holder_type" text not null constraint bsb_qualifications_holder_type_check check ("holder_type" in ('member', 'company', 'asset')),
  "holder_id" text not null constraint bsb_qualifications_holder_id_check check (length("holder_id") >= 1 and length("holder_id") <= 200),
  "granted_on" date not null,
  "expires_on" date,
  "revoked_at" timestamptz,
  "revoke_reason" text constraint bsb_qualifications_revoke_reason_check check ("revoke_reason" is null or length("revoke_reason") <= 2000),
  "evidence_attachment_id" uuid,
  "evidence_note" text constraint bsb_qualifications_evidence_note_check check ("evidence_note" is null or length("evidence_note") <= 4000),
  "source" text not null default 'manual' constraint bsb_qualifications_source_check check ("source" in ('manual', 'course', 'import')),
  -- The record behind a course or import holding, such as the certificate id.
  "source_id" text,
  "granted_by" uuid,
  -- The status notify_expiring_qualifications last reported, so each one
  -- notifies once.
  "notified_status" text constraint bsb_qualifications_notified_status_check check ("notified_status" is null or "notified_status" in ('expiring', 'expired')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_qualifications_check check ("expires_on" is null or "expires_on" >= "granted_on"),
  foreign key ("tenant_id", "type_id") references "better_supabase"."qualification_types" ("tenant_id", "id") on delete cascade
);
create index "qualifications_holder_idx" on "better_supabase"."qualifications" ("tenant_id", "holder_type", "holder_id");
create index "qualifications_type_idx" on "better_supabase"."qualifications" ("tenant_id", "type_id");
create index "qualifications_expiry_idx" on "better_supabase"."qualifications" ("type_id", "expires_on");
create index "qualifications_source_idx" on "better_supabase"."qualifications" ("source", "source_id") where "source_id" is not null;
alter table "better_supabase"."qualifications" enable row level security;
revoke all on "better_supabase"."qualifications" from public, anon, authenticated;
grant select on "better_supabase"."qualifications" to authenticated;
grant all on "better_supabase"."qualifications" to service_role;
create policy bsb_qualifications_read on "better_supabase"."qualifications"
  for select to authenticated
  using (("holder_type" = 'member' and "holder_id" = (select auth.uid())::text) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))));

-- Creates a qualification type, or changes one (type_id). Without type_id,
-- a type with the same key is updated (and unarchived). valid_for_months
-- sets how long a holding lasts (null: it never expires); course_id grants
-- the type when a member earns that course's certificate.
create or replace function "better_supabase"."upsert_qualification_type"(tenant uuid, key text, name text, holder_types text[], valid_for_months integer default null, evidence_required boolean default false, course_id uuid default null, description text default null, type_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_types"%rowtype;
  v_new boolean;
  v_name text := nullif(trim(upsert_qualification_type.name), '');
  v_holders text[] := array(select distinct h from unnest(upsert_qualification_type.holder_types) h where h is not null order by h);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_qualification_type.tenant, 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if upsert_qualification_type.key is null or upsert_qualification_type.key !~ '^[a-z0-9][a-z0-9_.-]{0,62}$' then
    raise exception 'the key takes lowercase letters, digits, dots, dashes and underscores' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_name is null or length(v_name) > 200 then
    raise exception 'a qualification type needs a name of at most 200 characters' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if cardinality(v_holders) = 0 or not (v_holders <@ array['member', 'company', 'asset']::text[]) then
    raise exception 'holder_types takes member, company, asset' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if 'company' = any(v_holders) then
    raise exception 'company holders need the contacts block' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if 'asset' = any(v_holders) then
    raise exception 'asset holders need the assets block' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if upsert_qualification_type.valid_for_months is not null and upsert_qualification_type.valid_for_months not between 1 and 240 then
    raise exception 'valid_for_months is between 1 and 240' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if upsert_qualification_type.course_id is not null then
    raise exception 'course_id needs the courses block' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_type_save"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using upsert_qualification_type.tenant, upsert_qualification_type.key;
    end if;
  end;
  if upsert_qualification_type.type_id is null then
    v_new := not exists (select 1 from "better_supabase"."qualification_types" x where x."tenant_id" = upsert_qualification_type.tenant and x."key" = upsert_qualification_type.key);
    insert into "better_supabase"."qualification_types" ("tenant_id", "key", "name", "description", "holder_types", "valid_for_months", "evidence_required", "course_id")
    values (upsert_qualification_type.tenant, upsert_qualification_type.key, v_name, nullif(trim(upsert_qualification_type.description), ''), v_holders, upsert_qualification_type.valid_for_months, coalesce(upsert_qualification_type.evidence_required, false), upsert_qualification_type.course_id)
    on conflict ("tenant_id", "key") do update set
      "name" = v_name,
      "description" = nullif(trim(upsert_qualification_type.description), ''),
      "holder_types" = v_holders,
      "valid_for_months" = upsert_qualification_type.valid_for_months,
      "evidence_required" = coalesce(upsert_qualification_type.evidence_required, false),
      "course_id" = upsert_qualification_type.course_id,
      "archived_at" = null,
      "updated_at" = now()
    returning * into v_row;
  else
    v_new := false;
    update "better_supabase"."qualification_types" x set
      "key" = upsert_qualification_type.key,
      "name" = v_name,
      "description" = nullif(trim(upsert_qualification_type.description), ''),
      "holder_types" = v_holders,
      "valid_for_months" = upsert_qualification_type.valid_for_months,
      "evidence_required" = coalesce(upsert_qualification_type.evidence_required, false),
      "course_id" = upsert_qualification_type.course_id,
      "archived_at" = null,
      "updated_at" = now()
    where x."id" = upsert_qualification_type.type_id and x."tenant_id" = upsert_qualification_type.tenant
    returning x.* into v_row;
    if not found then
      raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
    end if;
  end if;
  if v_new then
    null;
  else
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_type_save"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_qualification_type"(uuid, text, text, text[], integer, boolean, uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_qualification_type"(uuid, text, text, text[], integer, boolean, uuid, text, uuid) to authenticated, service_role;

-- Archives a type: it takes no new holdings and leaves the gap report, and
-- its holdings stay.
create or replace function "better_supabase"."archive_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualification_types" x where x."id" = archive_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or v_row."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    update "better_supabase"."qualification_types" x set "archived_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_qualification_type"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_qualification_type"(uuid) to authenticated, service_role;

-- Restores an archived type: it takes new holdings and joins the gap report
-- again.
create or replace function "better_supabase"."restore_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualification_types" x where x."id" = restore_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or v_row."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    update "better_supabase"."qualification_types" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_qualification_type"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_qualification_type"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_qualification_types"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."name", x."key"), '[]'::jsonb)
  from "better_supabase"."qualification_types" x
  where x."tenant_id" = list_qualification_types.tenant
    and (coalesce(list_qualification_types.include_archived, false) or x."archived_at" is null)
$$;
revoke execute on function "better_supabase"."list_qualification_types"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_qualification_types"(uuid, boolean) to authenticated, service_role;

-- The organization's qualification types as a keyset page, by name (ADR 1077).
-- Row security decides what the caller sees. filters is { state (active,
-- archived), expiry (never, expires), search, sort (name, key), direction,
-- facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_qualification_types"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_qualification_types.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('state', 'expiry') then
      raise exception 'facet is one of state, expiry' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'state' then (case when x."archived_at" is null then 'active' else 'archived' end)::text when 'expiry' then (case when x."valid_for_months" is null then 'never' else 'expires' end)::text end) as v
      from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
      select 1 from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'key') then
    raise exception 'sort is one of name, key' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_qualification_types"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_qualification_types"(uuid, jsonb) to authenticated, service_role;

-- One qualification type by id, or QUALIFICATION_TYPE_NOT_FOUND when it does
-- not exist or row security hides it.
create or replace function "better_supabase"."get_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."qualification_types"%rowtype;
begin
  select * into v_row from "better_supabase"."qualification_types" x where x."id" = get_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_qualification_type"(uuid) from public, anon;
grant execute on function "better_supabase"."get_qualification_type"(uuid) to authenticated, service_role;

-- Says who must hold a type: target_type role (a membership role), team (a
-- team id), job_title (an employee job title, any case), asset_kind (an
-- asset kind), segment (a segment of companies) or holder (one holder id).
create or replace function "better_supabase"."create_qualification_requirement"(type_id uuid, target_type text, target_value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type "better_supabase"."qualification_types"%rowtype;
  v_row "better_supabase"."qualification_requirements"%rowtype;
  v_value text := nullif(trim(create_qualification_requirement.target_value), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_type from "better_supabase"."qualification_types" x where x."id" = create_qualification_requirement.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_type."tenant_id", 'qualifications.read'), false) or v_type."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_type."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if create_qualification_requirement.target_type is null or create_qualification_requirement.target_type not in ('role', 'team', 'job_title', 'asset_kind', 'segment', 'holder') then
    raise exception 'target_type is one of role, team, job_title, asset_kind, segment, holder' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
  end if;
  if v_value is null or length(v_value) > 200 then
    raise exception 'a requirement needs a target value of at most 200 characters' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
  end if;
  if create_qualification_requirement.target_type = 'role' then
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'role requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'team' then
    raise exception 'team requirements need the teams block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'team requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'job_title' then
    raise exception 'job_title requirements need the employees block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'job_title requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'asset_kind' then
    raise exception 'asset_kind requirements need the assets block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('asset' = any(v_type."holder_types")) then
      raise exception 'asset_kind requirements apply to asset holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'segment' then
    raise exception 'segment requirements need the segments block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('company' = any(v_type."holder_types")) then
      raise exception 'segment requirements apply to company holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  insert into "better_supabase"."qualification_requirements" ("tenant_id", "type_id", "target_type", "target_value")
  values (v_type."tenant_id", v_type."id", create_qualification_requirement.target_type, v_value)
  on conflict ("type_id", "target_type", "target_value") do nothing;
  select * into v_row from "better_supabase"."qualification_requirements" x
  where x."type_id" = v_type."id" and x."target_type" = create_qualification_requirement.target_type and x."target_value" = v_value;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'targetType', v_row."target_type", 'targetValue', v_row."target_value", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."create_qualification_requirement"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."create_qualification_requirement"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."delete_qualification_requirement"(requirement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_requirements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualification_requirements" x where x."id" = delete_qualification_requirement.requirement_id;
  if not found then
    raise exception 'requirement not found' using errcode = 'P0002', hint = 'QUALIFICATION_REQUIREMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or v_row."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'requirement not found' using errcode = 'P0002', hint = 'QUALIFICATION_REQUIREMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  delete from "better_supabase"."qualification_requirements" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'targetType', v_row."target_type", 'targetValue', v_row."target_value", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."delete_qualification_requirement"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_qualification_requirement"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_qualification_requirements"(type_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'qualificationTypeId', x."type_id", 'targetType', x."target_type", 'targetValue', x."target_value", 'createdAt', x."created_at") order by x."target_type", x."target_value"), '[]'::jsonb)
  from "better_supabase"."qualification_requirements" x
  where x."type_id" = list_qualification_requirements.type_id
$$;
revoke execute on function "better_supabase"."list_qualification_requirements"(uuid) from public, anon;
grant execute on function "better_supabase"."list_qualification_requirements"(uuid) to authenticated, service_role;

-- Grants a qualification to a holder (a member's user id, a company id or
-- an asset id). The holding expires valid_for_months after granted_on;
-- earlier holdings of the same type stay as history.

create or replace function "better_supabase"."grant_qualification"(tenant uuid, type_key text, holder_type text, holder_id text, granted_on date default current_date, evidence_attachment_id uuid default null, evidence_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type "better_supabase"."qualification_types"%rowtype;
  v_row "better_supabase"."qualifications"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', grant_qualification.tenant, 'qualifications.grant'), false)) then
    raise exception 'not allowed to grant qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select * into v_type from "better_supabase"."qualification_types" x
  where x."tenant_id" = grant_qualification.tenant and x."key" = grant_qualification.type_key and x."archived_at" is null;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if grant_qualification.holder_type is null or not (grant_qualification.holder_type = any(v_type."holder_types")) then
    raise exception 'the type doesn''t apply to this holder type' using errcode = '22023', hint = 'QUALIFICATION_HOLDER_INVALID';
  end if;
  if grant_qualification.holder_id is null or not (case grant_qualification.holder_type
      when 'member' then exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_type."tenant_id" and m."user_id"::text = grant_qualification.holder_id and m."disabled_at" is null)
      else false
    end) then
    raise exception 'the holder isn''t in this organization' using errcode = '22023', hint = 'QUALIFICATION_HOLDER_INVALID';
  end if;
  if grant_qualification.granted_on is null then
    raise exception 'granted_on is required' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  if v_type."evidence_required" and grant_qualification.evidence_attachment_id is null and nullif(trim(grant_qualification.evidence_note), '') is null then
    raise exception 'this qualification type needs evidence' using errcode = '22023', hint = 'QUALIFICATION_EVIDENCE_REQUIRED';
  end if;
  if grant_qualification.evidence_attachment_id is not null then
    raise exception 'evidence files need the attachments block' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_grant"(uuid, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text)', v_hook::oid::regproc)
        using v_type."id", grant_qualification.holder_type, grant_qualification.holder_id;
    end if;
  end;
  insert into "better_supabase"."qualifications" ("tenant_id", "type_id", "holder_type", "holder_id", "granted_on", "expires_on", "evidence_attachment_id", "evidence_note", "source", "granted_by")
  values (v_type."tenant_id", v_type."id", grant_qualification.holder_type, grant_qualification.holder_id, grant_qualification.granted_on, case when v_type."valid_for_months" is null then null else (grant_qualification.granted_on + make_interval(months => v_type."valid_for_months"))::date end, grant_qualification.evidence_attachment_id, nullif(trim(grant_qualification.evidence_note), ''), 'manual', (select auth.uid()))
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_grant"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'typeName', v_type."name", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'grantedOn', v_row."granted_on", 'expiresOn', v_row."expires_on", 'revokedAt', v_row."revoked_at", 'revokeReason', v_row."revoke_reason", 'evidenceAttachmentId', v_row."evidence_attachment_id", 'evidenceNote', v_row."evidence_note", 'source', v_row."source", 'sourceId', v_row."source_id", 'grantedBy', v_row."granted_by", 'status', case
    when v_row."revoked_at" is not null then 'revoked'
    when v_row."expires_on" is not null and v_row."expires_on" < current_date then 'expired'
    when v_row."expires_on" is not null and v_row."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."grant_qualification"(uuid, text, text, text, date, uuid, text) from public, anon;
grant execute on function "better_supabase"."grant_qualification"(uuid, text, text, text, date, uuid, text) to authenticated, service_role;

-- Revokes a holding. Revoking one already revoked changes nothing.
create or replace function "better_supabase"."revoke_qualification"(qualification_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualifications"%rowtype;
  v_type "better_supabase"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualifications" x where x."id" = revoke_qualification.qualification_id;
  if not found then
    raise exception 'qualification not found' using errcode = 'P0002', hint = 'QUALIFICATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or coalesce(v_row."holder_type" = 'member' and v_row."holder_id" = (select auth.uid())::text, false))) then
    raise exception 'qualification not found' using errcode = 'P0002', hint = 'QUALIFICATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.grant'), false)) then
    raise exception 'not allowed to revoke qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select * into v_type from "better_supabase"."qualification_types" x where x."id" = v_row."type_id";
  if v_row."revoked_at" is null then
    declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_revoke"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
    update "better_supabase"."qualifications" x set "revoked_at" = now(), "revoke_reason" = left(nullif(trim(revoke_qualification.reason), ''), 2000), "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    null;
    declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_revoke"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'typeName', v_type."name", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'grantedOn', v_row."granted_on", 'expiresOn', v_row."expires_on", 'revokedAt', v_row."revoked_at", 'revokeReason', v_row."revoke_reason", 'evidenceAttachmentId', v_row."evidence_attachment_id", 'evidenceNote', v_row."evidence_note", 'source', v_row."source", 'sourceId', v_row."source_id", 'grantedBy', v_row."granted_by", 'status', case
    when v_row."revoked_at" is not null then 'revoked'
    when v_row."expires_on" is not null and v_row."expires_on" < current_date then 'expired'
    when v_row."expires_on" is not null and v_row."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."revoke_qualification"(uuid, text) from public, anon;
grant execute on function "better_supabase"."revoke_qualification"(uuid, text) to authenticated, service_role;

-- The holdings of one holder the caller may read, newest first, with each
-- one's status: valid, expiring, expired or revoked.
create or replace function "better_supabase"."qualifications_of"(holder_type text, holder_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'qualificationTypeId', x."type_id", 'typeKey', y."key", 'typeName', y."name", 'holderType', x."holder_type", 'holderId', x."holder_id", 'grantedOn', x."granted_on", 'expiresOn', x."expires_on", 'revokedAt', x."revoked_at", 'revokeReason', x."revoke_reason", 'evidenceAttachmentId', x."evidence_attachment_id", 'evidenceNote', x."evidence_note", 'source', x."source", 'sourceId', x."source_id", 'grantedBy', x."granted_by", 'status', case
    when x."revoked_at" is not null then 'revoked'
    when x."expires_on" is not null and x."expires_on" < current_date then 'expired'
    when x."expires_on" is not null and x."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."granted_on" desc, y."name"), '[]'::jsonb)
  from "better_supabase"."qualifications" x
  join "better_supabase"."qualification_types" y on y."id" = x."type_id"
  where x."holder_type" = qualifications_of.holder_type and x."holder_id" = qualifications_of.holder_id
$$;
revoke execute on function "better_supabase"."qualifications_of"(text, text) from public, anon;
grant execute on function "better_supabase"."qualifications_of"(text, text) to authenticated, service_role;

-- The gaps of one holder type: each (holder, type) a requirement asks for
-- and the holder doesn't hold validly, as missing, expired or expiring.
-- filters takes typeKey, teamId (members of a team), status and holderId.
-- Members may read their own gaps (holderId is their user id).
create or replace function "better_supabase"."qualification_gaps"(tenant uuid, holder_type text default 'member', filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_filters jsonb := coalesce(qualification_gaps.filters, '{}'::jsonb);
  v_holder text := nullif(v_filters ->> 'holderId', '');
  v_team text := nullif(v_filters ->> 'teamId', '');
  v_type_key text := nullif(v_filters ->> 'typeKey', '');
  v_status text := nullif(v_filters ->> 'status', '');
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', qualification_gaps.tenant, 'qualifications.read'), false)
    or (qualification_gaps.holder_type = 'member' and v_holder is not null and v_holder = (select auth.uid())::text and exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = qualification_gaps.tenant and mm."user_id" = (select auth.uid()) and mm."disabled_at" is null))) then
    raise exception 'not allowed to read qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_status is not null and v_status not in ('missing', 'expired', 'expiring') then
    raise exception 'status is missing, expired or expiring' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  if v_team is not null then
    raise exception 'the teamId filter needs the teams block' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  with holders as (
      select h.id, coalesce((select u.email::text from auth.users u where u.id::text = h.id), h.id) as title from (select ms."user_id"::text as id from "better_supabase"."memberships" ms where ms."organization_id" = qualification_gaps.tenant and ms."disabled_at" is null) h where qualification_gaps.holder_type = 'member'
  ), required as (
    select distinct h.id as holder_id, h.title, y."id" as type_id, y."key" as type_key, y."name" as type_name
    from holders h
    join "better_supabase"."qualification_types" y on y."tenant_id" = qualification_gaps.tenant and y."archived_at" is null and qualification_gaps.holder_type = any(y."holder_types")
      and (v_type_key is null or y."key" = v_type_key)
    join "better_supabase"."qualification_requirements" rq on rq."type_id" = y."id"
    where (v_holder is null or h.id = v_holder)
      and case rq."target_type"::text
        when 'holder' then rq."target_value" = h.id
        when 'role' then qualification_gaps.holder_type = 'member' and exists (select 1 from "better_supabase"."memberships" m2 where m2."organization_id" = qualification_gaps.tenant and m2."user_id"::text = h.id and m2."role"::text = rq."target_value" and m2."disabled_at" is null)
        else false
      end
  ), rated as (
    select rq.*, s.valid_until from required rq
    left join lateral (
      select max(coalesce(x."expires_on", 'infinity'::date)) as valid_until
      from "better_supabase"."qualifications" x
      where x."type_id" = rq.type_id and x."holder_type" = qualification_gaps.holder_type and x."holder_id" = rq.holder_id
        and x."revoked_at" is null and x."granted_on" <= current_date
    ) s on true
  ), gaps as (
    select rt.*, case
      when rt.valid_until is null then 'missing'
      when rt.valid_until < current_date then 'expired'
      when rt.valid_until <= current_date + 30 then 'expiring'
    end as status
    from rated rt
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'holderType', qualification_gaps.holder_type,
    'holderId', g.holder_id,
    'holderTitle', g.title,
    'typeKey', g.type_key,
    'typeName', g.type_name,
    'status', g.status,
    'expiresOn', case when g.status = 'missing' then null else g.valid_until end
  ) order by g.title, g.holder_id, g.type_name), '[]'::jsonb)
  into v_result
  from gaps g
  where g.status is not null and (v_status is null or g.status = v_status);
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."qualification_gaps"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."qualification_gaps"(uuid, text, jsonb) to authenticated, service_role;

-- The ids of the holders of one type that hold it validly on on_date, for
-- shift planning and party roles. Members of the organization may call it.
create or replace function "better_supabase"."qualified_holders"(tenant uuid, type_key text, holder_type text default 'member', on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_on date := coalesce(qualified_holders.on_date, current_date);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', qualified_holders.tenant, 'qualifications.read'), false) or exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = qualified_holders.tenant and mm."user_id" = (select auth.uid()) and mm."disabled_at" is null)) then
    raise exception 'not allowed to read qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(distinct x."holder_id" order by x."holder_id"), '[]'::jsonb)
  into v_result
  from "better_supabase"."qualifications" x
  join "better_supabase"."qualification_types" y on y."id" = x."type_id"
  where y."tenant_id" = qualified_holders.tenant and y."key" = qualified_holders.type_key
    and x."holder_type" = qualified_holders.holder_type
    and x."granted_on" <= v_on
    and (x."expires_on" is null or x."expires_on" >= v_on)
    and (x."revoked_at" is null or x."revoked_at"::date > v_on)
    and case x."holder_type"
      when 'member' then exists (select 1 from "better_supabase"."memberships" mh where mh."organization_id" = qualified_holders.tenant and mh."user_id"::text = x."holder_id" and mh."disabled_at" is null)
      else false
    end;
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."qualified_holders"(uuid, text, text, date) from public, anon;
grant execute on function "better_supabase"."qualified_holders"(uuid, text, text, date) to authenticated, service_role;

-- Reports each holding that entered the renewal window (30 days) or
-- expired without a newer holding of the type, once per holding and status.
-- Returns how many it reported. Run it daily from a job.
create or replace function "better_supabase"."notify_expiring_qualifications"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."qualifications"%rowtype;
  v_type "better_supabase"."qualification_types"%rowtype;
  v_status text;
  v_count integer := 0;
begin
  for v_row in
    select x.* from "better_supabase"."qualifications" x
    where x."revoked_at" is null and x."expires_on" is not null
      and x."expires_on" <= current_date + 30
      and x."notified_status" is distinct from (case when x."expires_on" < current_date then 'expired' else 'expiring' end)
      and not exists (
        select 1 from "better_supabase"."qualifications" n
        where n."type_id" = x."type_id" and n."holder_type" = x."holder_type" and n."holder_id" = x."holder_id"
          and n."id" <> x."id" and n."revoked_at" is null
          and (n."expires_on" is null or n."expires_on" > x."expires_on")
      )
    order by x."expires_on"
    for update of x skip locked
  loop
    v_status := case when v_row."expires_on" < current_date then 'expired' else 'expiring' end;
    select * into v_type from "better_supabase"."qualification_types" y where y."id" = v_row."type_id";
    if v_status = 'expired' then
      null;
    else
      null;
    end if;
    update "better_supabase"."qualifications" x set "notified_status" = v_status where x."id" = v_row."id";
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."notify_expiring_qualifications"() from public, anon, authenticated;
grant execute on function "better_supabase"."notify_expiring_qualifications"() to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."qualification_types" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."qualification_types" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."qualification_types" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."qualification_types" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."qualification_requirements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."qualification_requirements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."qualification_requirements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."qualification_requirements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."qualifications" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("holder_type" = 'member' and "holder_id" = (select auth.uid())::text) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."qualifications" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."qualifications" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."qualifications" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."qualification_types"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."qualifications"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_143_qualifications.sql
-- better-supabase module: qualifications
-- @bsb-block-data qualifications
-- @bsb-hash sha256:1f1ceefd448a88336e3ab139e2cfc3cbc37f1aa636a3352e739a57f2a75c507c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('qualifications', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_143_qualifications.sql
-- better-supabase module: qualifications
-- @bsb-block qualifications@1 managed
-- @bsb-hash sha256:fa7c06072542d90a077664edd0b51c4372813fcd5ab016cf32d4238a55e14dfb
-- Qualification types (certifications, licences, skills) with a validity in months and optional evidence, requirements naming who must hold them (a role, a team, a job title, an asset kind, a segment or one holder), holdings of members, companies and assets that expire, a gap report, the holders qualified on a date, expiry notifications, and holdings granted from course certificates.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Qualifications: types of certification, licence or skill, who must hold
-- them (requirements), and the holdings of members, companies and assets
-- with their expiry.

create table "better_supabase"."qualification_types" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_qualification_types_key_check check ("key" ~ '^[a-z0-9][a-z0-9_.-]{0,62}$'),
  "name" text not null constraint bsb_qualification_types_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_qualification_types_description_check check ("description" is null or length("description") <= 4000),
  -- The holders the type applies to: member, company or asset.
  "holder_types" text[] not null constraint bsb_qualification_types_holder_types_check check (cardinality("holder_types") > 0),
  -- A holding expires this many months after it is granted; null never expires.
  "valid_for_months" integer constraint bsb_qualification_types_valid_for_months_check check ("valid_for_months" is null or "valid_for_months" >= 1 and "valid_for_months" <= 240),
  "evidence_required" boolean not null default false,
  "course_id" uuid references "better_supabase"."courses" ("id") on delete set null,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key"),
  unique ("tenant_id", "id")
);
create index "qualification_types_course_idx" on "better_supabase"."qualification_types" ("course_id") where "course_id" is not null;
alter table "better_supabase"."qualification_types" enable row level security;
revoke all on "better_supabase"."qualification_types" from public, anon, authenticated;
grant select on "better_supabase"."qualification_types" to authenticated;
grant all on "better_supabase"."qualification_types" to service_role;
create policy bsb_qualification_types_read on "better_supabase"."qualification_types"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())));

create table "better_supabase"."qualification_requirements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "type_id" uuid not null,
  -- Who must hold the type: a role, a team, a job title, an asset kind, a
  -- segment of companies, or one holder.
  "target_type" text not null constraint bsb_qualification_requirements_target_type_check check ("target_type" in ('role', 'team', 'job_title', 'asset_kind', 'segment', 'holder')),
  "target_value" text not null constraint bsb_qualification_requirements_target_value_check check (length("target_value") >= 1 and length("target_value") <= 200),
  "created_at" timestamptz not null default now(),
  unique ("type_id", "target_type", "target_value"),
  foreign key ("tenant_id", "type_id") references "better_supabase"."qualification_types" ("tenant_id", "id") on delete cascade
);
create index "qualification_requirements_tenant_idx" on "better_supabase"."qualification_requirements" ("tenant_id", "type_id");
alter table "better_supabase"."qualification_requirements" enable row level security;
revoke all on "better_supabase"."qualification_requirements" from public, anon, authenticated;
grant select on "better_supabase"."qualification_requirements" to authenticated;
grant all on "better_supabase"."qualification_requirements" to service_role;
create policy bsb_qualification_requirements_read on "better_supabase"."qualification_requirements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())));

create table "better_supabase"."qualifications" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "type_id" uuid not null,
  "holder_type" text not null constraint bsb_qualifications_holder_type_check check ("holder_type" in ('member', 'company', 'asset')),
  "holder_id" text not null constraint bsb_qualifications_holder_id_check check (length("holder_id") >= 1 and length("holder_id") <= 200),
  "granted_on" date not null,
  "expires_on" date,
  "revoked_at" timestamptz,
  "revoke_reason" text constraint bsb_qualifications_revoke_reason_check check ("revoke_reason" is null or length("revoke_reason") <= 2000),
  "evidence_attachment_id" uuid references "better_supabase"."attachments" ("id") on delete set null,
  "evidence_note" text constraint bsb_qualifications_evidence_note_check check ("evidence_note" is null or length("evidence_note") <= 4000),
  "source" text not null default 'manual' constraint bsb_qualifications_source_check check ("source" in ('manual', 'course', 'import')),
  -- The record behind a course or import holding, such as the certificate id.
  "source_id" text,
  "granted_by" uuid,
  -- The status notify_expiring_qualifications last reported, so each one
  -- notifies once.
  "notified_status" text constraint bsb_qualifications_notified_status_check check ("notified_status" is null or "notified_status" in ('expiring', 'expired')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_qualifications_check check ("expires_on" is null or "expires_on" >= "granted_on"),
  foreign key ("tenant_id", "type_id") references "better_supabase"."qualification_types" ("tenant_id", "id") on delete cascade
);
create index "qualifications_holder_idx" on "better_supabase"."qualifications" ("tenant_id", "holder_type", "holder_id");
create index "qualifications_type_idx" on "better_supabase"."qualifications" ("tenant_id", "type_id");
create index "qualifications_expiry_idx" on "better_supabase"."qualifications" ("type_id", "expires_on");
create index "qualifications_source_idx" on "better_supabase"."qualifications" ("source", "source_id") where "source_id" is not null;
create index "qualifications_evidence_idx" on "better_supabase"."qualifications" ("evidence_attachment_id") where "evidence_attachment_id" is not null;
alter table "better_supabase"."qualifications" enable row level security;
revoke all on "better_supabase"."qualifications" from public, anon, authenticated;
grant select on "better_supabase"."qualifications" to authenticated;
grant all on "better_supabase"."qualifications" to service_role;
create policy bsb_qualifications_read on "better_supabase"."qualifications"
  for select to authenticated
  using (("holder_type" = 'member' and "holder_id" = (select auth.uid())::text) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))));

-- Creates a qualification type, or changes one (type_id). Without type_id,
-- a type with the same key is updated (and unarchived). valid_for_months
-- sets how long a holding lasts (null: it never expires); course_id grants
-- the type when a member earns that course's certificate.
create or replace function "better_supabase"."upsert_qualification_type"(tenant uuid, key text, name text, holder_types text[], valid_for_months integer default null, evidence_required boolean default false, course_id uuid default null, description text default null, type_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_types"%rowtype;
  v_new boolean;
  v_name text := nullif(trim(upsert_qualification_type.name), '');
  v_holders text[] := array(select distinct h from unnest(upsert_qualification_type.holder_types) h where h is not null order by h);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_qualification_type.tenant, 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if upsert_qualification_type.key is null or upsert_qualification_type.key !~ '^[a-z0-9][a-z0-9_.-]{0,62}$' then
    raise exception 'the key takes lowercase letters, digits, dots, dashes and underscores' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_name is null or length(v_name) > 200 then
    raise exception 'a qualification type needs a name of at most 200 characters' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if cardinality(v_holders) = 0 or not (v_holders <@ array['member', 'company', 'asset']::text[]) then
    raise exception 'holder_types takes member, company, asset' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  
  if upsert_qualification_type.valid_for_months is not null and upsert_qualification_type.valid_for_months not between 1 and 240 then
    raise exception 'valid_for_months is between 1 and 240' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if upsert_qualification_type.course_id is not null and not exists (
    select 1 from "better_supabase"."courses" c
    where c."id" = upsert_qualification_type.course_id
      and c."tenant_id" = upsert_qualification_type.tenant
  ) then
    raise exception 'the course isn''t in this organization' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_type_save"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using upsert_qualification_type.tenant, upsert_qualification_type.key;
    end if;
  end;
  if upsert_qualification_type.type_id is null then
    v_new := not exists (select 1 from "better_supabase"."qualification_types" x where x."tenant_id" = upsert_qualification_type.tenant and x."key" = upsert_qualification_type.key);
    insert into "better_supabase"."qualification_types" ("tenant_id", "key", "name", "description", "holder_types", "valid_for_months", "evidence_required", "course_id")
    values (upsert_qualification_type.tenant, upsert_qualification_type.key, v_name, nullif(trim(upsert_qualification_type.description), ''), v_holders, upsert_qualification_type.valid_for_months, coalesce(upsert_qualification_type.evidence_required, false), upsert_qualification_type.course_id)
    on conflict ("tenant_id", "key") do update set
      "name" = v_name,
      "description" = nullif(trim(upsert_qualification_type.description), ''),
      "holder_types" = v_holders,
      "valid_for_months" = upsert_qualification_type.valid_for_months,
      "evidence_required" = coalesce(upsert_qualification_type.evidence_required, false),
      "course_id" = upsert_qualification_type.course_id,
      "archived_at" = null,
      "updated_at" = now()
    returning * into v_row;
  else
    v_new := false;
    update "better_supabase"."qualification_types" x set
      "key" = upsert_qualification_type.key,
      "name" = v_name,
      "description" = nullif(trim(upsert_qualification_type.description), ''),
      "holder_types" = v_holders,
      "valid_for_months" = upsert_qualification_type.valid_for_months,
      "evidence_required" = coalesce(upsert_qualification_type.evidence_required, false),
      "course_id" = upsert_qualification_type.course_id,
      "archived_at" = null,
      "updated_at" = now()
    where x."id" = upsert_qualification_type.type_id and x."tenant_id" = upsert_qualification_type.tenant
    returning x.* into v_row;
    if not found then
      raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
    end if;
  end if;
  if v_new then
    perform "better_supabase".emit_event(
    'qualification_type.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."id", 'key', v_row."key", 'name', v_row."name"),
    'qualification-types/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/qualifications'
  );
  perform better_supabase.audit_event(
    event_type => 'qualification_type.created',
    category => 'configuration',
    target_type => 'qualification_type',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'Qualification type created',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."id", 'key', v_row."key", 'name', v_row."name")
  );
  else
    perform "better_supabase".emit_event(
    'qualification_type.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."id", 'key', v_row."key", 'name', v_row."name"),
    'qualification-types/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/qualifications'
  );
  perform better_supabase.audit_event(
    event_type => 'qualification_type.updated',
    category => 'configuration',
    target_type => 'qualification_type',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'Qualification type updated',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."id", 'key', v_row."key", 'name', v_row."name")
  );
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_type_save"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_qualification_type"(uuid, text, text, text[], integer, boolean, uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_qualification_type"(uuid, text, text, text[], integer, boolean, uuid, text, uuid) to authenticated, service_role;

-- Archives a type: it takes no new holdings and leaves the gap report, and
-- its holdings stay.
create or replace function "better_supabase"."archive_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualification_types" x where x."id" = archive_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or v_row."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    update "better_supabase"."qualification_types" x set "archived_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    perform "better_supabase".emit_event(
    'qualification_type.archived',
    jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."id", 'key', v_row."key"),
    'qualification-types/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/qualifications'
  );
  perform better_supabase.audit_event(
    event_type => 'qualification_type.archived',
    category => 'configuration',
    target_type => 'qualification_type',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'Qualification type archived',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."id", 'key', v_row."key")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_qualification_type"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_qualification_type"(uuid) to authenticated, service_role;

-- Restores an archived type: it takes new holdings and joins the gap report
-- again.
create or replace function "better_supabase"."restore_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualification_types" x where x."id" = restore_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or v_row."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    update "better_supabase"."qualification_types" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    perform "better_supabase".emit_event(
    'qualification_type.restored',
    jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."id", 'key', v_row."key"),
    'qualification-types/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/qualifications'
  );
  perform better_supabase.audit_event(
    event_type => 'qualification_type.restored',
    category => 'configuration',
    target_type => 'qualification_type',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'Qualification type restored',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."id", 'key', v_row."key")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_qualification_type"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_qualification_type"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_qualification_types"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."name", x."key"), '[]'::jsonb)
  from "better_supabase"."qualification_types" x
  where x."tenant_id" = list_qualification_types.tenant
    and (coalesce(list_qualification_types.include_archived, false) or x."archived_at" is null)
$$;
revoke execute on function "better_supabase"."list_qualification_types"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_qualification_types"(uuid, boolean) to authenticated, service_role;

-- The organization's qualification types as a keyset page, by name (ADR 1077).
-- Row security decides what the caller sees. filters is { state (active,
-- archived), expiry (never, expires), search, sort (name, key), direction,
-- facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_qualification_types"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_qualification_types.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('state', 'expiry') then
      raise exception 'facet is one of state, expiry' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'state' then (case when x."archived_at" is null then 'active' else 'archived' end)::text when 'expiry' then (case when x."valid_for_months" is null then 'never' else 'expires' end)::text end) as v
      from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
      select 1 from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'key') then
    raise exception 'sort is one of name, key' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_qualification_types"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_qualification_types"(uuid, jsonb) to authenticated, service_role;

-- One qualification type by id, or QUALIFICATION_TYPE_NOT_FOUND when it does
-- not exist or row security hides it.
create or replace function "better_supabase"."get_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."qualification_types"%rowtype;
begin
  select * into v_row from "better_supabase"."qualification_types" x where x."id" = get_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_qualification_type"(uuid) from public, anon;
grant execute on function "better_supabase"."get_qualification_type"(uuid) to authenticated, service_role;

-- Says who must hold a type: target_type role (a membership role), team (a
-- team id), job_title (an employee job title, any case), asset_kind (an
-- asset kind), segment (a segment of companies) or holder (one holder id).
create or replace function "better_supabase"."create_qualification_requirement"(type_id uuid, target_type text, target_value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type "better_supabase"."qualification_types"%rowtype;
  v_row "better_supabase"."qualification_requirements"%rowtype;
  v_value text := nullif(trim(create_qualification_requirement.target_value), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_type from "better_supabase"."qualification_types" x where x."id" = create_qualification_requirement.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_type."tenant_id", 'qualifications.read'), false) or v_type."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_type."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if create_qualification_requirement.target_type is null or create_qualification_requirement.target_type not in ('role', 'team', 'job_title', 'asset_kind', 'segment', 'holder') then
    raise exception 'target_type is one of role, team, job_title, asset_kind, segment, holder' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
  end if;
  if v_value is null or length(v_value) > 200 then
    raise exception 'a requirement needs a target value of at most 200 characters' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
  end if;
  if create_qualification_requirement.target_type = 'role' then
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'role requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'team' then
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'team requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
    if not exists (select 1 from "better_supabase"."teams" o where o."id" = better_supabase.try_column_type(v_value, (null::"better_supabase"."teams")."id") and o."tenant_id" = v_type."tenant_id") then
      raise exception 'the team isn''t in this organization' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'job_title' then
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'job_title requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'asset_kind' then
    if not ('asset' = any(v_type."holder_types")) then
      raise exception 'asset_kind requirements apply to asset holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'segment' then
    if not ('company' = any(v_type."holder_types")) then
      raise exception 'segment requirements apply to company holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
    if not exists (select 1 from "better_supabase"."segments" o where o."id" = better_supabase.try_column_type(v_value, (null::"better_supabase"."segments")."id") and o."tenant_id" = v_type."tenant_id") then
      raise exception 'the segment isn''t in this organization' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  insert into "better_supabase"."qualification_requirements" ("tenant_id", "type_id", "target_type", "target_value")
  values (v_type."tenant_id", v_type."id", create_qualification_requirement.target_type, v_value)
  on conflict ("type_id", "target_type", "target_value") do nothing;
  select * into v_row from "better_supabase"."qualification_requirements" x
  where x."type_id" = v_type."id" and x."target_type" = create_qualification_requirement.target_type and x."target_value" = v_value;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'targetType', v_row."target_type", 'targetValue', v_row."target_value", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."create_qualification_requirement"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."create_qualification_requirement"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."delete_qualification_requirement"(requirement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_requirements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualification_requirements" x where x."id" = delete_qualification_requirement.requirement_id;
  if not found then
    raise exception 'requirement not found' using errcode = 'P0002', hint = 'QUALIFICATION_REQUIREMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or v_row."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'requirement not found' using errcode = 'P0002', hint = 'QUALIFICATION_REQUIREMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  delete from "better_supabase"."qualification_requirements" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'targetType', v_row."target_type", 'targetValue', v_row."target_value", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."delete_qualification_requirement"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_qualification_requirement"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_qualification_requirements"(type_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'qualificationTypeId', x."type_id", 'targetType', x."target_type", 'targetValue', x."target_value", 'createdAt', x."created_at") order by x."target_type", x."target_value"), '[]'::jsonb)
  from "better_supabase"."qualification_requirements" x
  where x."type_id" = list_qualification_requirements.type_id
$$;
revoke execute on function "better_supabase"."list_qualification_requirements"(uuid) from public, anon;
grant execute on function "better_supabase"."list_qualification_requirements"(uuid) to authenticated, service_role;

-- Grants a qualification to a holder (a member's user id, a company id or
-- an asset id). The holding expires valid_for_months after granted_on;
-- earlier holdings of the same type stay as history.

create or replace function "better_supabase"."grant_qualification"(tenant uuid, type_key text, holder_type text, holder_id text, granted_on date default current_date, evidence_attachment_id uuid default null, evidence_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type "better_supabase"."qualification_types"%rowtype;
  v_row "better_supabase"."qualifications"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', grant_qualification.tenant, 'qualifications.grant'), false)) then
    raise exception 'not allowed to grant qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select * into v_type from "better_supabase"."qualification_types" x
  where x."tenant_id" = grant_qualification.tenant and x."key" = grant_qualification.type_key and x."archived_at" is null;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if grant_qualification.holder_type is null or not (grant_qualification.holder_type = any(v_type."holder_types")) then
    raise exception 'the type doesn''t apply to this holder type' using errcode = '22023', hint = 'QUALIFICATION_HOLDER_INVALID';
  end if;
  if grant_qualification.holder_id is null or not (case grant_qualification.holder_type
      when 'member' then exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_type."tenant_id" and m."user_id"::text = grant_qualification.holder_id and m."disabled_at" is null)
      when 'company' then exists (select 1 from "better_supabase"."companies" c where c."tenant_id" = v_type."tenant_id" and c."id"::text = grant_qualification.holder_id and c."archived_at" is null and c."merged_into" is null)
      when 'asset' then exists (select 1 from "better_supabase"."assets" a where a."tenant_id" = v_type."tenant_id" and a."id"::text = grant_qualification.holder_id)
      else false
    end) then
    raise exception 'the holder isn''t in this organization' using errcode = '22023', hint = 'QUALIFICATION_HOLDER_INVALID';
  end if;
  if grant_qualification.granted_on is null then
    raise exception 'granted_on is required' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  if v_type."evidence_required" and grant_qualification.evidence_attachment_id is null and nullif(trim(grant_qualification.evidence_note), '') is null then
    raise exception 'this qualification type needs evidence' using errcode = '22023', hint = 'QUALIFICATION_EVIDENCE_REQUIRED';
  end if;
  if grant_qualification.evidence_attachment_id is not null and not exists (
    select 1 from "better_supabase"."attachments" a
    where a."id" = grant_qualification.evidence_attachment_id
      and a."tenant_id" = v_type."tenant_id"
  ) then
    raise exception 'the attachment isn''t a file in this organization' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_grant"(uuid, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text)', v_hook::oid::regproc)
        using v_type."id", grant_qualification.holder_type, grant_qualification.holder_id;
    end if;
  end;
  insert into "better_supabase"."qualifications" ("tenant_id", "type_id", "holder_type", "holder_id", "granted_on", "expires_on", "evidence_attachment_id", "evidence_note", "source", "granted_by")
  values (v_type."tenant_id", v_type."id", grant_qualification.holder_type, grant_qualification.holder_id, grant_qualification.granted_on, case when v_type."valid_for_months" is null then null else (grant_qualification.granted_on + make_interval(months => v_type."valid_for_months"))::date end, grant_qualification.evidence_attachment_id, nullif(trim(grant_qualification.evidence_note), ''), 'manual', (select auth.uid()))
  returning * into v_row;
  perform "better_supabase".emit_event(
    'qualification.granted',
    jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationId', v_row."id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'grantedOn', v_row."granted_on", 'expiresOn', v_row."expires_on", 'source', v_row."source"),
    'qualifications/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/qualifications'
  );
  perform better_supabase.audit_event(
    event_type => 'qualification.granted',
    category => 'data',
    target_type => 'qualification',
    record_id => v_row."id"::text,
    target_label => v_type."name",
    summary => 'Qualification granted',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationId', v_row."id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'grantedOn', v_row."granted_on", 'expiresOn', v_row."expires_on", 'source', v_row."source")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_grant"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'typeName', v_type."name", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'grantedOn', v_row."granted_on", 'expiresOn', v_row."expires_on", 'revokedAt', v_row."revoked_at", 'revokeReason', v_row."revoke_reason", 'evidenceAttachmentId', v_row."evidence_attachment_id", 'evidenceNote', v_row."evidence_note", 'source', v_row."source", 'sourceId', v_row."source_id", 'grantedBy', v_row."granted_by", 'status', case
    when v_row."revoked_at" is not null then 'revoked'
    when v_row."expires_on" is not null and v_row."expires_on" < current_date then 'expired'
    when v_row."expires_on" is not null and v_row."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."grant_qualification"(uuid, text, text, text, date, uuid, text) from public, anon;
grant execute on function "better_supabase"."grant_qualification"(uuid, text, text, text, date, uuid, text) to authenticated, service_role;

-- Revokes a holding. Revoking one already revoked changes nothing.
create or replace function "better_supabase"."revoke_qualification"(qualification_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualifications"%rowtype;
  v_type "better_supabase"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualifications" x where x."id" = revoke_qualification.qualification_id;
  if not found then
    raise exception 'qualification not found' using errcode = 'P0002', hint = 'QUALIFICATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or coalesce(v_row."holder_type" = 'member' and v_row."holder_id" = (select auth.uid())::text, false))) then
    raise exception 'qualification not found' using errcode = 'P0002', hint = 'QUALIFICATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.grant'), false)) then
    raise exception 'not allowed to revoke qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select * into v_type from "better_supabase"."qualification_types" x where x."id" = v_row."type_id";
  if v_row."revoked_at" is null then
    declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_revoke"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
    update "better_supabase"."qualifications" x set "revoked_at" = now(), "revoke_reason" = left(nullif(trim(revoke_qualification.reason), ''), 2000), "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    perform "better_supabase".emit_event(
    'qualification.revoked',
    jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationId', v_row."id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'reason', nullif(trim(revoke_qualification.reason), '')),
    'qualifications/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/qualifications'
  );
  perform better_supabase.audit_event(
    event_type => 'qualification.revoked',
    category => 'data',
    target_type => 'qualification',
    record_id => v_row."id"::text,
    target_label => v_type."name",
    summary => 'Qualification revoked',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationId', v_row."id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'reason', nullif(trim(revoke_qualification.reason), ''))
  );
    declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_revoke"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'typeName', v_type."name", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'grantedOn', v_row."granted_on", 'expiresOn', v_row."expires_on", 'revokedAt', v_row."revoked_at", 'revokeReason', v_row."revoke_reason", 'evidenceAttachmentId', v_row."evidence_attachment_id", 'evidenceNote', v_row."evidence_note", 'source', v_row."source", 'sourceId', v_row."source_id", 'grantedBy', v_row."granted_by", 'status', case
    when v_row."revoked_at" is not null then 'revoked'
    when v_row."expires_on" is not null and v_row."expires_on" < current_date then 'expired'
    when v_row."expires_on" is not null and v_row."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."revoke_qualification"(uuid, text) from public, anon;
grant execute on function "better_supabase"."revoke_qualification"(uuid, text) to authenticated, service_role;

-- The holdings of one holder the caller may read, newest first, with each
-- one's status: valid, expiring, expired or revoked.
create or replace function "better_supabase"."qualifications_of"(holder_type text, holder_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'qualificationTypeId', x."type_id", 'typeKey', y."key", 'typeName', y."name", 'holderType', x."holder_type", 'holderId', x."holder_id", 'grantedOn', x."granted_on", 'expiresOn', x."expires_on", 'revokedAt', x."revoked_at", 'revokeReason', x."revoke_reason", 'evidenceAttachmentId', x."evidence_attachment_id", 'evidenceNote', x."evidence_note", 'source', x."source", 'sourceId', x."source_id", 'grantedBy', x."granted_by", 'status', case
    when x."revoked_at" is not null then 'revoked'
    when x."expires_on" is not null and x."expires_on" < current_date then 'expired'
    when x."expires_on" is not null and x."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."granted_on" desc, y."name"), '[]'::jsonb)
  from "better_supabase"."qualifications" x
  join "better_supabase"."qualification_types" y on y."id" = x."type_id"
  where x."holder_type" = qualifications_of.holder_type and x."holder_id" = qualifications_of.holder_id
$$;
revoke execute on function "better_supabase"."qualifications_of"(text, text) from public, anon;
grant execute on function "better_supabase"."qualifications_of"(text, text) to authenticated, service_role;

-- The gaps of one holder type: each (holder, type) a requirement asks for
-- and the holder doesn't hold validly, as missing, expired or expiring.
-- filters takes typeKey, teamId (members of a team), status and holderId.
-- Members may read their own gaps (holderId is their user id).
create or replace function "better_supabase"."qualification_gaps"(tenant uuid, holder_type text default 'member', filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_filters jsonb := coalesce(qualification_gaps.filters, '{}'::jsonb);
  v_holder text := nullif(v_filters ->> 'holderId', '');
  v_team text := nullif(v_filters ->> 'teamId', '');
  v_type_key text := nullif(v_filters ->> 'typeKey', '');
  v_status text := nullif(v_filters ->> 'status', '');
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', qualification_gaps.tenant, 'qualifications.read'), false)
    or (qualification_gaps.holder_type = 'member' and v_holder is not null and v_holder = (select auth.uid())::text and exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = qualification_gaps.tenant and mm."user_id" = (select auth.uid()) and mm."disabled_at" is null))) then
    raise exception 'not allowed to read qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_status is not null and v_status not in ('missing', 'expired', 'expiring') then
    raise exception 'status is missing, expired or expiring' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  with holders as (
      select h.id, coalesce((select e."name" from "better_supabase"."employees" e where e."tenant_id" = qualification_gaps.tenant and e."user_id"::text = h.id limit 1), (select u.email::text from auth.users u where u.id::text = h.id), h.id) as title from (select ms."user_id"::text as id from "better_supabase"."memberships" ms where ms."organization_id" = qualification_gaps.tenant and ms."disabled_at" is null) h where qualification_gaps.holder_type = 'member'
      union all
      select h.id, coalesce((select c."name"::text from "better_supabase"."companies" c where c."id"::text = h.id), h.id) as title from (select cs."id"::text as id from "better_supabase"."companies" cs where cs."tenant_id" = qualification_gaps.tenant and cs."archived_at" is null and cs."merged_into" is null) h where qualification_gaps.holder_type = 'company'
      union all
      select h.id, coalesce((select a."name"::text from "better_supabase"."assets" a where a."id"::text = h.id), h.id) as title from (select s."id"::text as id from "better_supabase"."assets" s where s."tenant_id" = qualification_gaps.tenant and s."retired_at" is null) h where qualification_gaps.holder_type = 'asset'
  ), required as (
    select distinct h.id as holder_id, h.title, y."id" as type_id, y."key" as type_key, y."name" as type_name
    from holders h
    join "better_supabase"."qualification_types" y on y."tenant_id" = qualification_gaps.tenant and y."archived_at" is null and qualification_gaps.holder_type = any(y."holder_types")
      and (v_type_key is null or y."key" = v_type_key)
    join "better_supabase"."qualification_requirements" rq on rq."type_id" = y."id"
    where (v_holder is null or h.id = v_holder) and (v_team is null or (qualification_gaps.holder_type = 'member' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id" = better_supabase.try_column_type(v_team, (null::"better_supabase"."team_members")."team_id") and tm."user_id"::text = h.id)))
      and case rq."target_type"::text
        when 'holder' then rq."target_value" = h.id
        when 'role' then qualification_gaps.holder_type = 'member' and exists (select 1 from "better_supabase"."memberships" m2 where m2."organization_id" = qualification_gaps.tenant and m2."user_id"::text = h.id and m2."role"::text = rq."target_value" and m2."disabled_at" is null)
        when 'team' then qualification_gaps.holder_type = 'member' and exists (select 1 from "better_supabase"."team_members" tq where tq."team_id"::text = rq."target_value" and tq."user_id"::text = h.id)
        when 'job_title' then qualification_gaps.holder_type = 'member' and exists (select 1 from "better_supabase"."employees" eq where eq."tenant_id" = qualification_gaps.tenant and eq."user_id"::text = h.id and lower(eq."job_title") = lower(rq."target_value"))
        when 'asset_kind' then qualification_gaps.holder_type = 'asset' and exists (select 1 from "better_supabase"."assets" aq where aq."id"::text = h.id and aq."kind"::text = rq."target_value")
        when 'segment' then qualification_gaps.holder_type = 'company' and exists (select 1 from "better_supabase"."segment_members" sq where sq."segment_id"::text = rq."target_value" and sq."subject_id"::text = h.id)
        else false
      end
  ), rated as (
    select rq.*, s.valid_until from required rq
    left join lateral (
      select max(coalesce(x."expires_on", 'infinity'::date)) as valid_until
      from "better_supabase"."qualifications" x
      where x."type_id" = rq.type_id and x."holder_type" = qualification_gaps.holder_type and x."holder_id" = rq.holder_id
        and x."revoked_at" is null and x."granted_on" <= current_date
    ) s on true
  ), gaps as (
    select rt.*, case
      when rt.valid_until is null then 'missing'
      when rt.valid_until < current_date then 'expired'
      when rt.valid_until <= current_date + 30 then 'expiring'
    end as status
    from rated rt
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'holderType', qualification_gaps.holder_type,
    'holderId', g.holder_id,
    'holderTitle', g.title,
    'typeKey', g.type_key,
    'typeName', g.type_name,
    'status', g.status,
    'expiresOn', case when g.status = 'missing' then null else g.valid_until end
  ) order by g.title, g.holder_id, g.type_name), '[]'::jsonb)
  into v_result
  from gaps g
  where g.status is not null and (v_status is null or g.status = v_status);
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."qualification_gaps"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."qualification_gaps"(uuid, text, jsonb) to authenticated, service_role;

-- The ids of the holders of one type that hold it validly on on_date, for
-- shift planning and party roles. Members of the organization may call it.
create or replace function "better_supabase"."qualified_holders"(tenant uuid, type_key text, holder_type text default 'member', on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_on date := coalesce(qualified_holders.on_date, current_date);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', qualified_holders.tenant, 'qualifications.read'), false) or exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = qualified_holders.tenant and mm."user_id" = (select auth.uid()) and mm."disabled_at" is null)) then
    raise exception 'not allowed to read qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(distinct x."holder_id" order by x."holder_id"), '[]'::jsonb)
  into v_result
  from "better_supabase"."qualifications" x
  join "better_supabase"."qualification_types" y on y."id" = x."type_id"
  where y."tenant_id" = qualified_holders.tenant and y."key" = qualified_holders.type_key
    and x."holder_type" = qualified_holders.holder_type
    and x."granted_on" <= v_on
    and (x."expires_on" is null or x."expires_on" >= v_on)
    and (x."revoked_at" is null or x."revoked_at"::date > v_on)
    and case x."holder_type"
      when 'member' then exists (select 1 from "better_supabase"."memberships" mh where mh."organization_id" = qualified_holders.tenant and mh."user_id"::text = x."holder_id" and mh."disabled_at" is null)
      when 'company' then exists (select 1 from "better_supabase"."companies" c where c."tenant_id" = qualified_holders.tenant and c."id"::text = x."holder_id" and c."archived_at" is null and c."merged_into" is null)
      when 'asset' then exists (select 1 from "better_supabase"."assets" a where a."tenant_id" = qualified_holders.tenant and a."id"::text = x."holder_id")
      else false
    end;
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."qualified_holders"(uuid, text, text, date) from public, anon;
grant execute on function "better_supabase"."qualified_holders"(uuid, text, text, date) to authenticated, service_role;

-- Reports each holding that entered the renewal window (30 days) or
-- expired without a newer holding of the type, once per holding and status.
-- Returns how many it reported. Run it daily from a job.
create or replace function "better_supabase"."notify_expiring_qualifications"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."qualifications"%rowtype;
  v_type "better_supabase"."qualification_types"%rowtype;
  v_status text;
  v_count integer := 0;
  v_claims text;
begin
  for v_row in
    select x.* from "better_supabase"."qualifications" x
    where x."revoked_at" is null and x."expires_on" is not null
      and x."expires_on" <= current_date + 30
      and x."notified_status" is distinct from (case when x."expires_on" < current_date then 'expired' else 'expiring' end)
      and not exists (
        select 1 from "better_supabase"."qualifications" n
        where n."type_id" = x."type_id" and n."holder_type" = x."holder_type" and n."holder_id" = x."holder_id"
          and n."id" <> x."id" and n."revoked_at" is null
          and (n."expires_on" is null or n."expires_on" > x."expires_on")
      )
    order by x."expires_on"
    for update of x skip locked
  loop
    v_status := case when v_row."expires_on" < current_date then 'expired' else 'expiring' end;
    select * into v_type from "better_supabase"."qualification_types" y where y."id" = v_row."type_id";
    if v_status = 'expired' then
      perform "better_supabase".emit_event(
    'qualification.expired',
    jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationId', v_row."id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'expiresOn', v_row."expires_on"),
    'qualifications/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/qualifications'
  );
    else
      perform "better_supabase".emit_event(
    'qualification.expiry_warned',
    jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationId', v_row."id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'expiresOn', v_row."expires_on"),
    'qualifications/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/qualifications'
  );
    end if;
    if better_supabase.import_run() is null then
      v_claims := current_setting('request.jwt.claims', true);
      perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
      perform "better_supabase"."notify"(jsonb_build_object(
        'type', 'qualification.' || v_status,
        'tenant', v_row."tenant_id",
        'actor', null,
        'subject_type', 'qualification_type',
        'subject_id', v_type."id"::text,
        'summary', v_type."name",
        'recipients', case when v_row."holder_type" = 'member' then jsonb_build_array(v_row."holder_id") else (select coalesce(jsonb_agg(mn."user_id"), '[]'::jsonb) from "better_supabase"."memberships" mn where mn."organization_id" = v_row."tenant_id" and mn."disabled_at" is null and coalesce(better_supabase.can_user(mn."user_id", 'tenant', v_row."tenant_id", 'qualifications.manage'), false)) end,
        'key', 'qualification.' || v_status || ':' || v_row."id"::text,
        'data', jsonb_build_object('qualificationId', v_row."id", 'typeKey', v_type."key", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'expiresOn', v_row."expires_on")
      ));
      perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
    end if;
    update "better_supabase"."qualifications" x set "notified_status" = v_status where x."id" = v_row."id";
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."notify_expiring_qualifications"() from public, anon, authenticated;
grant execute on function "better_supabase"."notify_expiring_qualifications"() to service_role;

-- Grants each type that names the course when a member earns its
-- certificate (source course, expiring with the type or the certificate),
-- and revokes those holdings when the certificate is revoked.
create or replace function "better_supabase"."qualification_course_certificate"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_type "better_supabase"."qualification_types"%rowtype;
  v_row "better_supabase"."qualifications"%rowtype;
  v_on date;
begin
  if tg_op = 'INSERT' then
    if new."revoked_at" is not null then
      return null;
    end if;
    v_on := coalesce(new."issued_at", now())::date;
    for v_type in
      select * from "better_supabase"."qualification_types" y
      where y."tenant_id" = new."tenant_id" and y."course_id" = new."course_id"
        and y."archived_at" is null and 'member' = any(y."holder_types")
    loop
      if not exists (select 1 from "better_supabase"."qualifications" x where x."type_id" = v_type."id" and x."source" = 'course' and x."source_id" = new."id"::text) then
        insert into "better_supabase"."qualifications" ("tenant_id", "type_id", "holder_type", "holder_id", "granted_on", "expires_on", "source", "source_id")
        values (new."tenant_id", v_type."id", 'member', new."user_id"::text, v_on, greatest(v_on, coalesce(case when v_type."valid_for_months" is null then null else (v_on + make_interval(months => v_type."valid_for_months"))::date end, new."expires_at"::date)), 'course', new."id"::text)
        returning * into v_row;
        perform "better_supabase".emit_event(
    'qualification.granted',
    jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationId', v_row."id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'grantedOn', v_row."granted_on", 'expiresOn', v_row."expires_on", 'source', v_row."source"),
    'qualifications/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/qualifications'
  );
  perform better_supabase.audit_event(
    event_type => 'qualification.granted',
    category => 'data',
    target_type => 'qualification',
    record_id => v_row."id"::text,
    target_label => v_type."name",
    summary => 'Qualification granted from a course certificate',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationId', v_row."id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'grantedOn', v_row."granted_on", 'expiresOn', v_row."expires_on", 'source', v_row."source")
  );
      end if;
    end loop;
  elsif new."revoked_at" is not null and old."revoked_at" is null then
    for v_row in
      update "better_supabase"."qualifications" x set "revoked_at" = now(), "revoke_reason" = 'The course certificate was revoked', "updated_at" = now()
      where x."source" = 'course' and x."source_id" = new."id"::text and x."revoked_at" is null
      returning x.*
    loop
      select * into v_type from "better_supabase"."qualification_types" y where y."id" = v_row."type_id";
      perform "better_supabase".emit_event(
    'qualification.revoked',
    jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationId', v_row."id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'reason', 'The course certificate was revoked'),
    'qualifications/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/qualifications'
  );
  perform better_supabase.audit_event(
    event_type => 'qualification.revoked',
    category => 'data',
    target_type => 'qualification',
    record_id => v_row."id"::text,
    target_label => v_type."name",
    summary => 'Qualification revoked with its course certificate',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'qualificationId', v_row."id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'reason', 'The course certificate was revoked')
  );
    end loop;
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."qualification_course_certificate"() from public, anon, authenticated;
create trigger "bsb_qualification_course_certificate"
after insert or update of "revoked_at" on "better_supabase"."course_certificates"
for each row execute function "better_supabase"."qualification_course_certificate"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."qualification_types" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."qualification_types" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."qualification_types" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."qualification_types" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."qualification_requirements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."qualification_requirements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."qualification_requirements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."qualification_requirements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."qualifications" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("holder_type" = 'member' and "holder_id" = (select auth.uid())::text) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."qualifications" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."qualifications" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."qualifications" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."qualification_types"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."qualifications"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.qualifications deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"qualification","event_prefix":"qualification"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.qualification_types deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"qualification_type","event_prefix":"qualification_type","archive_column":"archived_at"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.qualification_requirements deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"qualification_requirement","event_prefix":"qualification_requirement"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_143_qualifications.sql
-- better-supabase module: qualifications
-- @bsb-block-data qualifications
-- @bsb-hash sha256:1f1ceefd448a88336e3ab139e2cfc3cbc37f1aa636a3352e739a57f2a75c507c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('qualifications', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_143_qualifications.sql
-- better-supabase module: qualifications
-- @bsb-block qualifications@1 managed
-- @bsb-hash sha256:c76af8b6384eff088522a6386cf01200af7db095de22a77bd043fb7d3cbf9d40
-- Qualification types (certifications, licences, skills) with a validity in months and optional evidence, requirements naming who must hold them (a role, a team, a job title, an asset kind, a segment or one holder), holdings of members, companies and assets that expire, a gap report, the holders qualified on a date, expiry notifications, and holdings granted from course certificates.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Qualifications: types of certification, licence or skill, who must hold
-- them (requirements), and the holdings of members, companies and assets
-- with their expiry.

create table "app_private"."qualification_types" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_qualification_types_key_check check ("key" ~ '^[a-z0-9][a-z0-9_.-]{0,62}$'),
  "name" text not null constraint bsb_qualification_types_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_qualification_types_description_check check ("description" is null or length("description") <= 4000),
  -- The holders the type applies to: member, company or asset.
  "holder_types" text[] not null constraint bsb_qualification_types_holder_types_check check (cardinality("holder_types") > 0),
  -- A holding expires this many months after it is granted; null never expires.
  "valid_for_months" integer constraint bsb_qualification_types_valid_for_months_check check ("valid_for_months" is null or "valid_for_months" >= 1 and "valid_for_months" <= 240),
  "evidence_required" boolean not null default false,
  "course_id" uuid,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key"),
  unique ("tenant_id", "id")
);
create index "qualification_types_course_idx" on "app_private"."qualification_types" ("course_id") where "course_id" is not null;
alter table "app_private"."qualification_types" enable row level security;
revoke all on "app_private"."qualification_types" from public, anon, authenticated;
grant select on "app_private"."qualification_types" to authenticated;
grant all on "app_private"."qualification_types" to service_role;
create policy bsb_qualification_types_read on "app_private"."qualification_types"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())));

create table "app_private"."qualification_requirements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "type_id" uuid not null,
  -- Who must hold the type: a role, a team, a job title, an asset kind, a
  -- segment of companies, or one holder.
  "target_type" text not null constraint bsb_qualification_requirements_target_type_check check ("target_type" in ('role', 'team', 'job_title', 'asset_kind', 'segment', 'holder')),
  "target_value" text not null constraint bsb_qualification_requirements_target_value_check check (length("target_value") >= 1 and length("target_value") <= 200),
  "created_at" timestamptz not null default now(),
  unique ("type_id", "target_type", "target_value"),
  foreign key ("tenant_id", "type_id") references "app_private"."qualification_types" ("tenant_id", "id") on delete cascade
);
create index "qualification_requirements_tenant_idx" on "app_private"."qualification_requirements" ("tenant_id", "type_id");
alter table "app_private"."qualification_requirements" enable row level security;
revoke all on "app_private"."qualification_requirements" from public, anon, authenticated;
grant select on "app_private"."qualification_requirements" to authenticated;
grant all on "app_private"."qualification_requirements" to service_role;
create policy bsb_qualification_requirements_read on "app_private"."qualification_requirements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())));

create table "app_private"."qualifications" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "type_id" uuid not null,
  "holder_type" text not null constraint bsb_qualifications_holder_type_check check ("holder_type" in ('member', 'company', 'asset')),
  "holder_id" text not null constraint bsb_qualifications_holder_id_check check (length("holder_id") >= 1 and length("holder_id") <= 200),
  "granted_on" date not null,
  "expires_on" date,
  "revoked_at" timestamptz,
  "revoke_reason" text constraint bsb_qualifications_revoke_reason_check check ("revoke_reason" is null or length("revoke_reason") <= 2000),
  "evidence_attachment_id" uuid,
  "evidence_note" text constraint bsb_qualifications_evidence_note_check check ("evidence_note" is null or length("evidence_note") <= 4000),
  "source" text not null default 'manual' constraint bsb_qualifications_source_check check ("source" in ('manual', 'course', 'import')),
  -- The record behind a course or import holding, such as the certificate id.
  "source_id" text,
  "granted_by" uuid,
  -- The status notify_expiring_qualifications last reported, so each one
  -- notifies once.
  "notified_status" text constraint bsb_qualifications_notified_status_check check ("notified_status" is null or "notified_status" in ('expiring', 'expired')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_qualifications_check check ("expires_on" is null or "expires_on" >= "granted_on"),
  foreign key ("tenant_id", "type_id") references "app_private"."qualification_types" ("tenant_id", "id") on delete cascade
);
create index "qualifications_holder_idx" on "app_private"."qualifications" ("tenant_id", "holder_type", "holder_id");
create index "qualifications_type_idx" on "app_private"."qualifications" ("tenant_id", "type_id");
create index "qualifications_expiry_idx" on "app_private"."qualifications" ("type_id", "expires_on");
create index "qualifications_source_idx" on "app_private"."qualifications" ("source", "source_id") where "source_id" is not null;
alter table "app_private"."qualifications" enable row level security;
revoke all on "app_private"."qualifications" from public, anon, authenticated;
grant select on "app_private"."qualifications" to authenticated;
grant all on "app_private"."qualifications" to service_role;
create policy bsb_qualifications_read on "app_private"."qualifications"
  for select to authenticated
  using (("holder_type" = 'member' and "holder_id" = (select auth.uid())::text) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))));

-- Creates a qualification type, or changes one (type_id). Without type_id,
-- a type with the same key is updated (and unarchived). valid_for_months
-- sets how long a holding lasts (null: it never expires); course_id grants
-- the type when a member earns that course's certificate.
create or replace function "app_private"."upsert_qualification_type"(tenant uuid, key text, name text, holder_types text[], valid_for_months integer default null, evidence_required boolean default false, course_id uuid default null, description text default null, type_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."qualification_types"%rowtype;
  v_new boolean;
  v_name text := nullif(trim(upsert_qualification_type.name), '');
  v_holders text[] := array(select distinct h from unnest(upsert_qualification_type.holder_types) h where h is not null order by h);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_qualification_type.tenant, 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if upsert_qualification_type.key is null or upsert_qualification_type.key !~ '^[a-z0-9][a-z0-9_.-]{0,62}$' then
    raise exception 'the key takes lowercase letters, digits, dots, dashes and underscores' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_name is null or length(v_name) > 200 then
    raise exception 'a qualification type needs a name of at most 200 characters' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if cardinality(v_holders) = 0 or not (v_holders <@ array['member', 'company', 'asset']::text[]) then
    raise exception 'holder_types takes member, company, asset' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if 'company' = any(v_holders) then
    raise exception 'company holders need the contacts block' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if 'asset' = any(v_holders) then
    raise exception 'asset holders need the assets block' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if upsert_qualification_type.valid_for_months is not null and upsert_qualification_type.valid_for_months not between 1 and 240 then
    raise exception 'valid_for_months is between 1 and 240' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if upsert_qualification_type.course_id is not null then
    raise exception 'course_id needs the courses block' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_type_save"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using upsert_qualification_type.tenant, upsert_qualification_type.key;
    end if;
  end;
  if upsert_qualification_type.type_id is null then
    v_new := not exists (select 1 from "app_private"."qualification_types" x where x."tenant_id" = upsert_qualification_type.tenant and x."key" = upsert_qualification_type.key);
    insert into "app_private"."qualification_types" ("tenant_id", "key", "name", "description", "holder_types", "valid_for_months", "evidence_required", "course_id")
    values (upsert_qualification_type.tenant, upsert_qualification_type.key, v_name, nullif(trim(upsert_qualification_type.description), ''), v_holders, upsert_qualification_type.valid_for_months, coalesce(upsert_qualification_type.evidence_required, false), upsert_qualification_type.course_id)
    on conflict ("tenant_id", "key") do update set
      "name" = v_name,
      "description" = nullif(trim(upsert_qualification_type.description), ''),
      "holder_types" = v_holders,
      "valid_for_months" = upsert_qualification_type.valid_for_months,
      "evidence_required" = coalesce(upsert_qualification_type.evidence_required, false),
      "course_id" = upsert_qualification_type.course_id,
      "archived_at" = null,
      "updated_at" = now()
    returning * into v_row;
  else
    v_new := false;
    update "app_private"."qualification_types" x set
      "key" = upsert_qualification_type.key,
      "name" = v_name,
      "description" = nullif(trim(upsert_qualification_type.description), ''),
      "holder_types" = v_holders,
      "valid_for_months" = upsert_qualification_type.valid_for_months,
      "evidence_required" = coalesce(upsert_qualification_type.evidence_required, false),
      "course_id" = upsert_qualification_type.course_id,
      "archived_at" = null,
      "updated_at" = now()
    where x."id" = upsert_qualification_type.type_id and x."tenant_id" = upsert_qualification_type.tenant
    returning x.* into v_row;
    if not found then
      raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
    end if;
  end if;
  if v_new then
    null;
  else
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_type_save"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."upsert_qualification_type"(uuid, text, text, text[], integer, boolean, uuid, text, uuid) from public, anon;
grant execute on function "app_private"."upsert_qualification_type"(uuid, text, text, text[], integer, boolean, uuid, text, uuid) to authenticated, service_role;

-- Archives a type: it takes no new holdings and leaves the gap report, and
-- its holdings stay.
create or replace function "app_private"."archive_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."qualification_types" x where x."id" = archive_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or v_row."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    update "app_private"."qualification_types" x set "archived_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."archive_qualification_type"(uuid) from public, anon;
grant execute on function "app_private"."archive_qualification_type"(uuid) to authenticated, service_role;

-- Restores an archived type: it takes new holdings and joins the gap report
-- again.
create or replace function "app_private"."restore_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."qualification_types" x where x."id" = restore_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or v_row."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    update "app_private"."qualification_types" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."restore_qualification_type"(uuid) from public, anon;
grant execute on function "app_private"."restore_qualification_type"(uuid) to authenticated, service_role;

create or replace function "app_private"."list_qualification_types"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."name", x."key"), '[]'::jsonb)
  from "app_private"."qualification_types" x
  where x."tenant_id" = list_qualification_types.tenant
    and (coalesce(list_qualification_types.include_archived, false) or x."archived_at" is null)
$$;
revoke execute on function "app_private"."list_qualification_types"(uuid, boolean) from public, anon;
grant execute on function "app_private"."list_qualification_types"(uuid, boolean) to authenticated, service_role;

-- The organization's qualification types as a keyset page, by name (ADR 1077).
-- Row security decides what the caller sees. filters is { state (active,
-- archived), expiry (never, expires), search, sort (name, key), direction,
-- facet, count, limit, after, paged, total, totalCap }.
create or replace function "app_private"."page_qualification_types"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_qualification_types.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('state', 'expiry') then
      raise exception 'facet is one of state, expiry' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'state' then (case when x."archived_at" is null then 'active' else 'archived' end)::text when 'expiry' then (case when x."valid_for_months" is null then 'never' else 'expires' end)::text end) as v
      from "app_private"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
      select 1 from "app_private"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'key') then
    raise exception 'sort is one of name, key' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_qualification_types"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_qualification_types"(uuid, jsonb) to authenticated, service_role;

-- One qualification type by id, or QUALIFICATION_TYPE_NOT_FOUND when it does
-- not exist or row security hides it.
create or replace function "app_private"."get_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "app_private"."qualification_types"%rowtype;
begin
  select * into v_row from "app_private"."qualification_types" x where x."id" = get_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."get_qualification_type"(uuid) from public, anon;
grant execute on function "app_private"."get_qualification_type"(uuid) to authenticated, service_role;

-- Says who must hold a type: target_type role (a membership role), team (a
-- team id), job_title (an employee job title, any case), asset_kind (an
-- asset kind), segment (a segment of companies) or holder (one holder id).
create or replace function "app_private"."create_qualification_requirement"(type_id uuid, target_type text, target_value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type "app_private"."qualification_types"%rowtype;
  v_row "app_private"."qualification_requirements"%rowtype;
  v_value text := nullif(trim(create_qualification_requirement.target_value), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_type from "app_private"."qualification_types" x where x."id" = create_qualification_requirement.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_type."tenant_id", 'qualifications.read'), false) or v_type."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_type."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if create_qualification_requirement.target_type is null or create_qualification_requirement.target_type not in ('role', 'team', 'job_title', 'asset_kind', 'segment', 'holder') then
    raise exception 'target_type is one of role, team, job_title, asset_kind, segment, holder' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
  end if;
  if v_value is null or length(v_value) > 200 then
    raise exception 'a requirement needs a target value of at most 200 characters' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
  end if;
  if create_qualification_requirement.target_type = 'role' then
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'role requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'team' then
    raise exception 'team requirements need the teams block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'team requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'job_title' then
    raise exception 'job_title requirements need the employees block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'job_title requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'asset_kind' then
    raise exception 'asset_kind requirements need the assets block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('asset' = any(v_type."holder_types")) then
      raise exception 'asset_kind requirements apply to asset holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'segment' then
    raise exception 'segment requirements need the segments block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('company' = any(v_type."holder_types")) then
      raise exception 'segment requirements apply to company holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  insert into "app_private"."qualification_requirements" ("tenant_id", "type_id", "target_type", "target_value")
  values (v_type."tenant_id", v_type."id", create_qualification_requirement.target_type, v_value)
  on conflict ("type_id", "target_type", "target_value") do nothing;
  select * into v_row from "app_private"."qualification_requirements" x
  where x."type_id" = v_type."id" and x."target_type" = create_qualification_requirement.target_type and x."target_value" = v_value;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'targetType', v_row."target_type", 'targetValue', v_row."target_value", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."create_qualification_requirement"(uuid, text, text) from public, anon;
grant execute on function "app_private"."create_qualification_requirement"(uuid, text, text) to authenticated, service_role;

create or replace function "app_private"."delete_qualification_requirement"(requirement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."qualification_requirements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."qualification_requirements" x where x."id" = delete_qualification_requirement.requirement_id;
  if not found then
    raise exception 'requirement not found' using errcode = 'P0002', hint = 'QUALIFICATION_REQUIREMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or v_row."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'requirement not found' using errcode = 'P0002', hint = 'QUALIFICATION_REQUIREMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  delete from "app_private"."qualification_requirements" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'targetType', v_row."target_type", 'targetValue', v_row."target_value", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."delete_qualification_requirement"(uuid) from public, anon;
grant execute on function "app_private"."delete_qualification_requirement"(uuid) to authenticated, service_role;

create or replace function "app_private"."list_qualification_requirements"(type_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'qualificationTypeId', x."type_id", 'targetType', x."target_type", 'targetValue', x."target_value", 'createdAt', x."created_at") order by x."target_type", x."target_value"), '[]'::jsonb)
  from "app_private"."qualification_requirements" x
  where x."type_id" = list_qualification_requirements.type_id
$$;
revoke execute on function "app_private"."list_qualification_requirements"(uuid) from public, anon;
grant execute on function "app_private"."list_qualification_requirements"(uuid) to authenticated, service_role;

-- Grants a qualification to a holder (a member's user id, a company id or
-- an asset id). The holding expires valid_for_months after granted_on;
-- earlier holdings of the same type stay as history.

create or replace function "app_private"."grant_qualification"(tenant uuid, type_key text, holder_type text, holder_id text, granted_on date default current_date, evidence_attachment_id uuid default null, evidence_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type "app_private"."qualification_types"%rowtype;
  v_row "app_private"."qualifications"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', grant_qualification.tenant, 'qualifications.grant'), false)) then
    raise exception 'not allowed to grant qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select * into v_type from "app_private"."qualification_types" x
  where x."tenant_id" = grant_qualification.tenant and x."key" = grant_qualification.type_key and x."archived_at" is null;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if grant_qualification.holder_type is null or not (grant_qualification.holder_type = any(v_type."holder_types")) then
    raise exception 'the type doesn''t apply to this holder type' using errcode = '22023', hint = 'QUALIFICATION_HOLDER_INVALID';
  end if;
  if grant_qualification.holder_id is null or not (case grant_qualification.holder_type
      when 'member' then exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_type."tenant_id" and m."user_id"::text = grant_qualification.holder_id and m."disabled_at" is null)
      else false
    end) then
    raise exception 'the holder isn''t in this organization' using errcode = '22023', hint = 'QUALIFICATION_HOLDER_INVALID';
  end if;
  if grant_qualification.granted_on is null then
    raise exception 'granted_on is required' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  if v_type."evidence_required" and grant_qualification.evidence_attachment_id is null and nullif(trim(grant_qualification.evidence_note), '') is null then
    raise exception 'this qualification type needs evidence' using errcode = '22023', hint = 'QUALIFICATION_EVIDENCE_REQUIRED';
  end if;
  if grant_qualification.evidence_attachment_id is not null then
    raise exception 'evidence files need the attachments block' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_grant"(uuid, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text)', v_hook::oid::regproc)
        using v_type."id", grant_qualification.holder_type, grant_qualification.holder_id;
    end if;
  end;
  insert into "app_private"."qualifications" ("tenant_id", "type_id", "holder_type", "holder_id", "granted_on", "expires_on", "evidence_attachment_id", "evidence_note", "source", "granted_by")
  values (v_type."tenant_id", v_type."id", grant_qualification.holder_type, grant_qualification.holder_id, grant_qualification.granted_on, case when v_type."valid_for_months" is null then null else (grant_qualification.granted_on + make_interval(months => v_type."valid_for_months"))::date end, grant_qualification.evidence_attachment_id, nullif(trim(grant_qualification.evidence_note), ''), 'manual', (select auth.uid()))
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_grant"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'typeName', v_type."name", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'grantedOn', v_row."granted_on", 'expiresOn', v_row."expires_on", 'revokedAt', v_row."revoked_at", 'revokeReason', v_row."revoke_reason", 'evidenceAttachmentId', v_row."evidence_attachment_id", 'evidenceNote', v_row."evidence_note", 'source', v_row."source", 'sourceId', v_row."source_id", 'grantedBy', v_row."granted_by", 'status', case
    when v_row."revoked_at" is not null then 'revoked'
    when v_row."expires_on" is not null and v_row."expires_on" < current_date then 'expired'
    when v_row."expires_on" is not null and v_row."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."grant_qualification"(uuid, text, text, text, date, uuid, text) from public, anon;
grant execute on function "app_private"."grant_qualification"(uuid, text, text, text, date, uuid, text) to authenticated, service_role;

-- Revokes a holding. Revoking one already revoked changes nothing.
create or replace function "app_private"."revoke_qualification"(qualification_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."qualifications"%rowtype;
  v_type "app_private"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."qualifications" x where x."id" = revoke_qualification.qualification_id;
  if not found then
    raise exception 'qualification not found' using errcode = 'P0002', hint = 'QUALIFICATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or coalesce(v_row."holder_type" = 'member' and v_row."holder_id" = (select auth.uid())::text, false))) then
    raise exception 'qualification not found' using errcode = 'P0002', hint = 'QUALIFICATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.grant'), false)) then
    raise exception 'not allowed to revoke qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select * into v_type from "app_private"."qualification_types" x where x."id" = v_row."type_id";
  if v_row."revoked_at" is null then
    declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_revoke"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
    update "app_private"."qualifications" x set "revoked_at" = now(), "revoke_reason" = left(nullif(trim(revoke_qualification.reason), ''), 2000), "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    null;
    declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_revoke"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'typeName', v_type."name", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'grantedOn', v_row."granted_on", 'expiresOn', v_row."expires_on", 'revokedAt', v_row."revoked_at", 'revokeReason', v_row."revoke_reason", 'evidenceAttachmentId', v_row."evidence_attachment_id", 'evidenceNote', v_row."evidence_note", 'source', v_row."source", 'sourceId', v_row."source_id", 'grantedBy', v_row."granted_by", 'status', case
    when v_row."revoked_at" is not null then 'revoked'
    when v_row."expires_on" is not null and v_row."expires_on" < current_date then 'expired'
    when v_row."expires_on" is not null and v_row."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."revoke_qualification"(uuid, text) from public, anon;
grant execute on function "app_private"."revoke_qualification"(uuid, text) to authenticated, service_role;

-- The holdings of one holder the caller may read, newest first, with each
-- one's status: valid, expiring, expired or revoked.
create or replace function "app_private"."qualifications_of"(holder_type text, holder_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'qualificationTypeId', x."type_id", 'typeKey', y."key", 'typeName', y."name", 'holderType', x."holder_type", 'holderId', x."holder_id", 'grantedOn', x."granted_on", 'expiresOn', x."expires_on", 'revokedAt', x."revoked_at", 'revokeReason', x."revoke_reason", 'evidenceAttachmentId', x."evidence_attachment_id", 'evidenceNote', x."evidence_note", 'source', x."source", 'sourceId', x."source_id", 'grantedBy', x."granted_by", 'status', case
    when x."revoked_at" is not null then 'revoked'
    when x."expires_on" is not null and x."expires_on" < current_date then 'expired'
    when x."expires_on" is not null and x."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."granted_on" desc, y."name"), '[]'::jsonb)
  from "app_private"."qualifications" x
  join "app_private"."qualification_types" y on y."id" = x."type_id"
  where x."holder_type" = qualifications_of.holder_type and x."holder_id" = qualifications_of.holder_id
$$;
revoke execute on function "app_private"."qualifications_of"(text, text) from public, anon;
grant execute on function "app_private"."qualifications_of"(text, text) to authenticated, service_role;

-- The gaps of one holder type: each (holder, type) a requirement asks for
-- and the holder doesn't hold validly, as missing, expired or expiring.
-- filters takes typeKey, teamId (members of a team), status and holderId.
-- Members may read their own gaps (holderId is their user id).
create or replace function "app_private"."qualification_gaps"(tenant uuid, holder_type text default 'member', filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_filters jsonb := coalesce(qualification_gaps.filters, '{}'::jsonb);
  v_holder text := nullif(v_filters ->> 'holderId', '');
  v_team text := nullif(v_filters ->> 'teamId', '');
  v_type_key text := nullif(v_filters ->> 'typeKey', '');
  v_status text := nullif(v_filters ->> 'status', '');
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', qualification_gaps.tenant, 'qualifications.read'), false)
    or (qualification_gaps.holder_type = 'member' and v_holder is not null and v_holder = (select auth.uid())::text and exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = qualification_gaps.tenant and mm."user_id" = (select auth.uid()) and mm."disabled_at" is null))) then
    raise exception 'not allowed to read qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_status is not null and v_status not in ('missing', 'expired', 'expiring') then
    raise exception 'status is missing, expired or expiring' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  if v_team is not null then
    raise exception 'the teamId filter needs the teams block' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  with holders as (
      select h.id, coalesce((select u.email::text from auth.users u where u.id::text = h.id), h.id) as title from (select ms."user_id"::text as id from "better_supabase"."memberships" ms where ms."organization_id" = qualification_gaps.tenant and ms."disabled_at" is null) h where qualification_gaps.holder_type = 'member'
  ), required as (
    select distinct h.id as holder_id, h.title, y."id" as type_id, y."key" as type_key, y."name" as type_name
    from holders h
    join "app_private"."qualification_types" y on y."tenant_id" = qualification_gaps.tenant and y."archived_at" is null and qualification_gaps.holder_type = any(y."holder_types")
      and (v_type_key is null or y."key" = v_type_key)
    join "app_private"."qualification_requirements" rq on rq."type_id" = y."id"
    where (v_holder is null or h.id = v_holder)
      and case rq."target_type"::text
        when 'holder' then rq."target_value" = h.id
        when 'role' then qualification_gaps.holder_type = 'member' and exists (select 1 from "better_supabase"."memberships" m2 where m2."organization_id" = qualification_gaps.tenant and m2."user_id"::text = h.id and m2."role"::text = rq."target_value" and m2."disabled_at" is null)
        else false
      end
  ), rated as (
    select rq.*, s.valid_until from required rq
    left join lateral (
      select max(coalesce(x."expires_on", 'infinity'::date)) as valid_until
      from "app_private"."qualifications" x
      where x."type_id" = rq.type_id and x."holder_type" = qualification_gaps.holder_type and x."holder_id" = rq.holder_id
        and x."revoked_at" is null and x."granted_on" <= current_date
    ) s on true
  ), gaps as (
    select rt.*, case
      when rt.valid_until is null then 'missing'
      when rt.valid_until < current_date then 'expired'
      when rt.valid_until <= current_date + 30 then 'expiring'
    end as status
    from rated rt
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'holderType', qualification_gaps.holder_type,
    'holderId', g.holder_id,
    'holderTitle', g.title,
    'typeKey', g.type_key,
    'typeName', g.type_name,
    'status', g.status,
    'expiresOn', case when g.status = 'missing' then null else g.valid_until end
  ) order by g.title, g.holder_id, g.type_name), '[]'::jsonb)
  into v_result
  from gaps g
  where g.status is not null and (v_status is null or g.status = v_status);
  return v_result;
end;
$$;
revoke execute on function "app_private"."qualification_gaps"(uuid, text, jsonb) from public, anon;
grant execute on function "app_private"."qualification_gaps"(uuid, text, jsonb) to authenticated, service_role;

-- The ids of the holders of one type that hold it validly on on_date, for
-- shift planning and party roles. Members of the organization may call it.
create or replace function "app_private"."qualified_holders"(tenant uuid, type_key text, holder_type text default 'member', on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_on date := coalesce(qualified_holders.on_date, current_date);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', qualified_holders.tenant, 'qualifications.read'), false) or exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = qualified_holders.tenant and mm."user_id" = (select auth.uid()) and mm."disabled_at" is null)) then
    raise exception 'not allowed to read qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(distinct x."holder_id" order by x."holder_id"), '[]'::jsonb)
  into v_result
  from "app_private"."qualifications" x
  join "app_private"."qualification_types" y on y."id" = x."type_id"
  where y."tenant_id" = qualified_holders.tenant and y."key" = qualified_holders.type_key
    and x."holder_type" = qualified_holders.holder_type
    and x."granted_on" <= v_on
    and (x."expires_on" is null or x."expires_on" >= v_on)
    and (x."revoked_at" is null or x."revoked_at"::date > v_on)
    and case x."holder_type"
      when 'member' then exists (select 1 from "better_supabase"."memberships" mh where mh."organization_id" = qualified_holders.tenant and mh."user_id"::text = x."holder_id" and mh."disabled_at" is null)
      else false
    end;
  return v_result;
end;
$$;
revoke execute on function "app_private"."qualified_holders"(uuid, text, text, date) from public, anon;
grant execute on function "app_private"."qualified_holders"(uuid, text, text, date) to authenticated, service_role;

-- Reports each holding that entered the renewal window (30 days) or
-- expired without a newer holding of the type, once per holding and status.
-- Returns how many it reported. Run it daily from a job.
create or replace function "app_private"."notify_expiring_qualifications"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."qualifications"%rowtype;
  v_type "app_private"."qualification_types"%rowtype;
  v_status text;
  v_count integer := 0;
begin
  for v_row in
    select x.* from "app_private"."qualifications" x
    where x."revoked_at" is null and x."expires_on" is not null
      and x."expires_on" <= current_date + 30
      and x."notified_status" is distinct from (case when x."expires_on" < current_date then 'expired' else 'expiring' end)
      and not exists (
        select 1 from "app_private"."qualifications" n
        where n."type_id" = x."type_id" and n."holder_type" = x."holder_type" and n."holder_id" = x."holder_id"
          and n."id" <> x."id" and n."revoked_at" is null
          and (n."expires_on" is null or n."expires_on" > x."expires_on")
      )
    order by x."expires_on"
    for update of x skip locked
  loop
    v_status := case when v_row."expires_on" < current_date then 'expired' else 'expiring' end;
    select * into v_type from "app_private"."qualification_types" y where y."id" = v_row."type_id";
    if v_status = 'expired' then
      null;
    else
      null;
    end if;
    update "app_private"."qualifications" x set "notified_status" = v_status where x."id" = v_row."id";
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "app_private"."notify_expiring_qualifications"() from public, anon, authenticated;
grant execute on function "app_private"."notify_expiring_qualifications"() to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."qualification_types" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "app_private"."qualification_types" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."qualification_types" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."qualification_types" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."qualification_requirements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "app_private"."qualification_requirements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."qualification_requirements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."qualification_requirements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."qualifications" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("holder_type" = 'member' and "holder_id" = (select auth.uid())::text) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."qualifications" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."qualifications" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."qualifications" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."qualification_types"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."qualifications"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_143_qualifications.sql
-- better-supabase module: qualifications
-- @bsb-block-data qualifications
-- @bsb-hash sha256:1f1ceefd448a88336e3ab139e2cfc3cbc37f1aa636a3352e739a57f2a75c507c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('qualifications', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_143_qualifications.sql
-- better-supabase module: qualifications
-- @bsb-block qualifications@1 managed
-- @bsb-hash sha256:43199900cfa27283cada343bb1b3a3297605f9bd7062bfadc02f22a6cfb169f9
-- Qualification types (certifications, licences, skills) with a validity in months and optional evidence, requirements naming who must hold them (a role, a team, a job title, an asset kind, a segment or one holder), holdings of members, companies and assets that expire, a gap report, the holders qualified on a date, expiry notifications, and holdings granted from course certificates.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Qualifications: types of certification, licence or skill, who must hold
-- them (requirements), and the holdings of members, companies and assets
-- with their expiry.

create table "better_supabase"."qualification_types" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_qualification_types_key_check check ("key" ~ '^[a-z0-9][a-z0-9_.-]{0,62}$'),
  "name" text not null constraint bsb_qualification_types_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_qualification_types_description_check check ("description" is null or length("description") <= 4000),
  -- The holders the type applies to: member, company or asset.
  "holder_types" text[] not null constraint bsb_qualification_types_holder_types_check check (cardinality("holder_types") > 0),
  -- A holding expires this many months after it is granted; null never expires.
  "valid_for_months" integer constraint bsb_qualification_types_valid_for_months_check check ("valid_for_months" is null or "valid_for_months" >= 1 and "valid_for_months" <= 240),
  "evidence_required" boolean not null default false,
  "course_id" uuid,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key"),
  unique ("tenant_id", "id")
);
create index "qualification_types_course_idx" on "better_supabase"."qualification_types" ("course_id") where "course_id" is not null;
alter table "better_supabase"."qualification_types" enable row level security;
revoke all on "better_supabase"."qualification_types" from public, anon, authenticated;
grant select on "better_supabase"."qualification_types" to authenticated;
grant all on "better_supabase"."qualification_types" to service_role;
create policy bsb_qualification_types_read on "better_supabase"."qualification_types"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())));

create table "better_supabase"."qualification_requirements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "type_id" uuid not null,
  -- Who must hold the type: a role, a team, a job title, an asset kind, a
  -- segment of companies, or one holder.
  "target_type" text not null constraint bsb_qualification_requirements_target_type_check check ("target_type" in ('role', 'team', 'job_title', 'asset_kind', 'segment', 'holder')),
  "target_value" text not null constraint bsb_qualification_requirements_target_value_check check (length("target_value") >= 1 and length("target_value") <= 200),
  "created_at" timestamptz not null default now(),
  unique ("type_id", "target_type", "target_value"),
  foreign key ("tenant_id", "type_id") references "better_supabase"."qualification_types" ("tenant_id", "id") on delete cascade
);
create index "qualification_requirements_tenant_idx" on "better_supabase"."qualification_requirements" ("tenant_id", "type_id");
alter table "better_supabase"."qualification_requirements" enable row level security;
revoke all on "better_supabase"."qualification_requirements" from public, anon, authenticated;
grant select on "better_supabase"."qualification_requirements" to authenticated;
grant all on "better_supabase"."qualification_requirements" to service_role;
create policy bsb_qualification_requirements_read on "better_supabase"."qualification_requirements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())));

create table "better_supabase"."qualifications" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "type_id" uuid not null,
  "holder_type" text not null constraint bsb_qualifications_holder_type_check check ("holder_type" in ('member', 'company', 'asset')),
  "holder_id" text not null constraint bsb_qualifications_holder_id_check check (length("holder_id") >= 1 and length("holder_id") <= 200),
  "granted_on" date not null,
  "expires_on" date,
  "revoked_at" timestamptz,
  "revoke_reason" text constraint bsb_qualifications_revoke_reason_check check ("revoke_reason" is null or length("revoke_reason") <= 2000),
  "evidence_attachment_id" uuid,
  "evidence_note" text constraint bsb_qualifications_evidence_note_check check ("evidence_note" is null or length("evidence_note") <= 4000),
  "source" text not null default 'manual' constraint bsb_qualifications_source_check check ("source" in ('manual', 'course', 'import')),
  -- The record behind a course or import holding, such as the certificate id.
  "source_id" text,
  "granted_by" uuid,
  -- The status notify_expiring_qualifications last reported, so each one
  -- notifies once.
  "notified_status" text constraint bsb_qualifications_notified_status_check check ("notified_status" is null or "notified_status" in ('expiring', 'expired')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_qualifications_check check ("expires_on" is null or "expires_on" >= "granted_on"),
  foreign key ("tenant_id", "type_id") references "better_supabase"."qualification_types" ("tenant_id", "id") on delete cascade
);
create index "qualifications_holder_idx" on "better_supabase"."qualifications" ("tenant_id", "holder_type", "holder_id");
create index "qualifications_type_idx" on "better_supabase"."qualifications" ("tenant_id", "type_id");
create index "qualifications_expiry_idx" on "better_supabase"."qualifications" ("type_id", "expires_on");
create index "qualifications_source_idx" on "better_supabase"."qualifications" ("source", "source_id") where "source_id" is not null;
alter table "better_supabase"."qualifications" enable row level security;
revoke all on "better_supabase"."qualifications" from public, anon, authenticated;
grant select on "better_supabase"."qualifications" to authenticated;
grant all on "better_supabase"."qualifications" to service_role;
create policy bsb_qualifications_read on "better_supabase"."qualifications"
  for select to authenticated
  using (("holder_type" = 'member' and "holder_id" = (select auth.uid())::text) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))));

-- Creates a qualification type, or changes one (type_id). Without type_id,
-- a type with the same key is updated (and unarchived). valid_for_months
-- sets how long a holding lasts (null: it never expires); course_id grants
-- the type when a member earns that course's certificate.
create or replace function "better_supabase"."upsert_qualification_type"(tenant uuid, key text, name text, holder_types text[], valid_for_months integer default null, evidence_required boolean default false, course_id uuid default null, description text default null, type_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_types"%rowtype;
  v_new boolean;
  v_name text := nullif(trim(upsert_qualification_type.name), '');
  v_holders text[] := array(select distinct h from unnest(upsert_qualification_type.holder_types) h where h is not null order by h);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_qualification_type.tenant, 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if upsert_qualification_type.key is null or upsert_qualification_type.key !~ '^[a-z0-9][a-z0-9_.-]{0,62}$' then
    raise exception 'the key takes lowercase letters, digits, dots, dashes and underscores' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_name is null or length(v_name) > 200 then
    raise exception 'a qualification type needs a name of at most 200 characters' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if cardinality(v_holders) = 0 or not (v_holders <@ array['member', 'company', 'asset']::text[]) then
    raise exception 'holder_types takes member, company, asset' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if 'company' = any(v_holders) then
    raise exception 'company holders need the contacts block' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if 'asset' = any(v_holders) then
    raise exception 'asset holders need the assets block' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if upsert_qualification_type.valid_for_months is not null and upsert_qualification_type.valid_for_months not between 1 and 240 then
    raise exception 'valid_for_months is between 1 and 240' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if upsert_qualification_type.course_id is not null then
    raise exception 'course_id needs the courses block' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_type_save"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using upsert_qualification_type.tenant, upsert_qualification_type.key;
    end if;
  end;
  if upsert_qualification_type.type_id is null then
    v_new := not exists (select 1 from "better_supabase"."qualification_types" x where x."tenant_id" = upsert_qualification_type.tenant and x."key" = upsert_qualification_type.key);
    insert into "better_supabase"."qualification_types" ("tenant_id", "key", "name", "description", "holder_types", "valid_for_months", "evidence_required", "course_id")
    values (upsert_qualification_type.tenant, upsert_qualification_type.key, v_name, nullif(trim(upsert_qualification_type.description), ''), v_holders, upsert_qualification_type.valid_for_months, coalesce(upsert_qualification_type.evidence_required, false), upsert_qualification_type.course_id)
    on conflict ("tenant_id", "key") do update set
      "name" = v_name,
      "description" = nullif(trim(upsert_qualification_type.description), ''),
      "holder_types" = v_holders,
      "valid_for_months" = upsert_qualification_type.valid_for_months,
      "evidence_required" = coalesce(upsert_qualification_type.evidence_required, false),
      "course_id" = upsert_qualification_type.course_id,
      "archived_at" = null,
      "updated_at" = now()
    returning * into v_row;
  else
    v_new := false;
    update "better_supabase"."qualification_types" x set
      "key" = upsert_qualification_type.key,
      "name" = v_name,
      "description" = nullif(trim(upsert_qualification_type.description), ''),
      "holder_types" = v_holders,
      "valid_for_months" = upsert_qualification_type.valid_for_months,
      "evidence_required" = coalesce(upsert_qualification_type.evidence_required, false),
      "course_id" = upsert_qualification_type.course_id,
      "archived_at" = null,
      "updated_at" = now()
    where x."id" = upsert_qualification_type.type_id and x."tenant_id" = upsert_qualification_type.tenant
    returning x.* into v_row;
    if not found then
      raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
    end if;
  end if;
  if v_new then
    null;
  else
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_type_save"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_qualification_type"(uuid, text, text, text[], integer, boolean, uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_qualification_type"(uuid, text, text, text[], integer, boolean, uuid, text, uuid) to authenticated, service_role;

-- Archives a type: it takes no new holdings and leaves the gap report, and
-- its holdings stay.
create or replace function "better_supabase"."archive_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualification_types" x where x."id" = archive_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or v_row."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    update "better_supabase"."qualification_types" x set "archived_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_qualification_type"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_qualification_type"(uuid) to authenticated, service_role;

-- Restores an archived type: it takes new holdings and joins the gap report
-- again.
create or replace function "better_supabase"."restore_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualification_types" x where x."id" = restore_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or v_row."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    update "better_supabase"."qualification_types" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_qualification_type"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_qualification_type"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_qualification_types"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."name", x."key"), '[]'::jsonb)
  from "better_supabase"."qualification_types" x
  where x."tenant_id" = list_qualification_types.tenant
    and (coalesce(list_qualification_types.include_archived, false) or x."archived_at" is null)
$$;
revoke execute on function "better_supabase"."list_qualification_types"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_qualification_types"(uuid, boolean) to authenticated, service_role;

-- The organization's qualification types as a keyset page, by name (ADR 1077).
-- Row security decides what the caller sees. filters is { state (active,
-- archived), expiry (never, expires), search, sort (name, key), direction,
-- facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_qualification_types"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_qualification_types.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('state', 'expiry') then
      raise exception 'facet is one of state, expiry' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'state' then (case when x."archived_at" is null then 'active' else 'archived' end)::text when 'expiry' then (case when x."valid_for_months" is null then 'never' else 'expires' end)::text end) as v
      from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
      select 1 from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'key') then
    raise exception 'sort is one of name, key' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_qualification_types"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_qualification_types"(uuid, jsonb) to authenticated, service_role;

-- One qualification type by id, or QUALIFICATION_TYPE_NOT_FOUND when it does
-- not exist or row security hides it.
create or replace function "better_supabase"."get_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."qualification_types"%rowtype;
begin
  select * into v_row from "better_supabase"."qualification_types" x where x."id" = get_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_qualification_type"(uuid) from public, anon;
grant execute on function "better_supabase"."get_qualification_type"(uuid) to authenticated, service_role;

-- Says who must hold a type: target_type role (a membership role), team (a
-- team id), job_title (an employee job title, any case), asset_kind (an
-- asset kind), segment (a segment of companies) or holder (one holder id).
create or replace function "better_supabase"."create_qualification_requirement"(type_id uuid, target_type text, target_value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type "better_supabase"."qualification_types"%rowtype;
  v_row "better_supabase"."qualification_requirements"%rowtype;
  v_value text := nullif(trim(create_qualification_requirement.target_value), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_type from "better_supabase"."qualification_types" x where x."id" = create_qualification_requirement.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_type."tenant_id", 'qualifications.read'), false) or v_type."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_type."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if create_qualification_requirement.target_type is null or create_qualification_requirement.target_type not in ('role', 'team', 'job_title', 'asset_kind', 'segment', 'holder') then
    raise exception 'target_type is one of role, team, job_title, asset_kind, segment, holder' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
  end if;
  if v_value is null or length(v_value) > 200 then
    raise exception 'a requirement needs a target value of at most 200 characters' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
  end if;
  if create_qualification_requirement.target_type = 'role' then
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'role requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'team' then
    raise exception 'team requirements need the teams block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'team requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'job_title' then
    raise exception 'job_title requirements need the employees block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'job_title requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'asset_kind' then
    raise exception 'asset_kind requirements need the assets block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('asset' = any(v_type."holder_types")) then
      raise exception 'asset_kind requirements apply to asset holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'segment' then
    raise exception 'segment requirements need the segments block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('company' = any(v_type."holder_types")) then
      raise exception 'segment requirements apply to company holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  insert into "better_supabase"."qualification_requirements" ("tenant_id", "type_id", "target_type", "target_value")
  values (v_type."tenant_id", v_type."id", create_qualification_requirement.target_type, v_value)
  on conflict ("type_id", "target_type", "target_value") do nothing;
  select * into v_row from "better_supabase"."qualification_requirements" x
  where x."type_id" = v_type."id" and x."target_type" = create_qualification_requirement.target_type and x."target_value" = v_value;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'targetType', v_row."target_type", 'targetValue', v_row."target_value", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."create_qualification_requirement"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."create_qualification_requirement"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."delete_qualification_requirement"(requirement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_requirements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualification_requirements" x where x."id" = delete_qualification_requirement.requirement_id;
  if not found then
    raise exception 'requirement not found' using errcode = 'P0002', hint = 'QUALIFICATION_REQUIREMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or v_row."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'requirement not found' using errcode = 'P0002', hint = 'QUALIFICATION_REQUIREMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  delete from "better_supabase"."qualification_requirements" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'targetType', v_row."target_type", 'targetValue', v_row."target_value", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."delete_qualification_requirement"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_qualification_requirement"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_qualification_requirements"(type_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'qualificationTypeId', x."type_id", 'targetType', x."target_type", 'targetValue', x."target_value", 'createdAt', x."created_at") order by x."target_type", x."target_value"), '[]'::jsonb)
  from "better_supabase"."qualification_requirements" x
  where x."type_id" = list_qualification_requirements.type_id
$$;
revoke execute on function "better_supabase"."list_qualification_requirements"(uuid) from public, anon;
grant execute on function "better_supabase"."list_qualification_requirements"(uuid) to authenticated, service_role;

-- Grants a qualification to a holder (a member's user id, a company id or
-- an asset id). The holding expires valid_for_months after granted_on;
-- earlier holdings of the same type stay as history.

create or replace function "better_supabase"."grant_qualification"(tenant uuid, type_key text, holder_type text, holder_id text, granted_on date default current_date, evidence_attachment_id uuid default null, evidence_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type "better_supabase"."qualification_types"%rowtype;
  v_row "better_supabase"."qualifications"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', grant_qualification.tenant, 'qualifications.grant'), false)) then
    raise exception 'not allowed to grant qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select * into v_type from "better_supabase"."qualification_types" x
  where x."tenant_id" = grant_qualification.tenant and x."key" = grant_qualification.type_key and x."archived_at" is null;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if grant_qualification.holder_type is null or not (grant_qualification.holder_type = any(v_type."holder_types")) then
    raise exception 'the type doesn''t apply to this holder type' using errcode = '22023', hint = 'QUALIFICATION_HOLDER_INVALID';
  end if;
  if grant_qualification.holder_id is null or not (case grant_qualification.holder_type
      when 'member' then exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_type."tenant_id" and m."user_id"::text = grant_qualification.holder_id and m."disabled_at" is null)
      else false
    end) then
    raise exception 'the holder isn''t in this organization' using errcode = '22023', hint = 'QUALIFICATION_HOLDER_INVALID';
  end if;
  if grant_qualification.granted_on is null then
    raise exception 'granted_on is required' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  if v_type."evidence_required" and grant_qualification.evidence_attachment_id is null and nullif(trim(grant_qualification.evidence_note), '') is null then
    raise exception 'this qualification type needs evidence' using errcode = '22023', hint = 'QUALIFICATION_EVIDENCE_REQUIRED';
  end if;
  if grant_qualification.evidence_attachment_id is not null then
    raise exception 'evidence files need the attachments block' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_grant"(uuid, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text)', v_hook::oid::regproc)
        using v_type."id", grant_qualification.holder_type, grant_qualification.holder_id;
    end if;
  end;
  insert into "better_supabase"."qualifications" ("tenant_id", "type_id", "holder_type", "holder_id", "granted_on", "expires_on", "evidence_attachment_id", "evidence_note", "source", "granted_by")
  values (v_type."tenant_id", v_type."id", grant_qualification.holder_type, grant_qualification.holder_id, grant_qualification.granted_on, case when v_type."valid_for_months" is null then null else (grant_qualification.granted_on + make_interval(months => v_type."valid_for_months"))::date end, grant_qualification.evidence_attachment_id, nullif(trim(grant_qualification.evidence_note), ''), 'manual', (select auth.uid()))
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_grant"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'typeName', v_type."name", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'grantedOn', v_row."granted_on", 'expiresOn', v_row."expires_on", 'revokedAt', v_row."revoked_at", 'revokeReason', v_row."revoke_reason", 'evidenceAttachmentId', v_row."evidence_attachment_id", 'evidenceNote', v_row."evidence_note", 'source', v_row."source", 'sourceId', v_row."source_id", 'grantedBy', v_row."granted_by", 'status', case
    when v_row."revoked_at" is not null then 'revoked'
    when v_row."expires_on" is not null and v_row."expires_on" < current_date then 'expired'
    when v_row."expires_on" is not null and v_row."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."grant_qualification"(uuid, text, text, text, date, uuid, text) from public, anon;
grant execute on function "better_supabase"."grant_qualification"(uuid, text, text, text, date, uuid, text) to authenticated, service_role;

-- Revokes a holding. Revoking one already revoked changes nothing.
create or replace function "better_supabase"."revoke_qualification"(qualification_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualifications"%rowtype;
  v_type "better_supabase"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualifications" x where x."id" = revoke_qualification.qualification_id;
  if not found then
    raise exception 'qualification not found' using errcode = 'P0002', hint = 'QUALIFICATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or coalesce(v_row."holder_type" = 'member' and v_row."holder_id" = (select auth.uid())::text, false))) then
    raise exception 'qualification not found' using errcode = 'P0002', hint = 'QUALIFICATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.grant'), false)) then
    raise exception 'not allowed to revoke qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select * into v_type from "better_supabase"."qualification_types" x where x."id" = v_row."type_id";
  if v_row."revoked_at" is null then
    declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_revoke"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
    update "better_supabase"."qualifications" x set "revoked_at" = now(), "revoke_reason" = left(nullif(trim(revoke_qualification.reason), ''), 2000), "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    null;
    declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_revoke"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'typeName', v_type."name", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'grantedOn', v_row."granted_on", 'expiresOn', v_row."expires_on", 'revokedAt', v_row."revoked_at", 'revokeReason', v_row."revoke_reason", 'evidenceAttachmentId', v_row."evidence_attachment_id", 'evidenceNote', v_row."evidence_note", 'source', v_row."source", 'sourceId', v_row."source_id", 'grantedBy', v_row."granted_by", 'status', case
    when v_row."revoked_at" is not null then 'revoked'
    when v_row."expires_on" is not null and v_row."expires_on" < current_date then 'expired'
    when v_row."expires_on" is not null and v_row."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."revoke_qualification"(uuid, text) from public, anon;
grant execute on function "better_supabase"."revoke_qualification"(uuid, text) to authenticated, service_role;

-- The holdings of one holder the caller may read, newest first, with each
-- one's status: valid, expiring, expired or revoked.
create or replace function "better_supabase"."qualifications_of"(holder_type text, holder_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'qualificationTypeId', x."type_id", 'typeKey', y."key", 'typeName', y."name", 'holderType', x."holder_type", 'holderId', x."holder_id", 'grantedOn', x."granted_on", 'expiresOn', x."expires_on", 'revokedAt', x."revoked_at", 'revokeReason', x."revoke_reason", 'evidenceAttachmentId', x."evidence_attachment_id", 'evidenceNote', x."evidence_note", 'source', x."source", 'sourceId', x."source_id", 'grantedBy', x."granted_by", 'status', case
    when x."revoked_at" is not null then 'revoked'
    when x."expires_on" is not null and x."expires_on" < current_date then 'expired'
    when x."expires_on" is not null and x."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."granted_on" desc, y."name"), '[]'::jsonb)
  from "better_supabase"."qualifications" x
  join "better_supabase"."qualification_types" y on y."id" = x."type_id"
  where x."holder_type" = qualifications_of.holder_type and x."holder_id" = qualifications_of.holder_id
$$;
revoke execute on function "better_supabase"."qualifications_of"(text, text) from public, anon;
grant execute on function "better_supabase"."qualifications_of"(text, text) to authenticated, service_role;

-- The gaps of one holder type: each (holder, type) a requirement asks for
-- and the holder doesn't hold validly, as missing, expired or expiring.
-- filters takes typeKey, teamId (members of a team), status and holderId.
-- Members may read their own gaps (holderId is their user id).
create or replace function "better_supabase"."qualification_gaps"(tenant uuid, holder_type text default 'member', filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_filters jsonb := coalesce(qualification_gaps.filters, '{}'::jsonb);
  v_holder text := nullif(v_filters ->> 'holderId', '');
  v_team text := nullif(v_filters ->> 'teamId', '');
  v_type_key text := nullif(v_filters ->> 'typeKey', '');
  v_status text := nullif(v_filters ->> 'status', '');
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', qualification_gaps.tenant, 'qualifications.read'), false)
    or (qualification_gaps.holder_type = 'member' and v_holder is not null and v_holder = (select auth.uid())::text and exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = qualification_gaps.tenant and mm."user_id" = (select auth.uid()) and mm."disabled_at" is null))) then
    raise exception 'not allowed to read qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_status is not null and v_status not in ('missing', 'expired', 'expiring') then
    raise exception 'status is missing, expired or expiring' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  if v_team is not null then
    raise exception 'the teamId filter needs the teams block' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  with holders as (
      select h.id, coalesce((select u.email::text from auth.users u where u.id::text = h.id), h.id) as title from (select ms."user_id"::text as id from "better_supabase"."memberships" ms where ms."organization_id" = qualification_gaps.tenant and ms."disabled_at" is null) h where qualification_gaps.holder_type = 'member'
  ), required as (
    select distinct h.id as holder_id, h.title, y."id" as type_id, y."key" as type_key, y."name" as type_name
    from holders h
    join "better_supabase"."qualification_types" y on y."tenant_id" = qualification_gaps.tenant and y."archived_at" is null and qualification_gaps.holder_type = any(y."holder_types")
      and (v_type_key is null or y."key" = v_type_key)
    join "better_supabase"."qualification_requirements" rq on rq."type_id" = y."id"
    where (v_holder is null or h.id = v_holder)
      and case rq."target_type"::text
        when 'holder' then rq."target_value" = h.id
        when 'role' then qualification_gaps.holder_type = 'member' and exists (select 1 from "better_supabase"."memberships" m2 where m2."organization_id" = qualification_gaps.tenant and m2."user_id"::text = h.id and m2."role"::text = rq."target_value" and m2."disabled_at" is null)
        else false
      end
  ), rated as (
    select rq.*, s.valid_until from required rq
    left join lateral (
      select max(coalesce(x."expires_on", 'infinity'::date)) as valid_until
      from "better_supabase"."qualifications" x
      where x."type_id" = rq.type_id and x."holder_type" = qualification_gaps.holder_type and x."holder_id" = rq.holder_id
        and x."revoked_at" is null and x."granted_on" <= current_date
    ) s on true
  ), gaps as (
    select rt.*, case
      when rt.valid_until is null then 'missing'
      when rt.valid_until < current_date then 'expired'
      when rt.valid_until <= current_date + 30 then 'expiring'
    end as status
    from rated rt
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'holderType', qualification_gaps.holder_type,
    'holderId', g.holder_id,
    'holderTitle', g.title,
    'typeKey', g.type_key,
    'typeName', g.type_name,
    'status', g.status,
    'expiresOn', case when g.status = 'missing' then null else g.valid_until end
  ) order by g.title, g.holder_id, g.type_name), '[]'::jsonb)
  into v_result
  from gaps g
  where g.status is not null and (v_status is null or g.status = v_status);
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."qualification_gaps"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."qualification_gaps"(uuid, text, jsonb) to authenticated, service_role;

-- The ids of the holders of one type that hold it validly on on_date, for
-- shift planning and party roles. Members of the organization may call it.
create or replace function "better_supabase"."qualified_holders"(tenant uuid, type_key text, holder_type text default 'member', on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_on date := coalesce(qualified_holders.on_date, current_date);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', qualified_holders.tenant, 'qualifications.read'), false) or exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = qualified_holders.tenant and mm."user_id" = (select auth.uid()) and mm."disabled_at" is null)) then
    raise exception 'not allowed to read qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(distinct x."holder_id" order by x."holder_id"), '[]'::jsonb)
  into v_result
  from "better_supabase"."qualifications" x
  join "better_supabase"."qualification_types" y on y."id" = x."type_id"
  where y."tenant_id" = qualified_holders.tenant and y."key" = qualified_holders.type_key
    and x."holder_type" = qualified_holders.holder_type
    and x."granted_on" <= v_on
    and (x."expires_on" is null or x."expires_on" >= v_on)
    and (x."revoked_at" is null or x."revoked_at"::date > v_on)
    and case x."holder_type"
      when 'member' then exists (select 1 from "better_supabase"."memberships" mh where mh."organization_id" = qualified_holders.tenant and mh."user_id"::text = x."holder_id" and mh."disabled_at" is null)
      else false
    end;
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."qualified_holders"(uuid, text, text, date) from public, anon;
grant execute on function "better_supabase"."qualified_holders"(uuid, text, text, date) to authenticated, service_role;

-- Reports each holding that entered the renewal window (30 days) or
-- expired without a newer holding of the type, once per holding and status.
-- Returns how many it reported. Run it daily from a job.
create or replace function "better_supabase"."notify_expiring_qualifications"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."qualifications"%rowtype;
  v_type "better_supabase"."qualification_types"%rowtype;
  v_status text;
  v_count integer := 0;
begin
  for v_row in
    select x.* from "better_supabase"."qualifications" x
    where x."revoked_at" is null and x."expires_on" is not null
      and x."expires_on" <= current_date + 30
      and x."notified_status" is distinct from (case when x."expires_on" < current_date then 'expired' else 'expiring' end)
      and not exists (
        select 1 from "better_supabase"."qualifications" n
        where n."type_id" = x."type_id" and n."holder_type" = x."holder_type" and n."holder_id" = x."holder_id"
          and n."id" <> x."id" and n."revoked_at" is null
          and (n."expires_on" is null or n."expires_on" > x."expires_on")
      )
    order by x."expires_on"
    for update of x skip locked
  loop
    v_status := case when v_row."expires_on" < current_date then 'expired' else 'expiring' end;
    select * into v_type from "better_supabase"."qualification_types" y where y."id" = v_row."type_id";
    if v_status = 'expired' then
      null;
    else
      null;
    end if;
    update "better_supabase"."qualifications" x set "notified_status" = v_status where x."id" = v_row."id";
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."notify_expiring_qualifications"() from public, anon, authenticated;
grant execute on function "better_supabase"."notify_expiring_qualifications"() to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."qualification_types" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."qualification_types" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."qualification_types" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."qualification_types" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."qualification_requirements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."qualification_requirements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."qualification_requirements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."qualification_requirements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."qualifications" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("holder_type" = 'member' and "holder_id" = (select auth.uid())::text) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."qualifications" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."qualifications" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."qualifications" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."qualification_types"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."qualifications"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.qualifications.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."upsert_qualification_type"(tenant uuid, key text, name text, holder_types text[], valid_for_months integer default null, evidence_required boolean default false, course_id uuid default null, description text default null, type_id uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_qualification_type"($1, $2, $3, $4, $5, $6, $7, $8, $9) $$;
revoke execute on function "api"."upsert_qualification_type"(uuid, text, text, text[], integer, boolean, uuid, text, uuid) from public, anon;
grant execute on function "api"."upsert_qualification_type"(uuid, text, text, text[], integer, boolean, uuid, text, uuid) to authenticated, service_role;

create or replace function "api"."archive_qualification_type"(type_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."archive_qualification_type"($1) $$;
revoke execute on function "api"."archive_qualification_type"(uuid) from public, anon;
grant execute on function "api"."archive_qualification_type"(uuid) to authenticated, service_role;

create or replace function "api"."restore_qualification_type"(type_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."restore_qualification_type"($1) $$;
revoke execute on function "api"."restore_qualification_type"(uuid) from public, anon;
grant execute on function "api"."restore_qualification_type"(uuid) to authenticated, service_role;

create or replace function "api"."list_qualification_types"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_qualification_types"($1, $2) $$;
revoke execute on function "api"."list_qualification_types"(uuid, boolean) from public, anon;
grant execute on function "api"."list_qualification_types"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."page_qualification_types"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_qualification_types"($1, $2) $$;
revoke execute on function "api"."page_qualification_types"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_qualification_types"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_qualification_type"(type_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_qualification_type"($1) $$;
revoke execute on function "api"."get_qualification_type"(uuid) from public, anon;
grant execute on function "api"."get_qualification_type"(uuid) to authenticated, service_role;

create or replace function "api"."create_qualification_requirement"(type_id uuid, target_type text, target_value text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_qualification_requirement"($1, $2, $3) $$;
revoke execute on function "api"."create_qualification_requirement"(uuid, text, text) from public, anon;
grant execute on function "api"."create_qualification_requirement"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."delete_qualification_requirement"(requirement_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_qualification_requirement"($1) $$;
revoke execute on function "api"."delete_qualification_requirement"(uuid) from public, anon;
grant execute on function "api"."delete_qualification_requirement"(uuid) to authenticated, service_role;

create or replace function "api"."list_qualification_requirements"(type_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_qualification_requirements"($1) $$;
revoke execute on function "api"."list_qualification_requirements"(uuid) from public, anon;
grant execute on function "api"."list_qualification_requirements"(uuid) to authenticated, service_role;

create or replace function "api"."grant_qualification"(tenant uuid, type_key text, holder_type text, holder_id text, granted_on date default current_date, evidence_attachment_id uuid default null, evidence_note text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."grant_qualification"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."grant_qualification"(uuid, text, text, text, date, uuid, text) from public, anon;
grant execute on function "api"."grant_qualification"(uuid, text, text, text, date, uuid, text) to authenticated, service_role;

create or replace function "api"."revoke_qualification"(qualification_id uuid, reason text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."revoke_qualification"($1, $2) $$;
revoke execute on function "api"."revoke_qualification"(uuid, text) from public, anon;
grant execute on function "api"."revoke_qualification"(uuid, text) to authenticated, service_role;

create or replace function "api"."qualifications_of"(holder_type text, holder_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."qualifications_of"($1, $2) $$;
revoke execute on function "api"."qualifications_of"(text, text) from public, anon;
grant execute on function "api"."qualifications_of"(text, text) to authenticated, service_role;

create or replace function "api"."qualification_gaps"(tenant uuid, holder_type text default 'member', filters jsonb default '{}'::jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."qualification_gaps"($1, $2, $3) $$;
revoke execute on function "api"."qualification_gaps"(uuid, text, jsonb) from public, anon;
grant execute on function "api"."qualification_gaps"(uuid, text, jsonb) to authenticated, service_role;

create or replace function "api"."qualified_holders"(tenant uuid, type_key text, holder_type text default 'member', on_date date default current_date)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."qualified_holders"($1, $2, $3, $4) $$;
revoke execute on function "api"."qualified_holders"(uuid, text, text, date) from public, anon;
grant execute on function "api"."qualified_holders"(uuid, text, text, date) to authenticated, service_role;

create or replace function "api"."notify_expiring_qualifications"()
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."notify_expiring_qualifications"() $$;
revoke execute on function "api"."notify_expiring_qualifications"() from public, anon, authenticated;
grant execute on function "api"."notify_expiring_qualifications"() to service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_143_qualifications.sql
-- better-supabase module: qualifications
-- @bsb-block-data qualifications
-- @bsb-hash sha256:1f1ceefd448a88336e3ab139e2cfc3cbc37f1aa636a3352e739a57f2a75c507c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('qualifications', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_143_qualifications.sql
-- better-supabase module: qualifications
-- @bsb-block qualifications@1 managed
-- @bsb-hash sha256:ee19c3241fa16a017bde0282aaacd3c901583620414f17c796b3bef852b44b1a
-- Qualification types (certifications, licences, skills) with a validity in months and optional evidence, requirements naming who must hold them (a role, a team, a job title, an asset kind, a segment or one holder), holdings of members, companies and assets that expire, a gap report, the holders qualified on a date, expiry notifications, and holdings granted from course certificates.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Qualifications: types of certification, licence or skill, who must hold
-- them (requirements), and the holdings of members, companies and assets
-- with their expiry.

-- better_supabase.qualification_types is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."qualification_types" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."qualification_types" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."qualification_types" add column if not exists "key" text constraint bsb_qualification_types_key_check check ("key" ~ '^[a-z0-9][a-z0-9_.-]{0,62}$');
alter table "better_supabase"."qualification_types" add column if not exists "name" text constraint bsb_qualification_types_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."qualification_types" add column if not exists "description" text constraint bsb_qualification_types_description_check check ("description" is null or length("description") <= 4000);
alter table "better_supabase"."qualification_types" add column if not exists "holder_types" text[] constraint bsb_qualification_types_holder_types_check check (cardinality("holder_types") > 0);
alter table "better_supabase"."qualification_types" add column if not exists "valid_for_months" integer constraint bsb_qualification_types_valid_for_months_check check ("valid_for_months" is null or "valid_for_months" >= 1 and "valid_for_months" <= 240);
alter table "better_supabase"."qualification_types" add column if not exists "evidence_required" boolean not null default false;
alter table "better_supabase"."qualification_types" add column if not exists "course_id" uuid;
alter table "better_supabase"."qualification_types" add column if not exists "archived_at" timestamptz;
alter table "better_supabase"."qualification_types" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."qualification_types" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "qualification_types_id_idx" on "better_supabase"."qualification_types" ("id");
create unique index if not exists "bsb_qualification_types_tenant_key_key" on "better_supabase"."qualification_types" ("tenant_id", "key");
create unique index if not exists "bsb_qualification_types_tenant_id_key" on "better_supabase"."qualification_types" ("tenant_id", "id");
create index if not exists "qualification_types_course_idx" on "better_supabase"."qualification_types" ("course_id") where "course_id" is not null;
alter table "better_supabase"."qualification_types" enable row level security;
grant select on "better_supabase"."qualification_types" to authenticated;
grant all on "better_supabase"."qualification_types" to service_role;
create policy bsb_qualification_types_read on "better_supabase"."qualification_types"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- better_supabase.qualification_requirements is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."qualification_requirements" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."qualification_requirements" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."qualification_requirements" add column if not exists "type_id" uuid;
alter table "better_supabase"."qualification_requirements" add column if not exists "target_type" text constraint bsb_qualification_requirements_target_type_check check ("target_type" in ('role', 'team', 'job_title', 'asset_kind', 'segment', 'holder'));
alter table "better_supabase"."qualification_requirements" add column if not exists "target_value" text constraint bsb_qualification_requirements_target_value_check check (length("target_value") >= 1 and length("target_value") <= 200);
alter table "better_supabase"."qualification_requirements" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "qualification_requirements_id_idx" on "better_supabase"."qualification_requirements" ("id");
create unique index if not exists "bsb_qualification_requirements_target_key_key" on "better_supabase"."qualification_requirements" ("type_id", "target_type", "target_value");
create index if not exists "qualification_requirements_tenant_idx" on "better_supabase"."qualification_requirements" ("tenant_id", "type_id");
alter table "better_supabase"."qualification_requirements" enable row level security;
grant select on "better_supabase"."qualification_requirements" to authenticated;
grant all on "better_supabase"."qualification_requirements" to service_role;
create policy bsb_qualification_requirements_read on "better_supabase"."qualification_requirements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- better_supabase.qualifications is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."qualifications" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."qualifications" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."qualifications" add column if not exists "type_id" uuid;
alter table "better_supabase"."qualifications" add column if not exists "holder_type" text constraint bsb_qualifications_holder_type_check check ("holder_type" in ('member', 'company', 'asset'));
alter table "better_supabase"."qualifications" add column if not exists "holder_id" text constraint bsb_qualifications_holder_id_check check (length("holder_id") >= 1 and length("holder_id") <= 200);
alter table "better_supabase"."qualifications" add column if not exists "granted_on" date;
alter table "better_supabase"."qualifications" add column if not exists "expires_on" date;
alter table "better_supabase"."qualifications" add column if not exists "revoked_at" timestamptz;
alter table "better_supabase"."qualifications" add column if not exists "revoke_reason" text constraint bsb_qualifications_revoke_reason_check check ("revoke_reason" is null or length("revoke_reason") <= 2000);
alter table "better_supabase"."qualifications" add column if not exists "evidence_attachment_id" uuid;
alter table "better_supabase"."qualifications" add column if not exists "evidence_note" text constraint bsb_qualifications_evidence_note_check check ("evidence_note" is null or length("evidence_note") <= 4000);
alter table "better_supabase"."qualifications" add column if not exists "source" text not null default 'manual' constraint bsb_qualifications_source_check check ("source" in ('manual', 'course', 'import'));
alter table "better_supabase"."qualifications" add column if not exists "source_id" text;
alter table "better_supabase"."qualifications" add column if not exists "granted_by" uuid;
alter table "better_supabase"."qualifications" add column if not exists "notified_status" text constraint bsb_qualifications_notified_status_check check ("notified_status" is null or "notified_status" in ('expiring', 'expired'));
alter table "better_supabase"."qualifications" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."qualifications" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "qualifications_id_idx" on "better_supabase"."qualifications" ("id");
create index if not exists "qualifications_holder_idx" on "better_supabase"."qualifications" ("tenant_id", "holder_type", "holder_id");
create index if not exists "qualifications_type_idx" on "better_supabase"."qualifications" ("tenant_id", "type_id");
create index if not exists "qualifications_expiry_idx" on "better_supabase"."qualifications" ("type_id", "expires_on");
create index if not exists "qualifications_source_idx" on "better_supabase"."qualifications" ("source", "source_id") where "source_id" is not null;
alter table "better_supabase"."qualifications" enable row level security;
grant select on "better_supabase"."qualifications" to authenticated;
grant all on "better_supabase"."qualifications" to service_role;
create policy bsb_qualifications_read on "better_supabase"."qualifications"
  for select to authenticated
  using (("holder_type" = 'member' and "holder_id" = (select auth.uid())::text) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))));

-- Creates a qualification type, or changes one (type_id). Without type_id,
-- a type with the same key is updated (and unarchived). valid_for_months
-- sets how long a holding lasts (null: it never expires); course_id grants
-- the type when a member earns that course's certificate.
create or replace function "better_supabase"."upsert_qualification_type"(tenant uuid, key text, name text, holder_types text[], valid_for_months integer default null, evidence_required boolean default false, course_id uuid default null, description text default null, type_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_types"%rowtype;
  v_new boolean;
  v_name text := nullif(trim(upsert_qualification_type.name), '');
  v_holders text[] := array(select distinct h from unnest(upsert_qualification_type.holder_types) h where h is not null order by h);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_qualification_type.tenant, 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if upsert_qualification_type.key is null or upsert_qualification_type.key !~ '^[a-z0-9][a-z0-9_.-]{0,62}$' then
    raise exception 'the key takes lowercase letters, digits, dots, dashes and underscores' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_name is null or length(v_name) > 200 then
    raise exception 'a qualification type needs a name of at most 200 characters' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if cardinality(v_holders) = 0 or not (v_holders <@ array['member', 'company', 'asset']::text[]) then
    raise exception 'holder_types takes member, company, asset' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if 'company' = any(v_holders) then
    raise exception 'company holders need the contacts block' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if 'asset' = any(v_holders) then
    raise exception 'asset holders need the assets block' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if upsert_qualification_type.valid_for_months is not null and upsert_qualification_type.valid_for_months not between 1 and 240 then
    raise exception 'valid_for_months is between 1 and 240' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if upsert_qualification_type.course_id is not null then
    raise exception 'course_id needs the courses block' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_type_save"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using upsert_qualification_type.tenant, upsert_qualification_type.key;
    end if;
  end;
  if upsert_qualification_type.type_id is null then
    v_new := not exists (select 1 from "better_supabase"."qualification_types" x where x."tenant_id" = upsert_qualification_type.tenant and x."key" = upsert_qualification_type.key);
    insert into "better_supabase"."qualification_types" ("tenant_id", "key", "name", "description", "holder_types", "valid_for_months", "evidence_required", "course_id")
    values (upsert_qualification_type.tenant, upsert_qualification_type.key, v_name, nullif(trim(upsert_qualification_type.description), ''), v_holders, upsert_qualification_type.valid_for_months, coalesce(upsert_qualification_type.evidence_required, false), upsert_qualification_type.course_id)
    on conflict ("tenant_id", "key") do update set
      "name" = v_name,
      "description" = nullif(trim(upsert_qualification_type.description), ''),
      "holder_types" = v_holders,
      "valid_for_months" = upsert_qualification_type.valid_for_months,
      "evidence_required" = coalesce(upsert_qualification_type.evidence_required, false),
      "course_id" = upsert_qualification_type.course_id,
      "archived_at" = null,
      "updated_at" = now()
    returning * into v_row;
  else
    v_new := false;
    update "better_supabase"."qualification_types" x set
      "key" = upsert_qualification_type.key,
      "name" = v_name,
      "description" = nullif(trim(upsert_qualification_type.description), ''),
      "holder_types" = v_holders,
      "valid_for_months" = upsert_qualification_type.valid_for_months,
      "evidence_required" = coalesce(upsert_qualification_type.evidence_required, false),
      "course_id" = upsert_qualification_type.course_id,
      "archived_at" = null,
      "updated_at" = now()
    where x."id" = upsert_qualification_type.type_id and x."tenant_id" = upsert_qualification_type.tenant
    returning x.* into v_row;
    if not found then
      raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
    end if;
  end if;
  if v_new then
    null;
  else
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_type_save"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_qualification_type"(uuid, text, text, text[], integer, boolean, uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_qualification_type"(uuid, text, text, text[], integer, boolean, uuid, text, uuid) to authenticated, service_role;

-- Archives a type: it takes no new holdings and leaves the gap report, and
-- its holdings stay.
create or replace function "better_supabase"."archive_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualification_types" x where x."id" = archive_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or v_row."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    update "better_supabase"."qualification_types" x set "archived_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_qualification_type"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_qualification_type"(uuid) to authenticated, service_role;

-- Restores an archived type: it takes new holdings and joins the gap report
-- again.
create or replace function "better_supabase"."restore_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualification_types" x where x."id" = restore_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or v_row."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    update "better_supabase"."qualification_types" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_qualification_type"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_qualification_type"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_qualification_types"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."name", x."key"), '[]'::jsonb)
  from "better_supabase"."qualification_types" x
  where x."tenant_id" = list_qualification_types.tenant
    and (coalesce(list_qualification_types.include_archived, false) or x."archived_at" is null)
$$;
revoke execute on function "better_supabase"."list_qualification_types"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_qualification_types"(uuid, boolean) to authenticated, service_role;

-- The organization's qualification types as a keyset page, by name (ADR 1077).
-- Row security decides what the caller sees. filters is { state (active,
-- archived), expiry (never, expires), search, sort (name, key), direction,
-- facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_qualification_types"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_qualification_types.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('state', 'expiry') then
      raise exception 'facet is one of state, expiry' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'state' then (case when x."archived_at" is null then 'active' else 'archived' end)::text when 'expiry' then (case when x."valid_for_months" is null then 'never' else 'expires' end)::text end) as v
      from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
      select 1 from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'key') then
    raise exception 'sort is one of name, key' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."qualification_types" x
      where x."tenant_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_qualification_types"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_qualification_types"(uuid, jsonb) to authenticated, service_role;

-- One qualification type by id, or QUALIFICATION_TYPE_NOT_FOUND when it does
-- not exist or row security hides it.
create or replace function "better_supabase"."get_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."qualification_types"%rowtype;
begin
  select * into v_row from "better_supabase"."qualification_types" x where x."id" = get_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_qualification_type"(uuid) from public, anon;
grant execute on function "better_supabase"."get_qualification_type"(uuid) to authenticated, service_role;

-- Says who must hold a type: target_type role (a membership role), team (a
-- team id), job_title (an employee job title, any case), asset_kind (an
-- asset kind), segment (a segment of companies) or holder (one holder id).
create or replace function "better_supabase"."create_qualification_requirement"(type_id uuid, target_type text, target_value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type "better_supabase"."qualification_types"%rowtype;
  v_row "better_supabase"."qualification_requirements"%rowtype;
  v_value text := nullif(trim(create_qualification_requirement.target_value), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_type from "better_supabase"."qualification_types" x where x."id" = create_qualification_requirement.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_type."tenant_id", 'qualifications.read'), false) or v_type."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_type."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if create_qualification_requirement.target_type is null or create_qualification_requirement.target_type not in ('role', 'team', 'job_title', 'asset_kind', 'segment', 'holder') then
    raise exception 'target_type is one of role, team, job_title, asset_kind, segment, holder' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
  end if;
  if v_value is null or length(v_value) > 200 then
    raise exception 'a requirement needs a target value of at most 200 characters' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
  end if;
  if create_qualification_requirement.target_type = 'role' then
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'role requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'team' then
    raise exception 'team requirements need the teams block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'team requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'job_title' then
    raise exception 'job_title requirements need the employees block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'job_title requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'asset_kind' then
    raise exception 'asset_kind requirements need the assets block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('asset' = any(v_type."holder_types")) then
      raise exception 'asset_kind requirements apply to asset holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'segment' then
    raise exception 'segment requirements need the segments block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('company' = any(v_type."holder_types")) then
      raise exception 'segment requirements apply to company holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  insert into "better_supabase"."qualification_requirements" ("tenant_id", "type_id", "target_type", "target_value")
  values (v_type."tenant_id", v_type."id", create_qualification_requirement.target_type, v_value)
  on conflict ("type_id", "target_type", "target_value") do nothing;
  select * into v_row from "better_supabase"."qualification_requirements" x
  where x."type_id" = v_type."id" and x."target_type" = create_qualification_requirement.target_type and x."target_value" = v_value;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'targetType', v_row."target_type", 'targetValue', v_row."target_value", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."create_qualification_requirement"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."create_qualification_requirement"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."delete_qualification_requirement"(requirement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_requirements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualification_requirements" x where x."id" = delete_qualification_requirement.requirement_id;
  if not found then
    raise exception 'requirement not found' using errcode = 'P0002', hint = 'QUALIFICATION_REQUIREMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or v_row."tenant_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'requirement not found' using errcode = 'P0002', hint = 'QUALIFICATION_REQUIREMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  delete from "better_supabase"."qualification_requirements" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'targetType', v_row."target_type", 'targetValue', v_row."target_value", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."delete_qualification_requirement"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_qualification_requirement"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_qualification_requirements"(type_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'qualificationTypeId', x."type_id", 'targetType', x."target_type", 'targetValue', x."target_value", 'createdAt', x."created_at") order by x."target_type", x."target_value"), '[]'::jsonb)
  from "better_supabase"."qualification_requirements" x
  where x."type_id" = list_qualification_requirements.type_id
$$;
revoke execute on function "better_supabase"."list_qualification_requirements"(uuid) from public, anon;
grant execute on function "better_supabase"."list_qualification_requirements"(uuid) to authenticated, service_role;

-- Grants a qualification to a holder (a member's user id, a company id or
-- an asset id). The holding expires valid_for_months after granted_on;
-- earlier holdings of the same type stay as history.

create or replace function "better_supabase"."grant_qualification"(tenant uuid, type_key text, holder_type text, holder_id text, granted_on date default current_date, evidence_attachment_id uuid default null, evidence_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type "better_supabase"."qualification_types"%rowtype;
  v_row "better_supabase"."qualifications"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', grant_qualification.tenant, 'qualifications.grant'), false)) then
    raise exception 'not allowed to grant qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select * into v_type from "better_supabase"."qualification_types" x
  where x."tenant_id" = grant_qualification.tenant and x."key" = grant_qualification.type_key and x."archived_at" is null;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if grant_qualification.holder_type is null or not (grant_qualification.holder_type = any(v_type."holder_types")) then
    raise exception 'the type doesn''t apply to this holder type' using errcode = '22023', hint = 'QUALIFICATION_HOLDER_INVALID';
  end if;
  if grant_qualification.holder_id is null or not (case grant_qualification.holder_type
      when 'member' then exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_type."tenant_id" and m."user_id"::text = grant_qualification.holder_id and m."disabled_at" is null)
      else false
    end) then
    raise exception 'the holder isn''t in this organization' using errcode = '22023', hint = 'QUALIFICATION_HOLDER_INVALID';
  end if;
  if grant_qualification.granted_on is null then
    raise exception 'granted_on is required' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  if v_type."evidence_required" and grant_qualification.evidence_attachment_id is null and nullif(trim(grant_qualification.evidence_note), '') is null then
    raise exception 'this qualification type needs evidence' using errcode = '22023', hint = 'QUALIFICATION_EVIDENCE_REQUIRED';
  end if;
  if grant_qualification.evidence_attachment_id is not null then
    raise exception 'evidence files need the attachments block' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_grant"(uuid, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text)', v_hook::oid::regproc)
        using v_type."id", grant_qualification.holder_type, grant_qualification.holder_id;
    end if;
  end;
  insert into "better_supabase"."qualifications" ("tenant_id", "type_id", "holder_type", "holder_id", "granted_on", "expires_on", "evidence_attachment_id", "evidence_note", "source", "granted_by")
  values (v_type."tenant_id", v_type."id", grant_qualification.holder_type, grant_qualification.holder_id, grant_qualification.granted_on, case when v_type."valid_for_months" is null then null else (grant_qualification.granted_on + make_interval(months => v_type."valid_for_months"))::date end, grant_qualification.evidence_attachment_id, nullif(trim(grant_qualification.evidence_note), ''), 'manual', (select auth.uid()))
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_grant"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'typeName', v_type."name", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'grantedOn', v_row."granted_on", 'expiresOn', v_row."expires_on", 'revokedAt', v_row."revoked_at", 'revokeReason', v_row."revoke_reason", 'evidenceAttachmentId', v_row."evidence_attachment_id", 'evidenceNote', v_row."evidence_note", 'source', v_row."source", 'sourceId', v_row."source_id", 'grantedBy', v_row."granted_by", 'status', case
    when v_row."revoked_at" is not null then 'revoked'
    when v_row."expires_on" is not null and v_row."expires_on" < current_date then 'expired'
    when v_row."expires_on" is not null and v_row."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."grant_qualification"(uuid, text, text, text, date, uuid, text) from public, anon;
grant execute on function "better_supabase"."grant_qualification"(uuid, text, text, text, date, uuid, text) to authenticated, service_role;

-- Revokes a holding. Revoking one already revoked changes nothing.
create or replace function "better_supabase"."revoke_qualification"(qualification_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualifications"%rowtype;
  v_type "better_supabase"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualifications" x where x."id" = revoke_qualification.qualification_id;
  if not found then
    raise exception 'qualification not found' using errcode = 'P0002', hint = 'QUALIFICATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.read'), false) or coalesce(v_row."holder_type" = 'member' and v_row."holder_id" = (select auth.uid())::text, false))) then
    raise exception 'qualification not found' using errcode = 'P0002', hint = 'QUALIFICATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'qualifications.grant'), false)) then
    raise exception 'not allowed to revoke qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select * into v_type from "better_supabase"."qualification_types" x where x."id" = v_row."type_id";
  if v_row."revoked_at" is null then
    declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_revoke"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
    update "better_supabase"."qualifications" x set "revoked_at" = now(), "revoke_reason" = left(nullif(trim(revoke_qualification.reason), ''), 2000), "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    null;
    declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_revoke"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'typeName', v_type."name", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'grantedOn', v_row."granted_on", 'expiresOn', v_row."expires_on", 'revokedAt', v_row."revoked_at", 'revokeReason', v_row."revoke_reason", 'evidenceAttachmentId', v_row."evidence_attachment_id", 'evidenceNote', v_row."evidence_note", 'source', v_row."source", 'sourceId', v_row."source_id", 'grantedBy', v_row."granted_by", 'status', case
    when v_row."revoked_at" is not null then 'revoked'
    when v_row."expires_on" is not null and v_row."expires_on" < current_date then 'expired'
    when v_row."expires_on" is not null and v_row."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."revoke_qualification"(uuid, text) from public, anon;
grant execute on function "better_supabase"."revoke_qualification"(uuid, text) to authenticated, service_role;

-- The holdings of one holder the caller may read, newest first, with each
-- one's status: valid, expiring, expired or revoked.
create or replace function "better_supabase"."qualifications_of"(holder_type text, holder_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'qualificationTypeId', x."type_id", 'typeKey', y."key", 'typeName', y."name", 'holderType', x."holder_type", 'holderId', x."holder_id", 'grantedOn', x."granted_on", 'expiresOn', x."expires_on", 'revokedAt', x."revoked_at", 'revokeReason', x."revoke_reason", 'evidenceAttachmentId', x."evidence_attachment_id", 'evidenceNote', x."evidence_note", 'source', x."source", 'sourceId', x."source_id", 'grantedBy', x."granted_by", 'status', case
    when x."revoked_at" is not null then 'revoked'
    when x."expires_on" is not null and x."expires_on" < current_date then 'expired'
    when x."expires_on" is not null and x."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."granted_on" desc, y."name"), '[]'::jsonb)
  from "better_supabase"."qualifications" x
  join "better_supabase"."qualification_types" y on y."id" = x."type_id"
  where x."holder_type" = qualifications_of.holder_type and x."holder_id" = qualifications_of.holder_id
$$;
revoke execute on function "better_supabase"."qualifications_of"(text, text) from public, anon;
grant execute on function "better_supabase"."qualifications_of"(text, text) to authenticated, service_role;

-- The gaps of one holder type: each (holder, type) a requirement asks for
-- and the holder doesn't hold validly, as missing, expired or expiring.
-- filters takes typeKey, teamId (members of a team), status and holderId.
-- Members may read their own gaps (holderId is their user id).
create or replace function "better_supabase"."qualification_gaps"(tenant uuid, holder_type text default 'member', filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_filters jsonb := coalesce(qualification_gaps.filters, '{}'::jsonb);
  v_holder text := nullif(v_filters ->> 'holderId', '');
  v_team text := nullif(v_filters ->> 'teamId', '');
  v_type_key text := nullif(v_filters ->> 'typeKey', '');
  v_status text := nullif(v_filters ->> 'status', '');
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', qualification_gaps.tenant, 'qualifications.read'), false)
    or (qualification_gaps.holder_type = 'member' and v_holder is not null and v_holder = (select auth.uid())::text and exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = qualification_gaps.tenant and mm."user_id" = (select auth.uid()) and mm."disabled_at" is null))) then
    raise exception 'not allowed to read qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_status is not null and v_status not in ('missing', 'expired', 'expiring') then
    raise exception 'status is missing, expired or expiring' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  if v_team is not null then
    raise exception 'the teamId filter needs the teams block' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  with holders as (
      select h.id, coalesce((select u.email::text from auth.users u where u.id::text = h.id), h.id) as title from (select ms."user_id"::text as id from "better_supabase"."memberships" ms where ms."organization_id" = qualification_gaps.tenant and ms."disabled_at" is null) h where qualification_gaps.holder_type = 'member'
  ), required as (
    select distinct h.id as holder_id, h.title, y."id" as type_id, y."key" as type_key, y."name" as type_name
    from holders h
    join "better_supabase"."qualification_types" y on y."tenant_id" = qualification_gaps.tenant and y."archived_at" is null and qualification_gaps.holder_type = any(y."holder_types")
      and (v_type_key is null or y."key" = v_type_key)
    join "better_supabase"."qualification_requirements" rq on rq."type_id" = y."id"
    where (v_holder is null or h.id = v_holder)
      and case rq."target_type"::text
        when 'holder' then rq."target_value" = h.id
        when 'role' then qualification_gaps.holder_type = 'member' and exists (select 1 from "better_supabase"."memberships" m2 where m2."organization_id" = qualification_gaps.tenant and m2."user_id"::text = h.id and m2."role"::text = rq."target_value" and m2."disabled_at" is null)
        else false
      end
  ), rated as (
    select rq.*, s.valid_until from required rq
    left join lateral (
      select max(coalesce(x."expires_on", 'infinity'::date)) as valid_until
      from "better_supabase"."qualifications" x
      where x."type_id" = rq.type_id and x."holder_type" = qualification_gaps.holder_type and x."holder_id" = rq.holder_id
        and x."revoked_at" is null and x."granted_on" <= current_date
    ) s on true
  ), gaps as (
    select rt.*, case
      when rt.valid_until is null then 'missing'
      when rt.valid_until < current_date then 'expired'
      when rt.valid_until <= current_date + 30 then 'expiring'
    end as status
    from rated rt
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'holderType', qualification_gaps.holder_type,
    'holderId', g.holder_id,
    'holderTitle', g.title,
    'typeKey', g.type_key,
    'typeName', g.type_name,
    'status', g.status,
    'expiresOn', case when g.status = 'missing' then null else g.valid_until end
  ) order by g.title, g.holder_id, g.type_name), '[]'::jsonb)
  into v_result
  from gaps g
  where g.status is not null and (v_status is null or g.status = v_status);
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."qualification_gaps"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."qualification_gaps"(uuid, text, jsonb) to authenticated, service_role;

-- The ids of the holders of one type that hold it validly on on_date, for
-- shift planning and party roles. Members of the organization may call it.
create or replace function "better_supabase"."qualified_holders"(tenant uuid, type_key text, holder_type text default 'member', on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_on date := coalesce(qualified_holders.on_date, current_date);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', qualified_holders.tenant, 'qualifications.read'), false) or exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = qualified_holders.tenant and mm."user_id" = (select auth.uid()) and mm."disabled_at" is null)) then
    raise exception 'not allowed to read qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(distinct x."holder_id" order by x."holder_id"), '[]'::jsonb)
  into v_result
  from "better_supabase"."qualifications" x
  join "better_supabase"."qualification_types" y on y."id" = x."type_id"
  where y."tenant_id" = qualified_holders.tenant and y."key" = qualified_holders.type_key
    and x."holder_type" = qualified_holders.holder_type
    and x."granted_on" <= v_on
    and (x."expires_on" is null or x."expires_on" >= v_on)
    and (x."revoked_at" is null or x."revoked_at"::date > v_on)
    and case x."holder_type"
      when 'member' then exists (select 1 from "better_supabase"."memberships" mh where mh."organization_id" = qualified_holders.tenant and mh."user_id"::text = x."holder_id" and mh."disabled_at" is null)
      else false
    end;
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."qualified_holders"(uuid, text, text, date) from public, anon;
grant execute on function "better_supabase"."qualified_holders"(uuid, text, text, date) to authenticated, service_role;

-- Reports each holding that entered the renewal window (30 days) or
-- expired without a newer holding of the type, once per holding and status.
-- Returns how many it reported. Run it daily from a job.
create or replace function "better_supabase"."notify_expiring_qualifications"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."qualifications"%rowtype;
  v_type "better_supabase"."qualification_types"%rowtype;
  v_status text;
  v_count integer := 0;
begin
  for v_row in
    select x.* from "better_supabase"."qualifications" x
    where x."revoked_at" is null and x."expires_on" is not null
      and x."expires_on" <= current_date + 30
      and x."notified_status" is distinct from (case when x."expires_on" < current_date then 'expired' else 'expiring' end)
      and not exists (
        select 1 from "better_supabase"."qualifications" n
        where n."type_id" = x."type_id" and n."holder_type" = x."holder_type" and n."holder_id" = x."holder_id"
          and n."id" <> x."id" and n."revoked_at" is null
          and (n."expires_on" is null or n."expires_on" > x."expires_on")
      )
    order by x."expires_on"
    for update of x skip locked
  loop
    v_status := case when v_row."expires_on" < current_date then 'expired' else 'expiring' end;
    select * into v_type from "better_supabase"."qualification_types" y where y."id" = v_row."type_id";
    if v_status = 'expired' then
      null;
    else
      null;
    end if;
    update "better_supabase"."qualifications" x set "notified_status" = v_status where x."id" = v_row."id";
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."notify_expiring_qualifications"() from public, anon, authenticated;
grant execute on function "better_supabase"."notify_expiring_qualifications"() to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."qualification_types" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."qualification_types" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."qualification_types" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."qualification_types" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."qualification_requirements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "tenant_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."qualification_requirements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."qualification_requirements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."qualification_requirements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."qualifications" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("holder_type" = 'member' and "holder_id" = (select auth.uid())::text) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."qualifications" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."qualifications" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."qualifications" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."qualification_types"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."qualifications"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_143_qualifications.sql
-- better-supabase module: qualifications
-- @bsb-block-data qualifications
-- @bsb-hash sha256:1f1ceefd448a88336e3ab139e2cfc3cbc37f1aa636a3352e739a57f2a75c507c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('qualifications', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_143_qualifications.sql
-- better-supabase module: qualifications
-- @bsb-block qualifications@1 managed
-- @bsb-hash sha256:401d647c91f27e789722fa971ba81d5a055e77c661683b584ad5888a5589d280
-- Qualification types (certifications, licences, skills) with a validity in months and optional evidence, requirements naming who must hold them (a role, a team, a job title, an asset kind, a segment or one holder), holdings of members, companies and assets that expire, a gap report, the holders qualified on a date, expiry notifications, and holdings granted from course certificates.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Qualifications: types of certification, licence or skill, who must hold
-- them (requirements), and the holdings of members, companies and assets
-- with their expiry.

create table "better_supabase"."qualification_types" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "key" text not null constraint bsb_qualification_types_key_check check ("key" ~ '^[a-z0-9][a-z0-9_.-]{0,62}$'),
  "name" text not null constraint bsb_qualification_types_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_qualification_types_description_check check ("description" is null or length("description") <= 4000),
  -- The holders the type applies to: member, company or asset.
  "holder_types" text[] not null constraint bsb_qualification_types_holder_types_check check (cardinality("holder_types") > 0),
  -- A holding expires this many months after it is granted; null never expires.
  "valid_for_months" integer constraint bsb_qualification_types_valid_for_months_check check ("valid_for_months" is null or "valid_for_months" >= 1 and "valid_for_months" <= 240),
  "evidence_required" boolean not null default false,
  "course_id" uuid,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "key"),
  unique ("org_id", "id")
);
create index "qualification_types_course_idx" on "better_supabase"."qualification_types" ("course_id") where "course_id" is not null;
alter table "better_supabase"."qualification_types" enable row level security;
revoke all on "better_supabase"."qualification_types" from public, anon, authenticated;
grant select on "better_supabase"."qualification_types" to authenticated;
grant all on "better_supabase"."qualification_types" to service_role;
create policy bsb_qualification_types_read on "better_supabase"."qualification_types"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "org_id" = any(array(select better_supabase.member_organization_ids())));

create table "better_supabase"."qualification_requirements" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "type_id" uuid not null,
  -- Who must hold the type: a role, a team, a job title, an asset kind, a
  -- segment of companies, or one holder.
  "target_type" text not null constraint bsb_qualification_requirements_target_type_check check ("target_type" in ('role', 'team', 'job_title', 'asset_kind', 'segment', 'holder')),
  "target_value" text not null constraint bsb_qualification_requirements_target_value_check check (length("target_value") >= 1 and length("target_value") <= 200),
  "created_at" timestamptz not null default now(),
  unique ("type_id", "target_type", "target_value"),
  foreign key ("org_id", "type_id") references "better_supabase"."qualification_types" ("org_id", "id") on delete cascade
);
create index "qualification_requirements_tenant_idx" on "better_supabase"."qualification_requirements" ("org_id", "type_id");
alter table "better_supabase"."qualification_requirements" enable row level security;
revoke all on "better_supabase"."qualification_requirements" from public, anon, authenticated;
grant select on "better_supabase"."qualification_requirements" to authenticated;
grant all on "better_supabase"."qualification_requirements" to service_role;
create policy bsb_qualification_requirements_read on "better_supabase"."qualification_requirements"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "org_id" = any(array(select better_supabase.member_organization_ids())));

create table "better_supabase"."qualifications" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "type_id" uuid not null,
  "holder_type" text not null constraint bsb_qualifications_holder_type_check check ("holder_type" in ('member', 'company', 'asset')),
  "holder_id" text not null constraint bsb_qualifications_holder_id_check check (length("holder_id") >= 1 and length("holder_id") <= 200),
  "granted_on" date not null,
  "expires_on" date,
  "revoked_at" timestamptz,
  "revoke_reason" text constraint bsb_qualifications_revoke_reason_check check ("revoke_reason" is null or length("revoke_reason") <= 2000),
  "evidence_attachment_id" uuid,
  "evidence_note" text constraint bsb_qualifications_evidence_note_check check ("evidence_note" is null or length("evidence_note") <= 4000),
  "source" text not null default 'manual' constraint bsb_qualifications_source_check check ("source" in ('manual', 'course', 'import')),
  -- The record behind a course or import holding, such as the certificate id.
  "source_id" text,
  "granted_by" uuid,
  -- The status notify_expiring_qualifications last reported, so each one
  -- notifies once.
  "notified_status" text constraint bsb_qualifications_notified_status_check check ("notified_status" is null or "notified_status" in ('expiring', 'expired')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_qualifications_check check ("expires_on" is null or "expires_on" >= "granted_on"),
  foreign key ("org_id", "type_id") references "better_supabase"."qualification_types" ("org_id", "id") on delete cascade
);
create index "qualifications_holder_idx" on "better_supabase"."qualifications" ("org_id", "holder_type", "holder_id");
create index "qualifications_type_idx" on "better_supabase"."qualifications" ("org_id", "type_id");
create index "qualifications_expiry_idx" on "better_supabase"."qualifications" ("type_id", "expires_on");
create index "qualifications_source_idx" on "better_supabase"."qualifications" ("source", "source_id") where "source_id" is not null;
alter table "better_supabase"."qualifications" enable row level security;
revoke all on "better_supabase"."qualifications" from public, anon, authenticated;
grant select on "better_supabase"."qualifications" to authenticated;
grant all on "better_supabase"."qualifications" to service_role;
create policy bsb_qualifications_read on "better_supabase"."qualifications"
  for select to authenticated
  using (("holder_type" = 'member' and "holder_id" = (select auth.uid())::text) or "org_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))));

-- Creates a qualification type, or changes one (type_id). Without type_id,
-- a type with the same key is updated (and unarchived). valid_for_months
-- sets how long a holding lasts (null: it never expires); course_id grants
-- the type when a member earns that course's certificate.
create or replace function "better_supabase"."upsert_qualification_type"(tenant uuid, key text, name text, holder_types text[], valid_for_months integer default null, evidence_required boolean default false, course_id uuid default null, description text default null, type_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_types"%rowtype;
  v_new boolean;
  v_name text := nullif(trim(upsert_qualification_type.name), '');
  v_holders text[] := array(select distinct h from unnest(upsert_qualification_type.holder_types) h where h is not null order by h);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_qualification_type.tenant, 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if upsert_qualification_type.key is null or upsert_qualification_type.key !~ '^[a-z0-9][a-z0-9_.-]{0,62}$' then
    raise exception 'the key takes lowercase letters, digits, dots, dashes and underscores' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_name is null or length(v_name) > 200 then
    raise exception 'a qualification type needs a name of at most 200 characters' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if cardinality(v_holders) = 0 or not (v_holders <@ array['member', 'company', 'asset']::text[]) then
    raise exception 'holder_types takes member, company, asset' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if 'company' = any(v_holders) then
    raise exception 'company holders need the contacts block' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if 'asset' = any(v_holders) then
    raise exception 'asset holders need the assets block' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if upsert_qualification_type.valid_for_months is not null and upsert_qualification_type.valid_for_months not between 1 and 240 then
    raise exception 'valid_for_months is between 1 and 240' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if upsert_qualification_type.course_id is not null then
    raise exception 'course_id needs the courses block' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_type_save"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using upsert_qualification_type.tenant, upsert_qualification_type.key;
    end if;
  end;
  if upsert_qualification_type.type_id is null then
    v_new := not exists (select 1 from "better_supabase"."qualification_types" x where x."org_id" = upsert_qualification_type.tenant and x."key" = upsert_qualification_type.key);
    insert into "better_supabase"."qualification_types" ("org_id", "key", "name", "description", "holder_types", "valid_for_months", "evidence_required", "course_id")
    values (upsert_qualification_type.tenant, upsert_qualification_type.key, v_name, nullif(trim(upsert_qualification_type.description), ''), v_holders, upsert_qualification_type.valid_for_months, coalesce(upsert_qualification_type.evidence_required, false), upsert_qualification_type.course_id)
    on conflict ("org_id", "key") do update set
      "name" = v_name,
      "description" = nullif(trim(upsert_qualification_type.description), ''),
      "holder_types" = v_holders,
      "valid_for_months" = upsert_qualification_type.valid_for_months,
      "evidence_required" = coalesce(upsert_qualification_type.evidence_required, false),
      "course_id" = upsert_qualification_type.course_id,
      "archived_at" = null,
      "updated_at" = now()
    returning * into v_row;
  else
    v_new := false;
    update "better_supabase"."qualification_types" x set
      "key" = upsert_qualification_type.key,
      "name" = v_name,
      "description" = nullif(trim(upsert_qualification_type.description), ''),
      "holder_types" = v_holders,
      "valid_for_months" = upsert_qualification_type.valid_for_months,
      "evidence_required" = coalesce(upsert_qualification_type.evidence_required, false),
      "course_id" = upsert_qualification_type.course_id,
      "archived_at" = null,
      "updated_at" = now()
    where x."id" = upsert_qualification_type.type_id and x."org_id" = upsert_qualification_type.tenant
    returning x.* into v_row;
    if not found then
      raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
    end if;
  end if;
  if v_new then
    null;
  else
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_type_save"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_qualification_type"(uuid, text, text, text[], integer, boolean, uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_qualification_type"(uuid, text, text, text[], integer, boolean, uuid, text, uuid) to authenticated, service_role;

-- Archives a type: it takes no new holdings and leaves the gap report, and
-- its holdings stay.
create or replace function "better_supabase"."archive_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualification_types" x where x."id" = archive_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."org_id", 'qualifications.read'), false) or v_row."org_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    update "better_supabase"."qualification_types" x set "archived_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_qualification_type"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_qualification_type"(uuid) to authenticated, service_role;

-- Restores an archived type: it takes new holdings and joins the gap report
-- again.
create or replace function "better_supabase"."restore_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualification_types" x where x."id" = restore_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."org_id", 'qualifications.read'), false) or v_row."org_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    update "better_supabase"."qualification_types" x set "archived_at" = null, "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_qualification_type"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_qualification_type"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_qualification_types"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."name", x."key"), '[]'::jsonb)
  from "better_supabase"."qualification_types" x
  where x."org_id" = list_qualification_types.tenant
    and (coalesce(list_qualification_types.include_archived, false) or x."archived_at" is null)
$$;
revoke execute on function "better_supabase"."list_qualification_types"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_qualification_types"(uuid, boolean) to authenticated, service_role;

-- The organization's qualification types as a keyset page, by name (ADR 1077).
-- Row security decides what the caller sees. filters is { state (active,
-- archived), expiry (never, expires), search, sort (name, key), direction,
-- facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_qualification_types"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_qualification_types.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('state', 'expiry') then
      raise exception 'facet is one of state, expiry' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'state' then (case when x."archived_at" is null then 'active' else 'archived' end)::text when 'expiry' then (case when x."valid_for_months" is null then 'never' else 'expires' end)::text end) as v
      from "better_supabase"."qualification_types" x
      where x."org_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
      select 1 from "better_supabase"."qualification_types" x
      where x."org_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'key') then
    raise exception 'sort is one of name, key' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."org_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."org_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."org_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."org_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."org_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."key"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."key") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'QUALIFICATION_TYPE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'description', x."description", 'holderTypes', to_jsonb(x."holder_types"), 'validForMonths', x."valid_for_months", 'evidenceRequired', x."evidence_required", 'courseId', x."course_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."key"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."qualification_types" x
      where x."org_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."qualification_types" x
      where x."org_id" = page_qualification_types.tenant
        and (
      not (
        v_filters -> 'state' is not null
        and jsonb_typeof(v_filters -> 'state') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'state') = 'array'
          and jsonb_array_length(v_filters -> 'state') = 0
        )
      )
      or (case when x."archived_at" is null then 'active' else 'archived' end)::text = any((case
        when jsonb_typeof(v_filters -> 'state') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'state'))
        else array[v_filters ->> 'state']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'expiry' is not null
        and jsonb_typeof(v_filters -> 'expiry') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'expiry') = 'array'
          and jsonb_array_length(v_filters -> 'expiry') = 0
        )
      )
      or (case when x."valid_for_months" is null then 'never' else 'expires' end)::text = any((case
        when jsonb_typeof(v_filters -> 'expiry') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'expiry'))
        else array[v_filters ->> 'expiry']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_qualification_types"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_qualification_types"(uuid, jsonb) to authenticated, service_role;

-- One qualification type by id, or QUALIFICATION_TYPE_NOT_FOUND when it does
-- not exist or row security hides it.
create or replace function "better_supabase"."get_qualification_type"(type_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."qualification_types"%rowtype;
begin
  select * into v_row from "better_supabase"."qualification_types" x where x."id" = get_qualification_type.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'holderTypes', to_jsonb(v_row."holder_types"), 'validForMonths', v_row."valid_for_months", 'evidenceRequired', v_row."evidence_required", 'courseId', v_row."course_id", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_qualification_type"(uuid) from public, anon;
grant execute on function "better_supabase"."get_qualification_type"(uuid) to authenticated, service_role;

-- Says who must hold a type: target_type role (a membership role), team (a
-- team id), job_title (an employee job title, any case), asset_kind (an
-- asset kind), segment (a segment of companies) or holder (one holder id).
create or replace function "better_supabase"."create_qualification_requirement"(type_id uuid, target_type text, target_value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type "better_supabase"."qualification_types"%rowtype;
  v_row "better_supabase"."qualification_requirements"%rowtype;
  v_value text := nullif(trim(create_qualification_requirement.target_value), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_type from "better_supabase"."qualification_types" x where x."id" = create_qualification_requirement.type_id;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_type."org_id", 'qualifications.read'), false) or v_type."org_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_type."org_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if create_qualification_requirement.target_type is null or create_qualification_requirement.target_type not in ('role', 'team', 'job_title', 'asset_kind', 'segment', 'holder') then
    raise exception 'target_type is one of role, team, job_title, asset_kind, segment, holder' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
  end if;
  if v_value is null or length(v_value) > 200 then
    raise exception 'a requirement needs a target value of at most 200 characters' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
  end if;
  if create_qualification_requirement.target_type = 'role' then
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'role requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'team' then
    raise exception 'team requirements need the teams block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'team requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'job_title' then
    raise exception 'job_title requirements need the employees block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('member' = any(v_type."holder_types")) then
      raise exception 'job_title requirements apply to member holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'asset_kind' then
    raise exception 'asset_kind requirements need the assets block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('asset' = any(v_type."holder_types")) then
      raise exception 'asset_kind requirements apply to asset holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  if create_qualification_requirement.target_type = 'segment' then
    raise exception 'segment requirements need the segments block' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    if not ('company' = any(v_type."holder_types")) then
      raise exception 'segment requirements apply to company holders' using errcode = '22023', hint = 'QUALIFICATION_REQUIREMENT_INVALID';
    end if;
  end if;
  insert into "better_supabase"."qualification_requirements" ("org_id", "type_id", "target_type", "target_value")
  values (v_type."org_id", v_type."id", create_qualification_requirement.target_type, v_value)
  on conflict ("type_id", "target_type", "target_value") do nothing;
  select * into v_row from "better_supabase"."qualification_requirements" x
  where x."type_id" = v_type."id" and x."target_type" = create_qualification_requirement.target_type and x."target_value" = v_value;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'qualificationTypeId', v_row."type_id", 'targetType', v_row."target_type", 'targetValue', v_row."target_value", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."create_qualification_requirement"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."create_qualification_requirement"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."delete_qualification_requirement"(requirement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualification_requirements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualification_requirements" x where x."id" = delete_qualification_requirement.requirement_id;
  if not found then
    raise exception 'requirement not found' using errcode = 'P0002', hint = 'QUALIFICATION_REQUIREMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."org_id", 'qualifications.read'), false) or v_row."org_id" in (select better_supabase.member_organization_ids()))) then
    raise exception 'requirement not found' using errcode = 'P0002', hint = 'QUALIFICATION_REQUIREMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'qualifications.manage'), false)) then
    raise exception 'not allowed to manage qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  delete from "better_supabase"."qualification_requirements" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'qualificationTypeId', v_row."type_id", 'targetType', v_row."target_type", 'targetValue', v_row."target_value", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."delete_qualification_requirement"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_qualification_requirement"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_qualification_requirements"(type_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'qualificationTypeId', x."type_id", 'targetType', x."target_type", 'targetValue', x."target_value", 'createdAt', x."created_at") order by x."target_type", x."target_value"), '[]'::jsonb)
  from "better_supabase"."qualification_requirements" x
  where x."type_id" = list_qualification_requirements.type_id
$$;
revoke execute on function "better_supabase"."list_qualification_requirements"(uuid) from public, anon;
grant execute on function "better_supabase"."list_qualification_requirements"(uuid) to authenticated, service_role;

-- Grants a qualification to a holder (a member's user id, a company id or
-- an asset id). The holding expires valid_for_months after granted_on;
-- earlier holdings of the same type stay as history.

create or replace function "better_supabase"."grant_qualification"(tenant uuid, type_key text, holder_type text, holder_id text, granted_on date default current_date, evidence_attachment_id uuid default null, evidence_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type "better_supabase"."qualification_types"%rowtype;
  v_row "better_supabase"."qualifications"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', grant_qualification.tenant, 'qualifications.grant'), false)) then
    raise exception 'not allowed to grant qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select * into v_type from "better_supabase"."qualification_types" x
  where x."org_id" = grant_qualification.tenant and x."key" = grant_qualification.type_key and x."archived_at" is null;
  if not found then
    raise exception 'qualification type not found' using errcode = 'P0002', hint = 'QUALIFICATION_TYPE_NOT_FOUND';
  end if;
  if grant_qualification.holder_type is null or not (grant_qualification.holder_type = any(v_type."holder_types")) then
    raise exception 'the type doesn''t apply to this holder type' using errcode = '22023', hint = 'QUALIFICATION_HOLDER_INVALID';
  end if;
  if grant_qualification.holder_id is null or not (case grant_qualification.holder_type
      when 'member' then exists (select 1 from "better_supabase"."memberships" m where m."org_id" = v_type."org_id" and m."user_id"::text = grant_qualification.holder_id and m."disabled_at" is null)
      else false
    end) then
    raise exception 'the holder isn''t in this organization' using errcode = '22023', hint = 'QUALIFICATION_HOLDER_INVALID';
  end if;
  if grant_qualification.granted_on is null then
    raise exception 'granted_on is required' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  if v_type."evidence_required" and grant_qualification.evidence_attachment_id is null and nullif(trim(grant_qualification.evidence_note), '') is null then
    raise exception 'this qualification type needs evidence' using errcode = '22023', hint = 'QUALIFICATION_EVIDENCE_REQUIRED';
  end if;
  if grant_qualification.evidence_attachment_id is not null then
    raise exception 'evidence files need the attachments block' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_grant"(uuid, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text)', v_hook::oid::regproc)
        using v_type."id", grant_qualification.holder_type, grant_qualification.holder_id;
    end if;
  end;
  insert into "better_supabase"."qualifications" ("org_id", "type_id", "holder_type", "holder_id", "granted_on", "expires_on", "evidence_attachment_id", "evidence_note", "source", "granted_by")
  values (v_type."org_id", v_type."id", grant_qualification.holder_type, grant_qualification.holder_id, grant_qualification.granted_on, case when v_type."valid_for_months" is null then null else (grant_qualification.granted_on + make_interval(months => v_type."valid_for_months"))::date end, grant_qualification.evidence_attachment_id, nullif(trim(grant_qualification.evidence_note), ''), 'manual', (select auth.uid()))
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_grant"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'typeName', v_type."name", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'grantedOn', v_row."granted_on", 'expiresOn', v_row."expires_on", 'revokedAt', v_row."revoked_at", 'revokeReason', v_row."revoke_reason", 'evidenceAttachmentId', v_row."evidence_attachment_id", 'evidenceNote', v_row."evidence_note", 'source', v_row."source", 'sourceId', v_row."source_id", 'grantedBy', v_row."granted_by", 'status', case
    when v_row."revoked_at" is not null then 'revoked'
    when v_row."expires_on" is not null and v_row."expires_on" < current_date then 'expired'
    when v_row."expires_on" is not null and v_row."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."grant_qualification"(uuid, text, text, text, date, uuid, text) from public, anon;
grant execute on function "better_supabase"."grant_qualification"(uuid, text, text, text, date, uuid, text) to authenticated, service_role;

-- Revokes a holding. Revoking one already revoked changes nothing.
create or replace function "better_supabase"."revoke_qualification"(qualification_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."qualifications"%rowtype;
  v_type "better_supabase"."qualification_types"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."qualifications" x where x."id" = revoke_qualification.qualification_id;
  if not found then
    raise exception 'qualification not found' using errcode = 'P0002', hint = 'QUALIFICATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."org_id", 'qualifications.read'), false) or coalesce(v_row."holder_type" = 'member' and v_row."holder_id" = (select auth.uid())::text, false))) then
    raise exception 'qualification not found' using errcode = 'P0002', hint = 'QUALIFICATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'qualifications.grant'), false)) then
    raise exception 'not allowed to revoke qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select * into v_type from "better_supabase"."qualification_types" x where x."id" = v_row."type_id";
  if v_row."revoked_at" is null then
    declare
    v_hook regprocedure := to_regprocedure('"public"."before_qualification_revoke"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
    update "better_supabase"."qualifications" x set "revoked_at" = now(), "revoke_reason" = left(nullif(trim(revoke_qualification.reason), ''), 2000), "updated_at" = now()
    where x."id" = v_row."id"
    returning x.* into v_row;
    null;
    declare
    v_hook regprocedure := to_regprocedure('"public"."after_qualification_revoke"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'qualificationTypeId', v_row."type_id", 'typeKey', v_type."key", 'typeName', v_type."name", 'holderType', v_row."holder_type", 'holderId', v_row."holder_id", 'grantedOn', v_row."granted_on", 'expiresOn', v_row."expires_on", 'revokedAt', v_row."revoked_at", 'revokeReason', v_row."revoke_reason", 'evidenceAttachmentId', v_row."evidence_attachment_id", 'evidenceNote', v_row."evidence_note", 'source', v_row."source", 'sourceId', v_row."source_id", 'grantedBy', v_row."granted_by", 'status', case
    when v_row."revoked_at" is not null then 'revoked'
    when v_row."expires_on" is not null and v_row."expires_on" < current_date then 'expired'
    when v_row."expires_on" is not null and v_row."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."revoke_qualification"(uuid, text) from public, anon;
grant execute on function "better_supabase"."revoke_qualification"(uuid, text) to authenticated, service_role;

-- The holdings of one holder the caller may read, newest first, with each
-- one's status: valid, expiring, expired or revoked.
create or replace function "better_supabase"."qualifications_of"(holder_type text, holder_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'qualificationTypeId', x."type_id", 'typeKey', y."key", 'typeName', y."name", 'holderType', x."holder_type", 'holderId', x."holder_id", 'grantedOn', x."granted_on", 'expiresOn', x."expires_on", 'revokedAt', x."revoked_at", 'revokeReason', x."revoke_reason", 'evidenceAttachmentId', x."evidence_attachment_id", 'evidenceNote', x."evidence_note", 'source', x."source", 'sourceId', x."source_id", 'grantedBy', x."granted_by", 'status', case
    when x."revoked_at" is not null then 'revoked'
    when x."expires_on" is not null and x."expires_on" < current_date then 'expired'
    when x."expires_on" is not null and x."expires_on" <= current_date + 30 then 'expiring'
    else 'valid'
  end, 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."granted_on" desc, y."name"), '[]'::jsonb)
  from "better_supabase"."qualifications" x
  join "better_supabase"."qualification_types" y on y."id" = x."type_id"
  where x."holder_type" = qualifications_of.holder_type and x."holder_id" = qualifications_of.holder_id
$$;
revoke execute on function "better_supabase"."qualifications_of"(text, text) from public, anon;
grant execute on function "better_supabase"."qualifications_of"(text, text) to authenticated, service_role;

-- The gaps of one holder type: each (holder, type) a requirement asks for
-- and the holder doesn't hold validly, as missing, expired or expiring.
-- filters takes typeKey, teamId (members of a team), status and holderId.
-- Members may read their own gaps (holderId is their user id).
create or replace function "better_supabase"."qualification_gaps"(tenant uuid, holder_type text default 'member', filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_filters jsonb := coalesce(qualification_gaps.filters, '{}'::jsonb);
  v_holder text := nullif(v_filters ->> 'holderId', '');
  v_team text := nullif(v_filters ->> 'teamId', '');
  v_type_key text := nullif(v_filters ->> 'typeKey', '');
  v_status text := nullif(v_filters ->> 'status', '');
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', qualification_gaps.tenant, 'qualifications.read'), false)
    or (qualification_gaps.holder_type = 'member' and v_holder is not null and v_holder = (select auth.uid())::text and exists (select 1 from "better_supabase"."memberships" mm where mm."org_id" = qualification_gaps.tenant and mm."user_id" = (select auth.uid()) and mm."disabled_at" is null))) then
    raise exception 'not allowed to read qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  if v_status is not null and v_status not in ('missing', 'expired', 'expiring') then
    raise exception 'status is missing, expired or expiring' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  if v_team is not null then
    raise exception 'the teamId filter needs the teams block' using errcode = '22023', hint = 'QUALIFICATION_INVALID';
  end if;
  with holders as (
      select h.id, coalesce((select u.email::text from auth.users u where u.id::text = h.id), h.id) as title from (select ms."user_id"::text as id from "better_supabase"."memberships" ms where ms."org_id" = qualification_gaps.tenant and ms."disabled_at" is null) h where qualification_gaps.holder_type = 'member'
  ), required as (
    select distinct h.id as holder_id, h.title, y."id" as type_id, y."key" as type_key, y."name" as type_name
    from holders h
    join "better_supabase"."qualification_types" y on y."org_id" = qualification_gaps.tenant and y."archived_at" is null and qualification_gaps.holder_type = any(y."holder_types")
      and (v_type_key is null or y."key" = v_type_key)
    join "better_supabase"."qualification_requirements" rq on rq."type_id" = y."id"
    where (v_holder is null or h.id = v_holder)
      and case rq."target_type"::text
        when 'holder' then rq."target_value" = h.id
        when 'role' then qualification_gaps.holder_type = 'member' and exists (select 1 from "better_supabase"."memberships" m2 where m2."org_id" = qualification_gaps.tenant and m2."user_id"::text = h.id and m2."role"::text = rq."target_value" and m2."disabled_at" is null)
        else false
      end
  ), rated as (
    select rq.*, s.valid_until from required rq
    left join lateral (
      select max(coalesce(x."expires_on", 'infinity'::date)) as valid_until
      from "better_supabase"."qualifications" x
      where x."type_id" = rq.type_id and x."holder_type" = qualification_gaps.holder_type and x."holder_id" = rq.holder_id
        and x."revoked_at" is null and x."granted_on" <= current_date
    ) s on true
  ), gaps as (
    select rt.*, case
      when rt.valid_until is null then 'missing'
      when rt.valid_until < current_date then 'expired'
      when rt.valid_until <= current_date + 30 then 'expiring'
    end as status
    from rated rt
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'holderType', qualification_gaps.holder_type,
    'holderId', g.holder_id,
    'holderTitle', g.title,
    'typeKey', g.type_key,
    'typeName', g.type_name,
    'status', g.status,
    'expiresOn', case when g.status = 'missing' then null else g.valid_until end
  ) order by g.title, g.holder_id, g.type_name), '[]'::jsonb)
  into v_result
  from gaps g
  where g.status is not null and (v_status is null or g.status = v_status);
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."qualification_gaps"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."qualification_gaps"(uuid, text, jsonb) to authenticated, service_role;

-- The ids of the holders of one type that hold it validly on on_date, for
-- shift planning and party roles. Members of the organization may call it.
create or replace function "better_supabase"."qualified_holders"(tenant uuid, type_key text, holder_type text default 'member', on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_on date := coalesce(qualified_holders.on_date, current_date);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', qualified_holders.tenant, 'qualifications.read'), false) or exists (select 1 from "better_supabase"."memberships" mm where mm."org_id" = qualified_holders.tenant and mm."user_id" = (select auth.uid()) and mm."disabled_at" is null)) then
    raise exception 'not allowed to read qualifications' using errcode = '42501', hint = 'QUALIFICATION_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(distinct x."holder_id" order by x."holder_id"), '[]'::jsonb)
  into v_result
  from "better_supabase"."qualifications" x
  join "better_supabase"."qualification_types" y on y."id" = x."type_id"
  where y."org_id" = qualified_holders.tenant and y."key" = qualified_holders.type_key
    and x."holder_type" = qualified_holders.holder_type
    and x."granted_on" <= v_on
    and (x."expires_on" is null or x."expires_on" >= v_on)
    and (x."revoked_at" is null or x."revoked_at"::date > v_on)
    and case x."holder_type"
      when 'member' then exists (select 1 from "better_supabase"."memberships" mh where mh."org_id" = qualified_holders.tenant and mh."user_id"::text = x."holder_id" and mh."disabled_at" is null)
      else false
    end;
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."qualified_holders"(uuid, text, text, date) from public, anon;
grant execute on function "better_supabase"."qualified_holders"(uuid, text, text, date) to authenticated, service_role;

-- Reports each holding that entered the renewal window (30 days) or
-- expired without a newer holding of the type, once per holding and status.
-- Returns how many it reported. Run it daily from a job.
create or replace function "better_supabase"."notify_expiring_qualifications"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."qualifications"%rowtype;
  v_type "better_supabase"."qualification_types"%rowtype;
  v_status text;
  v_count integer := 0;
begin
  for v_row in
    select x.* from "better_supabase"."qualifications" x
    where x."revoked_at" is null and x."expires_on" is not null
      and x."expires_on" <= current_date + 30
      and x."notified_status" is distinct from (case when x."expires_on" < current_date then 'expired' else 'expiring' end)
      and not exists (
        select 1 from "better_supabase"."qualifications" n
        where n."type_id" = x."type_id" and n."holder_type" = x."holder_type" and n."holder_id" = x."holder_id"
          and n."id" <> x."id" and n."revoked_at" is null
          and (n."expires_on" is null or n."expires_on" > x."expires_on")
      )
    order by x."expires_on"
    for update of x skip locked
  loop
    v_status := case when v_row."expires_on" < current_date then 'expired' else 'expiring' end;
    select * into v_type from "better_supabase"."qualification_types" y where y."id" = v_row."type_id";
    if v_status = 'expired' then
      null;
    else
      null;
    end if;
    update "better_supabase"."qualifications" x set "notified_status" = v_status where x."id" = v_row."id";
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."notify_expiring_qualifications"() from public, anon, authenticated;
grant execute on function "better_supabase"."notify_expiring_qualifications"() to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."qualification_types" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "org_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."qualification_types" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."qualification_types" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."qualification_types" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."qualification_requirements" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))) or "org_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."qualification_requirements" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."qualification_requirements" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."qualification_requirements" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."qualifications" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or (("holder_type" = 'member' and "holder_id" = (select auth.uid())::text) or "org_id" = any(array(select better_supabase.tenant_ids_with('qualifications.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."qualifications" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."qualifications" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."qualifications" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."qualification_types"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."qualifications"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_143_qualifications.sql
-- better-supabase module: qualifications
-- @bsb-block-data qualifications
-- @bsb-hash sha256:1f1ceefd448a88336e3ab139e2cfc3cbc37f1aa636a3352e739a57f2a75c507c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('qualifications', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
