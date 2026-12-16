-- better-supabase module: sla
-- @bsb-block sla@2 managed
-- @bsb-hash sha256:44e202b2ff30a17f2281f4f25ab71d460c793268afdbd69db33371e7037a597e
-- Service levels on any registered record: first response, next response and resolution clocks from a policy per type, priority and criteria, business hours with holiday calendars, pauses while the record waits, a failed flag that stays after a breach, and warnings and breaches a job records.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Service levels on any record: response and resolution clocks from a
-- policy per record type and priority, in business hours, paused while the
-- record waits, with warnings and breaches recorded by a job.
-- A holiday calendar: dates, as { on, name }, that business-hours clocks skip.
create table "better_supabase"."sla_calendars" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_sla_calendars_name_check check (length("name") >= 1 and length("name") <= 200),
  "holidays" jsonb not null default '[]'::jsonb constraint bsb_sla_calendars_holidays_check check (jsonb_typeof("holidays") = 'array'),
  -- The IANA zone its business hours and holidays are in; null uses
  -- blocks.sla.options.businessHours.timeZone.
  "time_zone" text constraint bsb_sla_calendars_time_zone_check check ("time_zone" is null or length("time_zone") >= 1 and length("time_zone") <= 64),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "name")
);
alter table "better_supabase"."sla_calendars" enable row level security;
revoke all on "better_supabase"."sla_calendars" from public, anon, authenticated;
grant select on "better_supabase"."sla_calendars" to authenticated;
grant all on "better_supabase"."sla_calendars" to service_role;
create policy bsb_sla_calendars_read on "better_supabase"."sla_calendars"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sla.read'))));

create table "better_supabase"."sla_policies" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "name" text not null constraint bsb_sla_policies_name_check check (length("name") >= 1 and length("name") <= 200),
  "priority" text,
  "first_response_minutes" integer constraint bsb_sla_policies_first_response_minutes_check check ("first_response_minutes" > 0),
  "next_response_minutes" integer constraint bsb_sla_policies_next_response_minutes_check check ("next_response_minutes" > 0),
  "resolution_minutes" integer constraint bsb_sla_policies_resolution_minutes_check check ("resolution_minutes" > 0),
  "warn_at_bps" integer not null default 8000 constraint bsb_sla_policies_warn_at_bps_check check ("warn_at_bps" >= 1 and "warn_at_bps" <= 9999),
  "business_hours" boolean not null default false,
  "escalations" jsonb not null default '[]'::jsonb constraint bsb_sla_policies_escalations_check check (jsonb_typeof("escalations") = 'array'),
  "criteria" jsonb constraint bsb_sla_policies_criteria_check check ("criteria" is null or jsonb_typeof("criteria") = 'object'),
  "targets" jsonb constraint bsb_sla_policies_targets_check check ("targets" is null or jsonb_typeof("targets") = 'object'),
  "priority_matrix" jsonb constraint bsb_sla_policies_priority_matrix_check check ("priority_matrix" is null or jsonb_typeof("priority_matrix") = 'object'),
  "calendar_id" uuid references "better_supabase"."sla_calendars" ("id") on delete set null,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index sla_policies_match_idx on "better_supabase"."sla_policies" ("tenant_id", "subject_type", coalesce("priority", '')) where "archived_at" is null and "criteria" is null;
create index sla_policies_calendar_idx on "better_supabase"."sla_policies" ("calendar_id");
alter table "better_supabase"."sla_policies" enable row level security;
revoke all on "better_supabase"."sla_policies" from public, anon, authenticated;
grant select on "better_supabase"."sla_policies" to authenticated;
grant all on "better_supabase"."sla_policies" to service_role;
create policy bsb_sla_policies_read on "better_supabase"."sla_policies"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sla.read'))));

create table "better_supabase"."sla_clocks" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "policy_id" uuid references "better_supabase"."sla_policies" ("id") on delete set null,
  "metric" text not null constraint bsb_sla_clocks_metric_check check ("metric" in ('first_response', 'next_response', 'resolution')),
  "started_at" timestamptz not null,
  "due_at" timestamptz not null,
  "paused_at" timestamptz,
  "paused_seconds" integer not null default 0,
  "warned_at" timestamptz,
  "breached_at" timestamptz,
  "failed_at" timestamptz,
  "priority" text,
  "met_at" timestamptz,
  "created_at" timestamptz not null default now()
);
create unique index sla_clocks_open_idx on "better_supabase"."sla_clocks" ("subject_type", "subject_id", "metric") where "met_at" is null;
create index sla_clocks_due_idx on "better_supabase"."sla_clocks" ("due_at") where "met_at" is null and "paused_at" is null;
create index sla_clocks_policy_idx on "better_supabase"."sla_clocks" ("policy_id");
alter table "better_supabase"."sla_clocks" enable row level security;
revoke all on "better_supabase"."sla_clocks" from public, anon, authenticated;
grant select on "better_supabase"."sla_clocks" to authenticated;
grant all on "better_supabase"."sla_clocks" to service_role;

-- One row per fired ladder step, so a step runs once per clock.
create table "better_supabase"."sla_escalations" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "clock_id" uuid not null references "better_supabase"."sla_clocks" ("id") on delete cascade,
  "at_bps" integer not null,
  "action" text not null constraint bsb_sla_escalations_action_check check ("action" in ('notify', 'reassign', 'page')),
  "target" text,
  "result" text not null,
  "fired_at" timestamptz not null default now(),
  unique ("clock_id", "at_bps", "action")
);
alter table "better_supabase"."sla_escalations" enable row level security;
revoke all on "better_supabase"."sla_escalations" from public, anon, authenticated;
grant select on "better_supabase"."sla_escalations" to authenticated;
grant all on "better_supabase"."sla_escalations" to service_role;
create policy bsb_sla_escalations_read on "better_supabase"."sla_escalations"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sla.read'))));

-- Whether the caller may read the subject a row of sla names, apart from
-- the permission of the types in the gate (ADR 1232): the subject row has to be
-- visible to them (its own policies apply), with the record grants and team
-- check of the types that have them. plpgsql, so a statement plans only the
-- branch of the type it reads and a table a later module creates binds late.
create or replace function "better_supabase"."sla_subject_readable"(subject_type text, subject_id text, tenant uuid)
returns boolean
language plpgsql
stable
security invoker
cost 1000
set search_path = ''
as $$
begin
  case sla_subject_readable.subject_type
    when 'company' then return coalesce(exists (select 1 from "better_supabase"."companies" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'person' then return coalesce(exists (select 1 from "better_supabase"."people" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'deal' then return coalesce(exists (select 1 from "better_supabase"."deals" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'activity' then return coalesce(exists (select 1 from "better_supabase"."activities" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'quote' then return coalesce(exists (select 1 from "better_supabase"."quotes" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'work_item' then return coalesce(exists (select 1 from "better_supabase"."work_items" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'work_project' then return coalesce(exists (select 1 from "better_supabase"."work_projects" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'ledger_account' then return coalesce(exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'invoice' then return coalesce(exists (select 1 from "better_supabase"."invoices" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'product' then return coalesce(exists (select 1 from "better_supabase"."products" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'product_variant' then return coalesce(exists (select 1 from "better_supabase"."product_variants" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'order' then return coalesce(exists (select 1 from "better_supabase"."orders" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'calendar_event' then return coalesce(exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'booking' then return coalesce(exists (select 1 from "better_supabase"."bookings" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'case' then return coalesce(exists (select 1 from "better_supabase"."cases" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'form' then return coalesce(exists (select 1 from "better_supabase"."forms" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'document' then return coalesce(exists (select 1 from "better_supabase"."documents" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'customer' then return coalesce(exists (select 1 from "public"."customers" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."organization_id" = sla_subject_readable.tenant) and (sla_subject_readable.tenant = any(array(select better_supabase.tenant_ids_with('customers.read'))) or "better_supabase"."is_subject_member"('customer', sla_subject_readable.subject_id)), false);
    when 'drive_node' then return coalesce(exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant and ((sla_subject_readable.tenant = any(array(select better_supabase.tenant_ids_with('drive.read'))) and coalesce("better_supabase"."drive_node_readable"(s."id"), false)) or "better_supabase"."is_subject_member"('drive_node', sla_subject_readable.subject_id))), false);
    when 'organization' then return coalesce(exists (select 1 from "public"."organizations" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."id" = sla_subject_readable.tenant), false);
    when 'application' then return coalesce(exists (select 1 from "better_supabase"."applications" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."tenant_id" = sla_subject_readable.tenant), false);
    when 'change_request' then return coalesce(exists (select 1 from "public"."change_requests" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."organization_id" = sla_subject_readable.tenant), false);
    when 'project' then return coalesce(exists (select 1 from "public"."projects" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."organization_id" = sla_subject_readable.tenant), false);
    when 'task' then return coalesce(exists (select 1 from "public"."tasks" s where s."id" = (sla_subject_readable.subject_id)::uuid and s."organization_id" = sla_subject_readable.tenant), false);
    else return coalesce(coalesce("better_supabase"."can_subject"(sla_subject_readable.subject_type, sla_subject_readable.subject_id, 'read'), false), false);
  end case;
end;
$$;
revoke execute on function "better_supabase"."sla_subject_readable"(text, text, uuid) from public, anon;
grant execute on function "better_supabase"."sla_subject_readable"(text, text, uuid) to authenticated, service_role;
create policy bsb_sla_clocks_read on "better_supabase"."sla_clocks"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sla.read'))) and case "better_supabase"."sla_clocks"."subject_type"
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = ("better_supabase"."sla_clocks"."subject_id")::uuid and s."organization_id" = "better_supabase"."sla_clocks"."tenant_id") and ("better_supabase"."sla_clocks"."tenant_id" = any(array(select better_supabase.tenant_ids_with('customers.read'))) or "better_supabase"."is_subject_member"('customer', "better_supabase"."sla_clocks"."subject_id"))
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = ("better_supabase"."sla_clocks"."subject_id")::uuid and s."tenant_id" = "better_supabase"."sla_clocks"."tenant_id" and (("better_supabase"."sla_clocks"."tenant_id" = any(array(select better_supabase.tenant_ids_with('drive.read'))) and coalesce("better_supabase"."drive_node_readable"(s."id"), false)) or "better_supabase"."is_subject_member"('drive_node', "better_supabase"."sla_clocks"."subject_id")))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = ("better_supabase"."sla_clocks"."subject_id")::uuid and s."id" = "better_supabase"."sla_clocks"."tenant_id")
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = ("better_supabase"."sla_clocks"."subject_id")::uuid and s."organization_id" = "better_supabase"."sla_clocks"."tenant_id")
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = ("better_supabase"."sla_clocks"."subject_id")::uuid and s."organization_id" = "better_supabase"."sla_clocks"."tenant_id")
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = ("better_supabase"."sla_clocks"."subject_id")::uuid and s."organization_id" = "better_supabase"."sla_clocks"."tenant_id")
    else (coalesce("better_supabase"."sla_clocks"."subject_type" = any(array['company', 'person', 'deal', 'activity', 'quote', 'work_item', 'work_project', 'ledger_account', 'invoice', 'product', 'product_variant', 'order', 'calendar_event', 'booking', 'case', 'form', 'document', 'application']), false) = false or ("better_supabase"."sla_clocks"."tenant_id", "better_supabase"."sla_clocks"."subject_type") in (select t.tenant, g.type from better_supabase.tenant_ids_with('contacts.read') as t(tenant) cross join unnest(array['company', 'person']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('deals.read') as t(tenant) cross join unnest(array['deal']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('activities.read') as t(tenant) cross join unnest(array['activity']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('quotes.read') as t(tenant) cross join unnest(array['quote']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('tasks.read') as t(tenant) cross join unnest(array['work_item', 'work_project']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('ledger.read') as t(tenant) cross join unnest(array['ledger_account']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('invoices.read') as t(tenant) cross join unnest(array['invoice']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('catalog.read') as t(tenant) cross join unnest(array['product', 'product_variant']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('orders.read') as t(tenant) cross join unnest(array['order']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('calendar.read') as t(tenant) cross join unnest(array['calendar_event']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('bookings.read') as t(tenant) cross join unnest(array['booking']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('cases.read') as t(tenant) cross join unnest(array['case']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('forms.read') as t(tenant) cross join unnest(array['form']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('documents.read') as t(tenant) cross join unnest(array['document']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('hiring.read') as t(tenant) cross join unnest(array['application']) as g(type))) and "better_supabase"."sla_subject_readable"("better_supabase"."sla_clocks"."subject_type", "better_supabase"."sla_clocks"."subject_id", "better_supabase"."sla_clocks"."tenant_id")
  end);

-- The time minutes of working time after start: business hours on the
-- configured weekdays in time_zone (a calendar's zone, else the configured
-- one), skipping the holidays (dates in that zone), or plain minutes.

create or replace function "better_supabase"."sla_due_at"(start timestamptz, minutes integer, business boolean, holidays date[] default null, time_zone text default null)
returns timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  v_zone text := coalesce(sla_due_at.time_zone, 'UTC');
  v_left integer := sla_due_at.minutes;
  v_local timestamp := sla_due_at.start at time zone v_zone;
  v_open timestamp;
  v_close timestamp;
  v_take integer;
begin
  if not sla_due_at.business then
    return sla_due_at.start + make_interval(mins => sla_due_at.minutes);
  end if;
  for v_day in 0..400 loop
    v_open := date_trunc('day', v_local) + '09:00'::time;
    v_close := date_trunc('day', v_local) + '17:00'::time;
    if extract(isodow from v_local)::integer = any ('{1,2,3,4,5}'::integer[])
      and not (v_local::date = any (coalesce(sla_due_at.holidays, '{}'::date[])))
      and v_local < v_close then
      v_local := greatest(v_local, v_open);
      v_take := least(v_left, (extract(epoch from v_close - v_local) / 60)::integer);
      v_local := v_local + make_interval(mins => v_take);
      v_left := v_left - v_take;
      if v_left <= 0 then
        return v_local at time zone v_zone;
      end if;
    end if;
    v_local := date_trunc('day', v_local) + interval '1 day';
  end loop;
  raise exception 'no business hours within 400 days' using errcode = '22023', hint = 'SLA_HOURS_INVALID';
end;
$$;
revoke execute on function "better_supabase"."sla_due_at"(timestamptz, integer, boolean, date[], text) from public, anon;
grant execute on function "better_supabase"."sla_due_at"(timestamptz, integer, boolean, date[], text) to authenticated, service_role;

-- The dates of a holiday calendar, or null without one.
create or replace function "better_supabase"."sla_holidays"(calendar uuid)
returns date[]
language sql
stable
security definer
set search_path = ''
as $$
  select (select coalesce(array_agg((h ->> 'on')::date), '{}'::date[]) from "better_supabase"."sla_calendars" c cross join lateral jsonb_array_elements(c."holidays") h where c."id" = sla_holidays.calendar)
$$;
revoke execute on function "better_supabase"."sla_holidays"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."sla_holidays"(uuid) to service_role;

-- The time zone of a holiday calendar, or null for the configured one.
create or replace function "better_supabase"."sla_time_zone"(calendar uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select (select c."time_zone" from "better_supabase"."sla_calendars" c where c."id" = sla_time_zone.calendar)
$$;
revoke execute on function "better_supabase"."sla_time_zone"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."sla_time_zone"(uuid) to service_role;

-- Creates or changes a policy: name, subjectType, priority (null for every
-- priority), firstResponseMinutes, nextResponseMinutes, resolutionMinutes,
-- warnAtBps, businessHours, archived, criteria (a filter tree over the
-- record type's rule fields; null matches every record), targets (minutes per
-- priority: { "urgent": { firstResponseMinutes, nextResponseMinutes,
-- resolutionMinutes } }) and calendarId (a holiday calendar).
create or replace function "better_supabase"."upsert_sla_policy"(tenant uuid, policy uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := upsert_sla_policy.policy;
  v_fields jsonb;
  v_type text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', upsert_sla_policy.tenant, 'sla.manage'), false)) then
    raise exception 'not allowed to manage service levels' using errcode = '42501', hint = 'SLA_FORBIDDEN';
  end if;
  if upsert_sla_policy.attrs ? 'criteria' and upsert_sla_policy.attrs -> 'criteria' <> 'null'::jsonb then
    v_type := coalesce(upsert_sla_policy.attrs ->> 'subjectType', (select x."subject_type" from "better_supabase"."sla_policies" x where x."id" = v_id and x."tenant_id" = upsert_sla_policy.tenant));
    v_fields := "better_supabase"."rule_field_map"(v_type);
    if v_fields is null or v_fields = '{}'::jsonb then
      raise exception 'no rule fields for this record type; sync them first' using errcode = '22023', hint = 'SLA_FIELDS_MISSING';
    end if;
    perform "better_supabase"."rule_check"(upsert_sla_policy.attrs -> 'criteria', v_fields, 1);
  end if;
  if upsert_sla_policy.attrs ? 'targets' and upsert_sla_policy.attrs -> 'targets' <> 'null'::jsonb and (
    jsonb_typeof(upsert_sla_policy.attrs -> 'targets') <> 'object'
    or exists (
      select 1 from jsonb_each(upsert_sla_policy.attrs -> 'targets') t
      where jsonb_typeof(t.value) <> 'object'
        or exists (
          select 1 from jsonb_each(t.value) m
          where m.key not in ('firstResponseMinutes', 'nextResponseMinutes', 'resolutionMinutes')
            or jsonb_typeof(m.value) <> 'number' or m.value::text !~ '^[1-9][0-9]{0,8}$'
        )
    )
  ) then
    raise exception 'targets are minutes per priority: firstResponseMinutes, nextResponseMinutes and resolutionMinutes' using errcode = '22023', hint = 'SLA_TARGETS_INVALID';
  end if;
  if upsert_sla_policy.attrs ? 'priorityMatrix' and upsert_sla_policy.attrs -> 'priorityMatrix' <> 'null'::jsonb and (
    jsonb_typeof(upsert_sla_policy.attrs -> 'priorityMatrix') <> 'object'
    or exists (
      select 1 from jsonb_each(upsert_sla_policy.attrs -> 'priorityMatrix') i
      where jsonb_typeof(i.value) <> 'object'
        or exists (
          select 1 from jsonb_each(i.value) u
          where jsonb_typeof(u.value) <> 'string' or length(u.value #>> '{}') not between 1 and 64
        )
    )
  ) then
    raise exception 'priorityMatrix maps each impact to an object that maps each urgency to a priority name' using errcode = '22023', hint = 'SLA_MATRIX_INVALID';
  end if;
  if nullif(upsert_sla_policy.attrs ->> 'calendarId', '') is not null and not exists (
    select 1 from "better_supabase"."sla_calendars" c where c."id" = (upsert_sla_policy.attrs ->> 'calendarId')::uuid and c."tenant_id" = upsert_sla_policy.tenant
  ) then
    raise exception 'calendar not found' using errcode = 'P0002', hint = 'SLA_CALENDAR_NOT_FOUND';
  end if;
  if upsert_sla_policy.attrs ? 'escalations' and upsert_sla_policy.attrs -> 'escalations' <> 'null'::jsonb and (
    jsonb_typeof(upsert_sla_policy.attrs -> 'escalations') <> 'array'
    or exists (
      select 1 from jsonb_array_elements(upsert_sla_policy.attrs -> 'escalations') s
      where jsonb_typeof(s) <> 'object'
        or not coalesce(case when s ->> 'atBps' ~ '^[0-9]{1,5}$' then (s ->> 'atBps')::integer between 1 and 50000 end, false)
        or coalesce(s ->> 'action', '') not in ('notify', 'reassign', 'page')
        or (s ->> 'action' = 'reassign' and coalesce(s ->> 'target', '') = '')
    )
  ) then
    raise exception 'escalations are steps of atBps (1 to 50000 basis points), action (notify, reassign or page) and a target for reassign' using errcode = '22023', hint = 'SLA_ESCALATION_INVALID';
  end if;
  begin
    if v_id is null then
      insert into "better_supabase"."sla_policies" ("tenant_id", "subject_type", "name", "priority", "first_response_minutes", "next_response_minutes", "resolution_minutes", "warn_at_bps", "business_hours", "escalations", "criteria", "targets", "priority_matrix", "calendar_id")
      values (upsert_sla_policy.tenant, upsert_sla_policy.attrs ->> 'subjectType', upsert_sla_policy.attrs ->> 'name', upsert_sla_policy.attrs ->> 'priority', (upsert_sla_policy.attrs ->> 'firstResponseMinutes')::integer, (upsert_sla_policy.attrs ->> 'nextResponseMinutes')::integer, (upsert_sla_policy.attrs ->> 'resolutionMinutes')::integer, coalesce((upsert_sla_policy.attrs ->> 'warnAtBps')::integer, 8000), coalesce((upsert_sla_policy.attrs ->> 'businessHours')::boolean, false), coalesce(nullif(upsert_sla_policy.attrs -> 'escalations', 'null'::jsonb), '[]'::jsonb), nullif(upsert_sla_policy.attrs -> 'criteria', 'null'::jsonb), nullif(upsert_sla_policy.attrs -> 'targets', 'null'::jsonb), nullif(upsert_sla_policy.attrs -> 'priorityMatrix', 'null'::jsonb), nullif(upsert_sla_policy.attrs ->> 'calendarId', '')::uuid)
      returning "id" into v_id;
    else
      update "better_supabase"."sla_policies" x set
        "name" = coalesce(upsert_sla_policy.attrs ->> 'name', x."name"),
        "priority" = case when upsert_sla_policy.attrs ? 'priority' then upsert_sla_policy.attrs ->> 'priority' else x."priority" end,
        "first_response_minutes" = case when upsert_sla_policy.attrs ? 'firstResponseMinutes' then (upsert_sla_policy.attrs ->> 'firstResponseMinutes')::integer else x."first_response_minutes" end,
        "next_response_minutes" = case when upsert_sla_policy.attrs ? 'nextResponseMinutes' then (upsert_sla_policy.attrs ->> 'nextResponseMinutes')::integer else x."next_response_minutes" end,
        "resolution_minutes" = case when upsert_sla_policy.attrs ? 'resolutionMinutes' then (upsert_sla_policy.attrs ->> 'resolutionMinutes')::integer else x."resolution_minutes" end,
        "warn_at_bps" = coalesce((upsert_sla_policy.attrs ->> 'warnAtBps')::integer, x."warn_at_bps"),
        "business_hours" = coalesce((upsert_sla_policy.attrs ->> 'businessHours')::boolean, x."business_hours"),
        "escalations" = case when upsert_sla_policy.attrs ? 'escalations' then coalesce(nullif(upsert_sla_policy.attrs -> 'escalations', 'null'::jsonb), '[]'::jsonb) else x."escalations" end,
        "criteria" = case when upsert_sla_policy.attrs ? 'criteria' then nullif(upsert_sla_policy.attrs -> 'criteria', 'null'::jsonb) else x."criteria" end,
        "targets" = case when upsert_sla_policy.attrs ? 'targets' then nullif(upsert_sla_policy.attrs -> 'targets', 'null'::jsonb) else x."targets" end,
        "priority_matrix" = case when upsert_sla_policy.attrs ? 'priorityMatrix' then nullif(upsert_sla_policy.attrs -> 'priorityMatrix', 'null'::jsonb) else x."priority_matrix" end,
        "calendar_id" = case when upsert_sla_policy.attrs ? 'calendarId' then nullif(upsert_sla_policy.attrs ->> 'calendarId', '')::uuid else x."calendar_id" end,
        "archived_at" = case when coalesce((upsert_sla_policy.attrs ->> 'archived')::boolean, false) then coalesce(x."archived_at", now()) else x."archived_at" end,
        "updated_at" = now()
      where x."id" = v_id and x."tenant_id" = upsert_sla_policy.tenant;
      if not found then
        raise exception 'policy not found' using errcode = 'P0002', hint = 'SLA_POLICY_NOT_FOUND';
      end if;
    end if;
  exception when unique_violation then
    raise exception 'another active policy covers this record type and priority' using errcode = '23505', hint = 'SLA_POLICY_TAKEN';
  when check_violation or not_null_violation or invalid_text_representation then
    raise exception 'a policy needs a name, a record type and positive minutes' using errcode = '22023', hint = 'SLA_POLICY_INVALID';
  end;
  return (select to_jsonb(x) from "better_supabase"."sla_policies" x where x."id" = v_id);
end;
$$;
revoke execute on function "better_supabase"."upsert_sla_policy"(uuid, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_sla_policy"(uuid, uuid, jsonb) to authenticated, service_role;

-- Creates or changes a holiday calendar: attrs is { name, holidays, timeZone }
-- with holidays as [{ on: 'YYYY-MM-DD', name }]; holidays replaces the list.
-- timeZone is an IANA zone for its business hours, or null for the
-- configured one.
create or replace function "better_supabase"."upsert_sla_calendar"(tenant uuid, calendar uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := upsert_sla_calendar.calendar;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', upsert_sla_calendar.tenant, 'sla.manage'), false)) then
    raise exception 'not allowed to manage service levels' using errcode = '42501', hint = 'SLA_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_sla_calendar.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'SLA_CALENDAR_INVALID';
  end if;
  if upsert_sla_calendar.attrs ? 'holidays' and (
    jsonb_typeof(upsert_sla_calendar.attrs -> 'holidays') is distinct from 'array'
    or jsonb_array_length(upsert_sla_calendar.attrs -> 'holidays') > 1000
    or exists (
      select 1 from jsonb_array_elements(upsert_sla_calendar.attrs -> 'holidays') h
      where jsonb_typeof(h) <> 'object' or coalesce(h ->> 'on', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
    )
  ) then
    raise exception 'holidays are a list of { on: YYYY-MM-DD, name }' using errcode = '22023', hint = 'SLA_CALENDAR_INVALID';
  end if;
  if nullif(upsert_sla_calendar.attrs ->> 'timeZone', '') is not null and not exists (
    select 1 from pg_catalog.pg_timezone_names z where z.name = upsert_sla_calendar.attrs ->> 'timeZone'
  ) then
    raise exception 'timeZone must be an IANA time zone, such as Europe/Amsterdam' using errcode = '22023', hint = 'SLA_CALENDAR_TIME_ZONE_INVALID';
  end if;
  begin
    if v_id is null then
      insert into "better_supabase"."sla_calendars" ("tenant_id", "name", "holidays", "time_zone")
      values (upsert_sla_calendar.tenant, upsert_sla_calendar.attrs ->> 'name', coalesce(upsert_sla_calendar.attrs -> 'holidays', '[]'::jsonb), nullif(upsert_sla_calendar.attrs ->> 'timeZone', ''))
      returning "id" into v_id;
    else
      update "better_supabase"."sla_calendars" x set
        "name" = coalesce(upsert_sla_calendar.attrs ->> 'name', x."name"),
        "holidays" = coalesce(upsert_sla_calendar.attrs -> 'holidays', x."holidays"),
        "time_zone" = case when upsert_sla_calendar.attrs ? 'timeZone' then nullif(upsert_sla_calendar.attrs ->> 'timeZone', '') else x."time_zone" end,
        "updated_at" = now()
      where x."id" = v_id and x."tenant_id" = upsert_sla_calendar.tenant;
      if not found then
        raise exception 'calendar not found' using errcode = 'P0002', hint = 'SLA_CALENDAR_NOT_FOUND';
      end if;
    end if;
  exception when unique_violation then
    raise exception 'another calendar in this organization has this name' using errcode = '23505', hint = 'SLA_CALENDAR_TAKEN';
  when check_violation or not_null_violation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a calendar needs a name and valid dates' using errcode = '22023', hint = 'SLA_CALENDAR_INVALID';
  end;
  return (select to_jsonb(x) from "better_supabase"."sla_calendars" x where x."id" = v_id);
end;
$$;
revoke execute on function "better_supabase"."upsert_sla_calendar"(uuid, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_sla_calendar"(uuid, uuid, jsonb) to authenticated, service_role;

-- The organization's holiday calendars by name.
create or replace function "better_supabase"."list_sla_calendars"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', list_sla_calendars.tenant, 'sla.read'), false)) then
    raise exception 'not allowed to read service levels' using errcode = '42501', hint = 'SLA_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(to_jsonb(x) order by x."name")
    from "better_supabase"."sla_calendars" x where x."tenant_id" = list_sla_calendars.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_sla_calendars"(uuid) from public, anon;
grant execute on function "better_supabase"."list_sla_calendars"(uuid) to authenticated, service_role;

-- Removes a calendar; policies that used it count every working day again.
create or replace function "better_supabase"."delete_sla_calendar"(calendar uuid)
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
  select x."tenant_id" into v_tenant from "better_supabase"."sla_calendars" x where x."id" = delete_sla_calendar.calendar;
  if v_tenant is null then
    return false;
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_tenant, 'sla.read'), false)) then
    return false;
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_tenant, 'sla.manage'), false)) then
    raise exception 'not allowed to manage service levels' using errcode = '42501', hint = 'SLA_FORBIDDEN';
  end if;
  delete from "better_supabase"."sla_calendars" x where x."id" = delete_sla_calendar.calendar;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_sla_calendar"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_sla_calendar"(uuid) to authenticated, service_role;

-- The columns of a record, as the rule fields' columns name them. Reads the
-- table directly, so only definer code calls it. PL/pgSQL binds the subject
-- tables at call time, so a module installed later can register a subject.
create or replace function "better_supabase"."sla_subject_row"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return case sla_subject_row.subject_type
    when 'message' then (select to_jsonb(s) from "better_supabase"."messages" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'conversation' then (select to_jsonb(s) from "better_supabase"."conversations" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'channel' then (select to_jsonb(s) from "better_supabase"."channels" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'company' then (select to_jsonb(s) from "better_supabase"."companies" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'person' then (select to_jsonb(s) from "better_supabase"."people" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'deal' then (select to_jsonb(s) from "better_supabase"."deals" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'course' then (select to_jsonb(s) from "better_supabase"."courses" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'post' then (select to_jsonb(s) from "better_supabase"."posts" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'activity' then (select to_jsonb(s) from "better_supabase"."activities" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'quote' then (select to_jsonb(s) from "better_supabase"."quotes" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'work_item' then (select to_jsonb(s) from "better_supabase"."work_items" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'work_project' then (select to_jsonb(s) from "better_supabase"."work_projects" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'employee' then (select to_jsonb(s) from "better_supabase"."employees" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'ledger_account' then (select to_jsonb(s) from "better_supabase"."ledger_accounts" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'invoice' then (select to_jsonb(s) from "better_supabase"."invoices" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'product' then (select to_jsonb(s) from "better_supabase"."products" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'product_variant' then (select to_jsonb(s) from "better_supabase"."product_variants" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'rfq' then (select to_jsonb(s) from "better_supabase"."rfqs" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'till' then (select to_jsonb(s) from "better_supabase"."tills" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'order' then (select to_jsonb(s) from "better_supabase"."orders" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'calendar_event' then (select to_jsonb(s) from "better_supabase"."calendar_events" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'booking' then (select to_jsonb(s) from "better_supabase"."bookings" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'asset' then (select to_jsonb(s) from "better_supabase"."assets" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'asset_location' then (select to_jsonb(s) from "better_supabase"."asset_locations" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'lease' then (select to_jsonb(s) from "better_supabase"."leases" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'rental' then (select to_jsonb(s) from "better_supabase"."rentals" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'financing_agreement' then (select to_jsonb(s) from "better_supabase"."financing_agreements" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'subscription' then (select to_jsonb(s) from "better_supabase"."subscriptions" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'value_wallet' then (select to_jsonb(s) from "better_supabase"."value_wallets" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'custom_object_record' then (select to_jsonb(s) from "better_supabase"."custom_object_records" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'expense_report' then (select to_jsonb(s) from "better_supabase"."expense_reports" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'expense_line' then (select to_jsonb(s) from "better_supabase"."expense_lines" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'donation_fund' then (select to_jsonb(s) from "better_supabase"."donation_funds" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'warranty_claim' then (select to_jsonb(s) from "better_supabase"."warranty_claims" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'work_order' then (select to_jsonb(s) from "better_supabase"."work_orders" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'shipment' then (select to_jsonb(s) from "better_supabase"."shipments" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'contract' then (select to_jsonb(s) from "better_supabase"."contracts" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'control' then (select to_jsonb(s) from "better_supabase"."controls" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'compliance_policy' then (select to_jsonb(s) from "better_supabase"."compliance_policies" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'qualification_type' then (select to_jsonb(s) from "better_supabase"."qualification_types" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'risk' then (select to_jsonb(s) from "better_supabase"."risks" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'case' then (select to_jsonb(s) from "better_supabase"."cases" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'inspection' then (select to_jsonb(s) from "better_supabase"."inspections" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'inspection_program' then (select to_jsonb(s) from "better_supabase"."inspection_programs" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'inspection_finding' then (select to_jsonb(s) from "better_supabase"."inspection_findings" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'form' then (select to_jsonb(s) from "better_supabase"."forms" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'meeting' then (select to_jsonb(s) from "better_supabase"."meetings" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'meeting_decision' then (select to_jsonb(s) from "better_supabase"."meeting_decisions" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'maintenance_plan' then (select to_jsonb(s) from "better_supabase"."maintenance_plans" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'dam_usage_right' then (select to_jsonb(s) from "better_supabase"."dam_usage_rights" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'lims_sample' then (select to_jsonb(s) from "better_supabase"."lims_samples" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'tax_code' then (select to_jsonb(s) from "better_supabase"."tax_codes" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'production_order' then (select to_jsonb(s) from "better_supabase"."production_orders" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'work_center' then (select to_jsonb(s) from "better_supabase"."work_centers" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'bank_account' then (select to_jsonb(s) from "better_supabase"."bank_accounts" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'care_plan' then (select to_jsonb(s) from "better_supabase"."care_plans" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'incident' then (select to_jsonb(s) from "better_supabase"."incidents" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'advisory' then (select to_jsonb(s) from "better_supabase"."advisories" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'advisory_product' then (select to_jsonb(s) from "better_supabase"."advisory_products" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'vulnerability' then (select to_jsonb(s) from "better_supabase"."vulnerabilities" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'content_entry' then (select to_jsonb(s) from "better_supabase"."content_entries" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'document' then (select to_jsonb(s) from "better_supabase"."documents" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'customer' then (select to_jsonb(s) from "public"."customers" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'drive_node' then (select to_jsonb(s) from "better_supabase"."drive_nodes" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'organization' then (select to_jsonb(s) from "public"."organizations" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'application' then (select to_jsonb(s) from "better_supabase"."applications" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'change_request' then (select to_jsonb(s) from "public"."change_requests" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'project' then (select to_jsonb(s) from "public"."projects" s where s."id" = (sla_subject_row.subject_id)::uuid)
    when 'task' then (select to_jsonb(s) from "public"."tasks" s where s."id" = (sla_subject_row.subject_id)::uuid)
    else null::jsonb
  end;
end;
$$;
revoke execute on function "better_supabase"."sla_subject_row"(text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."sla_subject_row"(text, text) to service_role;

-- Starts a record's clocks from the policy for its type and priority (the
-- exact priority first, then the policy without one; among those the
-- policies with criteria first, in name order, the first whose criteria the
-- record meets). Starting again, as when the priority changes, recomputes
-- the due times of the open clocks from when they started.

create or replace function "better_supabase"."start_sla_clocks"(subject_type text, subject_id text, priority text, trusted boolean default false, policy uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant text := (case start_sla_clocks.subject_type
      when 'message' then (select s."tenant_id"::text from "better_supabase"."messages" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'conversation' then (select s."tenant_id"::text from "better_supabase"."conversations" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'channel' then (select s."tenant_id"::text from "better_supabase"."channels" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'company' then (select s."tenant_id"::text from "better_supabase"."companies" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'person' then (select s."tenant_id"::text from "better_supabase"."people" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'deal' then (select s."tenant_id"::text from "better_supabase"."deals" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'course' then (select s."tenant_id"::text from "better_supabase"."courses" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'post' then (select s."tenant_id"::text from "better_supabase"."posts" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'activity' then (select s."tenant_id"::text from "better_supabase"."activities" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'quote' then (select s."tenant_id"::text from "better_supabase"."quotes" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'work_item' then (select s."tenant_id"::text from "better_supabase"."work_items" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'work_project' then (select s."tenant_id"::text from "better_supabase"."work_projects" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'employee' then (select s."tenant_id"::text from "better_supabase"."employees" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'ledger_account' then (select s."tenant_id"::text from "better_supabase"."ledger_accounts" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'invoice' then (select s."tenant_id"::text from "better_supabase"."invoices" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'product' then (select s."tenant_id"::text from "better_supabase"."products" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'product_variant' then (select s."tenant_id"::text from "better_supabase"."product_variants" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'rfq' then (select s."tenant_id"::text from "better_supabase"."rfqs" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'till' then (select s."tenant_id"::text from "better_supabase"."tills" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'order' then (select s."tenant_id"::text from "better_supabase"."orders" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'calendar_event' then (select s."tenant_id"::text from "better_supabase"."calendar_events" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'booking' then (select s."tenant_id"::text from "better_supabase"."bookings" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'asset' then (select s."tenant_id"::text from "better_supabase"."assets" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'asset_location' then (select s."tenant_id"::text from "better_supabase"."asset_locations" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'lease' then (select s."tenant_id"::text from "better_supabase"."leases" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'rental' then (select s."tenant_id"::text from "better_supabase"."rentals" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'financing_agreement' then (select s."tenant_id"::text from "better_supabase"."financing_agreements" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'subscription' then (select s."tenant_id"::text from "better_supabase"."subscriptions" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'value_wallet' then (select s."tenant_id"::text from "better_supabase"."value_wallets" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'custom_object_record' then (select s."tenant_id"::text from "better_supabase"."custom_object_records" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'expense_report' then (select s."tenant_id"::text from "better_supabase"."expense_reports" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'expense_line' then (select s."tenant_id"::text from "better_supabase"."expense_lines" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'donation_fund' then (select s."tenant_id"::text from "better_supabase"."donation_funds" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'warranty_claim' then (select s."tenant_id"::text from "better_supabase"."warranty_claims" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'work_order' then (select s."tenant_id"::text from "better_supabase"."work_orders" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'shipment' then (select s."tenant_id"::text from "better_supabase"."shipments" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'contract' then (select s."tenant_id"::text from "better_supabase"."contracts" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'control' then (select s."tenant_id"::text from "better_supabase"."controls" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'compliance_policy' then (select s."tenant_id"::text from "better_supabase"."compliance_policies" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'qualification_type' then (select s."tenant_id"::text from "better_supabase"."qualification_types" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'risk' then (select s."tenant_id"::text from "better_supabase"."risks" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'case' then (select s."tenant_id"::text from "better_supabase"."cases" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'inspection' then (select s."tenant_id"::text from "better_supabase"."inspections" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'inspection_program' then (select s."tenant_id"::text from "better_supabase"."inspection_programs" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'inspection_finding' then (select s."tenant_id"::text from "better_supabase"."inspection_findings" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'form' then (select s."tenant_id"::text from "better_supabase"."forms" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'meeting' then (select s."tenant_id"::text from "better_supabase"."meetings" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'meeting_decision' then (select s."tenant_id"::text from "better_supabase"."meeting_decisions" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'maintenance_plan' then (select s."tenant_id"::text from "better_supabase"."maintenance_plans" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'dam_usage_right' then (select s."tenant_id"::text from "better_supabase"."dam_usage_rights" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'lims_sample' then (select s."tenant_id"::text from "better_supabase"."lims_samples" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'tax_code' then (select s."tenant_id"::text from "better_supabase"."tax_codes" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'production_order' then (select s."tenant_id"::text from "better_supabase"."production_orders" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'work_center' then (select s."tenant_id"::text from "better_supabase"."work_centers" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'bank_account' then (select s."tenant_id"::text from "better_supabase"."bank_accounts" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'care_plan' then (select s."tenant_id"::text from "better_supabase"."care_plans" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'incident' then (select s."tenant_id"::text from "better_supabase"."incidents" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'advisory' then (select s."tenant_id"::text from "better_supabase"."advisories" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'advisory_product' then (select s."tenant_id"::text from "better_supabase"."advisory_products" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'vulnerability' then (select s."tenant_id"::text from "better_supabase"."vulnerabilities" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'content_entry' then (select s."tenant_id"::text from "better_supabase"."content_entries" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'document' then (select s."tenant_id"::text from "better_supabase"."documents" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'customer' then (select s."organization_id"::text from "public"."customers" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'drive_node' then (select s."tenant_id"::text from "better_supabase"."drive_nodes" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'organization' then (select s."id"::text from "public"."organizations" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'application' then (select s."tenant_id"::text from "better_supabase"."applications" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'change_request' then (select s."organization_id"::text from "public"."change_requests" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'project' then (select s."organization_id"::text from "public"."projects" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      when 'task' then (select s."organization_id"::text from "public"."tasks" s where s."id" = (start_sla_clocks.subject_id)::uuid)
      else null::text
    end);
  v_policy "better_supabase"."sla_policies";
  v_candidate "better_supabase"."sla_policies";
  v_metric text;
  v_minutes integer;
  v_matches integer := 0;
  v_fields jsonb;
  v_row jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_tenant is null then
    raise exception 'unknown record' using errcode = 'P0002', hint = 'SLA_SUBJECT_INVALID';
  end if;
  if not (start_sla_clocks.trusted and pg_trigger_depth() > 0) and not ((auth.role() = 'service_role') or (case start_sla_clocks.subject_type
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."custom_object_records")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (start_sla_clocks.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"(start_sla_clocks.subject_type, start_sla_clocks.subject_id, 'read'))) then
    raise exception 'not allowed to start clocks on this record' using errcode = '42501', hint = 'SLA_FORBIDDEN';
  end if;
  if start_sla_clocks.policy is not null then
    select * into v_policy from "better_supabase"."sla_policies" x
    where x."id" = start_sla_clocks.policy
      and x."tenant_id" = better_supabase.try_column_type(v_tenant, (null::"better_supabase"."sla_policies")."tenant_id") and x."subject_type" = start_sla_clocks.subject_type and x."archived_at" is null;
    if v_policy."id" is null then
      raise exception 'policy not found for this record type' using errcode = 'P0002', hint = 'SLA_POLICY_NOT_FOUND';
    end if;
  else
  for v_candidate in
    select * from "better_supabase"."sla_policies" x
    where x."tenant_id" = better_supabase.try_column_type(v_tenant, (null::"better_supabase"."sla_policies")."tenant_id") and x."subject_type" = start_sla_clocks.subject_type and x."archived_at" is null
      and (x."priority" = start_sla_clocks.priority or x."priority" is null)
    order by x."priority" nulls last, (x."criteria" is null), x."name", x."id"
  loop
    if v_candidate."criteria" is not null then
      if v_row is null then
        v_row := "better_supabase"."sla_subject_row"(start_sla_clocks.subject_type, start_sla_clocks.subject_id);
        v_fields := "better_supabase"."rule_field_map"(start_sla_clocks.subject_type);
      end if;
      if not "better_supabase"."rule_matches"(v_candidate."criteria", coalesce(v_row, '{}'::jsonb), v_fields, 'UTC', now()) then
        continue;
      end if;
    end if;
    v_matches := v_matches + 1;
    if v_matches = 1 then
      v_policy := v_candidate;
    end if;
    exit;
  end loop;
  end if;
  if v_policy."id" is null then
    return '[]'::jsonb;
  end if;
  foreach v_metric in array array['first_response', 'resolution'] loop
    v_minutes := coalesce(case when start_sla_clocks.priority is not null then nullif(v_policy."targets" -> start_sla_clocks.priority ->> (case v_metric when 'first_response' then 'firstResponseMinutes' when 'next_response' then 'nextResponseMinutes' else 'resolutionMinutes' end), '')::integer end, case v_metric when 'first_response' then v_policy."first_response_minutes" when 'next_response' then v_policy."next_response_minutes" else v_policy."resolution_minutes" end);
    if v_minutes is null then
      continue;
    end if;
    update "better_supabase"."sla_clocks" x set "policy_id" = v_policy."id",
      "priority" = start_sla_clocks.priority,
      "due_at" = "better_supabase"."sla_due_at"(x."started_at", v_minutes, v_policy."business_hours", "better_supabase"."sla_holidays"(v_policy."calendar_id"), "better_supabase"."sla_time_zone"(v_policy."calendar_id")) + make_interval(secs => x."paused_seconds")
    where x."subject_type" = start_sla_clocks.subject_type and x."subject_id" = start_sla_clocks.subject_id
      and x."metric" = v_metric and x."met_at" is null;
    if not found and not exists (
      select 1 from "better_supabase"."sla_clocks" x where x."subject_type" = start_sla_clocks.subject_type and x."subject_id" = start_sla_clocks.subject_id and x."metric" = v_metric
    ) then
      insert into "better_supabase"."sla_clocks" ("tenant_id", "subject_type", "subject_id", "policy_id", "metric", "started_at", "due_at", "priority")
      values (v_policy."tenant_id", start_sla_clocks.subject_type, start_sla_clocks.subject_id, v_policy."id", v_metric, now(),
        "better_supabase"."sla_due_at"(now(), v_minutes, v_policy."business_hours", "better_supabase"."sla_holidays"(v_policy."calendar_id"), "better_supabase"."sla_time_zone"(v_policy."calendar_id")), start_sla_clocks.priority);
    end if;
  end loop;
  return "better_supabase"."sla_clocks_of"(start_sla_clocks.subject_type, start_sla_clocks.subject_id);
end;
$$;
revoke execute on function "better_supabase"."start_sla_clocks"(text, text, text, boolean, uuid) from public, anon;
grant execute on function "better_supabase"."start_sla_clocks"(text, text, text, boolean, uuid) to authenticated, service_role;

-- Moves a record's clocks: responded meets the response clock and starts
-- the next-response clock; resolved meets every open clock; reopened starts
-- a new resolution clock; paused and resumed stop and restart them, moving
-- the due times by the pause.
create or replace function "better_supabase"."record_sla_event"(subject_type text, subject_id text, event text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant text := (case record_sla_event.subject_type
      when 'message' then (select s."tenant_id"::text from "better_supabase"."messages" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'conversation' then (select s."tenant_id"::text from "better_supabase"."conversations" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'channel' then (select s."tenant_id"::text from "better_supabase"."channels" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'company' then (select s."tenant_id"::text from "better_supabase"."companies" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'person' then (select s."tenant_id"::text from "better_supabase"."people" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'deal' then (select s."tenant_id"::text from "better_supabase"."deals" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'course' then (select s."tenant_id"::text from "better_supabase"."courses" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'post' then (select s."tenant_id"::text from "better_supabase"."posts" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'activity' then (select s."tenant_id"::text from "better_supabase"."activities" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'quote' then (select s."tenant_id"::text from "better_supabase"."quotes" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'work_item' then (select s."tenant_id"::text from "better_supabase"."work_items" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'work_project' then (select s."tenant_id"::text from "better_supabase"."work_projects" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'employee' then (select s."tenant_id"::text from "better_supabase"."employees" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'ledger_account' then (select s."tenant_id"::text from "better_supabase"."ledger_accounts" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'invoice' then (select s."tenant_id"::text from "better_supabase"."invoices" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'product' then (select s."tenant_id"::text from "better_supabase"."products" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'product_variant' then (select s."tenant_id"::text from "better_supabase"."product_variants" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'rfq' then (select s."tenant_id"::text from "better_supabase"."rfqs" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'till' then (select s."tenant_id"::text from "better_supabase"."tills" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'order' then (select s."tenant_id"::text from "better_supabase"."orders" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'calendar_event' then (select s."tenant_id"::text from "better_supabase"."calendar_events" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'booking' then (select s."tenant_id"::text from "better_supabase"."bookings" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'asset' then (select s."tenant_id"::text from "better_supabase"."assets" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'asset_location' then (select s."tenant_id"::text from "better_supabase"."asset_locations" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'lease' then (select s."tenant_id"::text from "better_supabase"."leases" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'rental' then (select s."tenant_id"::text from "better_supabase"."rentals" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'financing_agreement' then (select s."tenant_id"::text from "better_supabase"."financing_agreements" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'subscription' then (select s."tenant_id"::text from "better_supabase"."subscriptions" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'value_wallet' then (select s."tenant_id"::text from "better_supabase"."value_wallets" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'custom_object_record' then (select s."tenant_id"::text from "better_supabase"."custom_object_records" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'expense_report' then (select s."tenant_id"::text from "better_supabase"."expense_reports" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'expense_line' then (select s."tenant_id"::text from "better_supabase"."expense_lines" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'donation_fund' then (select s."tenant_id"::text from "better_supabase"."donation_funds" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'warranty_claim' then (select s."tenant_id"::text from "better_supabase"."warranty_claims" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'work_order' then (select s."tenant_id"::text from "better_supabase"."work_orders" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'shipment' then (select s."tenant_id"::text from "better_supabase"."shipments" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'contract' then (select s."tenant_id"::text from "better_supabase"."contracts" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'control' then (select s."tenant_id"::text from "better_supabase"."controls" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'compliance_policy' then (select s."tenant_id"::text from "better_supabase"."compliance_policies" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'qualification_type' then (select s."tenant_id"::text from "better_supabase"."qualification_types" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'risk' then (select s."tenant_id"::text from "better_supabase"."risks" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'case' then (select s."tenant_id"::text from "better_supabase"."cases" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'inspection' then (select s."tenant_id"::text from "better_supabase"."inspections" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'inspection_program' then (select s."tenant_id"::text from "better_supabase"."inspection_programs" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'inspection_finding' then (select s."tenant_id"::text from "better_supabase"."inspection_findings" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'form' then (select s."tenant_id"::text from "better_supabase"."forms" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'meeting' then (select s."tenant_id"::text from "better_supabase"."meetings" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'meeting_decision' then (select s."tenant_id"::text from "better_supabase"."meeting_decisions" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'maintenance_plan' then (select s."tenant_id"::text from "better_supabase"."maintenance_plans" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'dam_usage_right' then (select s."tenant_id"::text from "better_supabase"."dam_usage_rights" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'lims_sample' then (select s."tenant_id"::text from "better_supabase"."lims_samples" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'tax_code' then (select s."tenant_id"::text from "better_supabase"."tax_codes" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'production_order' then (select s."tenant_id"::text from "better_supabase"."production_orders" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'work_center' then (select s."tenant_id"::text from "better_supabase"."work_centers" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'bank_account' then (select s."tenant_id"::text from "better_supabase"."bank_accounts" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'care_plan' then (select s."tenant_id"::text from "better_supabase"."care_plans" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'incident' then (select s."tenant_id"::text from "better_supabase"."incidents" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'advisory' then (select s."tenant_id"::text from "better_supabase"."advisories" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'advisory_product' then (select s."tenant_id"::text from "better_supabase"."advisory_products" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'vulnerability' then (select s."tenant_id"::text from "better_supabase"."vulnerabilities" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'content_entry' then (select s."tenant_id"::text from "better_supabase"."content_entries" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'document' then (select s."tenant_id"::text from "better_supabase"."documents" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'customer' then (select s."organization_id"::text from "public"."customers" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'drive_node' then (select s."tenant_id"::text from "better_supabase"."drive_nodes" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'organization' then (select s."id"::text from "public"."organizations" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'application' then (select s."tenant_id"::text from "better_supabase"."applications" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'change_request' then (select s."organization_id"::text from "public"."change_requests" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'project' then (select s."organization_id"::text from "public"."projects" s where s."id" = (record_sla_event.subject_id)::uuid)
      when 'task' then (select s."organization_id"::text from "public"."tasks" s where s."id" = (record_sla_event.subject_id)::uuid)
      else null::text
    end);
  v_clock "better_supabase"."sla_clocks";
  v_policy "better_supabase"."sla_policies";
  v_meet text[];
  v_late uuid[];
  v_fresh uuid[];
  v_priority text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_tenant is null then
    raise exception 'unknown record' using errcode = 'P0002', hint = 'SLA_SUBJECT_INVALID';
  end if;
  if pg_trigger_depth() = 0 and not ((auth.role() = 'service_role') or (case record_sla_event.subject_type
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."custom_object_records")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (record_sla_event.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (record_sla_event.subject_id)::uuid and s."id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (record_sla_event.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (record_sla_event.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = (record_sla_event.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (record_sla_event.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"(record_sla_event.subject_type, record_sla_event.subject_id, 'read'))) then
    raise exception 'not allowed to move clocks on this record' using errcode = '42501', hint = 'SLA_FORBIDDEN';
  end if;
  case record_sla_event.event
    when 'responded' then v_meet := array['first_response', 'next_response'];
    when 'resolved' then v_meet := array['first_response', 'next_response', 'resolution'];
    when 'paused' then
      update "better_supabase"."sla_clocks" x set "paused_at" = now()
      where x."subject_type" = record_sla_event.subject_type and x."subject_id" = record_sla_event.subject_id
        and x."met_at" is null and x."paused_at" is null;
      return "better_supabase"."sla_clocks_of"(record_sla_event.subject_type, record_sla_event.subject_id);
    when 'resumed' then
      update "better_supabase"."sla_clocks" x set
        "due_at" = x."due_at" + (now() - x."paused_at"),
        "paused_seconds" = x."paused_seconds" + extract(epoch from now() - x."paused_at")::integer,
        "paused_at" = null
      where x."subject_type" = record_sla_event.subject_type and x."subject_id" = record_sla_event.subject_id
        and x."met_at" is null and x."paused_at" is not null;
      return "better_supabase"."sla_clocks_of"(record_sla_event.subject_type, record_sla_event.subject_id);
    when 'reopened' then v_meet := array[]::text[];
    else
      raise exception 'event is responded, resolved, reopened, paused or resumed' using errcode = '22023', hint = 'SLA_EVENT_INVALID';
  end case;
  -- A clock met after its due time failed for good, even if no check saw it breach.
  select coalesce(array_agg(x."id"), '{}'), coalesce(array_agg(x."id") filter (where x."breached_at" is null), '{}') into v_late, v_fresh
  from "better_supabase"."sla_clocks" x
  where x."subject_type" = record_sla_event.subject_type and x."subject_id" = record_sla_event.subject_id
    and x."met_at" is null and x."metric" = any (v_meet)
    and now() > x."due_at" + coalesce(now() - x."paused_at", interval '0');
  for v_clock in
    update "better_supabase"."sla_clocks" x set "met_at" = now(), "paused_at" = null,
      "paused_seconds" = x."paused_seconds" + coalesce(extract(epoch from now() - x."paused_at")::integer, 0),
      "failed_at" = case when x."id" = any (v_late) then coalesce(x."failed_at", now()) else x."failed_at" end,
      "breached_at" = case when x."id" = any (v_fresh) then now() else x."breached_at" end
    where x."subject_type" = record_sla_event.subject_type and x."subject_id" = record_sla_event.subject_id
      and x."met_at" is null and x."metric" = any (v_meet)
    returning *
  loop
    if v_clock."id" = any (v_fresh) then
      perform "better_supabase".emit_event('sla.breached', jsonb_build_object('organizationId', v_clock."tenant_id", 'clockId', v_clock."id", 'subjectType', v_clock."subject_type", 'subjectId', v_clock."subject_id", 'metric', v_clock."metric", 'dueAt', v_clock."due_at"), 'sla-clocks/' || v_clock."id"::text, (v_clock."tenant_id"::text)::text, null, 'better-supabase/sla');
    end if;
    perform "better_supabase".emit_event('sla.completed', jsonb_build_object('organizationId', v_clock."tenant_id", 'clockId', v_clock."id", 'subjectType', v_clock."subject_type", 'subjectId', v_clock."subject_id", 'metric', v_clock."metric", 'dueAt', v_clock."due_at", 'late', v_clock."id" = any (v_late)), 'sla-clocks/' || v_clock."id"::text, (v_clock."tenant_id"::text)::text, null, 'better-supabase/sla');
  end loop;
  select x.* into v_policy from "better_supabase"."sla_clocks" c join "better_supabase"."sla_policies" x on x."id" = c."policy_id"
  where c."subject_type" = record_sla_event.subject_type and c."subject_id" = record_sla_event.subject_id
  order by c."created_at" desc limit 1;
  select c."priority" into v_priority from "better_supabase"."sla_clocks" c where c."subject_type" = record_sla_event.subject_type and c."subject_id" = record_sla_event.subject_id order by c."created_at" desc limit 1;
  if v_policy."id" is not null then
    if record_sla_event.event = 'responded' and coalesce(case when v_priority is not null then nullif(v_policy."targets" -> v_priority ->> (case 'next_response' when 'first_response' then 'firstResponseMinutes' when 'next_response' then 'nextResponseMinutes' else 'resolutionMinutes' end), '')::integer end, case 'next_response' when 'first_response' then v_policy."first_response_minutes" when 'next_response' then v_policy."next_response_minutes" else v_policy."resolution_minutes" end) is not null
      and exists (select 1 from "better_supabase"."sla_clocks" x where x."subject_type" = record_sla_event.subject_type and x."subject_id" = record_sla_event.subject_id and x."metric" = 'resolution' and x."met_at" is null) then
      insert into "better_supabase"."sla_clocks" ("tenant_id", "subject_type", "subject_id", "policy_id", "metric", "started_at", "due_at", "priority")
      values (v_policy."tenant_id", record_sla_event.subject_type, record_sla_event.subject_id, v_policy."id", 'next_response', now(),
        "better_supabase"."sla_due_at"(now(), coalesce(case when v_priority is not null then nullif(v_policy."targets" -> v_priority ->> (case 'next_response' when 'first_response' then 'firstResponseMinutes' when 'next_response' then 'nextResponseMinutes' else 'resolutionMinutes' end), '')::integer end, case 'next_response' when 'first_response' then v_policy."first_response_minutes" when 'next_response' then v_policy."next_response_minutes" else v_policy."resolution_minutes" end), v_policy."business_hours", "better_supabase"."sla_holidays"(v_policy."calendar_id"), "better_supabase"."sla_time_zone"(v_policy."calendar_id")), v_priority)
      on conflict do nothing;
    elsif record_sla_event.event = 'reopened' and coalesce(case when v_priority is not null then nullif(v_policy."targets" -> v_priority ->> (case 'resolution' when 'first_response' then 'firstResponseMinutes' when 'next_response' then 'nextResponseMinutes' else 'resolutionMinutes' end), '')::integer end, case 'resolution' when 'first_response' then v_policy."first_response_minutes" when 'next_response' then v_policy."next_response_minutes" else v_policy."resolution_minutes" end) is not null then
      insert into "better_supabase"."sla_clocks" ("tenant_id", "subject_type", "subject_id", "policy_id", "metric", "started_at", "due_at", "priority")
      values (v_policy."tenant_id", record_sla_event.subject_type, record_sla_event.subject_id, v_policy."id", 'resolution', now(),
        "better_supabase"."sla_due_at"(now(), coalesce(case when v_priority is not null then nullif(v_policy."targets" -> v_priority ->> (case 'resolution' when 'first_response' then 'firstResponseMinutes' when 'next_response' then 'nextResponseMinutes' else 'resolutionMinutes' end), '')::integer end, case 'resolution' when 'first_response' then v_policy."first_response_minutes" when 'next_response' then v_policy."next_response_minutes" else v_policy."resolution_minutes" end), v_policy."business_hours", "better_supabase"."sla_holidays"(v_policy."calendar_id"), "better_supabase"."sla_time_zone"(v_policy."calendar_id")), v_priority)
      on conflict do nothing;
    end if;
  end if;
  return "better_supabase"."sla_clocks_of"(record_sla_event.subject_type, record_sla_event.subject_id);
end;
$$;
revoke execute on function "better_supabase"."record_sla_event"(text, text, text) from public, anon;
grant execute on function "better_supabase"."record_sla_event"(text, text, text) to authenticated, service_role;

-- A record's clocks the caller can see, newest first, with their state:
-- running, paused, met, breached; whether it failed (breached once, even if
-- met since: the flag stays); the seconds left; and the seconds since the
-- start, in total (elapsedSeconds) and paused (pausedSeconds, the open pause
-- included), until the clock was met.
create or replace function "better_supabase"."sla_clocks_of"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object(
    'state', case
      when x."met_at" is not null then 'met'
      when x."paused_at" is not null then 'paused'
      when x."due_at" < now() then 'breached'
      else 'running' end,
    'failed', x."failed_at" is not null or x."breached_at" is not null or (x."met_at" is null and x."paused_at" is null and x."due_at" < now()),
    'atRisk', x."met_at" is null and x."paused_at" is null and x."due_at" >= now() and (
      x."warned_at" is not null
      or now() >= x."started_at" + (x."due_at" - x."started_at") * coalesce((select y."warn_at_bps" from "better_supabase"."sla_policies" y where y."id" = x."policy_id"), 8000) / 10000.0
    ),
    'secondsLeft', case when x."met_at" is null then extract(epoch from x."due_at" - coalesce(x."paused_at", now()))::integer end,
    'elapsedSeconds', extract(epoch from coalesce(x."met_at", now()) - x."started_at")::integer,
    'pausedSeconds', x."paused_seconds" + case when x."met_at" is null and x."paused_at" is not null then extract(epoch from now() - x."paused_at")::integer else 0 end
  ) order by x."created_at" desc, x."metric"), '[]'::jsonb)
  from "better_supabase"."sla_clocks" x
  where x."subject_type" = sla_clocks_of.subject_type and x."subject_id" = sla_clocks_of.subject_id
$$;
revoke execute on function "better_supabase"."sla_clocks_of"(text, text) from public, anon;
grant execute on function "better_supabase"."sla_clocks_of"(text, text) to authenticated, service_role;

-- The priority an impact and an urgency give in the priority matrix of the
-- record type's policy. The matrix counts only when exactly one active policy
-- of the type has one; otherwise, or for a pair the matrix doesn't list, null.
create or replace function "better_supabase"."sla_priority_of"(tenant uuid, subject_type text, impact text, urgency text)
returns text
language sql
stable
security invoker
set search_path = ''
as $$
  select case when count(*) = 1 then (array_agg(x."priority_matrix" -> sla_priority_of.impact ->> sla_priority_of.urgency))[1] end
  from "better_supabase"."sla_policies" x
  where x."tenant_id" = sla_priority_of.tenant and x."subject_type" = sla_priority_of.subject_type and x."archived_at" is null
    and x."priority_matrix" is not null
$$;
revoke execute on function "better_supabase"."sla_priority_of"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."sla_priority_of"(uuid, text, text, text) to authenticated, service_role;

-- The active policies that fit a record at a priority, best first: the exact
-- priority before the one without, policies with criteria first, by name.
-- With options.autoLink "unique", start_sla_clocks links nothing while more
-- than one is listed; pass the chosen one as its policy argument.
create or replace function "better_supabase"."sla_matching_policies"(subject_type text, subject_id text, priority text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant text := (case sla_matching_policies.subject_type
      when 'message' then (select s."tenant_id"::text from "better_supabase"."messages" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'conversation' then (select s."tenant_id"::text from "better_supabase"."conversations" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'channel' then (select s."tenant_id"::text from "better_supabase"."channels" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'company' then (select s."tenant_id"::text from "better_supabase"."companies" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'person' then (select s."tenant_id"::text from "better_supabase"."people" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'deal' then (select s."tenant_id"::text from "better_supabase"."deals" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'course' then (select s."tenant_id"::text from "better_supabase"."courses" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'post' then (select s."tenant_id"::text from "better_supabase"."posts" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'activity' then (select s."tenant_id"::text from "better_supabase"."activities" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'quote' then (select s."tenant_id"::text from "better_supabase"."quotes" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'work_item' then (select s."tenant_id"::text from "better_supabase"."work_items" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'work_project' then (select s."tenant_id"::text from "better_supabase"."work_projects" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'employee' then (select s."tenant_id"::text from "better_supabase"."employees" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'ledger_account' then (select s."tenant_id"::text from "better_supabase"."ledger_accounts" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'invoice' then (select s."tenant_id"::text from "better_supabase"."invoices" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'product' then (select s."tenant_id"::text from "better_supabase"."products" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'product_variant' then (select s."tenant_id"::text from "better_supabase"."product_variants" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'rfq' then (select s."tenant_id"::text from "better_supabase"."rfqs" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'till' then (select s."tenant_id"::text from "better_supabase"."tills" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'order' then (select s."tenant_id"::text from "better_supabase"."orders" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'calendar_event' then (select s."tenant_id"::text from "better_supabase"."calendar_events" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'booking' then (select s."tenant_id"::text from "better_supabase"."bookings" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'asset' then (select s."tenant_id"::text from "better_supabase"."assets" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'asset_location' then (select s."tenant_id"::text from "better_supabase"."asset_locations" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'lease' then (select s."tenant_id"::text from "better_supabase"."leases" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'rental' then (select s."tenant_id"::text from "better_supabase"."rentals" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'financing_agreement' then (select s."tenant_id"::text from "better_supabase"."financing_agreements" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'subscription' then (select s."tenant_id"::text from "better_supabase"."subscriptions" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'value_wallet' then (select s."tenant_id"::text from "better_supabase"."value_wallets" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'custom_object_record' then (select s."tenant_id"::text from "better_supabase"."custom_object_records" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'expense_report' then (select s."tenant_id"::text from "better_supabase"."expense_reports" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'expense_line' then (select s."tenant_id"::text from "better_supabase"."expense_lines" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'donation_fund' then (select s."tenant_id"::text from "better_supabase"."donation_funds" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'warranty_claim' then (select s."tenant_id"::text from "better_supabase"."warranty_claims" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'work_order' then (select s."tenant_id"::text from "better_supabase"."work_orders" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'shipment' then (select s."tenant_id"::text from "better_supabase"."shipments" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'contract' then (select s."tenant_id"::text from "better_supabase"."contracts" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'control' then (select s."tenant_id"::text from "better_supabase"."controls" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'compliance_policy' then (select s."tenant_id"::text from "better_supabase"."compliance_policies" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'qualification_type' then (select s."tenant_id"::text from "better_supabase"."qualification_types" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'risk' then (select s."tenant_id"::text from "better_supabase"."risks" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'case' then (select s."tenant_id"::text from "better_supabase"."cases" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'inspection' then (select s."tenant_id"::text from "better_supabase"."inspections" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'inspection_program' then (select s."tenant_id"::text from "better_supabase"."inspection_programs" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'inspection_finding' then (select s."tenant_id"::text from "better_supabase"."inspection_findings" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'form' then (select s."tenant_id"::text from "better_supabase"."forms" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'meeting' then (select s."tenant_id"::text from "better_supabase"."meetings" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'meeting_decision' then (select s."tenant_id"::text from "better_supabase"."meeting_decisions" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'maintenance_plan' then (select s."tenant_id"::text from "better_supabase"."maintenance_plans" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'dam_usage_right' then (select s."tenant_id"::text from "better_supabase"."dam_usage_rights" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'lims_sample' then (select s."tenant_id"::text from "better_supabase"."lims_samples" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'tax_code' then (select s."tenant_id"::text from "better_supabase"."tax_codes" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'production_order' then (select s."tenant_id"::text from "better_supabase"."production_orders" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'work_center' then (select s."tenant_id"::text from "better_supabase"."work_centers" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'bank_account' then (select s."tenant_id"::text from "better_supabase"."bank_accounts" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'care_plan' then (select s."tenant_id"::text from "better_supabase"."care_plans" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'incident' then (select s."tenant_id"::text from "better_supabase"."incidents" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'advisory' then (select s."tenant_id"::text from "better_supabase"."advisories" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'advisory_product' then (select s."tenant_id"::text from "better_supabase"."advisory_products" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'vulnerability' then (select s."tenant_id"::text from "better_supabase"."vulnerabilities" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'content_entry' then (select s."tenant_id"::text from "better_supabase"."content_entries" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'document' then (select s."tenant_id"::text from "better_supabase"."documents" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'customer' then (select s."organization_id"::text from "public"."customers" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'drive_node' then (select s."tenant_id"::text from "better_supabase"."drive_nodes" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'organization' then (select s."id"::text from "public"."organizations" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'application' then (select s."tenant_id"::text from "better_supabase"."applications" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'change_request' then (select s."organization_id"::text from "public"."change_requests" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'project' then (select s."organization_id"::text from "public"."projects" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      when 'task' then (select s."organization_id"::text from "public"."tasks" s where s."id" = (sla_matching_policies.subject_id)::uuid)
      else null::text
    end);
  v_candidate "better_supabase"."sla_policies";
  v_found jsonb := '[]'::jsonb;
  v_fields jsonb;
  v_row jsonb;
begin
  if v_tenant is null then
    raise exception 'unknown record' using errcode = 'P0002', hint = 'SLA_SUBJECT_INVALID';
  end if;
  if not ((auth.role() = 'service_role') or (case sla_matching_policies.subject_type
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."custom_object_records")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (sla_matching_policies.subject_id)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"(sla_matching_policies.subject_type, sla_matching_policies.subject_id, 'read'))) then
    raise exception 'not allowed to read the policies of this record' using errcode = '42501', hint = 'SLA_FORBIDDEN';
  end if;
  for v_candidate in
    select * from "better_supabase"."sla_policies" x
    where x."tenant_id" = better_supabase.try_column_type(v_tenant, (null::"better_supabase"."sla_policies")."tenant_id") and x."subject_type" = sla_matching_policies.subject_type and x."archived_at" is null
      and (x."priority" = sla_matching_policies.priority or x."priority" is null)
    order by x."priority" nulls last, (x."criteria" is null), x."name", x."id"
  loop
    if v_candidate."criteria" is not null then
      if v_row is null then
        v_row := "better_supabase"."sla_subject_row"(sla_matching_policies.subject_type, sla_matching_policies.subject_id);
        v_fields := "better_supabase"."rule_field_map"(sla_matching_policies.subject_type);
      end if;
      if not "better_supabase"."rule_matches"(v_candidate."criteria", coalesce(v_row, '{}'::jsonb), v_fields, 'UTC', now()) then
        continue;
      end if;
    end if;
    v_found := v_found || jsonb_build_array(jsonb_build_object('id', v_candidate."id", 'name', v_candidate."name", 'priority', v_candidate."priority"));
  end loop;
  return v_found;
end;
$$;
revoke execute on function "better_supabase"."sla_matching_policies"(text, text, text) from public, anon;
grant execute on function "better_supabase"."sla_matching_policies"(text, text, text) to authenticated, service_role;

-- Records warnings and breaches of running clocks and notifies the record's
-- watchers. Run it every minute or so from a job. Returns how many changed.
create or replace function "better_supabase"."check_sla_clocks"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_clock "better_supabase"."sla_clocks";
  v_count integer := 0;
  v_claims text;
  v_step record;
  v_result text;
begin
  for v_clock in
    update "better_supabase"."sla_clocks" x set "breached_at" = now(), "failed_at" = coalesce(x."failed_at", now())
    where x."met_at" is null and x."paused_at" is null and x."breached_at" is null and x."due_at" < now()
    returning *
  loop
    perform "better_supabase".emit_event('sla.breached', jsonb_build_object('organizationId', v_clock."tenant_id", 'clockId', v_clock."id", 'subjectType', v_clock."subject_type", 'subjectId', v_clock."subject_id", 'metric', v_clock."metric", 'dueAt', v_clock."due_at"), 'sla-clocks/' || v_clock."id"::text, (v_clock."tenant_id"::text)::text, null, 'better-supabase/sla');
    if better_supabase.import_run() is null then
        v_claims := current_setting('request.jwt.claims', true);
        perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
        perform "better_supabase"."notify"(jsonb_build_object(
      'type', 'sla.breached',
      'tenant', v_clock."tenant_id",
      'subject_type', v_clock."subject_type",
      'subject_id', v_clock."subject_id",
      'summary', v_clock."metric" || ' ' || 'breached',
      'priority', 'high',
      'key', 'sla.breached:' || v_clock."id"::text,
      'data', jsonb_build_object('clockId', v_clock."id", 'metric', v_clock."metric", 'dueAt', v_clock."due_at")
    ));
        perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
      end if;
    v_count := v_count + 1;
  end loop;
  for v_clock in
    update "better_supabase"."sla_clocks" x set "warned_at" = now()
    from "better_supabase"."sla_policies" y
    where y."id" = x."policy_id" and x."met_at" is null and x."paused_at" is null and x."warned_at" is null
      and x."breached_at" is null
      and now() >= x."started_at" + (x."due_at" - x."started_at") * y."warn_at_bps" / 10000.0
    returning x.*
  loop
    perform "better_supabase".emit_event('sla.warned', jsonb_build_object('organizationId', v_clock."tenant_id", 'clockId', v_clock."id", 'subjectType', v_clock."subject_type", 'subjectId', v_clock."subject_id", 'metric', v_clock."metric", 'dueAt', v_clock."due_at"), 'sla-clocks/' || v_clock."id"::text, (v_clock."tenant_id"::text)::text, null, 'better-supabase/sla');
    if better_supabase.import_run() is null then
        v_claims := current_setting('request.jwt.claims', true);
        perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
        perform "better_supabase"."notify"(jsonb_build_object(
      'type', 'sla.warned',
      'tenant', v_clock."tenant_id",
      'subject_type', v_clock."subject_type",
      'subject_id', v_clock."subject_id",
      'summary', v_clock."metric" || ' ' || 'warned',
      'priority', 'high',
      'key', 'sla.warned:' || v_clock."id"::text,
      'data', jsonb_build_object('clockId', v_clock."id", 'metric', v_clock."metric", 'dueAt', v_clock."due_at")
    ));
        perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
      end if;
    v_count := v_count + 1;
  end loop;
  for v_step in
    select x."id" as clock_id, (s ->> 'atBps')::integer as at_bps, s ->> 'action' as action, nullif(s ->> 'target', '') as target
    from "better_supabase"."sla_clocks" x
    join "better_supabase"."sla_policies" y on y."id" = x."policy_id"
    cross join lateral jsonb_array_elements(y."escalations") s
    where x."met_at" is null and x."paused_at" is null
      and now() >= x."started_at" + (x."due_at" - x."started_at") * (s ->> 'atBps')::integer / 10000.0
      and not exists (
        select 1 from "better_supabase"."sla_escalations" f
        where f."clock_id" = x."id" and f."at_bps" = (s ->> 'atBps')::integer and f."action" = s ->> 'action'
      )
    order by x."id", (s ->> 'atBps')::integer
  loop
    select * into v_clock from "better_supabase"."sla_clocks" x where x."id" = v_step.clock_id;
    v_result := case v_step.action when 'reassign' then 'skipped' else 'sent' end;
    if v_step.action = 'reassign' then
      null;
    end if;
    insert into "better_supabase"."sla_escalations" ("tenant_id", "clock_id", "at_bps", "action", "target", "result")
    values (v_clock."tenant_id", v_clock."id", v_step.at_bps, v_step.action, v_step.target, v_result)
    on conflict do nothing;
    if found then
      perform "better_supabase".emit_event('sla.escalated', jsonb_build_object('organizationId', v_clock."tenant_id", 'clockId', v_clock."id", 'subjectType', v_clock."subject_type", 'subjectId', v_clock."subject_id", 'metric', v_clock."metric", 'dueAt', v_clock."due_at", 'atBps', v_step.at_bps, 'action', v_step.action, 'target', v_step.target, 'result', v_result), 'sla-clocks/' || v_clock."id"::text, (v_clock."tenant_id"::text)::text, null, 'better-supabase/sla');
      if better_supabase.import_run() is null then
        v_claims := current_setting('request.jwt.claims', true);
        perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
        perform "better_supabase"."notify"(jsonb_build_object(
      'type', 'sla.escalated',
      'tenant', v_clock."tenant_id",
      'subject_type', v_clock."subject_type",
      'subject_id', v_clock."subject_id",
      'summary', v_clock."metric" || ' ' || 'escalated',
      'priority', case v_step.action when 'page' then 'urgent' else 'high' end,
      'key', 'sla.escalated:' || v_clock."id"::text || ':' || v_step.at_bps::text || ':' || v_step.action,
      'data', jsonb_build_object('clockId', v_clock."id", 'metric', v_clock."metric", 'dueAt', v_clock."due_at")
    ));
        perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
      end if;
      v_count := v_count + 1;
    end if;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."check_sla_clocks"() from public, anon, authenticated;
grant execute on function "better_supabase"."check_sla_clocks"() to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."sla_policies" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sla.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sla_policies" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sla_policies" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sla_policies" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sla_calendars" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sla.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sla_calendars" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sla_calendars" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sla_calendars" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sla_escalations" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sla.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sla_escalations" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sla_escalations" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sla_escalations" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sla_clocks" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('sla.read'))) and case "better_supabase"."sla_clocks"."subject_type"
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = ("better_supabase"."sla_clocks"."subject_id")::uuid and s."organization_id" = "better_supabase"."sla_clocks"."tenant_id") and ("better_supabase"."sla_clocks"."tenant_id" = any(array(select better_supabase.tenant_ids_with('customers.read'))) or "better_supabase"."is_subject_member"('customer', "better_supabase"."sla_clocks"."subject_id"))
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = ("better_supabase"."sla_clocks"."subject_id")::uuid and s."tenant_id" = "better_supabase"."sla_clocks"."tenant_id" and (("better_supabase"."sla_clocks"."tenant_id" = any(array(select better_supabase.tenant_ids_with('drive.read'))) and coalesce("better_supabase"."drive_node_readable"(s."id"), false)) or "better_supabase"."is_subject_member"('drive_node', "better_supabase"."sla_clocks"."subject_id")))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = ("better_supabase"."sla_clocks"."subject_id")::uuid and s."id" = "better_supabase"."sla_clocks"."tenant_id")
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = ("better_supabase"."sla_clocks"."subject_id")::uuid and s."organization_id" = "better_supabase"."sla_clocks"."tenant_id")
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = ("better_supabase"."sla_clocks"."subject_id")::uuid and s."organization_id" = "better_supabase"."sla_clocks"."tenant_id")
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = ("better_supabase"."sla_clocks"."subject_id")::uuid and s."organization_id" = "better_supabase"."sla_clocks"."tenant_id")
    else (coalesce("better_supabase"."sla_clocks"."subject_type" = any(array['company', 'person', 'deal', 'activity', 'quote', 'work_item', 'work_project', 'ledger_account', 'invoice', 'product', 'product_variant', 'order', 'calendar_event', 'booking', 'case', 'form', 'document', 'application']), false) = false or ("better_supabase"."sla_clocks"."tenant_id", "better_supabase"."sla_clocks"."subject_type") in (select t.tenant, g.type from better_supabase.tenant_ids_with('contacts.read') as t(tenant) cross join unnest(array['company', 'person']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('deals.read') as t(tenant) cross join unnest(array['deal']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('activities.read') as t(tenant) cross join unnest(array['activity']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('quotes.read') as t(tenant) cross join unnest(array['quote']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('tasks.read') as t(tenant) cross join unnest(array['work_item', 'work_project']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('ledger.read') as t(tenant) cross join unnest(array['ledger_account']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('invoices.read') as t(tenant) cross join unnest(array['invoice']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('catalog.read') as t(tenant) cross join unnest(array['product', 'product_variant']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('orders.read') as t(tenant) cross join unnest(array['order']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('calendar.read') as t(tenant) cross join unnest(array['calendar_event']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('bookings.read') as t(tenant) cross join unnest(array['booking']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('cases.read') as t(tenant) cross join unnest(array['case']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('forms.read') as t(tenant) cross join unnest(array['form']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('documents.read') as t(tenant) cross join unnest(array['document']) as g(type) union all select t.tenant, g.type from better_supabase.tenant_ids_with('hiring.read') as t(tenant) cross join unnest(array['application']) as g(type))) and "better_supabase"."sla_subject_readable"("better_supabase"."sla_clocks"."subject_type", "better_supabase"."sla_clocks"."subject_id", "better_supabase"."sla_clocks"."tenant_id")
  end)
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sla_clocks" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sla_clocks" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sla_clocks" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "sla_escalations_tenant_idx" on "better_supabase"."sla_escalations" ("tenant_id");
create index "sla_clocks_tenant_idx" on "better_supabase"."sla_clocks" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."sla_policies"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."sla_calendars"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.sla_policies deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"sla_policy","event_prefix":"sla_policy","archive_column":"archived_at"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.sla_calendars deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"sla_calendar","event_prefix":"sla_calendar"}');

-- blocks.sla.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

-- Helpers for the module's policies and triggers have no entry point.


create or replace function "api"."sla_due_at"(start timestamptz, minutes integer, business boolean, holidays date[] default null, time_zone text default null)
returns timestamptz
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."sla_due_at"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."sla_due_at"(timestamptz, integer, boolean, date[], text) from public, anon;
grant execute on function "api"."sla_due_at"(timestamptz, integer, boolean, date[], text) to authenticated, service_role;

create or replace function "api"."upsert_sla_policy"(tenant uuid, policy uuid, attrs jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_sla_policy"($1, $2, $3) $$;
revoke execute on function "api"."upsert_sla_policy"(uuid, uuid, jsonb) from public, anon;
grant execute on function "api"."upsert_sla_policy"(uuid, uuid, jsonb) to authenticated, service_role;

create or replace function "api"."upsert_sla_calendar"(tenant uuid, calendar uuid, attrs jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_sla_calendar"($1, $2, $3) $$;
revoke execute on function "api"."upsert_sla_calendar"(uuid, uuid, jsonb) from public, anon;
grant execute on function "api"."upsert_sla_calendar"(uuid, uuid, jsonb) to authenticated, service_role;

create or replace function "api"."list_sla_calendars"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_sla_calendars"($1) $$;
revoke execute on function "api"."list_sla_calendars"(uuid) from public, anon;
grant execute on function "api"."list_sla_calendars"(uuid) to authenticated, service_role;

create or replace function "api"."delete_sla_calendar"(calendar uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_sla_calendar"($1) $$;
revoke execute on function "api"."delete_sla_calendar"(uuid) from public, anon;
grant execute on function "api"."delete_sla_calendar"(uuid) to authenticated, service_role;

create or replace function "api"."start_sla_clocks"(subject_type text, subject_id text, priority text, trusted boolean default false, policy uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."start_sla_clocks"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."start_sla_clocks"(text, text, text, boolean, uuid) from public, anon;
grant execute on function "api"."start_sla_clocks"(text, text, text, boolean, uuid) to authenticated, service_role;

create or replace function "api"."record_sla_event"(subject_type text, subject_id text, event text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_sla_event"($1, $2, $3) $$;
revoke execute on function "api"."record_sla_event"(text, text, text) from public, anon;
grant execute on function "api"."record_sla_event"(text, text, text) to authenticated, service_role;

create or replace function "api"."sla_clocks_of"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."sla_clocks_of"($1, $2) $$;
revoke execute on function "api"."sla_clocks_of"(text, text) from public, anon;
grant execute on function "api"."sla_clocks_of"(text, text) to authenticated, service_role;

create or replace function "api"."sla_priority_of"(tenant uuid, subject_type text, impact text, urgency text)
returns text
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."sla_priority_of"($1, $2, $3, $4) $$;
revoke execute on function "api"."sla_priority_of"(uuid, text, text, text) from public, anon;
grant execute on function "api"."sla_priority_of"(uuid, text, text, text) to authenticated, service_role;

create or replace function "api"."sla_matching_policies"(subject_type text, subject_id text, priority text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."sla_matching_policies"($1, $2, $3) $$;
revoke execute on function "api"."sla_matching_policies"(text, text, text) from public, anon;
grant execute on function "api"."sla_matching_policies"(text, text, text) to authenticated, service_role;

create or replace function "api"."check_sla_clocks"()
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."check_sla_clocks"() $$;
revoke execute on function "api"."check_sla_clocks"() from public, anon, authenticated;
grant execute on function "api"."check_sla_clocks"() to service_role;
