-- ==== alone: schema supabase/schemas/900_better_supabase_204_sick_leave.sql
-- better-supabase module: sick-leave
-- @bsb-block sick-leave@2 managed
-- @bsb-hash sha256:a970ba714d41ce55d3e6a2aed4aa3a1b00e2117a621b7d01b3ac1251ef26112c
-- Sick leave cases per person with a partial-sickness share, an expected return, a history of changes and the working days a case covers net of public holidays. No diagnosis is stored.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Sick leave: a case per absence with a partial-sickness share, an expected
-- return and a history, and the working days it covers net of public
-- holidays. No diagnosis is stored.

-- A person's absence through illness, from the first sick day to recovery.
-- It records dates and how much of the work the person can do, never the
-- illness: the note is for logistics, such as how to reach the person.
create table "better_supabase"."sick_leave_cases" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid not null,
  "started_on" date not null,
  "expected_return_on" date,
  "returned_on" date,
  "status" text not null default 'open' constraint bsb_sick_leave_cases_status_check check ("status" in ('open', 'recovered')),
  -- How much of the person's work is out, in basis points: 10000 is fully
  -- sick, 5000 half.
  "absence_bps" integer not null default 10000 constraint bsb_sick_leave_cases_absence_bps_check check ("absence_bps" >= 1 and "absence_bps" <= 10000),
  "note" text constraint bsb_sick_leave_cases_note_check check ("note" is null or length("note") <= 500),
  "reported_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_sick_leave_cases_check check ("expected_return_on" is null or "expected_return_on" >= "started_on"),
  constraint bsb_sick_leave_cases_check1 check ("returned_on" is null or "returned_on" >= "started_on"),
  constraint bsb_sick_leave_cases_check2 check (("status" = 'recovered') = ("returned_on" is not null))
);
create unique index "sick_leave_cases_open_key" on "better_supabase"."sick_leave_cases" ("tenant_id", "user_id") where "status" = 'open';
create index "sick_leave_cases_user_idx" on "better_supabase"."sick_leave_cases" ("tenant_id", "user_id", "started_on" desc);
alter table "better_supabase"."sick_leave_cases" enable row level security;
revoke all on "better_supabase"."sick_leave_cases" from public, anon, authenticated;
grant select on "better_supabase"."sick_leave_cases" to authenticated;
grant all on "better_supabase"."sick_leave_cases" to service_role;
create policy bsb_sick_leave_cases_read on "better_supabase"."sick_leave_cases"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))) or "user_id" = (select auth.uid()));

-- The changes to a case: the share of work out and the expected return as they were
-- set on a day, kept so the history of the absence can be read back.
create table "better_supabase"."sick_leave_updates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "case_id" uuid not null references "better_supabase"."sick_leave_cases" ("id") on delete cascade,
  "on_date" date not null,
  "absence_bps" integer not null constraint bsb_sick_leave_updates_absence_bps_check check ("absence_bps" >= 1 and "absence_bps" <= 10000),
  "expected_return_on" date,
  "note" text constraint bsb_sick_leave_updates_note_check check ("note" is null or length("note") <= 500),
  "created_by" uuid,
  "created_at" timestamptz not null default now()
);
create index "sick_leave_updates_case_idx" on "better_supabase"."sick_leave_updates" ("case_id", "on_date", "created_at");
alter table "better_supabase"."sick_leave_updates" enable row level security;
revoke all on "better_supabase"."sick_leave_updates" from public, anon, authenticated;
grant select on "better_supabase"."sick_leave_updates" to authenticated;
grant all on "better_supabase"."sick_leave_updates" to service_role;
create policy bsb_sick_leave_updates_read on "better_supabase"."sick_leave_updates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))));

-- Reports a person sick from started_on (today by default): fully, or for a
-- share of their work (absence_bps). The person is the caller by default; reporting
-- for someone else needs sick_leave.manage. A person has one open case.

create or replace function "better_supabase"."report_sick"(tenant uuid, user_id uuid default null, started_on date default null, expected_return_on date default null, absence_bps integer default 10000, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := coalesce(report_sick.user_id, (select auth.uid()));
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'name the person who is sick' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', report_sick.tenant, 'sick_leave.manage'), false)
    or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', report_sick.tenant, 'sick_leave.report'), false))) then
    raise exception 'not allowed to manage this sick leave' using errcode = '42501', hint = 'SICK_LEAVE_FORBIDDEN';
  end if;
  begin
    insert into "better_supabase"."sick_leave_cases" ("tenant_id", "user_id", "started_on", "expected_return_on", "absence_bps", "note", "reported_by")
    values (report_sick.tenant, v_user, coalesce(report_sick.started_on, current_date), report_sick.expected_return_on,
      coalesce(report_sick.absence_bps, 10000), nullif(trim(report_sick.note), ''), (select auth.uid()))
    returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person already has an open sick leave case' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_OPEN';
    when check_violation then
      raise exception 'the expected return is not before the start, the share is 1 to 10000 basis points and the note is up to 500 characters' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  insert into "better_supabase"."sick_leave_updates" ("tenant_id", "case_id", "on_date", "absence_bps", "expected_return_on", "note", "created_by")
  values (v_row."tenant_id", v_row."id", v_row."started_on", v_row."absence_bps", v_row."expected_return_on", null, (select auth.uid()));
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."report_sick"(uuid, uuid, date, date, integer, text) from public, anon;
grant execute on function "better_supabase"."report_sick"(uuid, uuid, date, date, integer, text) to authenticated, service_role;

-- Changes an open case: the share of work out and the expected return, as of a
-- day (today by default). What it leaves out stays as it was.
create or replace function "better_supabase"."update_sick_leave"(case_id uuid, absence_bps integer default null, expected_return_on date default null, note text default null, on_date date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = update_sick_leave.case_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.manage'), false)
      or (v_row."user_id" = (select auth.uid()) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.report'), false))) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the person has recovered; report a new case' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_CLOSED';
  end if;
  begin
    update "better_supabase"."sick_leave_cases" x set "absence_bps" = coalesce(update_sick_leave.absence_bps, x."absence_bps"),
      "expected_return_on" = coalesce(update_sick_leave.expected_return_on, x."expected_return_on"),
      "note" = coalesce(nullif(trim(update_sick_leave.note), ''), x."note"), "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'the expected return is not before the start, the share is 1 to 10000 basis points and the note is up to 500 characters' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  insert into "better_supabase"."sick_leave_updates" ("tenant_id", "case_id", "on_date", "absence_bps", "expected_return_on", "note", "created_by")
  values (v_row."tenant_id", v_row."id", coalesce(update_sick_leave.on_date, current_date), v_row."absence_bps", v_row."expected_return_on", nullif(trim(update_sick_leave.note), ''), (select auth.uid()));
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."update_sick_leave"(uuid, integer, date, text, date) from public, anon;
grant execute on function "better_supabase"."update_sick_leave"(uuid, integer, date, text, date) to authenticated, service_role;

-- Closes an open case: the person is back on returned_on (today by default).
create or replace function "better_supabase"."recover_sick_leave"(case_id uuid, returned_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = recover_sick_leave.case_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.manage'), false)
      or (v_row."user_id" = (select auth.uid()) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.report'), false))) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the person has already recovered' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_CLOSED';
  end if;
  begin
    update "better_supabase"."sick_leave_cases" x set "status" = 'recovered', "returned_on" = coalesce(recover_sick_leave.returned_on, current_date), "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'the person cannot be back before the first sick day' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."recover_sick_leave"(uuid, date) from public, anon;
grant execute on function "better_supabase"."recover_sick_leave"(uuid, date) to authenticated, service_role;

-- A case with its history.
create or replace function "better_supabase"."get_sick_leave_case"(case_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = get_sick_leave_case.case_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.read'), false) or v_row."user_id" = (select auth.uid())) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_sick_leave_case"(uuid) from public, anon;
grant execute on function "better_supabase"."get_sick_leave_case"(uuid) to authenticated, service_role;

-- The organization's cases, newest first, by status and person. Needs
-- sick_leave.read; a person lists their own without it.
create or replace function "better_supabase"."list_sick_leave"(tenant uuid, status text default null, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_sick_leave.tenant, 'sick_leave.read'), false)
    or (list_sick_leave.user_id is not null and list_sick_leave.user_id = (select auth.uid()))) then
    raise exception 'not allowed to read sick leave' using errcode = '42501', hint = 'SICK_LEAVE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id",
      'startedOn', x."started_on", 'expectedReturnOn', x."expected_return_on", 'returnedOn', x."returned_on",
      'status', x."status", 'absenceBps', x."absence_bps", 'note', x."note",
      'reportedBy', x."reported_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = x."id")) order by x."started_on" desc, x."created_at" desc), '[]'::jsonb)
    from "better_supabase"."sick_leave_cases" x
    where x."tenant_id" = list_sick_leave.tenant
      and (list_sick_leave.status is null or x."status" = list_sick_leave.status)
      and (list_sick_leave.user_id is null or x."user_id" = list_sick_leave.user_id)
  );
end;
$$;
revoke execute on function "better_supabase"."list_sick_leave"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."list_sick_leave"(uuid, text, uuid) to authenticated, service_role;

-- How long a case lasts: calendar days, and working days (Monday to Friday)
-- less the public holidays of a country and region when public holidays are
-- installed. An open case counts to today.
create or replace function "better_supabase"."sick_leave_days"(case_id uuid, country text default null, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
  v_until date;
  v_working integer;
  v_holidays integer;
begin
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = sick_leave_days.case_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.read'), false) or v_row."user_id" = (select auth.uid())) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  v_until := coalesce(v_row."returned_on" - 1, current_date);
  if v_until < v_row."started_on" then
    v_until := v_row."started_on" - 1;
  end if;
  select count(*) filter (where extract(isodow from d) < 6),
    0
  into v_working, v_holidays
  from generate_series(v_row."started_on", v_until, interval '1 day') d;
  return jsonb_build_object('caseId', v_row."id", 'calendarDays', greatest(v_until - v_row."started_on" + 1, 0),
    'workingDays', v_working - v_holidays, 'publicHolidays', v_holidays);
end;
$$;
revoke execute on function "better_supabase"."sick_leave_days"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."sick_leave_days"(uuid, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."sick_leave_cases" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sick_leave_cases" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sick_leave_cases" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sick_leave_cases" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sick_leave_updates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sick_leave_updates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sick_leave_updates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sick_leave_updates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "sick_leave_updates_tenant_idx" on "better_supabase"."sick_leave_updates" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."sick_leave_cases"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What sick-leave declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_sick_leave"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"sick-leave","level":3,"operations":{"read":"sick_leave.read","report":"sick_leave.report","manage":"sick_leave.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_sick_leave"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_sick_leave"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_204_sick_leave.sql
-- better-supabase module: sick-leave
-- @bsb-block-data sick-leave
-- @bsb-hash sha256:2153f6deb8a7cdf5155351d8a9b85da04c7e732f1b54eee975693d182330b1cf
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sick-leave', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_204_sick_leave.sql
-- better-supabase module: sick-leave
-- @bsb-block sick-leave@2 managed
-- @bsb-hash sha256:9ad09f7da07b2afffaada6df6115e3b82faf0bcaf511203f81720054db00f9d8
-- Sick leave cases per person with a partial-sickness share, an expected return, a history of changes and the working days a case covers net of public holidays. No diagnosis is stored.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Sick leave: a case per absence with a partial-sickness share, an expected
-- return and a history, and the working days it covers net of public
-- holidays. No diagnosis is stored.

-- A person's absence through illness, from the first sick day to recovery.
-- It records dates and how much of the work the person can do, never the
-- illness: the note is for logistics, such as how to reach the person.
create table "better_supabase"."sick_leave_cases" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid not null,
  "started_on" date not null,
  "expected_return_on" date,
  "returned_on" date,
  "status" text not null default 'open' constraint bsb_sick_leave_cases_status_check check ("status" in ('open', 'recovered')),
  -- How much of the person's work is out, in basis points: 10000 is fully
  -- sick, 5000 half.
  "absence_bps" integer not null default 10000 constraint bsb_sick_leave_cases_absence_bps_check check ("absence_bps" >= 1 and "absence_bps" <= 10000),
  "note" text constraint bsb_sick_leave_cases_note_check check ("note" is null or length("note") <= 500),
  "reported_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_sick_leave_cases_check check ("expected_return_on" is null or "expected_return_on" >= "started_on"),
  constraint bsb_sick_leave_cases_check1 check ("returned_on" is null or "returned_on" >= "started_on"),
  constraint bsb_sick_leave_cases_check2 check (("status" = 'recovered') = ("returned_on" is not null))
);
create unique index "sick_leave_cases_open_key" on "better_supabase"."sick_leave_cases" ("tenant_id", "user_id") where "status" = 'open';
create index "sick_leave_cases_user_idx" on "better_supabase"."sick_leave_cases" ("tenant_id", "user_id", "started_on" desc);
alter table "better_supabase"."sick_leave_cases" enable row level security;
revoke all on "better_supabase"."sick_leave_cases" from public, anon, authenticated;
grant select on "better_supabase"."sick_leave_cases" to authenticated;
grant all on "better_supabase"."sick_leave_cases" to service_role;
create policy bsb_sick_leave_cases_read on "better_supabase"."sick_leave_cases"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))) or "user_id" = (select auth.uid()));

-- The changes to a case: the share of work out and the expected return as they were
-- set on a day, kept so the history of the absence can be read back.
create table "better_supabase"."sick_leave_updates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "case_id" uuid not null references "better_supabase"."sick_leave_cases" ("id") on delete cascade,
  "on_date" date not null,
  "absence_bps" integer not null constraint bsb_sick_leave_updates_absence_bps_check check ("absence_bps" >= 1 and "absence_bps" <= 10000),
  "expected_return_on" date,
  "note" text constraint bsb_sick_leave_updates_note_check check ("note" is null or length("note") <= 500),
  "created_by" uuid,
  "created_at" timestamptz not null default now()
);
create index "sick_leave_updates_case_idx" on "better_supabase"."sick_leave_updates" ("case_id", "on_date", "created_at");
alter table "better_supabase"."sick_leave_updates" enable row level security;
revoke all on "better_supabase"."sick_leave_updates" from public, anon, authenticated;
grant select on "better_supabase"."sick_leave_updates" to authenticated;
grant all on "better_supabase"."sick_leave_updates" to service_role;
create policy bsb_sick_leave_updates_read on "better_supabase"."sick_leave_updates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))));

-- Reports a person sick from started_on (today by default): fully, or for a
-- share of their work (absence_bps). The person is the caller by default; reporting
-- for someone else needs sick_leave.manage. A person has one open case.

create or replace function "better_supabase"."report_sick"(tenant uuid, user_id uuid default null, started_on date default null, expected_return_on date default null, absence_bps integer default 10000, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := coalesce(report_sick.user_id, (select auth.uid()));
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'name the person who is sick' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', report_sick.tenant, 'sick_leave.manage'), false)
    or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', report_sick.tenant, 'sick_leave.report'), false))) then
    raise exception 'not allowed to manage this sick leave' using errcode = '42501', hint = 'SICK_LEAVE_FORBIDDEN';
  end if;
  begin
    insert into "better_supabase"."sick_leave_cases" ("tenant_id", "user_id", "started_on", "expected_return_on", "absence_bps", "note", "reported_by")
    values (report_sick.tenant, v_user, coalesce(report_sick.started_on, current_date), report_sick.expected_return_on,
      coalesce(report_sick.absence_bps, 10000), nullif(trim(report_sick.note), ''), (select auth.uid()))
    returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person already has an open sick leave case' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_OPEN';
    when check_violation then
      raise exception 'the expected return is not before the start, the share is 1 to 10000 basis points and the note is up to 500 characters' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  insert into "better_supabase"."sick_leave_updates" ("tenant_id", "case_id", "on_date", "absence_bps", "expected_return_on", "note", "created_by")
  values (v_row."tenant_id", v_row."id", v_row."started_on", v_row."absence_bps", v_row."expected_return_on", null, (select auth.uid()));
  perform "better_supabase".emit_event('sick_leave.reported', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'userId', v_row."user_id", 'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on", 'absenceBps', v_row."absence_bps", 'status', v_row."status"), 'sick-leave-cases/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/sick-leave');
  perform better_supabase.audit_event(
    event_type => 'sick_leave.reported',
    category => 'data',
    target_type => 'sick_leave_case',
    record_id => v_row."id"::text,
    target_label => v_row."user_id"::text,
    summary => 'reported sick leave',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'userId', v_row."user_id", 'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on", 'absenceBps', v_row."absence_bps", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."report_sick"(uuid, uuid, date, date, integer, text) from public, anon;
grant execute on function "better_supabase"."report_sick"(uuid, uuid, date, date, integer, text) to authenticated, service_role;

-- Changes an open case: the share of work out and the expected return, as of a
-- day (today by default). What it leaves out stays as it was.
create or replace function "better_supabase"."update_sick_leave"(case_id uuid, absence_bps integer default null, expected_return_on date default null, note text default null, on_date date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = update_sick_leave.case_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.manage'), false)
      or (v_row."user_id" = (select auth.uid()) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.report'), false))) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the person has recovered; report a new case' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_CLOSED';
  end if;
  begin
    update "better_supabase"."sick_leave_cases" x set "absence_bps" = coalesce(update_sick_leave.absence_bps, x."absence_bps"),
      "expected_return_on" = coalesce(update_sick_leave.expected_return_on, x."expected_return_on"),
      "note" = coalesce(nullif(trim(update_sick_leave.note), ''), x."note"), "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'the expected return is not before the start, the share is 1 to 10000 basis points and the note is up to 500 characters' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  insert into "better_supabase"."sick_leave_updates" ("tenant_id", "case_id", "on_date", "absence_bps", "expected_return_on", "note", "created_by")
  values (v_row."tenant_id", v_row."id", coalesce(update_sick_leave.on_date, current_date), v_row."absence_bps", v_row."expected_return_on", nullif(trim(update_sick_leave.note), ''), (select auth.uid()));
  perform "better_supabase".emit_event('sick_leave.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'userId', v_row."user_id", 'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on", 'absenceBps', v_row."absence_bps", 'status', v_row."status"), 'sick-leave-cases/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/sick-leave');
  perform better_supabase.audit_event(
    event_type => 'sick_leave.updated',
    category => 'data',
    target_type => 'sick_leave_case',
    record_id => v_row."id"::text,
    target_label => v_row."user_id"::text,
    summary => 'updated sick leave',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'userId', v_row."user_id", 'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on", 'absenceBps', v_row."absence_bps", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."update_sick_leave"(uuid, integer, date, text, date) from public, anon;
grant execute on function "better_supabase"."update_sick_leave"(uuid, integer, date, text, date) to authenticated, service_role;

-- Closes an open case: the person is back on returned_on (today by default).
create or replace function "better_supabase"."recover_sick_leave"(case_id uuid, returned_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = recover_sick_leave.case_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.manage'), false)
      or (v_row."user_id" = (select auth.uid()) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.report'), false))) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the person has already recovered' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_CLOSED';
  end if;
  begin
    update "better_supabase"."sick_leave_cases" x set "status" = 'recovered', "returned_on" = coalesce(recover_sick_leave.returned_on, current_date), "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'the person cannot be back before the first sick day' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  perform "better_supabase".emit_event('sick_leave.recovered', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'userId', v_row."user_id", 'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on", 'absenceBps', v_row."absence_bps", 'status', v_row."status"), 'sick-leave-cases/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/sick-leave');
  perform better_supabase.audit_event(
    event_type => 'sick_leave.recovered',
    category => 'data',
    target_type => 'sick_leave_case',
    record_id => v_row."id"::text,
    target_label => v_row."user_id"::text,
    summary => 'recorded a recovery',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'userId', v_row."user_id", 'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on", 'absenceBps', v_row."absence_bps", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."recover_sick_leave"(uuid, date) from public, anon;
grant execute on function "better_supabase"."recover_sick_leave"(uuid, date) to authenticated, service_role;

-- A case with its history.
create or replace function "better_supabase"."get_sick_leave_case"(case_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = get_sick_leave_case.case_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.read'), false) or v_row."user_id" = (select auth.uid())) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_sick_leave_case"(uuid) from public, anon;
grant execute on function "better_supabase"."get_sick_leave_case"(uuid) to authenticated, service_role;

-- The organization's cases, newest first, by status and person. Needs
-- sick_leave.read; a person lists their own without it.
create or replace function "better_supabase"."list_sick_leave"(tenant uuid, status text default null, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_sick_leave.tenant, 'sick_leave.read'), false)
    or (list_sick_leave.user_id is not null and list_sick_leave.user_id = (select auth.uid()))) then
    raise exception 'not allowed to read sick leave' using errcode = '42501', hint = 'SICK_LEAVE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id",
      'startedOn', x."started_on", 'expectedReturnOn', x."expected_return_on", 'returnedOn', x."returned_on",
      'status', x."status", 'absenceBps', x."absence_bps", 'note', x."note",
      'reportedBy', x."reported_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = x."id")) order by x."started_on" desc, x."created_at" desc), '[]'::jsonb)
    from "better_supabase"."sick_leave_cases" x
    where x."tenant_id" = list_sick_leave.tenant
      and (list_sick_leave.status is null or x."status" = list_sick_leave.status)
      and (list_sick_leave.user_id is null or x."user_id" = list_sick_leave.user_id)
  );
end;
$$;
revoke execute on function "better_supabase"."list_sick_leave"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."list_sick_leave"(uuid, text, uuid) to authenticated, service_role;

-- How long a case lasts: calendar days, and working days (Monday to Friday)
-- less the public holidays of a country and region when public holidays are
-- installed. An open case counts to today.
create or replace function "better_supabase"."sick_leave_days"(case_id uuid, country text default null, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
  v_until date;
  v_working integer;
  v_holidays integer;
begin
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = sick_leave_days.case_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.read'), false) or v_row."user_id" = (select auth.uid())) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  v_until := coalesce(v_row."returned_on" - 1, current_date);
  if v_until < v_row."started_on" then
    v_until := v_row."started_on" - 1;
  end if;
  select count(*) filter (where extract(isodow from d) < 6),
    count(*) filter (where extract(isodow from d) < 6 and sick_leave_days.country is not null
      and "better_supabase"."public_holiday_name"(v_row."tenant_id", d::date, sick_leave_days.country, sick_leave_days.region) is not null)
  into v_working, v_holidays
  from generate_series(v_row."started_on", v_until, interval '1 day') d;
  return jsonb_build_object('caseId', v_row."id", 'calendarDays', greatest(v_until - v_row."started_on" + 1, 0),
    'workingDays', v_working - v_holidays, 'publicHolidays', v_holidays);
end;
$$;
revoke execute on function "better_supabase"."sick_leave_days"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."sick_leave_days"(uuid, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."sick_leave_cases" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sick_leave_cases" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sick_leave_cases" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sick_leave_cases" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sick_leave_updates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sick_leave_updates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sick_leave_updates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sick_leave_updates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "sick_leave_updates_tenant_idx" on "better_supabase"."sick_leave_updates" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."sick_leave_cases"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What sick-leave declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_sick_leave"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"sick-leave","level":3,"operations":{"read":"sick_leave.read","report":"sick_leave.report","manage":"sick_leave.manage"},"tables":[
  {"name":"better_supabase.sick_leave_cases","table":"\"better_supabase\".\"sick_leave_cases\"","user":"reported_by","tenant":"tenant_id"},
  {"name":"better_supabase.sick_leave_updates","table":"\"better_supabase\".\"sick_leave_updates\"","tenant":"tenant_id"}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_sick_leave"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_sick_leave"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.sick_leave_cases deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"sick_leave_case","event_prefix":"sick_leave_case"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_204_sick_leave.sql
-- better-supabase module: sick-leave
-- @bsb-block-data sick-leave
-- @bsb-hash sha256:2153f6deb8a7cdf5155351d8a9b85da04c7e732f1b54eee975693d182330b1cf
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sick-leave', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_204_sick_leave.sql
-- better-supabase module: sick-leave
-- @bsb-block sick-leave@2 managed
-- @bsb-hash sha256:57d0f6be9f433dadb9fa4b026ec04cff20c631fd8f0bac00397f913af3d0091b
-- Sick leave cases per person with a partial-sickness share, an expected return, a history of changes and the working days a case covers net of public holidays. No diagnosis is stored.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Sick leave: a case per absence with a partial-sickness share, an expected
-- return and a history, and the working days it covers net of public
-- holidays. No diagnosis is stored.

-- A person's absence through illness, from the first sick day to recovery.
-- It records dates and how much of the work the person can do, never the
-- illness: the note is for logistics, such as how to reach the person.
create table "app_private"."sick_leave_cases" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid not null,
  "started_on" date not null,
  "expected_return_on" date,
  "returned_on" date,
  "status" text not null default 'open' constraint bsb_sick_leave_cases_status_check check ("status" in ('open', 'recovered')),
  -- How much of the person's work is out, in basis points: 10000 is fully
  -- sick, 5000 half.
  "absence_bps" integer not null default 10000 constraint bsb_sick_leave_cases_absence_bps_check check ("absence_bps" >= 1 and "absence_bps" <= 10000),
  "note" text constraint bsb_sick_leave_cases_note_check check ("note" is null or length("note") <= 500),
  "reported_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_sick_leave_cases_check check ("expected_return_on" is null or "expected_return_on" >= "started_on"),
  constraint bsb_sick_leave_cases_check1 check ("returned_on" is null or "returned_on" >= "started_on"),
  constraint bsb_sick_leave_cases_check2 check (("status" = 'recovered') = ("returned_on" is not null))
);
create unique index "sick_leave_cases_open_key" on "app_private"."sick_leave_cases" ("tenant_id", "user_id") where "status" = 'open';
create index "sick_leave_cases_user_idx" on "app_private"."sick_leave_cases" ("tenant_id", "user_id", "started_on" desc);
alter table "app_private"."sick_leave_cases" enable row level security;
revoke all on "app_private"."sick_leave_cases" from public, anon, authenticated;
grant select on "app_private"."sick_leave_cases" to authenticated;
grant all on "app_private"."sick_leave_cases" to service_role;
create policy bsb_sick_leave_cases_read on "app_private"."sick_leave_cases"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))) or "user_id" = (select auth.uid()));

-- The changes to a case: the share of work out and the expected return as they were
-- set on a day, kept so the history of the absence can be read back.
create table "app_private"."sick_leave_updates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "case_id" uuid not null references "app_private"."sick_leave_cases" ("id") on delete cascade,
  "on_date" date not null,
  "absence_bps" integer not null constraint bsb_sick_leave_updates_absence_bps_check check ("absence_bps" >= 1 and "absence_bps" <= 10000),
  "expected_return_on" date,
  "note" text constraint bsb_sick_leave_updates_note_check check ("note" is null or length("note") <= 500),
  "created_by" uuid,
  "created_at" timestamptz not null default now()
);
create index "sick_leave_updates_case_idx" on "app_private"."sick_leave_updates" ("case_id", "on_date", "created_at");
alter table "app_private"."sick_leave_updates" enable row level security;
revoke all on "app_private"."sick_leave_updates" from public, anon, authenticated;
grant select on "app_private"."sick_leave_updates" to authenticated;
grant all on "app_private"."sick_leave_updates" to service_role;
create policy bsb_sick_leave_updates_read on "app_private"."sick_leave_updates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))));

-- Reports a person sick from started_on (today by default): fully, or for a
-- share of their work (absence_bps). The person is the caller by default; reporting
-- for someone else needs sick_leave.manage. A person has one open case.

create or replace function "app_private"."report_sick"(tenant uuid, user_id uuid default null, started_on date default null, expected_return_on date default null, absence_bps integer default 10000, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := coalesce(report_sick.user_id, (select auth.uid()));
  v_row "app_private"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'name the person who is sick' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', report_sick.tenant, 'sick_leave.manage'), false)
    or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', report_sick.tenant, 'sick_leave.report'), false))) then
    raise exception 'not allowed to manage this sick leave' using errcode = '42501', hint = 'SICK_LEAVE_FORBIDDEN';
  end if;
  begin
    insert into "app_private"."sick_leave_cases" ("tenant_id", "user_id", "started_on", "expected_return_on", "absence_bps", "note", "reported_by")
    values (report_sick.tenant, v_user, coalesce(report_sick.started_on, current_date), report_sick.expected_return_on,
      coalesce(report_sick.absence_bps, 10000), nullif(trim(report_sick.note), ''), (select auth.uid()))
    returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person already has an open sick leave case' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_OPEN';
    when check_violation then
      raise exception 'the expected return is not before the start, the share is 1 to 10000 basis points and the note is up to 500 characters' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  insert into "app_private"."sick_leave_updates" ("tenant_id", "case_id", "on_date", "absence_bps", "expected_return_on", "note", "created_by")
  values (v_row."tenant_id", v_row."id", v_row."started_on", v_row."absence_bps", v_row."expected_return_on", null, (select auth.uid()));
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "app_private"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "app_private"."report_sick"(uuid, uuid, date, date, integer, text) from public, anon;
grant execute on function "app_private"."report_sick"(uuid, uuid, date, date, integer, text) to authenticated, service_role;

-- Changes an open case: the share of work out and the expected return, as of a
-- day (today by default). What it leaves out stays as it was.
create or replace function "app_private"."update_sick_leave"(case_id uuid, absence_bps integer default null, expected_return_on date default null, note text default null, on_date date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."sick_leave_cases" x where x."id" = update_sick_leave.case_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.manage'), false)
      or (v_row."user_id" = (select auth.uid()) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.report'), false))) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the person has recovered; report a new case' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_CLOSED';
  end if;
  begin
    update "app_private"."sick_leave_cases" x set "absence_bps" = coalesce(update_sick_leave.absence_bps, x."absence_bps"),
      "expected_return_on" = coalesce(update_sick_leave.expected_return_on, x."expected_return_on"),
      "note" = coalesce(nullif(trim(update_sick_leave.note), ''), x."note"), "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'the expected return is not before the start, the share is 1 to 10000 basis points and the note is up to 500 characters' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  insert into "app_private"."sick_leave_updates" ("tenant_id", "case_id", "on_date", "absence_bps", "expected_return_on", "note", "created_by")
  values (v_row."tenant_id", v_row."id", coalesce(update_sick_leave.on_date, current_date), v_row."absence_bps", v_row."expected_return_on", nullif(trim(update_sick_leave.note), ''), (select auth.uid()));
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "app_private"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "app_private"."update_sick_leave"(uuid, integer, date, text, date) from public, anon;
grant execute on function "app_private"."update_sick_leave"(uuid, integer, date, text, date) to authenticated, service_role;

-- Closes an open case: the person is back on returned_on (today by default).
create or replace function "app_private"."recover_sick_leave"(case_id uuid, returned_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."sick_leave_cases" x where x."id" = recover_sick_leave.case_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.manage'), false)
      or (v_row."user_id" = (select auth.uid()) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.report'), false))) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the person has already recovered' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_CLOSED';
  end if;
  begin
    update "app_private"."sick_leave_cases" x set "status" = 'recovered', "returned_on" = coalesce(recover_sick_leave.returned_on, current_date), "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'the person cannot be back before the first sick day' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "app_private"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "app_private"."recover_sick_leave"(uuid, date) from public, anon;
grant execute on function "app_private"."recover_sick_leave"(uuid, date) to authenticated, service_role;

-- A case with its history.
create or replace function "app_private"."get_sick_leave_case"(case_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."sick_leave_cases"%rowtype;
begin
  select * into v_row from "app_private"."sick_leave_cases" x where x."id" = get_sick_leave_case.case_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.read'), false) or v_row."user_id" = (select auth.uid())) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "app_private"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "app_private"."get_sick_leave_case"(uuid) from public, anon;
grant execute on function "app_private"."get_sick_leave_case"(uuid) to authenticated, service_role;

-- The organization's cases, newest first, by status and person. Needs
-- sick_leave.read; a person lists their own without it.
create or replace function "app_private"."list_sick_leave"(tenant uuid, status text default null, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_sick_leave.tenant, 'sick_leave.read'), false)
    or (list_sick_leave.user_id is not null and list_sick_leave.user_id = (select auth.uid()))) then
    raise exception 'not allowed to read sick leave' using errcode = '42501', hint = 'SICK_LEAVE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id",
      'startedOn', x."started_on", 'expectedReturnOn', x."expected_return_on", 'returnedOn', x."returned_on",
      'status', x."status", 'absenceBps', x."absence_bps", 'note', x."note",
      'reportedBy', x."reported_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "app_private"."sick_leave_updates" y where y."case_id" = x."id")) order by x."started_on" desc, x."created_at" desc), '[]'::jsonb)
    from "app_private"."sick_leave_cases" x
    where x."tenant_id" = list_sick_leave.tenant
      and (list_sick_leave.status is null or x."status" = list_sick_leave.status)
      and (list_sick_leave.user_id is null or x."user_id" = list_sick_leave.user_id)
  );
end;
$$;
revoke execute on function "app_private"."list_sick_leave"(uuid, text, uuid) from public, anon;
grant execute on function "app_private"."list_sick_leave"(uuid, text, uuid) to authenticated, service_role;

-- How long a case lasts: calendar days, and working days (Monday to Friday)
-- less the public holidays of a country and region when public holidays are
-- installed. An open case counts to today.
create or replace function "app_private"."sick_leave_days"(case_id uuid, country text default null, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."sick_leave_cases"%rowtype;
  v_until date;
  v_working integer;
  v_holidays integer;
begin
  select * into v_row from "app_private"."sick_leave_cases" x where x."id" = sick_leave_days.case_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.read'), false) or v_row."user_id" = (select auth.uid())) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  v_until := coalesce(v_row."returned_on" - 1, current_date);
  if v_until < v_row."started_on" then
    v_until := v_row."started_on" - 1;
  end if;
  select count(*) filter (where extract(isodow from d) < 6),
    0
  into v_working, v_holidays
  from generate_series(v_row."started_on", v_until, interval '1 day') d;
  return jsonb_build_object('caseId', v_row."id", 'calendarDays', greatest(v_until - v_row."started_on" + 1, 0),
    'workingDays', v_working - v_holidays, 'publicHolidays', v_holidays);
end;
$$;
revoke execute on function "app_private"."sick_leave_days"(uuid, text, text) from public, anon;
grant execute on function "app_private"."sick_leave_days"(uuid, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."sick_leave_cases" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "app_private"."sick_leave_cases" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."sick_leave_cases" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."sick_leave_cases" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."sick_leave_updates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."sick_leave_updates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."sick_leave_updates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."sick_leave_updates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "sick_leave_updates_tenant_idx" on "app_private"."sick_leave_updates" ("tenant_id");

create trigger bsb_updated_at before update on "app_private"."sick_leave_cases"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What sick-leave declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_sick_leave"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"sick-leave","level":3,"operations":{"read":"sick_leave.read","report":"sick_leave.report","manage":"sick_leave.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_sick_leave"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_sick_leave"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_204_sick_leave.sql
-- better-supabase module: sick-leave
-- @bsb-block-data sick-leave
-- @bsb-hash sha256:2153f6deb8a7cdf5155351d8a9b85da04c7e732f1b54eee975693d182330b1cf
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sick-leave', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_204_sick_leave.sql
-- better-supabase module: sick-leave
-- @bsb-block sick-leave@2 managed
-- @bsb-hash sha256:597229b2348010eec41bb407f726b89ee885118e8fc819a6979c55a14181bd76
-- Sick leave cases per person with a partial-sickness share, an expected return, a history of changes and the working days a case covers net of public holidays. No diagnosis is stored.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Sick leave: a case per absence with a partial-sickness share, an expected
-- return and a history, and the working days it covers net of public
-- holidays. No diagnosis is stored.

-- A person's absence through illness, from the first sick day to recovery.
-- It records dates and how much of the work the person can do, never the
-- illness: the note is for logistics, such as how to reach the person.
create table "better_supabase"."sick_leave_cases" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid not null,
  "started_on" date not null,
  "expected_return_on" date,
  "returned_on" date,
  "status" text not null default 'open' constraint bsb_sick_leave_cases_status_check check ("status" in ('open', 'recovered')),
  -- How much of the person's work is out, in basis points: 10000 is fully
  -- sick, 5000 half.
  "absence_bps" integer not null default 10000 constraint bsb_sick_leave_cases_absence_bps_check check ("absence_bps" >= 1 and "absence_bps" <= 10000),
  "note" text constraint bsb_sick_leave_cases_note_check check ("note" is null or length("note") <= 500),
  "reported_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_sick_leave_cases_check check ("expected_return_on" is null or "expected_return_on" >= "started_on"),
  constraint bsb_sick_leave_cases_check1 check ("returned_on" is null or "returned_on" >= "started_on"),
  constraint bsb_sick_leave_cases_check2 check (("status" = 'recovered') = ("returned_on" is not null))
);
create unique index "sick_leave_cases_open_key" on "better_supabase"."sick_leave_cases" ("tenant_id", "user_id") where "status" = 'open';
create index "sick_leave_cases_user_idx" on "better_supabase"."sick_leave_cases" ("tenant_id", "user_id", "started_on" desc);
alter table "better_supabase"."sick_leave_cases" enable row level security;
revoke all on "better_supabase"."sick_leave_cases" from public, anon, authenticated;
grant select on "better_supabase"."sick_leave_cases" to authenticated;
grant all on "better_supabase"."sick_leave_cases" to service_role;
create policy bsb_sick_leave_cases_read on "better_supabase"."sick_leave_cases"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))) or "user_id" = (select auth.uid()));

-- The changes to a case: the share of work out and the expected return as they were
-- set on a day, kept so the history of the absence can be read back.
create table "better_supabase"."sick_leave_updates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "case_id" uuid not null references "better_supabase"."sick_leave_cases" ("id") on delete cascade,
  "on_date" date not null,
  "absence_bps" integer not null constraint bsb_sick_leave_updates_absence_bps_check check ("absence_bps" >= 1 and "absence_bps" <= 10000),
  "expected_return_on" date,
  "note" text constraint bsb_sick_leave_updates_note_check check ("note" is null or length("note") <= 500),
  "created_by" uuid,
  "created_at" timestamptz not null default now()
);
create index "sick_leave_updates_case_idx" on "better_supabase"."sick_leave_updates" ("case_id", "on_date", "created_at");
alter table "better_supabase"."sick_leave_updates" enable row level security;
revoke all on "better_supabase"."sick_leave_updates" from public, anon, authenticated;
grant select on "better_supabase"."sick_leave_updates" to authenticated;
grant all on "better_supabase"."sick_leave_updates" to service_role;
create policy bsb_sick_leave_updates_read on "better_supabase"."sick_leave_updates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))));

-- Reports a person sick from started_on (today by default): fully, or for a
-- share of their work (absence_bps). The person is the caller by default; reporting
-- for someone else needs sick_leave.manage. A person has one open case.

create or replace function "better_supabase"."report_sick"(tenant uuid, user_id uuid default null, started_on date default null, expected_return_on date default null, absence_bps integer default 10000, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := coalesce(report_sick.user_id, (select auth.uid()));
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'name the person who is sick' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', report_sick.tenant, 'sick_leave.manage'), false)
    or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', report_sick.tenant, 'sick_leave.report'), false))) then
    raise exception 'not allowed to manage this sick leave' using errcode = '42501', hint = 'SICK_LEAVE_FORBIDDEN';
  end if;
  begin
    insert into "better_supabase"."sick_leave_cases" ("tenant_id", "user_id", "started_on", "expected_return_on", "absence_bps", "note", "reported_by")
    values (report_sick.tenant, v_user, coalesce(report_sick.started_on, current_date), report_sick.expected_return_on,
      coalesce(report_sick.absence_bps, 10000), nullif(trim(report_sick.note), ''), (select auth.uid()))
    returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person already has an open sick leave case' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_OPEN';
    when check_violation then
      raise exception 'the expected return is not before the start, the share is 1 to 10000 basis points and the note is up to 500 characters' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  insert into "better_supabase"."sick_leave_updates" ("tenant_id", "case_id", "on_date", "absence_bps", "expected_return_on", "note", "created_by")
  values (v_row."tenant_id", v_row."id", v_row."started_on", v_row."absence_bps", v_row."expected_return_on", null, (select auth.uid()));
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."report_sick"(uuid, uuid, date, date, integer, text) from public, anon;
grant execute on function "better_supabase"."report_sick"(uuid, uuid, date, date, integer, text) to authenticated, service_role;

-- Changes an open case: the share of work out and the expected return, as of a
-- day (today by default). What it leaves out stays as it was.
create or replace function "better_supabase"."update_sick_leave"(case_id uuid, absence_bps integer default null, expected_return_on date default null, note text default null, on_date date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = update_sick_leave.case_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.manage'), false)
      or (v_row."user_id" = (select auth.uid()) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.report'), false))) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the person has recovered; report a new case' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_CLOSED';
  end if;
  begin
    update "better_supabase"."sick_leave_cases" x set "absence_bps" = coalesce(update_sick_leave.absence_bps, x."absence_bps"),
      "expected_return_on" = coalesce(update_sick_leave.expected_return_on, x."expected_return_on"),
      "note" = coalesce(nullif(trim(update_sick_leave.note), ''), x."note"), "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'the expected return is not before the start, the share is 1 to 10000 basis points and the note is up to 500 characters' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  insert into "better_supabase"."sick_leave_updates" ("tenant_id", "case_id", "on_date", "absence_bps", "expected_return_on", "note", "created_by")
  values (v_row."tenant_id", v_row."id", coalesce(update_sick_leave.on_date, current_date), v_row."absence_bps", v_row."expected_return_on", nullif(trim(update_sick_leave.note), ''), (select auth.uid()));
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."update_sick_leave"(uuid, integer, date, text, date) from public, anon;
grant execute on function "better_supabase"."update_sick_leave"(uuid, integer, date, text, date) to authenticated, service_role;

-- Closes an open case: the person is back on returned_on (today by default).
create or replace function "better_supabase"."recover_sick_leave"(case_id uuid, returned_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = recover_sick_leave.case_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.manage'), false)
      or (v_row."user_id" = (select auth.uid()) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.report'), false))) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the person has already recovered' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_CLOSED';
  end if;
  begin
    update "better_supabase"."sick_leave_cases" x set "status" = 'recovered', "returned_on" = coalesce(recover_sick_leave.returned_on, current_date), "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'the person cannot be back before the first sick day' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."recover_sick_leave"(uuid, date) from public, anon;
grant execute on function "better_supabase"."recover_sick_leave"(uuid, date) to authenticated, service_role;

-- A case with its history.
create or replace function "better_supabase"."get_sick_leave_case"(case_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = get_sick_leave_case.case_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.read'), false) or v_row."user_id" = (select auth.uid())) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_sick_leave_case"(uuid) from public, anon;
grant execute on function "better_supabase"."get_sick_leave_case"(uuid) to authenticated, service_role;

-- The organization's cases, newest first, by status and person. Needs
-- sick_leave.read; a person lists their own without it.
create or replace function "better_supabase"."list_sick_leave"(tenant uuid, status text default null, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_sick_leave.tenant, 'sick_leave.read'), false)
    or (list_sick_leave.user_id is not null and list_sick_leave.user_id = (select auth.uid()))) then
    raise exception 'not allowed to read sick leave' using errcode = '42501', hint = 'SICK_LEAVE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id",
      'startedOn', x."started_on", 'expectedReturnOn', x."expected_return_on", 'returnedOn', x."returned_on",
      'status', x."status", 'absenceBps', x."absence_bps", 'note', x."note",
      'reportedBy', x."reported_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = x."id")) order by x."started_on" desc, x."created_at" desc), '[]'::jsonb)
    from "better_supabase"."sick_leave_cases" x
    where x."tenant_id" = list_sick_leave.tenant
      and (list_sick_leave.status is null or x."status" = list_sick_leave.status)
      and (list_sick_leave.user_id is null or x."user_id" = list_sick_leave.user_id)
  );
end;
$$;
revoke execute on function "better_supabase"."list_sick_leave"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."list_sick_leave"(uuid, text, uuid) to authenticated, service_role;

-- How long a case lasts: calendar days, and working days (Monday to Friday)
-- less the public holidays of a country and region when public holidays are
-- installed. An open case counts to today.
create or replace function "better_supabase"."sick_leave_days"(case_id uuid, country text default null, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
  v_until date;
  v_working integer;
  v_holidays integer;
begin
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = sick_leave_days.case_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.read'), false) or v_row."user_id" = (select auth.uid())) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  v_until := coalesce(v_row."returned_on" - 1, current_date);
  if v_until < v_row."started_on" then
    v_until := v_row."started_on" - 1;
  end if;
  select count(*) filter (where extract(isodow from d) < 6),
    0
  into v_working, v_holidays
  from generate_series(v_row."started_on", v_until, interval '1 day') d;
  return jsonb_build_object('caseId', v_row."id", 'calendarDays', greatest(v_until - v_row."started_on" + 1, 0),
    'workingDays', v_working - v_holidays, 'publicHolidays', v_holidays);
end;
$$;
revoke execute on function "better_supabase"."sick_leave_days"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."sick_leave_days"(uuid, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."sick_leave_cases" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sick_leave_cases" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sick_leave_cases" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sick_leave_cases" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sick_leave_updates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sick_leave_updates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sick_leave_updates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sick_leave_updates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "sick_leave_updates_tenant_idx" on "better_supabase"."sick_leave_updates" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."sick_leave_cases"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What sick-leave declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_sick_leave"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"sick-leave","level":3,"operations":{"read":"sick_leave.read","report":"sick_leave.report","manage":"sick_leave.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_sick_leave"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_sick_leave"() to service_role;

-- blocks.sick-leave.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."report_sick"(tenant uuid, user_id uuid default null, started_on date default null, expected_return_on date default null, absence_bps integer default 10000, note text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."report_sick"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."report_sick"(uuid, uuid, date, date, integer, text) from public, anon;
grant execute on function "api"."report_sick"(uuid, uuid, date, date, integer, text) to authenticated, service_role;

create or replace function "api"."update_sick_leave"(case_id uuid, absence_bps integer default null, expected_return_on date default null, note text default null, on_date date default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."update_sick_leave"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."update_sick_leave"(uuid, integer, date, text, date) from public, anon;
grant execute on function "api"."update_sick_leave"(uuid, integer, date, text, date) to authenticated, service_role;

create or replace function "api"."recover_sick_leave"(case_id uuid, returned_on date default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."recover_sick_leave"($1, $2) $$;
revoke execute on function "api"."recover_sick_leave"(uuid, date) from public, anon;
grant execute on function "api"."recover_sick_leave"(uuid, date) to authenticated, service_role;

create or replace function "api"."get_sick_leave_case"(case_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_sick_leave_case"($1) $$;
revoke execute on function "api"."get_sick_leave_case"(uuid) from public, anon;
grant execute on function "api"."get_sick_leave_case"(uuid) to authenticated, service_role;

create or replace function "api"."list_sick_leave"(tenant uuid, status text default null, user_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_sick_leave"($1, $2, $3) $$;
revoke execute on function "api"."list_sick_leave"(uuid, text, uuid) from public, anon;
grant execute on function "api"."list_sick_leave"(uuid, text, uuid) to authenticated, service_role;

create or replace function "api"."sick_leave_days"(case_id uuid, country text default null, region text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."sick_leave_days"($1, $2, $3) $$;
revoke execute on function "api"."sick_leave_days"(uuid, text, text) from public, anon;
grant execute on function "api"."sick_leave_days"(uuid, text, text) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_204_sick_leave.sql
-- better-supabase module: sick-leave
-- @bsb-block-data sick-leave
-- @bsb-hash sha256:2153f6deb8a7cdf5155351d8a9b85da04c7e732f1b54eee975693d182330b1cf
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sick-leave', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_204_sick_leave.sql
-- better-supabase module: sick-leave
-- @bsb-block sick-leave@2 managed
-- @bsb-hash sha256:1bffed983cd07ff5267a8a7dd5906200814ed2047bc9b4119dd107166f32d6cf
-- Sick leave cases per person with a partial-sickness share, an expected return, a history of changes and the working days a case covers net of public holidays. No diagnosis is stored.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Sick leave: a case per absence with a partial-sickness share, an expected
-- return and a history, and the working days it covers net of public
-- holidays. No diagnosis is stored.

-- A person's absence through illness, from the first sick day to recovery.
-- It records dates and how much of the work the person can do, never the
-- illness: the note is for logistics, such as how to reach the person.
-- better_supabase.sick_leave_cases is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."sick_leave_cases" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."sick_leave_cases" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."sick_leave_cases" add column if not exists "user_id" uuid;
alter table "better_supabase"."sick_leave_cases" add column if not exists "started_on" date;
alter table "better_supabase"."sick_leave_cases" add column if not exists "expected_return_on" date;
alter table "better_supabase"."sick_leave_cases" add column if not exists "returned_on" date;
alter table "better_supabase"."sick_leave_cases" add column if not exists "status" text not null default 'open' constraint bsb_sick_leave_cases_status_check check ("status" in ('open', 'recovered'));
alter table "better_supabase"."sick_leave_cases" add column if not exists "absence_bps" integer not null default 10000 constraint bsb_sick_leave_cases_absence_bps_check check ("absence_bps" >= 1 and "absence_bps" <= 10000);
alter table "better_supabase"."sick_leave_cases" add column if not exists "note" text constraint bsb_sick_leave_cases_note_check check ("note" is null or length("note") <= 500);
alter table "better_supabase"."sick_leave_cases" add column if not exists "reported_by" uuid;
alter table "better_supabase"."sick_leave_cases" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."sick_leave_cases" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "sick_leave_cases_id_idx" on "better_supabase"."sick_leave_cases" ("id");
create unique index if not exists "sick_leave_cases_open_key" on "better_supabase"."sick_leave_cases" ("tenant_id", "user_id") where "status" = 'open';
create index if not exists "sick_leave_cases_user_idx" on "better_supabase"."sick_leave_cases" ("tenant_id", "user_id", "started_on" desc);
alter table "better_supabase"."sick_leave_cases" enable row level security;
grant select on "better_supabase"."sick_leave_cases" to authenticated;
grant all on "better_supabase"."sick_leave_cases" to service_role;
create policy bsb_sick_leave_cases_select on "better_supabase"."sick_leave_cases"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))) or "user_id" = (select auth.uid()));

-- The changes to a case: the share of work out and the expected return as they were
-- set on a day, kept so the history of the absence can be read back.
-- better_supabase.sick_leave_updates is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."sick_leave_updates" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."sick_leave_updates" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."sick_leave_updates" add column if not exists "case_id" uuid references "better_supabase"."sick_leave_cases" ("id") on delete cascade;
alter table "better_supabase"."sick_leave_updates" add column if not exists "on_date" date;
alter table "better_supabase"."sick_leave_updates" add column if not exists "absence_bps" integer constraint bsb_sick_leave_updates_absence_bps_check check ("absence_bps" >= 1 and "absence_bps" <= 10000);
alter table "better_supabase"."sick_leave_updates" add column if not exists "expected_return_on" date;
alter table "better_supabase"."sick_leave_updates" add column if not exists "note" text constraint bsb_sick_leave_updates_note_check check ("note" is null or length("note") <= 500);
alter table "better_supabase"."sick_leave_updates" add column if not exists "created_by" uuid;
alter table "better_supabase"."sick_leave_updates" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "sick_leave_updates_id_idx" on "better_supabase"."sick_leave_updates" ("id");
create index if not exists "sick_leave_updates_case_idx" on "better_supabase"."sick_leave_updates" ("case_id", "on_date", "created_at");
alter table "better_supabase"."sick_leave_updates" enable row level security;
grant select on "better_supabase"."sick_leave_updates" to authenticated;
grant all on "better_supabase"."sick_leave_updates" to service_role;
create policy bsb_sick_leave_updates_select on "better_supabase"."sick_leave_updates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))));

-- Reports a person sick from started_on (today by default): fully, or for a
-- share of their work (absence_bps). The person is the caller by default; reporting
-- for someone else needs sick_leave.manage. A person has one open case.

create or replace function "better_supabase"."report_sick"(tenant uuid, user_id uuid default null, started_on date default null, expected_return_on date default null, absence_bps integer default 10000, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := coalesce(report_sick.user_id, (select auth.uid()));
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'name the person who is sick' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', report_sick.tenant, 'sick_leave.manage'), false)
    or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', report_sick.tenant, 'sick_leave.report'), false))) then
    raise exception 'not allowed to manage this sick leave' using errcode = '42501', hint = 'SICK_LEAVE_FORBIDDEN';
  end if;
  begin
    insert into "better_supabase"."sick_leave_cases" ("tenant_id", "user_id", "started_on", "expected_return_on", "absence_bps", "note", "reported_by")
    values (report_sick.tenant, v_user, coalesce(report_sick.started_on, current_date), report_sick.expected_return_on,
      coalesce(report_sick.absence_bps, 10000), nullif(trim(report_sick.note), ''), (select auth.uid()))
    returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person already has an open sick leave case' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_OPEN';
    when check_violation then
      raise exception 'the expected return is not before the start, the share is 1 to 10000 basis points and the note is up to 500 characters' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  insert into "better_supabase"."sick_leave_updates" ("tenant_id", "case_id", "on_date", "absence_bps", "expected_return_on", "note", "created_by")
  values (v_row."tenant_id", v_row."id", v_row."started_on", v_row."absence_bps", v_row."expected_return_on", null, (select auth.uid()));
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."report_sick"(uuid, uuid, date, date, integer, text) from public, anon;
grant execute on function "better_supabase"."report_sick"(uuid, uuid, date, date, integer, text) to authenticated, service_role;

-- Changes an open case: the share of work out and the expected return, as of a
-- day (today by default). What it leaves out stays as it was.
create or replace function "better_supabase"."update_sick_leave"(case_id uuid, absence_bps integer default null, expected_return_on date default null, note text default null, on_date date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = update_sick_leave.case_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.manage'), false)
      or (v_row."user_id" = (select auth.uid()) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.report'), false))) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the person has recovered; report a new case' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_CLOSED';
  end if;
  begin
    update "better_supabase"."sick_leave_cases" x set "absence_bps" = coalesce(update_sick_leave.absence_bps, x."absence_bps"),
      "expected_return_on" = coalesce(update_sick_leave.expected_return_on, x."expected_return_on"),
      "note" = coalesce(nullif(trim(update_sick_leave.note), ''), x."note"), "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'the expected return is not before the start, the share is 1 to 10000 basis points and the note is up to 500 characters' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  insert into "better_supabase"."sick_leave_updates" ("tenant_id", "case_id", "on_date", "absence_bps", "expected_return_on", "note", "created_by")
  values (v_row."tenant_id", v_row."id", coalesce(update_sick_leave.on_date, current_date), v_row."absence_bps", v_row."expected_return_on", nullif(trim(update_sick_leave.note), ''), (select auth.uid()));
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."update_sick_leave"(uuid, integer, date, text, date) from public, anon;
grant execute on function "better_supabase"."update_sick_leave"(uuid, integer, date, text, date) to authenticated, service_role;

-- Closes an open case: the person is back on returned_on (today by default).
create or replace function "better_supabase"."recover_sick_leave"(case_id uuid, returned_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = recover_sick_leave.case_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.manage'), false)
      or (v_row."user_id" = (select auth.uid()) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.report'), false))) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the person has already recovered' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_CLOSED';
  end if;
  begin
    update "better_supabase"."sick_leave_cases" x set "status" = 'recovered', "returned_on" = coalesce(recover_sick_leave.returned_on, current_date), "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'the person cannot be back before the first sick day' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."recover_sick_leave"(uuid, date) from public, anon;
grant execute on function "better_supabase"."recover_sick_leave"(uuid, date) to authenticated, service_role;

-- A case with its history.
create or replace function "better_supabase"."get_sick_leave_case"(case_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = get_sick_leave_case.case_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.read'), false) or v_row."user_id" = (select auth.uid())) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_sick_leave_case"(uuid) from public, anon;
grant execute on function "better_supabase"."get_sick_leave_case"(uuid) to authenticated, service_role;

-- The organization's cases, newest first, by status and person. Needs
-- sick_leave.read; a person lists their own without it.
create or replace function "better_supabase"."list_sick_leave"(tenant uuid, status text default null, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_sick_leave.tenant, 'sick_leave.read'), false)
    or (list_sick_leave.user_id is not null and list_sick_leave.user_id = (select auth.uid()))) then
    raise exception 'not allowed to read sick leave' using errcode = '42501', hint = 'SICK_LEAVE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id",
      'startedOn', x."started_on", 'expectedReturnOn', x."expected_return_on", 'returnedOn', x."returned_on",
      'status', x."status", 'absenceBps', x."absence_bps", 'note', x."note",
      'reportedBy', x."reported_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = x."id")) order by x."started_on" desc, x."created_at" desc), '[]'::jsonb)
    from "better_supabase"."sick_leave_cases" x
    where x."tenant_id" = list_sick_leave.tenant
      and (list_sick_leave.status is null or x."status" = list_sick_leave.status)
      and (list_sick_leave.user_id is null or x."user_id" = list_sick_leave.user_id)
  );
end;
$$;
revoke execute on function "better_supabase"."list_sick_leave"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."list_sick_leave"(uuid, text, uuid) to authenticated, service_role;

-- How long a case lasts: calendar days, and working days (Monday to Friday)
-- less the public holidays of a country and region when public holidays are
-- installed. An open case counts to today.
create or replace function "better_supabase"."sick_leave_days"(case_id uuid, country text default null, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
  v_until date;
  v_working integer;
  v_holidays integer;
begin
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = sick_leave_days.case_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'sick_leave.read'), false) or v_row."user_id" = (select auth.uid())) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  v_until := coalesce(v_row."returned_on" - 1, current_date);
  if v_until < v_row."started_on" then
    v_until := v_row."started_on" - 1;
  end if;
  select count(*) filter (where extract(isodow from d) < 6),
    0
  into v_working, v_holidays
  from generate_series(v_row."started_on", v_until, interval '1 day') d;
  return jsonb_build_object('caseId', v_row."id", 'calendarDays', greatest(v_until - v_row."started_on" + 1, 0),
    'workingDays', v_working - v_holidays, 'publicHolidays', v_holidays);
end;
$$;
revoke execute on function "better_supabase"."sick_leave_days"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."sick_leave_days"(uuid, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."sick_leave_cases" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sick_leave_cases" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sick_leave_cases" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sick_leave_cases" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sick_leave_updates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sick_leave_updates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sick_leave_updates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sick_leave_updates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index if not exists "sick_leave_updates_tenant_idx" on "better_supabase"."sick_leave_updates" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."sick_leave_cases"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What sick-leave declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_sick_leave"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"sick-leave","level":3,"operations":{"read":"sick_leave.read","report":"sick_leave.report","manage":"sick_leave.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_sick_leave"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_sick_leave"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_204_sick_leave.sql
-- better-supabase module: sick-leave
-- @bsb-block-data sick-leave
-- @bsb-hash sha256:2153f6deb8a7cdf5155351d8a9b85da04c7e732f1b54eee975693d182330b1cf
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sick-leave', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_204_sick_leave.sql
-- better-supabase module: sick-leave
-- @bsb-block sick-leave@2 managed
-- @bsb-hash sha256:6c429a4b098d364bbf045b26e12660facf3083fb52b1ce2b8078746484d56195
-- Sick leave cases per person with a partial-sickness share, an expected return, a history of changes and the working days a case covers net of public holidays. No diagnosis is stored.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Sick leave: a case per absence with a partial-sickness share, an expected
-- return and a history, and the working days it covers net of public
-- holidays. No diagnosis is stored.

-- A person's absence through illness, from the first sick day to recovery.
-- It records dates and how much of the work the person can do, never the
-- illness: the note is for logistics, such as how to reach the person.
create table "better_supabase"."sick_leave_cases" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "user_id" uuid not null,
  "started_on" date not null,
  "expected_return_on" date,
  "returned_on" date,
  "status" text not null default 'open' constraint bsb_sick_leave_cases_status_check check ("status" in ('open', 'recovered')),
  -- How much of the person's work is out, in basis points: 10000 is fully
  -- sick, 5000 half.
  "absence_bps" integer not null default 10000 constraint bsb_sick_leave_cases_absence_bps_check check ("absence_bps" >= 1 and "absence_bps" <= 10000),
  "note" text constraint bsb_sick_leave_cases_note_check check ("note" is null or length("note") <= 500),
  "reported_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_sick_leave_cases_check check ("expected_return_on" is null or "expected_return_on" >= "started_on"),
  constraint bsb_sick_leave_cases_check1 check ("returned_on" is null or "returned_on" >= "started_on"),
  constraint bsb_sick_leave_cases_check2 check (("status" = 'recovered') = ("returned_on" is not null))
);
create unique index "sick_leave_cases_open_key" on "better_supabase"."sick_leave_cases" ("org_id", "user_id") where "status" = 'open';
create index "sick_leave_cases_user_idx" on "better_supabase"."sick_leave_cases" ("org_id", "user_id", "started_on" desc);
alter table "better_supabase"."sick_leave_cases" enable row level security;
revoke all on "better_supabase"."sick_leave_cases" from public, anon, authenticated;
grant select on "better_supabase"."sick_leave_cases" to authenticated;
grant all on "better_supabase"."sick_leave_cases" to service_role;
create policy bsb_sick_leave_cases_read on "better_supabase"."sick_leave_cases"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))) or "user_id" = (select auth.uid()));

-- The changes to a case: the share of work out and the expected return as they were
-- set on a day, kept so the history of the absence can be read back.
create table "better_supabase"."sick_leave_updates" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "case_id" uuid not null references "better_supabase"."sick_leave_cases" ("id") on delete cascade,
  "on_date" date not null,
  "absence_bps" integer not null constraint bsb_sick_leave_updates_absence_bps_check check ("absence_bps" >= 1 and "absence_bps" <= 10000),
  "expected_return_on" date,
  "note" text constraint bsb_sick_leave_updates_note_check check ("note" is null or length("note") <= 500),
  "created_by" uuid,
  "created_at" timestamptz not null default now()
);
create index "sick_leave_updates_case_idx" on "better_supabase"."sick_leave_updates" ("case_id", "on_date", "created_at");
alter table "better_supabase"."sick_leave_updates" enable row level security;
revoke all on "better_supabase"."sick_leave_updates" from public, anon, authenticated;
grant select on "better_supabase"."sick_leave_updates" to authenticated;
grant all on "better_supabase"."sick_leave_updates" to service_role;
create policy bsb_sick_leave_updates_read on "better_supabase"."sick_leave_updates"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))));

-- Reports a person sick from started_on (today by default): fully, or for a
-- share of their work (absence_bps). The person is the caller by default; reporting
-- for someone else needs sick_leave.manage. A person has one open case.

create or replace function "better_supabase"."report_sick"(tenant uuid, user_id uuid default null, started_on date default null, expected_return_on date default null, absence_bps integer default 10000, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := coalesce(report_sick.user_id, (select auth.uid()));
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'name the person who is sick' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', report_sick.tenant, 'sick_leave.manage'), false)
    or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', report_sick.tenant, 'sick_leave.report'), false))) then
    raise exception 'not allowed to manage this sick leave' using errcode = '42501', hint = 'SICK_LEAVE_FORBIDDEN';
  end if;
  begin
    insert into "better_supabase"."sick_leave_cases" ("org_id", "user_id", "started_on", "expected_return_on", "absence_bps", "note", "reported_by")
    values (report_sick.tenant, v_user, coalesce(report_sick.started_on, current_date), report_sick.expected_return_on,
      coalesce(report_sick.absence_bps, 10000), nullif(trim(report_sick.note), ''), (select auth.uid()))
    returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person already has an open sick leave case' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_OPEN';
    when check_violation then
      raise exception 'the expected return is not before the start, the share is 1 to 10000 basis points and the note is up to 500 characters' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  insert into "better_supabase"."sick_leave_updates" ("org_id", "case_id", "on_date", "absence_bps", "expected_return_on", "note", "created_by")
  values (v_row."org_id", v_row."id", v_row."started_on", v_row."absence_bps", v_row."expected_return_on", null, (select auth.uid()));
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."report_sick"(uuid, uuid, date, date, integer, text) from public, anon;
grant execute on function "better_supabase"."report_sick"(uuid, uuid, date, date, integer, text) to authenticated, service_role;

-- Changes an open case: the share of work out and the expected return, as of a
-- day (today by default). What it leaves out stays as it was.
create or replace function "better_supabase"."update_sick_leave"(case_id uuid, absence_bps integer default null, expected_return_on date default null, note text default null, on_date date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = update_sick_leave.case_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'sick_leave.manage'), false)
      or (v_row."user_id" = (select auth.uid()) and coalesce(better_supabase.can('tenant', v_row."org_id", 'sick_leave.report'), false))) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the person has recovered; report a new case' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_CLOSED';
  end if;
  begin
    update "better_supabase"."sick_leave_cases" x set "absence_bps" = coalesce(update_sick_leave.absence_bps, x."absence_bps"),
      "expected_return_on" = coalesce(update_sick_leave.expected_return_on, x."expected_return_on"),
      "note" = coalesce(nullif(trim(update_sick_leave.note), ''), x."note"), "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'the expected return is not before the start, the share is 1 to 10000 basis points and the note is up to 500 characters' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  insert into "better_supabase"."sick_leave_updates" ("org_id", "case_id", "on_date", "absence_bps", "expected_return_on", "note", "created_by")
  values (v_row."org_id", v_row."id", coalesce(update_sick_leave.on_date, current_date), v_row."absence_bps", v_row."expected_return_on", nullif(trim(update_sick_leave.note), ''), (select auth.uid()));
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."update_sick_leave"(uuid, integer, date, text, date) from public, anon;
grant execute on function "better_supabase"."update_sick_leave"(uuid, integer, date, text, date) to authenticated, service_role;

-- Closes an open case: the person is back on returned_on (today by default).
create or replace function "better_supabase"."recover_sick_leave"(case_id uuid, returned_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = recover_sick_leave.case_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'sick_leave.manage'), false)
      or (v_row."user_id" = (select auth.uid()) and coalesce(better_supabase.can('tenant', v_row."org_id", 'sick_leave.report'), false))) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the person has already recovered' using errcode = 'PT409', hint = 'SICK_LEAVE_CASE_CLOSED';
  end if;
  begin
    update "better_supabase"."sick_leave_cases" x set "status" = 'recovered', "returned_on" = coalesce(recover_sick_leave.returned_on, current_date), "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'the person cannot be back before the first sick day' using errcode = '22023', hint = 'SICK_LEAVE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."recover_sick_leave"(uuid, date) from public, anon;
grant execute on function "better_supabase"."recover_sick_leave"(uuid, date) to authenticated, service_role;

-- A case with its history.
create or replace function "better_supabase"."get_sick_leave_case"(case_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
begin
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = get_sick_leave_case.case_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'sick_leave.read'), false) or v_row."user_id" = (select auth.uid())) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'userId', v_row."user_id",
      'startedOn', v_row."started_on", 'expectedReturnOn', v_row."expected_return_on", 'returnedOn', v_row."returned_on",
      'status', v_row."status", 'absenceBps', v_row."absence_bps", 'note', v_row."note",
      'reportedBy', v_row."reported_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_sick_leave_case"(uuid) from public, anon;
grant execute on function "better_supabase"."get_sick_leave_case"(uuid) to authenticated, service_role;

-- The organization's cases, newest first, by status and person. Needs
-- sick_leave.read; a person lists their own without it.
create or replace function "better_supabase"."list_sick_leave"(tenant uuid, status text default null, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_sick_leave.tenant, 'sick_leave.read'), false)
    or (list_sick_leave.user_id is not null and list_sick_leave.user_id = (select auth.uid()))) then
    raise exception 'not allowed to read sick leave' using errcode = '42501', hint = 'SICK_LEAVE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'userId', x."user_id",
      'startedOn', x."started_on", 'expectedReturnOn', x."expected_return_on", 'returnedOn', x."returned_on",
      'status', x."status", 'absenceBps', x."absence_bps", 'note', x."note",
      'reportedBy', x."reported_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at",
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y."on_date", 'absenceBps', y."absence_bps",
        'expectedReturnOn', y."expected_return_on", 'note', y."note") order by y."on_date", y."created_at"), '[]'::jsonb)
        from "better_supabase"."sick_leave_updates" y where y."case_id" = x."id")) order by x."started_on" desc, x."created_at" desc), '[]'::jsonb)
    from "better_supabase"."sick_leave_cases" x
    where x."org_id" = list_sick_leave.tenant
      and (list_sick_leave.status is null or x."status" = list_sick_leave.status)
      and (list_sick_leave.user_id is null or x."user_id" = list_sick_leave.user_id)
  );
end;
$$;
revoke execute on function "better_supabase"."list_sick_leave"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."list_sick_leave"(uuid, text, uuid) to authenticated, service_role;

-- How long a case lasts: calendar days, and working days (Monday to Friday)
-- less the public holidays of a country and region when public holidays are
-- installed. An open case counts to today.
create or replace function "better_supabase"."sick_leave_days"(case_id uuid, country text default null, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."sick_leave_cases"%rowtype;
  v_until date;
  v_working integer;
  v_holidays integer;
begin
  select * into v_row from "better_supabase"."sick_leave_cases" x where x."id" = sick_leave_days.case_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'sick_leave.read'), false) or v_row."user_id" = (select auth.uid())) then
    raise exception 'no such sick leave case you can read' using errcode = 'P0002', hint = 'SICK_LEAVE_CASE_NOT_FOUND';
  end if;
  v_until := coalesce(v_row."returned_on" - 1, current_date);
  if v_until < v_row."started_on" then
    v_until := v_row."started_on" - 1;
  end if;
  select count(*) filter (where extract(isodow from d) < 6),
    0
  into v_working, v_holidays
  from generate_series(v_row."started_on", v_until, interval '1 day') d;
  return jsonb_build_object('caseId', v_row."id", 'calendarDays', greatest(v_until - v_row."started_on" + 1, 0),
    'workingDays', v_working - v_holidays, 'publicHolidays', v_holidays);
end;
$$;
revoke execute on function "better_supabase"."sick_leave_days"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."sick_leave_days"(uuid, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."sick_leave_cases" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sick_leave_cases" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sick_leave_cases" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sick_leave_cases" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sick_leave_updates" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('sick_leave.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sick_leave_updates" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sick_leave_updates" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sick_leave_updates" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "sick_leave_updates_tenant_idx" on "better_supabase"."sick_leave_updates" ("org_id");

create trigger bsb_updated_at before update on "better_supabase"."sick_leave_cases"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What sick-leave declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_sick_leave"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"sick-leave","level":3,"operations":{"read":"sick_leave.read","report":"sick_leave.report","manage":"sick_leave.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_sick_leave"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_sick_leave"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_204_sick_leave.sql
-- better-supabase module: sick-leave
-- @bsb-block-data sick-leave
-- @bsb-hash sha256:2153f6deb8a7cdf5155351d8a9b85da04c7e732f1b54eee975693d182330b1cf
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sick-leave', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
