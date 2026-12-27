-- ==== alone: schema supabase/schemas/900_better_supabase_203_attendance.sql
-- better-supabase module: attendance
-- @bsb-block attendance@1 managed
-- @bsb-hash sha256:84ae0cc24ac48ec9caa24818c16c48a4244315dde7fb2a5dc24603391a748ae0
-- Clock in and clock out records per person with breaks, one open record at a time, corrections with a reason, and daily hours per person that mark public holidays.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Attendance: clock in and out records with corrections, and daily hours per
-- person that mark public holidays. Time entries and shifts are separate; this
-- is the record of presence.

-- One stretch of presence of a person: clocked in, and clocked out when it
-- ends. A person has at most one open record. Breaks are seconds taken off.
create table "better_supabase"."attendance_records" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid not null,
  "clock_in_at" timestamptz not null,
  "clock_out_at" timestamptz,
  "break_seconds" integer not null default 0 constraint bsb_attendance_records_break_seconds_check check ("break_seconds" >= 0),
  "source" text not null default 'web' constraint bsb_attendance_records_source_check check ("source" in ('web', 'mobile', 'kiosk', 'manual')),
  "location" text constraint bsb_attendance_records_location_check check ("location" is null or length("location") <= 200),
  "note" text constraint bsb_attendance_records_note_check check ("note" is null or length("note") <= 2000),
  "corrected_at" timestamptz,
  "corrected_by" uuid,
  "correction_reason" text constraint bsb_attendance_records_correction_reason_check check ("correction_reason" is null or length("correction_reason") <= 2000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_attendance_records_check check ("clock_out_at" is null or "clock_out_at" > "clock_in_at"),
  constraint bsb_attendance_records_check1 check ("clock_out_at" is null or "break_seconds" <= extract(epoch from "clock_out_at" - "clock_in_at"))
);
create unique index "attendance_records_open_key" on "better_supabase"."attendance_records" ("tenant_id", "user_id") where "clock_out_at" is null;
create index "attendance_records_user_idx" on "better_supabase"."attendance_records" ("tenant_id", "user_id", "clock_in_at" desc);
alter table "better_supabase"."attendance_records" enable row level security;
revoke all on "better_supabase"."attendance_records" from public, anon, authenticated;
grant select on "better_supabase"."attendance_records" to authenticated;
grant all on "better_supabase"."attendance_records" to service_role;
create policy bsb_attendance_records_read on "better_supabase"."attendance_records"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('attendance.read'))) or "user_id" = (select auth.uid()));

-- Clocks a person in now, or at `at` (manage only, and never in the future by
-- more than a minute for a person recording their own time). The person is the
-- caller by default.

create or replace function "better_supabase"."clock_in"(tenant uuid, user_id uuid default null, at timestamptz default null, source text default 'web', location text default null, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid;
  v_at timestamptz := coalesce(clock_in.at, now());
  v_row "better_supabase"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_user := coalesce(clock_in.user_id, (select auth.uid()));
  if v_user is null then
    raise exception 'name the person to record' using errcode = '22023', hint = 'ATTENDANCE_USER_REQUIRED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.record'), false)) or coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if clock_in.at is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  begin
    insert into "better_supabase"."attendance_records" ("tenant_id", "user_id", "clock_in_at", "source", "location", "note", "created_by")
    values (clock_in.tenant, v_user, v_at, coalesce(nullif(clock_in.source, ''), 'web'), nullif(trim(clock_in.location), ''), nullif(trim(clock_in.note), ''), (select auth.uid()))
    returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person is already clocked in' using errcode = 'PT409', hint = 'ATTENDANCE_ALREADY_CLOCKED_IN';
    when check_violation then
      raise exception 'source is web, mobile, kiosk or manual, and the note is up to 2000 characters' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."clock_in"(uuid, uuid, timestamptz, text, text, text) from public, anon;
grant execute on function "better_supabase"."clock_in"(uuid, uuid, timestamptz, text, text, text) to authenticated, service_role;

-- Clocks a person out, closing the open record, with the seconds of break to
-- take off. The person is the caller by default.
create or replace function "better_supabase"."clock_out"(tenant uuid, user_id uuid default null, at timestamptz default null, break_seconds integer default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid;
  v_at timestamptz := coalesce(clock_out.at, now());
  v_row "better_supabase"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_user := coalesce(clock_out.user_id, (select auth.uid()));
  if v_user is null then
    raise exception 'name the person to record' using errcode = '22023', hint = 'ATTENDANCE_USER_REQUIRED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.record'), false)) or coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if clock_out.at is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."attendance_records" x
    where x."tenant_id" = clock_out.tenant and x."user_id" = v_user and x."clock_out_at" is null for update;
  if not found then
    raise exception 'the person is not clocked in' using errcode = 'P0002', hint = 'ATTENDANCE_NOT_CLOCKED_IN';
  end if;
  begin
    update "better_supabase"."attendance_records" x set "clock_out_at" = v_at, "break_seconds" = coalesce(clock_out.break_seconds, 0)
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'clock out after clocking in, and take off no more break than the time worked' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."clock_out"(uuid, uuid, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."clock_out"(uuid, uuid, timestamptz, integer) to authenticated, service_role;

-- Corrects a record's times and break. A reason is required and stays on the
-- record. Needs attendance.manage.
create or replace function "better_supabase"."correct_attendance"(record_id uuid, clock_in timestamptz, clock_out timestamptz, break_seconds integer, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."attendance_records" x where x."id" = correct_attendance.record_id for update;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.read'), false)) or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.manage'), false))
      or (v_row."user_id" = (select auth.uid()) and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.record'), false)))) then
    raise exception 'no such attendance record you can read' using errcode = 'P0002', hint = 'ATTENDANCE_RECORD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if nullif(trim(correct_attendance.reason), '') is null or correct_attendance.clock_in is null then
    raise exception 'a correction has a clock-in time and a reason' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end if;
  begin
    update "better_supabase"."attendance_records" x set "clock_in_at" = correct_attendance.clock_in, "clock_out_at" = correct_attendance.clock_out,
      "break_seconds" = coalesce(correct_attendance.break_seconds, 0), "corrected_at" = now(),
      "corrected_by" = (select auth.uid()), "correction_reason" = trim(correct_attendance.reason)
    where x."id" = v_row."id" returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person has another open record' using errcode = 'PT409', hint = 'ATTENDANCE_ALREADY_CLOCKED_IN';
    when check_violation then
      raise exception 'clock out after clocking in, and take off no more break than the time worked' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."correct_attendance"(uuid, timestamptz, timestamptz, integer, text) from public, anon;
grant execute on function "better_supabase"."correct_attendance"(uuid, timestamptz, timestamptz, integer, text) to authenticated, service_role;

-- Records that start between two dates (inclusive, in time_zone), newest
-- first. Without user_id: everyone's, which needs attendance.read; a person
-- lists their own with attendance.record.
create or replace function "better_supabase"."list_attendance"(tenant uuid, from_date date, to_date date, user_id uuid default null, time_zone text default 'UTC')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_attendance.tenant, 'attendance.read'), false)
    or (list_attendance.user_id is not null and list_attendance.user_id = (select auth.uid()) and coalesce(better_supabase.can('tenant', list_attendance.tenant, 'attendance.record'), false))) then
    raise exception 'not allowed to read attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id",
      'clockIn', x."clock_in_at", 'clockOut', x."clock_out_at", 'breakSeconds', x."break_seconds",
      'workedSeconds', case when x."clock_out_at" is null then null
        else (extract(epoch from x."clock_out_at" - x."clock_in_at") - x."break_seconds")::integer end,
      'source', x."source", 'location', x."location", 'note', x."note",
      'correctedAt', x."corrected_at", 'correctionReason', x."correction_reason", 'createdAt', x."created_at") order by x."clock_in_at" desc), '[]'::jsonb)
    from "better_supabase"."attendance_records" x
    where x."tenant_id" = list_attendance.tenant
      and (list_attendance.user_id is null or x."user_id" = list_attendance.user_id)
      and (x."clock_in_at" at time zone list_attendance.time_zone)::date between list_attendance.from_date and list_attendance.to_date
  );
end;
$$;
revoke execute on function "better_supabase"."list_attendance"(uuid, date, date, uuid, text) from public, anon;
grant execute on function "better_supabase"."list_attendance"(uuid, date, date, uuid, text) to authenticated, service_role;

-- Hours per person and day in time_zone: the seconds worked, how many records
-- and, when a country is given and public holidays are installed, the holiday
-- the day falls on. A record counts on the day it started.
create or replace function "better_supabase"."attendance_summary"(tenant uuid, from_date date, to_date date, user_id uuid default null, time_zone text default 'UTC', country text default null, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', attendance_summary.tenant, 'attendance.read'), false)
    or (attendance_summary.user_id is not null and attendance_summary.user_id = (select auth.uid()) and coalesce(better_supabase.can('tenant', attendance_summary.tenant, 'attendance.record'), false))) then
    raise exception 'not allowed to read attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('userId', d.user_id, 'on', d.day, 'workedSeconds', d.worked, 'records', d.records,
      'open', d.open, 'holiday', null)
      order by d.day, d.user_id), '[]'::jsonb)
    from (
      select x."user_id" as user_id, (x."clock_in_at" at time zone attendance_summary.time_zone)::date as day,
        sum(case when x."clock_out_at" is null then 0
          else extract(epoch from x."clock_out_at" - x."clock_in_at") - x."break_seconds" end)::integer as worked,
        count(*)::integer as records, bool_or(x."clock_out_at" is null) as open
      from "better_supabase"."attendance_records" x
      where x."tenant_id" = attendance_summary.tenant
        and (attendance_summary.user_id is null or x."user_id" = attendance_summary.user_id)
        and (x."clock_in_at" at time zone attendance_summary.time_zone)::date between attendance_summary.from_date and attendance_summary.to_date
      group by x."user_id", (x."clock_in_at" at time zone attendance_summary.time_zone)::date
    ) d
  );
end;
$$;
revoke execute on function "better_supabase"."attendance_summary"(uuid, date, date, uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."attendance_summary"(uuid, date, date, uuid, text, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."attendance_records" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('attendance.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."attendance_records" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."attendance_records" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."attendance_records" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What attendance declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_attendance"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"attendance","level":3,"operations":{"read":"attendance.read","record":"attendance.record","manage":"attendance.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_attendance"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_attendance"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_203_attendance.sql
-- better-supabase module: attendance
-- @bsb-block-data attendance
-- @bsb-hash sha256:56b08bd0a7a64c6ad28ac5a1063b955378ec33c3dfb731164ed8d9ab0e2486f5
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('attendance', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_203_attendance.sql
-- better-supabase module: attendance
-- @bsb-block attendance@1 managed
-- @bsb-hash sha256:4e4a273fcef7da82870f073f3cb566bfbd50cb837d5f9a8db57152eb1888ecda
-- Clock in and clock out records per person with breaks, one open record at a time, corrections with a reason, and daily hours per person that mark public holidays.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Attendance: clock in and out records with corrections, and daily hours per
-- person that mark public holidays. Time entries and shifts are separate; this
-- is the record of presence.

-- One stretch of presence of a person: clocked in, and clocked out when it
-- ends. A person has at most one open record. Breaks are seconds taken off.
create table "better_supabase"."attendance_records" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid not null,
  "clock_in_at" timestamptz not null,
  "clock_out_at" timestamptz,
  "break_seconds" integer not null default 0 constraint bsb_attendance_records_break_seconds_check check ("break_seconds" >= 0),
  "source" text not null default 'web' constraint bsb_attendance_records_source_check check ("source" in ('web', 'mobile', 'kiosk', 'manual')),
  "location" text constraint bsb_attendance_records_location_check check ("location" is null or length("location") <= 200),
  "note" text constraint bsb_attendance_records_note_check check ("note" is null or length("note") <= 2000),
  "corrected_at" timestamptz,
  "corrected_by" uuid,
  "correction_reason" text constraint bsb_attendance_records_correction_reason_check check ("correction_reason" is null or length("correction_reason") <= 2000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_attendance_records_check check ("clock_out_at" is null or "clock_out_at" > "clock_in_at"),
  constraint bsb_attendance_records_check1 check ("clock_out_at" is null or "break_seconds" <= extract(epoch from "clock_out_at" - "clock_in_at"))
);
create unique index "attendance_records_open_key" on "better_supabase"."attendance_records" ("tenant_id", "user_id") where "clock_out_at" is null;
create index "attendance_records_user_idx" on "better_supabase"."attendance_records" ("tenant_id", "user_id", "clock_in_at" desc);
alter table "better_supabase"."attendance_records" enable row level security;
revoke all on "better_supabase"."attendance_records" from public, anon, authenticated;
grant select on "better_supabase"."attendance_records" to authenticated;
grant all on "better_supabase"."attendance_records" to service_role;
create policy bsb_attendance_records_read on "better_supabase"."attendance_records"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('attendance.read'))) or "user_id" = (select auth.uid()));

-- Clocks a person in now, or at `at` (manage only, and never in the future by
-- more than a minute for a person recording their own time). The person is the
-- caller by default.

create or replace function "better_supabase"."clock_in"(tenant uuid, user_id uuid default null, at timestamptz default null, source text default 'web', location text default null, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid;
  v_at timestamptz := coalesce(clock_in.at, now());
  v_row "better_supabase"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_user := coalesce(clock_in.user_id, (select auth.uid()));
  if v_user is null then
    raise exception 'name the person to record' using errcode = '22023', hint = 'ATTENDANCE_USER_REQUIRED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.record'), false)) or coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if clock_in.at is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  begin
    insert into "better_supabase"."attendance_records" ("tenant_id", "user_id", "clock_in_at", "source", "location", "note", "created_by")
    values (clock_in.tenant, v_user, v_at, coalesce(nullif(clock_in.source, ''), 'web'), nullif(trim(clock_in.location), ''), nullif(trim(clock_in.note), ''), (select auth.uid()))
    returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person is already clocked in' using errcode = 'PT409', hint = 'ATTENDANCE_ALREADY_CLOCKED_IN';
    when check_violation then
      raise exception 'source is web, mobile, kiosk or manual, and the note is up to 2000 characters' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  perform "better_supabase".emit_event('attendance.started', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'userId', v_row."user_id", 'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'source', v_row."source"), 'attendance-records/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/attendance');
  perform better_supabase.audit_event(
    event_type => 'attendance.started',
    category => 'data',
    target_type => 'attendance_record',
    record_id => v_row."id"::text,
    target_label => v_row."user_id"::text,
    summary => 'clocked in',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'userId', v_row."user_id", 'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'source', v_row."source")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."clock_in"(uuid, uuid, timestamptz, text, text, text) from public, anon;
grant execute on function "better_supabase"."clock_in"(uuid, uuid, timestamptz, text, text, text) to authenticated, service_role;

-- Clocks a person out, closing the open record, with the seconds of break to
-- take off. The person is the caller by default.
create or replace function "better_supabase"."clock_out"(tenant uuid, user_id uuid default null, at timestamptz default null, break_seconds integer default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid;
  v_at timestamptz := coalesce(clock_out.at, now());
  v_row "better_supabase"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_user := coalesce(clock_out.user_id, (select auth.uid()));
  if v_user is null then
    raise exception 'name the person to record' using errcode = '22023', hint = 'ATTENDANCE_USER_REQUIRED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.record'), false)) or coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if clock_out.at is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."attendance_records" x
    where x."tenant_id" = clock_out.tenant and x."user_id" = v_user and x."clock_out_at" is null for update;
  if not found then
    raise exception 'the person is not clocked in' using errcode = 'P0002', hint = 'ATTENDANCE_NOT_CLOCKED_IN';
  end if;
  begin
    update "better_supabase"."attendance_records" x set "clock_out_at" = v_at, "break_seconds" = coalesce(clock_out.break_seconds, 0)
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'clock out after clocking in, and take off no more break than the time worked' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  perform "better_supabase".emit_event('attendance.ended', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'userId', v_row."user_id", 'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'source', v_row."source"), 'attendance-records/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/attendance');
  perform better_supabase.audit_event(
    event_type => 'attendance.ended',
    category => 'data',
    target_type => 'attendance_record',
    record_id => v_row."id"::text,
    target_label => v_row."user_id"::text,
    summary => 'clocked out',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'userId', v_row."user_id", 'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'source', v_row."source")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."clock_out"(uuid, uuid, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."clock_out"(uuid, uuid, timestamptz, integer) to authenticated, service_role;

-- Corrects a record's times and break. A reason is required and stays on the
-- record. Needs attendance.manage.
create or replace function "better_supabase"."correct_attendance"(record_id uuid, clock_in timestamptz, clock_out timestamptz, break_seconds integer, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."attendance_records" x where x."id" = correct_attendance.record_id for update;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.read'), false)) or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.manage'), false))
      or (v_row."user_id" = (select auth.uid()) and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.record'), false)))) then
    raise exception 'no such attendance record you can read' using errcode = 'P0002', hint = 'ATTENDANCE_RECORD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if nullif(trim(correct_attendance.reason), '') is null or correct_attendance.clock_in is null then
    raise exception 'a correction has a clock-in time and a reason' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end if;
  begin
    update "better_supabase"."attendance_records" x set "clock_in_at" = correct_attendance.clock_in, "clock_out_at" = correct_attendance.clock_out,
      "break_seconds" = coalesce(correct_attendance.break_seconds, 0), "corrected_at" = now(),
      "corrected_by" = (select auth.uid()), "correction_reason" = trim(correct_attendance.reason)
    where x."id" = v_row."id" returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person has another open record' using errcode = 'PT409', hint = 'ATTENDANCE_ALREADY_CLOCKED_IN';
    when check_violation then
      raise exception 'clock out after clocking in, and take off no more break than the time worked' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  perform "better_supabase".emit_event('attendance.corrected', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'userId', v_row."user_id", 'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'source', v_row."source"), 'attendance-records/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/attendance');
  perform better_supabase.audit_event(
    event_type => 'attendance.corrected',
    category => 'data',
    target_type => 'attendance_record',
    record_id => v_row."id"::text,
    target_label => v_row."user_id"::text,
    summary => 'corrected an attendance record',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'userId', v_row."user_id", 'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'source', v_row."source")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."correct_attendance"(uuid, timestamptz, timestamptz, integer, text) from public, anon;
grant execute on function "better_supabase"."correct_attendance"(uuid, timestamptz, timestamptz, integer, text) to authenticated, service_role;

-- Records that start between two dates (inclusive, in time_zone), newest
-- first. Without user_id: everyone's, which needs attendance.read; a person
-- lists their own with attendance.record.
create or replace function "better_supabase"."list_attendance"(tenant uuid, from_date date, to_date date, user_id uuid default null, time_zone text default 'UTC')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_attendance.tenant, 'attendance.read'), false)
    or (list_attendance.user_id is not null and list_attendance.user_id = (select auth.uid()) and coalesce(better_supabase.can('tenant', list_attendance.tenant, 'attendance.record'), false))) then
    raise exception 'not allowed to read attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id",
      'clockIn', x."clock_in_at", 'clockOut', x."clock_out_at", 'breakSeconds', x."break_seconds",
      'workedSeconds', case when x."clock_out_at" is null then null
        else (extract(epoch from x."clock_out_at" - x."clock_in_at") - x."break_seconds")::integer end,
      'source', x."source", 'location', x."location", 'note', x."note",
      'correctedAt', x."corrected_at", 'correctionReason', x."correction_reason", 'createdAt', x."created_at") order by x."clock_in_at" desc), '[]'::jsonb)
    from "better_supabase"."attendance_records" x
    where x."tenant_id" = list_attendance.tenant
      and (list_attendance.user_id is null or x."user_id" = list_attendance.user_id)
      and (x."clock_in_at" at time zone list_attendance.time_zone)::date between list_attendance.from_date and list_attendance.to_date
  );
end;
$$;
revoke execute on function "better_supabase"."list_attendance"(uuid, date, date, uuid, text) from public, anon;
grant execute on function "better_supabase"."list_attendance"(uuid, date, date, uuid, text) to authenticated, service_role;

-- Hours per person and day in time_zone: the seconds worked, how many records
-- and, when a country is given and public holidays are installed, the holiday
-- the day falls on. A record counts on the day it started.
create or replace function "better_supabase"."attendance_summary"(tenant uuid, from_date date, to_date date, user_id uuid default null, time_zone text default 'UTC', country text default null, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', attendance_summary.tenant, 'attendance.read'), false)
    or (attendance_summary.user_id is not null and attendance_summary.user_id = (select auth.uid()) and coalesce(better_supabase.can('tenant', attendance_summary.tenant, 'attendance.record'), false))) then
    raise exception 'not allowed to read attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('userId', d.user_id, 'on', d.day, 'workedSeconds', d.worked, 'records', d.records,
      'open', d.open, 'holiday', case when attendance_summary.country is null then null else "better_supabase"."public_holiday_name"(attendance_summary.tenant, d.day, attendance_summary.country, attendance_summary.region) end)
      order by d.day, d.user_id), '[]'::jsonb)
    from (
      select x."user_id" as user_id, (x."clock_in_at" at time zone attendance_summary.time_zone)::date as day,
        sum(case when x."clock_out_at" is null then 0
          else extract(epoch from x."clock_out_at" - x."clock_in_at") - x."break_seconds" end)::integer as worked,
        count(*)::integer as records, bool_or(x."clock_out_at" is null) as open
      from "better_supabase"."attendance_records" x
      where x."tenant_id" = attendance_summary.tenant
        and (attendance_summary.user_id is null or x."user_id" = attendance_summary.user_id)
        and (x."clock_in_at" at time zone attendance_summary.time_zone)::date between attendance_summary.from_date and attendance_summary.to_date
      group by x."user_id", (x."clock_in_at" at time zone attendance_summary.time_zone)::date
    ) d
  );
end;
$$;
revoke execute on function "better_supabase"."attendance_summary"(uuid, date, date, uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."attendance_summary"(uuid, date, date, uuid, text, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."attendance_records" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('attendance.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."attendance_records" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."attendance_records" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."attendance_records" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What attendance declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_attendance"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"attendance","level":3,"operations":{"read":"attendance.read","record":"attendance.record","manage":"attendance.manage"},"tables":[
  {"name":"better_supabase.attendance_records","table":"\"better_supabase\".\"attendance_records\"","user":"user_id","tenant":"tenant_id"}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_attendance"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_attendance"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.attendance_records deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"attendance_record","event_prefix":"attendance_record"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_203_attendance.sql
-- better-supabase module: attendance
-- @bsb-block-data attendance
-- @bsb-hash sha256:56b08bd0a7a64c6ad28ac5a1063b955378ec33c3dfb731164ed8d9ab0e2486f5
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('attendance', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_203_attendance.sql
-- better-supabase module: attendance
-- @bsb-block attendance@1 managed
-- @bsb-hash sha256:2a371d7752762c61b653370830f47e4707ca995ee4ebf354a4dd082b1e6a53c2
-- Clock in and clock out records per person with breaks, one open record at a time, corrections with a reason, and daily hours per person that mark public holidays.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Attendance: clock in and out records with corrections, and daily hours per
-- person that mark public holidays. Time entries and shifts are separate; this
-- is the record of presence.

-- One stretch of presence of a person: clocked in, and clocked out when it
-- ends. A person has at most one open record. Breaks are seconds taken off.
create table "app_private"."attendance_records" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid not null,
  "clock_in_at" timestamptz not null,
  "clock_out_at" timestamptz,
  "break_seconds" integer not null default 0 constraint bsb_attendance_records_break_seconds_check check ("break_seconds" >= 0),
  "source" text not null default 'web' constraint bsb_attendance_records_source_check check ("source" in ('web', 'mobile', 'kiosk', 'manual')),
  "location" text constraint bsb_attendance_records_location_check check ("location" is null or length("location") <= 200),
  "note" text constraint bsb_attendance_records_note_check check ("note" is null or length("note") <= 2000),
  "corrected_at" timestamptz,
  "corrected_by" uuid,
  "correction_reason" text constraint bsb_attendance_records_correction_reason_check check ("correction_reason" is null or length("correction_reason") <= 2000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_attendance_records_check check ("clock_out_at" is null or "clock_out_at" > "clock_in_at"),
  constraint bsb_attendance_records_check1 check ("clock_out_at" is null or "break_seconds" <= extract(epoch from "clock_out_at" - "clock_in_at"))
);
create unique index "attendance_records_open_key" on "app_private"."attendance_records" ("tenant_id", "user_id") where "clock_out_at" is null;
create index "attendance_records_user_idx" on "app_private"."attendance_records" ("tenant_id", "user_id", "clock_in_at" desc);
alter table "app_private"."attendance_records" enable row level security;
revoke all on "app_private"."attendance_records" from public, anon, authenticated;
grant select on "app_private"."attendance_records" to authenticated;
grant all on "app_private"."attendance_records" to service_role;
create policy bsb_attendance_records_read on "app_private"."attendance_records"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('attendance.read'))) or "user_id" = (select auth.uid()));

-- Clocks a person in now, or at `at` (manage only, and never in the future by
-- more than a minute for a person recording their own time). The person is the
-- caller by default.

create or replace function "app_private"."clock_in"(tenant uuid, user_id uuid default null, at timestamptz default null, source text default 'web', location text default null, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid;
  v_at timestamptz := coalesce(clock_in.at, now());
  v_row "app_private"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_user := coalesce(clock_in.user_id, (select auth.uid()));
  if v_user is null then
    raise exception 'name the person to record' using errcode = '22023', hint = 'ATTENDANCE_USER_REQUIRED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.record'), false)) or coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if clock_in.at is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  begin
    insert into "app_private"."attendance_records" ("tenant_id", "user_id", "clock_in_at", "source", "location", "note", "created_by")
    values (clock_in.tenant, v_user, v_at, coalesce(nullif(clock_in.source, ''), 'web'), nullif(trim(clock_in.location), ''), nullif(trim(clock_in.note), ''), (select auth.uid()))
    returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person is already clocked in' using errcode = 'PT409', hint = 'ATTENDANCE_ALREADY_CLOCKED_IN';
    when check_violation then
      raise exception 'source is web, mobile, kiosk or manual, and the note is up to 2000 characters' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."clock_in"(uuid, uuid, timestamptz, text, text, text) from public, anon;
grant execute on function "app_private"."clock_in"(uuid, uuid, timestamptz, text, text, text) to authenticated, service_role;

-- Clocks a person out, closing the open record, with the seconds of break to
-- take off. The person is the caller by default.
create or replace function "app_private"."clock_out"(tenant uuid, user_id uuid default null, at timestamptz default null, break_seconds integer default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid;
  v_at timestamptz := coalesce(clock_out.at, now());
  v_row "app_private"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_user := coalesce(clock_out.user_id, (select auth.uid()));
  if v_user is null then
    raise exception 'name the person to record' using errcode = '22023', hint = 'ATTENDANCE_USER_REQUIRED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.record'), false)) or coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if clock_out.at is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  select * into v_row from "app_private"."attendance_records" x
    where x."tenant_id" = clock_out.tenant and x."user_id" = v_user and x."clock_out_at" is null for update;
  if not found then
    raise exception 'the person is not clocked in' using errcode = 'P0002', hint = 'ATTENDANCE_NOT_CLOCKED_IN';
  end if;
  begin
    update "app_private"."attendance_records" x set "clock_out_at" = v_at, "break_seconds" = coalesce(clock_out.break_seconds, 0)
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'clock out after clocking in, and take off no more break than the time worked' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."clock_out"(uuid, uuid, timestamptz, integer) from public, anon;
grant execute on function "app_private"."clock_out"(uuid, uuid, timestamptz, integer) to authenticated, service_role;

-- Corrects a record's times and break. A reason is required and stays on the
-- record. Needs attendance.manage.
create or replace function "app_private"."correct_attendance"(record_id uuid, clock_in timestamptz, clock_out timestamptz, break_seconds integer, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."attendance_records" x where x."id" = correct_attendance.record_id for update;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.read'), false)) or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.manage'), false))
      or (v_row."user_id" = (select auth.uid()) and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.record'), false)))) then
    raise exception 'no such attendance record you can read' using errcode = 'P0002', hint = 'ATTENDANCE_RECORD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if nullif(trim(correct_attendance.reason), '') is null or correct_attendance.clock_in is null then
    raise exception 'a correction has a clock-in time and a reason' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end if;
  begin
    update "app_private"."attendance_records" x set "clock_in_at" = correct_attendance.clock_in, "clock_out_at" = correct_attendance.clock_out,
      "break_seconds" = coalesce(correct_attendance.break_seconds, 0), "corrected_at" = now(),
      "corrected_by" = (select auth.uid()), "correction_reason" = trim(correct_attendance.reason)
    where x."id" = v_row."id" returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person has another open record' using errcode = 'PT409', hint = 'ATTENDANCE_ALREADY_CLOCKED_IN';
    when check_violation then
      raise exception 'clock out after clocking in, and take off no more break than the time worked' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."correct_attendance"(uuid, timestamptz, timestamptz, integer, text) from public, anon;
grant execute on function "app_private"."correct_attendance"(uuid, timestamptz, timestamptz, integer, text) to authenticated, service_role;

-- Records that start between two dates (inclusive, in time_zone), newest
-- first. Without user_id: everyone's, which needs attendance.read; a person
-- lists their own with attendance.record.
create or replace function "app_private"."list_attendance"(tenant uuid, from_date date, to_date date, user_id uuid default null, time_zone text default 'UTC')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_attendance.tenant, 'attendance.read'), false)
    or (list_attendance.user_id is not null and list_attendance.user_id = (select auth.uid()) and coalesce(better_supabase.can('tenant', list_attendance.tenant, 'attendance.record'), false))) then
    raise exception 'not allowed to read attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id",
      'clockIn', x."clock_in_at", 'clockOut', x."clock_out_at", 'breakSeconds', x."break_seconds",
      'workedSeconds', case when x."clock_out_at" is null then null
        else (extract(epoch from x."clock_out_at" - x."clock_in_at") - x."break_seconds")::integer end,
      'source', x."source", 'location', x."location", 'note', x."note",
      'correctedAt', x."corrected_at", 'correctionReason', x."correction_reason", 'createdAt', x."created_at") order by x."clock_in_at" desc), '[]'::jsonb)
    from "app_private"."attendance_records" x
    where x."tenant_id" = list_attendance.tenant
      and (list_attendance.user_id is null or x."user_id" = list_attendance.user_id)
      and (x."clock_in_at" at time zone list_attendance.time_zone)::date between list_attendance.from_date and list_attendance.to_date
  );
end;
$$;
revoke execute on function "app_private"."list_attendance"(uuid, date, date, uuid, text) from public, anon;
grant execute on function "app_private"."list_attendance"(uuid, date, date, uuid, text) to authenticated, service_role;

-- Hours per person and day in time_zone: the seconds worked, how many records
-- and, when a country is given and public holidays are installed, the holiday
-- the day falls on. A record counts on the day it started.
create or replace function "app_private"."attendance_summary"(tenant uuid, from_date date, to_date date, user_id uuid default null, time_zone text default 'UTC', country text default null, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', attendance_summary.tenant, 'attendance.read'), false)
    or (attendance_summary.user_id is not null and attendance_summary.user_id = (select auth.uid()) and coalesce(better_supabase.can('tenant', attendance_summary.tenant, 'attendance.record'), false))) then
    raise exception 'not allowed to read attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('userId', d.user_id, 'on', d.day, 'workedSeconds', d.worked, 'records', d.records,
      'open', d.open, 'holiday', null)
      order by d.day, d.user_id), '[]'::jsonb)
    from (
      select x."user_id" as user_id, (x."clock_in_at" at time zone attendance_summary.time_zone)::date as day,
        sum(case when x."clock_out_at" is null then 0
          else extract(epoch from x."clock_out_at" - x."clock_in_at") - x."break_seconds" end)::integer as worked,
        count(*)::integer as records, bool_or(x."clock_out_at" is null) as open
      from "app_private"."attendance_records" x
      where x."tenant_id" = attendance_summary.tenant
        and (attendance_summary.user_id is null or x."user_id" = attendance_summary.user_id)
        and (x."clock_in_at" at time zone attendance_summary.time_zone)::date between attendance_summary.from_date and attendance_summary.to_date
      group by x."user_id", (x."clock_in_at" at time zone attendance_summary.time_zone)::date
    ) d
  );
end;
$$;
revoke execute on function "app_private"."attendance_summary"(uuid, date, date, uuid, text, text, text) from public, anon;
grant execute on function "app_private"."attendance_summary"(uuid, date, date, uuid, text, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."attendance_records" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('attendance.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "app_private"."attendance_records" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."attendance_records" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."attendance_records" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What attendance declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_attendance"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"attendance","level":3,"operations":{"read":"attendance.read","record":"attendance.record","manage":"attendance.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_attendance"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_attendance"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_203_attendance.sql
-- better-supabase module: attendance
-- @bsb-block-data attendance
-- @bsb-hash sha256:56b08bd0a7a64c6ad28ac5a1063b955378ec33c3dfb731164ed8d9ab0e2486f5
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('attendance', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_203_attendance.sql
-- better-supabase module: attendance
-- @bsb-block attendance@1 managed
-- @bsb-hash sha256:819d40986d1ce75949bdc4dc67c63fb1dc7f9f4c162015dfd363a00547585162
-- Clock in and clock out records per person with breaks, one open record at a time, corrections with a reason, and daily hours per person that mark public holidays.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Attendance: clock in and out records with corrections, and daily hours per
-- person that mark public holidays. Time entries and shifts are separate; this
-- is the record of presence.

-- One stretch of presence of a person: clocked in, and clocked out when it
-- ends. A person has at most one open record. Breaks are seconds taken off.
create table "better_supabase"."attendance_records" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid not null,
  "clock_in_at" timestamptz not null,
  "clock_out_at" timestamptz,
  "break_seconds" integer not null default 0 constraint bsb_attendance_records_break_seconds_check check ("break_seconds" >= 0),
  "source" text not null default 'web' constraint bsb_attendance_records_source_check check ("source" in ('web', 'mobile', 'kiosk', 'manual')),
  "location" text constraint bsb_attendance_records_location_check check ("location" is null or length("location") <= 200),
  "note" text constraint bsb_attendance_records_note_check check ("note" is null or length("note") <= 2000),
  "corrected_at" timestamptz,
  "corrected_by" uuid,
  "correction_reason" text constraint bsb_attendance_records_correction_reason_check check ("correction_reason" is null or length("correction_reason") <= 2000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_attendance_records_check check ("clock_out_at" is null or "clock_out_at" > "clock_in_at"),
  constraint bsb_attendance_records_check1 check ("clock_out_at" is null or "break_seconds" <= extract(epoch from "clock_out_at" - "clock_in_at"))
);
create unique index "attendance_records_open_key" on "better_supabase"."attendance_records" ("tenant_id", "user_id") where "clock_out_at" is null;
create index "attendance_records_user_idx" on "better_supabase"."attendance_records" ("tenant_id", "user_id", "clock_in_at" desc);
alter table "better_supabase"."attendance_records" enable row level security;
revoke all on "better_supabase"."attendance_records" from public, anon, authenticated;
grant select on "better_supabase"."attendance_records" to authenticated;
grant all on "better_supabase"."attendance_records" to service_role;
create policy bsb_attendance_records_read on "better_supabase"."attendance_records"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('attendance.read'))) or "user_id" = (select auth.uid()));

-- Clocks a person in now, or at `at` (manage only, and never in the future by
-- more than a minute for a person recording their own time). The person is the
-- caller by default.

create or replace function "better_supabase"."clock_in"(tenant uuid, user_id uuid default null, at timestamptz default null, source text default 'web', location text default null, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid;
  v_at timestamptz := coalesce(clock_in.at, now());
  v_row "better_supabase"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_user := coalesce(clock_in.user_id, (select auth.uid()));
  if v_user is null then
    raise exception 'name the person to record' using errcode = '22023', hint = 'ATTENDANCE_USER_REQUIRED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.record'), false)) or coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if clock_in.at is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  begin
    insert into "better_supabase"."attendance_records" ("tenant_id", "user_id", "clock_in_at", "source", "location", "note", "created_by")
    values (clock_in.tenant, v_user, v_at, coalesce(nullif(clock_in.source, ''), 'web'), nullif(trim(clock_in.location), ''), nullif(trim(clock_in.note), ''), (select auth.uid()))
    returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person is already clocked in' using errcode = 'PT409', hint = 'ATTENDANCE_ALREADY_CLOCKED_IN';
    when check_violation then
      raise exception 'source is web, mobile, kiosk or manual, and the note is up to 2000 characters' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."clock_in"(uuid, uuid, timestamptz, text, text, text) from public, anon;
grant execute on function "better_supabase"."clock_in"(uuid, uuid, timestamptz, text, text, text) to authenticated, service_role;

-- Clocks a person out, closing the open record, with the seconds of break to
-- take off. The person is the caller by default.
create or replace function "better_supabase"."clock_out"(tenant uuid, user_id uuid default null, at timestamptz default null, break_seconds integer default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid;
  v_at timestamptz := coalesce(clock_out.at, now());
  v_row "better_supabase"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_user := coalesce(clock_out.user_id, (select auth.uid()));
  if v_user is null then
    raise exception 'name the person to record' using errcode = '22023', hint = 'ATTENDANCE_USER_REQUIRED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.record'), false)) or coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if clock_out.at is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."attendance_records" x
    where x."tenant_id" = clock_out.tenant and x."user_id" = v_user and x."clock_out_at" is null for update;
  if not found then
    raise exception 'the person is not clocked in' using errcode = 'P0002', hint = 'ATTENDANCE_NOT_CLOCKED_IN';
  end if;
  begin
    update "better_supabase"."attendance_records" x set "clock_out_at" = v_at, "break_seconds" = coalesce(clock_out.break_seconds, 0)
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'clock out after clocking in, and take off no more break than the time worked' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."clock_out"(uuid, uuid, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."clock_out"(uuid, uuid, timestamptz, integer) to authenticated, service_role;

-- Corrects a record's times and break. A reason is required and stays on the
-- record. Needs attendance.manage.
create or replace function "better_supabase"."correct_attendance"(record_id uuid, clock_in timestamptz, clock_out timestamptz, break_seconds integer, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."attendance_records" x where x."id" = correct_attendance.record_id for update;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.read'), false)) or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.manage'), false))
      or (v_row."user_id" = (select auth.uid()) and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.record'), false)))) then
    raise exception 'no such attendance record you can read' using errcode = 'P0002', hint = 'ATTENDANCE_RECORD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if nullif(trim(correct_attendance.reason), '') is null or correct_attendance.clock_in is null then
    raise exception 'a correction has a clock-in time and a reason' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end if;
  begin
    update "better_supabase"."attendance_records" x set "clock_in_at" = correct_attendance.clock_in, "clock_out_at" = correct_attendance.clock_out,
      "break_seconds" = coalesce(correct_attendance.break_seconds, 0), "corrected_at" = now(),
      "corrected_by" = (select auth.uid()), "correction_reason" = trim(correct_attendance.reason)
    where x."id" = v_row."id" returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person has another open record' using errcode = 'PT409', hint = 'ATTENDANCE_ALREADY_CLOCKED_IN';
    when check_violation then
      raise exception 'clock out after clocking in, and take off no more break than the time worked' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."correct_attendance"(uuid, timestamptz, timestamptz, integer, text) from public, anon;
grant execute on function "better_supabase"."correct_attendance"(uuid, timestamptz, timestamptz, integer, text) to authenticated, service_role;

-- Records that start between two dates (inclusive, in time_zone), newest
-- first. Without user_id: everyone's, which needs attendance.read; a person
-- lists their own with attendance.record.
create or replace function "better_supabase"."list_attendance"(tenant uuid, from_date date, to_date date, user_id uuid default null, time_zone text default 'UTC')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_attendance.tenant, 'attendance.read'), false)
    or (list_attendance.user_id is not null and list_attendance.user_id = (select auth.uid()) and coalesce(better_supabase.can('tenant', list_attendance.tenant, 'attendance.record'), false))) then
    raise exception 'not allowed to read attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id",
      'clockIn', x."clock_in_at", 'clockOut', x."clock_out_at", 'breakSeconds', x."break_seconds",
      'workedSeconds', case when x."clock_out_at" is null then null
        else (extract(epoch from x."clock_out_at" - x."clock_in_at") - x."break_seconds")::integer end,
      'source', x."source", 'location', x."location", 'note', x."note",
      'correctedAt', x."corrected_at", 'correctionReason', x."correction_reason", 'createdAt', x."created_at") order by x."clock_in_at" desc), '[]'::jsonb)
    from "better_supabase"."attendance_records" x
    where x."tenant_id" = list_attendance.tenant
      and (list_attendance.user_id is null or x."user_id" = list_attendance.user_id)
      and (x."clock_in_at" at time zone list_attendance.time_zone)::date between list_attendance.from_date and list_attendance.to_date
  );
end;
$$;
revoke execute on function "better_supabase"."list_attendance"(uuid, date, date, uuid, text) from public, anon;
grant execute on function "better_supabase"."list_attendance"(uuid, date, date, uuid, text) to authenticated, service_role;

-- Hours per person and day in time_zone: the seconds worked, how many records
-- and, when a country is given and public holidays are installed, the holiday
-- the day falls on. A record counts on the day it started.
create or replace function "better_supabase"."attendance_summary"(tenant uuid, from_date date, to_date date, user_id uuid default null, time_zone text default 'UTC', country text default null, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', attendance_summary.tenant, 'attendance.read'), false)
    or (attendance_summary.user_id is not null and attendance_summary.user_id = (select auth.uid()) and coalesce(better_supabase.can('tenant', attendance_summary.tenant, 'attendance.record'), false))) then
    raise exception 'not allowed to read attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('userId', d.user_id, 'on', d.day, 'workedSeconds', d.worked, 'records', d.records,
      'open', d.open, 'holiday', null)
      order by d.day, d.user_id), '[]'::jsonb)
    from (
      select x."user_id" as user_id, (x."clock_in_at" at time zone attendance_summary.time_zone)::date as day,
        sum(case when x."clock_out_at" is null then 0
          else extract(epoch from x."clock_out_at" - x."clock_in_at") - x."break_seconds" end)::integer as worked,
        count(*)::integer as records, bool_or(x."clock_out_at" is null) as open
      from "better_supabase"."attendance_records" x
      where x."tenant_id" = attendance_summary.tenant
        and (attendance_summary.user_id is null or x."user_id" = attendance_summary.user_id)
        and (x."clock_in_at" at time zone attendance_summary.time_zone)::date between attendance_summary.from_date and attendance_summary.to_date
      group by x."user_id", (x."clock_in_at" at time zone attendance_summary.time_zone)::date
    ) d
  );
end;
$$;
revoke execute on function "better_supabase"."attendance_summary"(uuid, date, date, uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."attendance_summary"(uuid, date, date, uuid, text, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."attendance_records" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('attendance.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."attendance_records" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."attendance_records" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."attendance_records" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What attendance declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_attendance"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"attendance","level":3,"operations":{"read":"attendance.read","record":"attendance.record","manage":"attendance.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_attendance"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_attendance"() to service_role;

-- blocks.attendance.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."clock_in"(tenant uuid, user_id uuid default null, at timestamptz default null, source text default 'web', location text default null, note text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."clock_in"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."clock_in"(uuid, uuid, timestamptz, text, text, text) from public, anon;
grant execute on function "api"."clock_in"(uuid, uuid, timestamptz, text, text, text) to authenticated, service_role;

create or replace function "api"."clock_out"(tenant uuid, user_id uuid default null, at timestamptz default null, break_seconds integer default 0)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."clock_out"($1, $2, $3, $4) $$;
revoke execute on function "api"."clock_out"(uuid, uuid, timestamptz, integer) from public, anon;
grant execute on function "api"."clock_out"(uuid, uuid, timestamptz, integer) to authenticated, service_role;

create or replace function "api"."correct_attendance"(record_id uuid, clock_in timestamptz, clock_out timestamptz, break_seconds integer, reason text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."correct_attendance"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."correct_attendance"(uuid, timestamptz, timestamptz, integer, text) from public, anon;
grant execute on function "api"."correct_attendance"(uuid, timestamptz, timestamptz, integer, text) to authenticated, service_role;

create or replace function "api"."list_attendance"(tenant uuid, from_date date, to_date date, user_id uuid default null, time_zone text default 'UTC')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_attendance"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."list_attendance"(uuid, date, date, uuid, text) from public, anon;
grant execute on function "api"."list_attendance"(uuid, date, date, uuid, text) to authenticated, service_role;

create or replace function "api"."attendance_summary"(tenant uuid, from_date date, to_date date, user_id uuid default null, time_zone text default 'UTC', country text default null, region text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."attendance_summary"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."attendance_summary"(uuid, date, date, uuid, text, text, text) from public, anon;
grant execute on function "api"."attendance_summary"(uuid, date, date, uuid, text, text, text) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_203_attendance.sql
-- better-supabase module: attendance
-- @bsb-block-data attendance
-- @bsb-hash sha256:56b08bd0a7a64c6ad28ac5a1063b955378ec33c3dfb731164ed8d9ab0e2486f5
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('attendance', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_203_attendance.sql
-- better-supabase module: attendance
-- @bsb-block attendance@1 managed
-- @bsb-hash sha256:3fc0398d4096628de8b5b072ae26aaccf6215a7116baf98b7e36b0a24ad24259
-- Clock in and clock out records per person with breaks, one open record at a time, corrections with a reason, and daily hours per person that mark public holidays.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Attendance: clock in and out records with corrections, and daily hours per
-- person that mark public holidays. Time entries and shifts are separate; this
-- is the record of presence.

-- One stretch of presence of a person: clocked in, and clocked out when it
-- ends. A person has at most one open record. Breaks are seconds taken off.
-- better_supabase.attendance_records is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."attendance_records" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."attendance_records" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."attendance_records" add column if not exists "user_id" uuid;
alter table "better_supabase"."attendance_records" add column if not exists "clock_in_at" timestamptz;
alter table "better_supabase"."attendance_records" add column if not exists "clock_out_at" timestamptz;
alter table "better_supabase"."attendance_records" add column if not exists "break_seconds" integer not null default 0 constraint bsb_attendance_records_break_seconds_check check ("break_seconds" >= 0);
alter table "better_supabase"."attendance_records" add column if not exists "source" text not null default 'web' constraint bsb_attendance_records_source_check check ("source" in ('web', 'mobile', 'kiosk', 'manual'));
alter table "better_supabase"."attendance_records" add column if not exists "location" text constraint bsb_attendance_records_location_check check ("location" is null or length("location") <= 200);
alter table "better_supabase"."attendance_records" add column if not exists "note" text constraint bsb_attendance_records_note_check check ("note" is null or length("note") <= 2000);
alter table "better_supabase"."attendance_records" add column if not exists "corrected_at" timestamptz;
alter table "better_supabase"."attendance_records" add column if not exists "corrected_by" uuid;
alter table "better_supabase"."attendance_records" add column if not exists "correction_reason" text constraint bsb_attendance_records_correction_reason_check check ("correction_reason" is null or length("correction_reason") <= 2000);
alter table "better_supabase"."attendance_records" add column if not exists "created_by" uuid;
alter table "better_supabase"."attendance_records" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "attendance_records_id_idx" on "better_supabase"."attendance_records" ("id");
create unique index if not exists "attendance_records_open_key" on "better_supabase"."attendance_records" ("tenant_id", "user_id") where "clock_out_at" is null;
create index if not exists "attendance_records_user_idx" on "better_supabase"."attendance_records" ("tenant_id", "user_id", "clock_in_at" desc);
alter table "better_supabase"."attendance_records" enable row level security;
grant select on "better_supabase"."attendance_records" to authenticated;
grant all on "better_supabase"."attendance_records" to service_role;
create policy bsb_attendance_records_select on "better_supabase"."attendance_records"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('attendance.read'))) or "user_id" = (select auth.uid()));

-- Clocks a person in now, or at `at` (manage only, and never in the future by
-- more than a minute for a person recording their own time). The person is the
-- caller by default.

create or replace function "better_supabase"."clock_in"(tenant uuid, user_id uuid default null, at timestamptz default null, source text default 'web', location text default null, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid;
  v_at timestamptz := coalesce(clock_in.at, now());
  v_row "better_supabase"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_user := coalesce(clock_in.user_id, (select auth.uid()));
  if v_user is null then
    raise exception 'name the person to record' using errcode = '22023', hint = 'ATTENDANCE_USER_REQUIRED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.record'), false)) or coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if clock_in.at is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  begin
    insert into "better_supabase"."attendance_records" ("tenant_id", "user_id", "clock_in_at", "source", "location", "note", "created_by")
    values (clock_in.tenant, v_user, v_at, coalesce(nullif(clock_in.source, ''), 'web'), nullif(trim(clock_in.location), ''), nullif(trim(clock_in.note), ''), (select auth.uid()))
    returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person is already clocked in' using errcode = 'PT409', hint = 'ATTENDANCE_ALREADY_CLOCKED_IN';
    when check_violation then
      raise exception 'source is web, mobile, kiosk or manual, and the note is up to 2000 characters' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."clock_in"(uuid, uuid, timestamptz, text, text, text) from public, anon;
grant execute on function "better_supabase"."clock_in"(uuid, uuid, timestamptz, text, text, text) to authenticated, service_role;

-- Clocks a person out, closing the open record, with the seconds of break to
-- take off. The person is the caller by default.
create or replace function "better_supabase"."clock_out"(tenant uuid, user_id uuid default null, at timestamptz default null, break_seconds integer default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid;
  v_at timestamptz := coalesce(clock_out.at, now());
  v_row "better_supabase"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_user := coalesce(clock_out.user_id, (select auth.uid()));
  if v_user is null then
    raise exception 'name the person to record' using errcode = '22023', hint = 'ATTENDANCE_USER_REQUIRED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.record'), false)) or coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if clock_out.at is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."attendance_records" x
    where x."tenant_id" = clock_out.tenant and x."user_id" = v_user and x."clock_out_at" is null for update;
  if not found then
    raise exception 'the person is not clocked in' using errcode = 'P0002', hint = 'ATTENDANCE_NOT_CLOCKED_IN';
  end if;
  begin
    update "better_supabase"."attendance_records" x set "clock_out_at" = v_at, "break_seconds" = coalesce(clock_out.break_seconds, 0)
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'clock out after clocking in, and take off no more break than the time worked' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."clock_out"(uuid, uuid, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."clock_out"(uuid, uuid, timestamptz, integer) to authenticated, service_role;

-- Corrects a record's times and break. A reason is required and stays on the
-- record. Needs attendance.manage.
create or replace function "better_supabase"."correct_attendance"(record_id uuid, clock_in timestamptz, clock_out timestamptz, break_seconds integer, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."attendance_records" x where x."id" = correct_attendance.record_id for update;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.read'), false)) or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.manage'), false))
      or (v_row."user_id" = (select auth.uid()) and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.record'), false)))) then
    raise exception 'no such attendance record you can read' using errcode = 'P0002', hint = 'ATTENDANCE_RECORD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if nullif(trim(correct_attendance.reason), '') is null or correct_attendance.clock_in is null then
    raise exception 'a correction has a clock-in time and a reason' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end if;
  begin
    update "better_supabase"."attendance_records" x set "clock_in_at" = correct_attendance.clock_in, "clock_out_at" = correct_attendance.clock_out,
      "break_seconds" = coalesce(correct_attendance.break_seconds, 0), "corrected_at" = now(),
      "corrected_by" = (select auth.uid()), "correction_reason" = trim(correct_attendance.reason)
    where x."id" = v_row."id" returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person has another open record' using errcode = 'PT409', hint = 'ATTENDANCE_ALREADY_CLOCKED_IN';
    when check_violation then
      raise exception 'clock out after clocking in, and take off no more break than the time worked' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."correct_attendance"(uuid, timestamptz, timestamptz, integer, text) from public, anon;
grant execute on function "better_supabase"."correct_attendance"(uuid, timestamptz, timestamptz, integer, text) to authenticated, service_role;

-- Records that start between two dates (inclusive, in time_zone), newest
-- first. Without user_id: everyone's, which needs attendance.read; a person
-- lists their own with attendance.record.
create or replace function "better_supabase"."list_attendance"(tenant uuid, from_date date, to_date date, user_id uuid default null, time_zone text default 'UTC')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_attendance.tenant, 'attendance.read'), false)
    or (list_attendance.user_id is not null and list_attendance.user_id = (select auth.uid()) and coalesce(better_supabase.can('tenant', list_attendance.tenant, 'attendance.record'), false))) then
    raise exception 'not allowed to read attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id",
      'clockIn', x."clock_in_at", 'clockOut', x."clock_out_at", 'breakSeconds', x."break_seconds",
      'workedSeconds', case when x."clock_out_at" is null then null
        else (extract(epoch from x."clock_out_at" - x."clock_in_at") - x."break_seconds")::integer end,
      'source', x."source", 'location', x."location", 'note', x."note",
      'correctedAt', x."corrected_at", 'correctionReason', x."correction_reason", 'createdAt', x."created_at") order by x."clock_in_at" desc), '[]'::jsonb)
    from "better_supabase"."attendance_records" x
    where x."tenant_id" = list_attendance.tenant
      and (list_attendance.user_id is null or x."user_id" = list_attendance.user_id)
      and (x."clock_in_at" at time zone list_attendance.time_zone)::date between list_attendance.from_date and list_attendance.to_date
  );
end;
$$;
revoke execute on function "better_supabase"."list_attendance"(uuid, date, date, uuid, text) from public, anon;
grant execute on function "better_supabase"."list_attendance"(uuid, date, date, uuid, text) to authenticated, service_role;

-- Hours per person and day in time_zone: the seconds worked, how many records
-- and, when a country is given and public holidays are installed, the holiday
-- the day falls on. A record counts on the day it started.
create or replace function "better_supabase"."attendance_summary"(tenant uuid, from_date date, to_date date, user_id uuid default null, time_zone text default 'UTC', country text default null, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', attendance_summary.tenant, 'attendance.read'), false)
    or (attendance_summary.user_id is not null and attendance_summary.user_id = (select auth.uid()) and coalesce(better_supabase.can('tenant', attendance_summary.tenant, 'attendance.record'), false))) then
    raise exception 'not allowed to read attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('userId', d.user_id, 'on', d.day, 'workedSeconds', d.worked, 'records', d.records,
      'open', d.open, 'holiday', null)
      order by d.day, d.user_id), '[]'::jsonb)
    from (
      select x."user_id" as user_id, (x."clock_in_at" at time zone attendance_summary.time_zone)::date as day,
        sum(case when x."clock_out_at" is null then 0
          else extract(epoch from x."clock_out_at" - x."clock_in_at") - x."break_seconds" end)::integer as worked,
        count(*)::integer as records, bool_or(x."clock_out_at" is null) as open
      from "better_supabase"."attendance_records" x
      where x."tenant_id" = attendance_summary.tenant
        and (attendance_summary.user_id is null or x."user_id" = attendance_summary.user_id)
        and (x."clock_in_at" at time zone attendance_summary.time_zone)::date between attendance_summary.from_date and attendance_summary.to_date
      group by x."user_id", (x."clock_in_at" at time zone attendance_summary.time_zone)::date
    ) d
  );
end;
$$;
revoke execute on function "better_supabase"."attendance_summary"(uuid, date, date, uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."attendance_summary"(uuid, date, date, uuid, text, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."attendance_records" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('attendance.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."attendance_records" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."attendance_records" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."attendance_records" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What attendance declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_attendance"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"attendance","level":3,"operations":{"read":"attendance.read","record":"attendance.record","manage":"attendance.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_attendance"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_attendance"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_203_attendance.sql
-- better-supabase module: attendance
-- @bsb-block-data attendance
-- @bsb-hash sha256:56b08bd0a7a64c6ad28ac5a1063b955378ec33c3dfb731164ed8d9ab0e2486f5
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('attendance', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_203_attendance.sql
-- better-supabase module: attendance
-- @bsb-block attendance@1 managed
-- @bsb-hash sha256:ea9f7b8d2b914ae89a4457f9503dff99c84445ef33218e43ead11e6034b57d60
-- Clock in and clock out records per person with breaks, one open record at a time, corrections with a reason, and daily hours per person that mark public holidays.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Attendance: clock in and out records with corrections, and daily hours per
-- person that mark public holidays. Time entries and shifts are separate; this
-- is the record of presence.

-- One stretch of presence of a person: clocked in, and clocked out when it
-- ends. A person has at most one open record. Breaks are seconds taken off.
create table "better_supabase"."attendance_records" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "user_id" uuid not null,
  "clock_in_at" timestamptz not null,
  "clock_out_at" timestamptz,
  "break_seconds" integer not null default 0 constraint bsb_attendance_records_break_seconds_check check ("break_seconds" >= 0),
  "source" text not null default 'web' constraint bsb_attendance_records_source_check check ("source" in ('web', 'mobile', 'kiosk', 'manual')),
  "location" text constraint bsb_attendance_records_location_check check ("location" is null or length("location") <= 200),
  "note" text constraint bsb_attendance_records_note_check check ("note" is null or length("note") <= 2000),
  "corrected_at" timestamptz,
  "corrected_by" uuid,
  "correction_reason" text constraint bsb_attendance_records_correction_reason_check check ("correction_reason" is null or length("correction_reason") <= 2000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_attendance_records_check check ("clock_out_at" is null or "clock_out_at" > "clock_in_at"),
  constraint bsb_attendance_records_check1 check ("clock_out_at" is null or "break_seconds" <= extract(epoch from "clock_out_at" - "clock_in_at"))
);
create unique index "attendance_records_open_key" on "better_supabase"."attendance_records" ("org_id", "user_id") where "clock_out_at" is null;
create index "attendance_records_user_idx" on "better_supabase"."attendance_records" ("org_id", "user_id", "clock_in_at" desc);
alter table "better_supabase"."attendance_records" enable row level security;
revoke all on "better_supabase"."attendance_records" from public, anon, authenticated;
grant select on "better_supabase"."attendance_records" to authenticated;
grant all on "better_supabase"."attendance_records" to service_role;
create policy bsb_attendance_records_read on "better_supabase"."attendance_records"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('attendance.read'))) or "user_id" = (select auth.uid()));

-- Clocks a person in now, or at `at` (manage only, and never in the future by
-- more than a minute for a person recording their own time). The person is the
-- caller by default.

create or replace function "better_supabase"."clock_in"(tenant uuid, user_id uuid default null, at timestamptz default null, source text default 'web', location text default null, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid;
  v_at timestamptz := coalesce(clock_in.at, now());
  v_row "better_supabase"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_user := coalesce(clock_in.user_id, (select auth.uid()));
  if v_user is null then
    raise exception 'name the person to record' using errcode = '22023', hint = 'ATTENDANCE_USER_REQUIRED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.record'), false)) or coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if clock_in.at is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', clock_in.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  begin
    insert into "better_supabase"."attendance_records" ("org_id", "user_id", "clock_in_at", "source", "location", "note", "created_by")
    values (clock_in.tenant, v_user, v_at, coalesce(nullif(clock_in.source, ''), 'web'), nullif(trim(clock_in.location), ''), nullif(trim(clock_in.note), ''), (select auth.uid()))
    returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person is already clocked in' using errcode = 'PT409', hint = 'ATTENDANCE_ALREADY_CLOCKED_IN';
    when check_violation then
      raise exception 'source is web, mobile, kiosk or manual, and the note is up to 2000 characters' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."clock_in"(uuid, uuid, timestamptz, text, text, text) from public, anon;
grant execute on function "better_supabase"."clock_in"(uuid, uuid, timestamptz, text, text, text) to authenticated, service_role;

-- Clocks a person out, closing the open record, with the seconds of break to
-- take off. The person is the caller by default.
create or replace function "better_supabase"."clock_out"(tenant uuid, user_id uuid default null, at timestamptz default null, break_seconds integer default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid;
  v_at timestamptz := coalesce(clock_out.at, now());
  v_row "better_supabase"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_user := coalesce(clock_out.user_id, (select auth.uid()));
  if v_user is null then
    raise exception 'name the person to record' using errcode = '22023', hint = 'ATTENDANCE_USER_REQUIRED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_user = (select auth.uid()) and coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.record'), false)) or coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if clock_out.at is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', clock_out.tenant, 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."attendance_records" x
    where x."org_id" = clock_out.tenant and x."user_id" = v_user and x."clock_out_at" is null for update;
  if not found then
    raise exception 'the person is not clocked in' using errcode = 'P0002', hint = 'ATTENDANCE_NOT_CLOCKED_IN';
  end if;
  begin
    update "better_supabase"."attendance_records" x set "clock_out_at" = v_at, "break_seconds" = coalesce(clock_out.break_seconds, 0)
    where x."id" = v_row."id" returning * into v_row;
  exception
    when check_violation then
      raise exception 'clock out after clocking in, and take off no more break than the time worked' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."clock_out"(uuid, uuid, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."clock_out"(uuid, uuid, timestamptz, integer) to authenticated, service_role;

-- Corrects a record's times and break. A reason is required and stays on the
-- record. Needs attendance.manage.
create or replace function "better_supabase"."correct_attendance"(record_id uuid, clock_in timestamptz, clock_out timestamptz, break_seconds integer, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."attendance_records"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."attendance_records" x where x."id" = correct_attendance.record_id for update;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'attendance.read'), false)) or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'attendance.manage'), false))
      or (v_row."user_id" = (select auth.uid()) and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'attendance.record'), false)))) then
    raise exception 'no such attendance record you can read' using errcode = 'P0002', hint = 'ATTENDANCE_RECORD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'attendance.manage'), false)) then
    raise exception 'not allowed to record attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  if nullif(trim(correct_attendance.reason), '') is null or correct_attendance.clock_in is null then
    raise exception 'a correction has a clock-in time and a reason' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end if;
  begin
    update "better_supabase"."attendance_records" x set "clock_in_at" = correct_attendance.clock_in, "clock_out_at" = correct_attendance.clock_out,
      "break_seconds" = coalesce(correct_attendance.break_seconds, 0), "corrected_at" = now(),
      "corrected_by" = (select auth.uid()), "correction_reason" = trim(correct_attendance.reason)
    where x."id" = v_row."id" returning * into v_row;
  exception
    when unique_violation then
      raise exception 'the person has another open record' using errcode = 'PT409', hint = 'ATTENDANCE_ALREADY_CLOCKED_IN';
    when check_violation then
      raise exception 'clock out after clocking in, and take off no more break than the time worked' using errcode = '22023', hint = 'ATTENDANCE_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'userId', v_row."user_id",
      'clockIn', v_row."clock_in_at", 'clockOut', v_row."clock_out_at", 'breakSeconds', v_row."break_seconds",
      'workedSeconds', case when v_row."clock_out_at" is null then null
        else (extract(epoch from v_row."clock_out_at" - v_row."clock_in_at") - v_row."break_seconds")::integer end,
      'source', v_row."source", 'location', v_row."location", 'note', v_row."note",
      'correctedAt', v_row."corrected_at", 'correctionReason', v_row."correction_reason", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."correct_attendance"(uuid, timestamptz, timestamptz, integer, text) from public, anon;
grant execute on function "better_supabase"."correct_attendance"(uuid, timestamptz, timestamptz, integer, text) to authenticated, service_role;

-- Records that start between two dates (inclusive, in time_zone), newest
-- first. Without user_id: everyone's, which needs attendance.read; a person
-- lists their own with attendance.record.
create or replace function "better_supabase"."list_attendance"(tenant uuid, from_date date, to_date date, user_id uuid default null, time_zone text default 'UTC')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_attendance.tenant, 'attendance.read'), false)
    or (list_attendance.user_id is not null and list_attendance.user_id = (select auth.uid()) and coalesce(better_supabase.can('tenant', list_attendance.tenant, 'attendance.record'), false))) then
    raise exception 'not allowed to read attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'userId', x."user_id",
      'clockIn', x."clock_in_at", 'clockOut', x."clock_out_at", 'breakSeconds', x."break_seconds",
      'workedSeconds', case when x."clock_out_at" is null then null
        else (extract(epoch from x."clock_out_at" - x."clock_in_at") - x."break_seconds")::integer end,
      'source', x."source", 'location', x."location", 'note', x."note",
      'correctedAt', x."corrected_at", 'correctionReason', x."correction_reason", 'createdAt', x."created_at") order by x."clock_in_at" desc), '[]'::jsonb)
    from "better_supabase"."attendance_records" x
    where x."org_id" = list_attendance.tenant
      and (list_attendance.user_id is null or x."user_id" = list_attendance.user_id)
      and (x."clock_in_at" at time zone list_attendance.time_zone)::date between list_attendance.from_date and list_attendance.to_date
  );
end;
$$;
revoke execute on function "better_supabase"."list_attendance"(uuid, date, date, uuid, text) from public, anon;
grant execute on function "better_supabase"."list_attendance"(uuid, date, date, uuid, text) to authenticated, service_role;

-- Hours per person and day in time_zone: the seconds worked, how many records
-- and, when a country is given and public holidays are installed, the holiday
-- the day falls on. A record counts on the day it started.
create or replace function "better_supabase"."attendance_summary"(tenant uuid, from_date date, to_date date, user_id uuid default null, time_zone text default 'UTC', country text default null, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', attendance_summary.tenant, 'attendance.read'), false)
    or (attendance_summary.user_id is not null and attendance_summary.user_id = (select auth.uid()) and coalesce(better_supabase.can('tenant', attendance_summary.tenant, 'attendance.record'), false))) then
    raise exception 'not allowed to read attendance' using errcode = '42501', hint = 'ATTENDANCE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('userId', d.user_id, 'on', d.day, 'workedSeconds', d.worked, 'records', d.records,
      'open', d.open, 'holiday', null)
      order by d.day, d.user_id), '[]'::jsonb)
    from (
      select x."user_id" as user_id, (x."clock_in_at" at time zone attendance_summary.time_zone)::date as day,
        sum(case when x."clock_out_at" is null then 0
          else extract(epoch from x."clock_out_at" - x."clock_in_at") - x."break_seconds" end)::integer as worked,
        count(*)::integer as records, bool_or(x."clock_out_at" is null) as open
      from "better_supabase"."attendance_records" x
      where x."org_id" = attendance_summary.tenant
        and (attendance_summary.user_id is null or x."user_id" = attendance_summary.user_id)
        and (x."clock_in_at" at time zone attendance_summary.time_zone)::date between attendance_summary.from_date and attendance_summary.to_date
      group by x."user_id", (x."clock_in_at" at time zone attendance_summary.time_zone)::date
    ) d
  );
end;
$$;
revoke execute on function "better_supabase"."attendance_summary"(uuid, date, date, uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."attendance_summary"(uuid, date, date, uuid, text, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."attendance_records" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('attendance.read'))) or "user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."attendance_records" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."attendance_records" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."attendance_records" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- What attendance declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_attendance"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"attendance","level":3,"operations":{"read":"attendance.read","record":"attendance.record","manage":"attendance.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_attendance"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_attendance"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_203_attendance.sql
-- better-supabase module: attendance
-- @bsb-block-data attendance
-- @bsb-hash sha256:56b08bd0a7a64c6ad28ac5a1063b955378ec33c3dfb731164ed8d9ab0e2486f5
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('attendance', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
