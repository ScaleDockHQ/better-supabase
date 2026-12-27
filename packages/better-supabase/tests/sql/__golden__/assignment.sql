-- ==== alone: schema supabase/schemas/900_better_supabase_134_assignment.sql
-- better-supabase module: assignment
-- @bsb-block assignment@1 managed
-- @bsb-hash sha256:f63101de7cd6d9510d5a8702232a9bfc3dcc42308187ee58bf513256cfe4e23b
-- Queues of members that pick an owner for new leads, deals or tickets: round robin, weighted, fewest open items or a record field, within a territory written as rule conditions, skipping members on leave, outside hours or at a daily or weekly cap, with a log of every pick.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Assignment: queues of members that pick an owner for new records, by
-- round robin, weight, open workload or a record field, within a territory of
-- rule conditions, skipping members on leave, outside hours or at a cap.
create table "better_supabase"."assignment_queues" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_assignment_queues_name_check check (length("name") >= 1 and length("name") <= 200),
  "subject_type" text not null constraint bsb_assignment_queues_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "strategy" text not null default 'round_robin' constraint bsb_assignment_queues_strategy_check check ("strategy" in ('round_robin', 'weighted', 'load', 'field')),
  "conditions" jsonb constraint bsb_assignment_queues_conditions_check check ("conditions" is null or jsonb_typeof("conditions") = 'object'),
  "field" text constraint bsb_assignment_queues_field_check check ("field" is null or "field" ~ '^[a-z_][a-z0-9_]{0,62}$'),
  "daily_cap" integer constraint bsb_assignment_queues_daily_cap_check check ("daily_cap" is null or "daily_cap" > 0),
  "weekly_cap" integer constraint bsb_assignment_queues_weekly_cap_check check ("weekly_cap" is null or "weekly_cap" > 0),
  "hours" jsonb constraint bsb_assignment_queues_hours_check check ("hours" is null or jsonb_typeof("hours") = 'object'),
  "rank" integer not null default 0,
  "enabled" boolean not null default true,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "name")
);
create index assignment_queues_order_idx on "better_supabase"."assignment_queues" ("tenant_id", "subject_type", "rank") where "enabled";
alter table "better_supabase"."assignment_queues" enable row level security;
revoke all on "better_supabase"."assignment_queues" from public, anon, authenticated;
grant select on "better_supabase"."assignment_queues" to authenticated;
grant all on "better_supabase"."assignment_queues" to service_role;
create table "better_supabase"."assignment_queue_members" (
  "queue_id" uuid not null references "better_supabase"."assignment_queues" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "weight" integer not null default 1 constraint bsb_assignment_queue_members_weight_check check ("weight" >= 1 and "weight" <= 100),
  "active" boolean not null default true,
  "credit" bigint not null default 0,
  "assigned_count" integer not null default 0,
  "last_assigned_at" timestamptz,
  primary key ("queue_id", "user_id")
);
create index assignment_queue_members_user_idx on "better_supabase"."assignment_queue_members" ("user_id");
alter table "better_supabase"."assignment_queue_members" add column "capacity" integer constraint bsb_assignment_queue_members_capacity_check check ("capacity" is null or "capacity" >= 0);
alter table "better_supabase"."assignment_queue_members" enable row level security;
revoke all on "better_supabase"."assignment_queue_members" from public, anon, authenticated;
grant select on "better_supabase"."assignment_queue_members" to authenticated;
grant all on "better_supabase"."assignment_queue_members" to service_role;
create table "better_supabase"."assignments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "queue_id" uuid references "better_supabase"."assignment_queues" ("id") on delete set null,
  "subject_type" text not null,
  "subject_id" text not null,
  "user_id" uuid references auth.users (id) on delete set null,
  "assigned_at" timestamptz not null default now()
);
create index assignments_subject_idx on "better_supabase"."assignments" ("tenant_id", "subject_type", "subject_id", "assigned_at" desc);
create index assignments_queue_idx on "better_supabase"."assignments" ("queue_id") where "queue_id" is not null;
create index assignments_user_idx on "better_supabase"."assignments" ("user_id") where "user_id" is not null;
alter table "better_supabase"."assignments" enable row level security;
revoke all on "better_supabase"."assignments" from public, anon, authenticated;
grant select on "better_supabase"."assignments" to authenticated;
grant all on "better_supabase"."assignments" to service_role;
create policy bsb_assignment_queues_read on "better_supabase"."assignment_queues"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));
create policy bsb_assignment_queue_members_read on "better_supabase"."assignment_queue_members"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));
create policy bsb_assignments_read on "better_supabase"."assignments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));

-- The open items a user holds in a record type, or null when the type has no
-- open items to count (the tasks block's tasks, or a type under
-- blocks.assignment.on). Only definer code calls it.
create or replace function "better_supabase"."assignment_open_load"(tenant uuid, subject_type text, member uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select null::bigint
$$;
revoke execute on function "better_supabase"."assignment_open_load"(uuid, text, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."assignment_open_load"(uuid, text, uuid) to service_role;

-- Whether a queue may give a user a record now: not on approved leave today,
-- inside the queue's working hours, and under its daily and weekly caps.
-- Only definer code calls it.
create or replace function "better_supabase"."assignment_available"(tenant uuid, queue uuid, member uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_queue "better_supabase"."assignment_queues";
  v_hours jsonb;
  v_zone text := 'UTC';
  v_local timestamp;
  v_today date;
begin
  select * into v_queue from "better_supabase"."assignment_queues" x where x."id" = assignment_available.queue;
  v_hours := v_queue."hours";
  if v_hours is not null then
    v_zone := coalesce(v_hours ->> 'timeZone', 'UTC');
  end if;
  v_local := now() at time zone v_zone;
  v_today := v_local::date;
  if false then
    return false;
  end if;
  if exists (
    select 1 from "better_supabase"."assignment_queue_members" z
    where z."queue_id" = assignment_available.queue and z."user_id" = assignment_available.member
      and z."capacity" is not null
      and (z."capacity" = 0 or coalesce("better_supabase"."assignment_open_load"(assignment_available.tenant, v_queue."subject_type", assignment_available.member), 0) >= z."capacity")
  ) then
    return false;
  end if;
  if v_hours is not null and not (
    extract(isodow from v_local)::integer in (select d::integer from jsonb_array_elements_text(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) d)
    and v_local::time >= (v_hours ->> 'start')::time and v_local::time < (v_hours ->> 'end')::time
  ) then
    return false;
  end if;
  if v_queue."daily_cap" is not null and (select count(*) from "better_supabase"."assignments" y where y."queue_id" = v_queue."id" and y."user_id" = assignment_available.member and y."assigned_at" >= (date_trunc('day', v_local) at time zone v_zone)) >= v_queue."daily_cap" then
    return false;
  end if;
  if v_queue."weekly_cap" is not null and (select count(*) from "better_supabase"."assignments" y where y."queue_id" = v_queue."id" and y."user_id" = assignment_available.member and y."assigned_at" >= (date_trunc('week', v_local) at time zone v_zone)) >= v_queue."weekly_cap" then
    return false;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."assignment_available"(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."assignment_available"(uuid, uuid, uuid) to service_role;

-- Creates or changes a queue: queue is { id?, name, subjectType, strategy?,
-- conditions?, field?, dailyCap?, weeklyCap?, hours?, rank?, enabled? }.
-- conditions, the queue's territory, is a FilterQuery over the subject type's
-- rule fields; null matches every record. strategy is round_robin, weighted,
-- load (the member with the fewest open items) or field (the user in the
-- record's field named by field). hours is { timeZone, start, end, days }:
-- outside them no one is picked. dailyCap and weeklyCap limit the records a
-- member takes per local day and ISO week.
create or replace function "better_supabase"."upsert_assignment_queue"(tenant uuid, queue jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_old "better_supabase"."assignment_queues";
  v_row "better_supabase"."assignment_queues";
  v_type text;
  v_conditions jsonb;
  v_fields jsonb;
  v_strategy text;
  v_field text;
  v_hours jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_assignment_queue.tenant, 'assignment.manage'), false) then
    raise exception 'You need assignment.manage to change assignment queues' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  if jsonb_typeof(queue) is distinct from 'object' then
    raise exception 'queue must be an object' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_id := nullif(queue ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."assignment_queues" x
    where x."id" = v_id and x."tenant_id" = upsert_assignment_queue.tenant for update;
    if v_old."id" is null then
      raise exception 'No assignment queue in this organization has this id' using errcode = 'P0002', hint = 'ASSIGNMENT_NOT_FOUND';
    end if;
  end if;
  v_type := coalesce(queue ->> 'subjectType', v_old."subject_type");
  if v_type is null or v_type !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'A queue needs a subject type' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_conditions := case when queue ? 'conditions' then nullif(queue -> 'conditions', 'null'::jsonb) else v_old."conditions" end;
  if v_conditions is not null then
    v_fields := "better_supabase"."rule_field_map"(v_type);
    if v_fields = '{}'::jsonb then
      raise exception 'No rule fields for this subject type; sync them first' using errcode = '22023', hint = 'ASSIGNMENT_FIELDS_MISSING';
    end if;
    perform "better_supabase"."rule_check"(v_conditions, v_fields, 1);
  end if;
  v_strategy := coalesce(queue ->> 'strategy', v_old."strategy"::text, 'round_robin');
  v_field := case when queue ? 'field' then nullif(queue ->> 'field', '') else v_old."field" end;
  if v_strategy = 'field' and v_field is null then
    raise exception 'A field queue needs the field that holds the assignee' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_hours := case when queue ? 'hours' then nullif(queue -> 'hours', 'null'::jsonb) else v_old."hours" end;
  if v_hours is not null and (
    jsonb_typeof(v_hours) <> 'object'
    or coalesce(v_hours ->> 'start', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    or coalesce(v_hours ->> 'end', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    or (v_hours ->> 'end') <= (v_hours ->> 'start')
    or not exists (select 1 from pg_catalog.pg_timezone_names z where z.name = coalesce(v_hours ->> 'timeZone', 'UTC'))
    or jsonb_typeof(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) <> 'array'
    or exists (
      select 1 from jsonb_array_elements(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) d
      where jsonb_typeof(d) <> 'number' or d::text !~ '^[1-7]$'
    )
  ) then
    raise exception 'hours are { timeZone, start: HH:MM, end: HH:MM, days: ISO weekdays 1 to 7 }' using errcode = '22023', hint = 'ASSIGNMENT_HOURS_INVALID';
  end if;
  if v_strategy = 'load' and "better_supabase"."assignment_open_load"(upsert_assignment_queue.tenant, v_type, '00000000-0000-0000-0000-000000000000'::uuid) is null then
    raise exception 'this record type has no open items to count; list it under blocks.assignment.on' using errcode = '22023', hint = 'ASSIGNMENT_LOAD_UNSUPPORTED';
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."assignment_queues" ("tenant_id", "name", "subject_type", "strategy", "conditions", "field", "daily_cap", "weekly_cap", "hours", "rank", "enabled")
    values (upsert_assignment_queue.tenant, trim(queue ->> 'name'), v_type, v_strategy,
      v_conditions, v_field, (queue ->> 'dailyCap')::integer, (queue ->> 'weeklyCap')::integer, v_hours, coalesce((queue ->> 'rank')::integer, 0), coalesce((queue ->> 'enabled')::boolean, true))
    returning * into v_row;
  else
    update "better_supabase"."assignment_queues" x set
      "name" = coalesce(trim(queue ->> 'name'), x."name"),
      "subject_type" = v_type,
      "strategy" = v_strategy,
      "conditions" = v_conditions,
      "field" = v_field,
      "daily_cap" = case when queue ? 'dailyCap' then (queue ->> 'dailyCap')::integer else x."daily_cap" end,
      "weekly_cap" = case when queue ? 'weeklyCap' then (queue ->> 'weeklyCap')::integer else x."weekly_cap" end,
      "hours" = v_hours,
      "rank" = coalesce((queue ->> 'rank')::integer, x."rank"),
      "enabled" = coalesce((queue ->> 'enabled')::boolean, x."enabled"),
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'subjectType', v_row."subject_type", 'strategy', v_row."strategy"::text, 'conditions', v_row."conditions", 'field', v_row."field", 'dailyCap', v_row."daily_cap", 'weeklyCap', v_row."weekly_cap", 'hours', v_row."hours", 'rank', v_row."rank", 'enabled', v_row."enabled", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', z."capacity") order by z."user_id")
      from "better_supabase"."assignment_queue_members" z where z."queue_id" = v_row."id"
    ), '[]'::jsonb));
exception
  when unique_violation then
    raise exception 'Another assignment queue in this organization has this name' using errcode = '23505', hint = 'ASSIGNMENT_NAME_TAKEN';
  when check_violation or not_null_violation then
    raise exception 'A queue needs a name of at most 200 characters, a strategy of round_robin, weighted, load or field, and positive caps' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_assignment_queue"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_assignment_queue"(uuid, jsonb) to authenticated, service_role;

-- Replaces a queue's members: members is [{ userId, weight?, active?,
-- capacity? }], each a member of the queue's organization. capacity is the
-- most open items the member holds; 0 only watches. Members who stay keep their place in
-- the rotation.
create or replace function "better_supabase"."set_assignment_members"(queue uuid, members jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_queue "better_supabase"."assignment_queues";
  v_item jsonb;
  v_users uuid[] := '{}';
  v_user uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_queue from "better_supabase"."assignment_queues" x where x."id" = set_assignment_members.queue for update;
  if v_queue."id" is null or not coalesce(better_supabase.can('tenant', v_queue."tenant_id", 'assignment.manage'), false) then
    raise exception 'No assignment queue you can manage has this id' using errcode = 'P0002', hint = 'ASSIGNMENT_NOT_FOUND';
  end if;
  if jsonb_typeof(members) is distinct from 'array' or jsonb_array_length(members) > 200 then
    raise exception 'members must be an array of at most 200 entries' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  for v_item in select x.value from jsonb_array_elements(members) x loop
    v_user := nullif(v_item ->> 'userId', '')::uuid;
    if v_user is null or not exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = v_queue."tenant_id" and mm."user_id" = v_user and mm."disabled_at" is null) then
      raise exception 'Every member must be a member of the queue''s organization' using errcode = '22023', hint = 'ASSIGNMENT_MEMBER_INVALID';
    end if;
    v_users := v_users || v_user;
    insert into "better_supabase"."assignment_queue_members" ("queue_id", "tenant_id", "user_id", "weight", "active", "capacity")
    values (v_queue."id", v_queue."tenant_id", v_user, coalesce((v_item ->> 'weight')::integer, 1), coalesce((v_item ->> 'active')::boolean, true), (v_item ->> 'capacity')::integer)
    on conflict ("queue_id", "user_id") do update set
      "weight" = excluded."weight",
      "active" = excluded."active",
      "capacity" = excluded."capacity";
  end loop;
  delete from "better_supabase"."assignment_queue_members" z where z."queue_id" = v_queue."id" and not (z."user_id" = any (v_users));
  return jsonb_build_object('id', v_queue."id", 'organizationId', v_queue."tenant_id", 'name', v_queue."name", 'subjectType', v_queue."subject_type", 'strategy', v_queue."strategy"::text, 'conditions', v_queue."conditions", 'field', v_queue."field", 'dailyCap', v_queue."daily_cap", 'weeklyCap', v_queue."weekly_cap", 'hours', v_queue."hours", 'rank', v_queue."rank", 'enabled', v_queue."enabled", 'createdAt', v_queue."created_at", 'updatedAt', v_queue."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', z."capacity") order by z."user_id")
      from "better_supabase"."assignment_queue_members" z where z."queue_id" = v_queue."id"
    ), '[]'::jsonb));
exception when check_violation then
  raise exception 'A member''s weight is between 1 and 100 and a capacity at least 0' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
end;
$$;
revoke execute on function "better_supabase"."set_assignment_members"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_assignment_members"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."delete_assignment_queue"(queue uuid)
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
  select x."tenant_id" into v_tenant from "better_supabase"."assignment_queues" x where x."id" = delete_assignment_queue.queue;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'assignment.read'), false)) then
    return false;
  end if;
  if not coalesce(better_supabase.can('tenant', v_tenant, 'assignment.manage'), false) then
    raise exception 'You need assignment.manage to remove an assignment queue' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  delete from "better_supabase"."assignment_queues" x where x."id" = delete_assignment_queue.queue;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_assignment_queue"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_assignment_queue"(uuid) to authenticated, service_role;

-- The organization's queues, optionally of one subject type, in the order
-- assign tries them, with their members.
create or replace function "better_supabase"."list_assignment_queues"(tenant uuid, subject_type text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_assignment_queues.tenant, 'assignment.read'), false) then
    raise exception 'You need assignment.read to list assignment queues' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'subjectType', x."subject_type", 'strategy', x."strategy"::text, 'conditions', x."conditions", 'field', x."field", 'dailyCap', x."daily_cap", 'weeklyCap', x."weekly_cap", 'hours', x."hours", 'rank', x."rank", 'enabled', x."enabled", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', z."capacity") order by z."user_id")
      from "better_supabase"."assignment_queue_members" z where z."queue_id" = x."id"
    ), '[]'::jsonb)) order by x."subject_type", x."rank", x."name")
    from "better_supabase"."assignment_queues" x
    where x."tenant_id" = list_assignment_queues.tenant
      and (list_assignment_queues.subject_type is null or x."subject_type" = list_assignment_queues.subject_type)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_assignment_queues"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_assignment_queues"(uuid, text) to authenticated, service_role;

-- Picks an owner for a record: the first enabled queue of the subject type,
-- by rank, whose conditions match subject (the record's fields, keyed as the
-- rule fields' columns) and that has an available member: one not on approved
-- leave today, inside the queue's hours and under its caps. round_robin picks
-- the member assigned longest ago; weighted spreads records by weight
-- (smooth weighted round robin); load picks the member with the fewest open
-- items; field picks the user the record's field names. A queue without an
-- available member passes the record to the next queue. Returns
-- { queueId, userId, strategy }, or null when no queue picks. The app writes
-- the owner; this logs the pick.
create or replace function "better_supabase"."assign_subject"(tenant uuid, subject_type text, subject_id text, subject jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_queue "better_supabase"."assignment_queues";
  v_fields jsonb;
  v_user uuid;
  v_total bigint;
  v_log uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', assign_subject.tenant, 'assignment.assign'), false)) then
    raise exception 'You need assignment.assign to assign records' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  if subject_id is null or length(subject_id) > 200 then
    raise exception 'subject_id must be at most 200 characters' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_fields := "better_supabase"."rule_field_map"(assign_subject.subject_type);
  for v_queue in
    select * from "better_supabase"."assignment_queues" x
    where x."tenant_id" = assign_subject.tenant and x."subject_type" = assign_subject.subject_type and x."enabled"
    order by x."rank", x."name"
  loop
    if v_queue."conditions" is not null
      and not "better_supabase"."rule_matches"(v_queue."conditions", coalesce(assign_subject.subject, '{}'::jsonb), v_fields, 'UTC', now()) then
      continue;
    end if;
    perform 1 from "better_supabase"."assignment_queues" x where x."id" = v_queue."id" for update;
    v_user := null;
    if v_queue."strategy"::text = 'field' then
      v_user := case when coalesce(assign_subject.subject ->> v_queue."field", '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        then (assign_subject.subject ->> v_queue."field")::uuid end;
      if v_user is null or not (exists (select 1 from "better_supabase"."memberships" mf where mf."organization_id" = v_queue."tenant_id" and mf."user_id" = v_user and mf."disabled_at" is null)) or not "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", v_user) then
        continue;
      end if;
    elsif v_queue."strategy"::text = 'load' then
      select z."user_id" into v_user from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" ml where ml."organization_id" = v_queue."tenant_id" and ml."user_id" = z."user_id" and ml."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id")
      order by case when z."capacity" > 0 then "better_supabase"."assignment_open_load"(v_queue."tenant_id", v_queue."subject_type", z."user_id")::numeric / z."capacity" end nulls last, "better_supabase"."assignment_open_load"(v_queue."tenant_id", v_queue."subject_type", z."user_id"), z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      if v_user is null then
        continue;
      end if;
    elsif v_queue."strategy"::text = 'weighted' then
      select coalesce(sum(z."weight"), 0) into v_total from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."organization_id" = v_queue."tenant_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id");
      if v_total = 0 then
        continue;
      end if;
      update "better_supabase"."assignment_queue_members" z set "credit" = z."credit" + z."weight"
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."organization_id" = v_queue."tenant_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id");
      select z."user_id" into v_user from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."organization_id" = v_queue."tenant_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id")
      order by z."credit" desc, z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      update "better_supabase"."assignment_queue_members" z set "credit" = z."credit" - v_total
      where z."queue_id" = v_queue."id" and z."user_id" = v_user;
    else
      select z."user_id" into v_user from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mr where mr."organization_id" = v_queue."tenant_id" and mr."user_id" = z."user_id" and mr."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id")
      order by z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      if v_user is null then
        continue;
      end if;
    end if;
    update "better_supabase"."assignment_queue_members" z set "last_assigned_at" = clock_timestamp(), "assigned_count" = z."assigned_count" + 1
    where z."queue_id" = v_queue."id" and z."user_id" = v_user;
    insert into "better_supabase"."assignments" ("tenant_id", "queue_id", "subject_type", "subject_id", "user_id")
    values (v_queue."tenant_id", v_queue."id", v_queue."subject_type", assign_subject.subject_id, v_user)
    returning "id" into v_log;
    null;
    return jsonb_build_object('queueId', v_queue."id", 'userId', v_user, 'strategy', v_queue."strategy"::text);
  end loop;
  return null;
end;
$$;
revoke execute on function "better_supabase"."assign_subject"(uuid, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."assign_subject"(uuid, text, text, jsonb) to authenticated, service_role;

-- The picks for a record, newest first: { queueId, userId, assignedAt }.
create or replace function "better_supabase"."assignment_history"(tenant uuid, subject_type text, subject_id text, max_count integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', assignment_history.tenant, 'assignment.read'), false) then
    raise exception 'You need assignment.read to read assignments' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('queueId', y."queue_id", 'userId', y."user_id", 'assignedAt', y."assigned_at") order by y."assigned_at" desc, y."id")
    from (
      select x.* from "better_supabase"."assignments" x
      where x."tenant_id" = assignment_history.tenant and x."subject_type" = assignment_history.subject_type
        and x."subject_id" = assignment_history.subject_id
      order by x."assigned_at" desc, x."id"
      limit least(greatest(coalesce(assignment_history.max_count, 20), 1), 200)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."assignment_history"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."assignment_history"(uuid, text, text, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."assignment_queues" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."assignment_queues" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."assignment_queues" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."assignment_queues" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."assignment_queue_members" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."assignment_queue_members" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."assignment_queue_members" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."assignment_queue_members" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."assignments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."assignments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."assignments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."assignments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "assignment_queue_members_tenant_idx" on "better_supabase"."assignment_queue_members" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."assignment_queues"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What assignment declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_assignment"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"assignment","level":4,"operations":{"read":"assignment.read","manage":"assignment.manage","assign":"assignment.assign"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_assignment"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_assignment"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_134_assignment.sql
-- better-supabase module: assignment
-- @bsb-block-data assignment
-- @bsb-hash sha256:336c65d0cac5c9c18ec22385c79dea4ed6a56ebaee602d9ffd157ca812e472aa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('assignment', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_134_assignment.sql
-- better-supabase module: assignment
-- @bsb-block assignment@1 managed
-- @bsb-hash sha256:da6753b1d30f935f34de0aa8e1761e0a6a77c534fdf106a4ad222b9437b31f99
-- Queues of members that pick an owner for new leads, deals or tickets: round robin, weighted, fewest open items or a record field, within a territory written as rule conditions, skipping members on leave, outside hours or at a daily or weekly cap, with a log of every pick.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Assignment: queues of members that pick an owner for new records, by
-- round robin, weight, open workload or a record field, within a territory of
-- rule conditions, skipping members on leave, outside hours or at a cap.
create table "better_supabase"."assignment_queues" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_assignment_queues_name_check check (length("name") >= 1 and length("name") <= 200),
  "subject_type" text not null constraint bsb_assignment_queues_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "strategy" text not null default 'round_robin' constraint bsb_assignment_queues_strategy_check check ("strategy" in ('round_robin', 'weighted', 'load', 'field')),
  "conditions" jsonb constraint bsb_assignment_queues_conditions_check check ("conditions" is null or jsonb_typeof("conditions") = 'object'),
  "field" text constraint bsb_assignment_queues_field_check check ("field" is null or "field" ~ '^[a-z_][a-z0-9_]{0,62}$'),
  "daily_cap" integer constraint bsb_assignment_queues_daily_cap_check check ("daily_cap" is null or "daily_cap" > 0),
  "weekly_cap" integer constraint bsb_assignment_queues_weekly_cap_check check ("weekly_cap" is null or "weekly_cap" > 0),
  "hours" jsonb constraint bsb_assignment_queues_hours_check check ("hours" is null or jsonb_typeof("hours") = 'object'),
  "rank" integer not null default 0,
  "enabled" boolean not null default true,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "name")
);
create index assignment_queues_order_idx on "better_supabase"."assignment_queues" ("tenant_id", "subject_type", "rank") where "enabled";
alter table "better_supabase"."assignment_queues" enable row level security;
revoke all on "better_supabase"."assignment_queues" from public, anon, authenticated;
grant select on "better_supabase"."assignment_queues" to authenticated;
grant all on "better_supabase"."assignment_queues" to service_role;
create table "better_supabase"."assignment_queue_members" (
  "queue_id" uuid not null references "better_supabase"."assignment_queues" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "weight" integer not null default 1 constraint bsb_assignment_queue_members_weight_check check ("weight" >= 1 and "weight" <= 100),
  "active" boolean not null default true,
  "credit" bigint not null default 0,
  "assigned_count" integer not null default 0,
  "last_assigned_at" timestamptz,
  primary key ("queue_id", "user_id")
);
create index assignment_queue_members_user_idx on "better_supabase"."assignment_queue_members" ("user_id");
alter table "better_supabase"."assignment_queue_members" add column "capacity" integer constraint bsb_assignment_queue_members_capacity_check check ("capacity" is null or "capacity" >= 0);
alter table "better_supabase"."assignment_queue_members" enable row level security;
revoke all on "better_supabase"."assignment_queue_members" from public, anon, authenticated;
grant select on "better_supabase"."assignment_queue_members" to authenticated;
grant all on "better_supabase"."assignment_queue_members" to service_role;
create table "better_supabase"."assignments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "queue_id" uuid references "better_supabase"."assignment_queues" ("id") on delete set null,
  "subject_type" text not null,
  "subject_id" text not null,
  "user_id" uuid references auth.users (id) on delete set null,
  "assigned_at" timestamptz not null default now()
);
create index assignments_subject_idx on "better_supabase"."assignments" ("tenant_id", "subject_type", "subject_id", "assigned_at" desc);
create index assignments_queue_idx on "better_supabase"."assignments" ("queue_id") where "queue_id" is not null;
create index assignments_user_idx on "better_supabase"."assignments" ("user_id") where "user_id" is not null;
alter table "better_supabase"."assignments" enable row level security;
revoke all on "better_supabase"."assignments" from public, anon, authenticated;
grant select on "better_supabase"."assignments" to authenticated;
grant all on "better_supabase"."assignments" to service_role;
create policy bsb_assignment_queues_read on "better_supabase"."assignment_queues"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));
create policy bsb_assignment_queue_members_read on "better_supabase"."assignment_queue_members"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));
create policy bsb_assignments_read on "better_supabase"."assignments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));

-- The open items a user holds in a record type, or null when the type has no
-- open items to count (the tasks block's tasks, or a type under
-- blocks.assignment.on). Only definer code calls it.
create or replace function "better_supabase"."assignment_open_load"(tenant uuid, subject_type text, member uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select case assignment_open_load.subject_type
    when 'task' then (select count(*) from "better_supabase"."task_assignees" a join "better_supabase"."tasks" i on i."id" = a."task_id" where a."tenant_id" = assignment_open_load.tenant and a."user_id" = assignment_open_load.member and i."state"::text not in ('completed', 'canceled') and i."archived_at" is null)
    else null::bigint
  end
$$;
revoke execute on function "better_supabase"."assignment_open_load"(uuid, text, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."assignment_open_load"(uuid, text, uuid) to service_role;

-- Whether a queue may give a user a record now: not on approved leave today,
-- inside the queue's working hours, and under its daily and weekly caps.
-- Only definer code calls it.
create or replace function "better_supabase"."assignment_available"(tenant uuid, queue uuid, member uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_queue "better_supabase"."assignment_queues";
  v_hours jsonb;
  v_zone text := 'UTC';
  v_local timestamp;
  v_today date;
begin
  select * into v_queue from "better_supabase"."assignment_queues" x where x."id" = assignment_available.queue;
  v_hours := v_queue."hours";
  if v_hours is not null then
    v_zone := coalesce(v_hours ->> 'timeZone', 'UTC');
  end if;
  v_local := now() at time zone v_zone;
  v_today := v_local::date;
  if exists (
      select 1 from "better_supabase"."leave_requests" r
      where r."tenant_id" = assignment_available.tenant
        and r."user_id" = assignment_available.member
        and r."approved_at" is not null and r."cancelled_at" is null
        and r."starts_on" <= v_today and r."ends_on" >= v_today
    ) then
    return false;
  end if;
  if exists (
    select 1 from "better_supabase"."assignment_queue_members" z
    where z."queue_id" = assignment_available.queue and z."user_id" = assignment_available.member
      and z."capacity" is not null
      and (z."capacity" = 0 or coalesce("better_supabase"."assignment_open_load"(assignment_available.tenant, v_queue."subject_type", assignment_available.member), 0) >= z."capacity")
  ) then
    return false;
  end if;
  if v_hours is not null and not (
    extract(isodow from v_local)::integer in (select d::integer from jsonb_array_elements_text(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) d)
    and v_local::time >= (v_hours ->> 'start')::time and v_local::time < (v_hours ->> 'end')::time
  ) then
    return false;
  end if;
  if v_queue."daily_cap" is not null and (select count(*) from "better_supabase"."assignments" y where y."queue_id" = v_queue."id" and y."user_id" = assignment_available.member and y."assigned_at" >= (date_trunc('day', v_local) at time zone v_zone)) >= v_queue."daily_cap" then
    return false;
  end if;
  if v_queue."weekly_cap" is not null and (select count(*) from "better_supabase"."assignments" y where y."queue_id" = v_queue."id" and y."user_id" = assignment_available.member and y."assigned_at" >= (date_trunc('week', v_local) at time zone v_zone)) >= v_queue."weekly_cap" then
    return false;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."assignment_available"(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."assignment_available"(uuid, uuid, uuid) to service_role;

-- Creates or changes a queue: queue is { id?, name, subjectType, strategy?,
-- conditions?, field?, dailyCap?, weeklyCap?, hours?, rank?, enabled? }.
-- conditions, the queue's territory, is a FilterQuery over the subject type's
-- rule fields; null matches every record. strategy is round_robin, weighted,
-- load (the member with the fewest open items) or field (the user in the
-- record's field named by field). hours is { timeZone, start, end, days }:
-- outside them no one is picked. dailyCap and weeklyCap limit the records a
-- member takes per local day and ISO week.
create or replace function "better_supabase"."upsert_assignment_queue"(tenant uuid, queue jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_old "better_supabase"."assignment_queues";
  v_row "better_supabase"."assignment_queues";
  v_type text;
  v_conditions jsonb;
  v_fields jsonb;
  v_strategy text;
  v_field text;
  v_hours jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_assignment_queue.tenant, 'assignment.manage'), false) then
    raise exception 'You need assignment.manage to change assignment queues' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  if jsonb_typeof(queue) is distinct from 'object' then
    raise exception 'queue must be an object' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_id := nullif(queue ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."assignment_queues" x
    where x."id" = v_id and x."tenant_id" = upsert_assignment_queue.tenant for update;
    if v_old."id" is null then
      raise exception 'No assignment queue in this organization has this id' using errcode = 'P0002', hint = 'ASSIGNMENT_NOT_FOUND';
    end if;
  end if;
  v_type := coalesce(queue ->> 'subjectType', v_old."subject_type");
  if v_type is null or v_type !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'A queue needs a subject type' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_conditions := case when queue ? 'conditions' then nullif(queue -> 'conditions', 'null'::jsonb) else v_old."conditions" end;
  if v_conditions is not null then
    v_fields := "better_supabase"."rule_field_map"(v_type);
    if v_fields = '{}'::jsonb then
      raise exception 'No rule fields for this subject type; sync them first' using errcode = '22023', hint = 'ASSIGNMENT_FIELDS_MISSING';
    end if;
    perform "better_supabase"."rule_check"(v_conditions, v_fields, 1);
  end if;
  v_strategy := coalesce(queue ->> 'strategy', v_old."strategy"::text, 'round_robin');
  v_field := case when queue ? 'field' then nullif(queue ->> 'field', '') else v_old."field" end;
  if v_strategy = 'field' and v_field is null then
    raise exception 'A field queue needs the field that holds the assignee' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_hours := case when queue ? 'hours' then nullif(queue -> 'hours', 'null'::jsonb) else v_old."hours" end;
  if v_hours is not null and (
    jsonb_typeof(v_hours) <> 'object'
    or coalesce(v_hours ->> 'start', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    or coalesce(v_hours ->> 'end', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    or (v_hours ->> 'end') <= (v_hours ->> 'start')
    or not exists (select 1 from pg_catalog.pg_timezone_names z where z.name = coalesce(v_hours ->> 'timeZone', 'UTC'))
    or jsonb_typeof(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) <> 'array'
    or exists (
      select 1 from jsonb_array_elements(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) d
      where jsonb_typeof(d) <> 'number' or d::text !~ '^[1-7]$'
    )
  ) then
    raise exception 'hours are { timeZone, start: HH:MM, end: HH:MM, days: ISO weekdays 1 to 7 }' using errcode = '22023', hint = 'ASSIGNMENT_HOURS_INVALID';
  end if;
  if v_strategy = 'load' and "better_supabase"."assignment_open_load"(upsert_assignment_queue.tenant, v_type, '00000000-0000-0000-0000-000000000000'::uuid) is null then
    raise exception 'this record type has no open items to count; list it under blocks.assignment.on' using errcode = '22023', hint = 'ASSIGNMENT_LOAD_UNSUPPORTED';
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."assignment_queues" ("tenant_id", "name", "subject_type", "strategy", "conditions", "field", "daily_cap", "weekly_cap", "hours", "rank", "enabled")
    values (upsert_assignment_queue.tenant, trim(queue ->> 'name'), v_type, v_strategy,
      v_conditions, v_field, (queue ->> 'dailyCap')::integer, (queue ->> 'weeklyCap')::integer, v_hours, coalesce((queue ->> 'rank')::integer, 0), coalesce((queue ->> 'enabled')::boolean, true))
    returning * into v_row;
  else
    update "better_supabase"."assignment_queues" x set
      "name" = coalesce(trim(queue ->> 'name'), x."name"),
      "subject_type" = v_type,
      "strategy" = v_strategy,
      "conditions" = v_conditions,
      "field" = v_field,
      "daily_cap" = case when queue ? 'dailyCap' then (queue ->> 'dailyCap')::integer else x."daily_cap" end,
      "weekly_cap" = case when queue ? 'weeklyCap' then (queue ->> 'weeklyCap')::integer else x."weekly_cap" end,
      "hours" = v_hours,
      "rank" = coalesce((queue ->> 'rank')::integer, x."rank"),
      "enabled" = coalesce((queue ->> 'enabled')::boolean, x."enabled"),
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'subjectType', v_row."subject_type", 'strategy', v_row."strategy"::text, 'conditions', v_row."conditions", 'field', v_row."field", 'dailyCap', v_row."daily_cap", 'weeklyCap', v_row."weekly_cap", 'hours', v_row."hours", 'rank', v_row."rank", 'enabled', v_row."enabled", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', z."capacity") order by z."user_id")
      from "better_supabase"."assignment_queue_members" z where z."queue_id" = v_row."id"
    ), '[]'::jsonb));
exception
  when unique_violation then
    raise exception 'Another assignment queue in this organization has this name' using errcode = '23505', hint = 'ASSIGNMENT_NAME_TAKEN';
  when check_violation or not_null_violation then
    raise exception 'A queue needs a name of at most 200 characters, a strategy of round_robin, weighted, load or field, and positive caps' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_assignment_queue"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_assignment_queue"(uuid, jsonb) to authenticated, service_role;

-- Replaces a queue's members: members is [{ userId, weight?, active?,
-- capacity? }], each a member of the queue's organization. capacity is the
-- most open items the member holds; 0 only watches. Members who stay keep their place in
-- the rotation.
create or replace function "better_supabase"."set_assignment_members"(queue uuid, members jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_queue "better_supabase"."assignment_queues";
  v_item jsonb;
  v_users uuid[] := '{}';
  v_user uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_queue from "better_supabase"."assignment_queues" x where x."id" = set_assignment_members.queue for update;
  if v_queue."id" is null or not coalesce(better_supabase.can('tenant', v_queue."tenant_id", 'assignment.manage'), false) then
    raise exception 'No assignment queue you can manage has this id' using errcode = 'P0002', hint = 'ASSIGNMENT_NOT_FOUND';
  end if;
  if jsonb_typeof(members) is distinct from 'array' or jsonb_array_length(members) > 200 then
    raise exception 'members must be an array of at most 200 entries' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  for v_item in select x.value from jsonb_array_elements(members) x loop
    v_user := nullif(v_item ->> 'userId', '')::uuid;
    if v_user is null or not exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = v_queue."tenant_id" and mm."user_id" = v_user and mm."disabled_at" is null) then
      raise exception 'Every member must be a member of the queue''s organization' using errcode = '22023', hint = 'ASSIGNMENT_MEMBER_INVALID';
    end if;
    v_users := v_users || v_user;
    insert into "better_supabase"."assignment_queue_members" ("queue_id", "tenant_id", "user_id", "weight", "active", "capacity")
    values (v_queue."id", v_queue."tenant_id", v_user, coalesce((v_item ->> 'weight')::integer, 1), coalesce((v_item ->> 'active')::boolean, true), (v_item ->> 'capacity')::integer)
    on conflict ("queue_id", "user_id") do update set
      "weight" = excluded."weight",
      "active" = excluded."active",
      "capacity" = excluded."capacity";
  end loop;
  delete from "better_supabase"."assignment_queue_members" z where z."queue_id" = v_queue."id" and not (z."user_id" = any (v_users));
  return jsonb_build_object('id', v_queue."id", 'organizationId', v_queue."tenant_id", 'name', v_queue."name", 'subjectType', v_queue."subject_type", 'strategy', v_queue."strategy"::text, 'conditions', v_queue."conditions", 'field', v_queue."field", 'dailyCap', v_queue."daily_cap", 'weeklyCap', v_queue."weekly_cap", 'hours', v_queue."hours", 'rank', v_queue."rank", 'enabled', v_queue."enabled", 'createdAt', v_queue."created_at", 'updatedAt', v_queue."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', z."capacity") order by z."user_id")
      from "better_supabase"."assignment_queue_members" z where z."queue_id" = v_queue."id"
    ), '[]'::jsonb));
exception when check_violation then
  raise exception 'A member''s weight is between 1 and 100 and a capacity at least 0' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
end;
$$;
revoke execute on function "better_supabase"."set_assignment_members"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_assignment_members"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."delete_assignment_queue"(queue uuid)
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
  select x."tenant_id" into v_tenant from "better_supabase"."assignment_queues" x where x."id" = delete_assignment_queue.queue;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'assignment.read'), false)) then
    return false;
  end if;
  if not coalesce(better_supabase.can('tenant', v_tenant, 'assignment.manage'), false) then
    raise exception 'You need assignment.manage to remove an assignment queue' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  delete from "better_supabase"."assignment_queues" x where x."id" = delete_assignment_queue.queue;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_assignment_queue"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_assignment_queue"(uuid) to authenticated, service_role;

-- The organization's queues, optionally of one subject type, in the order
-- assign tries them, with their members.
create or replace function "better_supabase"."list_assignment_queues"(tenant uuid, subject_type text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_assignment_queues.tenant, 'assignment.read'), false) then
    raise exception 'You need assignment.read to list assignment queues' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'subjectType', x."subject_type", 'strategy', x."strategy"::text, 'conditions', x."conditions", 'field', x."field", 'dailyCap', x."daily_cap", 'weeklyCap', x."weekly_cap", 'hours', x."hours", 'rank', x."rank", 'enabled', x."enabled", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', z."capacity") order by z."user_id")
      from "better_supabase"."assignment_queue_members" z where z."queue_id" = x."id"
    ), '[]'::jsonb)) order by x."subject_type", x."rank", x."name")
    from "better_supabase"."assignment_queues" x
    where x."tenant_id" = list_assignment_queues.tenant
      and (list_assignment_queues.subject_type is null or x."subject_type" = list_assignment_queues.subject_type)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_assignment_queues"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_assignment_queues"(uuid, text) to authenticated, service_role;

-- Picks an owner for a record: the first enabled queue of the subject type,
-- by rank, whose conditions match subject (the record's fields, keyed as the
-- rule fields' columns) and that has an available member: one not on approved
-- leave today, inside the queue's hours and under its caps. round_robin picks
-- the member assigned longest ago; weighted spreads records by weight
-- (smooth weighted round robin); load picks the member with the fewest open
-- items; field picks the user the record's field names. A queue without an
-- available member passes the record to the next queue. Returns
-- { queueId, userId, strategy }, or null when no queue picks. The app writes
-- the owner; this logs the pick.
create or replace function "better_supabase"."assign_subject"(tenant uuid, subject_type text, subject_id text, subject jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_queue "better_supabase"."assignment_queues";
  v_fields jsonb;
  v_user uuid;
  v_total bigint;
  v_log uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', assign_subject.tenant, 'assignment.assign'), false)) then
    raise exception 'You need assignment.assign to assign records' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  if subject_id is null or length(subject_id) > 200 then
    raise exception 'subject_id must be at most 200 characters' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_fields := "better_supabase"."rule_field_map"(assign_subject.subject_type);
  for v_queue in
    select * from "better_supabase"."assignment_queues" x
    where x."tenant_id" = assign_subject.tenant and x."subject_type" = assign_subject.subject_type and x."enabled"
    order by x."rank", x."name"
  loop
    if v_queue."conditions" is not null
      and not "better_supabase"."rule_matches"(v_queue."conditions", coalesce(assign_subject.subject, '{}'::jsonb), v_fields, 'UTC', now()) then
      continue;
    end if;
    perform 1 from "better_supabase"."assignment_queues" x where x."id" = v_queue."id" for update;
    v_user := null;
    if v_queue."strategy"::text = 'field' then
      v_user := case when coalesce(assign_subject.subject ->> v_queue."field", '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        then (assign_subject.subject ->> v_queue."field")::uuid end;
      if v_user is null or not (exists (select 1 from "better_supabase"."memberships" mf where mf."organization_id" = v_queue."tenant_id" and mf."user_id" = v_user and mf."disabled_at" is null)) or not "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", v_user) then
        continue;
      end if;
    elsif v_queue."strategy"::text = 'load' then
      select z."user_id" into v_user from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" ml where ml."organization_id" = v_queue."tenant_id" and ml."user_id" = z."user_id" and ml."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id")
      order by case when z."capacity" > 0 then "better_supabase"."assignment_open_load"(v_queue."tenant_id", v_queue."subject_type", z."user_id")::numeric / z."capacity" end nulls last, "better_supabase"."assignment_open_load"(v_queue."tenant_id", v_queue."subject_type", z."user_id"), z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      if v_user is null then
        continue;
      end if;
    elsif v_queue."strategy"::text = 'weighted' then
      select coalesce(sum(z."weight"), 0) into v_total from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."organization_id" = v_queue."tenant_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id");
      if v_total = 0 then
        continue;
      end if;
      update "better_supabase"."assignment_queue_members" z set "credit" = z."credit" + z."weight"
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."organization_id" = v_queue."tenant_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id");
      select z."user_id" into v_user from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."organization_id" = v_queue."tenant_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id")
      order by z."credit" desc, z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      update "better_supabase"."assignment_queue_members" z set "credit" = z."credit" - v_total
      where z."queue_id" = v_queue."id" and z."user_id" = v_user;
    else
      select z."user_id" into v_user from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mr where mr."organization_id" = v_queue."tenant_id" and mr."user_id" = z."user_id" and mr."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id")
      order by z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      if v_user is null then
        continue;
      end if;
    end if;
    update "better_supabase"."assignment_queue_members" z set "last_assigned_at" = clock_timestamp(), "assigned_count" = z."assigned_count" + 1
    where z."queue_id" = v_queue."id" and z."user_id" = v_user;
    insert into "better_supabase"."assignments" ("tenant_id", "queue_id", "subject_type", "subject_id", "user_id")
    values (v_queue."tenant_id", v_queue."id", v_queue."subject_type", assign_subject.subject_id, v_user)
    returning "id" into v_log;
    perform "better_supabase".emit_event('subject.assigned', jsonb_build_object('organizationId', v_queue."tenant_id", 'queueId', v_queue."id", 'subjectType', v_queue."subject_type", 'subjectId', assign_subject.subject_id, 'userId', v_user, 'strategy', v_queue."strategy"::text), 'assignment-queues/' || v_queue."id"::text, (v_queue."tenant_id"::text)::text, 'subject.assigned:' || v_log::text, 'better-supabase/assignment');
    return jsonb_build_object('queueId', v_queue."id", 'userId', v_user, 'strategy', v_queue."strategy"::text);
  end loop;
  return null;
end;
$$;
revoke execute on function "better_supabase"."assign_subject"(uuid, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."assign_subject"(uuid, text, text, jsonb) to authenticated, service_role;

-- The picks for a record, newest first: { queueId, userId, assignedAt }.
create or replace function "better_supabase"."assignment_history"(tenant uuid, subject_type text, subject_id text, max_count integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', assignment_history.tenant, 'assignment.read'), false) then
    raise exception 'You need assignment.read to read assignments' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('queueId', y."queue_id", 'userId', y."user_id", 'assignedAt', y."assigned_at") order by y."assigned_at" desc, y."id")
    from (
      select x.* from "better_supabase"."assignments" x
      where x."tenant_id" = assignment_history.tenant and x."subject_type" = assignment_history.subject_type
        and x."subject_id" = assignment_history.subject_id
      order by x."assigned_at" desc, x."id"
      limit least(greatest(coalesce(assignment_history.max_count, 20), 1), 200)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."assignment_history"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."assignment_history"(uuid, text, text, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."assignment_queues" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."assignment_queues" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."assignment_queues" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."assignment_queues" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."assignment_queue_members" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."assignment_queue_members" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."assignment_queue_members" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."assignment_queue_members" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."assignments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."assignments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."assignments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."assignments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "assignment_queue_members_tenant_idx" on "better_supabase"."assignment_queue_members" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."assignment_queues"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What assignment declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_assignment"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"assignment","level":4,"operations":{"read":"assignment.read","manage":"assignment.manage","assign":"assignment.assign"},"tables":[
  {"name":"better_supabase.assignment_queues","table":"\"better_supabase\".\"assignment_queues\"","tenant":"tenant_id"},
  {"name":"better_supabase.assignment_queue_members","table":"\"better_supabase\".\"assignment_queue_members\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.assignments","table":"\"better_supabase\".\"assignments\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_assignment"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_assignment"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.assignment_queues deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"assignment_queue","event_prefix":"assignment_queue"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_134_assignment.sql
-- better-supabase module: assignment
-- @bsb-block-data assignment
-- @bsb-hash sha256:336c65d0cac5c9c18ec22385c79dea4ed6a56ebaee602d9ffd157ca812e472aa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('assignment', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_134_assignment.sql
-- better-supabase module: assignment
-- @bsb-block assignment@1 managed
-- @bsb-hash sha256:2431424086188e13b47f34c4458100dc2939478eacf438abaa2c0a85304e892f
-- Queues of members that pick an owner for new leads, deals or tickets: round robin, weighted, fewest open items or a record field, within a territory written as rule conditions, skipping members on leave, outside hours or at a daily or weekly cap, with a log of every pick.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Assignment: queues of members that pick an owner for new records, by
-- round robin, weight, open workload or a record field, within a territory of
-- rule conditions, skipping members on leave, outside hours or at a cap.
create table "app_private"."assignment_queues" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_assignment_queues_name_check check (length("name") >= 1 and length("name") <= 200),
  "subject_type" text not null constraint bsb_assignment_queues_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "strategy" text not null default 'round_robin' constraint bsb_assignment_queues_strategy_check check ("strategy" in ('round_robin', 'weighted', 'load', 'field')),
  "conditions" jsonb constraint bsb_assignment_queues_conditions_check check ("conditions" is null or jsonb_typeof("conditions") = 'object'),
  "field" text constraint bsb_assignment_queues_field_check check ("field" is null or "field" ~ '^[a-z_][a-z0-9_]{0,62}$'),
  "daily_cap" integer constraint bsb_assignment_queues_daily_cap_check check ("daily_cap" is null or "daily_cap" > 0),
  "weekly_cap" integer constraint bsb_assignment_queues_weekly_cap_check check ("weekly_cap" is null or "weekly_cap" > 0),
  "hours" jsonb constraint bsb_assignment_queues_hours_check check ("hours" is null or jsonb_typeof("hours") = 'object'),
  "rank" integer not null default 0,
  "enabled" boolean not null default true,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "name")
);
create index assignment_queues_order_idx on "app_private"."assignment_queues" ("tenant_id", "subject_type", "rank") where "enabled";
alter table "app_private"."assignment_queues" enable row level security;
revoke all on "app_private"."assignment_queues" from public, anon, authenticated;
grant select on "app_private"."assignment_queues" to authenticated;
grant all on "app_private"."assignment_queues" to service_role;
create table "app_private"."assignment_queue_members" (
  "queue_id" uuid not null references "app_private"."assignment_queues" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "weight" integer not null default 1 constraint bsb_assignment_queue_members_weight_check check ("weight" >= 1 and "weight" <= 100),
  "active" boolean not null default true,
  "credit" bigint not null default 0,
  "assigned_count" integer not null default 0,
  "last_assigned_at" timestamptz,
  primary key ("queue_id", "user_id")
);
create index assignment_queue_members_user_idx on "app_private"."assignment_queue_members" ("user_id");
alter table "app_private"."assignment_queue_members" add column "capacity" integer constraint bsb_assignment_queue_members_capacity_check check ("capacity" is null or "capacity" >= 0);
alter table "app_private"."assignment_queue_members" enable row level security;
revoke all on "app_private"."assignment_queue_members" from public, anon, authenticated;
grant select on "app_private"."assignment_queue_members" to authenticated;
grant all on "app_private"."assignment_queue_members" to service_role;
create table "app_private"."assignments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "queue_id" uuid references "app_private"."assignment_queues" ("id") on delete set null,
  "subject_type" text not null,
  "subject_id" text not null,
  "user_id" uuid references auth.users (id) on delete set null,
  "assigned_at" timestamptz not null default now()
);
create index assignments_subject_idx on "app_private"."assignments" ("tenant_id", "subject_type", "subject_id", "assigned_at" desc);
create index assignments_queue_idx on "app_private"."assignments" ("queue_id") where "queue_id" is not null;
create index assignments_user_idx on "app_private"."assignments" ("user_id") where "user_id" is not null;
alter table "app_private"."assignments" enable row level security;
revoke all on "app_private"."assignments" from public, anon, authenticated;
grant select on "app_private"."assignments" to authenticated;
grant all on "app_private"."assignments" to service_role;
create policy bsb_assignment_queues_read on "app_private"."assignment_queues"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));
create policy bsb_assignment_queue_members_read on "app_private"."assignment_queue_members"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));
create policy bsb_assignments_read on "app_private"."assignments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));

-- The open items a user holds in a record type, or null when the type has no
-- open items to count (the tasks block's tasks, or a type under
-- blocks.assignment.on). Only definer code calls it.
create or replace function "app_private"."assignment_open_load"(tenant uuid, subject_type text, member uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select null::bigint
$$;
revoke execute on function "app_private"."assignment_open_load"(uuid, text, uuid) from public, anon, authenticated;
grant execute on function "app_private"."assignment_open_load"(uuid, text, uuid) to service_role;

-- Whether a queue may give a user a record now: not on approved leave today,
-- inside the queue's working hours, and under its daily and weekly caps.
-- Only definer code calls it.
create or replace function "app_private"."assignment_available"(tenant uuid, queue uuid, member uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_queue "app_private"."assignment_queues";
  v_hours jsonb;
  v_zone text := 'UTC';
  v_local timestamp;
  v_today date;
begin
  select * into v_queue from "app_private"."assignment_queues" x where x."id" = assignment_available.queue;
  v_hours := v_queue."hours";
  if v_hours is not null then
    v_zone := coalesce(v_hours ->> 'timeZone', 'UTC');
  end if;
  v_local := now() at time zone v_zone;
  v_today := v_local::date;
  if false then
    return false;
  end if;
  if exists (
    select 1 from "app_private"."assignment_queue_members" z
    where z."queue_id" = assignment_available.queue and z."user_id" = assignment_available.member
      and z."capacity" is not null
      and (z."capacity" = 0 or coalesce("app_private"."assignment_open_load"(assignment_available.tenant, v_queue."subject_type", assignment_available.member), 0) >= z."capacity")
  ) then
    return false;
  end if;
  if v_hours is not null and not (
    extract(isodow from v_local)::integer in (select d::integer from jsonb_array_elements_text(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) d)
    and v_local::time >= (v_hours ->> 'start')::time and v_local::time < (v_hours ->> 'end')::time
  ) then
    return false;
  end if;
  if v_queue."daily_cap" is not null and (select count(*) from "app_private"."assignments" y where y."queue_id" = v_queue."id" and y."user_id" = assignment_available.member and y."assigned_at" >= (date_trunc('day', v_local) at time zone v_zone)) >= v_queue."daily_cap" then
    return false;
  end if;
  if v_queue."weekly_cap" is not null and (select count(*) from "app_private"."assignments" y where y."queue_id" = v_queue."id" and y."user_id" = assignment_available.member and y."assigned_at" >= (date_trunc('week', v_local) at time zone v_zone)) >= v_queue."weekly_cap" then
    return false;
  end if;
  return true;
end;
$$;
revoke execute on function "app_private"."assignment_available"(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function "app_private"."assignment_available"(uuid, uuid, uuid) to service_role;

-- Creates or changes a queue: queue is { id?, name, subjectType, strategy?,
-- conditions?, field?, dailyCap?, weeklyCap?, hours?, rank?, enabled? }.
-- conditions, the queue's territory, is a FilterQuery over the subject type's
-- rule fields; null matches every record. strategy is round_robin, weighted,
-- load (the member with the fewest open items) or field (the user in the
-- record's field named by field). hours is { timeZone, start, end, days }:
-- outside them no one is picked. dailyCap and weeklyCap limit the records a
-- member takes per local day and ISO week.
create or replace function "app_private"."upsert_assignment_queue"(tenant uuid, queue jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_old "app_private"."assignment_queues";
  v_row "app_private"."assignment_queues";
  v_type text;
  v_conditions jsonb;
  v_fields jsonb;
  v_strategy text;
  v_field text;
  v_hours jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_assignment_queue.tenant, 'assignment.manage'), false) then
    raise exception 'You need assignment.manage to change assignment queues' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  if jsonb_typeof(queue) is distinct from 'object' then
    raise exception 'queue must be an object' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_id := nullif(queue ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "app_private"."assignment_queues" x
    where x."id" = v_id and x."tenant_id" = upsert_assignment_queue.tenant for update;
    if v_old."id" is null then
      raise exception 'No assignment queue in this organization has this id' using errcode = 'P0002', hint = 'ASSIGNMENT_NOT_FOUND';
    end if;
  end if;
  v_type := coalesce(queue ->> 'subjectType', v_old."subject_type");
  if v_type is null or v_type !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'A queue needs a subject type' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_conditions := case when queue ? 'conditions' then nullif(queue -> 'conditions', 'null'::jsonb) else v_old."conditions" end;
  if v_conditions is not null then
    v_fields := "better_supabase"."rule_field_map"(v_type);
    if v_fields = '{}'::jsonb then
      raise exception 'No rule fields for this subject type; sync them first' using errcode = '22023', hint = 'ASSIGNMENT_FIELDS_MISSING';
    end if;
    perform "better_supabase"."rule_check"(v_conditions, v_fields, 1);
  end if;
  v_strategy := coalesce(queue ->> 'strategy', v_old."strategy"::text, 'round_robin');
  v_field := case when queue ? 'field' then nullif(queue ->> 'field', '') else v_old."field" end;
  if v_strategy = 'field' and v_field is null then
    raise exception 'A field queue needs the field that holds the assignee' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_hours := case when queue ? 'hours' then nullif(queue -> 'hours', 'null'::jsonb) else v_old."hours" end;
  if v_hours is not null and (
    jsonb_typeof(v_hours) <> 'object'
    or coalesce(v_hours ->> 'start', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    or coalesce(v_hours ->> 'end', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    or (v_hours ->> 'end') <= (v_hours ->> 'start')
    or not exists (select 1 from pg_catalog.pg_timezone_names z where z.name = coalesce(v_hours ->> 'timeZone', 'UTC'))
    or jsonb_typeof(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) <> 'array'
    or exists (
      select 1 from jsonb_array_elements(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) d
      where jsonb_typeof(d) <> 'number' or d::text !~ '^[1-7]$'
    )
  ) then
    raise exception 'hours are { timeZone, start: HH:MM, end: HH:MM, days: ISO weekdays 1 to 7 }' using errcode = '22023', hint = 'ASSIGNMENT_HOURS_INVALID';
  end if;
  if v_strategy = 'load' and "app_private"."assignment_open_load"(upsert_assignment_queue.tenant, v_type, '00000000-0000-0000-0000-000000000000'::uuid) is null then
    raise exception 'this record type has no open items to count; list it under blocks.assignment.on' using errcode = '22023', hint = 'ASSIGNMENT_LOAD_UNSUPPORTED';
  end if;
  if v_old."id" is null then
    insert into "app_private"."assignment_queues" ("tenant_id", "name", "subject_type", "strategy", "conditions", "field", "daily_cap", "weekly_cap", "hours", "rank", "enabled")
    values (upsert_assignment_queue.tenant, trim(queue ->> 'name'), v_type, v_strategy,
      v_conditions, v_field, (queue ->> 'dailyCap')::integer, (queue ->> 'weeklyCap')::integer, v_hours, coalesce((queue ->> 'rank')::integer, 0), coalesce((queue ->> 'enabled')::boolean, true))
    returning * into v_row;
  else
    update "app_private"."assignment_queues" x set
      "name" = coalesce(trim(queue ->> 'name'), x."name"),
      "subject_type" = v_type,
      "strategy" = v_strategy,
      "conditions" = v_conditions,
      "field" = v_field,
      "daily_cap" = case when queue ? 'dailyCap' then (queue ->> 'dailyCap')::integer else x."daily_cap" end,
      "weekly_cap" = case when queue ? 'weeklyCap' then (queue ->> 'weeklyCap')::integer else x."weekly_cap" end,
      "hours" = v_hours,
      "rank" = coalesce((queue ->> 'rank')::integer, x."rank"),
      "enabled" = coalesce((queue ->> 'enabled')::boolean, x."enabled"),
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'subjectType', v_row."subject_type", 'strategy', v_row."strategy"::text, 'conditions', v_row."conditions", 'field', v_row."field", 'dailyCap', v_row."daily_cap", 'weeklyCap', v_row."weekly_cap", 'hours', v_row."hours", 'rank', v_row."rank", 'enabled', v_row."enabled", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', z."capacity") order by z."user_id")
      from "app_private"."assignment_queue_members" z where z."queue_id" = v_row."id"
    ), '[]'::jsonb));
exception
  when unique_violation then
    raise exception 'Another assignment queue in this organization has this name' using errcode = '23505', hint = 'ASSIGNMENT_NAME_TAKEN';
  when check_violation or not_null_violation then
    raise exception 'A queue needs a name of at most 200 characters, a strategy of round_robin, weighted, load or field, and positive caps' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
end;
$$;
revoke execute on function "app_private"."upsert_assignment_queue"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."upsert_assignment_queue"(uuid, jsonb) to authenticated, service_role;

-- Replaces a queue's members: members is [{ userId, weight?, active?,
-- capacity? }], each a member of the queue's organization. capacity is the
-- most open items the member holds; 0 only watches. Members who stay keep their place in
-- the rotation.
create or replace function "app_private"."set_assignment_members"(queue uuid, members jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_queue "app_private"."assignment_queues";
  v_item jsonb;
  v_users uuid[] := '{}';
  v_user uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_queue from "app_private"."assignment_queues" x where x."id" = set_assignment_members.queue for update;
  if v_queue."id" is null or not coalesce(better_supabase.can('tenant', v_queue."tenant_id", 'assignment.manage'), false) then
    raise exception 'No assignment queue you can manage has this id' using errcode = 'P0002', hint = 'ASSIGNMENT_NOT_FOUND';
  end if;
  if jsonb_typeof(members) is distinct from 'array' or jsonb_array_length(members) > 200 then
    raise exception 'members must be an array of at most 200 entries' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  for v_item in select x.value from jsonb_array_elements(members) x loop
    v_user := nullif(v_item ->> 'userId', '')::uuid;
    if v_user is null or not exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = v_queue."tenant_id" and mm."user_id" = v_user and mm."disabled_at" is null) then
      raise exception 'Every member must be a member of the queue''s organization' using errcode = '22023', hint = 'ASSIGNMENT_MEMBER_INVALID';
    end if;
    v_users := v_users || v_user;
    insert into "app_private"."assignment_queue_members" ("queue_id", "tenant_id", "user_id", "weight", "active", "capacity")
    values (v_queue."id", v_queue."tenant_id", v_user, coalesce((v_item ->> 'weight')::integer, 1), coalesce((v_item ->> 'active')::boolean, true), (v_item ->> 'capacity')::integer)
    on conflict ("queue_id", "user_id") do update set
      "weight" = excluded."weight",
      "active" = excluded."active",
      "capacity" = excluded."capacity";
  end loop;
  delete from "app_private"."assignment_queue_members" z where z."queue_id" = v_queue."id" and not (z."user_id" = any (v_users));
  return jsonb_build_object('id', v_queue."id", 'organizationId', v_queue."tenant_id", 'name', v_queue."name", 'subjectType', v_queue."subject_type", 'strategy', v_queue."strategy"::text, 'conditions', v_queue."conditions", 'field', v_queue."field", 'dailyCap', v_queue."daily_cap", 'weeklyCap', v_queue."weekly_cap", 'hours', v_queue."hours", 'rank', v_queue."rank", 'enabled', v_queue."enabled", 'createdAt', v_queue."created_at", 'updatedAt', v_queue."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', z."capacity") order by z."user_id")
      from "app_private"."assignment_queue_members" z where z."queue_id" = v_queue."id"
    ), '[]'::jsonb));
exception when check_violation then
  raise exception 'A member''s weight is between 1 and 100 and a capacity at least 0' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
end;
$$;
revoke execute on function "app_private"."set_assignment_members"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."set_assignment_members"(uuid, jsonb) to authenticated, service_role;

create or replace function "app_private"."delete_assignment_queue"(queue uuid)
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
  select x."tenant_id" into v_tenant from "app_private"."assignment_queues" x where x."id" = delete_assignment_queue.queue;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'assignment.read'), false)) then
    return false;
  end if;
  if not coalesce(better_supabase.can('tenant', v_tenant, 'assignment.manage'), false) then
    raise exception 'You need assignment.manage to remove an assignment queue' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  delete from "app_private"."assignment_queues" x where x."id" = delete_assignment_queue.queue;
  return true;
end;
$$;
revoke execute on function "app_private"."delete_assignment_queue"(uuid) from public, anon;
grant execute on function "app_private"."delete_assignment_queue"(uuid) to authenticated, service_role;

-- The organization's queues, optionally of one subject type, in the order
-- assign tries them, with their members.
create or replace function "app_private"."list_assignment_queues"(tenant uuid, subject_type text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_assignment_queues.tenant, 'assignment.read'), false) then
    raise exception 'You need assignment.read to list assignment queues' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'subjectType', x."subject_type", 'strategy', x."strategy"::text, 'conditions', x."conditions", 'field', x."field", 'dailyCap', x."daily_cap", 'weeklyCap', x."weekly_cap", 'hours', x."hours", 'rank', x."rank", 'enabled', x."enabled", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', z."capacity") order by z."user_id")
      from "app_private"."assignment_queue_members" z where z."queue_id" = x."id"
    ), '[]'::jsonb)) order by x."subject_type", x."rank", x."name")
    from "app_private"."assignment_queues" x
    where x."tenant_id" = list_assignment_queues.tenant
      and (list_assignment_queues.subject_type is null or x."subject_type" = list_assignment_queues.subject_type)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_assignment_queues"(uuid, text) from public, anon;
grant execute on function "app_private"."list_assignment_queues"(uuid, text) to authenticated, service_role;

-- Picks an owner for a record: the first enabled queue of the subject type,
-- by rank, whose conditions match subject (the record's fields, keyed as the
-- rule fields' columns) and that has an available member: one not on approved
-- leave today, inside the queue's hours and under its caps. round_robin picks
-- the member assigned longest ago; weighted spreads records by weight
-- (smooth weighted round robin); load picks the member with the fewest open
-- items; field picks the user the record's field names. A queue without an
-- available member passes the record to the next queue. Returns
-- { queueId, userId, strategy }, or null when no queue picks. The app writes
-- the owner; this logs the pick.
create or replace function "app_private"."assign_subject"(tenant uuid, subject_type text, subject_id text, subject jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_queue "app_private"."assignment_queues";
  v_fields jsonb;
  v_user uuid;
  v_total bigint;
  v_log uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', assign_subject.tenant, 'assignment.assign'), false)) then
    raise exception 'You need assignment.assign to assign records' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  if subject_id is null or length(subject_id) > 200 then
    raise exception 'subject_id must be at most 200 characters' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_fields := "better_supabase"."rule_field_map"(assign_subject.subject_type);
  for v_queue in
    select * from "app_private"."assignment_queues" x
    where x."tenant_id" = assign_subject.tenant and x."subject_type" = assign_subject.subject_type and x."enabled"
    order by x."rank", x."name"
  loop
    if v_queue."conditions" is not null
      and not "better_supabase"."rule_matches"(v_queue."conditions", coalesce(assign_subject.subject, '{}'::jsonb), v_fields, 'UTC', now()) then
      continue;
    end if;
    perform 1 from "app_private"."assignment_queues" x where x."id" = v_queue."id" for update;
    v_user := null;
    if v_queue."strategy"::text = 'field' then
      v_user := case when coalesce(assign_subject.subject ->> v_queue."field", '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        then (assign_subject.subject ->> v_queue."field")::uuid end;
      if v_user is null or not (exists (select 1 from "better_supabase"."memberships" mf where mf."organization_id" = v_queue."tenant_id" and mf."user_id" = v_user and mf."disabled_at" is null)) or not "app_private"."assignment_available"(v_queue."tenant_id", v_queue."id", v_user) then
        continue;
      end if;
    elsif v_queue."strategy"::text = 'load' then
      select z."user_id" into v_user from "app_private"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" ml where ml."organization_id" = v_queue."tenant_id" and ml."user_id" = z."user_id" and ml."disabled_at" is null)
        and "app_private"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id")
      order by case when z."capacity" > 0 then "app_private"."assignment_open_load"(v_queue."tenant_id", v_queue."subject_type", z."user_id")::numeric / z."capacity" end nulls last, "app_private"."assignment_open_load"(v_queue."tenant_id", v_queue."subject_type", z."user_id"), z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      if v_user is null then
        continue;
      end if;
    elsif v_queue."strategy"::text = 'weighted' then
      select coalesce(sum(z."weight"), 0) into v_total from "app_private"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."organization_id" = v_queue."tenant_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "app_private"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id");
      if v_total = 0 then
        continue;
      end if;
      update "app_private"."assignment_queue_members" z set "credit" = z."credit" + z."weight"
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."organization_id" = v_queue."tenant_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "app_private"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id");
      select z."user_id" into v_user from "app_private"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."organization_id" = v_queue."tenant_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "app_private"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id")
      order by z."credit" desc, z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      update "app_private"."assignment_queue_members" z set "credit" = z."credit" - v_total
      where z."queue_id" = v_queue."id" and z."user_id" = v_user;
    else
      select z."user_id" into v_user from "app_private"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mr where mr."organization_id" = v_queue."tenant_id" and mr."user_id" = z."user_id" and mr."disabled_at" is null)
        and "app_private"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id")
      order by z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      if v_user is null then
        continue;
      end if;
    end if;
    update "app_private"."assignment_queue_members" z set "last_assigned_at" = clock_timestamp(), "assigned_count" = z."assigned_count" + 1
    where z."queue_id" = v_queue."id" and z."user_id" = v_user;
    insert into "app_private"."assignments" ("tenant_id", "queue_id", "subject_type", "subject_id", "user_id")
    values (v_queue."tenant_id", v_queue."id", v_queue."subject_type", assign_subject.subject_id, v_user)
    returning "id" into v_log;
    null;
    return jsonb_build_object('queueId', v_queue."id", 'userId', v_user, 'strategy', v_queue."strategy"::text);
  end loop;
  return null;
end;
$$;
revoke execute on function "app_private"."assign_subject"(uuid, text, text, jsonb) from public, anon;
grant execute on function "app_private"."assign_subject"(uuid, text, text, jsonb) to authenticated, service_role;

-- The picks for a record, newest first: { queueId, userId, assignedAt }.
create or replace function "app_private"."assignment_history"(tenant uuid, subject_type text, subject_id text, max_count integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', assignment_history.tenant, 'assignment.read'), false) then
    raise exception 'You need assignment.read to read assignments' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('queueId', y."queue_id", 'userId', y."user_id", 'assignedAt', y."assigned_at") order by y."assigned_at" desc, y."id")
    from (
      select x.* from "app_private"."assignments" x
      where x."tenant_id" = assignment_history.tenant and x."subject_type" = assignment_history.subject_type
        and x."subject_id" = assignment_history.subject_id
      order by x."assigned_at" desc, x."id"
      limit least(greatest(coalesce(assignment_history.max_count, 20), 1), 200)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."assignment_history"(uuid, text, text, integer) from public, anon;
grant execute on function "app_private"."assignment_history"(uuid, text, text, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."assignment_queues" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."assignment_queues" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."assignment_queues" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."assignment_queues" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."assignment_queue_members" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."assignment_queue_members" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."assignment_queue_members" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."assignment_queue_members" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."assignments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."assignments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."assignments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."assignments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "assignment_queue_members_tenant_idx" on "app_private"."assignment_queue_members" ("tenant_id");

create trigger bsb_updated_at before update on "app_private"."assignment_queues"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What assignment declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_assignment"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"assignment","level":4,"operations":{"read":"assignment.read","manage":"assignment.manage","assign":"assignment.assign"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_assignment"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_assignment"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_134_assignment.sql
-- better-supabase module: assignment
-- @bsb-block-data assignment
-- @bsb-hash sha256:336c65d0cac5c9c18ec22385c79dea4ed6a56ebaee602d9ffd157ca812e472aa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('assignment', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_134_assignment.sql
-- better-supabase module: assignment
-- @bsb-block assignment@1 managed
-- @bsb-hash sha256:15eca8b1c3ace6c60d3f22c5a2a73dd078318167296474817e7e84d3403b07e9
-- Queues of members that pick an owner for new leads, deals or tickets: round robin, weighted, fewest open items or a record field, within a territory written as rule conditions, skipping members on leave, outside hours or at a daily or weekly cap, with a log of every pick.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Assignment: queues of members that pick an owner for new records, by
-- round robin, weight, open workload or a record field, within a territory of
-- rule conditions, skipping members on leave, outside hours or at a cap.
create table "better_supabase"."assignment_queues" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_assignment_queues_name_check check (length("name") >= 1 and length("name") <= 200),
  "subject_type" text not null constraint bsb_assignment_queues_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "strategy" text not null default 'round_robin' constraint bsb_assignment_queues_strategy_check check ("strategy" in ('round_robin', 'weighted', 'load', 'field')),
  "conditions" jsonb constraint bsb_assignment_queues_conditions_check check ("conditions" is null or jsonb_typeof("conditions") = 'object'),
  "field" text constraint bsb_assignment_queues_field_check check ("field" is null or "field" ~ '^[a-z_][a-z0-9_]{0,62}$'),
  "daily_cap" integer constraint bsb_assignment_queues_daily_cap_check check ("daily_cap" is null or "daily_cap" > 0),
  "weekly_cap" integer constraint bsb_assignment_queues_weekly_cap_check check ("weekly_cap" is null or "weekly_cap" > 0),
  "hours" jsonb constraint bsb_assignment_queues_hours_check check ("hours" is null or jsonb_typeof("hours") = 'object'),
  "rank" integer not null default 0,
  "enabled" boolean not null default true,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "name")
);
create index assignment_queues_order_idx on "better_supabase"."assignment_queues" ("tenant_id", "subject_type", "rank") where "enabled";
alter table "better_supabase"."assignment_queues" enable row level security;
revoke all on "better_supabase"."assignment_queues" from public, anon, authenticated;
grant select on "better_supabase"."assignment_queues" to authenticated;
grant all on "better_supabase"."assignment_queues" to service_role;
create table "better_supabase"."assignment_queue_members" (
  "queue_id" uuid not null references "better_supabase"."assignment_queues" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "weight" integer not null default 1 constraint bsb_assignment_queue_members_weight_check check ("weight" >= 1 and "weight" <= 100),
  "active" boolean not null default true,
  "credit" bigint not null default 0,
  "assigned_count" integer not null default 0,
  "last_assigned_at" timestamptz,
  primary key ("queue_id", "user_id")
);
create index assignment_queue_members_user_idx on "better_supabase"."assignment_queue_members" ("user_id");
alter table "better_supabase"."assignment_queue_members" add column "capacity" integer constraint bsb_assignment_queue_members_capacity_check check ("capacity" is null or "capacity" >= 0);
alter table "better_supabase"."assignment_queue_members" enable row level security;
revoke all on "better_supabase"."assignment_queue_members" from public, anon, authenticated;
grant select on "better_supabase"."assignment_queue_members" to authenticated;
grant all on "better_supabase"."assignment_queue_members" to service_role;
create table "better_supabase"."assignments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "queue_id" uuid references "better_supabase"."assignment_queues" ("id") on delete set null,
  "subject_type" text not null,
  "subject_id" text not null,
  "user_id" uuid references auth.users (id) on delete set null,
  "assigned_at" timestamptz not null default now()
);
create index assignments_subject_idx on "better_supabase"."assignments" ("tenant_id", "subject_type", "subject_id", "assigned_at" desc);
create index assignments_queue_idx on "better_supabase"."assignments" ("queue_id") where "queue_id" is not null;
create index assignments_user_idx on "better_supabase"."assignments" ("user_id") where "user_id" is not null;
alter table "better_supabase"."assignments" enable row level security;
revoke all on "better_supabase"."assignments" from public, anon, authenticated;
grant select on "better_supabase"."assignments" to authenticated;
grant all on "better_supabase"."assignments" to service_role;
create policy bsb_assignment_queues_read on "better_supabase"."assignment_queues"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));
create policy bsb_assignment_queue_members_read on "better_supabase"."assignment_queue_members"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));
create policy bsb_assignments_read on "better_supabase"."assignments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));

-- The open items a user holds in a record type, or null when the type has no
-- open items to count (the tasks block's tasks, or a type under
-- blocks.assignment.on). Only definer code calls it.
create or replace function "better_supabase"."assignment_open_load"(tenant uuid, subject_type text, member uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select null::bigint
$$;
revoke execute on function "better_supabase"."assignment_open_load"(uuid, text, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."assignment_open_load"(uuid, text, uuid) to service_role;

-- Whether a queue may give a user a record now: not on approved leave today,
-- inside the queue's working hours, and under its daily and weekly caps.
-- Only definer code calls it.
create or replace function "better_supabase"."assignment_available"(tenant uuid, queue uuid, member uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_queue "better_supabase"."assignment_queues";
  v_hours jsonb;
  v_zone text := 'UTC';
  v_local timestamp;
  v_today date;
begin
  select * into v_queue from "better_supabase"."assignment_queues" x where x."id" = assignment_available.queue;
  v_hours := v_queue."hours";
  if v_hours is not null then
    v_zone := coalesce(v_hours ->> 'timeZone', 'UTC');
  end if;
  v_local := now() at time zone v_zone;
  v_today := v_local::date;
  if false then
    return false;
  end if;
  if exists (
    select 1 from "better_supabase"."assignment_queue_members" z
    where z."queue_id" = assignment_available.queue and z."user_id" = assignment_available.member
      and z."capacity" is not null
      and (z."capacity" = 0 or coalesce("better_supabase"."assignment_open_load"(assignment_available.tenant, v_queue."subject_type", assignment_available.member), 0) >= z."capacity")
  ) then
    return false;
  end if;
  if v_hours is not null and not (
    extract(isodow from v_local)::integer in (select d::integer from jsonb_array_elements_text(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) d)
    and v_local::time >= (v_hours ->> 'start')::time and v_local::time < (v_hours ->> 'end')::time
  ) then
    return false;
  end if;
  if v_queue."daily_cap" is not null and (select count(*) from "better_supabase"."assignments" y where y."queue_id" = v_queue."id" and y."user_id" = assignment_available.member and y."assigned_at" >= (date_trunc('day', v_local) at time zone v_zone)) >= v_queue."daily_cap" then
    return false;
  end if;
  if v_queue."weekly_cap" is not null and (select count(*) from "better_supabase"."assignments" y where y."queue_id" = v_queue."id" and y."user_id" = assignment_available.member and y."assigned_at" >= (date_trunc('week', v_local) at time zone v_zone)) >= v_queue."weekly_cap" then
    return false;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."assignment_available"(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."assignment_available"(uuid, uuid, uuid) to service_role;

-- Creates or changes a queue: queue is { id?, name, subjectType, strategy?,
-- conditions?, field?, dailyCap?, weeklyCap?, hours?, rank?, enabled? }.
-- conditions, the queue's territory, is a FilterQuery over the subject type's
-- rule fields; null matches every record. strategy is round_robin, weighted,
-- load (the member with the fewest open items) or field (the user in the
-- record's field named by field). hours is { timeZone, start, end, days }:
-- outside them no one is picked. dailyCap and weeklyCap limit the records a
-- member takes per local day and ISO week.
create or replace function "better_supabase"."upsert_assignment_queue"(tenant uuid, queue jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_old "better_supabase"."assignment_queues";
  v_row "better_supabase"."assignment_queues";
  v_type text;
  v_conditions jsonb;
  v_fields jsonb;
  v_strategy text;
  v_field text;
  v_hours jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_assignment_queue.tenant, 'assignment.manage'), false) then
    raise exception 'You need assignment.manage to change assignment queues' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  if jsonb_typeof(queue) is distinct from 'object' then
    raise exception 'queue must be an object' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_id := nullif(queue ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."assignment_queues" x
    where x."id" = v_id and x."tenant_id" = upsert_assignment_queue.tenant for update;
    if v_old."id" is null then
      raise exception 'No assignment queue in this organization has this id' using errcode = 'P0002', hint = 'ASSIGNMENT_NOT_FOUND';
    end if;
  end if;
  v_type := coalesce(queue ->> 'subjectType', v_old."subject_type");
  if v_type is null or v_type !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'A queue needs a subject type' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_conditions := case when queue ? 'conditions' then nullif(queue -> 'conditions', 'null'::jsonb) else v_old."conditions" end;
  if v_conditions is not null then
    v_fields := "better_supabase"."rule_field_map"(v_type);
    if v_fields = '{}'::jsonb then
      raise exception 'No rule fields for this subject type; sync them first' using errcode = '22023', hint = 'ASSIGNMENT_FIELDS_MISSING';
    end if;
    perform "better_supabase"."rule_check"(v_conditions, v_fields, 1);
  end if;
  v_strategy := coalesce(queue ->> 'strategy', v_old."strategy"::text, 'round_robin');
  v_field := case when queue ? 'field' then nullif(queue ->> 'field', '') else v_old."field" end;
  if v_strategy = 'field' and v_field is null then
    raise exception 'A field queue needs the field that holds the assignee' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_hours := case when queue ? 'hours' then nullif(queue -> 'hours', 'null'::jsonb) else v_old."hours" end;
  if v_hours is not null and (
    jsonb_typeof(v_hours) <> 'object'
    or coalesce(v_hours ->> 'start', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    or coalesce(v_hours ->> 'end', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    or (v_hours ->> 'end') <= (v_hours ->> 'start')
    or not exists (select 1 from pg_catalog.pg_timezone_names z where z.name = coalesce(v_hours ->> 'timeZone', 'UTC'))
    or jsonb_typeof(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) <> 'array'
    or exists (
      select 1 from jsonb_array_elements(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) d
      where jsonb_typeof(d) <> 'number' or d::text !~ '^[1-7]$'
    )
  ) then
    raise exception 'hours are { timeZone, start: HH:MM, end: HH:MM, days: ISO weekdays 1 to 7 }' using errcode = '22023', hint = 'ASSIGNMENT_HOURS_INVALID';
  end if;
  if v_strategy = 'load' and "better_supabase"."assignment_open_load"(upsert_assignment_queue.tenant, v_type, '00000000-0000-0000-0000-000000000000'::uuid) is null then
    raise exception 'this record type has no open items to count; list it under blocks.assignment.on' using errcode = '22023', hint = 'ASSIGNMENT_LOAD_UNSUPPORTED';
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."assignment_queues" ("tenant_id", "name", "subject_type", "strategy", "conditions", "field", "daily_cap", "weekly_cap", "hours", "rank", "enabled")
    values (upsert_assignment_queue.tenant, trim(queue ->> 'name'), v_type, v_strategy,
      v_conditions, v_field, (queue ->> 'dailyCap')::integer, (queue ->> 'weeklyCap')::integer, v_hours, coalesce((queue ->> 'rank')::integer, 0), coalesce((queue ->> 'enabled')::boolean, true))
    returning * into v_row;
  else
    update "better_supabase"."assignment_queues" x set
      "name" = coalesce(trim(queue ->> 'name'), x."name"),
      "subject_type" = v_type,
      "strategy" = v_strategy,
      "conditions" = v_conditions,
      "field" = v_field,
      "daily_cap" = case when queue ? 'dailyCap' then (queue ->> 'dailyCap')::integer else x."daily_cap" end,
      "weekly_cap" = case when queue ? 'weeklyCap' then (queue ->> 'weeklyCap')::integer else x."weekly_cap" end,
      "hours" = v_hours,
      "rank" = coalesce((queue ->> 'rank')::integer, x."rank"),
      "enabled" = coalesce((queue ->> 'enabled')::boolean, x."enabled"),
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'subjectType', v_row."subject_type", 'strategy', v_row."strategy"::text, 'conditions', v_row."conditions", 'field', v_row."field", 'dailyCap', v_row."daily_cap", 'weeklyCap', v_row."weekly_cap", 'hours', v_row."hours", 'rank', v_row."rank", 'enabled', v_row."enabled", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', z."capacity") order by z."user_id")
      from "better_supabase"."assignment_queue_members" z where z."queue_id" = v_row."id"
    ), '[]'::jsonb));
exception
  when unique_violation then
    raise exception 'Another assignment queue in this organization has this name' using errcode = '23505', hint = 'ASSIGNMENT_NAME_TAKEN';
  when check_violation or not_null_violation then
    raise exception 'A queue needs a name of at most 200 characters, a strategy of round_robin, weighted, load or field, and positive caps' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_assignment_queue"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_assignment_queue"(uuid, jsonb) to authenticated, service_role;

-- Replaces a queue's members: members is [{ userId, weight?, active?,
-- capacity? }], each a member of the queue's organization. capacity is the
-- most open items the member holds; 0 only watches. Members who stay keep their place in
-- the rotation.
create or replace function "better_supabase"."set_assignment_members"(queue uuid, members jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_queue "better_supabase"."assignment_queues";
  v_item jsonb;
  v_users uuid[] := '{}';
  v_user uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_queue from "better_supabase"."assignment_queues" x where x."id" = set_assignment_members.queue for update;
  if v_queue."id" is null or not coalesce(better_supabase.can('tenant', v_queue."tenant_id", 'assignment.manage'), false) then
    raise exception 'No assignment queue you can manage has this id' using errcode = 'P0002', hint = 'ASSIGNMENT_NOT_FOUND';
  end if;
  if jsonb_typeof(members) is distinct from 'array' or jsonb_array_length(members) > 200 then
    raise exception 'members must be an array of at most 200 entries' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  for v_item in select x.value from jsonb_array_elements(members) x loop
    v_user := nullif(v_item ->> 'userId', '')::uuid;
    if v_user is null or not exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = v_queue."tenant_id" and mm."user_id" = v_user and mm."disabled_at" is null) then
      raise exception 'Every member must be a member of the queue''s organization' using errcode = '22023', hint = 'ASSIGNMENT_MEMBER_INVALID';
    end if;
    v_users := v_users || v_user;
    insert into "better_supabase"."assignment_queue_members" ("queue_id", "tenant_id", "user_id", "weight", "active", "capacity")
    values (v_queue."id", v_queue."tenant_id", v_user, coalesce((v_item ->> 'weight')::integer, 1), coalesce((v_item ->> 'active')::boolean, true), (v_item ->> 'capacity')::integer)
    on conflict ("queue_id", "user_id") do update set
      "weight" = excluded."weight",
      "active" = excluded."active",
      "capacity" = excluded."capacity";
  end loop;
  delete from "better_supabase"."assignment_queue_members" z where z."queue_id" = v_queue."id" and not (z."user_id" = any (v_users));
  return jsonb_build_object('id', v_queue."id", 'organizationId', v_queue."tenant_id", 'name', v_queue."name", 'subjectType', v_queue."subject_type", 'strategy', v_queue."strategy"::text, 'conditions', v_queue."conditions", 'field', v_queue."field", 'dailyCap', v_queue."daily_cap", 'weeklyCap', v_queue."weekly_cap", 'hours', v_queue."hours", 'rank', v_queue."rank", 'enabled', v_queue."enabled", 'createdAt', v_queue."created_at", 'updatedAt', v_queue."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', z."capacity") order by z."user_id")
      from "better_supabase"."assignment_queue_members" z where z."queue_id" = v_queue."id"
    ), '[]'::jsonb));
exception when check_violation then
  raise exception 'A member''s weight is between 1 and 100 and a capacity at least 0' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
end;
$$;
revoke execute on function "better_supabase"."set_assignment_members"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_assignment_members"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."delete_assignment_queue"(queue uuid)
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
  select x."tenant_id" into v_tenant from "better_supabase"."assignment_queues" x where x."id" = delete_assignment_queue.queue;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'assignment.read'), false)) then
    return false;
  end if;
  if not coalesce(better_supabase.can('tenant', v_tenant, 'assignment.manage'), false) then
    raise exception 'You need assignment.manage to remove an assignment queue' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  delete from "better_supabase"."assignment_queues" x where x."id" = delete_assignment_queue.queue;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_assignment_queue"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_assignment_queue"(uuid) to authenticated, service_role;

-- The organization's queues, optionally of one subject type, in the order
-- assign tries them, with their members.
create or replace function "better_supabase"."list_assignment_queues"(tenant uuid, subject_type text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_assignment_queues.tenant, 'assignment.read'), false) then
    raise exception 'You need assignment.read to list assignment queues' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'subjectType', x."subject_type", 'strategy', x."strategy"::text, 'conditions', x."conditions", 'field', x."field", 'dailyCap', x."daily_cap", 'weeklyCap', x."weekly_cap", 'hours', x."hours", 'rank', x."rank", 'enabled', x."enabled", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', z."capacity") order by z."user_id")
      from "better_supabase"."assignment_queue_members" z where z."queue_id" = x."id"
    ), '[]'::jsonb)) order by x."subject_type", x."rank", x."name")
    from "better_supabase"."assignment_queues" x
    where x."tenant_id" = list_assignment_queues.tenant
      and (list_assignment_queues.subject_type is null or x."subject_type" = list_assignment_queues.subject_type)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_assignment_queues"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_assignment_queues"(uuid, text) to authenticated, service_role;

-- Picks an owner for a record: the first enabled queue of the subject type,
-- by rank, whose conditions match subject (the record's fields, keyed as the
-- rule fields' columns) and that has an available member: one not on approved
-- leave today, inside the queue's hours and under its caps. round_robin picks
-- the member assigned longest ago; weighted spreads records by weight
-- (smooth weighted round robin); load picks the member with the fewest open
-- items; field picks the user the record's field names. A queue without an
-- available member passes the record to the next queue. Returns
-- { queueId, userId, strategy }, or null when no queue picks. The app writes
-- the owner; this logs the pick.
create or replace function "better_supabase"."assign_subject"(tenant uuid, subject_type text, subject_id text, subject jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_queue "better_supabase"."assignment_queues";
  v_fields jsonb;
  v_user uuid;
  v_total bigint;
  v_log uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', assign_subject.tenant, 'assignment.assign'), false)) then
    raise exception 'You need assignment.assign to assign records' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  if subject_id is null or length(subject_id) > 200 then
    raise exception 'subject_id must be at most 200 characters' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_fields := "better_supabase"."rule_field_map"(assign_subject.subject_type);
  for v_queue in
    select * from "better_supabase"."assignment_queues" x
    where x."tenant_id" = assign_subject.tenant and x."subject_type" = assign_subject.subject_type and x."enabled"
    order by x."rank", x."name"
  loop
    if v_queue."conditions" is not null
      and not "better_supabase"."rule_matches"(v_queue."conditions", coalesce(assign_subject.subject, '{}'::jsonb), v_fields, 'UTC', now()) then
      continue;
    end if;
    perform 1 from "better_supabase"."assignment_queues" x where x."id" = v_queue."id" for update;
    v_user := null;
    if v_queue."strategy"::text = 'field' then
      v_user := case when coalesce(assign_subject.subject ->> v_queue."field", '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        then (assign_subject.subject ->> v_queue."field")::uuid end;
      if v_user is null or not (exists (select 1 from "better_supabase"."memberships" mf where mf."organization_id" = v_queue."tenant_id" and mf."user_id" = v_user and mf."disabled_at" is null)) or not "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", v_user) then
        continue;
      end if;
    elsif v_queue."strategy"::text = 'load' then
      select z."user_id" into v_user from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" ml where ml."organization_id" = v_queue."tenant_id" and ml."user_id" = z."user_id" and ml."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id")
      order by case when z."capacity" > 0 then "better_supabase"."assignment_open_load"(v_queue."tenant_id", v_queue."subject_type", z."user_id")::numeric / z."capacity" end nulls last, "better_supabase"."assignment_open_load"(v_queue."tenant_id", v_queue."subject_type", z."user_id"), z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      if v_user is null then
        continue;
      end if;
    elsif v_queue."strategy"::text = 'weighted' then
      select coalesce(sum(z."weight"), 0) into v_total from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."organization_id" = v_queue."tenant_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id");
      if v_total = 0 then
        continue;
      end if;
      update "better_supabase"."assignment_queue_members" z set "credit" = z."credit" + z."weight"
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."organization_id" = v_queue."tenant_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id");
      select z."user_id" into v_user from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."organization_id" = v_queue."tenant_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id")
      order by z."credit" desc, z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      update "better_supabase"."assignment_queue_members" z set "credit" = z."credit" - v_total
      where z."queue_id" = v_queue."id" and z."user_id" = v_user;
    else
      select z."user_id" into v_user from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mr where mr."organization_id" = v_queue."tenant_id" and mr."user_id" = z."user_id" and mr."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id")
      order by z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      if v_user is null then
        continue;
      end if;
    end if;
    update "better_supabase"."assignment_queue_members" z set "last_assigned_at" = clock_timestamp(), "assigned_count" = z."assigned_count" + 1
    where z."queue_id" = v_queue."id" and z."user_id" = v_user;
    insert into "better_supabase"."assignments" ("tenant_id", "queue_id", "subject_type", "subject_id", "user_id")
    values (v_queue."tenant_id", v_queue."id", v_queue."subject_type", assign_subject.subject_id, v_user)
    returning "id" into v_log;
    null;
    return jsonb_build_object('queueId', v_queue."id", 'userId', v_user, 'strategy', v_queue."strategy"::text);
  end loop;
  return null;
end;
$$;
revoke execute on function "better_supabase"."assign_subject"(uuid, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."assign_subject"(uuid, text, text, jsonb) to authenticated, service_role;

-- The picks for a record, newest first: { queueId, userId, assignedAt }.
create or replace function "better_supabase"."assignment_history"(tenant uuid, subject_type text, subject_id text, max_count integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', assignment_history.tenant, 'assignment.read'), false) then
    raise exception 'You need assignment.read to read assignments' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('queueId', y."queue_id", 'userId', y."user_id", 'assignedAt', y."assigned_at") order by y."assigned_at" desc, y."id")
    from (
      select x.* from "better_supabase"."assignments" x
      where x."tenant_id" = assignment_history.tenant and x."subject_type" = assignment_history.subject_type
        and x."subject_id" = assignment_history.subject_id
      order by x."assigned_at" desc, x."id"
      limit least(greatest(coalesce(assignment_history.max_count, 20), 1), 200)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."assignment_history"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."assignment_history"(uuid, text, text, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."assignment_queues" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."assignment_queues" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."assignment_queues" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."assignment_queues" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."assignment_queue_members" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."assignment_queue_members" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."assignment_queue_members" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."assignment_queue_members" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."assignments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."assignments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."assignments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."assignments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "assignment_queue_members_tenant_idx" on "better_supabase"."assignment_queue_members" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."assignment_queues"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What assignment declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_assignment"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"assignment","level":4,"operations":{"read":"assignment.read","manage":"assignment.manage","assign":"assignment.assign"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_assignment"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_assignment"() to service_role;

-- blocks.assignment.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

-- Helpers for the module's policies and triggers have no entry point.


create or replace function "api"."upsert_assignment_queue"(tenant uuid, queue jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_assignment_queue"($1, $2) $$;
revoke execute on function "api"."upsert_assignment_queue"(uuid, jsonb) from public, anon;
grant execute on function "api"."upsert_assignment_queue"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."set_assignment_members"(queue uuid, members jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_assignment_members"($1, $2) $$;
revoke execute on function "api"."set_assignment_members"(uuid, jsonb) from public, anon;
grant execute on function "api"."set_assignment_members"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."delete_assignment_queue"(queue uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_assignment_queue"($1) $$;
revoke execute on function "api"."delete_assignment_queue"(uuid) from public, anon;
grant execute on function "api"."delete_assignment_queue"(uuid) to authenticated, service_role;

create or replace function "api"."list_assignment_queues"(tenant uuid, subject_type text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_assignment_queues"($1, $2) $$;
revoke execute on function "api"."list_assignment_queues"(uuid, text) from public, anon;
grant execute on function "api"."list_assignment_queues"(uuid, text) to authenticated, service_role;

create or replace function "api"."assign_subject"(tenant uuid, subject_type text, subject_id text, subject jsonb default '{}'::jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."assign_subject"($1, $2, $3, $4) $$;
revoke execute on function "api"."assign_subject"(uuid, text, text, jsonb) from public, anon;
grant execute on function "api"."assign_subject"(uuid, text, text, jsonb) to authenticated, service_role;

create or replace function "api"."assignment_history"(tenant uuid, subject_type text, subject_id text, max_count integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."assignment_history"($1, $2, $3, $4) $$;
revoke execute on function "api"."assignment_history"(uuid, text, text, integer) from public, anon;
grant execute on function "api"."assignment_history"(uuid, text, text, integer) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_134_assignment.sql
-- better-supabase module: assignment
-- @bsb-block-data assignment
-- @bsb-hash sha256:336c65d0cac5c9c18ec22385c79dea4ed6a56ebaee602d9ffd157ca812e472aa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('assignment', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_134_assignment.sql
-- better-supabase module: assignment
-- @bsb-block assignment@1 managed
-- @bsb-hash sha256:1e6dff4e36a99262f3cfdc02e14c0c96fcbfd2efd581459ba05e138893a8b0b2
-- Queues of members that pick an owner for new leads, deals or tickets: round robin, weighted, fewest open items or a record field, within a territory written as rule conditions, skipping members on leave, outside hours or at a daily or weekly cap, with a log of every pick.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Assignment: queues of members that pick an owner for new records, by
-- round robin, weight, open workload or a record field, within a territory of
-- rule conditions, skipping members on leave, outside hours or at a cap.
-- better_supabase.assignment_queues is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."assignment_queues" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."assignment_queues" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."assignment_queues" add column if not exists "name" text constraint bsb_assignment_queues_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."assignment_queues" add column if not exists "subject_type" text constraint bsb_assignment_queues_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."assignment_queues" add column if not exists "strategy" text not null default 'round_robin' constraint bsb_assignment_queues_strategy_check check ("strategy" in ('round_robin', 'weighted', 'load', 'field'));
alter table "better_supabase"."assignment_queues" add column if not exists "conditions" jsonb constraint bsb_assignment_queues_conditions_check check ("conditions" is null or jsonb_typeof("conditions") = 'object');
alter table "better_supabase"."assignment_queues" add column if not exists "field" text constraint bsb_assignment_queues_field_check check ("field" is null or "field" ~ '^[a-z_][a-z0-9_]{0,62}$');
alter table "better_supabase"."assignment_queues" add column if not exists "daily_cap" integer constraint bsb_assignment_queues_daily_cap_check check ("daily_cap" is null or "daily_cap" > 0);
alter table "better_supabase"."assignment_queues" add column if not exists "weekly_cap" integer constraint bsb_assignment_queues_weekly_cap_check check ("weekly_cap" is null or "weekly_cap" > 0);
alter table "better_supabase"."assignment_queues" add column if not exists "hours" jsonb constraint bsb_assignment_queues_hours_check check ("hours" is null or jsonb_typeof("hours") = 'object');
alter table "better_supabase"."assignment_queues" add column if not exists "rank" integer not null default 0;
alter table "better_supabase"."assignment_queues" add column if not exists "enabled" boolean not null default true;
alter table "better_supabase"."assignment_queues" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."assignment_queues" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "assignment_queues_id_idx" on "better_supabase"."assignment_queues" ("id");
create index if not exists assignment_queues_order_idx on "better_supabase"."assignment_queues" ("tenant_id", "subject_type", "rank") where "enabled";
alter table "better_supabase"."assignment_queues" enable row level security;
grant select on "better_supabase"."assignment_queues" to authenticated;
grant all on "better_supabase"."assignment_queues" to service_role;
-- better_supabase.assignment_queue_members is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."assignment_queue_members" add column if not exists "queue_id" uuid references "better_supabase"."assignment_queues" ("id") on delete cascade;
alter table "better_supabase"."assignment_queue_members" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."assignment_queue_members" add column if not exists "user_id" uuid references auth.users (id) on delete cascade;
alter table "better_supabase"."assignment_queue_members" add column if not exists "weight" integer not null default 1 constraint bsb_assignment_queue_members_weight_check check ("weight" >= 1 and "weight" <= 100);
alter table "better_supabase"."assignment_queue_members" add column if not exists "active" boolean not null default true;
alter table "better_supabase"."assignment_queue_members" add column if not exists "credit" bigint not null default 0;
alter table "better_supabase"."assignment_queue_members" add column if not exists "assigned_count" integer not null default 0;
alter table "better_supabase"."assignment_queue_members" add column if not exists "last_assigned_at" timestamptz;
create unique index if not exists "bsb_assignment_queue_members_user_key" on "better_supabase"."assignment_queue_members" ("queue_id", "user_id");
create index if not exists assignment_queue_members_user_idx on "better_supabase"."assignment_queue_members" ("user_id");
alter table "better_supabase"."assignment_queue_members" enable row level security;
grant select on "better_supabase"."assignment_queue_members" to authenticated;
grant all on "better_supabase"."assignment_queue_members" to service_role;
-- better_supabase.assignments is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."assignments" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."assignments" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."assignments" add column if not exists "queue_id" uuid references "better_supabase"."assignment_queues" ("id") on delete set null;
alter table "better_supabase"."assignments" add column if not exists "subject_type" text;
alter table "better_supabase"."assignments" add column if not exists "subject_id" text;
alter table "better_supabase"."assignments" add column if not exists "user_id" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."assignments" add column if not exists "assigned_at" timestamptz not null default now();
create index if not exists "assignments_id_idx" on "better_supabase"."assignments" ("id");
create index if not exists assignments_subject_idx on "better_supabase"."assignments" ("tenant_id", "subject_type", "subject_id", "assigned_at" desc);
create index if not exists assignments_queue_idx on "better_supabase"."assignments" ("queue_id") where "queue_id" is not null;
create index if not exists assignments_user_idx on "better_supabase"."assignments" ("user_id") where "user_id" is not null;
alter table "better_supabase"."assignments" enable row level security;
grant select on "better_supabase"."assignments" to authenticated;
grant all on "better_supabase"."assignments" to service_role;
create policy bsb_assignment_queues_select on "better_supabase"."assignment_queues"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));
create policy bsb_assignment_queue_members_select on "better_supabase"."assignment_queue_members"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));
create policy bsb_assignments_select on "better_supabase"."assignments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));

-- The open items a user holds in a record type, or null when the type has no
-- open items to count (the tasks block's tasks, or a type under
-- blocks.assignment.on). Only definer code calls it.
create or replace function "better_supabase"."assignment_open_load"(tenant uuid, subject_type text, member uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select null::bigint
$$;
revoke execute on function "better_supabase"."assignment_open_load"(uuid, text, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."assignment_open_load"(uuid, text, uuid) to service_role;

-- Whether a queue may give a user a record now: not on approved leave today,
-- inside the queue's working hours, and under its daily and weekly caps.
-- Only definer code calls it.
create or replace function "better_supabase"."assignment_available"(tenant uuid, queue uuid, member uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_queue "better_supabase"."assignment_queues";
  v_hours jsonb;
  v_zone text := 'UTC';
  v_local timestamp;
  v_today date;
begin
  select * into v_queue from "better_supabase"."assignment_queues" x where x."id" = assignment_available.queue;
  v_hours := v_queue."hours";
  if v_hours is not null then
    v_zone := coalesce(v_hours ->> 'timeZone', 'UTC');
  end if;
  v_local := now() at time zone v_zone;
  v_today := v_local::date;
  if false then
    return false;
  end if;
  if v_hours is not null and not (
    extract(isodow from v_local)::integer in (select d::integer from jsonb_array_elements_text(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) d)
    and v_local::time >= (v_hours ->> 'start')::time and v_local::time < (v_hours ->> 'end')::time
  ) then
    return false;
  end if;
  if v_queue."daily_cap" is not null and (select count(*) from "better_supabase"."assignments" y where y."queue_id" = v_queue."id" and y."user_id" = assignment_available.member and y."assigned_at" >= (date_trunc('day', v_local) at time zone v_zone)) >= v_queue."daily_cap" then
    return false;
  end if;
  if v_queue."weekly_cap" is not null and (select count(*) from "better_supabase"."assignments" y where y."queue_id" = v_queue."id" and y."user_id" = assignment_available.member and y."assigned_at" >= (date_trunc('week', v_local) at time zone v_zone)) >= v_queue."weekly_cap" then
    return false;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."assignment_available"(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."assignment_available"(uuid, uuid, uuid) to service_role;

-- Creates or changes a queue: queue is { id?, name, subjectType, strategy?,
-- conditions?, field?, dailyCap?, weeklyCap?, hours?, rank?, enabled? }.
-- conditions, the queue's territory, is a FilterQuery over the subject type's
-- rule fields; null matches every record. strategy is round_robin, weighted,
-- load (the member with the fewest open items) or field (the user in the
-- record's field named by field). hours is { timeZone, start, end, days }:
-- outside them no one is picked. dailyCap and weeklyCap limit the records a
-- member takes per local day and ISO week.
create or replace function "better_supabase"."upsert_assignment_queue"(tenant uuid, queue jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_old "better_supabase"."assignment_queues";
  v_row "better_supabase"."assignment_queues";
  v_type text;
  v_conditions jsonb;
  v_fields jsonb;
  v_strategy text;
  v_field text;
  v_hours jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_assignment_queue.tenant, 'assignment.manage'), false) then
    raise exception 'You need assignment.manage to change assignment queues' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  if jsonb_typeof(queue) is distinct from 'object' then
    raise exception 'queue must be an object' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_id := nullif(queue ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."assignment_queues" x
    where x."id" = v_id and x."tenant_id" = upsert_assignment_queue.tenant for update;
    if v_old."id" is null then
      raise exception 'No assignment queue in this organization has this id' using errcode = 'P0002', hint = 'ASSIGNMENT_NOT_FOUND';
    end if;
  end if;
  v_type := coalesce(queue ->> 'subjectType', v_old."subject_type");
  if v_type is null or v_type !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'A queue needs a subject type' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_conditions := case when queue ? 'conditions' then nullif(queue -> 'conditions', 'null'::jsonb) else v_old."conditions" end;
  if v_conditions is not null then
    v_fields := "better_supabase"."rule_field_map"(v_type);
    if v_fields = '{}'::jsonb then
      raise exception 'No rule fields for this subject type; sync them first' using errcode = '22023', hint = 'ASSIGNMENT_FIELDS_MISSING';
    end if;
    perform "better_supabase"."rule_check"(v_conditions, v_fields, 1);
  end if;
  v_strategy := coalesce(queue ->> 'strategy', v_old."strategy"::text, 'round_robin');
  v_field := case when queue ? 'field' then nullif(queue ->> 'field', '') else v_old."field" end;
  if v_strategy = 'field' and v_field is null then
    raise exception 'A field queue needs the field that holds the assignee' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_hours := case when queue ? 'hours' then nullif(queue -> 'hours', 'null'::jsonb) else v_old."hours" end;
  if v_hours is not null and (
    jsonb_typeof(v_hours) <> 'object'
    or coalesce(v_hours ->> 'start', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    or coalesce(v_hours ->> 'end', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    or (v_hours ->> 'end') <= (v_hours ->> 'start')
    or not exists (select 1 from pg_catalog.pg_timezone_names z where z.name = coalesce(v_hours ->> 'timeZone', 'UTC'))
    or jsonb_typeof(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) <> 'array'
    or exists (
      select 1 from jsonb_array_elements(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) d
      where jsonb_typeof(d) <> 'number' or d::text !~ '^[1-7]$'
    )
  ) then
    raise exception 'hours are { timeZone, start: HH:MM, end: HH:MM, days: ISO weekdays 1 to 7 }' using errcode = '22023', hint = 'ASSIGNMENT_HOURS_INVALID';
  end if;
  if v_strategy = 'load' and "better_supabase"."assignment_open_load"(upsert_assignment_queue.tenant, v_type, '00000000-0000-0000-0000-000000000000'::uuid) is null then
    raise exception 'this record type has no open items to count; list it under blocks.assignment.on' using errcode = '22023', hint = 'ASSIGNMENT_LOAD_UNSUPPORTED';
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."assignment_queues" ("tenant_id", "name", "subject_type", "strategy", "conditions", "field", "daily_cap", "weekly_cap", "hours", "rank", "enabled")
    values (upsert_assignment_queue.tenant, trim(queue ->> 'name'), v_type, better_supabase.as_column_type(v_strategy, (null::"better_supabase"."assignment_queues")."strategy"),
      v_conditions, v_field, (queue ->> 'dailyCap')::integer, (queue ->> 'weeklyCap')::integer, v_hours, coalesce((queue ->> 'rank')::integer, 0), coalesce((queue ->> 'enabled')::boolean, true))
    returning * into v_row;
  else
    update "better_supabase"."assignment_queues" x set
      "name" = coalesce(trim(queue ->> 'name'), x."name"),
      "subject_type" = v_type,
      "strategy" = better_supabase.as_column_type(v_strategy, (null::"better_supabase"."assignment_queues")."strategy"),
      "conditions" = v_conditions,
      "field" = v_field,
      "daily_cap" = case when queue ? 'dailyCap' then (queue ->> 'dailyCap')::integer else x."daily_cap" end,
      "weekly_cap" = case when queue ? 'weeklyCap' then (queue ->> 'weeklyCap')::integer else x."weekly_cap" end,
      "hours" = v_hours,
      "rank" = coalesce((queue ->> 'rank')::integer, x."rank"),
      "enabled" = coalesce((queue ->> 'enabled')::boolean, x."enabled"),
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'subjectType', v_row."subject_type", 'strategy', v_row."strategy"::text, 'conditions', v_row."conditions", 'field', v_row."field", 'dailyCap', v_row."daily_cap", 'weeklyCap', v_row."weekly_cap", 'hours', v_row."hours", 'rank', v_row."rank", 'enabled', v_row."enabled", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', null) order by z."user_id")
      from "better_supabase"."assignment_queue_members" z where z."queue_id" = v_row."id"
    ), '[]'::jsonb));
exception
  when unique_violation then
    raise exception 'Another assignment queue in this organization has this name' using errcode = '23505', hint = 'ASSIGNMENT_NAME_TAKEN';
  when check_violation or not_null_violation then
    raise exception 'A queue needs a name of at most 200 characters, a strategy of round_robin, weighted, load or field, and positive caps' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_assignment_queue"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_assignment_queue"(uuid, jsonb) to authenticated, service_role;

-- Replaces a queue's members: members is [{ userId, weight?, active?,
-- capacity? }], each a member of the queue's organization. capacity is the
-- most open items the member holds; 0 only watches. Members who stay keep their place in
-- the rotation.
create or replace function "better_supabase"."set_assignment_members"(queue uuid, members jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_queue "better_supabase"."assignment_queues";
  v_item jsonb;
  v_users uuid[] := '{}';
  v_user uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_queue from "better_supabase"."assignment_queues" x where x."id" = set_assignment_members.queue for update;
  if v_queue."id" is null or not coalesce(better_supabase.can('tenant', v_queue."tenant_id", 'assignment.manage'), false) then
    raise exception 'No assignment queue you can manage has this id' using errcode = 'P0002', hint = 'ASSIGNMENT_NOT_FOUND';
  end if;
  if jsonb_typeof(members) is distinct from 'array' or jsonb_array_length(members) > 200 then
    raise exception 'members must be an array of at most 200 entries' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  for v_item in select x.value from jsonb_array_elements(members) x loop
    v_user := nullif(v_item ->> 'userId', '')::uuid;
    if v_user is null or not exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = v_queue."tenant_id" and mm."user_id" = v_user and mm."disabled_at" is null) then
      raise exception 'Every member must be a member of the queue''s organization' using errcode = '22023', hint = 'ASSIGNMENT_MEMBER_INVALID';
    end if;
    v_users := v_users || v_user;
    insert into "better_supabase"."assignment_queue_members" ("queue_id", "tenant_id", "user_id", "weight", "active")
    values (v_queue."id", v_queue."tenant_id", v_user, coalesce((v_item ->> 'weight')::integer, 1), coalesce((v_item ->> 'active')::boolean, true))
    on conflict ("queue_id", "user_id") do update set
      "weight" = excluded."weight",
      "active" = excluded."active";
  end loop;
  delete from "better_supabase"."assignment_queue_members" z where z."queue_id" = v_queue."id" and not (z."user_id" = any (v_users));
  return jsonb_build_object('id', v_queue."id", 'organizationId', v_queue."tenant_id", 'name', v_queue."name", 'subjectType', v_queue."subject_type", 'strategy', v_queue."strategy"::text, 'conditions', v_queue."conditions", 'field', v_queue."field", 'dailyCap', v_queue."daily_cap", 'weeklyCap', v_queue."weekly_cap", 'hours', v_queue."hours", 'rank', v_queue."rank", 'enabled', v_queue."enabled", 'createdAt', v_queue."created_at", 'updatedAt', v_queue."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', null) order by z."user_id")
      from "better_supabase"."assignment_queue_members" z where z."queue_id" = v_queue."id"
    ), '[]'::jsonb));
exception when check_violation then
  raise exception 'A member''s weight is between 1 and 100 and a capacity at least 0' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
end;
$$;
revoke execute on function "better_supabase"."set_assignment_members"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_assignment_members"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."delete_assignment_queue"(queue uuid)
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
  select x."tenant_id" into v_tenant from "better_supabase"."assignment_queues" x where x."id" = delete_assignment_queue.queue;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'assignment.read'), false)) then
    return false;
  end if;
  if not coalesce(better_supabase.can('tenant', v_tenant, 'assignment.manage'), false) then
    raise exception 'You need assignment.manage to remove an assignment queue' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  delete from "better_supabase"."assignment_queues" x where x."id" = delete_assignment_queue.queue;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_assignment_queue"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_assignment_queue"(uuid) to authenticated, service_role;

-- The organization's queues, optionally of one subject type, in the order
-- assign tries them, with their members.
create or replace function "better_supabase"."list_assignment_queues"(tenant uuid, subject_type text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_assignment_queues.tenant, 'assignment.read'), false) then
    raise exception 'You need assignment.read to list assignment queues' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'subjectType', x."subject_type", 'strategy', x."strategy"::text, 'conditions', x."conditions", 'field', x."field", 'dailyCap', x."daily_cap", 'weeklyCap', x."weekly_cap", 'hours', x."hours", 'rank', x."rank", 'enabled', x."enabled", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', null) order by z."user_id")
      from "better_supabase"."assignment_queue_members" z where z."queue_id" = x."id"
    ), '[]'::jsonb)) order by x."subject_type", x."rank", x."name")
    from "better_supabase"."assignment_queues" x
    where x."tenant_id" = list_assignment_queues.tenant
      and (list_assignment_queues.subject_type is null or x."subject_type" = list_assignment_queues.subject_type)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_assignment_queues"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_assignment_queues"(uuid, text) to authenticated, service_role;

-- Picks an owner for a record: the first enabled queue of the subject type,
-- by rank, whose conditions match subject (the record's fields, keyed as the
-- rule fields' columns) and that has an available member: one not on approved
-- leave today, inside the queue's hours and under its caps. round_robin picks
-- the member assigned longest ago; weighted spreads records by weight
-- (smooth weighted round robin); load picks the member with the fewest open
-- items; field picks the user the record's field names. A queue without an
-- available member passes the record to the next queue. Returns
-- { queueId, userId, strategy }, or null when no queue picks. The app writes
-- the owner; this logs the pick.
create or replace function "better_supabase"."assign_subject"(tenant uuid, subject_type text, subject_id text, subject jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_queue "better_supabase"."assignment_queues";
  v_fields jsonb;
  v_user uuid;
  v_total bigint;
  v_log uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', assign_subject.tenant, 'assignment.assign'), false)) then
    raise exception 'You need assignment.assign to assign records' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  if subject_id is null or length(subject_id) > 200 then
    raise exception 'subject_id must be at most 200 characters' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_fields := "better_supabase"."rule_field_map"(assign_subject.subject_type);
  for v_queue in
    select * from "better_supabase"."assignment_queues" x
    where x."tenant_id" = assign_subject.tenant and x."subject_type" = assign_subject.subject_type and x."enabled"
    order by x."rank", x."name"
  loop
    if v_queue."conditions" is not null
      and not "better_supabase"."rule_matches"(v_queue."conditions", coalesce(assign_subject.subject, '{}'::jsonb), v_fields, 'UTC', now()) then
      continue;
    end if;
    perform 1 from "better_supabase"."assignment_queues" x where x."id" = v_queue."id" for update;
    v_user := null;
    if v_queue."strategy"::text = 'field' then
      v_user := case when coalesce(assign_subject.subject ->> v_queue."field", '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        then (assign_subject.subject ->> v_queue."field")::uuid end;
      if v_user is null or not (exists (select 1 from "better_supabase"."memberships" mf where mf."organization_id" = v_queue."tenant_id" and mf."user_id" = v_user and mf."disabled_at" is null)) or not "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", v_user) then
        continue;
      end if;
    elsif v_queue."strategy"::text = 'load' then
      select z."user_id" into v_user from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" ml where ml."organization_id" = v_queue."tenant_id" and ml."user_id" = z."user_id" and ml."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id")
      order by "better_supabase"."assignment_open_load"(v_queue."tenant_id", v_queue."subject_type", z."user_id"), z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      if v_user is null then
        continue;
      end if;
    elsif v_queue."strategy"::text = 'weighted' then
      select coalesce(sum(z."weight"), 0) into v_total from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."organization_id" = v_queue."tenant_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id");
      if v_total = 0 then
        continue;
      end if;
      update "better_supabase"."assignment_queue_members" z set "credit" = z."credit" + z."weight"
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."organization_id" = v_queue."tenant_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id");
      select z."user_id" into v_user from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."organization_id" = v_queue."tenant_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id")
      order by z."credit" desc, z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      update "better_supabase"."assignment_queue_members" z set "credit" = z."credit" - v_total
      where z."queue_id" = v_queue."id" and z."user_id" = v_user;
    else
      select z."user_id" into v_user from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mr where mr."organization_id" = v_queue."tenant_id" and mr."user_id" = z."user_id" and mr."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."tenant_id", v_queue."id", z."user_id")
      order by z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      if v_user is null then
        continue;
      end if;
    end if;
    update "better_supabase"."assignment_queue_members" z set "last_assigned_at" = clock_timestamp(), "assigned_count" = z."assigned_count" + 1
    where z."queue_id" = v_queue."id" and z."user_id" = v_user;
    insert into "better_supabase"."assignments" ("tenant_id", "queue_id", "subject_type", "subject_id", "user_id")
    values (v_queue."tenant_id", v_queue."id", v_queue."subject_type", assign_subject.subject_id, v_user)
    returning "id" into v_log;
    null;
    return jsonb_build_object('queueId', v_queue."id", 'userId', v_user, 'strategy', v_queue."strategy"::text);
  end loop;
  return null;
end;
$$;
revoke execute on function "better_supabase"."assign_subject"(uuid, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."assign_subject"(uuid, text, text, jsonb) to authenticated, service_role;

-- The picks for a record, newest first: { queueId, userId, assignedAt }.
create or replace function "better_supabase"."assignment_history"(tenant uuid, subject_type text, subject_id text, max_count integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', assignment_history.tenant, 'assignment.read'), false) then
    raise exception 'You need assignment.read to read assignments' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('queueId', y."queue_id", 'userId', y."user_id", 'assignedAt', y."assigned_at") order by y."assigned_at" desc, y."id")
    from (
      select x.* from "better_supabase"."assignments" x
      where x."tenant_id" = assignment_history.tenant and x."subject_type" = assignment_history.subject_type
        and x."subject_id" = assignment_history.subject_id
      order by x."assigned_at" desc, x."id"
      limit least(greatest(coalesce(assignment_history.max_count, 20), 1), 200)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."assignment_history"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."assignment_history"(uuid, text, text, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."assignment_queues" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."assignment_queues" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."assignment_queues" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."assignment_queues" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."assignment_queue_members" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."assignment_queue_members" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."assignment_queue_members" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."assignment_queue_members" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."assignments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."assignments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."assignments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."assignments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index if not exists "assignment_queue_members_tenant_idx" on "better_supabase"."assignment_queue_members" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."assignment_queues"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What assignment declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_assignment"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"assignment","level":4,"operations":{"read":"assignment.read","manage":"assignment.manage","assign":"assignment.assign"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_assignment"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_assignment"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_134_assignment.sql
-- better-supabase module: assignment
-- @bsb-block-data assignment
-- @bsb-hash sha256:336c65d0cac5c9c18ec22385c79dea4ed6a56ebaee602d9ffd157ca812e472aa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('assignment', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_134_assignment.sql
-- better-supabase module: assignment
-- @bsb-block assignment@1 managed
-- @bsb-hash sha256:2b86e19cb0ed3a82c923cc0f7262310bd3b8d8ca0af0e24f6cc292990238aa56
-- Queues of members that pick an owner for new leads, deals or tickets: round robin, weighted, fewest open items or a record field, within a territory written as rule conditions, skipping members on leave, outside hours or at a daily or weekly cap, with a log of every pick.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Assignment: queues of members that pick an owner for new records, by
-- round robin, weight, open workload or a record field, within a territory of
-- rule conditions, skipping members on leave, outside hours or at a cap.
create table "better_supabase"."assignment_queues" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "name" text not null constraint bsb_assignment_queues_name_check check (length("name") >= 1 and length("name") <= 200),
  "subject_type" text not null constraint bsb_assignment_queues_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "strategy" text not null default 'round_robin' constraint bsb_assignment_queues_strategy_check check ("strategy" in ('round_robin', 'weighted', 'load', 'field')),
  "conditions" jsonb constraint bsb_assignment_queues_conditions_check check ("conditions" is null or jsonb_typeof("conditions") = 'object'),
  "field" text constraint bsb_assignment_queues_field_check check ("field" is null or "field" ~ '^[a-z_][a-z0-9_]{0,62}$'),
  "daily_cap" integer constraint bsb_assignment_queues_daily_cap_check check ("daily_cap" is null or "daily_cap" > 0),
  "weekly_cap" integer constraint bsb_assignment_queues_weekly_cap_check check ("weekly_cap" is null or "weekly_cap" > 0),
  "hours" jsonb constraint bsb_assignment_queues_hours_check check ("hours" is null or jsonb_typeof("hours") = 'object'),
  "rank" integer not null default 0,
  "enabled" boolean not null default true,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "name")
);
create index assignment_queues_order_idx on "better_supabase"."assignment_queues" ("org_id", "subject_type", "rank") where "enabled";
alter table "better_supabase"."assignment_queues" enable row level security;
revoke all on "better_supabase"."assignment_queues" from public, anon, authenticated;
grant select on "better_supabase"."assignment_queues" to authenticated;
grant all on "better_supabase"."assignment_queues" to service_role;
create table "better_supabase"."assignment_queue_members" (
  "queue_id" uuid not null references "better_supabase"."assignment_queues" ("id") on delete cascade,
  "org_id" uuid not null,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "weight" integer not null default 1 constraint bsb_assignment_queue_members_weight_check check ("weight" >= 1 and "weight" <= 100),
  "active" boolean not null default true,
  "credit" bigint not null default 0,
  "assigned_count" integer not null default 0,
  "last_assigned_at" timestamptz,
  primary key ("queue_id", "user_id")
);
create index assignment_queue_members_user_idx on "better_supabase"."assignment_queue_members" ("user_id");
alter table "better_supabase"."assignment_queue_members" add column "capacity" integer constraint bsb_assignment_queue_members_capacity_check check ("capacity" is null or "capacity" >= 0);
alter table "better_supabase"."assignment_queue_members" enable row level security;
revoke all on "better_supabase"."assignment_queue_members" from public, anon, authenticated;
grant select on "better_supabase"."assignment_queue_members" to authenticated;
grant all on "better_supabase"."assignment_queue_members" to service_role;
create table "better_supabase"."assignments" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "queue_id" uuid references "better_supabase"."assignment_queues" ("id") on delete set null,
  "subject_type" text not null,
  "subject_id" text not null,
  "user_id" uuid references auth.users (id) on delete set null,
  "assigned_at" timestamptz not null default now()
);
create index assignments_subject_idx on "better_supabase"."assignments" ("org_id", "subject_type", "subject_id", "assigned_at" desc);
create index assignments_queue_idx on "better_supabase"."assignments" ("queue_id") where "queue_id" is not null;
create index assignments_user_idx on "better_supabase"."assignments" ("user_id") where "user_id" is not null;
alter table "better_supabase"."assignments" enable row level security;
revoke all on "better_supabase"."assignments" from public, anon, authenticated;
grant select on "better_supabase"."assignments" to authenticated;
grant all on "better_supabase"."assignments" to service_role;
create policy bsb_assignment_queues_read on "better_supabase"."assignment_queues"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));
create policy bsb_assignment_queue_members_read on "better_supabase"."assignment_queue_members"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));
create policy bsb_assignments_read on "better_supabase"."assignments"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))));

-- The open items a user holds in a record type, or null when the type has no
-- open items to count (the tasks block's tasks, or a type under
-- blocks.assignment.on). Only definer code calls it.
create or replace function "better_supabase"."assignment_open_load"(tenant uuid, subject_type text, member uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select null::bigint
$$;
revoke execute on function "better_supabase"."assignment_open_load"(uuid, text, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."assignment_open_load"(uuid, text, uuid) to service_role;

-- Whether a queue may give a user a record now: not on approved leave today,
-- inside the queue's working hours, and under its daily and weekly caps.
-- Only definer code calls it.
create or replace function "better_supabase"."assignment_available"(tenant uuid, queue uuid, member uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_queue "better_supabase"."assignment_queues";
  v_hours jsonb;
  v_zone text := 'UTC';
  v_local timestamp;
  v_today date;
begin
  select * into v_queue from "better_supabase"."assignment_queues" x where x."id" = assignment_available.queue;
  v_hours := v_queue."hours";
  if v_hours is not null then
    v_zone := coalesce(v_hours ->> 'timeZone', 'UTC');
  end if;
  v_local := now() at time zone v_zone;
  v_today := v_local::date;
  if false then
    return false;
  end if;
  if exists (
    select 1 from "better_supabase"."assignment_queue_members" z
    where z."queue_id" = assignment_available.queue and z."user_id" = assignment_available.member
      and z."capacity" is not null
      and (z."capacity" = 0 or coalesce("better_supabase"."assignment_open_load"(assignment_available.tenant, v_queue."subject_type", assignment_available.member), 0) >= z."capacity")
  ) then
    return false;
  end if;
  if v_hours is not null and not (
    extract(isodow from v_local)::integer in (select d::integer from jsonb_array_elements_text(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) d)
    and v_local::time >= (v_hours ->> 'start')::time and v_local::time < (v_hours ->> 'end')::time
  ) then
    return false;
  end if;
  if v_queue."daily_cap" is not null and (select count(*) from "better_supabase"."assignments" y where y."queue_id" = v_queue."id" and y."user_id" = assignment_available.member and y."assigned_at" >= (date_trunc('day', v_local) at time zone v_zone)) >= v_queue."daily_cap" then
    return false;
  end if;
  if v_queue."weekly_cap" is not null and (select count(*) from "better_supabase"."assignments" y where y."queue_id" = v_queue."id" and y."user_id" = assignment_available.member and y."assigned_at" >= (date_trunc('week', v_local) at time zone v_zone)) >= v_queue."weekly_cap" then
    return false;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."assignment_available"(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."assignment_available"(uuid, uuid, uuid) to service_role;

-- Creates or changes a queue: queue is { id?, name, subjectType, strategy?,
-- conditions?, field?, dailyCap?, weeklyCap?, hours?, rank?, enabled? }.
-- conditions, the queue's territory, is a FilterQuery over the subject type's
-- rule fields; null matches every record. strategy is round_robin, weighted,
-- load (the member with the fewest open items) or field (the user in the
-- record's field named by field). hours is { timeZone, start, end, days }:
-- outside them no one is picked. dailyCap and weeklyCap limit the records a
-- member takes per local day and ISO week.
create or replace function "better_supabase"."upsert_assignment_queue"(tenant uuid, queue jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_old "better_supabase"."assignment_queues";
  v_row "better_supabase"."assignment_queues";
  v_type text;
  v_conditions jsonb;
  v_fields jsonb;
  v_strategy text;
  v_field text;
  v_hours jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_assignment_queue.tenant, 'assignment.manage'), false) then
    raise exception 'You need assignment.manage to change assignment queues' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  if jsonb_typeof(queue) is distinct from 'object' then
    raise exception 'queue must be an object' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_id := nullif(queue ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."assignment_queues" x
    where x."id" = v_id and x."org_id" = upsert_assignment_queue.tenant for update;
    if v_old."id" is null then
      raise exception 'No assignment queue in this organization has this id' using errcode = 'P0002', hint = 'ASSIGNMENT_NOT_FOUND';
    end if;
  end if;
  v_type := coalesce(queue ->> 'subjectType', v_old."subject_type");
  if v_type is null or v_type !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'A queue needs a subject type' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_conditions := case when queue ? 'conditions' then nullif(queue -> 'conditions', 'null'::jsonb) else v_old."conditions" end;
  if v_conditions is not null then
    v_fields := "better_supabase"."rule_field_map"(v_type);
    if v_fields = '{}'::jsonb then
      raise exception 'No rule fields for this subject type; sync them first' using errcode = '22023', hint = 'ASSIGNMENT_FIELDS_MISSING';
    end if;
    perform "better_supabase"."rule_check"(v_conditions, v_fields, 1);
  end if;
  v_strategy := coalesce(queue ->> 'strategy', v_old."strategy"::text, 'round_robin');
  v_field := case when queue ? 'field' then nullif(queue ->> 'field', '') else v_old."field" end;
  if v_strategy = 'field' and v_field is null then
    raise exception 'A field queue needs the field that holds the assignee' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_hours := case when queue ? 'hours' then nullif(queue -> 'hours', 'null'::jsonb) else v_old."hours" end;
  if v_hours is not null and (
    jsonb_typeof(v_hours) <> 'object'
    or coalesce(v_hours ->> 'start', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    or coalesce(v_hours ->> 'end', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    or (v_hours ->> 'end') <= (v_hours ->> 'start')
    or not exists (select 1 from pg_catalog.pg_timezone_names z where z.name = coalesce(v_hours ->> 'timeZone', 'UTC'))
    or jsonb_typeof(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) <> 'array'
    or exists (
      select 1 from jsonb_array_elements(coalesce(v_hours -> 'days', '[1,2,3,4,5]'::jsonb)) d
      where jsonb_typeof(d) <> 'number' or d::text !~ '^[1-7]$'
    )
  ) then
    raise exception 'hours are { timeZone, start: HH:MM, end: HH:MM, days: ISO weekdays 1 to 7 }' using errcode = '22023', hint = 'ASSIGNMENT_HOURS_INVALID';
  end if;
  if v_strategy = 'load' and "better_supabase"."assignment_open_load"(upsert_assignment_queue.tenant, v_type, '00000000-0000-0000-0000-000000000000'::uuid) is null then
    raise exception 'this record type has no open items to count; list it under blocks.assignment.on' using errcode = '22023', hint = 'ASSIGNMENT_LOAD_UNSUPPORTED';
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."assignment_queues" ("org_id", "name", "subject_type", "strategy", "conditions", "field", "daily_cap", "weekly_cap", "hours", "rank", "enabled")
    values (upsert_assignment_queue.tenant, trim(queue ->> 'name'), v_type, v_strategy,
      v_conditions, v_field, (queue ->> 'dailyCap')::integer, (queue ->> 'weeklyCap')::integer, v_hours, coalesce((queue ->> 'rank')::integer, 0), coalesce((queue ->> 'enabled')::boolean, true))
    returning * into v_row;
  else
    update "better_supabase"."assignment_queues" x set
      "name" = coalesce(trim(queue ->> 'name'), x."name"),
      "subject_type" = v_type,
      "strategy" = v_strategy,
      "conditions" = v_conditions,
      "field" = v_field,
      "daily_cap" = case when queue ? 'dailyCap' then (queue ->> 'dailyCap')::integer else x."daily_cap" end,
      "weekly_cap" = case when queue ? 'weeklyCap' then (queue ->> 'weeklyCap')::integer else x."weekly_cap" end,
      "hours" = v_hours,
      "rank" = coalesce((queue ->> 'rank')::integer, x."rank"),
      "enabled" = coalesce((queue ->> 'enabled')::boolean, x."enabled"),
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'name', v_row."name", 'subjectType', v_row."subject_type", 'strategy', v_row."strategy"::text, 'conditions', v_row."conditions", 'field', v_row."field", 'dailyCap', v_row."daily_cap", 'weeklyCap', v_row."weekly_cap", 'hours', v_row."hours", 'rank', v_row."rank", 'enabled', v_row."enabled", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', z."capacity") order by z."user_id")
      from "better_supabase"."assignment_queue_members" z where z."queue_id" = v_row."id"
    ), '[]'::jsonb));
exception
  when unique_violation then
    raise exception 'Another assignment queue in this organization has this name' using errcode = '23505', hint = 'ASSIGNMENT_NAME_TAKEN';
  when check_violation or not_null_violation then
    raise exception 'A queue needs a name of at most 200 characters, a strategy of round_robin, weighted, load or field, and positive caps' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_assignment_queue"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_assignment_queue"(uuid, jsonb) to authenticated, service_role;

-- Replaces a queue's members: members is [{ userId, weight?, active?,
-- capacity? }], each a member of the queue's organization. capacity is the
-- most open items the member holds; 0 only watches. Members who stay keep their place in
-- the rotation.
create or replace function "better_supabase"."set_assignment_members"(queue uuid, members jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_queue "better_supabase"."assignment_queues";
  v_item jsonb;
  v_users uuid[] := '{}';
  v_user uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_queue from "better_supabase"."assignment_queues" x where x."id" = set_assignment_members.queue for update;
  if v_queue."id" is null or not coalesce(better_supabase.can('tenant', v_queue."org_id", 'assignment.manage'), false) then
    raise exception 'No assignment queue you can manage has this id' using errcode = 'P0002', hint = 'ASSIGNMENT_NOT_FOUND';
  end if;
  if jsonb_typeof(members) is distinct from 'array' or jsonb_array_length(members) > 200 then
    raise exception 'members must be an array of at most 200 entries' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  for v_item in select x.value from jsonb_array_elements(members) x loop
    v_user := nullif(v_item ->> 'userId', '')::uuid;
    if v_user is null or not exists (select 1 from "better_supabase"."memberships" mm where mm."org_id" = v_queue."org_id" and mm."user_id" = v_user and mm."disabled_at" is null) then
      raise exception 'Every member must be a member of the queue''s organization' using errcode = '22023', hint = 'ASSIGNMENT_MEMBER_INVALID';
    end if;
    v_users := v_users || v_user;
    insert into "better_supabase"."assignment_queue_members" ("queue_id", "org_id", "user_id", "weight", "active", "capacity")
    values (v_queue."id", v_queue."org_id", v_user, coalesce((v_item ->> 'weight')::integer, 1), coalesce((v_item ->> 'active')::boolean, true), (v_item ->> 'capacity')::integer)
    on conflict ("queue_id", "user_id") do update set
      "weight" = excluded."weight",
      "active" = excluded."active",
      "capacity" = excluded."capacity";
  end loop;
  delete from "better_supabase"."assignment_queue_members" z where z."queue_id" = v_queue."id" and not (z."user_id" = any (v_users));
  return jsonb_build_object('id', v_queue."id", 'organizationId', v_queue."org_id", 'name', v_queue."name", 'subjectType', v_queue."subject_type", 'strategy', v_queue."strategy"::text, 'conditions', v_queue."conditions", 'field', v_queue."field", 'dailyCap', v_queue."daily_cap", 'weeklyCap', v_queue."weekly_cap", 'hours', v_queue."hours", 'rank', v_queue."rank", 'enabled', v_queue."enabled", 'createdAt', v_queue."created_at", 'updatedAt', v_queue."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', z."capacity") order by z."user_id")
      from "better_supabase"."assignment_queue_members" z where z."queue_id" = v_queue."id"
    ), '[]'::jsonb));
exception when check_violation then
  raise exception 'A member''s weight is between 1 and 100 and a capacity at least 0' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
end;
$$;
revoke execute on function "better_supabase"."set_assignment_members"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_assignment_members"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."delete_assignment_queue"(queue uuid)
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
  select x."org_id" into v_tenant from "better_supabase"."assignment_queues" x where x."id" = delete_assignment_queue.queue;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'assignment.read'), false)) then
    return false;
  end if;
  if not coalesce(better_supabase.can('tenant', v_tenant, 'assignment.manage'), false) then
    raise exception 'You need assignment.manage to remove an assignment queue' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  delete from "better_supabase"."assignment_queues" x where x."id" = delete_assignment_queue.queue;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_assignment_queue"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_assignment_queue"(uuid) to authenticated, service_role;

-- The organization's queues, optionally of one subject type, in the order
-- assign tries them, with their members.
create or replace function "better_supabase"."list_assignment_queues"(tenant uuid, subject_type text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_assignment_queues.tenant, 'assignment.read'), false) then
    raise exception 'You need assignment.read to list assignment queues' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'subjectType', x."subject_type", 'strategy', x."strategy"::text, 'conditions', x."conditions", 'field', x."field", 'dailyCap', x."daily_cap", 'weeklyCap', x."weekly_cap", 'hours', x."hours", 'rank', x."rank", 'enabled', x."enabled", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'members', coalesce((
      select jsonb_agg(jsonb_build_object('userId', z."user_id", 'weight', z."weight", 'active', z."active", 'assignedCount', z."assigned_count", 'lastAssignedAt', z."last_assigned_at", 'capacity', z."capacity") order by z."user_id")
      from "better_supabase"."assignment_queue_members" z where z."queue_id" = x."id"
    ), '[]'::jsonb)) order by x."subject_type", x."rank", x."name")
    from "better_supabase"."assignment_queues" x
    where x."org_id" = list_assignment_queues.tenant
      and (list_assignment_queues.subject_type is null or x."subject_type" = list_assignment_queues.subject_type)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_assignment_queues"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_assignment_queues"(uuid, text) to authenticated, service_role;

-- Picks an owner for a record: the first enabled queue of the subject type,
-- by rank, whose conditions match subject (the record's fields, keyed as the
-- rule fields' columns) and that has an available member: one not on approved
-- leave today, inside the queue's hours and under its caps. round_robin picks
-- the member assigned longest ago; weighted spreads records by weight
-- (smooth weighted round robin); load picks the member with the fewest open
-- items; field picks the user the record's field names. A queue without an
-- available member passes the record to the next queue. Returns
-- { queueId, userId, strategy }, or null when no queue picks. The app writes
-- the owner; this logs the pick.
create or replace function "better_supabase"."assign_subject"(tenant uuid, subject_type text, subject_id text, subject jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_queue "better_supabase"."assignment_queues";
  v_fields jsonb;
  v_user uuid;
  v_total bigint;
  v_log uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', assign_subject.tenant, 'assignment.assign'), false)) then
    raise exception 'You need assignment.assign to assign records' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  if subject_id is null or length(subject_id) > 200 then
    raise exception 'subject_id must be at most 200 characters' using errcode = '22023', hint = 'ASSIGNMENT_INVALID';
  end if;
  v_fields := "better_supabase"."rule_field_map"(assign_subject.subject_type);
  for v_queue in
    select * from "better_supabase"."assignment_queues" x
    where x."org_id" = assign_subject.tenant and x."subject_type" = assign_subject.subject_type and x."enabled"
    order by x."rank", x."name"
  loop
    if v_queue."conditions" is not null
      and not "better_supabase"."rule_matches"(v_queue."conditions", coalesce(assign_subject.subject, '{}'::jsonb), v_fields, 'UTC', now()) then
      continue;
    end if;
    perform 1 from "better_supabase"."assignment_queues" x where x."id" = v_queue."id" for update;
    v_user := null;
    if v_queue."strategy"::text = 'field' then
      v_user := case when coalesce(assign_subject.subject ->> v_queue."field", '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        then (assign_subject.subject ->> v_queue."field")::uuid end;
      if v_user is null or not (exists (select 1 from "better_supabase"."memberships" mf where mf."org_id" = v_queue."org_id" and mf."user_id" = v_user and mf."disabled_at" is null)) or not "better_supabase"."assignment_available"(v_queue."org_id", v_queue."id", v_user) then
        continue;
      end if;
    elsif v_queue."strategy"::text = 'load' then
      select z."user_id" into v_user from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" ml where ml."org_id" = v_queue."org_id" and ml."user_id" = z."user_id" and ml."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."org_id", v_queue."id", z."user_id")
      order by case when z."capacity" > 0 then "better_supabase"."assignment_open_load"(v_queue."org_id", v_queue."subject_type", z."user_id")::numeric / z."capacity" end nulls last, "better_supabase"."assignment_open_load"(v_queue."org_id", v_queue."subject_type", z."user_id"), z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      if v_user is null then
        continue;
      end if;
    elsif v_queue."strategy"::text = 'weighted' then
      select coalesce(sum(z."weight"), 0) into v_total from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."org_id" = v_queue."org_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."org_id", v_queue."id", z."user_id");
      if v_total = 0 then
        continue;
      end if;
      update "better_supabase"."assignment_queue_members" z set "credit" = z."credit" + z."weight"
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."org_id" = v_queue."org_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."org_id", v_queue."id", z."user_id");
      select z."user_id" into v_user from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mw where mw."org_id" = v_queue."org_id" and mw."user_id" = z."user_id" and mw."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."org_id", v_queue."id", z."user_id")
      order by z."credit" desc, z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      update "better_supabase"."assignment_queue_members" z set "credit" = z."credit" - v_total
      where z."queue_id" = v_queue."id" and z."user_id" = v_user;
    else
      select z."user_id" into v_user from "better_supabase"."assignment_queue_members" z
      where z."queue_id" = v_queue."id" and z."active" and exists (select 1 from "better_supabase"."memberships" mr where mr."org_id" = v_queue."org_id" and mr."user_id" = z."user_id" and mr."disabled_at" is null)
        and "better_supabase"."assignment_available"(v_queue."org_id", v_queue."id", z."user_id")
      order by z."last_assigned_at" nulls first, z."user_id"
      limit 1;
      if v_user is null then
        continue;
      end if;
    end if;
    update "better_supabase"."assignment_queue_members" z set "last_assigned_at" = clock_timestamp(), "assigned_count" = z."assigned_count" + 1
    where z."queue_id" = v_queue."id" and z."user_id" = v_user;
    insert into "better_supabase"."assignments" ("org_id", "queue_id", "subject_type", "subject_id", "user_id")
    values (v_queue."org_id", v_queue."id", v_queue."subject_type", assign_subject.subject_id, v_user)
    returning "id" into v_log;
    null;
    return jsonb_build_object('queueId', v_queue."id", 'userId', v_user, 'strategy', v_queue."strategy"::text);
  end loop;
  return null;
end;
$$;
revoke execute on function "better_supabase"."assign_subject"(uuid, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."assign_subject"(uuid, text, text, jsonb) to authenticated, service_role;

-- The picks for a record, newest first: { queueId, userId, assignedAt }.
create or replace function "better_supabase"."assignment_history"(tenant uuid, subject_type text, subject_id text, max_count integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', assignment_history.tenant, 'assignment.read'), false) then
    raise exception 'You need assignment.read to read assignments' using errcode = '42501', hint = 'ASSIGNMENT_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('queueId', y."queue_id", 'userId', y."user_id", 'assignedAt', y."assigned_at") order by y."assigned_at" desc, y."id")
    from (
      select x.* from "better_supabase"."assignments" x
      where x."org_id" = assignment_history.tenant and x."subject_type" = assignment_history.subject_type
        and x."subject_id" = assignment_history.subject_id
      order by x."assigned_at" desc, x."id"
      limit least(greatest(coalesce(assignment_history.max_count, 20), 1), 200)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."assignment_history"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."assignment_history"(uuid, text, text, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."assignment_queues" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."assignment_queues" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."assignment_queues" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."assignment_queues" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."assignment_queue_members" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."assignment_queue_members" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."assignment_queue_members" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."assignment_queue_members" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."assignments" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('assignment.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."assignments" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."assignments" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."assignments" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "assignment_queue_members_tenant_idx" on "better_supabase"."assignment_queue_members" ("org_id");

create trigger bsb_updated_at before update on "better_supabase"."assignment_queues"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What assignment declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_assignment"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"assignment","level":4,"operations":{"read":"assignment.read","manage":"assignment.manage","assign":"assignment.assign"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_assignment"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_assignment"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_134_assignment.sql
-- better-supabase module: assignment
-- @bsb-block-data assignment
-- @bsb-hash sha256:336c65d0cac5c9c18ec22385c79dea4ed6a56ebaee602d9ffd157ca812e472aa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('assignment', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
