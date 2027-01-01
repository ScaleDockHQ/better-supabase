-- ==== alone: schema supabase/schemas/900_better_supabase_131_timeline.sql
-- better-supabase module: timeline
-- @bsb-block timeline@2 managed
-- @bsb-hash sha256:311af115550a930b9263da7c0dc73f45b2b4141d38e3fc001e10c6290042e1cf
-- A timeline_entries feed that activitySink() fills from outbox events, filtered by can_subject and joined with the subject's audit entries, notification deliveries and workflow runs when subjects, audit, notifications and workflows are installed.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- The activity feed: one row per outbox event, written by activitySink().
create table "better_supabase"."timeline_entries" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "event_id" text not null unique,
  "type" text not null,
  "actor_id" uuid references auth.users (id) on delete set null,
  "subject_type" text,
  "subject_id" text,
  "summary" text,
  "data" jsonb not null default '{}'::jsonb,
  "occurred_at" timestamptz not null default now()
);
create index "timeline_entries_feed_idx" on "better_supabase"."timeline_entries" ("tenant_id", "occurred_at" desc, "id" desc);
create index "timeline_entries_subject_idx" on "better_supabase"."timeline_entries" ("tenant_id", "subject_type", "subject_id");
create index "timeline_entries_actor_idx" on "better_supabase"."timeline_entries" ("actor_id");
alter table "better_supabase"."timeline_entries" enable row level security;
revoke all on "better_supabase"."timeline_entries" from public, anon, authenticated;
grant select on "better_supabase"."timeline_entries" to authenticated;
grant all on "better_supabase"."timeline_entries" to service_role;
create policy bsb_timeline_entries_read on "better_supabase"."timeline_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('timeline.read'))));

-- Inserts batch.entries ({ event_id, organization_id, type, actor_id?,
-- subject_type?, subject_id?, summary?, data?, occurred_at? }); a seen
-- event_id is skipped, so a replayed batch writes nothing twice. The list
-- sits in an object so it reaches jsonb the same way over Postgres and the
-- Data API.
create or replace function "better_supabase"."record_activity"(batch jsonb)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
declare
  inserted integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role records activity' using errcode = '42501', hint = 'TIMELINE_ENTRY_FORBIDDEN';
  end if;
  insert into "better_supabase"."timeline_entries" ("event_id", "tenant_id", "type", "actor_id", "subject_type", "subject_id", "summary", "data", "occurred_at")
  select e ->> 'event_id', (e ->> 'organization_id')::uuid, e ->> 'type', nullif(e ->> 'actor_id', '')::uuid,
    e ->> 'subject_type', e ->> 'subject_id', e ->> 'summary', coalesce(e -> 'data', '{}'::jsonb),
    coalesce((e ->> 'occurred_at')::timestamptz, now())
  from jsonb_array_elements(coalesce(batch -> 'entries', '[]'::jsonb)) e
  on conflict ("event_id") do nothing;
  get diagnostics inserted = row_count;
  return inserted;
end;
$$;

-- A tenant's activity, newest first, or one subject's timeline with
-- subject_type and subject_id; before and before_id (the last entry's
-- occurred_at and id) page back, and sources (null for all) picks the kinds
-- of entry. Entries order by time, then by id as text in byte order. Runs as
-- the caller, and each entry carries
-- source: event for an activity entry.

create or replace function "better_supabase"."list_activity"(
  tenant uuid,
  subject_type text default null,
  subject_id text default null,
  before timestamptz default null,
  max_rows integer default 50,
  sources text[] default null,
  before_id text default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(list_activity.max_rows, 50), 1), 500);
  v_rows jsonb;
begin
  select coalesce(jsonb_agg(x.entry order by x.at desc, x.id collate "C" desc), '[]'::jsonb)
  into v_rows
  from (
    select u.entry, u.at, u.id from (
    (select to_jsonb(y.*) || jsonb_build_object('source', 'event') as entry,
      y."occurred_at" as at, y."id"::text as id
    from "better_supabase"."timeline_entries" y
    where y."tenant_id" = list_activity.tenant
      and (list_activity.sources is null or 'event' = any (list_activity.sources))
      and (list_activity.subject_type is null or y."subject_type" = list_activity.subject_type)
      and (list_activity.subject_id is null or y."subject_id" = list_activity.subject_id)
      and (list_activity.before is null or (y."occurred_at", y."id"::text collate "C") < (list_activity.before, coalesce(list_activity.before_id, '')))
    order by y."occurred_at" desc, y."id"::text collate "C" desc
    limit v_limit)
    ) u
    order by u.at desc, u.id collate "C" desc
    limit v_limit
  ) x;
  return v_rows;
end;
$$;
revoke execute on function "better_supabase"."list_activity"(uuid, text, text, timestamptz, integer, text[], text) from public, anon;
revoke execute on function "better_supabase"."record_activity"(jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."list_activity"(uuid, text, text, timestamptz, integer, text[], text) to authenticated, service_role;
grant execute on function "better_supabase"."record_activity"(jsonb) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."timeline_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('timeline.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."timeline_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."timeline_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."timeline_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What timeline declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_timeline"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"timeline","level":3,"operations":{"read":"timeline.read"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_timeline"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_timeline"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_131_timeline.sql
-- better-supabase module: timeline
-- @bsb-block-data timeline
-- @bsb-hash sha256:d848a1ff9ce4646dd21e8c8cc1d4eede70b528c84e5c63207bb31df77fb5996f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('timeline', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_131_timeline.sql
-- better-supabase module: timeline
-- @bsb-block timeline@2 managed
-- @bsb-hash sha256:1eeeba1cebbc68aab55c26776da8b7fcda4139eb417cc8d89bfd85fe0fb16ca4
-- A timeline_entries feed that activitySink() fills from outbox events, filtered by can_subject and joined with the subject's audit entries, notification deliveries and workflow runs when subjects, audit, notifications and workflows are installed.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- The activity feed: one row per outbox event, written by activitySink().
create table "better_supabase"."timeline_entries" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "event_id" text not null unique,
  "type" text not null,
  "actor_id" uuid references auth.users (id) on delete set null,
  "subject_type" text,
  "subject_id" text,
  "summary" text,
  "data" jsonb not null default '{}'::jsonb,
  "occurred_at" timestamptz not null default now()
);
create index "timeline_entries_feed_idx" on "better_supabase"."timeline_entries" ("tenant_id", "occurred_at" desc, "id" desc);
create index "timeline_entries_subject_idx" on "better_supabase"."timeline_entries" ("tenant_id", "subject_type", "subject_id");
create index "timeline_entries_actor_idx" on "better_supabase"."timeline_entries" ("actor_id");
alter table "better_supabase"."timeline_entries" enable row level security;
revoke all on "better_supabase"."timeline_entries" from public, anon, authenticated;
grant select on "better_supabase"."timeline_entries" to authenticated;
grant all on "better_supabase"."timeline_entries" to service_role;
create policy bsb_timeline_entries_read on "better_supabase"."timeline_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('timeline.read'))));

-- Inserts batch.entries ({ event_id, organization_id, type, actor_id?,
-- subject_type?, subject_id?, summary?, data?, occurred_at? }); a seen
-- event_id is skipped, so a replayed batch writes nothing twice. The list
-- sits in an object so it reaches jsonb the same way over Postgres and the
-- Data API.
create or replace function "better_supabase"."record_activity"(batch jsonb)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
declare
  inserted integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role records activity' using errcode = '42501', hint = 'TIMELINE_ENTRY_FORBIDDEN';
  end if;
  insert into "better_supabase"."timeline_entries" ("event_id", "tenant_id", "type", "actor_id", "subject_type", "subject_id", "summary", "data", "occurred_at")
  select e ->> 'event_id', (e ->> 'organization_id')::uuid, e ->> 'type', nullif(e ->> 'actor_id', '')::uuid,
    e ->> 'subject_type', e ->> 'subject_id', e ->> 'summary', coalesce(e -> 'data', '{}'::jsonb),
    coalesce((e ->> 'occurred_at')::timestamptz, now())
  from jsonb_array_elements(coalesce(batch -> 'entries', '[]'::jsonb)) e
  on conflict ("event_id") do nothing;
  get diagnostics inserted = row_count;
  return inserted;
end;
$$;

-- A tenant's activity, newest first, or one subject's timeline with
-- subject_type and subject_id; before and before_id (the last entry's
-- occurred_at and id) page back, and sources (null for all) picks the kinds
-- of entry. Entries order by time, then by id as text in byte order. Runs as
-- the caller, and each entry carries
-- source: event for an activity entry.

create or replace function "better_supabase"."list_activity"(
  tenant uuid,
  subject_type text default null,
  subject_id text default null,
  before timestamptz default null,
  max_rows integer default 50,
  sources text[] default null,
  before_id text default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(list_activity.max_rows, 50), 1), 500);
  v_rows jsonb;
begin
  select coalesce(jsonb_agg(x.entry order by x.at desc, x.id collate "C" desc), '[]'::jsonb)
  into v_rows
  from (
    select u.entry, u.at, u.id from (
    (select to_jsonb(y.*) || jsonb_build_object('source', 'event') as entry,
      y."occurred_at" as at, y."id"::text as id
    from "better_supabase"."timeline_entries" y
    where y."tenant_id" = list_activity.tenant
      and (list_activity.sources is null or 'event' = any (list_activity.sources))
      and (list_activity.subject_type is null or y."subject_type" = list_activity.subject_type)
      and (list_activity.subject_id is null or y."subject_id" = list_activity.subject_id)
      and (list_activity.before is null or (y."occurred_at", y."id"::text collate "C") < (list_activity.before, coalesce(list_activity.before_id, '')))
    order by y."occurred_at" desc, y."id"::text collate "C" desc
    limit v_limit)
    ) u
    order by u.at desc, u.id collate "C" desc
    limit v_limit
  ) x;
  return v_rows;
end;
$$;
revoke execute on function "better_supabase"."list_activity"(uuid, text, text, timestamptz, integer, text[], text) from public, anon;
revoke execute on function "better_supabase"."record_activity"(jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."list_activity"(uuid, text, text, timestamptz, integer, text[], text) to authenticated, service_role;
grant execute on function "better_supabase"."record_activity"(jsonb) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."timeline_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('timeline.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."timeline_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."timeline_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."timeline_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What timeline declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_timeline"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"timeline","level":3,"operations":{"read":"timeline.read"},"tables":[
  {"name":"better_supabase.timeline_entries","table":"\"better_supabase\".\"timeline_entries\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_timeline"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_timeline"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.timeline_entries deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"timeline_entry","event_prefix":"timeline_entry"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_131_timeline.sql
-- better-supabase module: timeline
-- @bsb-block-data timeline
-- @bsb-hash sha256:d848a1ff9ce4646dd21e8c8cc1d4eede70b528c84e5c63207bb31df77fb5996f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('timeline', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_131_timeline.sql
-- better-supabase module: timeline
-- @bsb-block timeline@2 managed
-- @bsb-hash sha256:ae3cfa8b17dbfcda1e3ec476fa2d7c495be80a198c9c4466ee9a895a459200d2
-- A timeline_entries feed that activitySink() fills from outbox events, filtered by can_subject and joined with the subject's audit entries, notification deliveries and workflow runs when subjects, audit, notifications and workflows are installed.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- The activity feed: one row per outbox event, written by activitySink().
create table "app_private"."timeline_entries" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "event_id" text not null unique,
  "type" text not null,
  "actor_id" uuid references auth.users (id) on delete set null,
  "subject_type" text,
  "subject_id" text,
  "summary" text,
  "data" jsonb not null default '{}'::jsonb,
  "occurred_at" timestamptz not null default now()
);
create index "timeline_entries_feed_idx" on "app_private"."timeline_entries" ("tenant_id", "occurred_at" desc, "id" desc);
create index "timeline_entries_subject_idx" on "app_private"."timeline_entries" ("tenant_id", "subject_type", "subject_id");
create index "timeline_entries_actor_idx" on "app_private"."timeline_entries" ("actor_id");
alter table "app_private"."timeline_entries" enable row level security;
revoke all on "app_private"."timeline_entries" from public, anon, authenticated;
grant select on "app_private"."timeline_entries" to authenticated;
grant all on "app_private"."timeline_entries" to service_role;
create policy bsb_timeline_entries_read on "app_private"."timeline_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('timeline.read'))));

-- Inserts batch.entries ({ event_id, organization_id, type, actor_id?,
-- subject_type?, subject_id?, summary?, data?, occurred_at? }); a seen
-- event_id is skipped, so a replayed batch writes nothing twice. The list
-- sits in an object so it reaches jsonb the same way over Postgres and the
-- Data API.
create or replace function "app_private"."record_activity"(batch jsonb)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
declare
  inserted integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role records activity' using errcode = '42501', hint = 'TIMELINE_ENTRY_FORBIDDEN';
  end if;
  insert into "app_private"."timeline_entries" ("event_id", "tenant_id", "type", "actor_id", "subject_type", "subject_id", "summary", "data", "occurred_at")
  select e ->> 'event_id', (e ->> 'organization_id')::uuid, e ->> 'type', nullif(e ->> 'actor_id', '')::uuid,
    e ->> 'subject_type', e ->> 'subject_id', e ->> 'summary', coalesce(e -> 'data', '{}'::jsonb),
    coalesce((e ->> 'occurred_at')::timestamptz, now())
  from jsonb_array_elements(coalesce(batch -> 'entries', '[]'::jsonb)) e
  on conflict ("event_id") do nothing;
  get diagnostics inserted = row_count;
  return inserted;
end;
$$;

-- A tenant's activity, newest first, or one subject's timeline with
-- subject_type and subject_id; before and before_id (the last entry's
-- occurred_at and id) page back, and sources (null for all) picks the kinds
-- of entry. Entries order by time, then by id as text in byte order. Runs as
-- the caller, and each entry carries
-- source: event for an activity entry.

create or replace function "app_private"."list_activity"(
  tenant uuid,
  subject_type text default null,
  subject_id text default null,
  before timestamptz default null,
  max_rows integer default 50,
  sources text[] default null,
  before_id text default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(list_activity.max_rows, 50), 1), 500);
  v_rows jsonb;
begin
  select coalesce(jsonb_agg(x.entry order by x.at desc, x.id collate "C" desc), '[]'::jsonb)
  into v_rows
  from (
    select u.entry, u.at, u.id from (
    (select to_jsonb(y.*) || jsonb_build_object('source', 'event') as entry,
      y."occurred_at" as at, y."id"::text as id
    from "app_private"."timeline_entries" y
    where y."tenant_id" = list_activity.tenant
      and (list_activity.sources is null or 'event' = any (list_activity.sources))
      and (list_activity.subject_type is null or y."subject_type" = list_activity.subject_type)
      and (list_activity.subject_id is null or y."subject_id" = list_activity.subject_id)
      and (list_activity.before is null or (y."occurred_at", y."id"::text collate "C") < (list_activity.before, coalesce(list_activity.before_id, '')))
    order by y."occurred_at" desc, y."id"::text collate "C" desc
    limit v_limit)
    ) u
    order by u.at desc, u.id collate "C" desc
    limit v_limit
  ) x;
  return v_rows;
end;
$$;
revoke execute on function "app_private"."list_activity"(uuid, text, text, timestamptz, integer, text[], text) from public, anon;
revoke execute on function "app_private"."record_activity"(jsonb) from public, anon, authenticated;
grant execute on function "app_private"."list_activity"(uuid, text, text, timestamptz, integer, text[], text) to authenticated, service_role;
grant execute on function "app_private"."record_activity"(jsonb) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."timeline_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('timeline.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."timeline_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."timeline_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."timeline_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What timeline declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_timeline"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"timeline","level":3,"operations":{"read":"timeline.read"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_timeline"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_timeline"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_131_timeline.sql
-- better-supabase module: timeline
-- @bsb-block-data timeline
-- @bsb-hash sha256:d848a1ff9ce4646dd21e8c8cc1d4eede70b528c84e5c63207bb31df77fb5996f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('timeline', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_131_timeline.sql
-- better-supabase module: timeline
-- @bsb-block timeline@2 managed
-- @bsb-hash sha256:eb18342274f5d91d192346d8f03f59b031d59969ad375cc6677664c4ea0d87ff
-- A timeline_entries feed that activitySink() fills from outbox events, filtered by can_subject and joined with the subject's audit entries, notification deliveries and workflow runs when subjects, audit, notifications and workflows are installed.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- The activity feed: one row per outbox event, written by activitySink().
create table "better_supabase"."timeline_entries" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "event_id" text not null unique,
  "type" text not null,
  "actor_id" uuid references auth.users (id) on delete set null,
  "subject_type" text,
  "subject_id" text,
  "summary" text,
  "data" jsonb not null default '{}'::jsonb,
  "occurred_at" timestamptz not null default now()
);
create index "timeline_entries_feed_idx" on "better_supabase"."timeline_entries" ("tenant_id", "occurred_at" desc, "id" desc);
create index "timeline_entries_subject_idx" on "better_supabase"."timeline_entries" ("tenant_id", "subject_type", "subject_id");
create index "timeline_entries_actor_idx" on "better_supabase"."timeline_entries" ("actor_id");
alter table "better_supabase"."timeline_entries" enable row level security;
revoke all on "better_supabase"."timeline_entries" from public, anon, authenticated;
grant select on "better_supabase"."timeline_entries" to authenticated;
grant all on "better_supabase"."timeline_entries" to service_role;
create policy bsb_timeline_entries_read on "better_supabase"."timeline_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('timeline.read'))));

-- Inserts batch.entries ({ event_id, organization_id, type, actor_id?,
-- subject_type?, subject_id?, summary?, data?, occurred_at? }); a seen
-- event_id is skipped, so a replayed batch writes nothing twice. The list
-- sits in an object so it reaches jsonb the same way over Postgres and the
-- Data API.
create or replace function "better_supabase"."record_activity"(batch jsonb)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
declare
  inserted integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role records activity' using errcode = '42501', hint = 'TIMELINE_ENTRY_FORBIDDEN';
  end if;
  insert into "better_supabase"."timeline_entries" ("event_id", "tenant_id", "type", "actor_id", "subject_type", "subject_id", "summary", "data", "occurred_at")
  select e ->> 'event_id', (e ->> 'organization_id')::uuid, e ->> 'type', nullif(e ->> 'actor_id', '')::uuid,
    e ->> 'subject_type', e ->> 'subject_id', e ->> 'summary', coalesce(e -> 'data', '{}'::jsonb),
    coalesce((e ->> 'occurred_at')::timestamptz, now())
  from jsonb_array_elements(coalesce(batch -> 'entries', '[]'::jsonb)) e
  on conflict ("event_id") do nothing;
  get diagnostics inserted = row_count;
  return inserted;
end;
$$;

-- A tenant's activity, newest first, or one subject's timeline with
-- subject_type and subject_id; before and before_id (the last entry's
-- occurred_at and id) page back, and sources (null for all) picks the kinds
-- of entry. Entries order by time, then by id as text in byte order. Runs as
-- the caller, and each entry carries
-- source: event for an activity entry.

create or replace function "better_supabase"."list_activity"(
  tenant uuid,
  subject_type text default null,
  subject_id text default null,
  before timestamptz default null,
  max_rows integer default 50,
  sources text[] default null,
  before_id text default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(list_activity.max_rows, 50), 1), 500);
  v_rows jsonb;
begin
  select coalesce(jsonb_agg(x.entry order by x.at desc, x.id collate "C" desc), '[]'::jsonb)
  into v_rows
  from (
    select u.entry, u.at, u.id from (
    (select to_jsonb(y.*) || jsonb_build_object('source', 'event') as entry,
      y."occurred_at" as at, y."id"::text as id
    from "better_supabase"."timeline_entries" y
    where y."tenant_id" = list_activity.tenant
      and (list_activity.sources is null or 'event' = any (list_activity.sources))
      and (list_activity.subject_type is null or y."subject_type" = list_activity.subject_type)
      and (list_activity.subject_id is null or y."subject_id" = list_activity.subject_id)
      and (list_activity.before is null or (y."occurred_at", y."id"::text collate "C") < (list_activity.before, coalesce(list_activity.before_id, '')))
    order by y."occurred_at" desc, y."id"::text collate "C" desc
    limit v_limit)
    ) u
    order by u.at desc, u.id collate "C" desc
    limit v_limit
  ) x;
  return v_rows;
end;
$$;
revoke execute on function "better_supabase"."list_activity"(uuid, text, text, timestamptz, integer, text[], text) from public, anon;
revoke execute on function "better_supabase"."record_activity"(jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."list_activity"(uuid, text, text, timestamptz, integer, text[], text) to authenticated, service_role;
grant execute on function "better_supabase"."record_activity"(jsonb) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."timeline_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('timeline.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."timeline_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."timeline_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."timeline_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What timeline declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_timeline"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"timeline","level":3,"operations":{"read":"timeline.read"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_timeline"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_timeline"() to service_role;

-- blocks.timeline.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."list_activity"(tenant uuid, subject_type text default null, subject_id text default null, before timestamptz default null, max_rows integer default 50, sources text[] default null, before_id text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_activity"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."list_activity"(uuid, text, text, timestamptz, integer, text[], text) from public, anon;
grant execute on function "api"."list_activity"(uuid, text, text, timestamptz, integer, text[], text) to authenticated, service_role;

create or replace function "api"."record_activity"(batch jsonb)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_activity"($1) $$;
revoke execute on function "api"."record_activity"(jsonb) from public, anon, authenticated;
grant execute on function "api"."record_activity"(jsonb) to service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_131_timeline.sql
-- better-supabase module: timeline
-- @bsb-block-data timeline
-- @bsb-hash sha256:d848a1ff9ce4646dd21e8c8cc1d4eede70b528c84e5c63207bb31df77fb5996f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('timeline', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_131_timeline.sql
-- better-supabase module: timeline
-- @bsb-block timeline@2 managed
-- @bsb-hash sha256:8adb8ca67165ffa32b7dfd38bd930cc80bfd865b068d86bcc84e9db6c7235418
-- A timeline_entries feed that activitySink() fills from outbox events, filtered by can_subject and joined with the subject's audit entries, notification deliveries and workflow runs when subjects, audit, notifications and workflows are installed.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- The activity feed: one row per outbox event, written by activitySink().
-- better_supabase.timeline_entries is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."timeline_entries" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."timeline_entries" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."timeline_entries" add column if not exists "event_id" text;
alter table "better_supabase"."timeline_entries" add column if not exists "type" text;
alter table "better_supabase"."timeline_entries" add column if not exists "actor_id" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."timeline_entries" add column if not exists "subject_type" text;
alter table "better_supabase"."timeline_entries" add column if not exists "subject_id" text;
alter table "better_supabase"."timeline_entries" add column if not exists "summary" text;
alter table "better_supabase"."timeline_entries" add column if not exists "data" jsonb not null default '{}'::jsonb;
alter table "better_supabase"."timeline_entries" add column if not exists "occurred_at" timestamptz not null default now();
create index if not exists "timeline_entries_id_idx" on "better_supabase"."timeline_entries" ("id");
create unique index if not exists "timeline_entries_event_id_key" on "better_supabase"."timeline_entries" ("event_id");
create index if not exists "timeline_entries_feed_idx" on "better_supabase"."timeline_entries" ("tenant_id", "occurred_at" desc, "id" desc);
create index if not exists "timeline_entries_subject_idx" on "better_supabase"."timeline_entries" ("tenant_id", "subject_type", "subject_id");
create index if not exists "timeline_entries_actor_idx" on "better_supabase"."timeline_entries" ("actor_id");
alter table "better_supabase"."timeline_entries" enable row level security;
grant select on "better_supabase"."timeline_entries" to authenticated;
grant all on "better_supabase"."timeline_entries" to service_role;
create policy bsb_timeline_entries_select on "better_supabase"."timeline_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('timeline.read'))));

-- Inserts batch.entries ({ event_id, organization_id, type, actor_id?,
-- subject_type?, subject_id?, summary?, data?, occurred_at? }); a seen
-- event_id is skipped, so a replayed batch writes nothing twice. The list
-- sits in an object so it reaches jsonb the same way over Postgres and the
-- Data API.
create or replace function "better_supabase"."record_activity"(batch jsonb)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
declare
  inserted integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role records activity' using errcode = '42501', hint = 'TIMELINE_ENTRY_FORBIDDEN';
  end if;
  insert into "better_supabase"."timeline_entries" ("event_id", "tenant_id", "type", "actor_id", "subject_type", "subject_id", "summary", "data", "occurred_at")
  select e ->> 'event_id', (e ->> 'organization_id')::uuid, e ->> 'type', nullif(e ->> 'actor_id', '')::uuid,
    e ->> 'subject_type', e ->> 'subject_id', e ->> 'summary', coalesce(e -> 'data', '{}'::jsonb),
    coalesce((e ->> 'occurred_at')::timestamptz, now())
  from jsonb_array_elements(coalesce(batch -> 'entries', '[]'::jsonb)) e
  on conflict ("event_id") do nothing;
  get diagnostics inserted = row_count;
  return inserted;
end;
$$;

-- A tenant's activity, newest first, or one subject's timeline with
-- subject_type and subject_id; before and before_id (the last entry's
-- occurred_at and id) page back, and sources (null for all) picks the kinds
-- of entry. Entries order by time, then by id as text in byte order. Runs as
-- the caller, and each entry carries
-- source: event for an activity entry.

create or replace function "better_supabase"."list_activity"(
  tenant uuid,
  subject_type text default null,
  subject_id text default null,
  before timestamptz default null,
  max_rows integer default 50,
  sources text[] default null,
  before_id text default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(list_activity.max_rows, 50), 1), 500);
  v_rows jsonb;
begin
  select coalesce(jsonb_agg(x.entry order by x.at desc, x.id collate "C" desc), '[]'::jsonb)
  into v_rows
  from (
    select u.entry, u.at, u.id from (
    (select to_jsonb(y.*) || jsonb_build_object('source', 'event') as entry,
      y."occurred_at" as at, y."id"::text as id
    from "better_supabase"."timeline_entries" y
    where y."tenant_id" = list_activity.tenant
      and (list_activity.sources is null or 'event' = any (list_activity.sources))
      and (list_activity.subject_type is null or y."subject_type" = list_activity.subject_type)
      and (list_activity.subject_id is null or y."subject_id" = list_activity.subject_id)
      and (list_activity.before is null or (y."occurred_at", y."id"::text collate "C") < (list_activity.before, coalesce(list_activity.before_id, '')))
    order by y."occurred_at" desc, y."id"::text collate "C" desc
    limit v_limit)
    ) u
    order by u.at desc, u.id collate "C" desc
    limit v_limit
  ) x;
  return v_rows;
end;
$$;
revoke execute on function "better_supabase"."list_activity"(uuid, text, text, timestamptz, integer, text[], text) from public, anon;
revoke execute on function "better_supabase"."record_activity"(jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."list_activity"(uuid, text, text, timestamptz, integer, text[], text) to authenticated, service_role;
grant execute on function "better_supabase"."record_activity"(jsonb) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."timeline_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('timeline.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."timeline_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."timeline_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."timeline_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What timeline declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_timeline"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"timeline","level":3,"operations":{"read":"timeline.read"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_timeline"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_timeline"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_131_timeline.sql
-- better-supabase module: timeline
-- @bsb-block-data timeline
-- @bsb-hash sha256:d848a1ff9ce4646dd21e8c8cc1d4eede70b528c84e5c63207bb31df77fb5996f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('timeline', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_131_timeline.sql
-- better-supabase module: timeline
-- @bsb-block timeline@2 managed
-- @bsb-hash sha256:08b51841c1354cc122d0f184f44d09e3b1e604ef5862c2a67aae39b7b09d0f56
-- A timeline_entries feed that activitySink() fills from outbox events, filtered by can_subject and joined with the subject's audit entries, notification deliveries and workflow runs when subjects, audit, notifications and workflows are installed.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- The activity feed: one row per outbox event, written by activitySink().
create table "better_supabase"."timeline_entries" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "event_id" text not null unique,
  "type" text not null,
  "actor_id" uuid references auth.users (id) on delete set null,
  "subject_type" text,
  "subject_id" text,
  "summary" text,
  "data" jsonb not null default '{}'::jsonb,
  "occurred_at" timestamptz not null default now()
);
create index "timeline_entries_feed_idx" on "better_supabase"."timeline_entries" ("org_id", "occurred_at" desc, "id" desc);
create index "timeline_entries_subject_idx" on "better_supabase"."timeline_entries" ("org_id", "subject_type", "subject_id");
create index "timeline_entries_actor_idx" on "better_supabase"."timeline_entries" ("actor_id");
alter table "better_supabase"."timeline_entries" enable row level security;
revoke all on "better_supabase"."timeline_entries" from public, anon, authenticated;
grant select on "better_supabase"."timeline_entries" to authenticated;
grant all on "better_supabase"."timeline_entries" to service_role;
create policy bsb_timeline_entries_read on "better_supabase"."timeline_entries"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('timeline.read'))));

-- Inserts batch.entries ({ event_id, organization_id, type, actor_id?,
-- subject_type?, subject_id?, summary?, data?, occurred_at? }); a seen
-- event_id is skipped, so a replayed batch writes nothing twice. The list
-- sits in an object so it reaches jsonb the same way over Postgres and the
-- Data API.
create or replace function "better_supabase"."record_activity"(batch jsonb)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
declare
  inserted integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role records activity' using errcode = '42501', hint = 'TIMELINE_ENTRY_FORBIDDEN';
  end if;
  insert into "better_supabase"."timeline_entries" ("event_id", "org_id", "type", "actor_id", "subject_type", "subject_id", "summary", "data", "occurred_at")
  select e ->> 'event_id', (e ->> 'organization_id')::uuid, e ->> 'type', nullif(e ->> 'actor_id', '')::uuid,
    e ->> 'subject_type', e ->> 'subject_id', e ->> 'summary', coalesce(e -> 'data', '{}'::jsonb),
    coalesce((e ->> 'occurred_at')::timestamptz, now())
  from jsonb_array_elements(coalesce(batch -> 'entries', '[]'::jsonb)) e
  on conflict ("event_id") do nothing;
  get diagnostics inserted = row_count;
  return inserted;
end;
$$;

-- A tenant's activity, newest first, or one subject's timeline with
-- subject_type and subject_id; before and before_id (the last entry's
-- occurred_at and id) page back, and sources (null for all) picks the kinds
-- of entry. Entries order by time, then by id as text in byte order. Runs as
-- the caller, and each entry carries
-- source: event for an activity entry.

create or replace function "better_supabase"."list_activity"(
  tenant uuid,
  subject_type text default null,
  subject_id text default null,
  before timestamptz default null,
  max_rows integer default 50,
  sources text[] default null,
  before_id text default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(list_activity.max_rows, 50), 1), 500);
  v_rows jsonb;
begin
  select coalesce(jsonb_agg(x.entry order by x.at desc, x.id collate "C" desc), '[]'::jsonb)
  into v_rows
  from (
    select u.entry, u.at, u.id from (
    (select to_jsonb(y.*) || jsonb_build_object('source', 'event') as entry,
      y."occurred_at" as at, y."id"::text as id
    from "better_supabase"."timeline_entries" y
    where y."org_id" = list_activity.tenant
      and (list_activity.sources is null or 'event' = any (list_activity.sources))
      and (list_activity.subject_type is null or y."subject_type" = list_activity.subject_type)
      and (list_activity.subject_id is null or y."subject_id" = list_activity.subject_id)
      and (list_activity.before is null or (y."occurred_at", y."id"::text collate "C") < (list_activity.before, coalesce(list_activity.before_id, '')))
    order by y."occurred_at" desc, y."id"::text collate "C" desc
    limit v_limit)
    ) u
    order by u.at desc, u.id collate "C" desc
    limit v_limit
  ) x;
  return v_rows;
end;
$$;
revoke execute on function "better_supabase"."list_activity"(uuid, text, text, timestamptz, integer, text[], text) from public, anon;
revoke execute on function "better_supabase"."record_activity"(jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."list_activity"(uuid, text, text, timestamptz, integer, text[], text) to authenticated, service_role;
grant execute on function "better_supabase"."record_activity"(jsonb) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."timeline_entries" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('timeline.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."timeline_entries" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."timeline_entries" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."timeline_entries" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- What timeline declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_timeline"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"timeline","level":3,"operations":{"read":"timeline.read"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_timeline"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_timeline"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_131_timeline.sql
-- better-supabase module: timeline
-- @bsb-block-data timeline
-- @bsb-hash sha256:d848a1ff9ce4646dd21e8c8cc1d4eede70b528c84e5c63207bb31df77fb5996f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('timeline', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
