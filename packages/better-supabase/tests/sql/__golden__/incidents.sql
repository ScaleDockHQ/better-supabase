-- ==== alone: schema supabase/schemas/900_better_supabase_127_incidents.sql
-- better-supabase module: incidents
-- @bsb-block incidents@4 managed
-- @bsb-hash sha256:e7579493050fe9d9ac9cadeb34637467ef96c9896eb400e4918d8e890ad5d1c0
-- Incidents with a severity, a status timeline of updates, the components they affect and a postmortem, plus a public status page: component status, public incident updates and uptime history, readable anonymously through one function that returns only the fields marked public.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Incidents: severity, a status timeline, affected components, postmortems,
-- and a public status page read through one narrow function.

-- The services a status page reports on. status follows the worst impact of
-- the open incidents on the component; nothing else writes it.
create table "better_supabase"."incident_status_components" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_incident_status_components_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_incident_status_components_description_check check ("description" is null or length("description") <= 2000),
  "group_name" text constraint bsb_incident_status_components_group_name_check check ("group_name" is null or length("group_name") <= 100),
  -- Whether the component shows on the public status page.
  "public" boolean not null default true,
  "status" text not null default 'operational' constraint bsb_incident_status_components_status_check check ("status" in ('operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage')),
  "position" integer not null default 0,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create index "incident_status_components_tenant_idx" on "better_supabase"."incident_status_components" ("tenant_id", "position");
alter table "better_supabase"."incident_status_components" enable row level security;
revoke all on "better_supabase"."incident_status_components" from public, anon, authenticated;
grant select on "better_supabase"."incident_status_components" to authenticated;
grant all on "better_supabase"."incident_status_components" to service_role;
create policy bsb_incident_status_components_read on "better_supabase"."incident_status_components"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One row per status a component held, for the uptime history.
create table "better_supabase"."incident_status_component_history" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "component_id" uuid not null,
  "status" text not null constraint bsb_incident_status_component_history_status_check check ("status" in ('operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage')),
  "started_at" timestamptz not null default now(),
  "ended_at" timestamptz,
  constraint bsb_incident_status_component_history_check check ("ended_at" is null or "ended_at" >= "started_at"),
  foreign key ("tenant_id", "component_id") references "better_supabase"."incident_status_components" ("tenant_id", "id") on delete cascade
);
create index "incident_status_component_history_component_idx" on "better_supabase"."incident_status_component_history" ("tenant_id", "component_id", "started_at");
create unique index "incident_status_component_history_open_idx" on "better_supabase"."incident_status_component_history" ("component_id") where "ended_at" is null;
alter table "better_supabase"."incident_status_component_history" enable row level security;
revoke all on "better_supabase"."incident_status_component_history" from public, anon, authenticated;
grant select on "better_supabase"."incident_status_component_history" to authenticated;
grant all on "better_supabase"."incident_status_component_history" to service_role;
create policy bsb_incident_status_component_history_read on "better_supabase"."incident_status_component_history"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

create table "better_supabase"."incidents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "title" text not null constraint bsb_incidents_title_check check (length("title") >= 1 and length("title") <= 200),
  -- Internal detail; the public status page never shows it.
  "description" text constraint bsb_incidents_description_check check ("description" is null or length("description") <= 10000),
  "severity" text not null default 'sev3' constraint bsb_incidents_severity_check check ("severity" in ('sev1', 'sev2', 'sev3', 'sev4')),
  "status" text not null default 'investigating' constraint bsb_incidents_status_check check ("status" in ('investigating', 'identified', 'monitoring', 'resolved')),
  -- Whether the incident, its public updates and its published postmortem
  -- summary show on the public status page.
  "public" boolean not null default false,
  "commander_id" uuid,
  "started_at" timestamptz not null default now(),
  "resolved_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_incidents_check check (("status" = 'resolved') = ("resolved_at" is not null)),
  unique ("tenant_id", "id")
);
create index "incidents_tenant_idx" on "better_supabase"."incidents" ("tenant_id", "started_at" desc, "id" desc);
create index "incidents_open_idx" on "better_supabase"."incidents" ("tenant_id") where "status" <> 'resolved';
create index "incidents_commander_idx" on "better_supabase"."incidents" ("tenant_id", "commander_id") where "commander_id" is not null;
alter table "better_supabase"."incidents" enable row level security;
revoke all on "better_supabase"."incidents" from public, anon, authenticated;
grant select on "better_supabase"."incidents" to authenticated;
grant all on "better_supabase"."incidents" to service_role;
create policy bsb_incidents_read on "better_supabase"."incidents"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- The status timeline: each update sets the incident's status.
create table "better_supabase"."incident_updates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "incident_id" uuid not null,
  "status" text not null constraint bsb_incident_updates_status_check check ("status" in ('investigating', 'identified', 'monitoring', 'resolved')),
  "body" text not null constraint bsb_incident_updates_body_check check (length("body") >= 1 and length("body") <= 10000),
  "public" boolean not null default false,
  "author_id" uuid,
  -- clock_timestamp keeps the timeline in order when one transaction posts
  -- several updates.
  "created_at" timestamptz not null default clock_timestamp(),
  foreign key ("tenant_id", "incident_id") references "better_supabase"."incidents" ("tenant_id", "id") on delete cascade
);
create index "incident_updates_parent_idx" on "better_supabase"."incident_updates" ("tenant_id", "incident_id", "created_at");
create index "incident_updates_parent_lookup_idx" on "better_supabase"."incident_updates" ("incident_id", "created_at");
alter table "better_supabase"."incident_updates" enable row level security;
revoke all on "better_supabase"."incident_updates" from public, anon, authenticated;
grant select on "better_supabase"."incident_updates" to authenticated;
grant all on "better_supabase"."incident_updates" to service_role;
create policy bsb_incident_updates_read on "better_supabase"."incident_updates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

create table "better_supabase"."incident_impacts" (
  "tenant_id" uuid not null,
  "incident_id" uuid not null,
  "component_id" uuid not null,
  "impact" text not null constraint bsb_incident_impacts_impact_check check ("impact" in ('maintenance', 'degraded', 'partial_outage', 'major_outage')),
  primary key ("incident_id", "component_id"),
  foreign key ("tenant_id", "incident_id") references "better_supabase"."incidents" ("tenant_id", "id") on delete cascade,
  foreign key ("tenant_id", "component_id") references "better_supabase"."incident_status_components" ("tenant_id", "id") on delete cascade
);
create index "incident_impacts_parent_idx" on "better_supabase"."incident_impacts" ("tenant_id", "incident_id");
create index "incident_impacts_component_idx" on "better_supabase"."incident_impacts" ("tenant_id", "component_id");
alter table "better_supabase"."incident_impacts" enable row level security;
revoke all on "better_supabase"."incident_impacts" from public, anon, authenticated;
grant select on "better_supabase"."incident_impacts" to authenticated;
grant all on "better_supabase"."incident_impacts" to service_role;
create policy bsb_incident_impacts_read on "better_supabase"."incident_impacts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

create table "better_supabase"."incident_postmortems" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "incident_id" uuid not null unique,
  -- The only postmortem field a public incident's status page shows.
  "summary" text constraint bsb_incident_postmortems_summary_check check ("summary" is null or length("summary") <= 4000),
  "impact" text constraint bsb_incident_postmortems_impact_check check ("impact" is null or length("impact") <= 10000),
  "root_cause" text constraint bsb_incident_postmortems_root_cause_check check ("root_cause" is null or length("root_cause") <= 10000),
  "resolution" text constraint bsb_incident_postmortems_resolution_check check ("resolution" is null or length("resolution") <= 10000),
  "status" text not null default 'draft' constraint bsb_incident_postmortems_status_check check ("status" in ('draft', 'published')),
  "published_at" timestamptz,
  "author_id" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("tenant_id", "incident_id") references "better_supabase"."incidents" ("tenant_id", "id") on delete cascade
);
create index "incident_postmortems_tenant_idx" on "better_supabase"."incident_postmortems" ("tenant_id", "incident_id");
alter table "better_supabase"."incident_postmortems" enable row level security;
revoke all on "better_supabase"."incident_postmortems" from public, anon, authenticated;
grant select on "better_supabase"."incident_postmortems" to authenticated;
grant all on "better_supabase"."incident_postmortems" to service_role;
create policy bsb_incident_postmortems_read on "better_supabase"."incident_postmortems"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One status page per organization. Anonymous visitors read it only through
-- public_status_page(slug), never through these tables.
create table "better_supabase"."incident_status_pages" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null unique,
  "slug" text not null unique constraint bsb_incident_status_pages_slug_check check ("slug" ~ '^[a-z0-9][a-z0-9-]{1,62}$'),
  "title" text not null constraint bsb_incident_status_pages_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_incident_status_pages_description_check check ("description" is null or length("description") <= 2000),
  "published" boolean not null default false,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."incident_status_pages" enable row level security;
revoke all on "better_supabase"."incident_status_pages" from public, anon, authenticated;
grant select on "better_supabase"."incident_status_pages" to authenticated;
grant all on "better_supabase"."incident_status_pages" to service_role;
create policy bsb_incident_status_pages_read on "better_supabase"."incident_status_pages"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- The regulatory reporting profile of an incident: which regimes apply, when
-- the organization became aware, and the facts that move a deadline.
create table "better_supabase"."incident_regulatory_profiles" (
  "incident_id" uuid primary key references "better_supabase"."incidents" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "regimes" text[] not null default '{}' constraint bsb_incident_regulatory_profiles_regimes_check check ("regimes" <@ array['nis2', 'dora', 'cra']),
  "aware_at" timestamptz not null,
  "classification" text constraint bsb_incident_regulatory_profiles_classification_check check ("classification" is null or "classification" in ('major', 'non_major')),
  "classified_at" timestamptz,
  "significant" boolean not null default false,
  "actively_exploited" boolean not null default false,
  "measure_available_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create index "incident_regulatory_profiles_tenant_idx" on "better_supabase"."incident_regulatory_profiles" ("tenant_id");
alter table "better_supabase"."incident_regulatory_profiles" enable row level security;
revoke all on "better_supabase"."incident_regulatory_profiles" from public, anon, authenticated;
grant select on "better_supabase"."incident_regulatory_profiles" to authenticated;
grant all on "better_supabase"."incident_regulatory_profiles" to service_role;
create policy bsb_incident_regulatory_profiles_read on "better_supabase"."incident_regulatory_profiles"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One row per deadline. A submission fills submitted_at and the reference the
-- authority gave; reminder_id is the reminder that warns the commander.
create table "better_supabase"."incident_regulatory_filings" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "incident_id" uuid not null references "better_supabase"."incidents" ("id") on delete cascade,
  "regime" text not null constraint bsb_incident_regulatory_filings_regime_check check ("regime" in ('nis2', 'dora', 'cra')),
  "stage" text not null constraint bsb_incident_regulatory_filings_stage_check check ("stage" in ('early_warning', 'notification', 'initial', 'intermediate', 'final')),
  "due_at" timestamptz,
  "reminder_id" uuid,
  "submitted_at" timestamptz,
  "submitted_by" uuid,
  "reference" text constraint bsb_incident_regulatory_filings_reference_check check ("reference" is null or length("reference") <= 200),
  "notes" text constraint bsb_incident_regulatory_filings_notes_check check ("notes" is null or length("notes") <= 5000),
  "created_at" timestamptz not null default now(),
  unique ("incident_id", "regime", "stage")
);
create index "incident_regulatory_filings_tenant_idx" on "better_supabase"."incident_regulatory_filings" ("tenant_id", "due_at") where "submitted_at" is null;
alter table "better_supabase"."incident_regulatory_filings" enable row level security;
revoke all on "better_supabase"."incident_regulatory_filings" from public, anon, authenticated;
grant select on "better_supabase"."incident_regulatory_filings" to authenticated;
grant all on "better_supabase"."incident_regulatory_filings" to service_role;
create policy bsb_incident_regulatory_filings_read on "better_supabase"."incident_regulatory_filings"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- Sets each component's status to the worst impact of the open incidents on
-- it, and keeps the uptime history in step.
create or replace function "better_supabase"."incident_refresh_components"(component_ids uuid[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_component "better_supabase"."incident_status_components"%rowtype;
  v_status text;
begin
  for v_component in
    select * from "better_supabase"."incident_status_components" x where x."id" = any(incident_refresh_components.component_ids) for update
  loop
    select coalesce(
      (array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], im."impact"))],
      'operational'
    ) into v_status
    from "better_supabase"."incident_impacts" im
    join "better_supabase"."incidents" ii on ii."id" = im."incident_id"
    where im."component_id" = v_component."id" and ii."status" <> 'resolved';
    continue when v_status = v_component."status";
    update "better_supabase"."incident_status_components" x set "status" = v_status, "updated_at" = now()
      where x."id" = v_component."id";
    update "better_supabase"."incident_status_component_history" x set "ended_at" = now()
      where x."component_id" = v_component."id" and x."ended_at" is null;
    insert into "better_supabase"."incident_status_component_history" ("tenant_id", "component_id", "status")
    values (v_component."tenant_id", v_component."id", v_status);
    null;
  end loop;
end;
$$;
revoke execute on function "better_supabase"."incident_refresh_components"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."incident_refresh_components"(uuid[]) to service_role;

-- Replaces an incident's impacts with [{ componentId, impact }] and refreshes
-- the components it touched before and after.
create or replace function "better_supabase"."incident_apply_impacts"(incident_id uuid, impacts jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_before uuid[];
  v_item jsonb;
  v_component uuid;
begin
  select * into v_row from "better_supabase"."incidents" x where x."id" = incident_apply_impacts.incident_id;
  if jsonb_typeof(coalesce(incident_apply_impacts.impacts, '[]'::jsonb)) <> 'array' then
    raise exception 'impacts must be an array' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(array_agg(x."component_id"), '{}') into v_before
    from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id";
  delete from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id";
  for v_item in select value from jsonb_array_elements(coalesce(incident_apply_impacts.impacts, '[]'::jsonb))
  loop
    v_component := nullif(v_item ->> 'componentId', '')::uuid;
    if not exists (
      select 1 from "better_supabase"."incident_status_components" x where x."id" = v_component and x."tenant_id" = v_row."tenant_id"
    ) then
      raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
    end if;
    if coalesce(v_item ->> 'impact', '') not in ('maintenance', 'degraded', 'partial_outage', 'major_outage') then
      raise exception 'impact must be degraded, partial_outage, major_outage or maintenance' using errcode = '22023', hint = 'INCIDENTS_INVALID';
    end if;
    insert into "better_supabase"."incident_impacts" ("tenant_id", "incident_id", "component_id", "impact")
    values (v_row."tenant_id", v_row."id", v_component, v_item ->> 'impact')
    on conflict ("incident_id", "component_id") do update set "impact" = excluded."impact";
  end loop;
  perform "better_supabase"."incident_refresh_components"(
    v_before || array(select x."component_id" from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id")
  );
end;
$$;
revoke execute on function "better_supabase"."incident_apply_impacts"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."incident_apply_impacts"(uuid, jsonb) to service_role;

-- Creates a component by name, or changes one (component_id).
create or replace function "better_supabase"."upsert_status_component"(tenant uuid, name text, description text default null, group_name text default null, is_public boolean default true, sort_position integer default 0, component_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incident_status_components"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_status_component.tenant, 'incidents.manage'), false)) then
    raise exception 'not allowed to manage status components' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if nullif(trim(upsert_status_component.name), '') is null then
    raise exception 'a component needs a name' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if upsert_status_component.component_id is null then
    insert into "better_supabase"."incident_status_components" ("tenant_id", "name", "description", "group_name", "public", "position")
    values (upsert_status_component.tenant, trim(upsert_status_component.name), upsert_status_component.description,
      nullif(trim(upsert_status_component.group_name), ''), coalesce(upsert_status_component.is_public, true), coalesce(upsert_status_component.sort_position, 0))
    returning * into v_row;
    insert into "better_supabase"."incident_status_component_history" ("tenant_id", "component_id", "status")
    values (v_row."tenant_id", v_row."id", v_row."status");
  else
    update "better_supabase"."incident_status_components" x set "name" = trim(upsert_status_component.name), "description" = upsert_status_component.description,
      "group_name" = nullif(trim(upsert_status_component.group_name), ''), "public" = coalesce(upsert_status_component.is_public, true),
      "position" = coalesce(upsert_status_component.sort_position, 0), "updated_at" = now()
      where x."id" = upsert_status_component.component_id and x."tenant_id" = upsert_status_component.tenant
      returning * into v_row;
    if not found then
      raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'group', v_row."group_name", 'public', v_row."public", 'status', v_row."status", 'position', v_row."position", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_status_component"(uuid, text, text, text, boolean, integer, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_status_component"(uuid, text, text, text, boolean, integer, uuid) to authenticated, service_role;

create or replace function "better_supabase"."delete_status_component"(component_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incident_status_components"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incident_status_components" x where x."id" = delete_status_component.component_id;
  if not found then
    raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.manage'), false)) then
    raise exception 'not allowed to manage status components' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  delete from "better_supabase"."incident_status_components" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'deleted', true);
end;
$$;
revoke execute on function "better_supabase"."delete_status_component"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_status_component"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_status_components"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'group', x."group_name", 'public', x."public", 'status', x."status", 'position', x."position", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."position", x."name"), '[]'::jsonb)
  from "better_supabase"."incident_status_components" x
  where x."tenant_id" = list_status_components.tenant
$$;
revoke execute on function "better_supabase"."list_status_components"(uuid) from public, anon;
grant execute on function "better_supabase"."list_status_components"(uuid) to authenticated, service_role;

-- Opens an incident. attrs: title (required), description, severity (sev1
-- to sev4, default sev3), public, commanderId, message (the first timeline
-- update) and impacts ([{ componentId, impact }]).

create or replace function "better_supabase"."open_incident"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_claims text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_incident.tenant, 'incidents.write'), false)) then
    raise exception 'not allowed to open incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(open_incident.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if nullif(trim(open_incident.attrs ->> 'title'), '') is null then
    raise exception 'an incident needs a title' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if coalesce(open_incident.attrs ->> 'severity', 'sev3') not in ('sev1', 'sev2', 'sev3', 'sev4') then
    raise exception 'severity must be sev1, sev2, sev3 or sev4' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if open_incident.attrs ? 'commanderId' and open_incident.attrs ->> 'commanderId' is not null
    and not exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = open_incident.tenant and mm."user_id" = (open_incident.attrs ->> 'commanderId')::uuid) then
    raise exception 'the commander must be a member of the organization' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "better_supabase"."incidents" ("tenant_id", "title", "description", "severity", "public", "commander_id", "created_by")
  values (open_incident.tenant, trim(open_incident.attrs ->> 'title'), open_incident.attrs ->> 'description',
    coalesce(open_incident.attrs ->> 'severity', 'sev3'), coalesce((open_incident.attrs ->> 'public')::boolean, false),
    (open_incident.attrs ->> 'commanderId')::uuid, auth.uid())
  returning * into v_row;
  if nullif(trim(open_incident.attrs ->> 'message'), '') is not null then
    insert into "better_supabase"."incident_updates" ("tenant_id", "incident_id", "status", "body", "public", "author_id")
    values (v_row."tenant_id", v_row."id", v_row."status", trim(open_incident.attrs ->> 'message'), v_row."public", auth.uid());
  end if;
  perform "better_supabase"."incident_apply_impacts"(v_row."id", open_incident.attrs -> 'impacts');
  null;
  if v_row."commander_id" is not null and v_row."commander_id" is distinct from auth.uid() then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."open_incident"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."open_incident"(uuid, jsonb) to authenticated, service_role;

-- Changes an incident. attrs: title, description, severity, public and
-- commanderId; a key left out keeps its value. The status moves only
-- through post_incident_update.

create or replace function "better_supabase"."update_incident"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = update_incident.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(update_incident.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ? 'title' and nullif(trim(update_incident.attrs ->> 'title'), '') is null then
    raise exception 'an incident needs a title' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ? 'severity' and coalesce(update_incident.attrs ->> 'severity', '') not in ('sev1', 'sev2', 'sev3', 'sev4') then
    raise exception 'severity must be sev1, sev2, sev3 or sev4' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ->> 'commanderId' is not null
    and not exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = v_row."tenant_id" and mm."user_id" = (update_incident.attrs ->> 'commanderId')::uuid) then
    raise exception 'the commander must be a member of the organization' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  update "better_supabase"."incidents" x set
    "title" = case when update_incident.attrs ? 'title' then trim(update_incident.attrs ->> 'title') else x."title" end,
    "description" = case when update_incident.attrs ? 'description' then update_incident.attrs ->> 'description' else x."description" end,
    "severity" = case when update_incident.attrs ? 'severity' then update_incident.attrs ->> 'severity' else x."severity" end,
    "public" = case when update_incident.attrs ? 'public' then coalesce((update_incident.attrs ->> 'public')::boolean, false) else x."public" end,
    "commander_id" = case when update_incident.attrs ? 'commanderId' then (update_incident.attrs ->> 'commanderId')::uuid else x."commander_id" end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."update_incident"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_incident"(uuid, jsonb) to authenticated, service_role;

-- Adds a timeline update and moves the incident to its status (null keeps
-- the current one). is_public defaults to the incident's own flag; a public
-- update on a private incident still stays off the status page.
create or replace function "better_supabase"."post_incident_update"(incident_id uuid, status text, body text, is_public boolean default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_from text;
  v_update "better_supabase"."incident_updates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = post_incident_update.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to update incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if post_incident_update.status is not null and post_incident_update.status not in ('investigating', 'identified', 'monitoring', 'resolved') then
    raise exception 'status must be investigating, identified, monitoring or resolved' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if nullif(trim(post_incident_update.body), '') is null then
    raise exception 'an update needs a body' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_from := v_row."status";
  update "better_supabase"."incidents" x set
    "status" = coalesce(post_incident_update.status, x."status"),
    "resolved_at" = case
      when coalesce(post_incident_update.status, x."status") <> 'resolved' then null
      else coalesce(x."resolved_at", now())
    end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  insert into "better_supabase"."incident_updates" ("tenant_id", "incident_id", "status", "body", "public", "author_id")
  values (v_row."tenant_id", v_row."id", v_row."status", trim(post_incident_update.body),
    coalesce(post_incident_update.is_public, v_row."public"), auth.uid())
  returning * into v_update;
  if v_from is distinct from v_row."status" then
    perform "better_supabase"."incident_refresh_components"(
      array(select x."component_id" from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id")
    );
  end if;
  null;
  if v_row."status" = 'resolved' and v_from <> 'resolved' then
    null;
  end if;
  return jsonb_build_object('id', v_update."id", 'incidentId', v_update."incident_id", 'status', v_update."status", 'body', v_update."body", 'public', v_update."public", 'authorId', v_update."author_id", 'createdAt', v_update."created_at");
end;
$$;
revoke execute on function "better_supabase"."post_incident_update"(uuid, text, text, boolean) from public, anon;
grant execute on function "better_supabase"."post_incident_update"(uuid, text, text, boolean) to authenticated, service_role;

create or replace function "better_supabase"."set_incident_impacts"(incident_id uuid, impacts jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
begin
  select * into v_row from "better_supabase"."incidents" x where x."id" = set_incident_impacts.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  perform "better_supabase"."incident_apply_impacts"(v_row."id", set_incident_impacts.impacts);
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."set_incident_impacts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_incident_impacts"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_incident"(incident_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) || jsonb_build_object(
    'updates', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'incidentId', y."incident_id", 'status', y."status", 'body', y."body", 'public', y."public", 'authorId', y."author_id", 'createdAt', y."created_at") order by y."created_at", y."id"), '[]'::jsonb) from "better_supabase"."incident_updates" y where y."incident_id" = x."id"),
    'postmortem', (select jsonb_build_object('id', z."id", 'incidentId', z."incident_id", 'summary', z."summary", 'impact', z."impact", 'rootCause', z."root_cause", 'resolution', z."resolution", 'actions', '[]'::jsonb, 'status', z."status", 'publishedAt', z."published_at", 'authorId', z."author_id", 'createdAt', z."created_at", 'updatedAt', z."updated_at") from "better_supabase"."incident_postmortems" z where z."incident_id" = x."id")
  )
  from "better_supabase"."incidents" x
  where x."id" = get_incident.incident_id
$$;
revoke execute on function "better_supabase"."get_incident"(uuid) from public, anon;
grant execute on function "better_supabase"."get_incident"(uuid) to authenticated, service_role;

-- The incidents, newest first. status: open, resolved or null for both;
-- before and before_id: the startedAt and id of the last row of the previous
-- page.

create or replace function "better_supabase"."list_incidents"(tenant uuid, status text default null, severity text default null, component_id uuid default null, before timestamptz default null, before_id uuid default null, page_size integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(row_json order by started desc, id desc), '[]'::jsonb)
  from (
    select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as row_json, x."started_at" as started, x."id" as id
    from "better_supabase"."incidents" x
    where x."tenant_id" = list_incidents.tenant
      and (list_incidents.status is null
        or (list_incidents.status = 'open' and x."status" <> 'resolved')
        or (list_incidents.status = 'resolved' and x."status" = 'resolved'))
      and (list_incidents.severity is null or x."severity" = list_incidents.severity)
      and (list_incidents.component_id is null or exists (
        select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and y."component_id" = list_incidents.component_id
      ))
      and (list_incidents.before is null or (x."started_at", x."id") < (list_incidents.before, coalesce(list_incidents.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."started_at" desc, x."id" desc
    limit least(greatest(coalesce(list_incidents.page_size, 50), 1), 200)
  ) page
$$;
revoke execute on function "better_supabase"."list_incidents"(uuid, text, text, uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_incidents"(uuid, text, text, uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- The incidents as a keyset page (ADR 0749, 0949), newest first. filters is {
-- status, severity, componentId (each a value or a list of them), search
-- (title), sort, direction, facet, count, limit, after, paged, total,
-- totalCap }. Runs with the caller's rights, as list_incidents does.
create or replace function "better_supabase"."page_incidents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_incidents.filters, '{}'::jsonb);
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
  if jsonb_typeof(v_filters) <> 'object' then
    raise exception 'filters must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'componentId') = 'array' then v_filters -> 'componentId'
          when jsonb_typeof(v_filters -> 'componentId') in ('string', 'number') then jsonb_build_array(v_filters -> 'componentId')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'componentId must be a uuid' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'severity') then
      raise exception 'facet is one of status, severity' using errcode = '22023', hint = 'INCIDENTS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'severity' then (x."severity")::text end) as v
      from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startedAt', 'severity') then
    raise exception 'sort is one of startedAt, severity' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'severity' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."severity")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."severity" >= (v_after ->> 0)::text
          and (
            (x."severity" > (v_after ->> 0)::text)
            or (x."severity" = (v_after ->> 0)::text and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."severity" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'severity' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."severity")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."severity", x."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."severity" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_incidents"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_incidents"(uuid, jsonb) to authenticated, service_role;

-- Writes the incident's postmortem. attrs: summary, impact, rootCause,
-- resolution; a key left out keeps its value. Action items are tasks:
-- create_incident_postmortem_action writes them.
create or replace function "better_supabase"."upsert_incident_postmortem"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_post "better_supabase"."incident_postmortems"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = upsert_incident_postmortem.incident_id;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to write postmortems' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_incident_postmortem.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if upsert_incident_postmortem.attrs ? 'actionItems' then
    raise exception 'actionItems was removed: create_incident_postmortem_action writes action items as tasks' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "better_supabase"."incident_postmortems" ("tenant_id", "incident_id", "author_id")
  values (v_row."tenant_id", v_row."id", auth.uid())
  on conflict ("incident_id") do nothing;
  update "better_supabase"."incident_postmortems" x set
    "summary" = case when upsert_incident_postmortem.attrs ? 'summary' then upsert_incident_postmortem.attrs ->> 'summary' else x."summary" end,
    "impact" = case when upsert_incident_postmortem.attrs ? 'impact' then upsert_incident_postmortem.attrs ->> 'impact' else x."impact" end,
    "root_cause" = case when upsert_incident_postmortem.attrs ? 'rootCause' then upsert_incident_postmortem.attrs ->> 'rootCause' else x."root_cause" end,
    "resolution" = case when upsert_incident_postmortem.attrs ? 'resolution' then upsert_incident_postmortem.attrs ->> 'resolution' else x."resolution" end,
    "updated_at" = now()
    where x."incident_id" = v_row."id"
    returning * into v_post;
  return jsonb_build_object('id', v_post."id", 'incidentId', v_post."incident_id", 'summary', v_post."summary", 'impact', v_post."impact", 'rootCause', v_post."root_cause", 'resolution', v_post."resolution", 'actions', '[]'::jsonb, 'status', v_post."status", 'publishedAt', v_post."published_at", 'authorId', v_post."author_id", 'createdAt', v_post."created_at", 'updatedAt', v_post."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_incident_postmortem"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_incident_postmortem"(uuid, jsonb) to authenticated, service_role;

-- Publishes a resolved incident's postmortem. A public incident's status page
-- then shows its summary.
create or replace function "better_supabase"."publish_incident_postmortem"(incident_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_post "better_supabase"."incident_postmortems"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = publish_incident_postmortem.incident_id;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.manage'), false)) then
    raise exception 'not allowed to publish postmortems' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if v_row."status" <> 'resolved' then
    raise exception 'only a resolved incident''s postmortem can be published' using errcode = '55000', hint = 'INCIDENT_NOT_RESOLVED';
  end if;
  update "better_supabase"."incident_postmortems" x set "status" = 'published', "published_at" = coalesce(x."published_at", now()), "updated_at" = now()
    where x."incident_id" = v_row."id"
    returning * into v_post;
  if not found then
    raise exception 'the incident has no postmortem' using errcode = 'P0002', hint = 'INCIDENT_POSTMORTEM_NOT_FOUND';
  end if;
  null;
  return jsonb_build_object('id', v_post."id", 'incidentId', v_post."incident_id", 'summary', v_post."summary", 'impact', v_post."impact", 'rootCause', v_post."root_cause", 'resolution', v_post."resolution", 'actions', '[]'::jsonb, 'status', v_post."status", 'publishedAt', v_post."published_at", 'authorId', v_post."author_id", 'createdAt', v_post."created_at", 'updatedAt', v_post."updated_at");
end;
$$;
revoke execute on function "better_supabase"."publish_incident_postmortem"(uuid) from public, anon;
grant execute on function "better_supabase"."publish_incident_postmortem"(uuid) to authenticated, service_role;
-- Plans the filings of an incident from its profile. NIS2 (Art. 23) applies
-- to a significant incident: early warning (24 hours), notification (72 hours)
-- and final report (one month after the notification). DORA (Art. 19) applies
-- to a major incident: initial notification (4 hours from classifying it as
-- major, at most 24 hours from awareness), intermediate report (72 hours after
-- the initial one) and final report (one month after the intermediate one).
-- CRA (Art. 14): early warning (24 hours) and notification (72 hours), then
-- the final report 14 days after a corrective measure is available for an
-- actively exploited vulnerability, or one month after the notification for a
-- severe incident. An unsubmitted filing whose regime no longer applies is
-- removed; submitted filings keep their dates.
create or replace function "better_supabase"."plan_incident_filings"(incident_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_inc "better_supabase"."incidents";
  v_p "better_supabase"."incident_regulatory_profiles";
  v_filing "better_supabase"."incident_regulatory_filings";
  v_plan jsonb := '[]'::jsonb;
  v_keys text[];
  v_due timestamptz;
  v_initial_due timestamptz;
  v_initial_sub timestamptz;
  v_inter_due timestamptz;
  v_inter_sub timestamptz;
  v_notice_sub timestamptz;
  v_cra_notice_sub timestamptz;
  v_el jsonb;
  v_user uuid;
  v_at timestamptz;
  v_reminder uuid;
begin
  select * into v_inc from "better_supabase"."incidents" x where x."id" = plan_incident_filings.incident_id;
  select * into v_p from "better_supabase"."incident_regulatory_profiles" x where x."incident_id" = plan_incident_filings.incident_id;
  if v_p."incident_id" is null then
    return;
  end if;
  v_user := coalesce(v_inc."commander_id", v_inc."created_by", auth.uid());
  if 'nis2' = any(v_p."regimes") and v_p."significant" then
    select x."submitted_at" into v_notice_sub from "better_supabase"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'nis2' and x."stage" = 'notification';
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'early_warning', 'due', v_p."aware_at" + interval '24 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'notification', 'due', v_p."aware_at" + interval '72 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'final', 'due', coalesce(v_notice_sub, v_p."aware_at" + interval '72 hours') + interval '1 month'));
  end if;
  if 'dora' = any(v_p."regimes") and v_p."classification" = 'major' then
    v_initial_due := v_p."aware_at" + interval '24 hours';
    if v_p."classified_at" is not null then
      v_initial_due := least(v_initial_due, v_p."classified_at" + interval '4 hours');
    end if;
    select x."submitted_at" into v_initial_sub from "better_supabase"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'dora' and x."stage" = 'initial';
    v_inter_due := coalesce(v_initial_sub, v_initial_due) + interval '72 hours';
    select x."submitted_at" into v_inter_sub from "better_supabase"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'dora' and x."stage" = 'intermediate';
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'initial', 'due', v_initial_due))
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'intermediate', 'due', v_inter_due))
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'final', 'due', coalesce(v_inter_sub, v_inter_due) + interval '1 month'));
  end if;
  if 'cra' = any(v_p."regimes") then
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'early_warning', 'due', v_p."aware_at" + interval '24 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'notification', 'due', v_p."aware_at" + interval '72 hours'));
    if not v_p."actively_exploited" then
      -- A severe incident: one month after the notification (Art. 14(4)(c)).
      select x."submitted_at" into v_cra_notice_sub from "better_supabase"."incident_regulatory_filings" x
      where x."incident_id" = v_inc."id" and x."regime" = 'cra' and x."stage" = 'notification';
      v_plan := v_plan || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'final', 'due', coalesce(v_cra_notice_sub, v_p."aware_at" + interval '72 hours') + interval '1 month'));
    elsif v_p."measure_available_at" is not null then
      -- An actively exploited vulnerability: 14 days after a corrective or
      -- mitigating measure is available (Art. 14(2)(c)).
      v_plan := v_plan || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'final', 'due', v_p."measure_available_at" + interval '14 days'));
    end if;
  end if;
  select coalesce(array_agg(e ->> 'regime' || ':' || (e ->> 'stage')), '{}') into v_keys from jsonb_array_elements(v_plan) e;
  delete from "better_supabase"."incident_regulatory_filings" x
  where x."incident_id" = v_inc."id" and x."submitted_at" is null
    and not (x."regime" || ':' || x."stage" = any(v_keys));
  for v_el in select e from jsonb_array_elements(v_plan) e loop
    v_due := (v_el ->> 'due')::timestamptz;
    insert into "better_supabase"."incident_regulatory_filings" as fl ("tenant_id", "incident_id", "regime", "stage", "due_at")
    values (v_inc."tenant_id", v_inc."id", v_el ->> 'regime', v_el ->> 'stage', v_due)
    on conflict ("incident_id", "regime", "stage") do update set "due_at" = excluded."due_at"
    where fl."submitted_at" is null;
  end loop;
end;
$$;
revoke execute on function "better_supabase"."plan_incident_filings"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."plan_incident_filings"(uuid) to service_role;

-- Saves the regulatory reporting profile of an incident and plans its
-- filings. attrs: regimes (nis2, dora, cra), awareAt, classification (major or
-- non_major), classifiedAt, significant, activelyExploited and
-- measureAvailableAt; a key left out keeps its value. The first save needs
-- regimes and awareAt.
create or replace function "better_supabase"."upsert_incident_regulatory_profile"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_inc "better_supabase"."incidents";
  v_old "better_supabase"."incident_regulatory_profiles";
  v_row "better_supabase"."incident_regulatory_profiles";
  v_regimes text[];
  v_aware timestamptz;
  v_class text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_inc from "better_supabase"."incidents" x where x."id" = upsert_incident_regulatory_profile.incident_id;
  if v_inc."id" is null then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_inc."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_inc."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change the regulatory profile' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if upsert_incident_regulatory_profile.attrs is null or jsonb_typeof(upsert_incident_regulatory_profile.attrs) <> 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select * into v_old from "better_supabase"."incident_regulatory_profiles" x where x."incident_id" = v_inc."id";
  if upsert_incident_regulatory_profile.attrs ? 'regimes' then
    select coalesce(array_agg(distinct e), '{}') into v_regimes
    from jsonb_array_elements_text(upsert_incident_regulatory_profile.attrs -> 'regimes') e;
  else
    v_regimes := v_old."regimes";
  end if;
  if v_regimes is null or not (v_regimes <@ array['nis2', 'dora', 'cra']) then
    raise exception 'regimes must list nis2, dora or cra' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_aware := coalesce((upsert_incident_regulatory_profile.attrs ->> 'awareAt')::timestamptz, v_old."aware_at");
  if v_aware is null then
    raise exception 'awareAt is required: when the organization became aware of the incident' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_class := case when upsert_incident_regulatory_profile.attrs ? 'classification' then upsert_incident_regulatory_profile.attrs ->> 'classification' else v_old."classification" end;
  if v_class is not null and v_class not in ('major', 'non_major') then
    raise exception 'classification must be major or non_major' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "better_supabase"."incident_regulatory_profiles" ("incident_id", "tenant_id", "regimes", "aware_at", "classification", "classified_at", "significant", "actively_exploited", "measure_available_at")
  values (v_inc."id", v_inc."tenant_id", v_regimes, v_aware, v_class,
    case when upsert_incident_regulatory_profile.attrs ? 'classifiedAt' then (upsert_incident_regulatory_profile.attrs ->> 'classifiedAt')::timestamptz else v_old."classified_at" end,
    coalesce((upsert_incident_regulatory_profile.attrs ->> 'significant')::boolean, v_old."significant", false),
    coalesce((upsert_incident_regulatory_profile.attrs ->> 'activelyExploited')::boolean, v_old."actively_exploited", false),
    case when upsert_incident_regulatory_profile.attrs ? 'measureAvailableAt' then (upsert_incident_regulatory_profile.attrs ->> 'measureAvailableAt')::timestamptz else v_old."measure_available_at" end)
  on conflict ("incident_id") do update set
    "regimes" = excluded."regimes", "aware_at" = excluded."aware_at", "classification" = excluded."classification",
    "classified_at" = excluded."classified_at", "significant" = excluded."significant",
    "actively_exploited" = excluded."actively_exploited", "measure_available_at" = excluded."measure_available_at",
    "updated_at" = now()
  returning * into v_row;
  perform "better_supabase"."plan_incident_filings"(v_inc."id");
  null;
  return jsonb_build_object('incidentId', v_row."incident_id", 'organizationId', v_row."tenant_id", 'regimes', to_jsonb(v_row."regimes"), 'awareAt', v_row."aware_at", 'classification', v_row."classification", 'classifiedAt', v_row."classified_at", 'significant', v_row."significant", 'activelyExploited', v_row."actively_exploited", 'measureAvailableAt', v_row."measure_available_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('filings', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'incidentId', y."incident_id", 'regime', y."regime", 'stage', y."stage", 'dueAt', y."due_at", 'submittedAt', y."submitted_at", 'submittedBy', y."submitted_by", 'reference', y."reference", 'notes', y."notes", 'createdAt', y."created_at") order by y."due_at" nulls last, y."regime", y."stage") from "better_supabase"."incident_regulatory_filings" y where y."incident_id" = v_row."incident_id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."upsert_incident_regulatory_profile"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_incident_regulatory_profile"(uuid, jsonb) to authenticated, service_role;

-- The regulatory profile of an incident with its filings, or null.
create or replace function "better_supabase"."get_incident_regulatory_profile"(incident_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('incidentId', x."incident_id", 'organizationId', x."tenant_id", 'regimes', to_jsonb(x."regimes"), 'awareAt', x."aware_at", 'classification', x."classification", 'classifiedAt', x."classified_at", 'significant', x."significant", 'activelyExploited', x."actively_exploited", 'measureAvailableAt', x."measure_available_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('filings', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'incidentId', y."incident_id", 'regime', y."regime", 'stage', y."stage", 'dueAt', y."due_at", 'submittedAt', y."submitted_at", 'submittedBy', y."submitted_by", 'reference', y."reference", 'notes', y."notes", 'createdAt', y."created_at") order by y."due_at" nulls last, y."regime", y."stage") from "better_supabase"."incident_regulatory_filings" y where y."incident_id" = x."incident_id"), '[]'::jsonb))
  from "better_supabase"."incident_regulatory_profiles" x
  where x."incident_id" = get_incident_regulatory_profile.incident_id
$$;
revoke execute on function "better_supabase"."get_incident_regulatory_profile"(uuid) from public, anon;
grant execute on function "better_supabase"."get_incident_regulatory_profile"(uuid) to authenticated, service_role;

-- The filings of an organization, the earliest deadline first. Without
-- pending, only the ones not submitted yet.
create or replace function "better_supabase"."list_incident_filings"(tenant uuid, pending boolean default true)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_incident_filings.tenant, 'incidents.read'), false)) then
    raise exception 'not allowed to read incident filings' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'incidentId', x."incident_id", 'regime', x."regime", 'stage', x."stage", 'dueAt', x."due_at", 'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by", 'reference', x."reference", 'notes', x."notes", 'createdAt', x."created_at") order by x."due_at" nulls last, x."id")
    from "better_supabase"."incident_regulatory_filings" x
    where x."tenant_id" = list_incident_filings.tenant
      and (coalesce(list_incident_filings.pending, true) is false or x."submitted_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_incident_filings"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_incident_filings"(uuid, boolean) to authenticated, service_role;

-- Records that a filing was submitted to the authority: when, by whom and the
-- reference the authority gave. A later stage's deadline then counts from it,
-- and the reminder for the filing is removed.
-- @bsb-human-only
create or replace function "better_supabase"."submit_incident_filing"(incident_id uuid, regime text, stage text, reference text default null, notes text default null, submitted_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."incident_regulatory_filings";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incident_regulatory_filings" x
  where x."incident_id" = submit_incident_filing.incident_id and x."regime" = submit_incident_filing.regime and x."stage" = submit_incident_filing.stage
  for update;
  if v_row."id" is null then
    raise exception 'no such filing is planned for this incident' using errcode = 'P0002', hint = 'INCIDENT_FILING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'no such filing is planned for this incident' using errcode = 'P0002', hint = 'INCIDENT_FILING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to record a filing' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if v_row."submitted_at" is not null then
    raise exception 'this filing was submitted already' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if length(submit_incident_filing.reference) > 200 or length(submit_incident_filing.notes) > 5000 then
    raise exception 'the reference holds at most 200 characters and the notes 5000' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  update "better_supabase"."incident_regulatory_filings" x
  set "submitted_at" = coalesce(submit_incident_filing.submitted_at, now()), "submitted_by" = auth.uid(),
    "reference" = nullif(trim(submit_incident_filing.reference), ''), "notes" = nullif(trim(submit_incident_filing.notes), '')
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase"."plan_incident_filings"(v_row."incident_id");
  select * into v_row from "better_supabase"."incident_regulatory_filings" x where x."id" = v_row."id";
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'incidentId', v_row."incident_id", 'regime', v_row."regime", 'stage', v_row."stage", 'dueAt', v_row."due_at", 'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by", 'reference', v_row."reference", 'notes', v_row."notes", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."submit_incident_filing"(uuid, text, text, text, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."submit_incident_filing"(uuid, text, text, text, text, timestamptz) to authenticated, service_role;

-- Creates or changes the organization's status page. A slug another
-- organization uses fails with STATUS_PAGE_SLUG_TAKEN.
create or replace function "better_supabase"."upsert_status_page"(tenant uuid, slug text, title text, description text default null, published boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incident_status_pages"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_status_page.tenant, 'incidents.manage'), false)) then
    raise exception 'not allowed to manage the status page' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if upsert_status_page.slug is null or upsert_status_page.slug !~ '^[a-z0-9][a-z0-9-]{1,62}$' then
    raise exception 'the slug takes 2 to 63 lowercase letters, digits and dashes' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."incident_status_pages" x where x."slug" = upsert_status_page.slug and x."tenant_id" <> upsert_status_page.tenant
  ) then
    raise exception 'another organization uses this slug' using errcode = '23505', hint = 'STATUS_PAGE_SLUG_TAKEN';
  end if;
  insert into "better_supabase"."incident_status_pages" ("tenant_id", "slug", "title", "description", "published")
  values (upsert_status_page.tenant, upsert_status_page.slug, trim(upsert_status_page.title), upsert_status_page.description, coalesce(upsert_status_page.published, false))
  on conflict ("tenant_id") do update
    set "slug" = excluded."slug", "title" = excluded."title", "description" = excluded."description",
      "published" = excluded."published", "updated_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'slug', v_row."slug", 'title', v_row."title", 'description', v_row."description", 'published', v_row."published", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_status_page"(uuid, text, text, text, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_status_page"(uuid, text, text, text, boolean) to authenticated, service_role;

create or replace function "better_supabase"."get_status_page"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'slug', x."slug", 'title', x."title", 'description', x."description", 'published', x."published", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."incident_status_pages" x where x."tenant_id" = get_status_page.tenant
$$;
revoke execute on function "better_supabase"."get_status_page"(uuid) from public, anon;
grant execute on function "better_supabase"."get_status_page"(uuid) to authenticated, service_role;

-- The public status page behind a slug, for anyone: null unless the page is
-- published. It returns the page title and description, the public
-- components with their status and daily uptime over days (1 to 90, default
-- 90), and the public incidents (open ones, and those resolved in the
-- window) with their public updates and published postmortem summary.
create or replace function "better_supabase"."public_status_page"(slug text, days integer default 90)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_page "better_supabase"."incident_status_pages"%rowtype;
  v_days integer := least(greatest(coalesce(public_status_page.days, 90), 1), 90);
  v_from timestamptz;
begin
  select * into v_page from "better_supabase"."incident_status_pages" x where x."slug" = public_status_page.slug and x."published";
  if not found then
    return null;
  end if;
  v_from := (current_date - (v_days - 1))::timestamp at time zone 'UTC';
  return jsonb_build_object(
    'slug', v_page."slug",
    'title', v_page."title",
    'description', v_page."description",
    'days', v_days,
    'status', (
      select coalesce((array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], sc."status"))], 'operational')
      from "better_supabase"."incident_status_components" sc
      where sc."tenant_id" = v_page."tenant_id" and sc."public"
    ),
    'components', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', pc."id",
        'name', pc."name",
        'description', pc."description",
        'group', pc."group_name",
        'status', pc."status",
        'uptimePercent', (
          select round(100 * (1 - coalesce(sum(extract(epoch from (
            least(coalesce(uh."ended_at", now()), now()) - greatest(uh."started_at", v_from)
          ))), 0) / greatest(extract(epoch from (now() - v_from)), 1))::numeric, 3)
          from "better_supabase"."incident_status_component_history" uh
          where uh."component_id" = pc."id"
            and uh."status" in ('partial_outage', 'major_outage')
            and coalesce(uh."ended_at", now()) > v_from
        ),
        'uptime', (
          select jsonb_agg(jsonb_build_object('date', dd.d, 'status', coalesce(w.worst, 'operational'), 'downMinutes', coalesce(w.down, 0)) order by dd.d)
          from (select (current_date - n)::date as d from generate_series(0, v_days - 1) n) dd
          cross join lateral (
            select (array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], dh."status"))] as worst,
              (coalesce(sum(extract(epoch from (
                least(coalesce(dh."ended_at", now()), (dd.d + 1)::timestamp at time zone 'UTC')
                - greatest(dh."started_at", dd.d::timestamp at time zone 'UTC')
              ))) filter (where dh."status" in ('partial_outage', 'major_outage')), 0) / 60)::integer as down
            from "better_supabase"."incident_status_component_history" dh
            where dh."component_id" = pc."id"
              and dh."started_at" < (dd.d + 1)::timestamp at time zone 'UTC'
              and coalesce(dh."ended_at", now()) > dd.d::timestamp at time zone 'UTC'
          ) w
        )
      ) order by pc."position", pc."name"), '[]'::jsonb)
      from "better_supabase"."incident_status_components" pc
      where pc."tenant_id" = v_page."tenant_id" and pc."public"
    ),
    'incidents', (
      select coalesce(jsonb_agg(jsonb_build_object(
      'id', pi0."id",
      'title', pi0."title",
      'severity', pi0."severity",
      'status', pi0."status",
      'startedAt', pi0."started_at",
      'resolvedAt', pi0."resolved_at",
      'components', (
        select coalesce(jsonb_agg(jsonb_build_object('id', pc."id", 'name', pc."name", 'impact', pi."impact") order by pc."position", pc."name"), '[]'::jsonb)
        from "better_supabase"."incident_impacts" pi join "better_supabase"."incident_status_components" pc on pc."id" = pi."component_id"
        where pi."incident_id" = pi0."id" and pc."public"
      ),
      'updates', (
        select coalesce(jsonb_agg(jsonb_build_object('status', pu."status", 'body', pu."body", 'createdAt', pu."created_at") order by pu."created_at" desc), '[]'::jsonb)
        from "better_supabase"."incident_updates" pu
        where pu."incident_id" = pi0."id" and pu."public"
      ),
      'postmortem', (
        select jsonb_build_object('summary', pp."summary", 'publishedAt', pp."published_at")
        from "better_supabase"."incident_postmortems" pp
        where pp."incident_id" = pi0."id" and pp."status" = 'published'
      )
    ) order by pi0."started_at" desc), '[]'::jsonb)
      from "better_supabase"."incidents" pi0
      where pi0."tenant_id" = v_page."tenant_id" and pi0."public"
        and (pi0."resolved_at" is null or pi0."resolved_at" >= v_from)
    )
  );
end;
$$;
revoke all on function "better_supabase"."public_status_page"(text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."public_status_page"(text, integer) to anon, authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."incident_status_components" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_status_components" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_status_components" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_status_components" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_status_component_history" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_status_component_history" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_status_component_history" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_status_component_history" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incidents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incidents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incidents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incidents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_updates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_updates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_updates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_updates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_impacts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_impacts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_impacts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_impacts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_postmortems" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_postmortems" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_postmortems" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_postmortems" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_regulatory_profiles" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_regulatory_profiles" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_regulatory_profiles" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_regulatory_profiles" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_regulatory_filings" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_regulatory_filings" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_regulatory_filings" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_regulatory_filings" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_status_pages" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_status_pages" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_status_pages" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_status_pages" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "incident_regulatory_filings_tenant_id_idx" on "better_supabase"."incident_regulatory_filings" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."incident_status_components"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incidents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incident_postmortems"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incident_regulatory_profiles"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incident_status_pages"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_127_incidents.sql
-- better-supabase module: incidents
-- @bsb-block-data incidents
-- @bsb-hash sha256:f6fcc5899b31cc05cb008985cc56ce9548a5a99291841b96bc19c924850bc989
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('incidents', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_127_incidents.sql
-- better-supabase module: incidents
-- @bsb-block incidents@4 managed
-- @bsb-hash sha256:d2106e7cdf1629df7034459dd82356e44df22e807d136e4e2cb21eba604eed64
-- Incidents with a severity, a status timeline of updates, the components they affect and a postmortem, plus a public status page: component status, public incident updates and uptime history, readable anonymously through one function that returns only the fields marked public.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Incidents: severity, a status timeline, affected components, postmortems,
-- and a public status page read through one narrow function.

-- The services a status page reports on. status follows the worst impact of
-- the open incidents on the component; nothing else writes it.
create table "better_supabase"."incident_status_components" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_incident_status_components_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_incident_status_components_description_check check ("description" is null or length("description") <= 2000),
  "group_name" text constraint bsb_incident_status_components_group_name_check check ("group_name" is null or length("group_name") <= 100),
  -- Whether the component shows on the public status page.
  "public" boolean not null default true,
  "status" text not null default 'operational' constraint bsb_incident_status_components_status_check check ("status" in ('operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage')),
  "position" integer not null default 0,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create index "incident_status_components_tenant_idx" on "better_supabase"."incident_status_components" ("tenant_id", "position");
alter table "better_supabase"."incident_status_components" enable row level security;
revoke all on "better_supabase"."incident_status_components" from public, anon, authenticated;
grant select on "better_supabase"."incident_status_components" to authenticated;
grant all on "better_supabase"."incident_status_components" to service_role;
create policy bsb_incident_status_components_read on "better_supabase"."incident_status_components"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One row per status a component held, for the uptime history.
create table "better_supabase"."incident_status_component_history" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "component_id" uuid not null,
  "status" text not null constraint bsb_incident_status_component_history_status_check check ("status" in ('operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage')),
  "started_at" timestamptz not null default now(),
  "ended_at" timestamptz,
  constraint bsb_incident_status_component_history_check check ("ended_at" is null or "ended_at" >= "started_at"),
  foreign key ("tenant_id", "component_id") references "better_supabase"."incident_status_components" ("tenant_id", "id") on delete cascade
);
create index "incident_status_component_history_component_idx" on "better_supabase"."incident_status_component_history" ("tenant_id", "component_id", "started_at");
create unique index "incident_status_component_history_open_idx" on "better_supabase"."incident_status_component_history" ("component_id") where "ended_at" is null;
alter table "better_supabase"."incident_status_component_history" enable row level security;
revoke all on "better_supabase"."incident_status_component_history" from public, anon, authenticated;
grant select on "better_supabase"."incident_status_component_history" to authenticated;
grant all on "better_supabase"."incident_status_component_history" to service_role;
create policy bsb_incident_status_component_history_read on "better_supabase"."incident_status_component_history"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

create table "better_supabase"."incidents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "title" text not null constraint bsb_incidents_title_check check (length("title") >= 1 and length("title") <= 200),
  -- Internal detail; the public status page never shows it.
  "description" text constraint bsb_incidents_description_check check ("description" is null or length("description") <= 10000),
  "severity" text not null default 'sev3' constraint bsb_incidents_severity_check check ("severity" in ('sev1', 'sev2', 'sev3', 'sev4')),
  "status" text not null default 'investigating' constraint bsb_incidents_status_check check ("status" in ('investigating', 'identified', 'monitoring', 'resolved')),
  -- Whether the incident, its public updates and its published postmortem
  -- summary show on the public status page.
  "public" boolean not null default false,
  "commander_id" uuid,
  "started_at" timestamptz not null default now(),
  "resolved_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_incidents_check check (("status" = 'resolved') = ("resolved_at" is not null)),
  unique ("tenant_id", "id")
);
create index "incidents_tenant_idx" on "better_supabase"."incidents" ("tenant_id", "started_at" desc, "id" desc);
create index "incidents_open_idx" on "better_supabase"."incidents" ("tenant_id") where "status" <> 'resolved';
create index "incidents_commander_idx" on "better_supabase"."incidents" ("tenant_id", "commander_id") where "commander_id" is not null;
alter table "better_supabase"."incidents" enable row level security;
revoke all on "better_supabase"."incidents" from public, anon, authenticated;
grant select on "better_supabase"."incidents" to authenticated;
grant all on "better_supabase"."incidents" to service_role;
create policy bsb_incidents_read on "better_supabase"."incidents"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- The status timeline: each update sets the incident's status.
create table "better_supabase"."incident_updates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "incident_id" uuid not null,
  "status" text not null constraint bsb_incident_updates_status_check check ("status" in ('investigating', 'identified', 'monitoring', 'resolved')),
  "body" text not null constraint bsb_incident_updates_body_check check (length("body") >= 1 and length("body") <= 10000),
  "public" boolean not null default false,
  "author_id" uuid,
  -- clock_timestamp keeps the timeline in order when one transaction posts
  -- several updates.
  "created_at" timestamptz not null default clock_timestamp(),
  foreign key ("tenant_id", "incident_id") references "better_supabase"."incidents" ("tenant_id", "id") on delete cascade
);
create index "incident_updates_parent_idx" on "better_supabase"."incident_updates" ("tenant_id", "incident_id", "created_at");
create index "incident_updates_parent_lookup_idx" on "better_supabase"."incident_updates" ("incident_id", "created_at");
alter table "better_supabase"."incident_updates" enable row level security;
revoke all on "better_supabase"."incident_updates" from public, anon, authenticated;
grant select on "better_supabase"."incident_updates" to authenticated;
grant all on "better_supabase"."incident_updates" to service_role;
create policy bsb_incident_updates_read on "better_supabase"."incident_updates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

create table "better_supabase"."incident_impacts" (
  "tenant_id" uuid not null,
  "incident_id" uuid not null,
  "component_id" uuid not null,
  "impact" text not null constraint bsb_incident_impacts_impact_check check ("impact" in ('maintenance', 'degraded', 'partial_outage', 'major_outage')),
  primary key ("incident_id", "component_id"),
  foreign key ("tenant_id", "incident_id") references "better_supabase"."incidents" ("tenant_id", "id") on delete cascade,
  foreign key ("tenant_id", "component_id") references "better_supabase"."incident_status_components" ("tenant_id", "id") on delete cascade
);
create index "incident_impacts_parent_idx" on "better_supabase"."incident_impacts" ("tenant_id", "incident_id");
create index "incident_impacts_component_idx" on "better_supabase"."incident_impacts" ("tenant_id", "component_id");
alter table "better_supabase"."incident_impacts" enable row level security;
revoke all on "better_supabase"."incident_impacts" from public, anon, authenticated;
grant select on "better_supabase"."incident_impacts" to authenticated;
grant all on "better_supabase"."incident_impacts" to service_role;
create policy bsb_incident_impacts_read on "better_supabase"."incident_impacts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

create table "better_supabase"."incident_postmortems" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "incident_id" uuid not null unique,
  -- The only postmortem field a public incident's status page shows.
  "summary" text constraint bsb_incident_postmortems_summary_check check ("summary" is null or length("summary") <= 4000),
  "impact" text constraint bsb_incident_postmortems_impact_check check ("impact" is null or length("impact") <= 10000),
  "root_cause" text constraint bsb_incident_postmortems_root_cause_check check ("root_cause" is null or length("root_cause") <= 10000),
  "resolution" text constraint bsb_incident_postmortems_resolution_check check ("resolution" is null or length("resolution") <= 10000),
  "status" text not null default 'draft' constraint bsb_incident_postmortems_status_check check ("status" in ('draft', 'published')),
  "published_at" timestamptz,
  "author_id" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("tenant_id", "incident_id") references "better_supabase"."incidents" ("tenant_id", "id") on delete cascade
);
create index "incident_postmortems_tenant_idx" on "better_supabase"."incident_postmortems" ("tenant_id", "incident_id");
alter table "better_supabase"."incident_postmortems" enable row level security;
revoke all on "better_supabase"."incident_postmortems" from public, anon, authenticated;
grant select on "better_supabase"."incident_postmortems" to authenticated;
grant all on "better_supabase"."incident_postmortems" to service_role;
create policy bsb_incident_postmortems_read on "better_supabase"."incident_postmortems"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- A postmortem's action items: each one is a task, so it is assigned, due
-- and closed in the tasks block.
create table "better_supabase"."incident_postmortem_actions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "postmortem_id" uuid not null references "better_supabase"."incident_postmortems" ("id") on delete cascade,
  "task_id" uuid not null references "better_supabase"."tasks" ("id") on delete cascade,
  "created_at" timestamptz not null default now(),
  unique ("postmortem_id", "task_id")
);
create index "incident_postmortem_actions_task_idx" on "better_supabase"."incident_postmortem_actions" ("task_id");
create index "incident_postmortem_actions_tenant_idx" on "better_supabase"."incident_postmortem_actions" ("tenant_id");
alter table "better_supabase"."incident_postmortem_actions" enable row level security;
revoke all on "better_supabase"."incident_postmortem_actions" from public, anon, authenticated;
grant select on "better_supabase"."incident_postmortem_actions" to authenticated;
grant all on "better_supabase"."incident_postmortem_actions" to service_role;
create policy bsb_incident_postmortem_actions_read on "better_supabase"."incident_postmortem_actions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One status page per organization. Anonymous visitors read it only through
-- public_status_page(slug), never through these tables.
create table "better_supabase"."incident_status_pages" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null unique,
  "slug" text not null unique constraint bsb_incident_status_pages_slug_check check ("slug" ~ '^[a-z0-9][a-z0-9-]{1,62}$'),
  "title" text not null constraint bsb_incident_status_pages_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_incident_status_pages_description_check check ("description" is null or length("description") <= 2000),
  "published" boolean not null default false,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."incident_status_pages" enable row level security;
revoke all on "better_supabase"."incident_status_pages" from public, anon, authenticated;
grant select on "better_supabase"."incident_status_pages" to authenticated;
grant all on "better_supabase"."incident_status_pages" to service_role;
create policy bsb_incident_status_pages_read on "better_supabase"."incident_status_pages"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- The regulatory reporting profile of an incident: which regimes apply, when
-- the organization became aware, and the facts that move a deadline.
create table "better_supabase"."incident_regulatory_profiles" (
  "incident_id" uuid primary key references "better_supabase"."incidents" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "regimes" text[] not null default '{}' constraint bsb_incident_regulatory_profiles_regimes_check check ("regimes" <@ array['nis2', 'dora', 'cra']),
  "aware_at" timestamptz not null,
  "classification" text constraint bsb_incident_regulatory_profiles_classification_check check ("classification" is null or "classification" in ('major', 'non_major')),
  "classified_at" timestamptz,
  "significant" boolean not null default false,
  "actively_exploited" boolean not null default false,
  "measure_available_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create index "incident_regulatory_profiles_tenant_idx" on "better_supabase"."incident_regulatory_profiles" ("tenant_id");
alter table "better_supabase"."incident_regulatory_profiles" enable row level security;
revoke all on "better_supabase"."incident_regulatory_profiles" from public, anon, authenticated;
grant select on "better_supabase"."incident_regulatory_profiles" to authenticated;
grant all on "better_supabase"."incident_regulatory_profiles" to service_role;
create policy bsb_incident_regulatory_profiles_read on "better_supabase"."incident_regulatory_profiles"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One row per deadline. A submission fills submitted_at and the reference the
-- authority gave; reminder_id is the reminder that warns the commander.
create table "better_supabase"."incident_regulatory_filings" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "incident_id" uuid not null references "better_supabase"."incidents" ("id") on delete cascade,
  "regime" text not null constraint bsb_incident_regulatory_filings_regime_check check ("regime" in ('nis2', 'dora', 'cra')),
  "stage" text not null constraint bsb_incident_regulatory_filings_stage_check check ("stage" in ('early_warning', 'notification', 'initial', 'intermediate', 'final')),
  "due_at" timestamptz,
  "reminder_id" uuid,
  "submitted_at" timestamptz,
  "submitted_by" uuid,
  "reference" text constraint bsb_incident_regulatory_filings_reference_check check ("reference" is null or length("reference") <= 200),
  "notes" text constraint bsb_incident_regulatory_filings_notes_check check ("notes" is null or length("notes") <= 5000),
  "created_at" timestamptz not null default now(),
  unique ("incident_id", "regime", "stage")
);
create index "incident_regulatory_filings_tenant_idx" on "better_supabase"."incident_regulatory_filings" ("tenant_id", "due_at") where "submitted_at" is null;
alter table "better_supabase"."incident_regulatory_filings" enable row level security;
revoke all on "better_supabase"."incident_regulatory_filings" from public, anon, authenticated;
grant select on "better_supabase"."incident_regulatory_filings" to authenticated;
grant all on "better_supabase"."incident_regulatory_filings" to service_role;
create policy bsb_incident_regulatory_filings_read on "better_supabase"."incident_regulatory_filings"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- A postmortem's action items with their task's title, state and due date,
-- for whoever reads the incident; empty for anyone else.
create or replace function "better_supabase"."incident_postmortem_action_list"(postmortem_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'postmortemId', x."postmortem_id", 'taskId', x."task_id", 'title', k."title", 'state', k."state", 'dueAt', k."due_at", 'closedAt', k."closed_at", 'createdAt', x."created_at") order by x."created_at", k."number"), '[]'::jsonb)
  from "better_supabase"."incident_postmortem_actions" x
  join "better_supabase"."tasks" k on k."id" = x."task_id"
  where x."postmortem_id" = incident_postmortem_action_list.postmortem_id
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'incidents.read'), false))
$$;
revoke execute on function "better_supabase"."incident_postmortem_action_list"(uuid) from public, anon;
grant execute on function "better_supabase"."incident_postmortem_action_list"(uuid) to authenticated, service_role;

-- Sets each component's status to the worst impact of the open incidents on
-- it, and keeps the uptime history in step.
create or replace function "better_supabase"."incident_refresh_components"(component_ids uuid[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_component "better_supabase"."incident_status_components"%rowtype;
  v_status text;
begin
  for v_component in
    select * from "better_supabase"."incident_status_components" x where x."id" = any(incident_refresh_components.component_ids) for update
  loop
    select coalesce(
      (array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], im."impact"))],
      'operational'
    ) into v_status
    from "better_supabase"."incident_impacts" im
    join "better_supabase"."incidents" ii on ii."id" = im."incident_id"
    where im."component_id" = v_component."id" and ii."status" <> 'resolved';
    continue when v_status = v_component."status";
    update "better_supabase"."incident_status_components" x set "status" = v_status, "updated_at" = now()
      where x."id" = v_component."id";
    update "better_supabase"."incident_status_component_history" x set "ended_at" = now()
      where x."component_id" = v_component."id" and x."ended_at" is null;
    insert into "better_supabase"."incident_status_component_history" ("tenant_id", "component_id", "status")
    values (v_component."tenant_id", v_component."id", v_status);
    perform "better_supabase".emit_event(
    'status_component.changed',
    jsonb_build_object('organizationId', v_component."tenant_id", 'statusComponentId', v_component."id", 'status', v_status, 'previousStatus', v_component."status"),
    'status-components/' || v_component."id"::text,
    (v_component."tenant_id")::text,
    null,
    'better-supabase/incidents'
  );
  perform better_supabase.audit_event(
    event_type => 'status_component.changed',
    category => 'data',
    target_type => 'status_component',
    record_id => v_component."id"::text,
    summary => 'status of ' || v_component."name" || ' changed to ' || v_status,
    tenant => (v_component."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_component."tenant_id", 'statusComponentId', v_component."id", 'status', v_status, 'previousStatus', v_component."status")
  );
  end loop;
end;
$$;
revoke execute on function "better_supabase"."incident_refresh_components"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."incident_refresh_components"(uuid[]) to service_role;

-- Replaces an incident's impacts with [{ componentId, impact }] and refreshes
-- the components it touched before and after.
create or replace function "better_supabase"."incident_apply_impacts"(incident_id uuid, impacts jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_before uuid[];
  v_item jsonb;
  v_component uuid;
begin
  select * into v_row from "better_supabase"."incidents" x where x."id" = incident_apply_impacts.incident_id;
  if jsonb_typeof(coalesce(incident_apply_impacts.impacts, '[]'::jsonb)) <> 'array' then
    raise exception 'impacts must be an array' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(array_agg(x."component_id"), '{}') into v_before
    from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id";
  delete from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id";
  for v_item in select value from jsonb_array_elements(coalesce(incident_apply_impacts.impacts, '[]'::jsonb))
  loop
    v_component := nullif(v_item ->> 'componentId', '')::uuid;
    if not exists (
      select 1 from "better_supabase"."incident_status_components" x where x."id" = v_component and x."tenant_id" = v_row."tenant_id"
    ) then
      raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
    end if;
    if coalesce(v_item ->> 'impact', '') not in ('maintenance', 'degraded', 'partial_outage', 'major_outage') then
      raise exception 'impact must be degraded, partial_outage, major_outage or maintenance' using errcode = '22023', hint = 'INCIDENTS_INVALID';
    end if;
    insert into "better_supabase"."incident_impacts" ("tenant_id", "incident_id", "component_id", "impact")
    values (v_row."tenant_id", v_row."id", v_component, v_item ->> 'impact')
    on conflict ("incident_id", "component_id") do update set "impact" = excluded."impact";
  end loop;
  perform "better_supabase"."incident_refresh_components"(
    v_before || array(select x."component_id" from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id")
  );
end;
$$;
revoke execute on function "better_supabase"."incident_apply_impacts"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."incident_apply_impacts"(uuid, jsonb) to service_role;

-- Creates a component by name, or changes one (component_id).
create or replace function "better_supabase"."upsert_status_component"(tenant uuid, name text, description text default null, group_name text default null, is_public boolean default true, sort_position integer default 0, component_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incident_status_components"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_status_component.tenant, 'incidents.manage'), false)) then
    raise exception 'not allowed to manage status components' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if nullif(trim(upsert_status_component.name), '') is null then
    raise exception 'a component needs a name' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if upsert_status_component.component_id is null then
    insert into "better_supabase"."incident_status_components" ("tenant_id", "name", "description", "group_name", "public", "position")
    values (upsert_status_component.tenant, trim(upsert_status_component.name), upsert_status_component.description,
      nullif(trim(upsert_status_component.group_name), ''), coalesce(upsert_status_component.is_public, true), coalesce(upsert_status_component.sort_position, 0))
    returning * into v_row;
    insert into "better_supabase"."incident_status_component_history" ("tenant_id", "component_id", "status")
    values (v_row."tenant_id", v_row."id", v_row."status");
  else
    update "better_supabase"."incident_status_components" x set "name" = trim(upsert_status_component.name), "description" = upsert_status_component.description,
      "group_name" = nullif(trim(upsert_status_component.group_name), ''), "public" = coalesce(upsert_status_component.is_public, true),
      "position" = coalesce(upsert_status_component.sort_position, 0), "updated_at" = now()
      where x."id" = upsert_status_component.component_id and x."tenant_id" = upsert_status_component.tenant
      returning * into v_row;
    if not found then
      raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'group', v_row."group_name", 'public', v_row."public", 'status', v_row."status", 'position', v_row."position", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_status_component"(uuid, text, text, text, boolean, integer, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_status_component"(uuid, text, text, text, boolean, integer, uuid) to authenticated, service_role;

create or replace function "better_supabase"."delete_status_component"(component_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incident_status_components"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incident_status_components" x where x."id" = delete_status_component.component_id;
  if not found then
    raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.manage'), false)) then
    raise exception 'not allowed to manage status components' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  delete from "better_supabase"."incident_status_components" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'deleted', true);
end;
$$;
revoke execute on function "better_supabase"."delete_status_component"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_status_component"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_status_components"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'group', x."group_name", 'public', x."public", 'status', x."status", 'position', x."position", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."position", x."name"), '[]'::jsonb)
  from "better_supabase"."incident_status_components" x
  where x."tenant_id" = list_status_components.tenant
$$;
revoke execute on function "better_supabase"."list_status_components"(uuid) from public, anon;
grant execute on function "better_supabase"."list_status_components"(uuid) to authenticated, service_role;

-- Opens an incident. attrs: title (required), description, severity (sev1
-- to sev4, default sev3), public, commanderId, message (the first timeline
-- update) and impacts ([{ componentId, impact }]).

create or replace function "better_supabase"."open_incident"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_claims text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_incident.tenant, 'incidents.write'), false)) then
    raise exception 'not allowed to open incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(open_incident.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if nullif(trim(open_incident.attrs ->> 'title'), '') is null then
    raise exception 'an incident needs a title' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if coalesce(open_incident.attrs ->> 'severity', 'sev3') not in ('sev1', 'sev2', 'sev3', 'sev4') then
    raise exception 'severity must be sev1, sev2, sev3 or sev4' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if open_incident.attrs ? 'commanderId' and open_incident.attrs ->> 'commanderId' is not null
    and not exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = open_incident.tenant and mm."user_id" = (open_incident.attrs ->> 'commanderId')::uuid) then
    raise exception 'the commander must be a member of the organization' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "better_supabase"."incidents" ("tenant_id", "title", "description", "severity", "public", "commander_id", "created_by")
  values (open_incident.tenant, trim(open_incident.attrs ->> 'title'), open_incident.attrs ->> 'description',
    coalesce(open_incident.attrs ->> 'severity', 'sev3'), coalesce((open_incident.attrs ->> 'public')::boolean, false),
    (open_incident.attrs ->> 'commanderId')::uuid, auth.uid())
  returning * into v_row;
  if nullif(trim(open_incident.attrs ->> 'message'), '') is not null then
    insert into "better_supabase"."incident_updates" ("tenant_id", "incident_id", "status", "body", "public", "author_id")
    values (v_row."tenant_id", v_row."id", v_row."status", trim(open_incident.attrs ->> 'message'), v_row."public", auth.uid());
  end if;
  perform "better_supabase"."incident_apply_impacts"(v_row."id", open_incident.attrs -> 'impacts');
  perform "better_supabase".emit_event(
    'incident.opened',
    jsonb_build_object('organizationId', v_row."tenant_id", 'incidentId', v_row."id", 'title', v_row."title", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public"),
    'incidents/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/incidents'
  );
  perform better_supabase.audit_event(
    event_type => 'incident.opened',
    category => 'data',
    target_type => 'incident',
    record_id => v_row."id"::text,
    summary => 'opened incident ' || v_row."title",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'incidentId', v_row."id", 'title', v_row."title", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public")
  );
  if v_row."commander_id" is not null and v_row."commander_id" is distinct from auth.uid() then
    if better_supabase.import_run() is null then
      v_claims := current_setting('request.jwt.claims', true);
      perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
      perform "better_supabase"."notify"(jsonb_build_object(
      'type', 'incident.opened',
      'tenant', v_row."tenant_id",
      'actor', auth.uid(),
      'subject_type', 'incident',
      'subject_id', v_row."id"::text,
      'summary', v_row."title",
      'recipients', to_jsonb(array[v_row."commander_id"]),
      'key', 'incident.opened:' || v_row."id"::text,
      'data', jsonb_build_object('incidentId', v_row."id", 'severity', v_row."severity")
    ));
      perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."open_incident"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."open_incident"(uuid, jsonb) to authenticated, service_role;

-- Changes an incident. attrs: title, description, severity, public and
-- commanderId; a key left out keeps its value. The status moves only
-- through post_incident_update.

create or replace function "better_supabase"."update_incident"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = update_incident.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(update_incident.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ? 'title' and nullif(trim(update_incident.attrs ->> 'title'), '') is null then
    raise exception 'an incident needs a title' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ? 'severity' and coalesce(update_incident.attrs ->> 'severity', '') not in ('sev1', 'sev2', 'sev3', 'sev4') then
    raise exception 'severity must be sev1, sev2, sev3 or sev4' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ->> 'commanderId' is not null
    and not exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = v_row."tenant_id" and mm."user_id" = (update_incident.attrs ->> 'commanderId')::uuid) then
    raise exception 'the commander must be a member of the organization' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  update "better_supabase"."incidents" x set
    "title" = case when update_incident.attrs ? 'title' then trim(update_incident.attrs ->> 'title') else x."title" end,
    "description" = case when update_incident.attrs ? 'description' then update_incident.attrs ->> 'description' else x."description" end,
    "severity" = case when update_incident.attrs ? 'severity' then update_incident.attrs ->> 'severity' else x."severity" end,
    "public" = case when update_incident.attrs ? 'public' then coalesce((update_incident.attrs ->> 'public')::boolean, false) else x."public" end,
    "commander_id" = case when update_incident.attrs ? 'commanderId' then (update_incident.attrs ->> 'commanderId')::uuid else x."commander_id" end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."update_incident"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_incident"(uuid, jsonb) to authenticated, service_role;

-- Adds a timeline update and moves the incident to its status (null keeps
-- the current one). is_public defaults to the incident's own flag; a public
-- update on a private incident still stays off the status page.
create or replace function "better_supabase"."post_incident_update"(incident_id uuid, status text, body text, is_public boolean default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_from text;
  v_update "better_supabase"."incident_updates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = post_incident_update.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to update incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if post_incident_update.status is not null and post_incident_update.status not in ('investigating', 'identified', 'monitoring', 'resolved') then
    raise exception 'status must be investigating, identified, monitoring or resolved' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if nullif(trim(post_incident_update.body), '') is null then
    raise exception 'an update needs a body' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_from := v_row."status";
  update "better_supabase"."incidents" x set
    "status" = coalesce(post_incident_update.status, x."status"),
    "resolved_at" = case
      when coalesce(post_incident_update.status, x."status") <> 'resolved' then null
      else coalesce(x."resolved_at", now())
    end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  insert into "better_supabase"."incident_updates" ("tenant_id", "incident_id", "status", "body", "public", "author_id")
  values (v_row."tenant_id", v_row."id", v_row."status", trim(post_incident_update.body),
    coalesce(post_incident_update.is_public, v_row."public"), auth.uid())
  returning * into v_update;
  if v_from is distinct from v_row."status" then
    perform "better_supabase"."incident_refresh_components"(
      array(select x."component_id" from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id")
    );
  end if;
  perform "better_supabase".emit_event(
    'incident.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'incidentId', v_row."id", 'updateId', v_update."id", 'status', v_row."status", 'public', v_update."public"),
    'incidents/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/incidents'
  );
  perform better_supabase.audit_event(
    event_type => 'incident.updated',
    category => 'data',
    target_type => 'incident',
    record_id => v_row."id"::text,
    summary => 'posted an update on incident ' || v_row."title",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'incidentId', v_row."id", 'updateId', v_update."id", 'status', v_row."status", 'public', v_update."public")
  );
  if v_row."status" = 'resolved' and v_from <> 'resolved' then
    perform "better_supabase".emit_event(
    'incident.resolved',
    jsonb_build_object('organizationId', v_row."tenant_id", 'incidentId', v_row."id", 'severity', v_row."severity"),
    'incidents/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/incidents'
  );
  perform better_supabase.audit_event(
    event_type => 'incident.resolved',
    category => 'data',
    target_type => 'incident',
    record_id => v_row."id"::text,
    summary => 'resolved incident ' || v_row."title",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'incidentId', v_row."id", 'severity', v_row."severity")
  );
  end if;
  return jsonb_build_object('id', v_update."id", 'incidentId', v_update."incident_id", 'status', v_update."status", 'body', v_update."body", 'public', v_update."public", 'authorId', v_update."author_id", 'createdAt', v_update."created_at");
end;
$$;
revoke execute on function "better_supabase"."post_incident_update"(uuid, text, text, boolean) from public, anon;
grant execute on function "better_supabase"."post_incident_update"(uuid, text, text, boolean) to authenticated, service_role;

create or replace function "better_supabase"."set_incident_impacts"(incident_id uuid, impacts jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
begin
  select * into v_row from "better_supabase"."incidents" x where x."id" = set_incident_impacts.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  perform "better_supabase"."incident_apply_impacts"(v_row."id", set_incident_impacts.impacts);
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."set_incident_impacts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_incident_impacts"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_incident"(incident_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) || jsonb_build_object(
    'updates', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'incidentId', y."incident_id", 'status', y."status", 'body', y."body", 'public', y."public", 'authorId', y."author_id", 'createdAt', y."created_at") order by y."created_at", y."id"), '[]'::jsonb) from "better_supabase"."incident_updates" y where y."incident_id" = x."id"),
    'postmortem', (select jsonb_build_object('id', z."id", 'incidentId', z."incident_id", 'summary', z."summary", 'impact', z."impact", 'rootCause', z."root_cause", 'resolution', z."resolution", 'actions', "better_supabase"."incident_postmortem_action_list"(z."id"), 'status', z."status", 'publishedAt', z."published_at", 'authorId', z."author_id", 'createdAt', z."created_at", 'updatedAt', z."updated_at") from "better_supabase"."incident_postmortems" z where z."incident_id" = x."id")
  )
  from "better_supabase"."incidents" x
  where x."id" = get_incident.incident_id
$$;
revoke execute on function "better_supabase"."get_incident"(uuid) from public, anon;
grant execute on function "better_supabase"."get_incident"(uuid) to authenticated, service_role;

-- The incidents, newest first. status: open, resolved or null for both;
-- before and before_id: the startedAt and id of the last row of the previous
-- page.

create or replace function "better_supabase"."list_incidents"(tenant uuid, status text default null, severity text default null, component_id uuid default null, before timestamptz default null, before_id uuid default null, page_size integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(row_json order by started desc, id desc), '[]'::jsonb)
  from (
    select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as row_json, x."started_at" as started, x."id" as id
    from "better_supabase"."incidents" x
    where x."tenant_id" = list_incidents.tenant
      and (list_incidents.status is null
        or (list_incidents.status = 'open' and x."status" <> 'resolved')
        or (list_incidents.status = 'resolved' and x."status" = 'resolved'))
      and (list_incidents.severity is null or x."severity" = list_incidents.severity)
      and (list_incidents.component_id is null or exists (
        select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and y."component_id" = list_incidents.component_id
      ))
      and (list_incidents.before is null or (x."started_at", x."id") < (list_incidents.before, coalesce(list_incidents.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."started_at" desc, x."id" desc
    limit least(greatest(coalesce(list_incidents.page_size, 50), 1), 200)
  ) page
$$;
revoke execute on function "better_supabase"."list_incidents"(uuid, text, text, uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_incidents"(uuid, text, text, uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- The incidents as a keyset page (ADR 0749, 0949), newest first. filters is {
-- status, severity, componentId (each a value or a list of them), search
-- (title), sort, direction, facet, count, limit, after, paged, total,
-- totalCap }. Runs with the caller's rights, as list_incidents does.
create or replace function "better_supabase"."page_incidents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_incidents.filters, '{}'::jsonb);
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
  if jsonb_typeof(v_filters) <> 'object' then
    raise exception 'filters must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'componentId') = 'array' then v_filters -> 'componentId'
          when jsonb_typeof(v_filters -> 'componentId') in ('string', 'number') then jsonb_build_array(v_filters -> 'componentId')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'componentId must be a uuid' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'severity') then
      raise exception 'facet is one of status, severity' using errcode = '22023', hint = 'INCIDENTS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'severity' then (x."severity")::text end) as v
      from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startedAt', 'severity') then
    raise exception 'sort is one of startedAt, severity' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'severity' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."severity")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."severity" >= (v_after ->> 0)::text
          and (
            (x."severity" > (v_after ->> 0)::text)
            or (x."severity" = (v_after ->> 0)::text and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."severity" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'severity' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."severity")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."severity", x."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."severity" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_incidents"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_incidents"(uuid, jsonb) to authenticated, service_role;

-- Writes the incident's postmortem. attrs: summary, impact, rootCause,
-- resolution; a key left out keeps its value. Action items are tasks:
-- create_incident_postmortem_action writes them.
create or replace function "better_supabase"."upsert_incident_postmortem"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_post "better_supabase"."incident_postmortems"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = upsert_incident_postmortem.incident_id;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to write postmortems' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_incident_postmortem.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if upsert_incident_postmortem.attrs ? 'actionItems' then
    raise exception 'actionItems was removed: create_incident_postmortem_action writes action items as tasks' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "better_supabase"."incident_postmortems" ("tenant_id", "incident_id", "author_id")
  values (v_row."tenant_id", v_row."id", auth.uid())
  on conflict ("incident_id") do nothing;
  update "better_supabase"."incident_postmortems" x set
    "summary" = case when upsert_incident_postmortem.attrs ? 'summary' then upsert_incident_postmortem.attrs ->> 'summary' else x."summary" end,
    "impact" = case when upsert_incident_postmortem.attrs ? 'impact' then upsert_incident_postmortem.attrs ->> 'impact' else x."impact" end,
    "root_cause" = case when upsert_incident_postmortem.attrs ? 'rootCause' then upsert_incident_postmortem.attrs ->> 'rootCause' else x."root_cause" end,
    "resolution" = case when upsert_incident_postmortem.attrs ? 'resolution' then upsert_incident_postmortem.attrs ->> 'resolution' else x."resolution" end,
    "updated_at" = now()
    where x."incident_id" = v_row."id"
    returning * into v_post;
  return jsonb_build_object('id', v_post."id", 'incidentId', v_post."incident_id", 'summary', v_post."summary", 'impact', v_post."impact", 'rootCause', v_post."root_cause", 'resolution', v_post."resolution", 'actions', "better_supabase"."incident_postmortem_action_list"(v_post."id"), 'status', v_post."status", 'publishedAt', v_post."published_at", 'authorId', v_post."author_id", 'createdAt', v_post."created_at", 'updatedAt', v_post."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_incident_postmortem"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_incident_postmortem"(uuid, jsonb) to authenticated, service_role;

-- Publishes a resolved incident's postmortem. A public incident's status page
-- then shows its summary.
create or replace function "better_supabase"."publish_incident_postmortem"(incident_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_post "better_supabase"."incident_postmortems"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = publish_incident_postmortem.incident_id;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.manage'), false)) then
    raise exception 'not allowed to publish postmortems' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if v_row."status" <> 'resolved' then
    raise exception 'only a resolved incident''s postmortem can be published' using errcode = '55000', hint = 'INCIDENT_NOT_RESOLVED';
  end if;
  update "better_supabase"."incident_postmortems" x set "status" = 'published', "published_at" = coalesce(x."published_at", now()), "updated_at" = now()
    where x."incident_id" = v_row."id"
    returning * into v_post;
  if not found then
    raise exception 'the incident has no postmortem' using errcode = 'P0002', hint = 'INCIDENT_POSTMORTEM_NOT_FOUND';
  end if;
  perform "better_supabase".emit_event(
    'incident_postmortem.published',
    jsonb_build_object('organizationId', v_row."tenant_id", 'postmortemId', v_post."id", 'incidentId', v_row."id"),
    'incidents/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/incidents'
  );
  perform better_supabase.audit_event(
    event_type => 'incident_postmortem.published',
    category => 'data',
    target_type => 'incident',
    record_id => v_row."id"::text,
    summary => 'published the postmortem of incident ' || v_row."title",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'postmortemId', v_post."id", 'incidentId', v_row."id")
  );
  return jsonb_build_object('id', v_post."id", 'incidentId', v_post."incident_id", 'summary', v_post."summary", 'impact', v_post."impact", 'rootCause', v_post."root_cause", 'resolution', v_post."resolution", 'actions', "better_supabase"."incident_postmortem_action_list"(v_post."id"), 'status', v_post."status", 'publishedAt', v_post."published_at", 'authorId', v_post."author_id", 'createdAt', v_post."created_at", 'updatedAt', v_post."updated_at");
end;
$$;
revoke execute on function "better_supabase"."publish_incident_postmortem"(uuid) from public, anon;
grant execute on function "better_supabase"."publish_incident_postmortem"(uuid) to authenticated, service_role;

-- Adds an action item to a postmortem: creates the task through the tasks
-- block, as the caller, and links it. The caller needs to write the incident
-- and to create tasks.
create or replace function "better_supabase"."create_incident_postmortem_action"(postmortem_id uuid, title text, assignee_id uuid default null, due_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_post "better_supabase"."incident_postmortems"%rowtype;
  v_task uuid;
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_post from "better_supabase"."incident_postmortems" x where x."id" = create_incident_postmortem_action.postmortem_id;
  if not found then
    raise exception 'the incident has no postmortem' using errcode = 'P0002', hint = 'INCIDENT_POSTMORTEM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_post."tenant_id", 'incidents.read'), false)) then
    raise exception 'the incident has no postmortem' using errcode = 'P0002', hint = 'INCIDENT_POSTMORTEM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_post."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to write postmortems' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  v_task := ("better_supabase"."create_task"(
    v_post."tenant_id",
    jsonb_strip_nulls(jsonb_build_object('title', create_incident_postmortem_action.title, 'dueAt', create_incident_postmortem_action.due_at)),
    case when create_incident_postmortem_action.assignee_id is null then '{}'::uuid[] else array[create_incident_postmortem_action.assignee_id] end
  ) ->> 'id')::uuid;
  insert into "better_supabase"."incident_postmortem_actions" ("tenant_id", "postmortem_id", "task_id")
  values (v_post."tenant_id", v_post."id", v_task)
  returning "id" into v_id;
  return (select jsonb_build_object('id', x."id", 'postmortemId', x."postmortem_id", 'taskId', x."task_id", 'title', k."title", 'state', k."state", 'dueAt', k."due_at", 'closedAt', k."closed_at", 'createdAt', x."created_at") from "better_supabase"."incident_postmortem_actions" x join "better_supabase"."tasks" k on k."id" = x."task_id" where x."id" = v_id);
end;
$$;
revoke execute on function "better_supabase"."create_incident_postmortem_action"(uuid, text, uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."create_incident_postmortem_action"(uuid, text, uuid, timestamptz) to authenticated, service_role;

-- Unlinks an action item from its postmortem and returns the postmortem.
-- The task stays in the tasks block.
create or replace function "better_supabase"."delete_incident_postmortem_action"(action_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_action "better_supabase"."incident_postmortem_actions"%rowtype;
  v_post "better_supabase"."incident_postmortems"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_action from "better_supabase"."incident_postmortem_actions" x where x."id" = delete_incident_postmortem_action.action_id;
  if not found then
    raise exception 'postmortem action not found' using errcode = 'P0002', hint = 'INCIDENT_POSTMORTEM_ACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_action."tenant_id", 'incidents.read'), false)) then
    raise exception 'postmortem action not found' using errcode = 'P0002', hint = 'INCIDENT_POSTMORTEM_ACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_action."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to write postmortems' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  delete from "better_supabase"."incident_postmortem_actions" x where x."id" = v_action."id";
  select * into v_post from "better_supabase"."incident_postmortems" x where x."id" = v_action."postmortem_id";
  return jsonb_build_object('id', v_post."id", 'incidentId', v_post."incident_id", 'summary', v_post."summary", 'impact', v_post."impact", 'rootCause', v_post."root_cause", 'resolution', v_post."resolution", 'actions', "better_supabase"."incident_postmortem_action_list"(v_post."id"), 'status', v_post."status", 'publishedAt', v_post."published_at", 'authorId', v_post."author_id", 'createdAt', v_post."created_at", 'updatedAt', v_post."updated_at");
end;
$$;
revoke execute on function "better_supabase"."delete_incident_postmortem_action"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_incident_postmortem_action"(uuid) to authenticated, service_role;
-- Plans the filings of an incident from its profile. NIS2 (Art. 23) applies
-- to a significant incident: early warning (24 hours), notification (72 hours)
-- and final report (one month after the notification). DORA (Art. 19) applies
-- to a major incident: initial notification (4 hours from classifying it as
-- major, at most 24 hours from awareness), intermediate report (72 hours after
-- the initial one) and final report (one month after the intermediate one).
-- CRA (Art. 14): early warning (24 hours) and notification (72 hours), then
-- the final report 14 days after a corrective measure is available for an
-- actively exploited vulnerability, or one month after the notification for a
-- severe incident. An unsubmitted filing whose regime no longer applies is
-- removed; submitted filings keep their dates.
create or replace function "better_supabase"."plan_incident_filings"(incident_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_inc "better_supabase"."incidents";
  v_p "better_supabase"."incident_regulatory_profiles";
  v_filing "better_supabase"."incident_regulatory_filings";
  v_plan jsonb := '[]'::jsonb;
  v_keys text[];
  v_due timestamptz;
  v_initial_due timestamptz;
  v_initial_sub timestamptz;
  v_inter_due timestamptz;
  v_inter_sub timestamptz;
  v_notice_sub timestamptz;
  v_cra_notice_sub timestamptz;
  v_el jsonb;
  v_user uuid;
  v_at timestamptz;
  v_reminder uuid;
begin
  select * into v_inc from "better_supabase"."incidents" x where x."id" = plan_incident_filings.incident_id;
  select * into v_p from "better_supabase"."incident_regulatory_profiles" x where x."incident_id" = plan_incident_filings.incident_id;
  if v_p."incident_id" is null then
    return;
  end if;
  v_user := coalesce(v_inc."commander_id", v_inc."created_by", auth.uid());
  if 'nis2' = any(v_p."regimes") and v_p."significant" then
    select x."submitted_at" into v_notice_sub from "better_supabase"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'nis2' and x."stage" = 'notification';
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'early_warning', 'due', v_p."aware_at" + interval '24 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'notification', 'due', v_p."aware_at" + interval '72 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'final', 'due', coalesce(v_notice_sub, v_p."aware_at" + interval '72 hours') + interval '1 month'));
  end if;
  if 'dora' = any(v_p."regimes") and v_p."classification" = 'major' then
    v_initial_due := v_p."aware_at" + interval '24 hours';
    if v_p."classified_at" is not null then
      v_initial_due := least(v_initial_due, v_p."classified_at" + interval '4 hours');
    end if;
    select x."submitted_at" into v_initial_sub from "better_supabase"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'dora' and x."stage" = 'initial';
    v_inter_due := coalesce(v_initial_sub, v_initial_due) + interval '72 hours';
    select x."submitted_at" into v_inter_sub from "better_supabase"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'dora' and x."stage" = 'intermediate';
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'initial', 'due', v_initial_due))
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'intermediate', 'due', v_inter_due))
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'final', 'due', coalesce(v_inter_sub, v_inter_due) + interval '1 month'));
  end if;
  if 'cra' = any(v_p."regimes") then
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'early_warning', 'due', v_p."aware_at" + interval '24 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'notification', 'due', v_p."aware_at" + interval '72 hours'));
    if not v_p."actively_exploited" then
      -- A severe incident: one month after the notification (Art. 14(4)(c)).
      select x."submitted_at" into v_cra_notice_sub from "better_supabase"."incident_regulatory_filings" x
      where x."incident_id" = v_inc."id" and x."regime" = 'cra' and x."stage" = 'notification';
      v_plan := v_plan || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'final', 'due', coalesce(v_cra_notice_sub, v_p."aware_at" + interval '72 hours') + interval '1 month'));
    elsif v_p."measure_available_at" is not null then
      -- An actively exploited vulnerability: 14 days after a corrective or
      -- mitigating measure is available (Art. 14(2)(c)).
      v_plan := v_plan || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'final', 'due', v_p."measure_available_at" + interval '14 days'));
    end if;
  end if;
  select coalesce(array_agg(e ->> 'regime' || ':' || (e ->> 'stage')), '{}') into v_keys from jsonb_array_elements(v_plan) e;
  delete from "better_supabase"."reminders" r
  where r."id" in (
    select x."reminder_id" from "better_supabase"."incident_regulatory_filings" x
    where x."incident_id" = plan_incident_filings.incident_id and x."submitted_at" is null and x."reminder_id" is not null
      and not (x."regime" || ':' || x."stage" = any(v_keys))
  );
  delete from "better_supabase"."incident_regulatory_filings" x
  where x."incident_id" = v_inc."id" and x."submitted_at" is null
    and not (x."regime" || ':' || x."stage" = any(v_keys));
  for v_el in select e from jsonb_array_elements(v_plan) e loop
    v_due := (v_el ->> 'due')::timestamptz;
    insert into "better_supabase"."incident_regulatory_filings" as fl ("tenant_id", "incident_id", "regime", "stage", "due_at")
    values (v_inc."tenant_id", v_inc."id", v_el ->> 'regime', v_el ->> 'stage', v_due)
    on conflict ("incident_id", "regime", "stage") do update set "due_at" = excluded."due_at"
    where fl."submitted_at" is null;
  end loop;
  for v_filing in
    select * from "better_supabase"."incident_regulatory_filings" x where x."incident_id" = plan_incident_filings.incident_id and x."submitted_at" is null
  loop
    v_at := case
      when v_filing."due_at" is null then null
      when v_filing."due_at" - interval '2 hours' > now() then v_filing."due_at" - interval '2 hours'
      when v_filing."due_at" > now() then v_filing."due_at"
    end;
    if v_at is null then
      if v_filing."reminder_id" is not null then
        delete from "better_supabase"."reminders" r where r."id" = v_filing."reminder_id";
        update "better_supabase"."incident_regulatory_filings" x set "reminder_id" = null where x."id" = v_filing."id";
      end if;
    elsif v_filing."reminder_id" is not null then
      update "better_supabase"."reminders" r set "remind_at" = v_at where r."id" = v_filing."reminder_id";
    elsif v_user is not null then
      insert into "better_supabase"."reminders" ("tenant_id", "subject_type", "subject_id", "user_id", "offset_minutes", "remind_at")
      values (v_inc."tenant_id", 'incident', v_inc."id"::text, v_user, 0, v_at)
      returning "id" into v_reminder;
      update "better_supabase"."incident_regulatory_filings" x set "reminder_id" = v_reminder where x."id" = v_filing."id";
    end if;
  end loop;
end;
$$;
revoke execute on function "better_supabase"."plan_incident_filings"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."plan_incident_filings"(uuid) to service_role;

-- Saves the regulatory reporting profile of an incident and plans its
-- filings. attrs: regimes (nis2, dora, cra), awareAt, classification (major or
-- non_major), classifiedAt, significant, activelyExploited and
-- measureAvailableAt; a key left out keeps its value. The first save needs
-- regimes and awareAt.
create or replace function "better_supabase"."upsert_incident_regulatory_profile"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_inc "better_supabase"."incidents";
  v_old "better_supabase"."incident_regulatory_profiles";
  v_row "better_supabase"."incident_regulatory_profiles";
  v_regimes text[];
  v_aware timestamptz;
  v_class text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_inc from "better_supabase"."incidents" x where x."id" = upsert_incident_regulatory_profile.incident_id;
  if v_inc."id" is null then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_inc."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_inc."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change the regulatory profile' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if upsert_incident_regulatory_profile.attrs is null or jsonb_typeof(upsert_incident_regulatory_profile.attrs) <> 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select * into v_old from "better_supabase"."incident_regulatory_profiles" x where x."incident_id" = v_inc."id";
  if upsert_incident_regulatory_profile.attrs ? 'regimes' then
    select coalesce(array_agg(distinct e), '{}') into v_regimes
    from jsonb_array_elements_text(upsert_incident_regulatory_profile.attrs -> 'regimes') e;
  else
    v_regimes := v_old."regimes";
  end if;
  if v_regimes is null or not (v_regimes <@ array['nis2', 'dora', 'cra']) then
    raise exception 'regimes must list nis2, dora or cra' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_aware := coalesce((upsert_incident_regulatory_profile.attrs ->> 'awareAt')::timestamptz, v_old."aware_at");
  if v_aware is null then
    raise exception 'awareAt is required: when the organization became aware of the incident' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_class := case when upsert_incident_regulatory_profile.attrs ? 'classification' then upsert_incident_regulatory_profile.attrs ->> 'classification' else v_old."classification" end;
  if v_class is not null and v_class not in ('major', 'non_major') then
    raise exception 'classification must be major or non_major' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "better_supabase"."incident_regulatory_profiles" ("incident_id", "tenant_id", "regimes", "aware_at", "classification", "classified_at", "significant", "actively_exploited", "measure_available_at")
  values (v_inc."id", v_inc."tenant_id", v_regimes, v_aware, v_class,
    case when upsert_incident_regulatory_profile.attrs ? 'classifiedAt' then (upsert_incident_regulatory_profile.attrs ->> 'classifiedAt')::timestamptz else v_old."classified_at" end,
    coalesce((upsert_incident_regulatory_profile.attrs ->> 'significant')::boolean, v_old."significant", false),
    coalesce((upsert_incident_regulatory_profile.attrs ->> 'activelyExploited')::boolean, v_old."actively_exploited", false),
    case when upsert_incident_regulatory_profile.attrs ? 'measureAvailableAt' then (upsert_incident_regulatory_profile.attrs ->> 'measureAvailableAt')::timestamptz else v_old."measure_available_at" end)
  on conflict ("incident_id") do update set
    "regimes" = excluded."regimes", "aware_at" = excluded."aware_at", "classification" = excluded."classification",
    "classified_at" = excluded."classified_at", "significant" = excluded."significant",
    "actively_exploited" = excluded."actively_exploited", "measure_available_at" = excluded."measure_available_at",
    "updated_at" = now()
  returning * into v_row;
  perform "better_supabase"."plan_incident_filings"(v_inc."id");
  perform "better_supabase".emit_event(
    'incident_profile.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'incidentId', v_row."incident_id", 'regimes', to_jsonb(v_row."regimes")),
    'incidents/' || v_row."incident_id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/incidents'
  );
  perform better_supabase.audit_event(
    event_type => 'incident_profile.updated',
    category => 'configuration',
    target_type => 'incident',
    record_id => v_row."incident_id"::text,
    summary => 'regulatory profile saved',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'incidentId', v_row."incident_id", 'regimes', to_jsonb(v_row."regimes"))
  );
  return jsonb_build_object('incidentId', v_row."incident_id", 'organizationId', v_row."tenant_id", 'regimes', to_jsonb(v_row."regimes"), 'awareAt', v_row."aware_at", 'classification', v_row."classification", 'classifiedAt', v_row."classified_at", 'significant', v_row."significant", 'activelyExploited', v_row."actively_exploited", 'measureAvailableAt', v_row."measure_available_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('filings', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'incidentId', y."incident_id", 'regime', y."regime", 'stage', y."stage", 'dueAt', y."due_at", 'submittedAt', y."submitted_at", 'submittedBy', y."submitted_by", 'reference', y."reference", 'notes', y."notes", 'createdAt', y."created_at") order by y."due_at" nulls last, y."regime", y."stage") from "better_supabase"."incident_regulatory_filings" y where y."incident_id" = v_row."incident_id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."upsert_incident_regulatory_profile"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_incident_regulatory_profile"(uuid, jsonb) to authenticated, service_role;

-- The regulatory profile of an incident with its filings, or null.
create or replace function "better_supabase"."get_incident_regulatory_profile"(incident_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('incidentId', x."incident_id", 'organizationId', x."tenant_id", 'regimes', to_jsonb(x."regimes"), 'awareAt', x."aware_at", 'classification', x."classification", 'classifiedAt', x."classified_at", 'significant', x."significant", 'activelyExploited', x."actively_exploited", 'measureAvailableAt', x."measure_available_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('filings', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'incidentId', y."incident_id", 'regime', y."regime", 'stage', y."stage", 'dueAt', y."due_at", 'submittedAt', y."submitted_at", 'submittedBy', y."submitted_by", 'reference', y."reference", 'notes', y."notes", 'createdAt', y."created_at") order by y."due_at" nulls last, y."regime", y."stage") from "better_supabase"."incident_regulatory_filings" y where y."incident_id" = x."incident_id"), '[]'::jsonb))
  from "better_supabase"."incident_regulatory_profiles" x
  where x."incident_id" = get_incident_regulatory_profile.incident_id
$$;
revoke execute on function "better_supabase"."get_incident_regulatory_profile"(uuid) from public, anon;
grant execute on function "better_supabase"."get_incident_regulatory_profile"(uuid) to authenticated, service_role;

-- The filings of an organization, the earliest deadline first. Without
-- pending, only the ones not submitted yet.
create or replace function "better_supabase"."list_incident_filings"(tenant uuid, pending boolean default true)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_incident_filings.tenant, 'incidents.read'), false)) then
    raise exception 'not allowed to read incident filings' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'incidentId', x."incident_id", 'regime', x."regime", 'stage', x."stage", 'dueAt', x."due_at", 'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by", 'reference', x."reference", 'notes', x."notes", 'createdAt', x."created_at") order by x."due_at" nulls last, x."id")
    from "better_supabase"."incident_regulatory_filings" x
    where x."tenant_id" = list_incident_filings.tenant
      and (coalesce(list_incident_filings.pending, true) is false or x."submitted_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_incident_filings"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_incident_filings"(uuid, boolean) to authenticated, service_role;

-- Records that a filing was submitted to the authority: when, by whom and the
-- reference the authority gave. A later stage's deadline then counts from it,
-- and the reminder for the filing is removed.
-- @bsb-human-only
create or replace function "better_supabase"."submit_incident_filing"(incident_id uuid, regime text, stage text, reference text default null, notes text default null, submitted_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."incident_regulatory_filings";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incident_regulatory_filings" x
  where x."incident_id" = submit_incident_filing.incident_id and x."regime" = submit_incident_filing.regime and x."stage" = submit_incident_filing.stage
  for update;
  if v_row."id" is null then
    raise exception 'no such filing is planned for this incident' using errcode = 'P0002', hint = 'INCIDENT_FILING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'no such filing is planned for this incident' using errcode = 'P0002', hint = 'INCIDENT_FILING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to record a filing' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if v_row."submitted_at" is not null then
    raise exception 'this filing was submitted already' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if length(submit_incident_filing.reference) > 200 or length(submit_incident_filing.notes) > 5000 then
    raise exception 'the reference holds at most 200 characters and the notes 5000' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  update "better_supabase"."incident_regulatory_filings" x
  set "submitted_at" = coalesce(submit_incident_filing.submitted_at, now()), "submitted_by" = auth.uid(),
    "reference" = nullif(trim(submit_incident_filing.reference), ''), "notes" = nullif(trim(submit_incident_filing.notes), '')
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."reminder_id" is not null then
    delete from "better_supabase"."reminders" r where r."id" = v_row."reminder_id";
    update "better_supabase"."incident_regulatory_filings" x set "reminder_id" = null where x."id" = v_row."id";
  end if;
  perform "better_supabase"."plan_incident_filings"(v_row."incident_id");
  select * into v_row from "better_supabase"."incident_regulatory_filings" x where x."id" = v_row."id";
  perform "better_supabase".emit_event(
    'incident_filing.submitted',
    jsonb_build_object('organizationId', v_row."tenant_id", 'incidentId', v_row."incident_id", 'id', v_row."id", 'regime', v_row."regime", 'stage', v_row."stage", 'dueAt', v_row."due_at", 'reference', v_row."reference"),
    'incidents/' || v_row."incident_id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/incidents'
  );
  perform better_supabase.audit_event(
    event_type => 'incident_filing.submitted',
    category => 'data',
    target_type => 'incident',
    record_id => v_row."incident_id"::text,
    summary => v_row."regime" || ' ' || v_row."stage" || ' submitted',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'incidentId', v_row."incident_id", 'id', v_row."id", 'regime', v_row."regime", 'stage', v_row."stage", 'dueAt', v_row."due_at", 'reference', v_row."reference")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'incidentId', v_row."incident_id", 'regime', v_row."regime", 'stage', v_row."stage", 'dueAt', v_row."due_at", 'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by", 'reference', v_row."reference", 'notes', v_row."notes", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."submit_incident_filing"(uuid, text, text, text, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."submit_incident_filing"(uuid, text, text, text, text, timestamptz) to authenticated, service_role;

-- Creates or changes the organization's status page. A slug another
-- organization uses fails with STATUS_PAGE_SLUG_TAKEN.
create or replace function "better_supabase"."upsert_status_page"(tenant uuid, slug text, title text, description text default null, published boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incident_status_pages"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_status_page.tenant, 'incidents.manage'), false)) then
    raise exception 'not allowed to manage the status page' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if upsert_status_page.slug is null or upsert_status_page.slug !~ '^[a-z0-9][a-z0-9-]{1,62}$' then
    raise exception 'the slug takes 2 to 63 lowercase letters, digits and dashes' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."incident_status_pages" x where x."slug" = upsert_status_page.slug and x."tenant_id" <> upsert_status_page.tenant
  ) then
    raise exception 'another organization uses this slug' using errcode = '23505', hint = 'STATUS_PAGE_SLUG_TAKEN';
  end if;
  insert into "better_supabase"."incident_status_pages" ("tenant_id", "slug", "title", "description", "published")
  values (upsert_status_page.tenant, upsert_status_page.slug, trim(upsert_status_page.title), upsert_status_page.description, coalesce(upsert_status_page.published, false))
  on conflict ("tenant_id") do update
    set "slug" = excluded."slug", "title" = excluded."title", "description" = excluded."description",
      "published" = excluded."published", "updated_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'slug', v_row."slug", 'title', v_row."title", 'description', v_row."description", 'published', v_row."published", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_status_page"(uuid, text, text, text, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_status_page"(uuid, text, text, text, boolean) to authenticated, service_role;

create or replace function "better_supabase"."get_status_page"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'slug', x."slug", 'title', x."title", 'description', x."description", 'published', x."published", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."incident_status_pages" x where x."tenant_id" = get_status_page.tenant
$$;
revoke execute on function "better_supabase"."get_status_page"(uuid) from public, anon;
grant execute on function "better_supabase"."get_status_page"(uuid) to authenticated, service_role;

-- The public status page behind a slug, for anyone: null unless the page is
-- published. It returns the page title and description, the public
-- components with their status and daily uptime over days (1 to 90, default
-- 90), and the public incidents (open ones, and those resolved in the
-- window) with their public updates and published postmortem summary.
create or replace function "better_supabase"."public_status_page"(slug text, days integer default 90)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_page "better_supabase"."incident_status_pages"%rowtype;
  v_days integer := least(greatest(coalesce(public_status_page.days, 90), 1), 90);
  v_from timestamptz;
begin
  select * into v_page from "better_supabase"."incident_status_pages" x where x."slug" = public_status_page.slug and x."published";
  if not found then
    return null;
  end if;
  v_from := (current_date - (v_days - 1))::timestamp at time zone 'UTC';
  return jsonb_build_object(
    'slug', v_page."slug",
    'title', v_page."title",
    'description', v_page."description",
    'days', v_days,
    'status', (
      select coalesce((array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], sc."status"))], 'operational')
      from "better_supabase"."incident_status_components" sc
      where sc."tenant_id" = v_page."tenant_id" and sc."public"
    ),
    'components', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', pc."id",
        'name', pc."name",
        'description', pc."description",
        'group', pc."group_name",
        'status', pc."status",
        'uptimePercent', (
          select round(100 * (1 - coalesce(sum(extract(epoch from (
            least(coalesce(uh."ended_at", now()), now()) - greatest(uh."started_at", v_from)
          ))), 0) / greatest(extract(epoch from (now() - v_from)), 1))::numeric, 3)
          from "better_supabase"."incident_status_component_history" uh
          where uh."component_id" = pc."id"
            and uh."status" in ('partial_outage', 'major_outage')
            and coalesce(uh."ended_at", now()) > v_from
        ),
        'uptime', (
          select jsonb_agg(jsonb_build_object('date', dd.d, 'status', coalesce(w.worst, 'operational'), 'downMinutes', coalesce(w.down, 0)) order by dd.d)
          from (select (current_date - n)::date as d from generate_series(0, v_days - 1) n) dd
          cross join lateral (
            select (array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], dh."status"))] as worst,
              (coalesce(sum(extract(epoch from (
                least(coalesce(dh."ended_at", now()), (dd.d + 1)::timestamp at time zone 'UTC')
                - greatest(dh."started_at", dd.d::timestamp at time zone 'UTC')
              ))) filter (where dh."status" in ('partial_outage', 'major_outage')), 0) / 60)::integer as down
            from "better_supabase"."incident_status_component_history" dh
            where dh."component_id" = pc."id"
              and dh."started_at" < (dd.d + 1)::timestamp at time zone 'UTC'
              and coalesce(dh."ended_at", now()) > dd.d::timestamp at time zone 'UTC'
          ) w
        )
      ) order by pc."position", pc."name"), '[]'::jsonb)
      from "better_supabase"."incident_status_components" pc
      where pc."tenant_id" = v_page."tenant_id" and pc."public"
    ),
    'incidents', (
      select coalesce(jsonb_agg(jsonb_build_object(
      'id', pi0."id",
      'title', pi0."title",
      'severity', pi0."severity",
      'status', pi0."status",
      'startedAt', pi0."started_at",
      'resolvedAt', pi0."resolved_at",
      'components', (
        select coalesce(jsonb_agg(jsonb_build_object('id', pc."id", 'name', pc."name", 'impact', pi."impact") order by pc."position", pc."name"), '[]'::jsonb)
        from "better_supabase"."incident_impacts" pi join "better_supabase"."incident_status_components" pc on pc."id" = pi."component_id"
        where pi."incident_id" = pi0."id" and pc."public"
      ),
      'updates', (
        select coalesce(jsonb_agg(jsonb_build_object('status', pu."status", 'body', pu."body", 'createdAt', pu."created_at") order by pu."created_at" desc), '[]'::jsonb)
        from "better_supabase"."incident_updates" pu
        where pu."incident_id" = pi0."id" and pu."public"
      ),
      'postmortem', (
        select jsonb_build_object('summary', pp."summary", 'publishedAt', pp."published_at")
        from "better_supabase"."incident_postmortems" pp
        where pp."incident_id" = pi0."id" and pp."status" = 'published'
      )
    ) order by pi0."started_at" desc), '[]'::jsonb)
      from "better_supabase"."incidents" pi0
      where pi0."tenant_id" = v_page."tenant_id" and pi0."public"
        and (pi0."resolved_at" is null or pi0."resolved_at" >= v_from)
    )
  );
end;
$$;
revoke all on function "better_supabase"."public_status_page"(text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."public_status_page"(text, integer) to anon, authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."incident_status_components" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_status_components" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_status_components" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_status_components" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_status_component_history" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_status_component_history" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_status_component_history" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_status_component_history" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incidents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incidents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incidents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incidents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_updates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_updates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_updates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_updates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_impacts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_impacts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_impacts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_impacts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_postmortems" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_postmortems" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_postmortems" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_postmortems" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_postmortem_actions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_postmortem_actions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_postmortem_actions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_postmortem_actions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_regulatory_profiles" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_regulatory_profiles" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_regulatory_profiles" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_regulatory_profiles" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_regulatory_filings" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_regulatory_filings" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_regulatory_filings" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_regulatory_filings" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_status_pages" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_status_pages" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_status_pages" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_status_pages" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "incident_regulatory_filings_tenant_id_idx" on "better_supabase"."incident_regulatory_filings" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."incident_status_components"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incidents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incident_postmortems"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incident_regulatory_profiles"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incident_status_pages"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.incidents deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"incident","event_prefix":"incident"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.incident_status_components deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"status_component","event_prefix":"status_component"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.incident_postmortems deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"incident_postmortem","event_prefix":"incident_postmortem"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.incident_status_pages deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"status_page","event_prefix":"status_page"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_127_incidents.sql
-- better-supabase module: incidents
-- @bsb-block-data incidents
-- @bsb-hash sha256:f6fcc5899b31cc05cb008985cc56ce9548a5a99291841b96bc19c924850bc989
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('incidents', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_127_incidents.sql
-- better-supabase module: incidents
-- @bsb-block incidents@4 managed
-- @bsb-hash sha256:cbabdb673771198e41be3781a8e0a59a6713602cf3914ea56172a1424da74b96
-- Incidents with a severity, a status timeline of updates, the components they affect and a postmortem, plus a public status page: component status, public incident updates and uptime history, readable anonymously through one function that returns only the fields marked public.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Incidents: severity, a status timeline, affected components, postmortems,
-- and a public status page read through one narrow function.

-- The services a status page reports on. status follows the worst impact of
-- the open incidents on the component; nothing else writes it.
create table "app_private"."incident_status_components" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_incident_status_components_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_incident_status_components_description_check check ("description" is null or length("description") <= 2000),
  "group_name" text constraint bsb_incident_status_components_group_name_check check ("group_name" is null or length("group_name") <= 100),
  -- Whether the component shows on the public status page.
  "public" boolean not null default true,
  "status" text not null default 'operational' constraint bsb_incident_status_components_status_check check ("status" in ('operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage')),
  "position" integer not null default 0,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create index "incident_status_components_tenant_idx" on "app_private"."incident_status_components" ("tenant_id", "position");
alter table "app_private"."incident_status_components" enable row level security;
revoke all on "app_private"."incident_status_components" from public, anon, authenticated;
grant select on "app_private"."incident_status_components" to authenticated;
grant all on "app_private"."incident_status_components" to service_role;
create policy bsb_incident_status_components_read on "app_private"."incident_status_components"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One row per status a component held, for the uptime history.
create table "app_private"."incident_status_component_history" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "component_id" uuid not null,
  "status" text not null constraint bsb_incident_status_component_history_status_check check ("status" in ('operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage')),
  "started_at" timestamptz not null default now(),
  "ended_at" timestamptz,
  constraint bsb_incident_status_component_history_check check ("ended_at" is null or "ended_at" >= "started_at"),
  foreign key ("tenant_id", "component_id") references "app_private"."incident_status_components" ("tenant_id", "id") on delete cascade
);
create index "incident_status_component_history_component_idx" on "app_private"."incident_status_component_history" ("tenant_id", "component_id", "started_at");
create unique index "incident_status_component_history_open_idx" on "app_private"."incident_status_component_history" ("component_id") where "ended_at" is null;
alter table "app_private"."incident_status_component_history" enable row level security;
revoke all on "app_private"."incident_status_component_history" from public, anon, authenticated;
grant select on "app_private"."incident_status_component_history" to authenticated;
grant all on "app_private"."incident_status_component_history" to service_role;
create policy bsb_incident_status_component_history_read on "app_private"."incident_status_component_history"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

create table "app_private"."incidents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "title" text not null constraint bsb_incidents_title_check check (length("title") >= 1 and length("title") <= 200),
  -- Internal detail; the public status page never shows it.
  "description" text constraint bsb_incidents_description_check check ("description" is null or length("description") <= 10000),
  "severity" text not null default 'sev3' constraint bsb_incidents_severity_check check ("severity" in ('sev1', 'sev2', 'sev3', 'sev4')),
  "status" text not null default 'investigating' constraint bsb_incidents_status_check check ("status" in ('investigating', 'identified', 'monitoring', 'resolved')),
  -- Whether the incident, its public updates and its published postmortem
  -- summary show on the public status page.
  "public" boolean not null default false,
  "commander_id" uuid,
  "started_at" timestamptz not null default now(),
  "resolved_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_incidents_check check (("status" = 'resolved') = ("resolved_at" is not null)),
  unique ("tenant_id", "id")
);
create index "incidents_tenant_idx" on "app_private"."incidents" ("tenant_id", "started_at" desc, "id" desc);
create index "incidents_open_idx" on "app_private"."incidents" ("tenant_id") where "status" <> 'resolved';
create index "incidents_commander_idx" on "app_private"."incidents" ("tenant_id", "commander_id") where "commander_id" is not null;
alter table "app_private"."incidents" enable row level security;
revoke all on "app_private"."incidents" from public, anon, authenticated;
grant select on "app_private"."incidents" to authenticated;
grant all on "app_private"."incidents" to service_role;
create policy bsb_incidents_read on "app_private"."incidents"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- The status timeline: each update sets the incident's status.
create table "app_private"."incident_updates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "incident_id" uuid not null,
  "status" text not null constraint bsb_incident_updates_status_check check ("status" in ('investigating', 'identified', 'monitoring', 'resolved')),
  "body" text not null constraint bsb_incident_updates_body_check check (length("body") >= 1 and length("body") <= 10000),
  "public" boolean not null default false,
  "author_id" uuid,
  -- clock_timestamp keeps the timeline in order when one transaction posts
  -- several updates.
  "created_at" timestamptz not null default clock_timestamp(),
  foreign key ("tenant_id", "incident_id") references "app_private"."incidents" ("tenant_id", "id") on delete cascade
);
create index "incident_updates_parent_idx" on "app_private"."incident_updates" ("tenant_id", "incident_id", "created_at");
create index "incident_updates_parent_lookup_idx" on "app_private"."incident_updates" ("incident_id", "created_at");
alter table "app_private"."incident_updates" enable row level security;
revoke all on "app_private"."incident_updates" from public, anon, authenticated;
grant select on "app_private"."incident_updates" to authenticated;
grant all on "app_private"."incident_updates" to service_role;
create policy bsb_incident_updates_read on "app_private"."incident_updates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

create table "app_private"."incident_impacts" (
  "tenant_id" uuid not null,
  "incident_id" uuid not null,
  "component_id" uuid not null,
  "impact" text not null constraint bsb_incident_impacts_impact_check check ("impact" in ('maintenance', 'degraded', 'partial_outage', 'major_outage')),
  primary key ("incident_id", "component_id"),
  foreign key ("tenant_id", "incident_id") references "app_private"."incidents" ("tenant_id", "id") on delete cascade,
  foreign key ("tenant_id", "component_id") references "app_private"."incident_status_components" ("tenant_id", "id") on delete cascade
);
create index "incident_impacts_parent_idx" on "app_private"."incident_impacts" ("tenant_id", "incident_id");
create index "incident_impacts_component_idx" on "app_private"."incident_impacts" ("tenant_id", "component_id");
alter table "app_private"."incident_impacts" enable row level security;
revoke all on "app_private"."incident_impacts" from public, anon, authenticated;
grant select on "app_private"."incident_impacts" to authenticated;
grant all on "app_private"."incident_impacts" to service_role;
create policy bsb_incident_impacts_read on "app_private"."incident_impacts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

create table "app_private"."incident_postmortems" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "incident_id" uuid not null unique,
  -- The only postmortem field a public incident's status page shows.
  "summary" text constraint bsb_incident_postmortems_summary_check check ("summary" is null or length("summary") <= 4000),
  "impact" text constraint bsb_incident_postmortems_impact_check check ("impact" is null or length("impact") <= 10000),
  "root_cause" text constraint bsb_incident_postmortems_root_cause_check check ("root_cause" is null or length("root_cause") <= 10000),
  "resolution" text constraint bsb_incident_postmortems_resolution_check check ("resolution" is null or length("resolution") <= 10000),
  "status" text not null default 'draft' constraint bsb_incident_postmortems_status_check check ("status" in ('draft', 'published')),
  "published_at" timestamptz,
  "author_id" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("tenant_id", "incident_id") references "app_private"."incidents" ("tenant_id", "id") on delete cascade
);
create index "incident_postmortems_tenant_idx" on "app_private"."incident_postmortems" ("tenant_id", "incident_id");
alter table "app_private"."incident_postmortems" enable row level security;
revoke all on "app_private"."incident_postmortems" from public, anon, authenticated;
grant select on "app_private"."incident_postmortems" to authenticated;
grant all on "app_private"."incident_postmortems" to service_role;
create policy bsb_incident_postmortems_read on "app_private"."incident_postmortems"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One status page per organization. Anonymous visitors read it only through
-- public_status_page(slug), never through these tables.
create table "app_private"."incident_status_pages" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null unique,
  "slug" text not null unique constraint bsb_incident_status_pages_slug_check check ("slug" ~ '^[a-z0-9][a-z0-9-]{1,62}$'),
  "title" text not null constraint bsb_incident_status_pages_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_incident_status_pages_description_check check ("description" is null or length("description") <= 2000),
  "published" boolean not null default false,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
alter table "app_private"."incident_status_pages" enable row level security;
revoke all on "app_private"."incident_status_pages" from public, anon, authenticated;
grant select on "app_private"."incident_status_pages" to authenticated;
grant all on "app_private"."incident_status_pages" to service_role;
create policy bsb_incident_status_pages_read on "app_private"."incident_status_pages"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- The regulatory reporting profile of an incident: which regimes apply, when
-- the organization became aware, and the facts that move a deadline.
create table "app_private"."incident_regulatory_profiles" (
  "incident_id" uuid primary key references "app_private"."incidents" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "regimes" text[] not null default '{}' constraint bsb_incident_regulatory_profiles_regimes_check check ("regimes" <@ array['nis2', 'dora', 'cra']),
  "aware_at" timestamptz not null,
  "classification" text constraint bsb_incident_regulatory_profiles_classification_check check ("classification" is null or "classification" in ('major', 'non_major')),
  "classified_at" timestamptz,
  "significant" boolean not null default false,
  "actively_exploited" boolean not null default false,
  "measure_available_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create index "incident_regulatory_profiles_tenant_idx" on "app_private"."incident_regulatory_profiles" ("tenant_id");
alter table "app_private"."incident_regulatory_profiles" enable row level security;
revoke all on "app_private"."incident_regulatory_profiles" from public, anon, authenticated;
grant select on "app_private"."incident_regulatory_profiles" to authenticated;
grant all on "app_private"."incident_regulatory_profiles" to service_role;
create policy bsb_incident_regulatory_profiles_read on "app_private"."incident_regulatory_profiles"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One row per deadline. A submission fills submitted_at and the reference the
-- authority gave; reminder_id is the reminder that warns the commander.
create table "app_private"."incident_regulatory_filings" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "incident_id" uuid not null references "app_private"."incidents" ("id") on delete cascade,
  "regime" text not null constraint bsb_incident_regulatory_filings_regime_check check ("regime" in ('nis2', 'dora', 'cra')),
  "stage" text not null constraint bsb_incident_regulatory_filings_stage_check check ("stage" in ('early_warning', 'notification', 'initial', 'intermediate', 'final')),
  "due_at" timestamptz,
  "reminder_id" uuid,
  "submitted_at" timestamptz,
  "submitted_by" uuid,
  "reference" text constraint bsb_incident_regulatory_filings_reference_check check ("reference" is null or length("reference") <= 200),
  "notes" text constraint bsb_incident_regulatory_filings_notes_check check ("notes" is null or length("notes") <= 5000),
  "created_at" timestamptz not null default now(),
  unique ("incident_id", "regime", "stage")
);
create index "incident_regulatory_filings_tenant_idx" on "app_private"."incident_regulatory_filings" ("tenant_id", "due_at") where "submitted_at" is null;
alter table "app_private"."incident_regulatory_filings" enable row level security;
revoke all on "app_private"."incident_regulatory_filings" from public, anon, authenticated;
grant select on "app_private"."incident_regulatory_filings" to authenticated;
grant all on "app_private"."incident_regulatory_filings" to service_role;
create policy bsb_incident_regulatory_filings_read on "app_private"."incident_regulatory_filings"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- Sets each component's status to the worst impact of the open incidents on
-- it, and keeps the uptime history in step.
create or replace function "app_private"."incident_refresh_components"(component_ids uuid[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_component "app_private"."incident_status_components"%rowtype;
  v_status text;
begin
  for v_component in
    select * from "app_private"."incident_status_components" x where x."id" = any(incident_refresh_components.component_ids) for update
  loop
    select coalesce(
      (array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], im."impact"))],
      'operational'
    ) into v_status
    from "app_private"."incident_impacts" im
    join "app_private"."incidents" ii on ii."id" = im."incident_id"
    where im."component_id" = v_component."id" and ii."status" <> 'resolved';
    continue when v_status = v_component."status";
    update "app_private"."incident_status_components" x set "status" = v_status, "updated_at" = now()
      where x."id" = v_component."id";
    update "app_private"."incident_status_component_history" x set "ended_at" = now()
      where x."component_id" = v_component."id" and x."ended_at" is null;
    insert into "app_private"."incident_status_component_history" ("tenant_id", "component_id", "status")
    values (v_component."tenant_id", v_component."id", v_status);
    null;
  end loop;
end;
$$;
revoke execute on function "app_private"."incident_refresh_components"(uuid[]) from public, anon, authenticated;
grant execute on function "app_private"."incident_refresh_components"(uuid[]) to service_role;

-- Replaces an incident's impacts with [{ componentId, impact }] and refreshes
-- the components it touched before and after.
create or replace function "app_private"."incident_apply_impacts"(incident_id uuid, impacts jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."incidents"%rowtype;
  v_before uuid[];
  v_item jsonb;
  v_component uuid;
begin
  select * into v_row from "app_private"."incidents" x where x."id" = incident_apply_impacts.incident_id;
  if jsonb_typeof(coalesce(incident_apply_impacts.impacts, '[]'::jsonb)) <> 'array' then
    raise exception 'impacts must be an array' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(array_agg(x."component_id"), '{}') into v_before
    from "app_private"."incident_impacts" x where x."incident_id" = v_row."id";
  delete from "app_private"."incident_impacts" x where x."incident_id" = v_row."id";
  for v_item in select value from jsonb_array_elements(coalesce(incident_apply_impacts.impacts, '[]'::jsonb))
  loop
    v_component := nullif(v_item ->> 'componentId', '')::uuid;
    if not exists (
      select 1 from "app_private"."incident_status_components" x where x."id" = v_component and x."tenant_id" = v_row."tenant_id"
    ) then
      raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
    end if;
    if coalesce(v_item ->> 'impact', '') not in ('maintenance', 'degraded', 'partial_outage', 'major_outage') then
      raise exception 'impact must be degraded, partial_outage, major_outage or maintenance' using errcode = '22023', hint = 'INCIDENTS_INVALID';
    end if;
    insert into "app_private"."incident_impacts" ("tenant_id", "incident_id", "component_id", "impact")
    values (v_row."tenant_id", v_row."id", v_component, v_item ->> 'impact')
    on conflict ("incident_id", "component_id") do update set "impact" = excluded."impact";
  end loop;
  perform "app_private"."incident_refresh_components"(
    v_before || array(select x."component_id" from "app_private"."incident_impacts" x where x."incident_id" = v_row."id")
  );
end;
$$;
revoke execute on function "app_private"."incident_apply_impacts"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."incident_apply_impacts"(uuid, jsonb) to service_role;

-- Creates a component by name, or changes one (component_id).
create or replace function "app_private"."upsert_status_component"(tenant uuid, name text, description text default null, group_name text default null, is_public boolean default true, sort_position integer default 0, component_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."incident_status_components"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_status_component.tenant, 'incidents.manage'), false)) then
    raise exception 'not allowed to manage status components' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if nullif(trim(upsert_status_component.name), '') is null then
    raise exception 'a component needs a name' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if upsert_status_component.component_id is null then
    insert into "app_private"."incident_status_components" ("tenant_id", "name", "description", "group_name", "public", "position")
    values (upsert_status_component.tenant, trim(upsert_status_component.name), upsert_status_component.description,
      nullif(trim(upsert_status_component.group_name), ''), coalesce(upsert_status_component.is_public, true), coalesce(upsert_status_component.sort_position, 0))
    returning * into v_row;
    insert into "app_private"."incident_status_component_history" ("tenant_id", "component_id", "status")
    values (v_row."tenant_id", v_row."id", v_row."status");
  else
    update "app_private"."incident_status_components" x set "name" = trim(upsert_status_component.name), "description" = upsert_status_component.description,
      "group_name" = nullif(trim(upsert_status_component.group_name), ''), "public" = coalesce(upsert_status_component.is_public, true),
      "position" = coalesce(upsert_status_component.sort_position, 0), "updated_at" = now()
      where x."id" = upsert_status_component.component_id and x."tenant_id" = upsert_status_component.tenant
      returning * into v_row;
    if not found then
      raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'group', v_row."group_name", 'public', v_row."public", 'status', v_row."status", 'position', v_row."position", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."upsert_status_component"(uuid, text, text, text, boolean, integer, uuid) from public, anon;
grant execute on function "app_private"."upsert_status_component"(uuid, text, text, text, boolean, integer, uuid) to authenticated, service_role;

create or replace function "app_private"."delete_status_component"(component_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."incident_status_components"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."incident_status_components" x where x."id" = delete_status_component.component_id;
  if not found then
    raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.manage'), false)) then
    raise exception 'not allowed to manage status components' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  delete from "app_private"."incident_status_components" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'deleted', true);
end;
$$;
revoke execute on function "app_private"."delete_status_component"(uuid) from public, anon;
grant execute on function "app_private"."delete_status_component"(uuid) to authenticated, service_role;

create or replace function "app_private"."list_status_components"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'group', x."group_name", 'public', x."public", 'status', x."status", 'position', x."position", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."position", x."name"), '[]'::jsonb)
  from "app_private"."incident_status_components" x
  where x."tenant_id" = list_status_components.tenant
$$;
revoke execute on function "app_private"."list_status_components"(uuid) from public, anon;
grant execute on function "app_private"."list_status_components"(uuid) to authenticated, service_role;

-- Opens an incident. attrs: title (required), description, severity (sev1
-- to sev4, default sev3), public, commanderId, message (the first timeline
-- update) and impacts ([{ componentId, impact }]).

create or replace function "app_private"."open_incident"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."incidents"%rowtype;
  v_claims text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_incident.tenant, 'incidents.write'), false)) then
    raise exception 'not allowed to open incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(open_incident.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if nullif(trim(open_incident.attrs ->> 'title'), '') is null then
    raise exception 'an incident needs a title' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if coalesce(open_incident.attrs ->> 'severity', 'sev3') not in ('sev1', 'sev2', 'sev3', 'sev4') then
    raise exception 'severity must be sev1, sev2, sev3 or sev4' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if open_incident.attrs ? 'commanderId' and open_incident.attrs ->> 'commanderId' is not null
    and not exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = open_incident.tenant and mm."user_id" = (open_incident.attrs ->> 'commanderId')::uuid) then
    raise exception 'the commander must be a member of the organization' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "app_private"."incidents" ("tenant_id", "title", "description", "severity", "public", "commander_id", "created_by")
  values (open_incident.tenant, trim(open_incident.attrs ->> 'title'), open_incident.attrs ->> 'description',
    coalesce(open_incident.attrs ->> 'severity', 'sev3'), coalesce((open_incident.attrs ->> 'public')::boolean, false),
    (open_incident.attrs ->> 'commanderId')::uuid, auth.uid())
  returning * into v_row;
  if nullif(trim(open_incident.attrs ->> 'message'), '') is not null then
    insert into "app_private"."incident_updates" ("tenant_id", "incident_id", "status", "body", "public", "author_id")
    values (v_row."tenant_id", v_row."id", v_row."status", trim(open_incident.attrs ->> 'message'), v_row."public", auth.uid());
  end if;
  perform "app_private"."incident_apply_impacts"(v_row."id", open_incident.attrs -> 'impacts');
  null;
  if v_row."commander_id" is not null and v_row."commander_id" is distinct from auth.uid() then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "app_private"."incident_impacts" im join "app_private"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "app_private"."open_incident"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."open_incident"(uuid, jsonb) to authenticated, service_role;

-- Changes an incident. attrs: title, description, severity, public and
-- commanderId; a key left out keeps its value. The status moves only
-- through post_incident_update.

create or replace function "app_private"."update_incident"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."incidents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."incidents" x where x."id" = update_incident.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(update_incident.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ? 'title' and nullif(trim(update_incident.attrs ->> 'title'), '') is null then
    raise exception 'an incident needs a title' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ? 'severity' and coalesce(update_incident.attrs ->> 'severity', '') not in ('sev1', 'sev2', 'sev3', 'sev4') then
    raise exception 'severity must be sev1, sev2, sev3 or sev4' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ->> 'commanderId' is not null
    and not exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = v_row."tenant_id" and mm."user_id" = (update_incident.attrs ->> 'commanderId')::uuid) then
    raise exception 'the commander must be a member of the organization' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  update "app_private"."incidents" x set
    "title" = case when update_incident.attrs ? 'title' then trim(update_incident.attrs ->> 'title') else x."title" end,
    "description" = case when update_incident.attrs ? 'description' then update_incident.attrs ->> 'description' else x."description" end,
    "severity" = case when update_incident.attrs ? 'severity' then update_incident.attrs ->> 'severity' else x."severity" end,
    "public" = case when update_incident.attrs ? 'public' then coalesce((update_incident.attrs ->> 'public')::boolean, false) else x."public" end,
    "commander_id" = case when update_incident.attrs ? 'commanderId' then (update_incident.attrs ->> 'commanderId')::uuid else x."commander_id" end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "app_private"."incident_impacts" im join "app_private"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "app_private"."update_incident"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."update_incident"(uuid, jsonb) to authenticated, service_role;

-- Adds a timeline update and moves the incident to its status (null keeps
-- the current one). is_public defaults to the incident's own flag; a public
-- update on a private incident still stays off the status page.
create or replace function "app_private"."post_incident_update"(incident_id uuid, status text, body text, is_public boolean default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."incidents"%rowtype;
  v_from text;
  v_update "app_private"."incident_updates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."incidents" x where x."id" = post_incident_update.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to update incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if post_incident_update.status is not null and post_incident_update.status not in ('investigating', 'identified', 'monitoring', 'resolved') then
    raise exception 'status must be investigating, identified, monitoring or resolved' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if nullif(trim(post_incident_update.body), '') is null then
    raise exception 'an update needs a body' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_from := v_row."status";
  update "app_private"."incidents" x set
    "status" = coalesce(post_incident_update.status, x."status"),
    "resolved_at" = case
      when coalesce(post_incident_update.status, x."status") <> 'resolved' then null
      else coalesce(x."resolved_at", now())
    end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  insert into "app_private"."incident_updates" ("tenant_id", "incident_id", "status", "body", "public", "author_id")
  values (v_row."tenant_id", v_row."id", v_row."status", trim(post_incident_update.body),
    coalesce(post_incident_update.is_public, v_row."public"), auth.uid())
  returning * into v_update;
  if v_from is distinct from v_row."status" then
    perform "app_private"."incident_refresh_components"(
      array(select x."component_id" from "app_private"."incident_impacts" x where x."incident_id" = v_row."id")
    );
  end if;
  null;
  if v_row."status" = 'resolved' and v_from <> 'resolved' then
    null;
  end if;
  return jsonb_build_object('id', v_update."id", 'incidentId', v_update."incident_id", 'status', v_update."status", 'body', v_update."body", 'public', v_update."public", 'authorId', v_update."author_id", 'createdAt', v_update."created_at");
end;
$$;
revoke execute on function "app_private"."post_incident_update"(uuid, text, text, boolean) from public, anon;
grant execute on function "app_private"."post_incident_update"(uuid, text, text, boolean) to authenticated, service_role;

create or replace function "app_private"."set_incident_impacts"(incident_id uuid, impacts jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."incidents"%rowtype;
begin
  select * into v_row from "app_private"."incidents" x where x."id" = set_incident_impacts.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  perform "app_private"."incident_apply_impacts"(v_row."id", set_incident_impacts.impacts);
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "app_private"."incident_impacts" im join "app_private"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "app_private"."set_incident_impacts"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."set_incident_impacts"(uuid, jsonb) to authenticated, service_role;

create or replace function "app_private"."get_incident"(incident_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "app_private"."incident_impacts" im join "app_private"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) || jsonb_build_object(
    'updates', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'incidentId', y."incident_id", 'status', y."status", 'body', y."body", 'public', y."public", 'authorId', y."author_id", 'createdAt', y."created_at") order by y."created_at", y."id"), '[]'::jsonb) from "app_private"."incident_updates" y where y."incident_id" = x."id"),
    'postmortem', (select jsonb_build_object('id', z."id", 'incidentId', z."incident_id", 'summary', z."summary", 'impact', z."impact", 'rootCause', z."root_cause", 'resolution', z."resolution", 'actions', '[]'::jsonb, 'status', z."status", 'publishedAt', z."published_at", 'authorId', z."author_id", 'createdAt', z."created_at", 'updatedAt', z."updated_at") from "app_private"."incident_postmortems" z where z."incident_id" = x."id")
  )
  from "app_private"."incidents" x
  where x."id" = get_incident.incident_id
$$;
revoke execute on function "app_private"."get_incident"(uuid) from public, anon;
grant execute on function "app_private"."get_incident"(uuid) to authenticated, service_role;

-- The incidents, newest first. status: open, resolved or null for both;
-- before and before_id: the startedAt and id of the last row of the previous
-- page.

create or replace function "app_private"."list_incidents"(tenant uuid, status text default null, severity text default null, component_id uuid default null, before timestamptz default null, before_id uuid default null, page_size integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(row_json order by started desc, id desc), '[]'::jsonb)
  from (
    select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "app_private"."incident_impacts" im join "app_private"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as row_json, x."started_at" as started, x."id" as id
    from "app_private"."incidents" x
    where x."tenant_id" = list_incidents.tenant
      and (list_incidents.status is null
        or (list_incidents.status = 'open' and x."status" <> 'resolved')
        or (list_incidents.status = 'resolved' and x."status" = 'resolved'))
      and (list_incidents.severity is null or x."severity" = list_incidents.severity)
      and (list_incidents.component_id is null or exists (
        select 1 from "app_private"."incident_impacts" y where y."incident_id" = x."id" and y."component_id" = list_incidents.component_id
      ))
      and (list_incidents.before is null or (x."started_at", x."id") < (list_incidents.before, coalesce(list_incidents.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."started_at" desc, x."id" desc
    limit least(greatest(coalesce(list_incidents.page_size, 50), 1), 200)
  ) page
$$;
revoke execute on function "app_private"."list_incidents"(uuid, text, text, uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "app_private"."list_incidents"(uuid, text, text, uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- The incidents as a keyset page (ADR 0749, 0949), newest first. filters is {
-- status, severity, componentId (each a value or a list of them), search
-- (title), sort, direction, facet, count, limit, after, paged, total,
-- totalCap }. Runs with the caller's rights, as list_incidents does.
create or replace function "app_private"."page_incidents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_incidents.filters, '{}'::jsonb);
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
  if jsonb_typeof(v_filters) <> 'object' then
    raise exception 'filters must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'componentId') = 'array' then v_filters -> 'componentId'
          when jsonb_typeof(v_filters -> 'componentId') in ('string', 'number') then jsonb_build_array(v_filters -> 'componentId')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'componentId must be a uuid' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'severity') then
      raise exception 'facet is one of status, severity' using errcode = '22023', hint = 'INCIDENTS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'severity' then (x."severity")::text end) as v
      from "app_private"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "app_private"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "app_private"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "app_private"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startedAt', 'severity') then
    raise exception 'sort is one of startedAt, severity' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "app_private"."incident_impacts" im join "app_private"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "app_private"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "app_private"."incident_impacts" im join "app_private"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "app_private"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "app_private"."incident_impacts" im join "app_private"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "app_private"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "app_private"."incident_impacts" im join "app_private"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "app_private"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'severity' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "app_private"."incident_impacts" im join "app_private"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."severity")::text, (x."id")::text) as k
    from (
      select * from "app_private"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "app_private"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."severity" >= (v_after ->> 0)::text
          and (
            (x."severity" > (v_after ->> 0)::text)
            or (x."severity" = (v_after ->> 0)::text and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."severity" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'severity' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "app_private"."incident_impacts" im join "app_private"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."severity")::text, (x."id")::text) as k
    from (
      select * from "app_private"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "app_private"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."severity", x."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."severity" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "app_private"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_incidents"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_incidents"(uuid, jsonb) to authenticated, service_role;

-- Writes the incident's postmortem. attrs: summary, impact, rootCause,
-- resolution; a key left out keeps its value. Action items are tasks:
-- create_incident_postmortem_action writes them.
create or replace function "app_private"."upsert_incident_postmortem"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."incidents"%rowtype;
  v_post "app_private"."incident_postmortems"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."incidents" x where x."id" = upsert_incident_postmortem.incident_id;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to write postmortems' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_incident_postmortem.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if upsert_incident_postmortem.attrs ? 'actionItems' then
    raise exception 'actionItems was removed: create_incident_postmortem_action writes action items as tasks' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "app_private"."incident_postmortems" ("tenant_id", "incident_id", "author_id")
  values (v_row."tenant_id", v_row."id", auth.uid())
  on conflict ("incident_id") do nothing;
  update "app_private"."incident_postmortems" x set
    "summary" = case when upsert_incident_postmortem.attrs ? 'summary' then upsert_incident_postmortem.attrs ->> 'summary' else x."summary" end,
    "impact" = case when upsert_incident_postmortem.attrs ? 'impact' then upsert_incident_postmortem.attrs ->> 'impact' else x."impact" end,
    "root_cause" = case when upsert_incident_postmortem.attrs ? 'rootCause' then upsert_incident_postmortem.attrs ->> 'rootCause' else x."root_cause" end,
    "resolution" = case when upsert_incident_postmortem.attrs ? 'resolution' then upsert_incident_postmortem.attrs ->> 'resolution' else x."resolution" end,
    "updated_at" = now()
    where x."incident_id" = v_row."id"
    returning * into v_post;
  return jsonb_build_object('id', v_post."id", 'incidentId', v_post."incident_id", 'summary', v_post."summary", 'impact', v_post."impact", 'rootCause', v_post."root_cause", 'resolution', v_post."resolution", 'actions', '[]'::jsonb, 'status', v_post."status", 'publishedAt', v_post."published_at", 'authorId', v_post."author_id", 'createdAt', v_post."created_at", 'updatedAt', v_post."updated_at");
end;
$$;
revoke execute on function "app_private"."upsert_incident_postmortem"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."upsert_incident_postmortem"(uuid, jsonb) to authenticated, service_role;

-- Publishes a resolved incident's postmortem. A public incident's status page
-- then shows its summary.
create or replace function "app_private"."publish_incident_postmortem"(incident_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."incidents"%rowtype;
  v_post "app_private"."incident_postmortems"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."incidents" x where x."id" = publish_incident_postmortem.incident_id;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.manage'), false)) then
    raise exception 'not allowed to publish postmortems' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if v_row."status" <> 'resolved' then
    raise exception 'only a resolved incident''s postmortem can be published' using errcode = '55000', hint = 'INCIDENT_NOT_RESOLVED';
  end if;
  update "app_private"."incident_postmortems" x set "status" = 'published', "published_at" = coalesce(x."published_at", now()), "updated_at" = now()
    where x."incident_id" = v_row."id"
    returning * into v_post;
  if not found then
    raise exception 'the incident has no postmortem' using errcode = 'P0002', hint = 'INCIDENT_POSTMORTEM_NOT_FOUND';
  end if;
  null;
  return jsonb_build_object('id', v_post."id", 'incidentId', v_post."incident_id", 'summary', v_post."summary", 'impact', v_post."impact", 'rootCause', v_post."root_cause", 'resolution', v_post."resolution", 'actions', '[]'::jsonb, 'status', v_post."status", 'publishedAt', v_post."published_at", 'authorId', v_post."author_id", 'createdAt', v_post."created_at", 'updatedAt', v_post."updated_at");
end;
$$;
revoke execute on function "app_private"."publish_incident_postmortem"(uuid) from public, anon;
grant execute on function "app_private"."publish_incident_postmortem"(uuid) to authenticated, service_role;
-- Plans the filings of an incident from its profile. NIS2 (Art. 23) applies
-- to a significant incident: early warning (24 hours), notification (72 hours)
-- and final report (one month after the notification). DORA (Art. 19) applies
-- to a major incident: initial notification (4 hours from classifying it as
-- major, at most 24 hours from awareness), intermediate report (72 hours after
-- the initial one) and final report (one month after the intermediate one).
-- CRA (Art. 14): early warning (24 hours) and notification (72 hours), then
-- the final report 14 days after a corrective measure is available for an
-- actively exploited vulnerability, or one month after the notification for a
-- severe incident. An unsubmitted filing whose regime no longer applies is
-- removed; submitted filings keep their dates.
create or replace function "app_private"."plan_incident_filings"(incident_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_inc "app_private"."incidents";
  v_p "app_private"."incident_regulatory_profiles";
  v_filing "app_private"."incident_regulatory_filings";
  v_plan jsonb := '[]'::jsonb;
  v_keys text[];
  v_due timestamptz;
  v_initial_due timestamptz;
  v_initial_sub timestamptz;
  v_inter_due timestamptz;
  v_inter_sub timestamptz;
  v_notice_sub timestamptz;
  v_cra_notice_sub timestamptz;
  v_el jsonb;
  v_user uuid;
  v_at timestamptz;
  v_reminder uuid;
begin
  select * into v_inc from "app_private"."incidents" x where x."id" = plan_incident_filings.incident_id;
  select * into v_p from "app_private"."incident_regulatory_profiles" x where x."incident_id" = plan_incident_filings.incident_id;
  if v_p."incident_id" is null then
    return;
  end if;
  v_user := coalesce(v_inc."commander_id", v_inc."created_by", auth.uid());
  if 'nis2' = any(v_p."regimes") and v_p."significant" then
    select x."submitted_at" into v_notice_sub from "app_private"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'nis2' and x."stage" = 'notification';
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'early_warning', 'due', v_p."aware_at" + interval '24 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'notification', 'due', v_p."aware_at" + interval '72 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'final', 'due', coalesce(v_notice_sub, v_p."aware_at" + interval '72 hours') + interval '1 month'));
  end if;
  if 'dora' = any(v_p."regimes") and v_p."classification" = 'major' then
    v_initial_due := v_p."aware_at" + interval '24 hours';
    if v_p."classified_at" is not null then
      v_initial_due := least(v_initial_due, v_p."classified_at" + interval '4 hours');
    end if;
    select x."submitted_at" into v_initial_sub from "app_private"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'dora' and x."stage" = 'initial';
    v_inter_due := coalesce(v_initial_sub, v_initial_due) + interval '72 hours';
    select x."submitted_at" into v_inter_sub from "app_private"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'dora' and x."stage" = 'intermediate';
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'initial', 'due', v_initial_due))
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'intermediate', 'due', v_inter_due))
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'final', 'due', coalesce(v_inter_sub, v_inter_due) + interval '1 month'));
  end if;
  if 'cra' = any(v_p."regimes") then
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'early_warning', 'due', v_p."aware_at" + interval '24 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'notification', 'due', v_p."aware_at" + interval '72 hours'));
    if not v_p."actively_exploited" then
      -- A severe incident: one month after the notification (Art. 14(4)(c)).
      select x."submitted_at" into v_cra_notice_sub from "app_private"."incident_regulatory_filings" x
      where x."incident_id" = v_inc."id" and x."regime" = 'cra' and x."stage" = 'notification';
      v_plan := v_plan || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'final', 'due', coalesce(v_cra_notice_sub, v_p."aware_at" + interval '72 hours') + interval '1 month'));
    elsif v_p."measure_available_at" is not null then
      -- An actively exploited vulnerability: 14 days after a corrective or
      -- mitigating measure is available (Art. 14(2)(c)).
      v_plan := v_plan || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'final', 'due', v_p."measure_available_at" + interval '14 days'));
    end if;
  end if;
  select coalesce(array_agg(e ->> 'regime' || ':' || (e ->> 'stage')), '{}') into v_keys from jsonb_array_elements(v_plan) e;
  delete from "app_private"."incident_regulatory_filings" x
  where x."incident_id" = v_inc."id" and x."submitted_at" is null
    and not (x."regime" || ':' || x."stage" = any(v_keys));
  for v_el in select e from jsonb_array_elements(v_plan) e loop
    v_due := (v_el ->> 'due')::timestamptz;
    insert into "app_private"."incident_regulatory_filings" as fl ("tenant_id", "incident_id", "regime", "stage", "due_at")
    values (v_inc."tenant_id", v_inc."id", v_el ->> 'regime', v_el ->> 'stage', v_due)
    on conflict ("incident_id", "regime", "stage") do update set "due_at" = excluded."due_at"
    where fl."submitted_at" is null;
  end loop;
end;
$$;
revoke execute on function "app_private"."plan_incident_filings"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."plan_incident_filings"(uuid) to service_role;

-- Saves the regulatory reporting profile of an incident and plans its
-- filings. attrs: regimes (nis2, dora, cra), awareAt, classification (major or
-- non_major), classifiedAt, significant, activelyExploited and
-- measureAvailableAt; a key left out keeps its value. The first save needs
-- regimes and awareAt.
create or replace function "app_private"."upsert_incident_regulatory_profile"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_inc "app_private"."incidents";
  v_old "app_private"."incident_regulatory_profiles";
  v_row "app_private"."incident_regulatory_profiles";
  v_regimes text[];
  v_aware timestamptz;
  v_class text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_inc from "app_private"."incidents" x where x."id" = upsert_incident_regulatory_profile.incident_id;
  if v_inc."id" is null then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_inc."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_inc."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change the regulatory profile' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if upsert_incident_regulatory_profile.attrs is null or jsonb_typeof(upsert_incident_regulatory_profile.attrs) <> 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select * into v_old from "app_private"."incident_regulatory_profiles" x where x."incident_id" = v_inc."id";
  if upsert_incident_regulatory_profile.attrs ? 'regimes' then
    select coalesce(array_agg(distinct e), '{}') into v_regimes
    from jsonb_array_elements_text(upsert_incident_regulatory_profile.attrs -> 'regimes') e;
  else
    v_regimes := v_old."regimes";
  end if;
  if v_regimes is null or not (v_regimes <@ array['nis2', 'dora', 'cra']) then
    raise exception 'regimes must list nis2, dora or cra' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_aware := coalesce((upsert_incident_regulatory_profile.attrs ->> 'awareAt')::timestamptz, v_old."aware_at");
  if v_aware is null then
    raise exception 'awareAt is required: when the organization became aware of the incident' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_class := case when upsert_incident_regulatory_profile.attrs ? 'classification' then upsert_incident_regulatory_profile.attrs ->> 'classification' else v_old."classification" end;
  if v_class is not null and v_class not in ('major', 'non_major') then
    raise exception 'classification must be major or non_major' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "app_private"."incident_regulatory_profiles" ("incident_id", "tenant_id", "regimes", "aware_at", "classification", "classified_at", "significant", "actively_exploited", "measure_available_at")
  values (v_inc."id", v_inc."tenant_id", v_regimes, v_aware, v_class,
    case when upsert_incident_regulatory_profile.attrs ? 'classifiedAt' then (upsert_incident_regulatory_profile.attrs ->> 'classifiedAt')::timestamptz else v_old."classified_at" end,
    coalesce((upsert_incident_regulatory_profile.attrs ->> 'significant')::boolean, v_old."significant", false),
    coalesce((upsert_incident_regulatory_profile.attrs ->> 'activelyExploited')::boolean, v_old."actively_exploited", false),
    case when upsert_incident_regulatory_profile.attrs ? 'measureAvailableAt' then (upsert_incident_regulatory_profile.attrs ->> 'measureAvailableAt')::timestamptz else v_old."measure_available_at" end)
  on conflict ("incident_id") do update set
    "regimes" = excluded."regimes", "aware_at" = excluded."aware_at", "classification" = excluded."classification",
    "classified_at" = excluded."classified_at", "significant" = excluded."significant",
    "actively_exploited" = excluded."actively_exploited", "measure_available_at" = excluded."measure_available_at",
    "updated_at" = now()
  returning * into v_row;
  perform "app_private"."plan_incident_filings"(v_inc."id");
  null;
  return jsonb_build_object('incidentId', v_row."incident_id", 'organizationId', v_row."tenant_id", 'regimes', to_jsonb(v_row."regimes"), 'awareAt', v_row."aware_at", 'classification', v_row."classification", 'classifiedAt', v_row."classified_at", 'significant', v_row."significant", 'activelyExploited', v_row."actively_exploited", 'measureAvailableAt', v_row."measure_available_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('filings', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'incidentId', y."incident_id", 'regime', y."regime", 'stage', y."stage", 'dueAt', y."due_at", 'submittedAt', y."submitted_at", 'submittedBy', y."submitted_by", 'reference', y."reference", 'notes', y."notes", 'createdAt', y."created_at") order by y."due_at" nulls last, y."regime", y."stage") from "app_private"."incident_regulatory_filings" y where y."incident_id" = v_row."incident_id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."upsert_incident_regulatory_profile"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."upsert_incident_regulatory_profile"(uuid, jsonb) to authenticated, service_role;

-- The regulatory profile of an incident with its filings, or null.
create or replace function "app_private"."get_incident_regulatory_profile"(incident_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('incidentId', x."incident_id", 'organizationId', x."tenant_id", 'regimes', to_jsonb(x."regimes"), 'awareAt', x."aware_at", 'classification', x."classification", 'classifiedAt', x."classified_at", 'significant', x."significant", 'activelyExploited', x."actively_exploited", 'measureAvailableAt', x."measure_available_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('filings', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'incidentId', y."incident_id", 'regime', y."regime", 'stage', y."stage", 'dueAt', y."due_at", 'submittedAt', y."submitted_at", 'submittedBy', y."submitted_by", 'reference', y."reference", 'notes', y."notes", 'createdAt', y."created_at") order by y."due_at" nulls last, y."regime", y."stage") from "app_private"."incident_regulatory_filings" y where y."incident_id" = x."incident_id"), '[]'::jsonb))
  from "app_private"."incident_regulatory_profiles" x
  where x."incident_id" = get_incident_regulatory_profile.incident_id
$$;
revoke execute on function "app_private"."get_incident_regulatory_profile"(uuid) from public, anon;
grant execute on function "app_private"."get_incident_regulatory_profile"(uuid) to authenticated, service_role;

-- The filings of an organization, the earliest deadline first. Without
-- pending, only the ones not submitted yet.
create or replace function "app_private"."list_incident_filings"(tenant uuid, pending boolean default true)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_incident_filings.tenant, 'incidents.read'), false)) then
    raise exception 'not allowed to read incident filings' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'incidentId', x."incident_id", 'regime', x."regime", 'stage', x."stage", 'dueAt', x."due_at", 'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by", 'reference', x."reference", 'notes', x."notes", 'createdAt', x."created_at") order by x."due_at" nulls last, x."id")
    from "app_private"."incident_regulatory_filings" x
    where x."tenant_id" = list_incident_filings.tenant
      and (coalesce(list_incident_filings.pending, true) is false or x."submitted_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_incident_filings"(uuid, boolean) from public, anon;
grant execute on function "app_private"."list_incident_filings"(uuid, boolean) to authenticated, service_role;

-- Records that a filing was submitted to the authority: when, by whom and the
-- reference the authority gave. A later stage's deadline then counts from it,
-- and the reminder for the filing is removed.
-- @bsb-human-only
create or replace function "app_private"."submit_incident_filing"(incident_id uuid, regime text, stage text, reference text default null, notes text default null, submitted_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."incident_regulatory_filings";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."incident_regulatory_filings" x
  where x."incident_id" = submit_incident_filing.incident_id and x."regime" = submit_incident_filing.regime and x."stage" = submit_incident_filing.stage
  for update;
  if v_row."id" is null then
    raise exception 'no such filing is planned for this incident' using errcode = 'P0002', hint = 'INCIDENT_FILING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'no such filing is planned for this incident' using errcode = 'P0002', hint = 'INCIDENT_FILING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to record a filing' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if v_row."submitted_at" is not null then
    raise exception 'this filing was submitted already' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if length(submit_incident_filing.reference) > 200 or length(submit_incident_filing.notes) > 5000 then
    raise exception 'the reference holds at most 200 characters and the notes 5000' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  update "app_private"."incident_regulatory_filings" x
  set "submitted_at" = coalesce(submit_incident_filing.submitted_at, now()), "submitted_by" = auth.uid(),
    "reference" = nullif(trim(submit_incident_filing.reference), ''), "notes" = nullif(trim(submit_incident_filing.notes), '')
  where x."id" = v_row."id"
  returning * into v_row;
  perform "app_private"."plan_incident_filings"(v_row."incident_id");
  select * into v_row from "app_private"."incident_regulatory_filings" x where x."id" = v_row."id";
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'incidentId', v_row."incident_id", 'regime', v_row."regime", 'stage', v_row."stage", 'dueAt', v_row."due_at", 'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by", 'reference', v_row."reference", 'notes', v_row."notes", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."submit_incident_filing"(uuid, text, text, text, text, timestamptz) from public, anon;
grant execute on function "app_private"."submit_incident_filing"(uuid, text, text, text, text, timestamptz) to authenticated, service_role;

-- Creates or changes the organization's status page. A slug another
-- organization uses fails with STATUS_PAGE_SLUG_TAKEN.
create or replace function "app_private"."upsert_status_page"(tenant uuid, slug text, title text, description text default null, published boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."incident_status_pages"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_status_page.tenant, 'incidents.manage'), false)) then
    raise exception 'not allowed to manage the status page' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if upsert_status_page.slug is null or upsert_status_page.slug !~ '^[a-z0-9][a-z0-9-]{1,62}$' then
    raise exception 'the slug takes 2 to 63 lowercase letters, digits and dashes' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if exists (
    select 1 from "app_private"."incident_status_pages" x where x."slug" = upsert_status_page.slug and x."tenant_id" <> upsert_status_page.tenant
  ) then
    raise exception 'another organization uses this slug' using errcode = '23505', hint = 'STATUS_PAGE_SLUG_TAKEN';
  end if;
  insert into "app_private"."incident_status_pages" ("tenant_id", "slug", "title", "description", "published")
  values (upsert_status_page.tenant, upsert_status_page.slug, trim(upsert_status_page.title), upsert_status_page.description, coalesce(upsert_status_page.published, false))
  on conflict ("tenant_id") do update
    set "slug" = excluded."slug", "title" = excluded."title", "description" = excluded."description",
      "published" = excluded."published", "updated_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'slug', v_row."slug", 'title', v_row."title", 'description', v_row."description", 'published', v_row."published", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."upsert_status_page"(uuid, text, text, text, boolean) from public, anon;
grant execute on function "app_private"."upsert_status_page"(uuid, text, text, text, boolean) to authenticated, service_role;

create or replace function "app_private"."get_status_page"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'slug', x."slug", 'title', x."title", 'description', x."description", 'published', x."published", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "app_private"."incident_status_pages" x where x."tenant_id" = get_status_page.tenant
$$;
revoke execute on function "app_private"."get_status_page"(uuid) from public, anon;
grant execute on function "app_private"."get_status_page"(uuid) to authenticated, service_role;

-- The public status page behind a slug, for anyone: null unless the page is
-- published. It returns the page title and description, the public
-- components with their status and daily uptime over days (1 to 90, default
-- 90), and the public incidents (open ones, and those resolved in the
-- window) with their public updates and published postmortem summary.
create or replace function "app_private"."public_status_page"(slug text, days integer default 90)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_page "app_private"."incident_status_pages"%rowtype;
  v_days integer := least(greatest(coalesce(public_status_page.days, 90), 1), 90);
  v_from timestamptz;
begin
  select * into v_page from "app_private"."incident_status_pages" x where x."slug" = public_status_page.slug and x."published";
  if not found then
    return null;
  end if;
  v_from := (current_date - (v_days - 1))::timestamp at time zone 'UTC';
  return jsonb_build_object(
    'slug', v_page."slug",
    'title', v_page."title",
    'description', v_page."description",
    'days', v_days,
    'status', (
      select coalesce((array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], sc."status"))], 'operational')
      from "app_private"."incident_status_components" sc
      where sc."tenant_id" = v_page."tenant_id" and sc."public"
    ),
    'components', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', pc."id",
        'name', pc."name",
        'description', pc."description",
        'group', pc."group_name",
        'status', pc."status",
        'uptimePercent', (
          select round(100 * (1 - coalesce(sum(extract(epoch from (
            least(coalesce(uh."ended_at", now()), now()) - greatest(uh."started_at", v_from)
          ))), 0) / greatest(extract(epoch from (now() - v_from)), 1))::numeric, 3)
          from "app_private"."incident_status_component_history" uh
          where uh."component_id" = pc."id"
            and uh."status" in ('partial_outage', 'major_outage')
            and coalesce(uh."ended_at", now()) > v_from
        ),
        'uptime', (
          select jsonb_agg(jsonb_build_object('date', dd.d, 'status', coalesce(w.worst, 'operational'), 'downMinutes', coalesce(w.down, 0)) order by dd.d)
          from (select (current_date - n)::date as d from generate_series(0, v_days - 1) n) dd
          cross join lateral (
            select (array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], dh."status"))] as worst,
              (coalesce(sum(extract(epoch from (
                least(coalesce(dh."ended_at", now()), (dd.d + 1)::timestamp at time zone 'UTC')
                - greatest(dh."started_at", dd.d::timestamp at time zone 'UTC')
              ))) filter (where dh."status" in ('partial_outage', 'major_outage')), 0) / 60)::integer as down
            from "app_private"."incident_status_component_history" dh
            where dh."component_id" = pc."id"
              and dh."started_at" < (dd.d + 1)::timestamp at time zone 'UTC'
              and coalesce(dh."ended_at", now()) > dd.d::timestamp at time zone 'UTC'
          ) w
        )
      ) order by pc."position", pc."name"), '[]'::jsonb)
      from "app_private"."incident_status_components" pc
      where pc."tenant_id" = v_page."tenant_id" and pc."public"
    ),
    'incidents', (
      select coalesce(jsonb_agg(jsonb_build_object(
      'id', pi0."id",
      'title', pi0."title",
      'severity', pi0."severity",
      'status', pi0."status",
      'startedAt', pi0."started_at",
      'resolvedAt', pi0."resolved_at",
      'components', (
        select coalesce(jsonb_agg(jsonb_build_object('id', pc."id", 'name', pc."name", 'impact', pi."impact") order by pc."position", pc."name"), '[]'::jsonb)
        from "app_private"."incident_impacts" pi join "app_private"."incident_status_components" pc on pc."id" = pi."component_id"
        where pi."incident_id" = pi0."id" and pc."public"
      ),
      'updates', (
        select coalesce(jsonb_agg(jsonb_build_object('status', pu."status", 'body', pu."body", 'createdAt', pu."created_at") order by pu."created_at" desc), '[]'::jsonb)
        from "app_private"."incident_updates" pu
        where pu."incident_id" = pi0."id" and pu."public"
      ),
      'postmortem', (
        select jsonb_build_object('summary', pp."summary", 'publishedAt', pp."published_at")
        from "app_private"."incident_postmortems" pp
        where pp."incident_id" = pi0."id" and pp."status" = 'published'
      )
    ) order by pi0."started_at" desc), '[]'::jsonb)
      from "app_private"."incidents" pi0
      where pi0."tenant_id" = v_page."tenant_id" and pi0."public"
        and (pi0."resolved_at" is null or pi0."resolved_at" >= v_from)
    )
  );
end;
$$;
revoke all on function "app_private"."public_status_page"(text, integer) from public, anon, authenticated;
grant execute on function "app_private"."public_status_page"(text, integer) to anon, authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."incident_status_components" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."incident_status_components" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."incident_status_components" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."incident_status_components" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."incident_status_component_history" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."incident_status_component_history" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."incident_status_component_history" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."incident_status_component_history" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."incidents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."incidents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."incidents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."incidents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."incident_updates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."incident_updates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."incident_updates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."incident_updates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."incident_impacts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."incident_impacts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."incident_impacts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."incident_impacts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."incident_postmortems" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."incident_postmortems" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."incident_postmortems" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."incident_postmortems" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."incident_regulatory_profiles" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."incident_regulatory_profiles" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."incident_regulatory_profiles" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."incident_regulatory_profiles" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."incident_regulatory_filings" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."incident_regulatory_filings" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."incident_regulatory_filings" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."incident_regulatory_filings" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."incident_status_pages" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."incident_status_pages" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."incident_status_pages" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."incident_status_pages" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "incident_regulatory_filings_tenant_id_idx" on "app_private"."incident_regulatory_filings" ("tenant_id");

create trigger bsb_updated_at before update on "app_private"."incident_status_components"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."incidents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."incident_postmortems"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."incident_regulatory_profiles"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."incident_status_pages"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_127_incidents.sql
-- better-supabase module: incidents
-- @bsb-block-data incidents
-- @bsb-hash sha256:f6fcc5899b31cc05cb008985cc56ce9548a5a99291841b96bc19c924850bc989
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('incidents', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_127_incidents.sql
-- better-supabase module: incidents
-- @bsb-block incidents@4 managed
-- @bsb-hash sha256:9038d0d6e1abf82e0ee99595cc5135b95165a87a4bf1160aa1797e9f8e6459ae
-- Incidents with a severity, a status timeline of updates, the components they affect and a postmortem, plus a public status page: component status, public incident updates and uptime history, readable anonymously through one function that returns only the fields marked public.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Incidents: severity, a status timeline, affected components, postmortems,
-- and a public status page read through one narrow function.

-- The services a status page reports on. status follows the worst impact of
-- the open incidents on the component; nothing else writes it.
create table "better_supabase"."incident_status_components" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_incident_status_components_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_incident_status_components_description_check check ("description" is null or length("description") <= 2000),
  "group_name" text constraint bsb_incident_status_components_group_name_check check ("group_name" is null or length("group_name") <= 100),
  -- Whether the component shows on the public status page.
  "public" boolean not null default true,
  "status" text not null default 'operational' constraint bsb_incident_status_components_status_check check ("status" in ('operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage')),
  "position" integer not null default 0,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create index "incident_status_components_tenant_idx" on "better_supabase"."incident_status_components" ("tenant_id", "position");
alter table "better_supabase"."incident_status_components" enable row level security;
revoke all on "better_supabase"."incident_status_components" from public, anon, authenticated;
grant select on "better_supabase"."incident_status_components" to authenticated;
grant all on "better_supabase"."incident_status_components" to service_role;
create policy bsb_incident_status_components_read on "better_supabase"."incident_status_components"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One row per status a component held, for the uptime history.
create table "better_supabase"."incident_status_component_history" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "component_id" uuid not null,
  "status" text not null constraint bsb_incident_status_component_history_status_check check ("status" in ('operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage')),
  "started_at" timestamptz not null default now(),
  "ended_at" timestamptz,
  constraint bsb_incident_status_component_history_check check ("ended_at" is null or "ended_at" >= "started_at"),
  foreign key ("tenant_id", "component_id") references "better_supabase"."incident_status_components" ("tenant_id", "id") on delete cascade
);
create index "incident_status_component_history_component_idx" on "better_supabase"."incident_status_component_history" ("tenant_id", "component_id", "started_at");
create unique index "incident_status_component_history_open_idx" on "better_supabase"."incident_status_component_history" ("component_id") where "ended_at" is null;
alter table "better_supabase"."incident_status_component_history" enable row level security;
revoke all on "better_supabase"."incident_status_component_history" from public, anon, authenticated;
grant select on "better_supabase"."incident_status_component_history" to authenticated;
grant all on "better_supabase"."incident_status_component_history" to service_role;
create policy bsb_incident_status_component_history_read on "better_supabase"."incident_status_component_history"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

create table "better_supabase"."incidents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "title" text not null constraint bsb_incidents_title_check check (length("title") >= 1 and length("title") <= 200),
  -- Internal detail; the public status page never shows it.
  "description" text constraint bsb_incidents_description_check check ("description" is null or length("description") <= 10000),
  "severity" text not null default 'sev3' constraint bsb_incidents_severity_check check ("severity" in ('sev1', 'sev2', 'sev3', 'sev4')),
  "status" text not null default 'investigating' constraint bsb_incidents_status_check check ("status" in ('investigating', 'identified', 'monitoring', 'resolved')),
  -- Whether the incident, its public updates and its published postmortem
  -- summary show on the public status page.
  "public" boolean not null default false,
  "commander_id" uuid,
  "started_at" timestamptz not null default now(),
  "resolved_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_incidents_check check (("status" = 'resolved') = ("resolved_at" is not null)),
  unique ("tenant_id", "id")
);
create index "incidents_tenant_idx" on "better_supabase"."incidents" ("tenant_id", "started_at" desc, "id" desc);
create index "incidents_open_idx" on "better_supabase"."incidents" ("tenant_id") where "status" <> 'resolved';
create index "incidents_commander_idx" on "better_supabase"."incidents" ("tenant_id", "commander_id") where "commander_id" is not null;
alter table "better_supabase"."incidents" enable row level security;
revoke all on "better_supabase"."incidents" from public, anon, authenticated;
grant select on "better_supabase"."incidents" to authenticated;
grant all on "better_supabase"."incidents" to service_role;
create policy bsb_incidents_read on "better_supabase"."incidents"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- The status timeline: each update sets the incident's status.
create table "better_supabase"."incident_updates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "incident_id" uuid not null,
  "status" text not null constraint bsb_incident_updates_status_check check ("status" in ('investigating', 'identified', 'monitoring', 'resolved')),
  "body" text not null constraint bsb_incident_updates_body_check check (length("body") >= 1 and length("body") <= 10000),
  "public" boolean not null default false,
  "author_id" uuid,
  -- clock_timestamp keeps the timeline in order when one transaction posts
  -- several updates.
  "created_at" timestamptz not null default clock_timestamp(),
  foreign key ("tenant_id", "incident_id") references "better_supabase"."incidents" ("tenant_id", "id") on delete cascade
);
create index "incident_updates_parent_idx" on "better_supabase"."incident_updates" ("tenant_id", "incident_id", "created_at");
create index "incident_updates_parent_lookup_idx" on "better_supabase"."incident_updates" ("incident_id", "created_at");
alter table "better_supabase"."incident_updates" enable row level security;
revoke all on "better_supabase"."incident_updates" from public, anon, authenticated;
grant select on "better_supabase"."incident_updates" to authenticated;
grant all on "better_supabase"."incident_updates" to service_role;
create policy bsb_incident_updates_read on "better_supabase"."incident_updates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

create table "better_supabase"."incident_impacts" (
  "tenant_id" uuid not null,
  "incident_id" uuid not null,
  "component_id" uuid not null,
  "impact" text not null constraint bsb_incident_impacts_impact_check check ("impact" in ('maintenance', 'degraded', 'partial_outage', 'major_outage')),
  primary key ("incident_id", "component_id"),
  foreign key ("tenant_id", "incident_id") references "better_supabase"."incidents" ("tenant_id", "id") on delete cascade,
  foreign key ("tenant_id", "component_id") references "better_supabase"."incident_status_components" ("tenant_id", "id") on delete cascade
);
create index "incident_impacts_parent_idx" on "better_supabase"."incident_impacts" ("tenant_id", "incident_id");
create index "incident_impacts_component_idx" on "better_supabase"."incident_impacts" ("tenant_id", "component_id");
alter table "better_supabase"."incident_impacts" enable row level security;
revoke all on "better_supabase"."incident_impacts" from public, anon, authenticated;
grant select on "better_supabase"."incident_impacts" to authenticated;
grant all on "better_supabase"."incident_impacts" to service_role;
create policy bsb_incident_impacts_read on "better_supabase"."incident_impacts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

create table "better_supabase"."incident_postmortems" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "incident_id" uuid not null unique,
  -- The only postmortem field a public incident's status page shows.
  "summary" text constraint bsb_incident_postmortems_summary_check check ("summary" is null or length("summary") <= 4000),
  "impact" text constraint bsb_incident_postmortems_impact_check check ("impact" is null or length("impact") <= 10000),
  "root_cause" text constraint bsb_incident_postmortems_root_cause_check check ("root_cause" is null or length("root_cause") <= 10000),
  "resolution" text constraint bsb_incident_postmortems_resolution_check check ("resolution" is null or length("resolution") <= 10000),
  "status" text not null default 'draft' constraint bsb_incident_postmortems_status_check check ("status" in ('draft', 'published')),
  "published_at" timestamptz,
  "author_id" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("tenant_id", "incident_id") references "better_supabase"."incidents" ("tenant_id", "id") on delete cascade
);
create index "incident_postmortems_tenant_idx" on "better_supabase"."incident_postmortems" ("tenant_id", "incident_id");
alter table "better_supabase"."incident_postmortems" enable row level security;
revoke all on "better_supabase"."incident_postmortems" from public, anon, authenticated;
grant select on "better_supabase"."incident_postmortems" to authenticated;
grant all on "better_supabase"."incident_postmortems" to service_role;
create policy bsb_incident_postmortems_read on "better_supabase"."incident_postmortems"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One status page per organization. Anonymous visitors read it only through
-- public_status_page(slug), never through these tables.
create table "better_supabase"."incident_status_pages" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null unique,
  "slug" text not null unique constraint bsb_incident_status_pages_slug_check check ("slug" ~ '^[a-z0-9][a-z0-9-]{1,62}$'),
  "title" text not null constraint bsb_incident_status_pages_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_incident_status_pages_description_check check ("description" is null or length("description") <= 2000),
  "published" boolean not null default false,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."incident_status_pages" enable row level security;
revoke all on "better_supabase"."incident_status_pages" from public, anon, authenticated;
grant select on "better_supabase"."incident_status_pages" to authenticated;
grant all on "better_supabase"."incident_status_pages" to service_role;
create policy bsb_incident_status_pages_read on "better_supabase"."incident_status_pages"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- The regulatory reporting profile of an incident: which regimes apply, when
-- the organization became aware, and the facts that move a deadline.
create table "better_supabase"."incident_regulatory_profiles" (
  "incident_id" uuid primary key references "better_supabase"."incidents" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "regimes" text[] not null default '{}' constraint bsb_incident_regulatory_profiles_regimes_check check ("regimes" <@ array['nis2', 'dora', 'cra']),
  "aware_at" timestamptz not null,
  "classification" text constraint bsb_incident_regulatory_profiles_classification_check check ("classification" is null or "classification" in ('major', 'non_major')),
  "classified_at" timestamptz,
  "significant" boolean not null default false,
  "actively_exploited" boolean not null default false,
  "measure_available_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create index "incident_regulatory_profiles_tenant_idx" on "better_supabase"."incident_regulatory_profiles" ("tenant_id");
alter table "better_supabase"."incident_regulatory_profiles" enable row level security;
revoke all on "better_supabase"."incident_regulatory_profiles" from public, anon, authenticated;
grant select on "better_supabase"."incident_regulatory_profiles" to authenticated;
grant all on "better_supabase"."incident_regulatory_profiles" to service_role;
create policy bsb_incident_regulatory_profiles_read on "better_supabase"."incident_regulatory_profiles"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One row per deadline. A submission fills submitted_at and the reference the
-- authority gave; reminder_id is the reminder that warns the commander.
create table "better_supabase"."incident_regulatory_filings" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "incident_id" uuid not null references "better_supabase"."incidents" ("id") on delete cascade,
  "regime" text not null constraint bsb_incident_regulatory_filings_regime_check check ("regime" in ('nis2', 'dora', 'cra')),
  "stage" text not null constraint bsb_incident_regulatory_filings_stage_check check ("stage" in ('early_warning', 'notification', 'initial', 'intermediate', 'final')),
  "due_at" timestamptz,
  "reminder_id" uuid,
  "submitted_at" timestamptz,
  "submitted_by" uuid,
  "reference" text constraint bsb_incident_regulatory_filings_reference_check check ("reference" is null or length("reference") <= 200),
  "notes" text constraint bsb_incident_regulatory_filings_notes_check check ("notes" is null or length("notes") <= 5000),
  "created_at" timestamptz not null default now(),
  unique ("incident_id", "regime", "stage")
);
create index "incident_regulatory_filings_tenant_idx" on "better_supabase"."incident_regulatory_filings" ("tenant_id", "due_at") where "submitted_at" is null;
alter table "better_supabase"."incident_regulatory_filings" enable row level security;
revoke all on "better_supabase"."incident_regulatory_filings" from public, anon, authenticated;
grant select on "better_supabase"."incident_regulatory_filings" to authenticated;
grant all on "better_supabase"."incident_regulatory_filings" to service_role;
create policy bsb_incident_regulatory_filings_read on "better_supabase"."incident_regulatory_filings"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- Sets each component's status to the worst impact of the open incidents on
-- it, and keeps the uptime history in step.
create or replace function "better_supabase"."incident_refresh_components"(component_ids uuid[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_component "better_supabase"."incident_status_components"%rowtype;
  v_status text;
begin
  for v_component in
    select * from "better_supabase"."incident_status_components" x where x."id" = any(incident_refresh_components.component_ids) for update
  loop
    select coalesce(
      (array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], im."impact"))],
      'operational'
    ) into v_status
    from "better_supabase"."incident_impacts" im
    join "better_supabase"."incidents" ii on ii."id" = im."incident_id"
    where im."component_id" = v_component."id" and ii."status" <> 'resolved';
    continue when v_status = v_component."status";
    update "better_supabase"."incident_status_components" x set "status" = v_status, "updated_at" = now()
      where x."id" = v_component."id";
    update "better_supabase"."incident_status_component_history" x set "ended_at" = now()
      where x."component_id" = v_component."id" and x."ended_at" is null;
    insert into "better_supabase"."incident_status_component_history" ("tenant_id", "component_id", "status")
    values (v_component."tenant_id", v_component."id", v_status);
    null;
  end loop;
end;
$$;
revoke execute on function "better_supabase"."incident_refresh_components"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."incident_refresh_components"(uuid[]) to service_role;

-- Replaces an incident's impacts with [{ componentId, impact }] and refreshes
-- the components it touched before and after.
create or replace function "better_supabase"."incident_apply_impacts"(incident_id uuid, impacts jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_before uuid[];
  v_item jsonb;
  v_component uuid;
begin
  select * into v_row from "better_supabase"."incidents" x where x."id" = incident_apply_impacts.incident_id;
  if jsonb_typeof(coalesce(incident_apply_impacts.impacts, '[]'::jsonb)) <> 'array' then
    raise exception 'impacts must be an array' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(array_agg(x."component_id"), '{}') into v_before
    from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id";
  delete from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id";
  for v_item in select value from jsonb_array_elements(coalesce(incident_apply_impacts.impacts, '[]'::jsonb))
  loop
    v_component := nullif(v_item ->> 'componentId', '')::uuid;
    if not exists (
      select 1 from "better_supabase"."incident_status_components" x where x."id" = v_component and x."tenant_id" = v_row."tenant_id"
    ) then
      raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
    end if;
    if coalesce(v_item ->> 'impact', '') not in ('maintenance', 'degraded', 'partial_outage', 'major_outage') then
      raise exception 'impact must be degraded, partial_outage, major_outage or maintenance' using errcode = '22023', hint = 'INCIDENTS_INVALID';
    end if;
    insert into "better_supabase"."incident_impacts" ("tenant_id", "incident_id", "component_id", "impact")
    values (v_row."tenant_id", v_row."id", v_component, v_item ->> 'impact')
    on conflict ("incident_id", "component_id") do update set "impact" = excluded."impact";
  end loop;
  perform "better_supabase"."incident_refresh_components"(
    v_before || array(select x."component_id" from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id")
  );
end;
$$;
revoke execute on function "better_supabase"."incident_apply_impacts"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."incident_apply_impacts"(uuid, jsonb) to service_role;

-- Creates a component by name, or changes one (component_id).
create or replace function "better_supabase"."upsert_status_component"(tenant uuid, name text, description text default null, group_name text default null, is_public boolean default true, sort_position integer default 0, component_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incident_status_components"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_status_component.tenant, 'incidents.manage'), false)) then
    raise exception 'not allowed to manage status components' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if nullif(trim(upsert_status_component.name), '') is null then
    raise exception 'a component needs a name' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if upsert_status_component.component_id is null then
    insert into "better_supabase"."incident_status_components" ("tenant_id", "name", "description", "group_name", "public", "position")
    values (upsert_status_component.tenant, trim(upsert_status_component.name), upsert_status_component.description,
      nullif(trim(upsert_status_component.group_name), ''), coalesce(upsert_status_component.is_public, true), coalesce(upsert_status_component.sort_position, 0))
    returning * into v_row;
    insert into "better_supabase"."incident_status_component_history" ("tenant_id", "component_id", "status")
    values (v_row."tenant_id", v_row."id", v_row."status");
  else
    update "better_supabase"."incident_status_components" x set "name" = trim(upsert_status_component.name), "description" = upsert_status_component.description,
      "group_name" = nullif(trim(upsert_status_component.group_name), ''), "public" = coalesce(upsert_status_component.is_public, true),
      "position" = coalesce(upsert_status_component.sort_position, 0), "updated_at" = now()
      where x."id" = upsert_status_component.component_id and x."tenant_id" = upsert_status_component.tenant
      returning * into v_row;
    if not found then
      raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'group', v_row."group_name", 'public', v_row."public", 'status', v_row."status", 'position', v_row."position", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_status_component"(uuid, text, text, text, boolean, integer, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_status_component"(uuid, text, text, text, boolean, integer, uuid) to authenticated, service_role;

create or replace function "better_supabase"."delete_status_component"(component_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incident_status_components"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incident_status_components" x where x."id" = delete_status_component.component_id;
  if not found then
    raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.manage'), false)) then
    raise exception 'not allowed to manage status components' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  delete from "better_supabase"."incident_status_components" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'deleted', true);
end;
$$;
revoke execute on function "better_supabase"."delete_status_component"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_status_component"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_status_components"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'group', x."group_name", 'public', x."public", 'status', x."status", 'position', x."position", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."position", x."name"), '[]'::jsonb)
  from "better_supabase"."incident_status_components" x
  where x."tenant_id" = list_status_components.tenant
$$;
revoke execute on function "better_supabase"."list_status_components"(uuid) from public, anon;
grant execute on function "better_supabase"."list_status_components"(uuid) to authenticated, service_role;

-- Opens an incident. attrs: title (required), description, severity (sev1
-- to sev4, default sev3), public, commanderId, message (the first timeline
-- update) and impacts ([{ componentId, impact }]).

create or replace function "better_supabase"."open_incident"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_claims text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_incident.tenant, 'incidents.write'), false)) then
    raise exception 'not allowed to open incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(open_incident.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if nullif(trim(open_incident.attrs ->> 'title'), '') is null then
    raise exception 'an incident needs a title' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if coalesce(open_incident.attrs ->> 'severity', 'sev3') not in ('sev1', 'sev2', 'sev3', 'sev4') then
    raise exception 'severity must be sev1, sev2, sev3 or sev4' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if open_incident.attrs ? 'commanderId' and open_incident.attrs ->> 'commanderId' is not null
    and not exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = open_incident.tenant and mm."user_id" = (open_incident.attrs ->> 'commanderId')::uuid) then
    raise exception 'the commander must be a member of the organization' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "better_supabase"."incidents" ("tenant_id", "title", "description", "severity", "public", "commander_id", "created_by")
  values (open_incident.tenant, trim(open_incident.attrs ->> 'title'), open_incident.attrs ->> 'description',
    coalesce(open_incident.attrs ->> 'severity', 'sev3'), coalesce((open_incident.attrs ->> 'public')::boolean, false),
    (open_incident.attrs ->> 'commanderId')::uuid, auth.uid())
  returning * into v_row;
  if nullif(trim(open_incident.attrs ->> 'message'), '') is not null then
    insert into "better_supabase"."incident_updates" ("tenant_id", "incident_id", "status", "body", "public", "author_id")
    values (v_row."tenant_id", v_row."id", v_row."status", trim(open_incident.attrs ->> 'message'), v_row."public", auth.uid());
  end if;
  perform "better_supabase"."incident_apply_impacts"(v_row."id", open_incident.attrs -> 'impacts');
  null;
  if v_row."commander_id" is not null and v_row."commander_id" is distinct from auth.uid() then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."open_incident"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."open_incident"(uuid, jsonb) to authenticated, service_role;

-- Changes an incident. attrs: title, description, severity, public and
-- commanderId; a key left out keeps its value. The status moves only
-- through post_incident_update.

create or replace function "better_supabase"."update_incident"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = update_incident.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(update_incident.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ? 'title' and nullif(trim(update_incident.attrs ->> 'title'), '') is null then
    raise exception 'an incident needs a title' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ? 'severity' and coalesce(update_incident.attrs ->> 'severity', '') not in ('sev1', 'sev2', 'sev3', 'sev4') then
    raise exception 'severity must be sev1, sev2, sev3 or sev4' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ->> 'commanderId' is not null
    and not exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = v_row."tenant_id" and mm."user_id" = (update_incident.attrs ->> 'commanderId')::uuid) then
    raise exception 'the commander must be a member of the organization' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  update "better_supabase"."incidents" x set
    "title" = case when update_incident.attrs ? 'title' then trim(update_incident.attrs ->> 'title') else x."title" end,
    "description" = case when update_incident.attrs ? 'description' then update_incident.attrs ->> 'description' else x."description" end,
    "severity" = case when update_incident.attrs ? 'severity' then update_incident.attrs ->> 'severity' else x."severity" end,
    "public" = case when update_incident.attrs ? 'public' then coalesce((update_incident.attrs ->> 'public')::boolean, false) else x."public" end,
    "commander_id" = case when update_incident.attrs ? 'commanderId' then (update_incident.attrs ->> 'commanderId')::uuid else x."commander_id" end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."update_incident"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_incident"(uuid, jsonb) to authenticated, service_role;

-- Adds a timeline update and moves the incident to its status (null keeps
-- the current one). is_public defaults to the incident's own flag; a public
-- update on a private incident still stays off the status page.
create or replace function "better_supabase"."post_incident_update"(incident_id uuid, status text, body text, is_public boolean default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_from text;
  v_update "better_supabase"."incident_updates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = post_incident_update.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to update incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if post_incident_update.status is not null and post_incident_update.status not in ('investigating', 'identified', 'monitoring', 'resolved') then
    raise exception 'status must be investigating, identified, monitoring or resolved' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if nullif(trim(post_incident_update.body), '') is null then
    raise exception 'an update needs a body' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_from := v_row."status";
  update "better_supabase"."incidents" x set
    "status" = coalesce(post_incident_update.status, x."status"),
    "resolved_at" = case
      when coalesce(post_incident_update.status, x."status") <> 'resolved' then null
      else coalesce(x."resolved_at", now())
    end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  insert into "better_supabase"."incident_updates" ("tenant_id", "incident_id", "status", "body", "public", "author_id")
  values (v_row."tenant_id", v_row."id", v_row."status", trim(post_incident_update.body),
    coalesce(post_incident_update.is_public, v_row."public"), auth.uid())
  returning * into v_update;
  if v_from is distinct from v_row."status" then
    perform "better_supabase"."incident_refresh_components"(
      array(select x."component_id" from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id")
    );
  end if;
  null;
  if v_row."status" = 'resolved' and v_from <> 'resolved' then
    null;
  end if;
  return jsonb_build_object('id', v_update."id", 'incidentId', v_update."incident_id", 'status', v_update."status", 'body', v_update."body", 'public', v_update."public", 'authorId', v_update."author_id", 'createdAt', v_update."created_at");
end;
$$;
revoke execute on function "better_supabase"."post_incident_update"(uuid, text, text, boolean) from public, anon;
grant execute on function "better_supabase"."post_incident_update"(uuid, text, text, boolean) to authenticated, service_role;

create or replace function "better_supabase"."set_incident_impacts"(incident_id uuid, impacts jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
begin
  select * into v_row from "better_supabase"."incidents" x where x."id" = set_incident_impacts.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  perform "better_supabase"."incident_apply_impacts"(v_row."id", set_incident_impacts.impacts);
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."set_incident_impacts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_incident_impacts"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_incident"(incident_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) || jsonb_build_object(
    'updates', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'incidentId', y."incident_id", 'status', y."status", 'body', y."body", 'public', y."public", 'authorId', y."author_id", 'createdAt', y."created_at") order by y."created_at", y."id"), '[]'::jsonb) from "better_supabase"."incident_updates" y where y."incident_id" = x."id"),
    'postmortem', (select jsonb_build_object('id', z."id", 'incidentId', z."incident_id", 'summary', z."summary", 'impact', z."impact", 'rootCause', z."root_cause", 'resolution', z."resolution", 'actions', '[]'::jsonb, 'status', z."status", 'publishedAt', z."published_at", 'authorId', z."author_id", 'createdAt', z."created_at", 'updatedAt', z."updated_at") from "better_supabase"."incident_postmortems" z where z."incident_id" = x."id")
  )
  from "better_supabase"."incidents" x
  where x."id" = get_incident.incident_id
$$;
revoke execute on function "better_supabase"."get_incident"(uuid) from public, anon;
grant execute on function "better_supabase"."get_incident"(uuid) to authenticated, service_role;

-- The incidents, newest first. status: open, resolved or null for both;
-- before and before_id: the startedAt and id of the last row of the previous
-- page.

create or replace function "better_supabase"."list_incidents"(tenant uuid, status text default null, severity text default null, component_id uuid default null, before timestamptz default null, before_id uuid default null, page_size integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(row_json order by started desc, id desc), '[]'::jsonb)
  from (
    select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as row_json, x."started_at" as started, x."id" as id
    from "better_supabase"."incidents" x
    where x."tenant_id" = list_incidents.tenant
      and (list_incidents.status is null
        or (list_incidents.status = 'open' and x."status" <> 'resolved')
        or (list_incidents.status = 'resolved' and x."status" = 'resolved'))
      and (list_incidents.severity is null or x."severity" = list_incidents.severity)
      and (list_incidents.component_id is null or exists (
        select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and y."component_id" = list_incidents.component_id
      ))
      and (list_incidents.before is null or (x."started_at", x."id") < (list_incidents.before, coalesce(list_incidents.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."started_at" desc, x."id" desc
    limit least(greatest(coalesce(list_incidents.page_size, 50), 1), 200)
  ) page
$$;
revoke execute on function "better_supabase"."list_incidents"(uuid, text, text, uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_incidents"(uuid, text, text, uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- The incidents as a keyset page (ADR 0749, 0949), newest first. filters is {
-- status, severity, componentId (each a value or a list of them), search
-- (title), sort, direction, facet, count, limit, after, paged, total,
-- totalCap }. Runs with the caller's rights, as list_incidents does.
create or replace function "better_supabase"."page_incidents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_incidents.filters, '{}'::jsonb);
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
  if jsonb_typeof(v_filters) <> 'object' then
    raise exception 'filters must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'componentId') = 'array' then v_filters -> 'componentId'
          when jsonb_typeof(v_filters -> 'componentId') in ('string', 'number') then jsonb_build_array(v_filters -> 'componentId')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'componentId must be a uuid' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'severity') then
      raise exception 'facet is one of status, severity' using errcode = '22023', hint = 'INCIDENTS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'severity' then (x."severity")::text end) as v
      from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startedAt', 'severity') then
    raise exception 'sort is one of startedAt, severity' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'severity' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."severity")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."severity" >= (v_after ->> 0)::text
          and (
            (x."severity" > (v_after ->> 0)::text)
            or (x."severity" = (v_after ->> 0)::text and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."severity" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'severity' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."severity")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."severity", x."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."severity" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_incidents"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_incidents"(uuid, jsonb) to authenticated, service_role;

-- Writes the incident's postmortem. attrs: summary, impact, rootCause,
-- resolution; a key left out keeps its value. Action items are tasks:
-- create_incident_postmortem_action writes them.
create or replace function "better_supabase"."upsert_incident_postmortem"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_post "better_supabase"."incident_postmortems"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = upsert_incident_postmortem.incident_id;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to write postmortems' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_incident_postmortem.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if upsert_incident_postmortem.attrs ? 'actionItems' then
    raise exception 'actionItems was removed: create_incident_postmortem_action writes action items as tasks' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "better_supabase"."incident_postmortems" ("tenant_id", "incident_id", "author_id")
  values (v_row."tenant_id", v_row."id", auth.uid())
  on conflict ("incident_id") do nothing;
  update "better_supabase"."incident_postmortems" x set
    "summary" = case when upsert_incident_postmortem.attrs ? 'summary' then upsert_incident_postmortem.attrs ->> 'summary' else x."summary" end,
    "impact" = case when upsert_incident_postmortem.attrs ? 'impact' then upsert_incident_postmortem.attrs ->> 'impact' else x."impact" end,
    "root_cause" = case when upsert_incident_postmortem.attrs ? 'rootCause' then upsert_incident_postmortem.attrs ->> 'rootCause' else x."root_cause" end,
    "resolution" = case when upsert_incident_postmortem.attrs ? 'resolution' then upsert_incident_postmortem.attrs ->> 'resolution' else x."resolution" end,
    "updated_at" = now()
    where x."incident_id" = v_row."id"
    returning * into v_post;
  return jsonb_build_object('id', v_post."id", 'incidentId', v_post."incident_id", 'summary', v_post."summary", 'impact', v_post."impact", 'rootCause', v_post."root_cause", 'resolution', v_post."resolution", 'actions', '[]'::jsonb, 'status', v_post."status", 'publishedAt', v_post."published_at", 'authorId', v_post."author_id", 'createdAt', v_post."created_at", 'updatedAt', v_post."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_incident_postmortem"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_incident_postmortem"(uuid, jsonb) to authenticated, service_role;

-- Publishes a resolved incident's postmortem. A public incident's status page
-- then shows its summary.
create or replace function "better_supabase"."publish_incident_postmortem"(incident_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_post "better_supabase"."incident_postmortems"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = publish_incident_postmortem.incident_id;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.manage'), false)) then
    raise exception 'not allowed to publish postmortems' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if v_row."status" <> 'resolved' then
    raise exception 'only a resolved incident''s postmortem can be published' using errcode = '55000', hint = 'INCIDENT_NOT_RESOLVED';
  end if;
  update "better_supabase"."incident_postmortems" x set "status" = 'published', "published_at" = coalesce(x."published_at", now()), "updated_at" = now()
    where x."incident_id" = v_row."id"
    returning * into v_post;
  if not found then
    raise exception 'the incident has no postmortem' using errcode = 'P0002', hint = 'INCIDENT_POSTMORTEM_NOT_FOUND';
  end if;
  null;
  return jsonb_build_object('id', v_post."id", 'incidentId', v_post."incident_id", 'summary', v_post."summary", 'impact', v_post."impact", 'rootCause', v_post."root_cause", 'resolution', v_post."resolution", 'actions', '[]'::jsonb, 'status', v_post."status", 'publishedAt', v_post."published_at", 'authorId', v_post."author_id", 'createdAt', v_post."created_at", 'updatedAt', v_post."updated_at");
end;
$$;
revoke execute on function "better_supabase"."publish_incident_postmortem"(uuid) from public, anon;
grant execute on function "better_supabase"."publish_incident_postmortem"(uuid) to authenticated, service_role;
-- Plans the filings of an incident from its profile. NIS2 (Art. 23) applies
-- to a significant incident: early warning (24 hours), notification (72 hours)
-- and final report (one month after the notification). DORA (Art. 19) applies
-- to a major incident: initial notification (4 hours from classifying it as
-- major, at most 24 hours from awareness), intermediate report (72 hours after
-- the initial one) and final report (one month after the intermediate one).
-- CRA (Art. 14): early warning (24 hours) and notification (72 hours), then
-- the final report 14 days after a corrective measure is available for an
-- actively exploited vulnerability, or one month after the notification for a
-- severe incident. An unsubmitted filing whose regime no longer applies is
-- removed; submitted filings keep their dates.
create or replace function "better_supabase"."plan_incident_filings"(incident_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_inc "better_supabase"."incidents";
  v_p "better_supabase"."incident_regulatory_profiles";
  v_filing "better_supabase"."incident_regulatory_filings";
  v_plan jsonb := '[]'::jsonb;
  v_keys text[];
  v_due timestamptz;
  v_initial_due timestamptz;
  v_initial_sub timestamptz;
  v_inter_due timestamptz;
  v_inter_sub timestamptz;
  v_notice_sub timestamptz;
  v_cra_notice_sub timestamptz;
  v_el jsonb;
  v_user uuid;
  v_at timestamptz;
  v_reminder uuid;
begin
  select * into v_inc from "better_supabase"."incidents" x where x."id" = plan_incident_filings.incident_id;
  select * into v_p from "better_supabase"."incident_regulatory_profiles" x where x."incident_id" = plan_incident_filings.incident_id;
  if v_p."incident_id" is null then
    return;
  end if;
  v_user := coalesce(v_inc."commander_id", v_inc."created_by", auth.uid());
  if 'nis2' = any(v_p."regimes") and v_p."significant" then
    select x."submitted_at" into v_notice_sub from "better_supabase"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'nis2' and x."stage" = 'notification';
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'early_warning', 'due', v_p."aware_at" + interval '24 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'notification', 'due', v_p."aware_at" + interval '72 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'final', 'due', coalesce(v_notice_sub, v_p."aware_at" + interval '72 hours') + interval '1 month'));
  end if;
  if 'dora' = any(v_p."regimes") and v_p."classification" = 'major' then
    v_initial_due := v_p."aware_at" + interval '24 hours';
    if v_p."classified_at" is not null then
      v_initial_due := least(v_initial_due, v_p."classified_at" + interval '4 hours');
    end if;
    select x."submitted_at" into v_initial_sub from "better_supabase"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'dora' and x."stage" = 'initial';
    v_inter_due := coalesce(v_initial_sub, v_initial_due) + interval '72 hours';
    select x."submitted_at" into v_inter_sub from "better_supabase"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'dora' and x."stage" = 'intermediate';
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'initial', 'due', v_initial_due))
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'intermediate', 'due', v_inter_due))
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'final', 'due', coalesce(v_inter_sub, v_inter_due) + interval '1 month'));
  end if;
  if 'cra' = any(v_p."regimes") then
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'early_warning', 'due', v_p."aware_at" + interval '24 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'notification', 'due', v_p."aware_at" + interval '72 hours'));
    if not v_p."actively_exploited" then
      -- A severe incident: one month after the notification (Art. 14(4)(c)).
      select x."submitted_at" into v_cra_notice_sub from "better_supabase"."incident_regulatory_filings" x
      where x."incident_id" = v_inc."id" and x."regime" = 'cra' and x."stage" = 'notification';
      v_plan := v_plan || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'final', 'due', coalesce(v_cra_notice_sub, v_p."aware_at" + interval '72 hours') + interval '1 month'));
    elsif v_p."measure_available_at" is not null then
      -- An actively exploited vulnerability: 14 days after a corrective or
      -- mitigating measure is available (Art. 14(2)(c)).
      v_plan := v_plan || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'final', 'due', v_p."measure_available_at" + interval '14 days'));
    end if;
  end if;
  select coalesce(array_agg(e ->> 'regime' || ':' || (e ->> 'stage')), '{}') into v_keys from jsonb_array_elements(v_plan) e;
  delete from "better_supabase"."incident_regulatory_filings" x
  where x."incident_id" = v_inc."id" and x."submitted_at" is null
    and not (x."regime" || ':' || x."stage" = any(v_keys));
  for v_el in select e from jsonb_array_elements(v_plan) e loop
    v_due := (v_el ->> 'due')::timestamptz;
    insert into "better_supabase"."incident_regulatory_filings" as fl ("tenant_id", "incident_id", "regime", "stage", "due_at")
    values (v_inc."tenant_id", v_inc."id", v_el ->> 'regime', v_el ->> 'stage', v_due)
    on conflict ("incident_id", "regime", "stage") do update set "due_at" = excluded."due_at"
    where fl."submitted_at" is null;
  end loop;
end;
$$;
revoke execute on function "better_supabase"."plan_incident_filings"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."plan_incident_filings"(uuid) to service_role;

-- Saves the regulatory reporting profile of an incident and plans its
-- filings. attrs: regimes (nis2, dora, cra), awareAt, classification (major or
-- non_major), classifiedAt, significant, activelyExploited and
-- measureAvailableAt; a key left out keeps its value. The first save needs
-- regimes and awareAt.
create or replace function "better_supabase"."upsert_incident_regulatory_profile"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_inc "better_supabase"."incidents";
  v_old "better_supabase"."incident_regulatory_profiles";
  v_row "better_supabase"."incident_regulatory_profiles";
  v_regimes text[];
  v_aware timestamptz;
  v_class text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_inc from "better_supabase"."incidents" x where x."id" = upsert_incident_regulatory_profile.incident_id;
  if v_inc."id" is null then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_inc."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_inc."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change the regulatory profile' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if upsert_incident_regulatory_profile.attrs is null or jsonb_typeof(upsert_incident_regulatory_profile.attrs) <> 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select * into v_old from "better_supabase"."incident_regulatory_profiles" x where x."incident_id" = v_inc."id";
  if upsert_incident_regulatory_profile.attrs ? 'regimes' then
    select coalesce(array_agg(distinct e), '{}') into v_regimes
    from jsonb_array_elements_text(upsert_incident_regulatory_profile.attrs -> 'regimes') e;
  else
    v_regimes := v_old."regimes";
  end if;
  if v_regimes is null or not (v_regimes <@ array['nis2', 'dora', 'cra']) then
    raise exception 'regimes must list nis2, dora or cra' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_aware := coalesce((upsert_incident_regulatory_profile.attrs ->> 'awareAt')::timestamptz, v_old."aware_at");
  if v_aware is null then
    raise exception 'awareAt is required: when the organization became aware of the incident' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_class := case when upsert_incident_regulatory_profile.attrs ? 'classification' then upsert_incident_regulatory_profile.attrs ->> 'classification' else v_old."classification" end;
  if v_class is not null and v_class not in ('major', 'non_major') then
    raise exception 'classification must be major or non_major' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "better_supabase"."incident_regulatory_profiles" ("incident_id", "tenant_id", "regimes", "aware_at", "classification", "classified_at", "significant", "actively_exploited", "measure_available_at")
  values (v_inc."id", v_inc."tenant_id", v_regimes, v_aware, v_class,
    case when upsert_incident_regulatory_profile.attrs ? 'classifiedAt' then (upsert_incident_regulatory_profile.attrs ->> 'classifiedAt')::timestamptz else v_old."classified_at" end,
    coalesce((upsert_incident_regulatory_profile.attrs ->> 'significant')::boolean, v_old."significant", false),
    coalesce((upsert_incident_regulatory_profile.attrs ->> 'activelyExploited')::boolean, v_old."actively_exploited", false),
    case when upsert_incident_regulatory_profile.attrs ? 'measureAvailableAt' then (upsert_incident_regulatory_profile.attrs ->> 'measureAvailableAt')::timestamptz else v_old."measure_available_at" end)
  on conflict ("incident_id") do update set
    "regimes" = excluded."regimes", "aware_at" = excluded."aware_at", "classification" = excluded."classification",
    "classified_at" = excluded."classified_at", "significant" = excluded."significant",
    "actively_exploited" = excluded."actively_exploited", "measure_available_at" = excluded."measure_available_at",
    "updated_at" = now()
  returning * into v_row;
  perform "better_supabase"."plan_incident_filings"(v_inc."id");
  null;
  return jsonb_build_object('incidentId', v_row."incident_id", 'organizationId', v_row."tenant_id", 'regimes', to_jsonb(v_row."regimes"), 'awareAt', v_row."aware_at", 'classification', v_row."classification", 'classifiedAt', v_row."classified_at", 'significant', v_row."significant", 'activelyExploited', v_row."actively_exploited", 'measureAvailableAt', v_row."measure_available_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('filings', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'incidentId', y."incident_id", 'regime', y."regime", 'stage', y."stage", 'dueAt', y."due_at", 'submittedAt', y."submitted_at", 'submittedBy', y."submitted_by", 'reference', y."reference", 'notes', y."notes", 'createdAt', y."created_at") order by y."due_at" nulls last, y."regime", y."stage") from "better_supabase"."incident_regulatory_filings" y where y."incident_id" = v_row."incident_id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."upsert_incident_regulatory_profile"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_incident_regulatory_profile"(uuid, jsonb) to authenticated, service_role;

-- The regulatory profile of an incident with its filings, or null.
create or replace function "better_supabase"."get_incident_regulatory_profile"(incident_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('incidentId', x."incident_id", 'organizationId', x."tenant_id", 'regimes', to_jsonb(x."regimes"), 'awareAt', x."aware_at", 'classification', x."classification", 'classifiedAt', x."classified_at", 'significant', x."significant", 'activelyExploited', x."actively_exploited", 'measureAvailableAt', x."measure_available_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('filings', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'incidentId', y."incident_id", 'regime', y."regime", 'stage', y."stage", 'dueAt', y."due_at", 'submittedAt', y."submitted_at", 'submittedBy', y."submitted_by", 'reference', y."reference", 'notes', y."notes", 'createdAt', y."created_at") order by y."due_at" nulls last, y."regime", y."stage") from "better_supabase"."incident_regulatory_filings" y where y."incident_id" = x."incident_id"), '[]'::jsonb))
  from "better_supabase"."incident_regulatory_profiles" x
  where x."incident_id" = get_incident_regulatory_profile.incident_id
$$;
revoke execute on function "better_supabase"."get_incident_regulatory_profile"(uuid) from public, anon;
grant execute on function "better_supabase"."get_incident_regulatory_profile"(uuid) to authenticated, service_role;

-- The filings of an organization, the earliest deadline first. Without
-- pending, only the ones not submitted yet.
create or replace function "better_supabase"."list_incident_filings"(tenant uuid, pending boolean default true)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_incident_filings.tenant, 'incidents.read'), false)) then
    raise exception 'not allowed to read incident filings' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'incidentId', x."incident_id", 'regime', x."regime", 'stage', x."stage", 'dueAt', x."due_at", 'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by", 'reference', x."reference", 'notes', x."notes", 'createdAt', x."created_at") order by x."due_at" nulls last, x."id")
    from "better_supabase"."incident_regulatory_filings" x
    where x."tenant_id" = list_incident_filings.tenant
      and (coalesce(list_incident_filings.pending, true) is false or x."submitted_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_incident_filings"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_incident_filings"(uuid, boolean) to authenticated, service_role;

-- Records that a filing was submitted to the authority: when, by whom and the
-- reference the authority gave. A later stage's deadline then counts from it,
-- and the reminder for the filing is removed.
-- @bsb-human-only
create or replace function "better_supabase"."submit_incident_filing"(incident_id uuid, regime text, stage text, reference text default null, notes text default null, submitted_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."incident_regulatory_filings";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incident_regulatory_filings" x
  where x."incident_id" = submit_incident_filing.incident_id and x."regime" = submit_incident_filing.regime and x."stage" = submit_incident_filing.stage
  for update;
  if v_row."id" is null then
    raise exception 'no such filing is planned for this incident' using errcode = 'P0002', hint = 'INCIDENT_FILING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'no such filing is planned for this incident' using errcode = 'P0002', hint = 'INCIDENT_FILING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to record a filing' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if v_row."submitted_at" is not null then
    raise exception 'this filing was submitted already' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if length(submit_incident_filing.reference) > 200 or length(submit_incident_filing.notes) > 5000 then
    raise exception 'the reference holds at most 200 characters and the notes 5000' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  update "better_supabase"."incident_regulatory_filings" x
  set "submitted_at" = coalesce(submit_incident_filing.submitted_at, now()), "submitted_by" = auth.uid(),
    "reference" = nullif(trim(submit_incident_filing.reference), ''), "notes" = nullif(trim(submit_incident_filing.notes), '')
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase"."plan_incident_filings"(v_row."incident_id");
  select * into v_row from "better_supabase"."incident_regulatory_filings" x where x."id" = v_row."id";
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'incidentId', v_row."incident_id", 'regime', v_row."regime", 'stage', v_row."stage", 'dueAt', v_row."due_at", 'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by", 'reference', v_row."reference", 'notes', v_row."notes", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."submit_incident_filing"(uuid, text, text, text, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."submit_incident_filing"(uuid, text, text, text, text, timestamptz) to authenticated, service_role;

-- Creates or changes the organization's status page. A slug another
-- organization uses fails with STATUS_PAGE_SLUG_TAKEN.
create or replace function "better_supabase"."upsert_status_page"(tenant uuid, slug text, title text, description text default null, published boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incident_status_pages"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_status_page.tenant, 'incidents.manage'), false)) then
    raise exception 'not allowed to manage the status page' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if upsert_status_page.slug is null or upsert_status_page.slug !~ '^[a-z0-9][a-z0-9-]{1,62}$' then
    raise exception 'the slug takes 2 to 63 lowercase letters, digits and dashes' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."incident_status_pages" x where x."slug" = upsert_status_page.slug and x."tenant_id" <> upsert_status_page.tenant
  ) then
    raise exception 'another organization uses this slug' using errcode = '23505', hint = 'STATUS_PAGE_SLUG_TAKEN';
  end if;
  insert into "better_supabase"."incident_status_pages" ("tenant_id", "slug", "title", "description", "published")
  values (upsert_status_page.tenant, upsert_status_page.slug, trim(upsert_status_page.title), upsert_status_page.description, coalesce(upsert_status_page.published, false))
  on conflict ("tenant_id") do update
    set "slug" = excluded."slug", "title" = excluded."title", "description" = excluded."description",
      "published" = excluded."published", "updated_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'slug', v_row."slug", 'title', v_row."title", 'description', v_row."description", 'published', v_row."published", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_status_page"(uuid, text, text, text, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_status_page"(uuid, text, text, text, boolean) to authenticated, service_role;

create or replace function "better_supabase"."get_status_page"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'slug', x."slug", 'title', x."title", 'description', x."description", 'published', x."published", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."incident_status_pages" x where x."tenant_id" = get_status_page.tenant
$$;
revoke execute on function "better_supabase"."get_status_page"(uuid) from public, anon;
grant execute on function "better_supabase"."get_status_page"(uuid) to authenticated, service_role;

-- The public status page behind a slug, for anyone: null unless the page is
-- published. It returns the page title and description, the public
-- components with their status and daily uptime over days (1 to 90, default
-- 90), and the public incidents (open ones, and those resolved in the
-- window) with their public updates and published postmortem summary.
create or replace function "better_supabase"."public_status_page"(slug text, days integer default 90)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_page "better_supabase"."incident_status_pages"%rowtype;
  v_days integer := least(greatest(coalesce(public_status_page.days, 90), 1), 90);
  v_from timestamptz;
begin
  select * into v_page from "better_supabase"."incident_status_pages" x where x."slug" = public_status_page.slug and x."published";
  if not found then
    return null;
  end if;
  v_from := (current_date - (v_days - 1))::timestamp at time zone 'UTC';
  return jsonb_build_object(
    'slug', v_page."slug",
    'title', v_page."title",
    'description', v_page."description",
    'days', v_days,
    'status', (
      select coalesce((array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], sc."status"))], 'operational')
      from "better_supabase"."incident_status_components" sc
      where sc."tenant_id" = v_page."tenant_id" and sc."public"
    ),
    'components', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', pc."id",
        'name', pc."name",
        'description', pc."description",
        'group', pc."group_name",
        'status', pc."status",
        'uptimePercent', (
          select round(100 * (1 - coalesce(sum(extract(epoch from (
            least(coalesce(uh."ended_at", now()), now()) - greatest(uh."started_at", v_from)
          ))), 0) / greatest(extract(epoch from (now() - v_from)), 1))::numeric, 3)
          from "better_supabase"."incident_status_component_history" uh
          where uh."component_id" = pc."id"
            and uh."status" in ('partial_outage', 'major_outage')
            and coalesce(uh."ended_at", now()) > v_from
        ),
        'uptime', (
          select jsonb_agg(jsonb_build_object('date', dd.d, 'status', coalesce(w.worst, 'operational'), 'downMinutes', coalesce(w.down, 0)) order by dd.d)
          from (select (current_date - n)::date as d from generate_series(0, v_days - 1) n) dd
          cross join lateral (
            select (array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], dh."status"))] as worst,
              (coalesce(sum(extract(epoch from (
                least(coalesce(dh."ended_at", now()), (dd.d + 1)::timestamp at time zone 'UTC')
                - greatest(dh."started_at", dd.d::timestamp at time zone 'UTC')
              ))) filter (where dh."status" in ('partial_outage', 'major_outage')), 0) / 60)::integer as down
            from "better_supabase"."incident_status_component_history" dh
            where dh."component_id" = pc."id"
              and dh."started_at" < (dd.d + 1)::timestamp at time zone 'UTC'
              and coalesce(dh."ended_at", now()) > dd.d::timestamp at time zone 'UTC'
          ) w
        )
      ) order by pc."position", pc."name"), '[]'::jsonb)
      from "better_supabase"."incident_status_components" pc
      where pc."tenant_id" = v_page."tenant_id" and pc."public"
    ),
    'incidents', (
      select coalesce(jsonb_agg(jsonb_build_object(
      'id', pi0."id",
      'title', pi0."title",
      'severity', pi0."severity",
      'status', pi0."status",
      'startedAt', pi0."started_at",
      'resolvedAt', pi0."resolved_at",
      'components', (
        select coalesce(jsonb_agg(jsonb_build_object('id', pc."id", 'name', pc."name", 'impact', pi."impact") order by pc."position", pc."name"), '[]'::jsonb)
        from "better_supabase"."incident_impacts" pi join "better_supabase"."incident_status_components" pc on pc."id" = pi."component_id"
        where pi."incident_id" = pi0."id" and pc."public"
      ),
      'updates', (
        select coalesce(jsonb_agg(jsonb_build_object('status', pu."status", 'body', pu."body", 'createdAt', pu."created_at") order by pu."created_at" desc), '[]'::jsonb)
        from "better_supabase"."incident_updates" pu
        where pu."incident_id" = pi0."id" and pu."public"
      ),
      'postmortem', (
        select jsonb_build_object('summary', pp."summary", 'publishedAt', pp."published_at")
        from "better_supabase"."incident_postmortems" pp
        where pp."incident_id" = pi0."id" and pp."status" = 'published'
      )
    ) order by pi0."started_at" desc), '[]'::jsonb)
      from "better_supabase"."incidents" pi0
      where pi0."tenant_id" = v_page."tenant_id" and pi0."public"
        and (pi0."resolved_at" is null or pi0."resolved_at" >= v_from)
    )
  );
end;
$$;
revoke all on function "better_supabase"."public_status_page"(text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."public_status_page"(text, integer) to anon, authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."incident_status_components" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_status_components" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_status_components" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_status_components" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_status_component_history" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_status_component_history" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_status_component_history" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_status_component_history" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incidents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incidents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incidents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incidents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_updates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_updates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_updates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_updates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_impacts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_impacts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_impacts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_impacts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_postmortems" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_postmortems" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_postmortems" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_postmortems" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_regulatory_profiles" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_regulatory_profiles" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_regulatory_profiles" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_regulatory_profiles" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_regulatory_filings" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_regulatory_filings" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_regulatory_filings" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_regulatory_filings" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_status_pages" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_status_pages" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_status_pages" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_status_pages" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "incident_regulatory_filings_tenant_id_idx" on "better_supabase"."incident_regulatory_filings" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."incident_status_components"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incidents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incident_postmortems"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incident_regulatory_profiles"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incident_status_pages"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.incidents.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

-- Helpers for the module's policies and triggers have no entry point.


create or replace function "api"."upsert_status_component"(tenant uuid, name text, description text default null, group_name text default null, is_public boolean default true, sort_position integer default 0, component_id uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_status_component"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."upsert_status_component"(uuid, text, text, text, boolean, integer, uuid) from public, anon;
grant execute on function "api"."upsert_status_component"(uuid, text, text, text, boolean, integer, uuid) to authenticated, service_role;

create or replace function "api"."delete_status_component"(component_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_status_component"($1) $$;
revoke execute on function "api"."delete_status_component"(uuid) from public, anon;
grant execute on function "api"."delete_status_component"(uuid) to authenticated, service_role;

create or replace function "api"."list_status_components"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_status_components"($1) $$;
revoke execute on function "api"."list_status_components"(uuid) from public, anon;
grant execute on function "api"."list_status_components"(uuid) to authenticated, service_role;

create or replace function "api"."open_incident"(tenant uuid, attrs jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."open_incident"($1, $2) $$;
revoke execute on function "api"."open_incident"(uuid, jsonb) from public, anon;
grant execute on function "api"."open_incident"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."update_incident"(incident_id uuid, attrs jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."update_incident"($1, $2) $$;
revoke execute on function "api"."update_incident"(uuid, jsonb) from public, anon;
grant execute on function "api"."update_incident"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."post_incident_update"(incident_id uuid, status text, body text, is_public boolean default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."post_incident_update"($1, $2, $3, $4) $$;
revoke execute on function "api"."post_incident_update"(uuid, text, text, boolean) from public, anon;
grant execute on function "api"."post_incident_update"(uuid, text, text, boolean) to authenticated, service_role;

create or replace function "api"."set_incident_impacts"(incident_id uuid, impacts jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_incident_impacts"($1, $2) $$;
revoke execute on function "api"."set_incident_impacts"(uuid, jsonb) from public, anon;
grant execute on function "api"."set_incident_impacts"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_incident"(incident_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_incident"($1) $$;
revoke execute on function "api"."get_incident"(uuid) from public, anon;
grant execute on function "api"."get_incident"(uuid) to authenticated, service_role;

create or replace function "api"."list_incidents"(tenant uuid, status text default null, severity text default null, component_id uuid default null, before timestamptz default null, before_id uuid default null, page_size integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_incidents"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."list_incidents"(uuid, text, text, uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "api"."list_incidents"(uuid, text, text, uuid, timestamptz, uuid, integer) to authenticated, service_role;

create or replace function "api"."page_incidents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_incidents"($1, $2) $$;
revoke execute on function "api"."page_incidents"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_incidents"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."upsert_incident_postmortem"(incident_id uuid, attrs jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_incident_postmortem"($1, $2) $$;
revoke execute on function "api"."upsert_incident_postmortem"(uuid, jsonb) from public, anon;
grant execute on function "api"."upsert_incident_postmortem"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."publish_incident_postmortem"(incident_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."publish_incident_postmortem"($1) $$;
revoke execute on function "api"."publish_incident_postmortem"(uuid) from public, anon;
grant execute on function "api"."publish_incident_postmortem"(uuid) to authenticated, service_role;

create or replace function "api"."upsert_incident_regulatory_profile"(incident_id uuid, attrs jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_incident_regulatory_profile"($1, $2) $$;
revoke execute on function "api"."upsert_incident_regulatory_profile"(uuid, jsonb) from public, anon;
grant execute on function "api"."upsert_incident_regulatory_profile"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_incident_regulatory_profile"(incident_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_incident_regulatory_profile"($1) $$;
revoke execute on function "api"."get_incident_regulatory_profile"(uuid) from public, anon;
grant execute on function "api"."get_incident_regulatory_profile"(uuid) to authenticated, service_role;

create or replace function "api"."list_incident_filings"(tenant uuid, pending boolean default true)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_incident_filings"($1, $2) $$;
revoke execute on function "api"."list_incident_filings"(uuid, boolean) from public, anon;
grant execute on function "api"."list_incident_filings"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."submit_incident_filing"(incident_id uuid, regime text, stage text, reference text default null, notes text default null, submitted_at timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."submit_incident_filing"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."submit_incident_filing"(uuid, text, text, text, text, timestamptz) from public, anon;
grant execute on function "api"."submit_incident_filing"(uuid, text, text, text, text, timestamptz) to authenticated, service_role;

create or replace function "api"."upsert_status_page"(tenant uuid, slug text, title text, description text default null, published boolean default false)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_status_page"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."upsert_status_page"(uuid, text, text, text, boolean) from public, anon;
grant execute on function "api"."upsert_status_page"(uuid, text, text, text, boolean) to authenticated, service_role;

create or replace function "api"."get_status_page"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_status_page"($1) $$;
revoke execute on function "api"."get_status_page"(uuid) from public, anon;
grant execute on function "api"."get_status_page"(uuid) to authenticated, service_role;

create or replace function "api"."public_status_page"(slug text, days integer default 90)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."public_status_page"($1, $2) $$;
revoke execute on function "api"."public_status_page"(text, integer) from public;
grant execute on function "api"."public_status_page"(text, integer) to anon, authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_127_incidents.sql
-- better-supabase module: incidents
-- @bsb-block-data incidents
-- @bsb-hash sha256:f6fcc5899b31cc05cb008985cc56ce9548a5a99291841b96bc19c924850bc989
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('incidents', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_127_incidents.sql
-- better-supabase module: incidents
-- @bsb-block incidents@4 managed
-- @bsb-hash sha256:9f03af24c81cf42f1ac27b2c32032648c317db89f81817fa297e0d1d4becbfdd
-- Incidents with a severity, a status timeline of updates, the components they affect and a postmortem, plus a public status page: component status, public incident updates and uptime history, readable anonymously through one function that returns only the fields marked public.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Incidents: severity, a status timeline, affected components, postmortems,
-- and a public status page read through one narrow function.

-- The services a status page reports on. status follows the worst impact of
-- the open incidents on the component; nothing else writes it.
-- better_supabase.incident_status_components is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."incident_status_components" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."incident_status_components" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."incident_status_components" add column if not exists "name" text constraint bsb_incident_status_components_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."incident_status_components" add column if not exists "description" text constraint bsb_incident_status_components_description_check check ("description" is null or length("description") <= 2000);
alter table "better_supabase"."incident_status_components" add column if not exists "group_name" text constraint bsb_incident_status_components_group_name_check check ("group_name" is null or length("group_name") <= 100);
alter table "better_supabase"."incident_status_components" add column if not exists "public" boolean not null default true;
alter table "better_supabase"."incident_status_components" add column if not exists "status" text not null default 'operational' constraint bsb_incident_status_components_status_check check ("status" in ('operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'));
alter table "better_supabase"."incident_status_components" add column if not exists "position" integer not null default 0;
alter table "better_supabase"."incident_status_components" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."incident_status_components" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "incident_status_components_id_idx" on "better_supabase"."incident_status_components" ("id");
create unique index if not exists "bsb_incident_status_components_tenant_id_key" on "better_supabase"."incident_status_components" ("tenant_id", "id");
create index if not exists "incident_status_components_tenant_idx" on "better_supabase"."incident_status_components" ("tenant_id", "position");
alter table "better_supabase"."incident_status_components" enable row level security;
grant select on "better_supabase"."incident_status_components" to authenticated;
grant all on "better_supabase"."incident_status_components" to service_role;
create policy bsb_incident_status_components_read on "better_supabase"."incident_status_components"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One row per status a component held, for the uptime history.
-- better_supabase.incident_status_component_history is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."incident_status_component_history" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."incident_status_component_history" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."incident_status_component_history" add column if not exists "component_id" uuid;
alter table "better_supabase"."incident_status_component_history" add column if not exists "status" text constraint bsb_incident_status_component_history_status_check check ("status" in ('operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'));
alter table "better_supabase"."incident_status_component_history" add column if not exists "started_at" timestamptz not null default now();
alter table "better_supabase"."incident_status_component_history" add column if not exists "ended_at" timestamptz;
create index if not exists "incident_status_component_history_id_idx" on "better_supabase"."incident_status_component_history" ("id");
create index if not exists "incident_status_component_history_component_idx" on "better_supabase"."incident_status_component_history" ("tenant_id", "component_id", "started_at");
create unique index if not exists "incident_status_component_history_open_idx" on "better_supabase"."incident_status_component_history" ("component_id") where "ended_at" is null;
alter table "better_supabase"."incident_status_component_history" enable row level security;
grant select on "better_supabase"."incident_status_component_history" to authenticated;
grant all on "better_supabase"."incident_status_component_history" to service_role;
create policy bsb_incident_status_component_history_read on "better_supabase"."incident_status_component_history"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- better_supabase.incidents is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."incidents" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."incidents" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."incidents" add column if not exists "title" text constraint bsb_incidents_title_check check (length("title") >= 1 and length("title") <= 200);
alter table "better_supabase"."incidents" add column if not exists "description" text constraint bsb_incidents_description_check check ("description" is null or length("description") <= 10000);
alter table "better_supabase"."incidents" add column if not exists "severity" text not null default 'sev3' constraint bsb_incidents_severity_check check ("severity" in ('sev1', 'sev2', 'sev3', 'sev4'));
alter table "better_supabase"."incidents" add column if not exists "status" text not null default 'investigating' constraint bsb_incidents_status_check check ("status" in ('investigating', 'identified', 'monitoring', 'resolved'));
alter table "better_supabase"."incidents" add column if not exists "public" boolean not null default false;
alter table "better_supabase"."incidents" add column if not exists "commander_id" uuid;
alter table "better_supabase"."incidents" add column if not exists "started_at" timestamptz not null default now();
alter table "better_supabase"."incidents" add column if not exists "resolved_at" timestamptz;
alter table "better_supabase"."incidents" add column if not exists "created_by" uuid;
alter table "better_supabase"."incidents" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."incidents" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "incidents_id_idx" on "better_supabase"."incidents" ("id");
create unique index if not exists "bsb_incidents_tenant_id_key" on "better_supabase"."incidents" ("tenant_id", "id");
create index if not exists "incidents_tenant_idx" on "better_supabase"."incidents" ("tenant_id", "started_at" desc, "id" desc);
create index if not exists "incidents_open_idx" on "better_supabase"."incidents" ("tenant_id") where "status" <> 'resolved';
create index if not exists "incidents_commander_idx" on "better_supabase"."incidents" ("tenant_id", "commander_id") where "commander_id" is not null;
alter table "better_supabase"."incidents" enable row level security;
grant select on "better_supabase"."incidents" to authenticated;
grant all on "better_supabase"."incidents" to service_role;
create policy bsb_incidents_read on "better_supabase"."incidents"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- The status timeline: each update sets the incident's status.
-- better_supabase.incident_updates is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."incident_updates" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."incident_updates" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."incident_updates" add column if not exists "incident_id" uuid;
alter table "better_supabase"."incident_updates" add column if not exists "status" text constraint bsb_incident_updates_status_check check ("status" in ('investigating', 'identified', 'monitoring', 'resolved'));
alter table "better_supabase"."incident_updates" add column if not exists "body" text constraint bsb_incident_updates_body_check check (length("body") >= 1 and length("body") <= 10000);
alter table "better_supabase"."incident_updates" add column if not exists "public" boolean not null default false;
alter table "better_supabase"."incident_updates" add column if not exists "author_id" uuid;
alter table "better_supabase"."incident_updates" add column if not exists "created_at" timestamptz not null default clock_timestamp();
create index if not exists "incident_updates_id_idx" on "better_supabase"."incident_updates" ("id");
create index if not exists "incident_updates_parent_idx" on "better_supabase"."incident_updates" ("tenant_id", "incident_id", "created_at");
create index if not exists "incident_updates_parent_lookup_idx" on "better_supabase"."incident_updates" ("incident_id", "created_at");
alter table "better_supabase"."incident_updates" enable row level security;
grant select on "better_supabase"."incident_updates" to authenticated;
grant all on "better_supabase"."incident_updates" to service_role;
create policy bsb_incident_updates_read on "better_supabase"."incident_updates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- better_supabase.incident_impacts is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."incident_impacts" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."incident_impacts" add column if not exists "incident_id" uuid;
alter table "better_supabase"."incident_impacts" add column if not exists "component_id" uuid;
alter table "better_supabase"."incident_impacts" add column if not exists "impact" text constraint bsb_incident_impacts_impact_check check ("impact" in ('maintenance', 'degraded', 'partial_outage', 'major_outage'));
create unique index if not exists "bsb_incident_impacts_incident_component_key" on "better_supabase"."incident_impacts" ("incident_id", "component_id");
create index if not exists "incident_impacts_parent_idx" on "better_supabase"."incident_impacts" ("tenant_id", "incident_id");
create index if not exists "incident_impacts_component_idx" on "better_supabase"."incident_impacts" ("tenant_id", "component_id");
alter table "better_supabase"."incident_impacts" enable row level security;
grant select on "better_supabase"."incident_impacts" to authenticated;
grant all on "better_supabase"."incident_impacts" to service_role;
create policy bsb_incident_impacts_read on "better_supabase"."incident_impacts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- better_supabase.incident_postmortems is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."incident_postmortems" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."incident_postmortems" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."incident_postmortems" add column if not exists "incident_id" uuid;
alter table "better_supabase"."incident_postmortems" add column if not exists "summary" text constraint bsb_incident_postmortems_summary_check check ("summary" is null or length("summary") <= 4000);
alter table "better_supabase"."incident_postmortems" add column if not exists "impact" text constraint bsb_incident_postmortems_impact_check check ("impact" is null or length("impact") <= 10000);
alter table "better_supabase"."incident_postmortems" add column if not exists "root_cause" text constraint bsb_incident_postmortems_root_cause_check check ("root_cause" is null or length("root_cause") <= 10000);
alter table "better_supabase"."incident_postmortems" add column if not exists "resolution" text constraint bsb_incident_postmortems_resolution_check check ("resolution" is null or length("resolution") <= 10000);
alter table "better_supabase"."incident_postmortems" add column if not exists "status" text not null default 'draft' constraint bsb_incident_postmortems_status_check check ("status" in ('draft', 'published'));
alter table "better_supabase"."incident_postmortems" add column if not exists "published_at" timestamptz;
alter table "better_supabase"."incident_postmortems" add column if not exists "author_id" uuid;
alter table "better_supabase"."incident_postmortems" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."incident_postmortems" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "incident_postmortems_id_idx" on "better_supabase"."incident_postmortems" ("id");
create unique index if not exists "bsb_incident_postmortems_incident_key" on "better_supabase"."incident_postmortems" ("incident_id");
create index if not exists "incident_postmortems_tenant_idx" on "better_supabase"."incident_postmortems" ("tenant_id", "incident_id");
alter table "better_supabase"."incident_postmortems" enable row level security;
grant select on "better_supabase"."incident_postmortems" to authenticated;
grant all on "better_supabase"."incident_postmortems" to service_role;
create policy bsb_incident_postmortems_read on "better_supabase"."incident_postmortems"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One status page per organization. Anonymous visitors read it only through
-- public_status_page(slug), never through these tables.
-- better_supabase.incident_status_pages is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."incident_status_pages" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."incident_status_pages" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."incident_status_pages" add column if not exists "slug" text constraint bsb_incident_status_pages_slug_check check ("slug" ~ '^[a-z0-9][a-z0-9-]{1,62}$');
alter table "better_supabase"."incident_status_pages" add column if not exists "title" text constraint bsb_incident_status_pages_title_check check (length("title") >= 1 and length("title") <= 200);
alter table "better_supabase"."incident_status_pages" add column if not exists "description" text constraint bsb_incident_status_pages_description_check check ("description" is null or length("description") <= 2000);
alter table "better_supabase"."incident_status_pages" add column if not exists "published" boolean not null default false;
alter table "better_supabase"."incident_status_pages" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."incident_status_pages" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "incident_status_pages_id_idx" on "better_supabase"."incident_status_pages" ("id");
create unique index if not exists "bsb_incident_status_pages_tenant_key" on "better_supabase"."incident_status_pages" ("tenant_id");
create unique index if not exists "bsb_incident_status_pages_slug_key" on "better_supabase"."incident_status_pages" ("slug");
alter table "better_supabase"."incident_status_pages" enable row level security;
grant select on "better_supabase"."incident_status_pages" to authenticated;
grant all on "better_supabase"."incident_status_pages" to service_role;
create policy bsb_incident_status_pages_read on "better_supabase"."incident_status_pages"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- The regulatory reporting profile of an incident: which regimes apply, when
-- the organization became aware, and the facts that move a deadline.
-- better_supabase.incident_regulatory_profiles is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."incident_regulatory_profiles" add column if not exists "incident_id" uuid references "better_supabase"."incidents" ("id") on delete cascade;
alter table "better_supabase"."incident_regulatory_profiles" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."incident_regulatory_profiles" add column if not exists "regimes" text[] not null default '{}' constraint bsb_incident_regulatory_profiles_regimes_check check ("regimes" <@ array['nis2', 'dora', 'cra']);
alter table "better_supabase"."incident_regulatory_profiles" add column if not exists "aware_at" timestamptz;
alter table "better_supabase"."incident_regulatory_profiles" add column if not exists "classification" text constraint bsb_incident_regulatory_profiles_classification_check check ("classification" is null or "classification" in ('major', 'non_major'));
alter table "better_supabase"."incident_regulatory_profiles" add column if not exists "classified_at" timestamptz;
alter table "better_supabase"."incident_regulatory_profiles" add column if not exists "significant" boolean not null default false;
alter table "better_supabase"."incident_regulatory_profiles" add column if not exists "actively_exploited" boolean not null default false;
alter table "better_supabase"."incident_regulatory_profiles" add column if not exists "measure_available_at" timestamptz;
alter table "better_supabase"."incident_regulatory_profiles" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."incident_regulatory_profiles" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "incident_regulatory_profiles_tenant_idx" on "better_supabase"."incident_regulatory_profiles" ("tenant_id");
create unique index if not exists "bsb_incident_regulatory_profiles_one_key" on "better_supabase"."incident_regulatory_profiles" ("incident_id");
alter table "better_supabase"."incident_regulatory_profiles" enable row level security;
grant select on "better_supabase"."incident_regulatory_profiles" to authenticated;
grant all on "better_supabase"."incident_regulatory_profiles" to service_role;
create policy bsb_incident_regulatory_profiles_select on "better_supabase"."incident_regulatory_profiles"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One row per deadline. A submission fills submitted_at and the reference the
-- authority gave; reminder_id is the reminder that warns the commander.
-- better_supabase.incident_regulatory_filings is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."incident_regulatory_filings" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."incident_regulatory_filings" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."incident_regulatory_filings" add column if not exists "incident_id" uuid references "better_supabase"."incidents" ("id") on delete cascade;
alter table "better_supabase"."incident_regulatory_filings" add column if not exists "regime" text constraint bsb_incident_regulatory_filings_regime_check check ("regime" in ('nis2', 'dora', 'cra'));
alter table "better_supabase"."incident_regulatory_filings" add column if not exists "stage" text constraint bsb_incident_regulatory_filings_stage_check check ("stage" in ('early_warning', 'notification', 'initial', 'intermediate', 'final'));
alter table "better_supabase"."incident_regulatory_filings" add column if not exists "due_at" timestamptz;
alter table "better_supabase"."incident_regulatory_filings" add column if not exists "reminder_id" uuid;
alter table "better_supabase"."incident_regulatory_filings" add column if not exists "submitted_at" timestamptz;
alter table "better_supabase"."incident_regulatory_filings" add column if not exists "submitted_by" uuid;
alter table "better_supabase"."incident_regulatory_filings" add column if not exists "reference" text constraint bsb_incident_regulatory_filings_reference_check check ("reference" is null or length("reference") <= 200);
alter table "better_supabase"."incident_regulatory_filings" add column if not exists "notes" text constraint bsb_incident_regulatory_filings_notes_check check ("notes" is null or length("notes") <= 5000);
alter table "better_supabase"."incident_regulatory_filings" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "incident_regulatory_filings_id_idx" on "better_supabase"."incident_regulatory_filings" ("id");
create index if not exists "incident_regulatory_filings_tenant_idx" on "better_supabase"."incident_regulatory_filings" ("tenant_id", "due_at") where "submitted_at" is null;
create unique index if not exists "bsb_incident_regulatory_filings_slot_key" on "better_supabase"."incident_regulatory_filings" ("incident_id", "regime", "stage");
alter table "better_supabase"."incident_regulatory_filings" enable row level security;
grant select on "better_supabase"."incident_regulatory_filings" to authenticated;
grant all on "better_supabase"."incident_regulatory_filings" to service_role;
create policy bsb_incident_regulatory_filings_select on "better_supabase"."incident_regulatory_filings"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- Sets each component's status to the worst impact of the open incidents on
-- it, and keeps the uptime history in step.
create or replace function "better_supabase"."incident_refresh_components"(component_ids uuid[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_component "better_supabase"."incident_status_components"%rowtype;
  v_status text;
begin
  for v_component in
    select * from "better_supabase"."incident_status_components" x where x."id" = any(incident_refresh_components.component_ids) for update
  loop
    select coalesce(
      (array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], im."impact"::text))],
      'operational'
    ) into v_status
    from "better_supabase"."incident_impacts" im
    join "better_supabase"."incidents" ii on ii."id" = im."incident_id"
    where im."component_id" = v_component."id" and ii."status" <> 'resolved';
    continue when v_status = v_component."status"::text;
    update "better_supabase"."incident_status_components" x set "status" = better_supabase.as_column_type(v_status, (null::"better_supabase"."incident_status_components")."status"), "updated_at" = now()
      where x."id" = v_component."id";
    update "better_supabase"."incident_status_component_history" x set "ended_at" = now()
      where x."component_id" = v_component."id" and x."ended_at" is null;
    insert into "better_supabase"."incident_status_component_history" ("tenant_id", "component_id", "status")
    values (v_component."tenant_id", v_component."id", better_supabase.as_column_type(v_status, (null::"better_supabase"."incident_status_component_history")."status"));
    null;
  end loop;
end;
$$;
revoke execute on function "better_supabase"."incident_refresh_components"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."incident_refresh_components"(uuid[]) to service_role;

-- Replaces an incident's impacts with [{ componentId, impact }] and refreshes
-- the components it touched before and after.
create or replace function "better_supabase"."incident_apply_impacts"(incident_id uuid, impacts jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_before uuid[];
  v_item jsonb;
  v_component uuid;
begin
  select * into v_row from "better_supabase"."incidents" x where x."id" = incident_apply_impacts.incident_id;
  if jsonb_typeof(coalesce(incident_apply_impacts.impacts, '[]'::jsonb)) <> 'array' then
    raise exception 'impacts must be an array' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(array_agg(x."component_id"), '{}') into v_before
    from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id";
  delete from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id";
  for v_item in select value from jsonb_array_elements(coalesce(incident_apply_impacts.impacts, '[]'::jsonb))
  loop
    v_component := nullif(v_item ->> 'componentId', '')::uuid;
    if not exists (
      select 1 from "better_supabase"."incident_status_components" x where x."id" = v_component and x."tenant_id" = v_row."tenant_id"
    ) then
      raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
    end if;
    if coalesce(v_item ->> 'impact', '') not in ('maintenance', 'degraded', 'partial_outage', 'major_outage') then
      raise exception 'impact must be degraded, partial_outage, major_outage or maintenance' using errcode = '22023', hint = 'INCIDENTS_INVALID';
    end if;
    insert into "better_supabase"."incident_impacts" ("tenant_id", "incident_id", "component_id", "impact")
    values (v_row."tenant_id", v_row."id", v_component, better_supabase.as_column_type(v_item ->> 'impact', (null::"better_supabase"."incident_impacts")."impact"))
    on conflict ("incident_id", "component_id") do update set "impact" = excluded."impact";
  end loop;
  perform "better_supabase"."incident_refresh_components"(
    v_before || array(select x."component_id" from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id")
  );
end;
$$;
revoke execute on function "better_supabase"."incident_apply_impacts"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."incident_apply_impacts"(uuid, jsonb) to service_role;

-- Creates a component by name, or changes one (component_id).
create or replace function "better_supabase"."upsert_status_component"(tenant uuid, name text, description text default null, group_name text default null, is_public boolean default true, sort_position integer default 0, component_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incident_status_components"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_status_component.tenant, 'incidents.manage'), false)) then
    raise exception 'not allowed to manage status components' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if nullif(trim(upsert_status_component.name), '') is null then
    raise exception 'a component needs a name' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if upsert_status_component.component_id is null then
    insert into "better_supabase"."incident_status_components" ("tenant_id", "name", "description", "group_name", "public", "position")
    values (upsert_status_component.tenant, trim(upsert_status_component.name), upsert_status_component.description,
      nullif(trim(upsert_status_component.group_name), ''), coalesce(upsert_status_component.is_public, true), coalesce(upsert_status_component.sort_position, 0))
    returning * into v_row;
    insert into "better_supabase"."incident_status_component_history" ("tenant_id", "component_id", "status")
    values (v_row."tenant_id", v_row."id", better_supabase.as_column_type(v_row."status"::text, (null::"better_supabase"."incident_status_component_history")."status"));
  else
    update "better_supabase"."incident_status_components" x set "name" = trim(upsert_status_component.name), "description" = upsert_status_component.description,
      "group_name" = nullif(trim(upsert_status_component.group_name), ''), "public" = coalesce(upsert_status_component.is_public, true),
      "position" = coalesce(upsert_status_component.sort_position, 0), "updated_at" = now()
      where x."id" = upsert_status_component.component_id and x."tenant_id" = upsert_status_component.tenant
      returning * into v_row;
    if not found then
      raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'group', v_row."group_name", 'public', v_row."public", 'status', v_row."status", 'position', v_row."position", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_status_component"(uuid, text, text, text, boolean, integer, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_status_component"(uuid, text, text, text, boolean, integer, uuid) to authenticated, service_role;

create or replace function "better_supabase"."delete_status_component"(component_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incident_status_components"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incident_status_components" x where x."id" = delete_status_component.component_id;
  if not found then
    raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.manage'), false)) then
    raise exception 'not allowed to manage status components' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  delete from "better_supabase"."incident_status_components" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'deleted', true);
end;
$$;
revoke execute on function "better_supabase"."delete_status_component"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_status_component"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_status_components"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'group', x."group_name", 'public', x."public", 'status', x."status", 'position', x."position", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."position", x."name"), '[]'::jsonb)
  from "better_supabase"."incident_status_components" x
  where x."tenant_id" = list_status_components.tenant
$$;
revoke execute on function "better_supabase"."list_status_components"(uuid) from public, anon;
grant execute on function "better_supabase"."list_status_components"(uuid) to authenticated, service_role;

-- Opens an incident. attrs: title (required), description, severity (sev1
-- to sev4, default sev3), public, commanderId, message (the first timeline
-- update) and impacts ([{ componentId, impact }]).

create or replace function "better_supabase"."open_incident"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_claims text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_incident.tenant, 'incidents.write'), false)) then
    raise exception 'not allowed to open incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(open_incident.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if nullif(trim(open_incident.attrs ->> 'title'), '') is null then
    raise exception 'an incident needs a title' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if coalesce(open_incident.attrs ->> 'severity', 'sev3') not in ('sev1', 'sev2', 'sev3', 'sev4') then
    raise exception 'severity must be sev1, sev2, sev3 or sev4' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if open_incident.attrs ? 'commanderId' and open_incident.attrs ->> 'commanderId' is not null
    and not exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = open_incident.tenant and mm."user_id" = (open_incident.attrs ->> 'commanderId')::uuid) then
    raise exception 'the commander must be a member of the organization' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "better_supabase"."incidents" ("tenant_id", "title", "description", "severity", "public", "commander_id", "created_by")
  values (open_incident.tenant, trim(open_incident.attrs ->> 'title'), open_incident.attrs ->> 'description',
    better_supabase.as_column_type(coalesce(open_incident.attrs ->> 'severity', 'sev3'), (null::"better_supabase"."incidents")."severity"), coalesce((open_incident.attrs ->> 'public')::boolean, false),
    (open_incident.attrs ->> 'commanderId')::uuid, auth.uid())
  returning * into v_row;
  if nullif(trim(open_incident.attrs ->> 'message'), '') is not null then
    insert into "better_supabase"."incident_updates" ("tenant_id", "incident_id", "status", "body", "public", "author_id")
    values (v_row."tenant_id", v_row."id", better_supabase.as_column_type(v_row."status"::text, (null::"better_supabase"."incident_updates")."status"), trim(open_incident.attrs ->> 'message'), v_row."public", auth.uid());
  end if;
  perform "better_supabase"."incident_apply_impacts"(v_row."id", open_incident.attrs -> 'impacts');
  null;
  if v_row."commander_id" is not null and v_row."commander_id" is distinct from auth.uid() then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."open_incident"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."open_incident"(uuid, jsonb) to authenticated, service_role;

-- Changes an incident. attrs: title, description, severity, public and
-- commanderId; a key left out keeps its value. The status moves only
-- through post_incident_update.

create or replace function "better_supabase"."update_incident"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = update_incident.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(update_incident.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ? 'title' and nullif(trim(update_incident.attrs ->> 'title'), '') is null then
    raise exception 'an incident needs a title' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ? 'severity' and coalesce(update_incident.attrs ->> 'severity', '') not in ('sev1', 'sev2', 'sev3', 'sev4') then
    raise exception 'severity must be sev1, sev2, sev3 or sev4' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ->> 'commanderId' is not null
    and not exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = v_row."tenant_id" and mm."user_id" = (update_incident.attrs ->> 'commanderId')::uuid) then
    raise exception 'the commander must be a member of the organization' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  update "better_supabase"."incidents" x set
    "title" = case when update_incident.attrs ? 'title' then trim(update_incident.attrs ->> 'title') else x."title" end,
    "description" = case when update_incident.attrs ? 'description' then update_incident.attrs ->> 'description' else x."description" end,
    "severity" = case when update_incident.attrs ? 'severity' then better_supabase.as_column_type(update_incident.attrs ->> 'severity', (null::"better_supabase"."incidents")."severity") else x."severity" end,
    "public" = case when update_incident.attrs ? 'public' then coalesce((update_incident.attrs ->> 'public')::boolean, false) else x."public" end,
    "commander_id" = case when update_incident.attrs ? 'commanderId' then (update_incident.attrs ->> 'commanderId')::uuid else x."commander_id" end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."update_incident"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_incident"(uuid, jsonb) to authenticated, service_role;

-- Adds a timeline update and moves the incident to its status (null keeps
-- the current one). is_public defaults to the incident's own flag; a public
-- update on a private incident still stays off the status page.
create or replace function "better_supabase"."post_incident_update"(incident_id uuid, status text, body text, is_public boolean default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_from text;
  v_update "better_supabase"."incident_updates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = post_incident_update.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to update incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if post_incident_update.status is not null and post_incident_update.status not in ('investigating', 'identified', 'monitoring', 'resolved') then
    raise exception 'status must be investigating, identified, monitoring or resolved' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if nullif(trim(post_incident_update.body), '') is null then
    raise exception 'an update needs a body' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_from := v_row."status";
  update "better_supabase"."incidents" x set
    "status" = coalesce(better_supabase.as_column_type(post_incident_update.status, (null::"better_supabase"."incidents")."status"), x."status"),
    "resolved_at" = case
      when coalesce(post_incident_update.status, x."status"::text) <> 'resolved' then null
      else coalesce(x."resolved_at", now())
    end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  insert into "better_supabase"."incident_updates" ("tenant_id", "incident_id", "status", "body", "public", "author_id")
  values (v_row."tenant_id", v_row."id", better_supabase.as_column_type(v_row."status"::text, (null::"better_supabase"."incident_updates")."status"), trim(post_incident_update.body),
    coalesce(post_incident_update.is_public, v_row."public"), auth.uid())
  returning * into v_update;
  if v_from is distinct from v_row."status"::text then
    perform "better_supabase"."incident_refresh_components"(
      array(select x."component_id" from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id")
    );
  end if;
  null;
  if v_row."status" = 'resolved' and v_from <> 'resolved' then
    null;
  end if;
  return jsonb_build_object('id', v_update."id", 'incidentId', v_update."incident_id", 'status', v_update."status", 'body', v_update."body", 'public', v_update."public", 'authorId', v_update."author_id", 'createdAt', v_update."created_at");
end;
$$;
revoke execute on function "better_supabase"."post_incident_update"(uuid, text, text, boolean) from public, anon;
grant execute on function "better_supabase"."post_incident_update"(uuid, text, text, boolean) to authenticated, service_role;

create or replace function "better_supabase"."set_incident_impacts"(incident_id uuid, impacts jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
begin
  select * into v_row from "better_supabase"."incidents" x where x."id" = set_incident_impacts.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  perform "better_supabase"."incident_apply_impacts"(v_row."id", set_incident_impacts.impacts);
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."set_incident_impacts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_incident_impacts"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_incident"(incident_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) || jsonb_build_object(
    'updates', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'incidentId', y."incident_id", 'status', y."status", 'body', y."body", 'public', y."public", 'authorId', y."author_id", 'createdAt', y."created_at") order by y."created_at", y."id"), '[]'::jsonb) from "better_supabase"."incident_updates" y where y."incident_id" = x."id"),
    'postmortem', (select jsonb_build_object('id', z."id", 'incidentId', z."incident_id", 'summary', z."summary", 'impact', z."impact", 'rootCause', z."root_cause", 'resolution', z."resolution", 'actions', '[]'::jsonb, 'status', z."status", 'publishedAt', z."published_at", 'authorId', z."author_id", 'createdAt', z."created_at", 'updatedAt', z."updated_at") from "better_supabase"."incident_postmortems" z where z."incident_id" = x."id")
  )
  from "better_supabase"."incidents" x
  where x."id" = get_incident.incident_id
$$;
revoke execute on function "better_supabase"."get_incident"(uuid) from public, anon;
grant execute on function "better_supabase"."get_incident"(uuid) to authenticated, service_role;

-- The incidents, newest first. status: open, resolved or null for both;
-- before and before_id: the startedAt and id of the last row of the previous
-- page.

create or replace function "better_supabase"."list_incidents"(tenant uuid, status text default null, severity text default null, component_id uuid default null, before timestamptz default null, before_id uuid default null, page_size integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(row_json order by started desc, id desc), '[]'::jsonb)
  from (
    select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as row_json, x."started_at" as started, x."id" as id
    from "better_supabase"."incidents" x
    where x."tenant_id" = list_incidents.tenant
      and (list_incidents.status is null
        or (list_incidents.status = 'open' and x."status" <> 'resolved')
        or (list_incidents.status = 'resolved' and x."status" = 'resolved'))
      and (list_incidents.severity is null or x."severity"::text = list_incidents.severity)
      and (list_incidents.component_id is null or exists (
        select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and y."component_id" = list_incidents.component_id
      ))
      and (list_incidents.before is null or (x."started_at", x."id") < (list_incidents.before, coalesce(list_incidents.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."started_at" desc, x."id" desc
    limit least(greatest(coalesce(list_incidents.page_size, 50), 1), 200)
  ) page
$$;
revoke execute on function "better_supabase"."list_incidents"(uuid, text, text, uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_incidents"(uuid, text, text, uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- The incidents as a keyset page (ADR 0749, 0949), newest first. filters is {
-- status, severity, componentId (each a value or a list of them), search
-- (title), sort, direction, facet, count, limit, after, paged, total,
-- totalCap }. Runs with the caller's rights, as list_incidents does.
create or replace function "better_supabase"."page_incidents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_incidents.filters, '{}'::jsonb);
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
  if jsonb_typeof(v_filters) <> 'object' then
    raise exception 'filters must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'componentId') = 'array' then v_filters -> 'componentId'
          when jsonb_typeof(v_filters -> 'componentId') in ('string', 'number') then jsonb_build_array(v_filters -> 'componentId')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'componentId must be a uuid' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'severity') then
      raise exception 'facet is one of status, severity' using errcode = '22023', hint = 'INCIDENTS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status"::text)::text when 'severity' then (x."severity"::text)::text end) as v
      from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or x."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or x."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startedAt', 'severity') then
    raise exception 'sort is one of startedAt, severity' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or x."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or x."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or x."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or x."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'severity' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."severity"::text)::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or x."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."severity"::text >= (v_after ->> 0)::text
          and (
            (x."severity"::text > (v_after ->> 0)::text)
            or (x."severity"::text = (v_after ->> 0)::text and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."severity"::text asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'severity' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."severity"::text)::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or x."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."severity"::text, x."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."severity"::text desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."incidents" x
      where x."tenant_id" = page_incidents.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or x."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_incidents"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_incidents"(uuid, jsonb) to authenticated, service_role;

-- Writes the incident's postmortem. attrs: summary, impact, rootCause,
-- resolution; a key left out keeps its value. Action items are tasks:
-- create_incident_postmortem_action writes them.
create or replace function "better_supabase"."upsert_incident_postmortem"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_post "better_supabase"."incident_postmortems"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = upsert_incident_postmortem.incident_id;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to write postmortems' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_incident_postmortem.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if upsert_incident_postmortem.attrs ? 'actionItems' then
    raise exception 'actionItems was removed: create_incident_postmortem_action writes action items as tasks' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "better_supabase"."incident_postmortems" ("tenant_id", "incident_id", "author_id")
  values (v_row."tenant_id", v_row."id", auth.uid())
  on conflict ("incident_id") do nothing;
  update "better_supabase"."incident_postmortems" x set
    "summary" = case when upsert_incident_postmortem.attrs ? 'summary' then upsert_incident_postmortem.attrs ->> 'summary' else x."summary" end,
    "impact" = case when upsert_incident_postmortem.attrs ? 'impact' then upsert_incident_postmortem.attrs ->> 'impact' else x."impact" end,
    "root_cause" = case when upsert_incident_postmortem.attrs ? 'rootCause' then upsert_incident_postmortem.attrs ->> 'rootCause' else x."root_cause" end,
    "resolution" = case when upsert_incident_postmortem.attrs ? 'resolution' then upsert_incident_postmortem.attrs ->> 'resolution' else x."resolution" end,
    "updated_at" = now()
    where x."incident_id" = v_row."id"
    returning * into v_post;
  return jsonb_build_object('id', v_post."id", 'incidentId', v_post."incident_id", 'summary', v_post."summary", 'impact', v_post."impact", 'rootCause', v_post."root_cause", 'resolution', v_post."resolution", 'actions', '[]'::jsonb, 'status', v_post."status", 'publishedAt', v_post."published_at", 'authorId', v_post."author_id", 'createdAt', v_post."created_at", 'updatedAt', v_post."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_incident_postmortem"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_incident_postmortem"(uuid, jsonb) to authenticated, service_role;

-- Publishes a resolved incident's postmortem. A public incident's status page
-- then shows its summary.
create or replace function "better_supabase"."publish_incident_postmortem"(incident_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_post "better_supabase"."incident_postmortems"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = publish_incident_postmortem.incident_id;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.manage'), false)) then
    raise exception 'not allowed to publish postmortems' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if v_row."status" <> 'resolved' then
    raise exception 'only a resolved incident''s postmortem can be published' using errcode = '55000', hint = 'INCIDENT_NOT_RESOLVED';
  end if;
  update "better_supabase"."incident_postmortems" x set "status" = 'published', "published_at" = coalesce(x."published_at", now()), "updated_at" = now()
    where x."incident_id" = v_row."id"
    returning * into v_post;
  if not found then
    raise exception 'the incident has no postmortem' using errcode = 'P0002', hint = 'INCIDENT_POSTMORTEM_NOT_FOUND';
  end if;
  null;
  return jsonb_build_object('id', v_post."id", 'incidentId', v_post."incident_id", 'summary', v_post."summary", 'impact', v_post."impact", 'rootCause', v_post."root_cause", 'resolution', v_post."resolution", 'actions', '[]'::jsonb, 'status', v_post."status", 'publishedAt', v_post."published_at", 'authorId', v_post."author_id", 'createdAt', v_post."created_at", 'updatedAt', v_post."updated_at");
end;
$$;
revoke execute on function "better_supabase"."publish_incident_postmortem"(uuid) from public, anon;
grant execute on function "better_supabase"."publish_incident_postmortem"(uuid) to authenticated, service_role;
-- Plans the filings of an incident from its profile. NIS2 (Art. 23) applies
-- to a significant incident: early warning (24 hours), notification (72 hours)
-- and final report (one month after the notification). DORA (Art. 19) applies
-- to a major incident: initial notification (4 hours from classifying it as
-- major, at most 24 hours from awareness), intermediate report (72 hours after
-- the initial one) and final report (one month after the intermediate one).
-- CRA (Art. 14): early warning (24 hours) and notification (72 hours), then
-- the final report 14 days after a corrective measure is available for an
-- actively exploited vulnerability, or one month after the notification for a
-- severe incident. An unsubmitted filing whose regime no longer applies is
-- removed; submitted filings keep their dates.
create or replace function "better_supabase"."plan_incident_filings"(incident_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_inc "better_supabase"."incidents";
  v_p "better_supabase"."incident_regulatory_profiles";
  v_filing "better_supabase"."incident_regulatory_filings";
  v_plan jsonb := '[]'::jsonb;
  v_keys text[];
  v_due timestamptz;
  v_initial_due timestamptz;
  v_initial_sub timestamptz;
  v_inter_due timestamptz;
  v_inter_sub timestamptz;
  v_notice_sub timestamptz;
  v_cra_notice_sub timestamptz;
  v_el jsonb;
  v_user uuid;
  v_at timestamptz;
  v_reminder uuid;
begin
  select * into v_inc from "better_supabase"."incidents" x where x."id" = plan_incident_filings.incident_id;
  select * into v_p from "better_supabase"."incident_regulatory_profiles" x where x."incident_id" = plan_incident_filings.incident_id;
  if v_p."incident_id" is null then
    return;
  end if;
  v_user := coalesce(v_inc."commander_id", v_inc."created_by", auth.uid());
  if 'nis2' = any(v_p."regimes") and v_p."significant" then
    select x."submitted_at" into v_notice_sub from "better_supabase"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'nis2' and x."stage" = 'notification';
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'early_warning', 'due', v_p."aware_at" + interval '24 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'notification', 'due', v_p."aware_at" + interval '72 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'final', 'due', coalesce(v_notice_sub, v_p."aware_at" + interval '72 hours') + interval '1 month'));
  end if;
  if 'dora' = any(v_p."regimes") and v_p."classification" = 'major' then
    v_initial_due := v_p."aware_at" + interval '24 hours';
    if v_p."classified_at" is not null then
      v_initial_due := least(v_initial_due, v_p."classified_at" + interval '4 hours');
    end if;
    select x."submitted_at" into v_initial_sub from "better_supabase"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'dora' and x."stage" = 'initial';
    v_inter_due := coalesce(v_initial_sub, v_initial_due) + interval '72 hours';
    select x."submitted_at" into v_inter_sub from "better_supabase"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'dora' and x."stage" = 'intermediate';
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'initial', 'due', v_initial_due))
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'intermediate', 'due', v_inter_due))
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'final', 'due', coalesce(v_inter_sub, v_inter_due) + interval '1 month'));
  end if;
  if 'cra' = any(v_p."regimes") then
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'early_warning', 'due', v_p."aware_at" + interval '24 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'notification', 'due', v_p."aware_at" + interval '72 hours'));
    if not v_p."actively_exploited" then
      -- A severe incident: one month after the notification (Art. 14(4)(c)).
      select x."submitted_at" into v_cra_notice_sub from "better_supabase"."incident_regulatory_filings" x
      where x."incident_id" = v_inc."id" and x."regime" = 'cra' and x."stage" = 'notification';
      v_plan := v_plan || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'final', 'due', coalesce(v_cra_notice_sub, v_p."aware_at" + interval '72 hours') + interval '1 month'));
    elsif v_p."measure_available_at" is not null then
      -- An actively exploited vulnerability: 14 days after a corrective or
      -- mitigating measure is available (Art. 14(2)(c)).
      v_plan := v_plan || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'final', 'due', v_p."measure_available_at" + interval '14 days'));
    end if;
  end if;
  select coalesce(array_agg(e ->> 'regime' || ':' || (e ->> 'stage')), '{}') into v_keys from jsonb_array_elements(v_plan) e;
  delete from "better_supabase"."incident_regulatory_filings" x
  where x."incident_id" = v_inc."id" and x."submitted_at" is null
    and not (x."regime" || ':' || x."stage" = any(v_keys));
  for v_el in select e from jsonb_array_elements(v_plan) e loop
    v_due := (v_el ->> 'due')::timestamptz;
    insert into "better_supabase"."incident_regulatory_filings" as fl ("tenant_id", "incident_id", "regime", "stage", "due_at")
    values (v_inc."tenant_id", v_inc."id", v_el ->> 'regime', v_el ->> 'stage', v_due)
    on conflict ("incident_id", "regime", "stage") do update set "due_at" = excluded."due_at"
    where fl."submitted_at" is null;
  end loop;
end;
$$;
revoke execute on function "better_supabase"."plan_incident_filings"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."plan_incident_filings"(uuid) to service_role;

-- Saves the regulatory reporting profile of an incident and plans its
-- filings. attrs: regimes (nis2, dora, cra), awareAt, classification (major or
-- non_major), classifiedAt, significant, activelyExploited and
-- measureAvailableAt; a key left out keeps its value. The first save needs
-- regimes and awareAt.
create or replace function "better_supabase"."upsert_incident_regulatory_profile"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_inc "better_supabase"."incidents";
  v_old "better_supabase"."incident_regulatory_profiles";
  v_row "better_supabase"."incident_regulatory_profiles";
  v_regimes text[];
  v_aware timestamptz;
  v_class text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_inc from "better_supabase"."incidents" x where x."id" = upsert_incident_regulatory_profile.incident_id;
  if v_inc."id" is null then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_inc."tenant_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_inc."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change the regulatory profile' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if upsert_incident_regulatory_profile.attrs is null or jsonb_typeof(upsert_incident_regulatory_profile.attrs) <> 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select * into v_old from "better_supabase"."incident_regulatory_profiles" x where x."incident_id" = v_inc."id";
  if upsert_incident_regulatory_profile.attrs ? 'regimes' then
    select coalesce(array_agg(distinct e), '{}') into v_regimes
    from jsonb_array_elements_text(upsert_incident_regulatory_profile.attrs -> 'regimes') e;
  else
    v_regimes := v_old."regimes";
  end if;
  if v_regimes is null or not (v_regimes <@ array['nis2', 'dora', 'cra']) then
    raise exception 'regimes must list nis2, dora or cra' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_aware := coalesce((upsert_incident_regulatory_profile.attrs ->> 'awareAt')::timestamptz, v_old."aware_at");
  if v_aware is null then
    raise exception 'awareAt is required: when the organization became aware of the incident' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_class := case when upsert_incident_regulatory_profile.attrs ? 'classification' then upsert_incident_regulatory_profile.attrs ->> 'classification' else v_old."classification" end;
  if v_class is not null and v_class not in ('major', 'non_major') then
    raise exception 'classification must be major or non_major' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "better_supabase"."incident_regulatory_profiles" ("incident_id", "tenant_id", "regimes", "aware_at", "classification", "classified_at", "significant", "actively_exploited", "measure_available_at")
  values (v_inc."id", v_inc."tenant_id", v_regimes, v_aware, v_class,
    case when upsert_incident_regulatory_profile.attrs ? 'classifiedAt' then (upsert_incident_regulatory_profile.attrs ->> 'classifiedAt')::timestamptz else v_old."classified_at" end,
    coalesce((upsert_incident_regulatory_profile.attrs ->> 'significant')::boolean, v_old."significant", false),
    coalesce((upsert_incident_regulatory_profile.attrs ->> 'activelyExploited')::boolean, v_old."actively_exploited", false),
    case when upsert_incident_regulatory_profile.attrs ? 'measureAvailableAt' then (upsert_incident_regulatory_profile.attrs ->> 'measureAvailableAt')::timestamptz else v_old."measure_available_at" end)
  on conflict ("incident_id") do update set
    "regimes" = excluded."regimes", "aware_at" = excluded."aware_at", "classification" = excluded."classification",
    "classified_at" = excluded."classified_at", "significant" = excluded."significant",
    "actively_exploited" = excluded."actively_exploited", "measure_available_at" = excluded."measure_available_at",
    "updated_at" = now()
  returning * into v_row;
  perform "better_supabase"."plan_incident_filings"(v_inc."id");
  null;
  return jsonb_build_object('incidentId', v_row."incident_id", 'organizationId', v_row."tenant_id", 'regimes', to_jsonb(v_row."regimes"), 'awareAt', v_row."aware_at", 'classification', v_row."classification", 'classifiedAt', v_row."classified_at", 'significant', v_row."significant", 'activelyExploited', v_row."actively_exploited", 'measureAvailableAt', v_row."measure_available_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('filings', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'incidentId', y."incident_id", 'regime', y."regime", 'stage', y."stage", 'dueAt', y."due_at", 'submittedAt', y."submitted_at", 'submittedBy', y."submitted_by", 'reference', y."reference", 'notes', y."notes", 'createdAt', y."created_at") order by y."due_at" nulls last, y."regime", y."stage") from "better_supabase"."incident_regulatory_filings" y where y."incident_id" = v_row."incident_id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."upsert_incident_regulatory_profile"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_incident_regulatory_profile"(uuid, jsonb) to authenticated, service_role;

-- The regulatory profile of an incident with its filings, or null.
create or replace function "better_supabase"."get_incident_regulatory_profile"(incident_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('incidentId', x."incident_id", 'organizationId', x."tenant_id", 'regimes', to_jsonb(x."regimes"), 'awareAt', x."aware_at", 'classification', x."classification", 'classifiedAt', x."classified_at", 'significant', x."significant", 'activelyExploited', x."actively_exploited", 'measureAvailableAt', x."measure_available_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('filings', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'incidentId', y."incident_id", 'regime', y."regime", 'stage', y."stage", 'dueAt', y."due_at", 'submittedAt', y."submitted_at", 'submittedBy', y."submitted_by", 'reference', y."reference", 'notes', y."notes", 'createdAt', y."created_at") order by y."due_at" nulls last, y."regime", y."stage") from "better_supabase"."incident_regulatory_filings" y where y."incident_id" = x."incident_id"), '[]'::jsonb))
  from "better_supabase"."incident_regulatory_profiles" x
  where x."incident_id" = get_incident_regulatory_profile.incident_id
$$;
revoke execute on function "better_supabase"."get_incident_regulatory_profile"(uuid) from public, anon;
grant execute on function "better_supabase"."get_incident_regulatory_profile"(uuid) to authenticated, service_role;

-- The filings of an organization, the earliest deadline first. Without
-- pending, only the ones not submitted yet.
create or replace function "better_supabase"."list_incident_filings"(tenant uuid, pending boolean default true)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_incident_filings.tenant, 'incidents.read'), false)) then
    raise exception 'not allowed to read incident filings' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'incidentId', x."incident_id", 'regime', x."regime", 'stage', x."stage", 'dueAt', x."due_at", 'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by", 'reference', x."reference", 'notes', x."notes", 'createdAt', x."created_at") order by x."due_at" nulls last, x."id")
    from "better_supabase"."incident_regulatory_filings" x
    where x."tenant_id" = list_incident_filings.tenant
      and (coalesce(list_incident_filings.pending, true) is false or x."submitted_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_incident_filings"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_incident_filings"(uuid, boolean) to authenticated, service_role;

-- Records that a filing was submitted to the authority: when, by whom and the
-- reference the authority gave. A later stage's deadline then counts from it,
-- and the reminder for the filing is removed.
-- @bsb-human-only
create or replace function "better_supabase"."submit_incident_filing"(incident_id uuid, regime text, stage text, reference text default null, notes text default null, submitted_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."incident_regulatory_filings";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incident_regulatory_filings" x
  where x."incident_id" = submit_incident_filing.incident_id and x."regime" = submit_incident_filing.regime and x."stage" = submit_incident_filing.stage
  for update;
  if v_row."id" is null then
    raise exception 'no such filing is planned for this incident' using errcode = 'P0002', hint = 'INCIDENT_FILING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.read'), false)) then
    raise exception 'no such filing is planned for this incident' using errcode = 'P0002', hint = 'INCIDENT_FILING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'incidents.write'), false)) then
    raise exception 'not allowed to record a filing' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if v_row."submitted_at" is not null then
    raise exception 'this filing was submitted already' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if length(submit_incident_filing.reference) > 200 or length(submit_incident_filing.notes) > 5000 then
    raise exception 'the reference holds at most 200 characters and the notes 5000' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  update "better_supabase"."incident_regulatory_filings" x
  set "submitted_at" = coalesce(submit_incident_filing.submitted_at, now()), "submitted_by" = auth.uid(),
    "reference" = nullif(trim(submit_incident_filing.reference), ''), "notes" = nullif(trim(submit_incident_filing.notes), '')
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase"."plan_incident_filings"(v_row."incident_id");
  select * into v_row from "better_supabase"."incident_regulatory_filings" x where x."id" = v_row."id";
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'incidentId', v_row."incident_id", 'regime', v_row."regime", 'stage', v_row."stage", 'dueAt', v_row."due_at", 'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by", 'reference', v_row."reference", 'notes', v_row."notes", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."submit_incident_filing"(uuid, text, text, text, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."submit_incident_filing"(uuid, text, text, text, text, timestamptz) to authenticated, service_role;

-- Creates or changes the organization's status page. A slug another
-- organization uses fails with STATUS_PAGE_SLUG_TAKEN.
create or replace function "better_supabase"."upsert_status_page"(tenant uuid, slug text, title text, description text default null, published boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incident_status_pages"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_status_page.tenant, 'incidents.manage'), false)) then
    raise exception 'not allowed to manage the status page' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if upsert_status_page.slug is null or upsert_status_page.slug !~ '^[a-z0-9][a-z0-9-]{1,62}$' then
    raise exception 'the slug takes 2 to 63 lowercase letters, digits and dashes' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."incident_status_pages" x where x."slug" = upsert_status_page.slug and x."tenant_id" <> upsert_status_page.tenant
  ) then
    raise exception 'another organization uses this slug' using errcode = '23505', hint = 'STATUS_PAGE_SLUG_TAKEN';
  end if;
  insert into "better_supabase"."incident_status_pages" ("tenant_id", "slug", "title", "description", "published")
  values (upsert_status_page.tenant, upsert_status_page.slug, trim(upsert_status_page.title), upsert_status_page.description, coalesce(upsert_status_page.published, false))
  on conflict ("tenant_id") do update
    set "slug" = excluded."slug", "title" = excluded."title", "description" = excluded."description",
      "published" = excluded."published", "updated_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'slug', v_row."slug", 'title', v_row."title", 'description', v_row."description", 'published', v_row."published", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_status_page"(uuid, text, text, text, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_status_page"(uuid, text, text, text, boolean) to authenticated, service_role;

create or replace function "better_supabase"."get_status_page"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'slug', x."slug", 'title', x."title", 'description', x."description", 'published', x."published", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."incident_status_pages" x where x."tenant_id" = get_status_page.tenant
$$;
revoke execute on function "better_supabase"."get_status_page"(uuid) from public, anon;
grant execute on function "better_supabase"."get_status_page"(uuid) to authenticated, service_role;

-- The public status page behind a slug, for anyone: null unless the page is
-- published. It returns the page title and description, the public
-- components with their status and daily uptime over days (1 to 90, default
-- 90), and the public incidents (open ones, and those resolved in the
-- window) with their public updates and published postmortem summary.
create or replace function "better_supabase"."public_status_page"(slug text, days integer default 90)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_page "better_supabase"."incident_status_pages"%rowtype;
  v_days integer := least(greatest(coalesce(public_status_page.days, 90), 1), 90);
  v_from timestamptz;
begin
  select * into v_page from "better_supabase"."incident_status_pages" x where x."slug" = public_status_page.slug and x."published";
  if not found then
    return null;
  end if;
  v_from := (current_date - (v_days - 1))::timestamp at time zone 'UTC';
  return jsonb_build_object(
    'slug', v_page."slug",
    'title', v_page."title",
    'description', v_page."description",
    'days', v_days,
    'status', (
      select coalesce((array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], sc."status"::text))], 'operational')
      from "better_supabase"."incident_status_components" sc
      where sc."tenant_id" = v_page."tenant_id" and sc."public"
    ),
    'components', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', pc."id",
        'name', pc."name",
        'description', pc."description",
        'group', pc."group_name",
        'status', pc."status",
        'uptimePercent', (
          select round(100 * (1 - coalesce(sum(extract(epoch from (
            least(coalesce(uh."ended_at", now()), now()) - greatest(uh."started_at", v_from)
          ))), 0) / greatest(extract(epoch from (now() - v_from)), 1))::numeric, 3)
          from "better_supabase"."incident_status_component_history" uh
          where uh."component_id" = pc."id"
            and uh."status" in ('partial_outage', 'major_outage')
            and coalesce(uh."ended_at", now()) > v_from
        ),
        'uptime', (
          select jsonb_agg(jsonb_build_object('date', dd.d, 'status', coalesce(w.worst, 'operational'), 'downMinutes', coalesce(w.down, 0)) order by dd.d)
          from (select (current_date - n)::date as d from generate_series(0, v_days - 1) n) dd
          cross join lateral (
            select (array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], dh."status"::text))] as worst,
              (coalesce(sum(extract(epoch from (
                least(coalesce(dh."ended_at", now()), (dd.d + 1)::timestamp at time zone 'UTC')
                - greatest(dh."started_at", dd.d::timestamp at time zone 'UTC')
              ))) filter (where dh."status" in ('partial_outage', 'major_outage')), 0) / 60)::integer as down
            from "better_supabase"."incident_status_component_history" dh
            where dh."component_id" = pc."id"
              and dh."started_at" < (dd.d + 1)::timestamp at time zone 'UTC'
              and coalesce(dh."ended_at", now()) > dd.d::timestamp at time zone 'UTC'
          ) w
        )
      ) order by pc."position", pc."name"), '[]'::jsonb)
      from "better_supabase"."incident_status_components" pc
      where pc."tenant_id" = v_page."tenant_id" and pc."public"
    ),
    'incidents', (
      select coalesce(jsonb_agg(jsonb_build_object(
      'id', pi0."id",
      'title', pi0."title",
      'severity', pi0."severity",
      'status', pi0."status",
      'startedAt', pi0."started_at",
      'resolvedAt', pi0."resolved_at",
      'components', (
        select coalesce(jsonb_agg(jsonb_build_object('id', pc."id", 'name', pc."name", 'impact', pi."impact") order by pc."position", pc."name"), '[]'::jsonb)
        from "better_supabase"."incident_impacts" pi join "better_supabase"."incident_status_components" pc on pc."id" = pi."component_id"
        where pi."incident_id" = pi0."id" and pc."public"
      ),
      'updates', (
        select coalesce(jsonb_agg(jsonb_build_object('status', pu."status", 'body', pu."body", 'createdAt', pu."created_at") order by pu."created_at" desc), '[]'::jsonb)
        from "better_supabase"."incident_updates" pu
        where pu."incident_id" = pi0."id" and pu."public"
      ),
      'postmortem', (
        select jsonb_build_object('summary', pp."summary", 'publishedAt', pp."published_at")
        from "better_supabase"."incident_postmortems" pp
        where pp."incident_id" = pi0."id" and pp."status" = 'published'
      )
    ) order by pi0."started_at" desc), '[]'::jsonb)
      from "better_supabase"."incidents" pi0
      where pi0."tenant_id" = v_page."tenant_id" and pi0."public"
        and (pi0."resolved_at" is null or pi0."resolved_at" >= v_from)
    )
  );
end;
$$;
revoke all on function "better_supabase"."public_status_page"(text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."public_status_page"(text, integer) to anon, authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."incident_status_components" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_status_components" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_status_components" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_status_components" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_status_component_history" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_status_component_history" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_status_component_history" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_status_component_history" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incidents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incidents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incidents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incidents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_updates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_updates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_updates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_updates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_impacts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_impacts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_impacts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_impacts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_postmortems" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_postmortems" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_postmortems" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_postmortems" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_regulatory_profiles" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_regulatory_profiles" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_regulatory_profiles" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_regulatory_profiles" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_regulatory_filings" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_regulatory_filings" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_regulatory_filings" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_regulatory_filings" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_status_pages" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_status_pages" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_status_pages" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_status_pages" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index if not exists "incident_regulatory_filings_tenant_id_idx" on "better_supabase"."incident_regulatory_filings" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."incident_status_components"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incidents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incident_postmortems"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incident_regulatory_profiles"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incident_status_pages"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_127_incidents.sql
-- better-supabase module: incidents
-- @bsb-block-data incidents
-- @bsb-hash sha256:f6fcc5899b31cc05cb008985cc56ce9548a5a99291841b96bc19c924850bc989
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('incidents', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_127_incidents.sql
-- better-supabase module: incidents
-- @bsb-block incidents@4 managed
-- @bsb-hash sha256:65355385e8c7fb383c525eb14d6f32ed98bdbe4909d25b0ba0ef3934a56669dd
-- Incidents with a severity, a status timeline of updates, the components they affect and a postmortem, plus a public status page: component status, public incident updates and uptime history, readable anonymously through one function that returns only the fields marked public.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Incidents: severity, a status timeline, affected components, postmortems,
-- and a public status page read through one narrow function.

-- The services a status page reports on. status follows the worst impact of
-- the open incidents on the component; nothing else writes it.
create table "better_supabase"."incident_status_components" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "name" text not null constraint bsb_incident_status_components_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_incident_status_components_description_check check ("description" is null or length("description") <= 2000),
  "group_name" text constraint bsb_incident_status_components_group_name_check check ("group_name" is null or length("group_name") <= 100),
  -- Whether the component shows on the public status page.
  "public" boolean not null default true,
  "status" text not null default 'operational' constraint bsb_incident_status_components_status_check check ("status" in ('operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage')),
  "position" integer not null default 0,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "id")
);
create index "incident_status_components_tenant_idx" on "better_supabase"."incident_status_components" ("org_id", "position");
alter table "better_supabase"."incident_status_components" enable row level security;
revoke all on "better_supabase"."incident_status_components" from public, anon, authenticated;
grant select on "better_supabase"."incident_status_components" to authenticated;
grant all on "better_supabase"."incident_status_components" to service_role;
create policy bsb_incident_status_components_read on "better_supabase"."incident_status_components"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One row per status a component held, for the uptime history.
create table "better_supabase"."incident_status_component_history" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "component_id" uuid not null,
  "status" text not null constraint bsb_incident_status_component_history_status_check check ("status" in ('operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage')),
  "started_at" timestamptz not null default now(),
  "ended_at" timestamptz,
  constraint bsb_incident_status_component_history_check check ("ended_at" is null or "ended_at" >= "started_at"),
  foreign key ("org_id", "component_id") references "better_supabase"."incident_status_components" ("org_id", "id") on delete cascade
);
create index "incident_status_component_history_component_idx" on "better_supabase"."incident_status_component_history" ("org_id", "component_id", "started_at");
create unique index "incident_status_component_history_open_idx" on "better_supabase"."incident_status_component_history" ("component_id") where "ended_at" is null;
alter table "better_supabase"."incident_status_component_history" enable row level security;
revoke all on "better_supabase"."incident_status_component_history" from public, anon, authenticated;
grant select on "better_supabase"."incident_status_component_history" to authenticated;
grant all on "better_supabase"."incident_status_component_history" to service_role;
create policy bsb_incident_status_component_history_read on "better_supabase"."incident_status_component_history"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

create table "better_supabase"."incidents" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "title" text not null constraint bsb_incidents_title_check check (length("title") >= 1 and length("title") <= 200),
  -- Internal detail; the public status page never shows it.
  "description" text constraint bsb_incidents_description_check check ("description" is null or length("description") <= 10000),
  "severity" text not null default 'sev3' constraint bsb_incidents_severity_check check ("severity" in ('sev1', 'sev2', 'sev3', 'sev4')),
  "status" text not null default 'investigating' constraint bsb_incidents_status_check check ("status" in ('investigating', 'identified', 'monitoring', 'resolved')),
  -- Whether the incident, its public updates and its published postmortem
  -- summary show on the public status page.
  "public" boolean not null default false,
  "commander_id" uuid,
  "started_at" timestamptz not null default now(),
  "resolved_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_incidents_check check (("status" = 'resolved') = ("resolved_at" is not null)),
  unique ("org_id", "id")
);
create index "incidents_tenant_idx" on "better_supabase"."incidents" ("org_id", "started_at" desc, "id" desc);
create index "incidents_open_idx" on "better_supabase"."incidents" ("org_id") where "status" <> 'resolved';
create index "incidents_commander_idx" on "better_supabase"."incidents" ("org_id", "commander_id") where "commander_id" is not null;
alter table "better_supabase"."incidents" enable row level security;
revoke all on "better_supabase"."incidents" from public, anon, authenticated;
grant select on "better_supabase"."incidents" to authenticated;
grant all on "better_supabase"."incidents" to service_role;
create policy bsb_incidents_read on "better_supabase"."incidents"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- The status timeline: each update sets the incident's status.
create table "better_supabase"."incident_updates" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "incident_id" uuid not null,
  "status" text not null constraint bsb_incident_updates_status_check check ("status" in ('investigating', 'identified', 'monitoring', 'resolved')),
  "body" text not null constraint bsb_incident_updates_body_check check (length("body") >= 1 and length("body") <= 10000),
  "public" boolean not null default false,
  "author_id" uuid,
  -- clock_timestamp keeps the timeline in order when one transaction posts
  -- several updates.
  "created_at" timestamptz not null default clock_timestamp(),
  foreign key ("org_id", "incident_id") references "better_supabase"."incidents" ("org_id", "id") on delete cascade
);
create index "incident_updates_parent_idx" on "better_supabase"."incident_updates" ("org_id", "incident_id", "created_at");
create index "incident_updates_parent_lookup_idx" on "better_supabase"."incident_updates" ("incident_id", "created_at");
alter table "better_supabase"."incident_updates" enable row level security;
revoke all on "better_supabase"."incident_updates" from public, anon, authenticated;
grant select on "better_supabase"."incident_updates" to authenticated;
grant all on "better_supabase"."incident_updates" to service_role;
create policy bsb_incident_updates_read on "better_supabase"."incident_updates"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

create table "better_supabase"."incident_impacts" (
  "org_id" uuid not null,
  "incident_id" uuid not null,
  "component_id" uuid not null,
  "impact" text not null constraint bsb_incident_impacts_impact_check check ("impact" in ('maintenance', 'degraded', 'partial_outage', 'major_outage')),
  primary key ("incident_id", "component_id"),
  foreign key ("org_id", "incident_id") references "better_supabase"."incidents" ("org_id", "id") on delete cascade,
  foreign key ("org_id", "component_id") references "better_supabase"."incident_status_components" ("org_id", "id") on delete cascade
);
create index "incident_impacts_parent_idx" on "better_supabase"."incident_impacts" ("org_id", "incident_id");
create index "incident_impacts_component_idx" on "better_supabase"."incident_impacts" ("org_id", "component_id");
alter table "better_supabase"."incident_impacts" enable row level security;
revoke all on "better_supabase"."incident_impacts" from public, anon, authenticated;
grant select on "better_supabase"."incident_impacts" to authenticated;
grant all on "better_supabase"."incident_impacts" to service_role;
create policy bsb_incident_impacts_read on "better_supabase"."incident_impacts"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

create table "better_supabase"."incident_postmortems" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "incident_id" uuid not null unique,
  -- The only postmortem field a public incident's status page shows.
  "summary" text constraint bsb_incident_postmortems_summary_check check ("summary" is null or length("summary") <= 4000),
  "impact" text constraint bsb_incident_postmortems_impact_check check ("impact" is null or length("impact") <= 10000),
  "root_cause" text constraint bsb_incident_postmortems_root_cause_check check ("root_cause" is null or length("root_cause") <= 10000),
  "resolution" text constraint bsb_incident_postmortems_resolution_check check ("resolution" is null or length("resolution") <= 10000),
  "status" text not null default 'draft' constraint bsb_incident_postmortems_status_check check ("status" in ('draft', 'published')),
  "published_at" timestamptz,
  "author_id" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("org_id", "incident_id") references "better_supabase"."incidents" ("org_id", "id") on delete cascade
);
create index "incident_postmortems_tenant_idx" on "better_supabase"."incident_postmortems" ("org_id", "incident_id");
alter table "better_supabase"."incident_postmortems" enable row level security;
revoke all on "better_supabase"."incident_postmortems" from public, anon, authenticated;
grant select on "better_supabase"."incident_postmortems" to authenticated;
grant all on "better_supabase"."incident_postmortems" to service_role;
create policy bsb_incident_postmortems_read on "better_supabase"."incident_postmortems"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One status page per organization. Anonymous visitors read it only through
-- public_status_page(slug), never through these tables.
create table "better_supabase"."incident_status_pages" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null unique,
  "slug" text not null unique constraint bsb_incident_status_pages_slug_check check ("slug" ~ '^[a-z0-9][a-z0-9-]{1,62}$'),
  "title" text not null constraint bsb_incident_status_pages_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_incident_status_pages_description_check check ("description" is null or length("description") <= 2000),
  "published" boolean not null default false,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."incident_status_pages" enable row level security;
revoke all on "better_supabase"."incident_status_pages" from public, anon, authenticated;
grant select on "better_supabase"."incident_status_pages" to authenticated;
grant all on "better_supabase"."incident_status_pages" to service_role;
create policy bsb_incident_status_pages_read on "better_supabase"."incident_status_pages"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- The regulatory reporting profile of an incident: which regimes apply, when
-- the organization became aware, and the facts that move a deadline.
create table "better_supabase"."incident_regulatory_profiles" (
  "incident_id" uuid primary key references "better_supabase"."incidents" ("id") on delete cascade,
  "org_id" uuid not null,
  "regimes" text[] not null default '{}' constraint bsb_incident_regulatory_profiles_regimes_check check ("regimes" <@ array['nis2', 'dora', 'cra']),
  "aware_at" timestamptz not null,
  "classification" text constraint bsb_incident_regulatory_profiles_classification_check check ("classification" is null or "classification" in ('major', 'non_major')),
  "classified_at" timestamptz,
  "significant" boolean not null default false,
  "actively_exploited" boolean not null default false,
  "measure_available_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create index "incident_regulatory_profiles_tenant_idx" on "better_supabase"."incident_regulatory_profiles" ("org_id");
alter table "better_supabase"."incident_regulatory_profiles" enable row level security;
revoke all on "better_supabase"."incident_regulatory_profiles" from public, anon, authenticated;
grant select on "better_supabase"."incident_regulatory_profiles" to authenticated;
grant all on "better_supabase"."incident_regulatory_profiles" to service_role;
create policy bsb_incident_regulatory_profiles_read on "better_supabase"."incident_regulatory_profiles"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- One row per deadline. A submission fills submitted_at and the reference the
-- authority gave; reminder_id is the reminder that warns the commander.
create table "better_supabase"."incident_regulatory_filings" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "incident_id" uuid not null references "better_supabase"."incidents" ("id") on delete cascade,
  "regime" text not null constraint bsb_incident_regulatory_filings_regime_check check ("regime" in ('nis2', 'dora', 'cra')),
  "stage" text not null constraint bsb_incident_regulatory_filings_stage_check check ("stage" in ('early_warning', 'notification', 'initial', 'intermediate', 'final')),
  "due_at" timestamptz,
  "reminder_id" uuid,
  "submitted_at" timestamptz,
  "submitted_by" uuid,
  "reference" text constraint bsb_incident_regulatory_filings_reference_check check ("reference" is null or length("reference") <= 200),
  "notes" text constraint bsb_incident_regulatory_filings_notes_check check ("notes" is null or length("notes") <= 5000),
  "created_at" timestamptz not null default now(),
  unique ("incident_id", "regime", "stage")
);
create index "incident_regulatory_filings_tenant_idx" on "better_supabase"."incident_regulatory_filings" ("org_id", "due_at") where "submitted_at" is null;
alter table "better_supabase"."incident_regulatory_filings" enable row level security;
revoke all on "better_supabase"."incident_regulatory_filings" from public, anon, authenticated;
grant select on "better_supabase"."incident_regulatory_filings" to authenticated;
grant all on "better_supabase"."incident_regulatory_filings" to service_role;
create policy bsb_incident_regulatory_filings_read on "better_supabase"."incident_regulatory_filings"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))));

-- Sets each component's status to the worst impact of the open incidents on
-- it, and keeps the uptime history in step.
create or replace function "better_supabase"."incident_refresh_components"(component_ids uuid[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_component "better_supabase"."incident_status_components"%rowtype;
  v_status text;
begin
  for v_component in
    select * from "better_supabase"."incident_status_components" x where x."id" = any(incident_refresh_components.component_ids) for update
  loop
    select coalesce(
      (array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], im."impact"))],
      'operational'
    ) into v_status
    from "better_supabase"."incident_impacts" im
    join "better_supabase"."incidents" ii on ii."id" = im."incident_id"
    where im."component_id" = v_component."id" and ii."status" <> 'resolved';
    continue when v_status = v_component."status";
    update "better_supabase"."incident_status_components" x set "status" = v_status, "updated_at" = now()
      where x."id" = v_component."id";
    update "better_supabase"."incident_status_component_history" x set "ended_at" = now()
      where x."component_id" = v_component."id" and x."ended_at" is null;
    insert into "better_supabase"."incident_status_component_history" ("org_id", "component_id", "status")
    values (v_component."org_id", v_component."id", v_status);
    null;
  end loop;
end;
$$;
revoke execute on function "better_supabase"."incident_refresh_components"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."incident_refresh_components"(uuid[]) to service_role;

-- Replaces an incident's impacts with [{ componentId, impact }] and refreshes
-- the components it touched before and after.
create or replace function "better_supabase"."incident_apply_impacts"(incident_id uuid, impacts jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_before uuid[];
  v_item jsonb;
  v_component uuid;
begin
  select * into v_row from "better_supabase"."incidents" x where x."id" = incident_apply_impacts.incident_id;
  if jsonb_typeof(coalesce(incident_apply_impacts.impacts, '[]'::jsonb)) <> 'array' then
    raise exception 'impacts must be an array' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(array_agg(x."component_id"), '{}') into v_before
    from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id";
  delete from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id";
  for v_item in select value from jsonb_array_elements(coalesce(incident_apply_impacts.impacts, '[]'::jsonb))
  loop
    v_component := nullif(v_item ->> 'componentId', '')::uuid;
    if not exists (
      select 1 from "better_supabase"."incident_status_components" x where x."id" = v_component and x."org_id" = v_row."org_id"
    ) then
      raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
    end if;
    if coalesce(v_item ->> 'impact', '') not in ('maintenance', 'degraded', 'partial_outage', 'major_outage') then
      raise exception 'impact must be degraded, partial_outage, major_outage or maintenance' using errcode = '22023', hint = 'INCIDENTS_INVALID';
    end if;
    insert into "better_supabase"."incident_impacts" ("org_id", "incident_id", "component_id", "impact")
    values (v_row."org_id", v_row."id", v_component, v_item ->> 'impact')
    on conflict ("incident_id", "component_id") do update set "impact" = excluded."impact";
  end loop;
  perform "better_supabase"."incident_refresh_components"(
    v_before || array(select x."component_id" from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id")
  );
end;
$$;
revoke execute on function "better_supabase"."incident_apply_impacts"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."incident_apply_impacts"(uuid, jsonb) to service_role;

-- Creates a component by name, or changes one (component_id).
create or replace function "better_supabase"."upsert_status_component"(tenant uuid, name text, description text default null, group_name text default null, is_public boolean default true, sort_position integer default 0, component_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incident_status_components"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_status_component.tenant, 'incidents.manage'), false)) then
    raise exception 'not allowed to manage status components' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if nullif(trim(upsert_status_component.name), '') is null then
    raise exception 'a component needs a name' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if upsert_status_component.component_id is null then
    insert into "better_supabase"."incident_status_components" ("org_id", "name", "description", "group_name", "public", "position")
    values (upsert_status_component.tenant, trim(upsert_status_component.name), upsert_status_component.description,
      nullif(trim(upsert_status_component.group_name), ''), coalesce(upsert_status_component.is_public, true), coalesce(upsert_status_component.sort_position, 0))
    returning * into v_row;
    insert into "better_supabase"."incident_status_component_history" ("org_id", "component_id", "status")
    values (v_row."org_id", v_row."id", v_row."status");
  else
    update "better_supabase"."incident_status_components" x set "name" = trim(upsert_status_component.name), "description" = upsert_status_component.description,
      "group_name" = nullif(trim(upsert_status_component.group_name), ''), "public" = coalesce(upsert_status_component.is_public, true),
      "position" = coalesce(upsert_status_component.sort_position, 0), "updated_at" = now()
      where x."id" = upsert_status_component.component_id and x."org_id" = upsert_status_component.tenant
      returning * into v_row;
    if not found then
      raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'name', v_row."name", 'description', v_row."description", 'group', v_row."group_name", 'public', v_row."public", 'status', v_row."status", 'position', v_row."position", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_status_component"(uuid, text, text, text, boolean, integer, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_status_component"(uuid, text, text, text, boolean, integer, uuid) to authenticated, service_role;

create or replace function "better_supabase"."delete_status_component"(component_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incident_status_components"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incident_status_components" x where x."id" = delete_status_component.component_id;
  if not found then
    raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'incidents.read'), false)) then
    raise exception 'status component not found' using errcode = 'P0002', hint = 'STATUS_COMPONENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'incidents.manage'), false)) then
    raise exception 'not allowed to manage status components' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  delete from "better_supabase"."incident_status_components" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'deleted', true);
end;
$$;
revoke execute on function "better_supabase"."delete_status_component"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_status_component"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_status_components"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'description', x."description", 'group', x."group_name", 'public', x."public", 'status', x."status", 'position', x."position", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."position", x."name"), '[]'::jsonb)
  from "better_supabase"."incident_status_components" x
  where x."org_id" = list_status_components.tenant
$$;
revoke execute on function "better_supabase"."list_status_components"(uuid) from public, anon;
grant execute on function "better_supabase"."list_status_components"(uuid) to authenticated, service_role;

-- Opens an incident. attrs: title (required), description, severity (sev1
-- to sev4, default sev3), public, commanderId, message (the first timeline
-- update) and impacts ([{ componentId, impact }]).

create or replace function "better_supabase"."open_incident"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_claims text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_incident.tenant, 'incidents.write'), false)) then
    raise exception 'not allowed to open incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(open_incident.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if nullif(trim(open_incident.attrs ->> 'title'), '') is null then
    raise exception 'an incident needs a title' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if coalesce(open_incident.attrs ->> 'severity', 'sev3') not in ('sev1', 'sev2', 'sev3', 'sev4') then
    raise exception 'severity must be sev1, sev2, sev3 or sev4' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if open_incident.attrs ? 'commanderId' and open_incident.attrs ->> 'commanderId' is not null
    and not exists (select 1 from "better_supabase"."memberships" mm where mm."org_id" = open_incident.tenant and mm."user_id" = (open_incident.attrs ->> 'commanderId')::uuid) then
    raise exception 'the commander must be a member of the organization' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "better_supabase"."incidents" ("org_id", "title", "description", "severity", "public", "commander_id", "created_by")
  values (open_incident.tenant, trim(open_incident.attrs ->> 'title'), open_incident.attrs ->> 'description',
    coalesce(open_incident.attrs ->> 'severity', 'sev3'), coalesce((open_incident.attrs ->> 'public')::boolean, false),
    (open_incident.attrs ->> 'commanderId')::uuid, auth.uid())
  returning * into v_row;
  if nullif(trim(open_incident.attrs ->> 'message'), '') is not null then
    insert into "better_supabase"."incident_updates" ("org_id", "incident_id", "status", "body", "public", "author_id")
    values (v_row."org_id", v_row."id", v_row."status", trim(open_incident.attrs ->> 'message'), v_row."public", auth.uid());
  end if;
  perform "better_supabase"."incident_apply_impacts"(v_row."id", open_incident.attrs -> 'impacts');
  null;
  if v_row."commander_id" is not null and v_row."commander_id" is distinct from auth.uid() then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."open_incident"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."open_incident"(uuid, jsonb) to authenticated, service_role;

-- Changes an incident. attrs: title, description, severity, public and
-- commanderId; a key left out keeps its value. The status moves only
-- through post_incident_update.

create or replace function "better_supabase"."update_incident"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = update_incident.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(update_incident.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ? 'title' and nullif(trim(update_incident.attrs ->> 'title'), '') is null then
    raise exception 'an incident needs a title' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ? 'severity' and coalesce(update_incident.attrs ->> 'severity', '') not in ('sev1', 'sev2', 'sev3', 'sev4') then
    raise exception 'severity must be sev1, sev2, sev3 or sev4' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if update_incident.attrs ->> 'commanderId' is not null
    and not exists (select 1 from "better_supabase"."memberships" mm where mm."org_id" = v_row."org_id" and mm."user_id" = (update_incident.attrs ->> 'commanderId')::uuid) then
    raise exception 'the commander must be a member of the organization' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  update "better_supabase"."incidents" x set
    "title" = case when update_incident.attrs ? 'title' then trim(update_incident.attrs ->> 'title') else x."title" end,
    "description" = case when update_incident.attrs ? 'description' then update_incident.attrs ->> 'description' else x."description" end,
    "severity" = case when update_incident.attrs ? 'severity' then update_incident.attrs ->> 'severity' else x."severity" end,
    "public" = case when update_incident.attrs ? 'public' then coalesce((update_incident.attrs ->> 'public')::boolean, false) else x."public" end,
    "commander_id" = case when update_incident.attrs ? 'commanderId' then (update_incident.attrs ->> 'commanderId')::uuid else x."commander_id" end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."update_incident"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_incident"(uuid, jsonb) to authenticated, service_role;

-- Adds a timeline update and moves the incident to its status (null keeps
-- the current one). is_public defaults to the incident's own flag; a public
-- update on a private incident still stays off the status page.
create or replace function "better_supabase"."post_incident_update"(incident_id uuid, status text, body text, is_public boolean default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_from text;
  v_update "better_supabase"."incident_updates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = post_incident_update.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'incidents.write'), false)) then
    raise exception 'not allowed to update incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if post_incident_update.status is not null and post_incident_update.status not in ('investigating', 'identified', 'monitoring', 'resolved') then
    raise exception 'status must be investigating, identified, monitoring or resolved' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if nullif(trim(post_incident_update.body), '') is null then
    raise exception 'an update needs a body' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_from := v_row."status";
  update "better_supabase"."incidents" x set
    "status" = coalesce(post_incident_update.status, x."status"),
    "resolved_at" = case
      when coalesce(post_incident_update.status, x."status") <> 'resolved' then null
      else coalesce(x."resolved_at", now())
    end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  insert into "better_supabase"."incident_updates" ("org_id", "incident_id", "status", "body", "public", "author_id")
  values (v_row."org_id", v_row."id", v_row."status", trim(post_incident_update.body),
    coalesce(post_incident_update.is_public, v_row."public"), auth.uid())
  returning * into v_update;
  if v_from is distinct from v_row."status" then
    perform "better_supabase"."incident_refresh_components"(
      array(select x."component_id" from "better_supabase"."incident_impacts" x where x."incident_id" = v_row."id")
    );
  end if;
  null;
  if v_row."status" = 'resolved' and v_from <> 'resolved' then
    null;
  end if;
  return jsonb_build_object('id', v_update."id", 'incidentId', v_update."incident_id", 'status', v_update."status", 'body', v_update."body", 'public', v_update."public", 'authorId', v_update."author_id", 'createdAt', v_update."created_at");
end;
$$;
revoke execute on function "better_supabase"."post_incident_update"(uuid, text, text, boolean) from public, anon;
grant execute on function "better_supabase"."post_incident_update"(uuid, text, text, boolean) to authenticated, service_role;

create or replace function "better_supabase"."set_incident_impacts"(incident_id uuid, impacts jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
begin
  select * into v_row from "better_supabase"."incidents" x where x."id" = set_incident_impacts.incident_id for update;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change incidents' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  perform "better_supabase"."incident_apply_impacts"(v_row."id", set_incident_impacts.impacts);
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'title', v_row."title", 'description', v_row."description", 'severity', v_row."severity", 'status', v_row."status", 'public', v_row."public", 'commanderId', v_row."commander_id", 'startedAt', v_row."started_at", 'resolvedAt', v_row."resolved_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."set_incident_impacts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_incident_impacts"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_incident"(incident_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) || jsonb_build_object(
    'updates', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'incidentId', y."incident_id", 'status', y."status", 'body', y."body", 'public', y."public", 'authorId', y."author_id", 'createdAt', y."created_at") order by y."created_at", y."id"), '[]'::jsonb) from "better_supabase"."incident_updates" y where y."incident_id" = x."id"),
    'postmortem', (select jsonb_build_object('id', z."id", 'incidentId', z."incident_id", 'summary', z."summary", 'impact', z."impact", 'rootCause', z."root_cause", 'resolution', z."resolution", 'actions', '[]'::jsonb, 'status', z."status", 'publishedAt', z."published_at", 'authorId', z."author_id", 'createdAt', z."created_at", 'updatedAt', z."updated_at") from "better_supabase"."incident_postmortems" z where z."incident_id" = x."id")
  )
  from "better_supabase"."incidents" x
  where x."id" = get_incident.incident_id
$$;
revoke execute on function "better_supabase"."get_incident"(uuid) from public, anon;
grant execute on function "better_supabase"."get_incident"(uuid) to authenticated, service_role;

-- The incidents, newest first. status: open, resolved or null for both;
-- before and before_id: the startedAt and id of the last row of the previous
-- page.

create or replace function "better_supabase"."list_incidents"(tenant uuid, status text default null, severity text default null, component_id uuid default null, before timestamptz default null, before_id uuid default null, page_size integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(row_json order by started desc, id desc), '[]'::jsonb)
  from (
    select jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as row_json, x."started_at" as started, x."id" as id
    from "better_supabase"."incidents" x
    where x."org_id" = list_incidents.tenant
      and (list_incidents.status is null
        or (list_incidents.status = 'open' and x."status" <> 'resolved')
        or (list_incidents.status = 'resolved' and x."status" = 'resolved'))
      and (list_incidents.severity is null or x."severity" = list_incidents.severity)
      and (list_incidents.component_id is null or exists (
        select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and y."component_id" = list_incidents.component_id
      ))
      and (list_incidents.before is null or (x."started_at", x."id") < (list_incidents.before, coalesce(list_incidents.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."started_at" desc, x."id" desc
    limit least(greatest(coalesce(list_incidents.page_size, 50), 1), 200)
  ) page
$$;
revoke execute on function "better_supabase"."list_incidents"(uuid, text, text, uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_incidents"(uuid, text, text, uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- The incidents as a keyset page (ADR 0749, 0949), newest first. filters is {
-- status, severity, componentId (each a value or a list of them), search
-- (title), sort, direction, facet, count, limit, after, paged, total,
-- totalCap }. Runs with the caller's rights, as list_incidents does.
create or replace function "better_supabase"."page_incidents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_incidents.filters, '{}'::jsonb);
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
  if jsonb_typeof(v_filters) <> 'object' then
    raise exception 'filters must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'componentId') = 'array' then v_filters -> 'componentId'
          when jsonb_typeof(v_filters -> 'componentId') in ('string', 'number') then jsonb_build_array(v_filters -> 'componentId')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'componentId must be a uuid' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'severity') then
      raise exception 'facet is one of status, severity' using errcode = '22023', hint = 'INCIDENTS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'severity' then (x."severity")::text end) as v
      from "better_supabase"."incidents" x
      where x."org_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "better_supabase"."incidents" x
      where x."org_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startedAt', 'severity') then
    raise exception 'sort is one of startedAt, severity' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."org_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."org_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."org_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."org_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'severity' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."severity")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."org_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."severity" >= (v_after ->> 0)::text
          and (
            (x."severity" > (v_after ->> 0)::text)
            or (x."severity" = (v_after ->> 0)::text and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."severity" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'severity' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'severity', x."severity", 'status', x."status", 'public', x."public", 'commanderId', x."commander_id", 'startedAt', x."started_at", 'resolvedAt', x."resolved_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'impacts', (select coalesce(jsonb_agg(jsonb_build_object('componentId', im."component_id", 'name', ic."name", 'impact', im."impact") order by ic."position", ic."name"), '[]'::jsonb) from "better_supabase"."incident_impacts" im join "better_supabase"."incident_status_components" ic on ic."id" = im."component_id" where im."incident_id" = x."id")) as j, jsonb_build_array((x."severity")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."incidents" x
      where x."org_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."severity", x."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."severity" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."incidents" x
      where x."org_id" = page_incidents.tenant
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
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (x."severity")::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      ) or exists (select 1 from "better_supabase"."incident_impacts" y where y."incident_id" = x."id" and (
      not (
        v_filters -> 'componentId' is not null
        and jsonb_typeof(v_filters -> 'componentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'componentId') = 'array'
          and jsonb_array_length(v_filters -> 'componentId') = 0
        )
      )
      or y."component_id" = any((case
        when jsonb_typeof(v_filters -> 'componentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'componentId'))
        else array[v_filters ->> 'componentId']
      end)::uuid[])
    )))
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_incidents"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_incidents"(uuid, jsonb) to authenticated, service_role;

-- Writes the incident's postmortem. attrs: summary, impact, rootCause,
-- resolution; a key left out keeps its value. Action items are tasks:
-- create_incident_postmortem_action writes them.
create or replace function "better_supabase"."upsert_incident_postmortem"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_post "better_supabase"."incident_postmortems"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = upsert_incident_postmortem.incident_id;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'incidents.write'), false)) then
    raise exception 'not allowed to write postmortems' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_incident_postmortem.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if upsert_incident_postmortem.attrs ? 'actionItems' then
    raise exception 'actionItems was removed: create_incident_postmortem_action writes action items as tasks' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "better_supabase"."incident_postmortems" ("org_id", "incident_id", "author_id")
  values (v_row."org_id", v_row."id", auth.uid())
  on conflict ("incident_id") do nothing;
  update "better_supabase"."incident_postmortems" x set
    "summary" = case when upsert_incident_postmortem.attrs ? 'summary' then upsert_incident_postmortem.attrs ->> 'summary' else x."summary" end,
    "impact" = case when upsert_incident_postmortem.attrs ? 'impact' then upsert_incident_postmortem.attrs ->> 'impact' else x."impact" end,
    "root_cause" = case when upsert_incident_postmortem.attrs ? 'rootCause' then upsert_incident_postmortem.attrs ->> 'rootCause' else x."root_cause" end,
    "resolution" = case when upsert_incident_postmortem.attrs ? 'resolution' then upsert_incident_postmortem.attrs ->> 'resolution' else x."resolution" end,
    "updated_at" = now()
    where x."incident_id" = v_row."id"
    returning * into v_post;
  return jsonb_build_object('id', v_post."id", 'incidentId', v_post."incident_id", 'summary', v_post."summary", 'impact', v_post."impact", 'rootCause', v_post."root_cause", 'resolution', v_post."resolution", 'actions', '[]'::jsonb, 'status', v_post."status", 'publishedAt', v_post."published_at", 'authorId', v_post."author_id", 'createdAt', v_post."created_at", 'updatedAt', v_post."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_incident_postmortem"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_incident_postmortem"(uuid, jsonb) to authenticated, service_role;

-- Publishes a resolved incident's postmortem. A public incident's status page
-- then shows its summary.
create or replace function "better_supabase"."publish_incident_postmortem"(incident_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incidents"%rowtype;
  v_post "better_supabase"."incident_postmortems"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incidents" x where x."id" = publish_incident_postmortem.incident_id;
  if not found then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'incidents.manage'), false)) then
    raise exception 'not allowed to publish postmortems' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if v_row."status" <> 'resolved' then
    raise exception 'only a resolved incident''s postmortem can be published' using errcode = '55000', hint = 'INCIDENT_NOT_RESOLVED';
  end if;
  update "better_supabase"."incident_postmortems" x set "status" = 'published', "published_at" = coalesce(x."published_at", now()), "updated_at" = now()
    where x."incident_id" = v_row."id"
    returning * into v_post;
  if not found then
    raise exception 'the incident has no postmortem' using errcode = 'P0002', hint = 'INCIDENT_POSTMORTEM_NOT_FOUND';
  end if;
  null;
  return jsonb_build_object('id', v_post."id", 'incidentId', v_post."incident_id", 'summary', v_post."summary", 'impact', v_post."impact", 'rootCause', v_post."root_cause", 'resolution', v_post."resolution", 'actions', '[]'::jsonb, 'status', v_post."status", 'publishedAt', v_post."published_at", 'authorId', v_post."author_id", 'createdAt', v_post."created_at", 'updatedAt', v_post."updated_at");
end;
$$;
revoke execute on function "better_supabase"."publish_incident_postmortem"(uuid) from public, anon;
grant execute on function "better_supabase"."publish_incident_postmortem"(uuid) to authenticated, service_role;
-- Plans the filings of an incident from its profile. NIS2 (Art. 23) applies
-- to a significant incident: early warning (24 hours), notification (72 hours)
-- and final report (one month after the notification). DORA (Art. 19) applies
-- to a major incident: initial notification (4 hours from classifying it as
-- major, at most 24 hours from awareness), intermediate report (72 hours after
-- the initial one) and final report (one month after the intermediate one).
-- CRA (Art. 14): early warning (24 hours) and notification (72 hours), then
-- the final report 14 days after a corrective measure is available for an
-- actively exploited vulnerability, or one month after the notification for a
-- severe incident. An unsubmitted filing whose regime no longer applies is
-- removed; submitted filings keep their dates.
create or replace function "better_supabase"."plan_incident_filings"(incident_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_inc "better_supabase"."incidents";
  v_p "better_supabase"."incident_regulatory_profiles";
  v_filing "better_supabase"."incident_regulatory_filings";
  v_plan jsonb := '[]'::jsonb;
  v_keys text[];
  v_due timestamptz;
  v_initial_due timestamptz;
  v_initial_sub timestamptz;
  v_inter_due timestamptz;
  v_inter_sub timestamptz;
  v_notice_sub timestamptz;
  v_cra_notice_sub timestamptz;
  v_el jsonb;
  v_user uuid;
  v_at timestamptz;
  v_reminder uuid;
begin
  select * into v_inc from "better_supabase"."incidents" x where x."id" = plan_incident_filings.incident_id;
  select * into v_p from "better_supabase"."incident_regulatory_profiles" x where x."incident_id" = plan_incident_filings.incident_id;
  if v_p."incident_id" is null then
    return;
  end if;
  v_user := coalesce(v_inc."commander_id", v_inc."created_by", auth.uid());
  if 'nis2' = any(v_p."regimes") and v_p."significant" then
    select x."submitted_at" into v_notice_sub from "better_supabase"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'nis2' and x."stage" = 'notification';
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'early_warning', 'due', v_p."aware_at" + interval '24 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'notification', 'due', v_p."aware_at" + interval '72 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'nis2', 'stage', 'final', 'due', coalesce(v_notice_sub, v_p."aware_at" + interval '72 hours') + interval '1 month'));
  end if;
  if 'dora' = any(v_p."regimes") and v_p."classification" = 'major' then
    v_initial_due := v_p."aware_at" + interval '24 hours';
    if v_p."classified_at" is not null then
      v_initial_due := least(v_initial_due, v_p."classified_at" + interval '4 hours');
    end if;
    select x."submitted_at" into v_initial_sub from "better_supabase"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'dora' and x."stage" = 'initial';
    v_inter_due := coalesce(v_initial_sub, v_initial_due) + interval '72 hours';
    select x."submitted_at" into v_inter_sub from "better_supabase"."incident_regulatory_filings" x
    where x."incident_id" = v_inc."id" and x."regime" = 'dora' and x."stage" = 'intermediate';
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'initial', 'due', v_initial_due))
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'intermediate', 'due', v_inter_due))
      || jsonb_build_array(jsonb_build_object('regime', 'dora', 'stage', 'final', 'due', coalesce(v_inter_sub, v_inter_due) + interval '1 month'));
  end if;
  if 'cra' = any(v_p."regimes") then
    v_plan := v_plan
      || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'early_warning', 'due', v_p."aware_at" + interval '24 hours'))
      || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'notification', 'due', v_p."aware_at" + interval '72 hours'));
    if not v_p."actively_exploited" then
      -- A severe incident: one month after the notification (Art. 14(4)(c)).
      select x."submitted_at" into v_cra_notice_sub from "better_supabase"."incident_regulatory_filings" x
      where x."incident_id" = v_inc."id" and x."regime" = 'cra' and x."stage" = 'notification';
      v_plan := v_plan || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'final', 'due', coalesce(v_cra_notice_sub, v_p."aware_at" + interval '72 hours') + interval '1 month'));
    elsif v_p."measure_available_at" is not null then
      -- An actively exploited vulnerability: 14 days after a corrective or
      -- mitigating measure is available (Art. 14(2)(c)).
      v_plan := v_plan || jsonb_build_array(jsonb_build_object('regime', 'cra', 'stage', 'final', 'due', v_p."measure_available_at" + interval '14 days'));
    end if;
  end if;
  select coalesce(array_agg(e ->> 'regime' || ':' || (e ->> 'stage')), '{}') into v_keys from jsonb_array_elements(v_plan) e;
  delete from "better_supabase"."incident_regulatory_filings" x
  where x."incident_id" = v_inc."id" and x."submitted_at" is null
    and not (x."regime" || ':' || x."stage" = any(v_keys));
  for v_el in select e from jsonb_array_elements(v_plan) e loop
    v_due := (v_el ->> 'due')::timestamptz;
    insert into "better_supabase"."incident_regulatory_filings" as fl ("org_id", "incident_id", "regime", "stage", "due_at")
    values (v_inc."org_id", v_inc."id", v_el ->> 'regime', v_el ->> 'stage', v_due)
    on conflict ("incident_id", "regime", "stage") do update set "due_at" = excluded."due_at"
    where fl."submitted_at" is null;
  end loop;
end;
$$;
revoke execute on function "better_supabase"."plan_incident_filings"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."plan_incident_filings"(uuid) to service_role;

-- Saves the regulatory reporting profile of an incident and plans its
-- filings. attrs: regimes (nis2, dora, cra), awareAt, classification (major or
-- non_major), classifiedAt, significant, activelyExploited and
-- measureAvailableAt; a key left out keeps its value. The first save needs
-- regimes and awareAt.
create or replace function "better_supabase"."upsert_incident_regulatory_profile"(incident_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_inc "better_supabase"."incidents";
  v_old "better_supabase"."incident_regulatory_profiles";
  v_row "better_supabase"."incident_regulatory_profiles";
  v_regimes text[];
  v_aware timestamptz;
  v_class text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_inc from "better_supabase"."incidents" x where x."id" = upsert_incident_regulatory_profile.incident_id;
  if v_inc."id" is null then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_inc."org_id", 'incidents.read'), false)) then
    raise exception 'incident not found' using errcode = 'P0002', hint = 'INCIDENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_inc."org_id", 'incidents.write'), false)) then
    raise exception 'not allowed to change the regulatory profile' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if upsert_incident_regulatory_profile.attrs is null or jsonb_typeof(upsert_incident_regulatory_profile.attrs) <> 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  select * into v_old from "better_supabase"."incident_regulatory_profiles" x where x."incident_id" = v_inc."id";
  if upsert_incident_regulatory_profile.attrs ? 'regimes' then
    select coalesce(array_agg(distinct e), '{}') into v_regimes
    from jsonb_array_elements_text(upsert_incident_regulatory_profile.attrs -> 'regimes') e;
  else
    v_regimes := v_old."regimes";
  end if;
  if v_regimes is null or not (v_regimes <@ array['nis2', 'dora', 'cra']) then
    raise exception 'regimes must list nis2, dora or cra' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_aware := coalesce((upsert_incident_regulatory_profile.attrs ->> 'awareAt')::timestamptz, v_old."aware_at");
  if v_aware is null then
    raise exception 'awareAt is required: when the organization became aware of the incident' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  v_class := case when upsert_incident_regulatory_profile.attrs ? 'classification' then upsert_incident_regulatory_profile.attrs ->> 'classification' else v_old."classification" end;
  if v_class is not null and v_class not in ('major', 'non_major') then
    raise exception 'classification must be major or non_major' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  insert into "better_supabase"."incident_regulatory_profiles" ("incident_id", "org_id", "regimes", "aware_at", "classification", "classified_at", "significant", "actively_exploited", "measure_available_at")
  values (v_inc."id", v_inc."org_id", v_regimes, v_aware, v_class,
    case when upsert_incident_regulatory_profile.attrs ? 'classifiedAt' then (upsert_incident_regulatory_profile.attrs ->> 'classifiedAt')::timestamptz else v_old."classified_at" end,
    coalesce((upsert_incident_regulatory_profile.attrs ->> 'significant')::boolean, v_old."significant", false),
    coalesce((upsert_incident_regulatory_profile.attrs ->> 'activelyExploited')::boolean, v_old."actively_exploited", false),
    case when upsert_incident_regulatory_profile.attrs ? 'measureAvailableAt' then (upsert_incident_regulatory_profile.attrs ->> 'measureAvailableAt')::timestamptz else v_old."measure_available_at" end)
  on conflict ("incident_id") do update set
    "regimes" = excluded."regimes", "aware_at" = excluded."aware_at", "classification" = excluded."classification",
    "classified_at" = excluded."classified_at", "significant" = excluded."significant",
    "actively_exploited" = excluded."actively_exploited", "measure_available_at" = excluded."measure_available_at",
    "updated_at" = now()
  returning * into v_row;
  perform "better_supabase"."plan_incident_filings"(v_inc."id");
  null;
  return jsonb_build_object('incidentId', v_row."incident_id", 'organizationId', v_row."org_id", 'regimes', to_jsonb(v_row."regimes"), 'awareAt', v_row."aware_at", 'classification', v_row."classification", 'classifiedAt', v_row."classified_at", 'significant', v_row."significant", 'activelyExploited', v_row."actively_exploited", 'measureAvailableAt', v_row."measure_available_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('filings', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'incidentId', y."incident_id", 'regime', y."regime", 'stage', y."stage", 'dueAt', y."due_at", 'submittedAt', y."submitted_at", 'submittedBy', y."submitted_by", 'reference', y."reference", 'notes', y."notes", 'createdAt', y."created_at") order by y."due_at" nulls last, y."regime", y."stage") from "better_supabase"."incident_regulatory_filings" y where y."incident_id" = v_row."incident_id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."upsert_incident_regulatory_profile"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_incident_regulatory_profile"(uuid, jsonb) to authenticated, service_role;

-- The regulatory profile of an incident with its filings, or null.
create or replace function "better_supabase"."get_incident_regulatory_profile"(incident_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('incidentId', x."incident_id", 'organizationId', x."org_id", 'regimes', to_jsonb(x."regimes"), 'awareAt', x."aware_at", 'classification', x."classification", 'classifiedAt', x."classified_at", 'significant', x."significant", 'activelyExploited', x."actively_exploited", 'measureAvailableAt', x."measure_available_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('filings', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'incidentId', y."incident_id", 'regime', y."regime", 'stage', y."stage", 'dueAt', y."due_at", 'submittedAt', y."submitted_at", 'submittedBy', y."submitted_by", 'reference', y."reference", 'notes', y."notes", 'createdAt', y."created_at") order by y."due_at" nulls last, y."regime", y."stage") from "better_supabase"."incident_regulatory_filings" y where y."incident_id" = x."incident_id"), '[]'::jsonb))
  from "better_supabase"."incident_regulatory_profiles" x
  where x."incident_id" = get_incident_regulatory_profile.incident_id
$$;
revoke execute on function "better_supabase"."get_incident_regulatory_profile"(uuid) from public, anon;
grant execute on function "better_supabase"."get_incident_regulatory_profile"(uuid) to authenticated, service_role;

-- The filings of an organization, the earliest deadline first. Without
-- pending, only the ones not submitted yet.
create or replace function "better_supabase"."list_incident_filings"(tenant uuid, pending boolean default true)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_incident_filings.tenant, 'incidents.read'), false)) then
    raise exception 'not allowed to read incident filings' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'incidentId', x."incident_id", 'regime', x."regime", 'stage', x."stage", 'dueAt', x."due_at", 'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by", 'reference', x."reference", 'notes', x."notes", 'createdAt', x."created_at") order by x."due_at" nulls last, x."id")
    from "better_supabase"."incident_regulatory_filings" x
    where x."org_id" = list_incident_filings.tenant
      and (coalesce(list_incident_filings.pending, true) is false or x."submitted_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_incident_filings"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_incident_filings"(uuid, boolean) to authenticated, service_role;

-- Records that a filing was submitted to the authority: when, by whom and the
-- reference the authority gave. A later stage's deadline then counts from it,
-- and the reminder for the filing is removed.
-- @bsb-human-only
create or replace function "better_supabase"."submit_incident_filing"(incident_id uuid, regime text, stage text, reference text default null, notes text default null, submitted_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."incident_regulatory_filings";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."incident_regulatory_filings" x
  where x."incident_id" = submit_incident_filing.incident_id and x."regime" = submit_incident_filing.regime and x."stage" = submit_incident_filing.stage
  for update;
  if v_row."id" is null then
    raise exception 'no such filing is planned for this incident' using errcode = 'P0002', hint = 'INCIDENT_FILING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'incidents.read'), false)) then
    raise exception 'no such filing is planned for this incident' using errcode = 'P0002', hint = 'INCIDENT_FILING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'incidents.write'), false)) then
    raise exception 'not allowed to record a filing' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if v_row."submitted_at" is not null then
    raise exception 'this filing was submitted already' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if length(submit_incident_filing.reference) > 200 or length(submit_incident_filing.notes) > 5000 then
    raise exception 'the reference holds at most 200 characters and the notes 5000' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  update "better_supabase"."incident_regulatory_filings" x
  set "submitted_at" = coalesce(submit_incident_filing.submitted_at, now()), "submitted_by" = auth.uid(),
    "reference" = nullif(trim(submit_incident_filing.reference), ''), "notes" = nullif(trim(submit_incident_filing.notes), '')
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase"."plan_incident_filings"(v_row."incident_id");
  select * into v_row from "better_supabase"."incident_regulatory_filings" x where x."id" = v_row."id";
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'incidentId', v_row."incident_id", 'regime', v_row."regime", 'stage', v_row."stage", 'dueAt', v_row."due_at", 'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by", 'reference', v_row."reference", 'notes', v_row."notes", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."submit_incident_filing"(uuid, text, text, text, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."submit_incident_filing"(uuid, text, text, text, text, timestamptz) to authenticated, service_role;

-- Creates or changes the organization's status page. A slug another
-- organization uses fails with STATUS_PAGE_SLUG_TAKEN.
create or replace function "better_supabase"."upsert_status_page"(tenant uuid, slug text, title text, description text default null, published boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."incident_status_pages"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_status_page.tenant, 'incidents.manage'), false)) then
    raise exception 'not allowed to manage the status page' using errcode = '42501', hint = 'INCIDENTS_FORBIDDEN';
  end if;
  if upsert_status_page.slug is null or upsert_status_page.slug !~ '^[a-z0-9][a-z0-9-]{1,62}$' then
    raise exception 'the slug takes 2 to 63 lowercase letters, digits and dashes' using errcode = '22023', hint = 'INCIDENTS_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."incident_status_pages" x where x."slug" = upsert_status_page.slug and x."org_id" <> upsert_status_page.tenant
  ) then
    raise exception 'another organization uses this slug' using errcode = '23505', hint = 'STATUS_PAGE_SLUG_TAKEN';
  end if;
  insert into "better_supabase"."incident_status_pages" ("org_id", "slug", "title", "description", "published")
  values (upsert_status_page.tenant, upsert_status_page.slug, trim(upsert_status_page.title), upsert_status_page.description, coalesce(upsert_status_page.published, false))
  on conflict ("org_id") do update
    set "slug" = excluded."slug", "title" = excluded."title", "description" = excluded."description",
      "published" = excluded."published", "updated_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'slug', v_row."slug", 'title', v_row."title", 'description', v_row."description", 'published', v_row."published", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_status_page"(uuid, text, text, text, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_status_page"(uuid, text, text, text, boolean) to authenticated, service_role;

create or replace function "better_supabase"."get_status_page"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'slug', x."slug", 'title', x."title", 'description', x."description", 'published', x."published", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."incident_status_pages" x where x."org_id" = get_status_page.tenant
$$;
revoke execute on function "better_supabase"."get_status_page"(uuid) from public, anon;
grant execute on function "better_supabase"."get_status_page"(uuid) to authenticated, service_role;

-- The public status page behind a slug, for anyone: null unless the page is
-- published. It returns the page title and description, the public
-- components with their status and daily uptime over days (1 to 90, default
-- 90), and the public incidents (open ones, and those resolved in the
-- window) with their public updates and published postmortem summary.
create or replace function "better_supabase"."public_status_page"(slug text, days integer default 90)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_page "better_supabase"."incident_status_pages"%rowtype;
  v_days integer := least(greatest(coalesce(public_status_page.days, 90), 1), 90);
  v_from timestamptz;
begin
  select * into v_page from "better_supabase"."incident_status_pages" x where x."slug" = public_status_page.slug and x."published";
  if not found then
    return null;
  end if;
  v_from := (current_date - (v_days - 1))::timestamp at time zone 'UTC';
  return jsonb_build_object(
    'slug', v_page."slug",
    'title', v_page."title",
    'description', v_page."description",
    'days', v_days,
    'status', (
      select coalesce((array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], sc."status"))], 'operational')
      from "better_supabase"."incident_status_components" sc
      where sc."org_id" = v_page."org_id" and sc."public"
    ),
    'components', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', pc."id",
        'name', pc."name",
        'description', pc."description",
        'group', pc."group_name",
        'status', pc."status",
        'uptimePercent', (
          select round(100 * (1 - coalesce(sum(extract(epoch from (
            least(coalesce(uh."ended_at", now()), now()) - greatest(uh."started_at", v_from)
          ))), 0) / greatest(extract(epoch from (now() - v_from)), 1))::numeric, 3)
          from "better_supabase"."incident_status_component_history" uh
          where uh."component_id" = pc."id"
            and uh."status" in ('partial_outage', 'major_outage')
            and coalesce(uh."ended_at", now()) > v_from
        ),
        'uptime', (
          select jsonb_agg(jsonb_build_object('date', dd.d, 'status', coalesce(w.worst, 'operational'), 'downMinutes', coalesce(w.down, 0)) order by dd.d)
          from (select (current_date - n)::date as d from generate_series(0, v_days - 1) n) dd
          cross join lateral (
            select (array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'])[max(array_position(array['operational', 'maintenance', 'degraded', 'partial_outage', 'major_outage'], dh."status"))] as worst,
              (coalesce(sum(extract(epoch from (
                least(coalesce(dh."ended_at", now()), (dd.d + 1)::timestamp at time zone 'UTC')
                - greatest(dh."started_at", dd.d::timestamp at time zone 'UTC')
              ))) filter (where dh."status" in ('partial_outage', 'major_outage')), 0) / 60)::integer as down
            from "better_supabase"."incident_status_component_history" dh
            where dh."component_id" = pc."id"
              and dh."started_at" < (dd.d + 1)::timestamp at time zone 'UTC'
              and coalesce(dh."ended_at", now()) > dd.d::timestamp at time zone 'UTC'
          ) w
        )
      ) order by pc."position", pc."name"), '[]'::jsonb)
      from "better_supabase"."incident_status_components" pc
      where pc."org_id" = v_page."org_id" and pc."public"
    ),
    'incidents', (
      select coalesce(jsonb_agg(jsonb_build_object(
      'id', pi0."id",
      'title', pi0."title",
      'severity', pi0."severity",
      'status', pi0."status",
      'startedAt', pi0."started_at",
      'resolvedAt', pi0."resolved_at",
      'components', (
        select coalesce(jsonb_agg(jsonb_build_object('id', pc."id", 'name', pc."name", 'impact', pi."impact") order by pc."position", pc."name"), '[]'::jsonb)
        from "better_supabase"."incident_impacts" pi join "better_supabase"."incident_status_components" pc on pc."id" = pi."component_id"
        where pi."incident_id" = pi0."id" and pc."public"
      ),
      'updates', (
        select coalesce(jsonb_agg(jsonb_build_object('status', pu."status", 'body', pu."body", 'createdAt', pu."created_at") order by pu."created_at" desc), '[]'::jsonb)
        from "better_supabase"."incident_updates" pu
        where pu."incident_id" = pi0."id" and pu."public"
      ),
      'postmortem', (
        select jsonb_build_object('summary', pp."summary", 'publishedAt', pp."published_at")
        from "better_supabase"."incident_postmortems" pp
        where pp."incident_id" = pi0."id" and pp."status" = 'published'
      )
    ) order by pi0."started_at" desc), '[]'::jsonb)
      from "better_supabase"."incidents" pi0
      where pi0."org_id" = v_page."org_id" and pi0."public"
        and (pi0."resolved_at" is null or pi0."resolved_at" >= v_from)
    )
  );
end;
$$;
revoke all on function "better_supabase"."public_status_page"(text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."public_status_page"(text, integer) to anon, authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."incident_status_components" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_status_components" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_status_components" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_status_components" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_status_component_history" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_status_component_history" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_status_component_history" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_status_component_history" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incidents" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incidents" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incidents" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incidents" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_updates" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_updates" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_updates" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_updates" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_impacts" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_impacts" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_impacts" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_impacts" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_postmortems" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_postmortems" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_postmortems" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_postmortems" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_regulatory_profiles" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_regulatory_profiles" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_regulatory_profiles" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_regulatory_profiles" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_regulatory_filings" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_regulatory_filings" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_regulatory_filings" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_regulatory_filings" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."incident_status_pages" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('incidents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."incident_status_pages" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."incident_status_pages" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."incident_status_pages" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "incident_regulatory_filings_org_id_idx" on "better_supabase"."incident_regulatory_filings" ("org_id");

create trigger bsb_updated_at before update on "better_supabase"."incident_status_components"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incidents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incident_postmortems"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incident_regulatory_profiles"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."incident_status_pages"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_127_incidents.sql
-- better-supabase module: incidents
-- @bsb-block-data incidents
-- @bsb-hash sha256:f6fcc5899b31cc05cb008985cc56ce9548a5a99291841b96bc19c924850bc989
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('incidents', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
