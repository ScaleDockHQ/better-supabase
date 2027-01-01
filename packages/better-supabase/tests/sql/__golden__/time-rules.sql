-- ==== alone: schema supabase/schemas/900_better_supabase_205_time_rules.sql
-- better-supabase module: time-rules
-- @bsb-block time-rules@1 managed
-- @bsb-hash sha256:8a3bd5fa04e45671a322a4439fc65dca04f669b8f4640147293c2992dee8837d
-- Profiles of ordered rules that turn logged hours into hour types and wage components by weekday, time band, public holiday and weekly total, with a break rule, a dry run that shows which rule claimed each stretch and how it differs from the last run, reversal by run, and totals that feed payroll export.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Time rules: profiles of ordered rules that turn logged hours into hour types
-- and wage components, a dry run that shows which rule claimed each stretch
-- and how it differs from the last run, and reversal by run.

-- A profile of rules that turn logged hours into hour types: the zone the
-- clock is read in, the type minutes get when no rule claims them, an unpaid
-- break taken off long entries, and the country and region whose public
-- holidays the rules read.
create table "better_supabase"."time_rule_profiles" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_time_rule_profiles_name_check check (length("name") >= 1 and length("name") <= 200),
  "default_type" text not null default 'regular' constraint bsb_time_rule_profiles_default_type_check check (length("default_type") >= 1 and length("default_type") <= 60),
  "break_after_minutes" integer constraint bsb_time_rule_profiles_break_after_minutes_check check ("break_after_minutes" is null or "break_after_minutes" > 0),
  "break_minutes" integer constraint bsb_time_rule_profiles_break_minutes_check check ("break_minutes" is null or "break_minutes" > 0),
  "time_zone" text not null default 'UTC' constraint bsb_time_rule_profiles_time_zone_check check (length("time_zone") >= 1 and length("time_zone") <= 100),
  "country" char(2) constraint bsb_time_rule_profiles_country_check check ("country" is null or "country" ~ '^[A-Z]{2}$'),
  "region" text constraint bsb_time_rule_profiles_region_check check ("region" is null or "region" ~ '^[A-Z0-9]{1,6}$'),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_time_rule_profiles_check check (("break_after_minutes" is null) = ("break_minutes" is null))
);
create unique index "time_rule_profiles_name_key" on "better_supabase"."time_rule_profiles" ("tenant_id", lower("name"));
alter table "better_supabase"."time_rule_profiles" enable row level security;
revoke all on "better_supabase"."time_rule_profiles" from public, anon, authenticated;
grant select on "better_supabase"."time_rule_profiles" to authenticated;
grant all on "better_supabase"."time_rule_profiles" to service_role;
create policy bsb_time_rule_profiles_read on "better_supabase"."time_rule_profiles"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- The rules of a profile in order. The first rule a minute matches claims it:
-- its hour type, its wage component (such as an evening allowance) and its
-- multiplier in basis points (12500 pays 125%). conditions is a JSON object
-- of: weekdays (ISO numbers, 1 Monday to 7 Sunday), from and to (HH:MM in
-- the profile's zone; from after to wraps midnight), publicHoliday (true or
-- false) and weeklyAfterHours (minutes past this many hours in the ISO week).
create table "better_supabase"."time_rules" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "profile_id" uuid not null references "better_supabase"."time_rule_profiles" ("id") on delete cascade,
  "position" integer not null constraint bsb_time_rules_position_check check ("position" >= 0),
  "name" text not null constraint bsb_time_rules_name_check check (length("name") >= 1 and length("name") <= 200),
  "hour_type" text not null constraint bsb_time_rules_hour_type_check check (length("hour_type") >= 1 and length("hour_type") <= 60),
  "component" text constraint bsb_time_rules_component_check check ("component" is null or length("component") >= 1 and length("component") <= 60),
  "multiplier_bps" integer not null default 10000 constraint bsb_time_rules_multiplier_bps_check check ("multiplier_bps" >= 0 and "multiplier_bps" <= 100000),
  "conditions" jsonb not null default '{}'::jsonb constraint bsb_time_rules_conditions_check check (jsonb_typeof("conditions") = 'object'),
  unique ("profile_id", "position")
);
alter table "better_supabase"."time_rules" enable row level security;
revoke all on "better_supabase"."time_rules" from public, anon, authenticated;
grant select on "better_supabase"."time_rules" to authenticated;
grant all on "better_supabase"."time_rules" to service_role;
create policy bsb_time_rules_read on "better_supabase"."time_rules"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- A run unravels the logged hours of a period, for one person or everyone,
-- by a profile. Raw time entries are never changed: a run only adds lines, and
-- reversing it takes them out of use, so what is paid goes back to the entries.
create table "better_supabase"."time_rule_runs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "profile_id" uuid not null references "better_supabase"."time_rule_profiles" ("id") on delete restrict,
  "user_id" uuid,
  "from_date" date not null,
  "to_date" date not null,
  "status" text not null default 'applied' constraint bsb_time_rule_runs_status_check check ("status" in ('applied', 'reversed')),
  "minutes" integer not null default 0 constraint bsb_time_rule_runs_minutes_check check ("minutes" >= 0),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "reversed_by" uuid,
  "reversed_at" timestamptz,
  constraint bsb_time_rule_runs_check check ("to_date" >= "from_date"),
  constraint bsb_time_rule_runs_check1 check (("status" = 'reversed') = ("reversed_at" is not null)),
  unique ("tenant_id", "id")
);
create index "time_rule_runs_tenant_idx" on "better_supabase"."time_rule_runs" ("tenant_id", "from_date" desc);
create index "time_rule_runs_profile_idx" on "better_supabase"."time_rule_runs" ("profile_id");
alter table "better_supabase"."time_rule_runs" enable row level security;
revoke all on "better_supabase"."time_rule_runs" from public, anon, authenticated;
grant select on "better_supabase"."time_rule_runs" to authenticated;
grant all on "better_supabase"."time_rule_runs" to service_role;
create policy bsb_time_rule_runs_read on "better_supabase"."time_rule_runs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- One stretch of a time entry that one rule claimed, with the minutes it
-- covers. The rule's name is kept, so a line still says what moved it after
-- the rule is edited or deleted.
create table "better_supabase"."time_rule_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "run_id" uuid not null,
  "user_id" uuid not null,
  "entry_id" uuid not null,
  "on_date" date not null,
  "starts_at" timestamptz not null,
  "ends_at" timestamptz not null,
  "minutes" integer not null constraint bsb_time_rule_lines_minutes_check check ("minutes" > 0),
  "rule_id" uuid,
  "rule_name" text not null,
  "hour_type" text not null,
  "component" text,
  "multiplier_bps" integer not null default 10000,
  foreign key ("tenant_id", "run_id") references "better_supabase"."time_rule_runs" ("tenant_id", "id") on delete cascade
);
create index "time_rule_lines_run_idx" on "better_supabase"."time_rule_lines" ("tenant_id", "run_id");
create index "time_rule_lines_user_idx" on "better_supabase"."time_rule_lines" ("tenant_id", "user_id", "on_date");
alter table "better_supabase"."time_rule_lines" enable row level security;
revoke all on "better_supabase"."time_rule_lines" from public, anon, authenticated;
grant select on "better_supabase"."time_rule_lines" to authenticated;
grant all on "better_supabase"."time_rule_lines" to service_role;
create policy bsb_time_rule_lines_read on "better_supabase"."time_rule_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- Saves a time rule profile by name, replacing the one with that name.
-- profile: { name, defaultType, breakAfterMinutes, breakMinutes, timeZone,
-- country, region }. rules, when given, replace the profile's rules, in
-- order: [{ name, hourType, component, multiplierBps, conditions }].

create or replace function "better_supabase"."save_time_rule_profile"(tenant uuid, profile jsonb, rules jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_input jsonb := coalesce(save_time_rule_profile.profile, '{}'::jsonb);
  v_row "better_supabase"."time_rule_profiles"%rowtype;
  v_rule jsonb;
  v_position integer := 0;
  v_key text;
  v_day jsonb;
  v_time text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_time_rule_profile.tenant, 'time_rules.manage'), false)) then
    raise exception 'not allowed to manage time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  if nullif(trim(v_input ->> 'name'), '') is null then
    raise exception 'a profile has a name' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end if;
  if save_time_rule_profile.rules is not null and jsonb_typeof(save_time_rule_profile.rules) <> 'array' then
    raise exception 'rules must be a list' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
  end if;
  begin
    perform now() at time zone coalesce(nullif(v_input ->> 'timeZone', ''), 'UTC');
  exception
    when invalid_parameter_value then
      raise exception 'timeZone is not a time zone' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end;
  begin
    insert into "better_supabase"."time_rule_profiles" ("tenant_id", "name", "default_type", "break_after_minutes", "break_minutes", "time_zone", "country", "region", "created_by")
    values (save_time_rule_profile.tenant, trim(v_input ->> 'name'), coalesce(nullif(v_input ->> 'defaultType', ''), 'regular'),
      (v_input ->> 'breakAfterMinutes')::integer, (v_input ->> 'breakMinutes')::integer, coalesce(nullif(v_input ->> 'timeZone', ''), 'UTC'),
      upper(nullif(v_input ->> 'country', '')), upper(nullif(v_input ->> 'region', '')), (select auth.uid()))
    on conflict ("tenant_id", lower("name")) do update set
      "default_type" = excluded."default_type", "break_after_minutes" = excluded."break_after_minutes",
      "break_minutes" = excluded."break_minutes", "time_zone" = excluded."time_zone",
      "country" = excluded."country", "region" = excluded."region", "updated_at" = now()
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'break minutes come as a pair and are above zero, and country is a two-letter code' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end;
  if save_time_rule_profile.rules is not null then
    delete from "better_supabase"."time_rules" x where x."profile_id" = v_row."id";
    for v_rule in select value from jsonb_array_elements(save_time_rule_profile.rules) loop
      if jsonb_typeof(coalesce(v_rule -> 'conditions', '{}'::jsonb)) <> 'object' then
        raise exception 'conditions is an object' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      for v_key in select jsonb_object_keys(coalesce(v_rule -> 'conditions', '{}'::jsonb)) loop
        if v_key not in ('weekdays', 'from', 'to', 'publicHoliday', 'weeklyAfterHours') then
          raise exception 'a condition is weekdays, from, to, publicHoliday or weeklyAfterHours' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
      end loop;
      if v_rule -> 'conditions' ? 'weekdays' then
        if jsonb_typeof(v_rule -> 'conditions' -> 'weekdays') <> 'array' then
          raise exception 'weekdays is a list of ISO weekday numbers, 1 Monday to 7 Sunday' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
        for v_day in select value from jsonb_array_elements(v_rule -> 'conditions' -> 'weekdays') loop
          if jsonb_typeof(v_day) <> 'number' or (v_day #>> '{}') !~ '^[1-7]$' then
            raise exception 'weekdays is a list of ISO weekday numbers, 1 Monday to 7 Sunday' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
          end if;
        end loop;
      end if;
      foreach v_key in array array['from', 'to'] loop
        v_time := v_rule -> 'conditions' ->> v_key;
        if v_rule -> 'conditions' ? v_key and (v_time is null or v_time !~ '^(([01][0-9]|2[0-3]):[0-5][0-9]|24:00)$') then
          raise exception 'from and to are times as HH:MM' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
      end loop;
      if v_rule -> 'conditions' ? 'publicHoliday' and jsonb_typeof(v_rule -> 'conditions' -> 'publicHoliday') <> 'boolean' then
        raise exception 'publicHoliday is true or false' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      if v_rule -> 'conditions' ? 'weeklyAfterHours' and (jsonb_typeof(v_rule -> 'conditions' -> 'weeklyAfterHours') <> 'number'
        or (v_rule -> 'conditions' ->> 'weeklyAfterHours')::numeric < 0) then
        raise exception 'weeklyAfterHours is a number of hours, zero or more' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      begin
        insert into "better_supabase"."time_rules" ("tenant_id", "profile_id", "position", "name", "hour_type", "component", "multiplier_bps", "conditions")
        values (v_row."tenant_id", v_row."id", v_position, coalesce(nullif(trim(v_rule ->> 'name'), ''), ''), coalesce(v_rule ->> 'hourType', ''),
          nullif(v_rule ->> 'component', ''), coalesce((v_rule ->> 'multiplierBps')::integer, 10000), coalesce(v_rule -> 'conditions', '{}'::jsonb));
      exception
        when invalid_text_representation or numeric_value_out_of_range or check_violation then
          raise exception 'a rule has a name and an hour type, and its multiplier is 0 to 100000 basis points' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end;
      v_position := v_position + 1;
    end loop;
  end if;
  null;
  select * into v_row from "better_supabase"."time_rule_profiles" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."save_time_rule_profile"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."save_time_rule_profile"(uuid, jsonb, jsonb) to authenticated, service_role;

-- A profile with its rules.
create or replace function "better_supabase"."get_time_rule_profile"(profile_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_profiles"%rowtype;
begin
  select * into v_row from "better_supabase"."time_rule_profiles" x where x."id" = get_time_rule_profile.profile_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.read'), false)) then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_time_rule_profile"(uuid) from public, anon;
grant execute on function "better_supabase"."get_time_rule_profile"(uuid) to authenticated, service_role;

-- The organization's profiles by name.
create or replace function "better_supabase"."list_time_rule_profiles"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rule_profiles.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name",
      'defaultType', x."default_type", 'breakAfterMinutes', x."break_after_minutes", 'breakMinutes', x."break_minutes",
      'timeZone', x."time_zone", 'country', x."country", 'region', x."region",
      'createdAt', x."created_at", 'updatedAt', x."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = x."id")) order by lower(x."name")), '[]'::jsonb)
    from "better_supabase"."time_rule_profiles" x where x."tenant_id" = list_time_rule_profiles.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_time_rule_profiles"(uuid) from public, anon;
grant execute on function "better_supabase"."list_time_rule_profiles"(uuid) to authenticated, service_role;

-- Deletes a profile and its rules. A profile that runs used is kept: the
-- runs and their lines still name it.
create or replace function "better_supabase"."delete_time_rule_profile"(profile_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_profiles"%rowtype;
  v_result jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."time_rule_profiles" x where x."id" = delete_time_rule_profile.profile_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.manage'), false)) then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  if exists (select 1 from "better_supabase"."time_rule_runs" x where x."profile_id" = v_row."id") then
    raise exception 'runs used this profile; they keep it' using errcode = 'PT409', hint = 'TIME_RULES_PROFILE_IN_USE';
  end if;
  v_result := jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"));
  null;
  delete from "better_supabase"."time_rule_profiles" x where x."id" = v_row."id";
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."delete_time_rule_profile"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_time_rule_profile"(uuid) to authenticated, service_role;

-- The stretches of finished time entries between two dates (in the profile's
-- zone) and which rule claimed each, as a list of { userId, entryId, on,
-- startsAt, endsAt, minutes, ruleId, ruleName, hourType, component,
-- multiplierBps }. Entries count in whole minutes. The weekly total a rule
-- reads is the person's minutes since Monday, breaks left out, so a period
-- that starts mid-week still counts the days before it. It checks no
-- permission: unravel_time does.
create or replace function "better_supabase"."time_rules_evaluate"(tenant uuid, profile_id uuid, from_date date, to_date date, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_profile "better_supabase"."time_rule_profiles"%rowtype;
  v_week_from date;
  v_week_to date;
begin
  select * into v_profile from "better_supabase"."time_rule_profiles" x where x."id" = time_rules_evaluate.profile_id and x."tenant_id" = time_rules_evaluate.tenant;
  if not found then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  v_week_from := date_trunc('week', time_rules_evaluate.from_date)::date;
  v_week_to := (date_trunc('week', time_rules_evaluate.to_date) + interval '6 days')::date;
  return (
    with rule_rows as (
      select y."id" as id, y."position" as position, y."name" as name, y."hour_type" as hour_type,
        y."component" as component, y."multiplier_bps" as multiplier_bps,
        case when y."conditions" ? 'weekdays' then array(select jsonb_array_elements_text(y."conditions" -> 'weekdays')::integer) end as weekdays,
        (y."conditions" ->> 'from')::time as t_from, (y."conditions" ->> 'to')::time as t_to,
        (y."conditions" ->> 'publicHoliday')::boolean as holiday,
        (y."conditions" ->> 'weeklyAfterHours')::numeric * 60 as weekly_after
      from "better_supabase"."time_rules" y where y."profile_id" = v_profile."id"
    ),
    scan as (
      select x."id" as entry_id, x."user_id" as user_id,
        date_trunc('minute', x."started_at") as s_at, date_trunc('minute', x."ended_at") as e_at
      from "better_supabase"."time_entries" x
      where x."tenant_id" = time_rules_evaluate.tenant
        and x."ended_at" is not null and x."archived_at" is null and x."user_id" is not null
        and (time_rules_evaluate.user_id is null or x."user_id" = time_rules_evaluate.user_id)
        and (x."started_at" at time zone v_profile."time_zone")::date between v_week_from and v_week_to
    ),
    raw as (
      select s.entry_id, s.user_id, g.at, row_number() over (partition by s.entry_id order by g.at)::integer as ord,
        (extract(epoch from s.e_at - s.s_at) / 60)::integer as entry_minutes
      from scan s
      cross join lateral generate_series(s.s_at, s.e_at - interval '1 minute', interval '1 minute') g(at)
    ),
    flagged as (
      select w.*, (w.at at time zone v_profile."time_zone") as local_ts,
        (v_profile."break_after_minutes" is not null and w.entry_minutes > v_profile."break_after_minutes"
          and w.ord > w.entry_minutes - v_profile."break_minutes") as is_break
      from raw w
    ),
    counted as (
      select f.*, f.local_ts::date as local_date,
        sum(case when f.is_break then 0 else 1 end) over (partition by f.user_id, date_trunc('week', f.local_ts) order by f.at, f.entry_id rows unbounded preceding) as week_minute
      from flagged f
    ),
    off_days as (select null::date as day, null::text as name where false),
    classified as (
      select c.entry_id, c.user_id, c.at, c.is_break, c.local_date,
        case when c.is_break then 'break' else coalesce(m.hour_type, v_profile."default_type") end as hour_type,
        case when c.is_break then null else m.id end as rule_id,
        case when c.is_break then 'break rule' else coalesce(m.name, 'default') end as rule_name,
        case when c.is_break then null else m.component end as component,
        case when c.is_break then 0 else coalesce(m.multiplier_bps, 10000) end as multiplier_bps
      from counted c
      left join off_days h on h.day = c.local_date
      left join lateral (
        select y.* from rule_rows y
        where not c.is_break
          and (y.weekdays is null or extract(isodow from c.local_ts)::integer = any (y.weekdays))
          and (y.t_from is null or y.t_to is null or case when y.t_from <= y.t_to
            then c.local_ts::time >= y.t_from and c.local_ts::time < y.t_to
            else c.local_ts::time >= y.t_from or c.local_ts::time < y.t_to end)
          and (y.t_from is null or y.t_to is not null or c.local_ts::time >= y.t_from)
          and (y.t_to is null or y.t_from is not null or c.local_ts::time < y.t_to)
          and (y.holiday is null or (h.name is not null) = y.holiday)
          and (y.weekly_after is null or c.week_minute > y.weekly_after)
        order by y.position
        limit 1
      ) m on true
      where c.local_date between time_rules_evaluate.from_date and time_rules_evaluate.to_date
    ),
    islands as (
      select k.*, k.at - (row_number() over (partition by k.entry_id, k.hour_type, k.rule_id, k.rule_name, k.component, k.multiplier_bps order by k.at))::integer * interval '1 minute' as grp
      from classified k
    ),
    spans as (
      select i.entry_id, i.user_id, min(i.local_date) as on_date, min(i.at) as starts_at, max(i.at) + interval '1 minute' as ends_at,
        count(*)::integer as minutes, i.rule_id, i.rule_name, i.hour_type, i.component, i.multiplier_bps
      from islands i
      group by i.entry_id, i.user_id, i.hour_type, i.rule_id, i.rule_name, i.component, i.multiplier_bps, i.grp
    )
    select coalesce(jsonb_agg(jsonb_build_object('userId', s.user_id, 'entryId', s.entry_id, 'on', s.on_date, 'startsAt', s.starts_at,
      'endsAt', s.ends_at, 'minutes', s.minutes, 'ruleId', s.rule_id, 'ruleName', s.rule_name, 'hourType', s.hour_type,
      'component', s.component, 'multiplierBps', s.multiplier_bps) order by s.user_id, s.starts_at), '[]'::jsonb)
    from spans s
  );
end;
$$;
revoke execute on function "better_supabase"."time_rules_evaluate"(uuid, uuid, date, date, uuid) from public, anon, authenticated;

-- Unravels the logged hours of a period by a profile, for one person or
-- everyone. A dry run (the default) saves nothing: it returns the lines, the
-- minutes per person and hour type, the minutes each rule claimed, and how the
-- result differs from the lines an earlier applied run left in the period.
-- Without dry_run it saves a run with its lines; a period an applied run
-- already covers must be reversed first.
create or replace function "better_supabase"."unravel_time"(tenant uuid, profile_id uuid, from_date date, to_date date, user_id uuid default null, dry_run boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_profile "better_supabase"."time_rule_profiles"%rowtype;
  v_spans jsonb;
  v_previous uuid;
  v_diff jsonb;
  v_run "better_supabase"."time_rule_runs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', unravel_time.tenant, 'time_rules.run'), false)) then
    raise exception 'not allowed to run time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  select * into v_profile from "better_supabase"."time_rule_profiles" x where x."id" = unravel_time.profile_id and x."tenant_id" = unravel_time.tenant;
  if not found then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  if unravel_time.from_date is null or unravel_time.to_date is null or unravel_time.to_date < unravel_time.from_date
    or unravel_time.to_date - unravel_time.from_date >= 93 then
    raise exception 'the period runs from a date to a later one, at most 93 days' using errcode = '22023', hint = 'TIME_RULES_PERIOD_INVALID';
  end if;
  v_spans := "better_supabase"."time_rules_evaluate"(unravel_time.tenant, unravel_time.profile_id, unravel_time.from_date, unravel_time.to_date, unravel_time.user_id);
  select x."id" into v_previous from "better_supabase"."time_rule_runs" x
    where x."tenant_id" = unravel_time.tenant and x."status" = 'applied'
      and x."from_date" <= unravel_time.to_date and x."to_date" >= unravel_time.from_date
      and (unravel_time.user_id is null or x."user_id" is null or x."user_id" = unravel_time.user_id)
    order by x."created_at" desc limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('userId', d.user_id, 'on', d.day, 'hourType', d.hour_type,
      'before', d.before, 'after', d.after, 'delta', d.after - d.before) order by d.user_id, d.day, d.hour_type), '[]'::jsonb)
  into v_diff
  from (
    select coalesce(b.user_id, a.user_id) as user_id, coalesce(b.day, a.day) as day, coalesce(b.hour_type, a.hour_type) as hour_type,
      coalesce(b.minutes, 0)::integer as before, coalesce(a.minutes, 0)::integer as after
    from (
      select y."user_id" as user_id, y."on_date" as day, y."hour_type" as hour_type, sum(y."minutes") as minutes
      from "better_supabase"."time_rule_lines" y join "better_supabase"."time_rule_runs" x on x."tenant_id" = y."tenant_id" and x."id" = y."run_id"
      where y."tenant_id" = unravel_time.tenant and x."status" = 'applied'
        and y."on_date" between unravel_time.from_date and unravel_time.to_date
        and (unravel_time.user_id is null or y."user_id" = unravel_time.user_id)
      group by y."user_id", y."on_date", y."hour_type"
    ) b
    full join (
      select s."userId" as user_id, s."on" as day, s."hourType" as hour_type, sum(s.minutes) as minutes
      from jsonb_to_recordset(v_spans) as s("userId" uuid, "on" date, "hourType" text, minutes integer)
      group by s."userId", s."on", s."hourType"
    ) a on a.user_id = b.user_id and a.day = b.day and a.hour_type = b.hour_type
  ) d
  where d.before <> d.after;
  if not unravel_time.dry_run then
    if v_previous is not null then
      raise exception 'an applied run already covers part of this period; reverse it first' using errcode = 'PT409', hint = 'TIME_RULES_RUN_OVERLAPS';
    end if;
    insert into "better_supabase"."time_rule_runs" ("tenant_id", "profile_id", "user_id", "from_date", "to_date", "minutes", "created_by")
    values (unravel_time.tenant, v_profile."id", unravel_time.user_id, unravel_time.from_date, unravel_time.to_date,
      (select coalesce(sum(s.minutes) filter (where s."hourType" <> 'break'), 0) from jsonb_to_recordset(v_spans) as s("hourType" text, minutes integer)),
      (select auth.uid()))
    returning * into v_run;
    insert into "better_supabase"."time_rule_lines" ("tenant_id", "run_id", "user_id", "entry_id", "on_date", "starts_at", "ends_at", "minutes", "rule_id", "rule_name", "hour_type", "component", "multiplier_bps")
    select v_run."tenant_id", v_run."id", s."userId", s."entryId", s."on", s."startsAt", s."endsAt", s.minutes, s."ruleId", s."ruleName", s."hourType", s.component, s."multiplierBps"
    from jsonb_to_recordset(v_spans) as s("userId" uuid, "entryId" uuid, "on" date, "startsAt" timestamptz, "endsAt" timestamptz, minutes integer,
      "ruleId" uuid, "ruleName" text, "hourType" text, component text, "multiplierBps" integer);
    null;
  end if;
  return jsonb_build_object(
    'dryRun', unravel_time.dry_run,
    'runId', v_run."id",
    'profileId', v_profile."id",
    'fromDate', unravel_time.from_date,
    'toDate', unravel_time.to_date,
    'previousRunId', v_previous,
    'lines', v_spans,
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('userId', t.user_id, 'hourType', t.hour_type, 'component', t.component,
        'multiplierBps', t.multiplier_bps, 'minutes', t.minutes) order by t.user_id, t.hour_type, t.component nulls first), '[]'::jsonb)
      from (select s."userId" as user_id, s."hourType" as hour_type, s.component, s."multiplierBps" as multiplier_bps, sum(s.minutes)::integer as minutes
        from jsonb_to_recordset(v_spans) as s("userId" uuid, "hourType" text, component text, "multiplierBps" integer, minutes integer)
        group by s."userId", s."hourType", s.component, s."multiplierBps") t),
    'rules', (select coalesce(jsonb_agg(jsonb_build_object('ruleId', t.rule_id, 'name', t.name, 'minutes', t.minutes) order by t.minutes desc, t.name), '[]'::jsonb)
      from (select s."ruleId" as rule_id, s."ruleName" as name, sum(s.minutes)::integer as minutes
        from jsonb_to_recordset(v_spans) as s("ruleId" uuid, "ruleName" text, minutes integer)
        group by s."ruleId", s."ruleName") t),
    'diff', v_diff);
end;
$$;
revoke execute on function "better_supabase"."unravel_time"(uuid, uuid, date, date, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."unravel_time"(uuid, uuid, date, date, uuid, boolean) to authenticated, service_role;

-- Takes a run out of use. Its lines stay for the record; the time entries it
-- was built from were never changed. A reversed run cannot be applied again.
create or replace function "better_supabase"."reverse_time_rule_run"(run_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_runs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."time_rule_runs" x where x."id" = reverse_time_rule_run.run_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.run'), false)) then
    raise exception 'no such time rule run you can read' using errcode = 'P0002', hint = 'TIME_RULES_RUN_NOT_FOUND';
  end if;
  if v_row."status" = 'reversed' then
    raise exception 'the run is already reversed' using errcode = 'PT409', hint = 'TIME_RULES_RUN_REVERSED';
  end if;
  update "better_supabase"."time_rule_runs" x set "status" = 'reversed', "reversed_at" = now(), "reversed_by" = (select auth.uid())
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'profileId', v_row."profile_id",
      'userId', v_row."user_id", 'fromDate', v_row."from_date", 'toDate', v_row."to_date",
      'status', v_row."status", 'minutes', v_row."minutes", 'createdAt', v_row."created_at",
      'reversedAt', v_row."reversed_at");
end;
$$;
revoke execute on function "better_supabase"."reverse_time_rule_run"(uuid) from public, anon;
grant execute on function "better_supabase"."reverse_time_rule_run"(uuid) to authenticated, service_role;

-- A run with its lines.
create or replace function "better_supabase"."get_time_rule_run"(run_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_runs"%rowtype;
begin
  select * into v_row from "better_supabase"."time_rule_runs" x where x."id" = get_time_rule_run.run_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.read'), false)) then
    raise exception 'no such time rule run you can read' using errcode = 'P0002', hint = 'TIME_RULES_RUN_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'profileId', v_row."profile_id",
      'userId', v_row."user_id", 'fromDate', v_row."from_date", 'toDate', v_row."to_date",
      'status', v_row."status", 'minutes', v_row."minutes", 'createdAt', v_row."created_at",
      'reversedAt', v_row."reversed_at") || jsonb_build_object('lines', (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'userId', y."user_id", 'entryId', y."entry_id", 'on', y."on_date",
      'startsAt', y."starts_at", 'endsAt', y."ends_at", 'minutes', y."minutes", 'ruleId', y."rule_id", 'ruleName', y."rule_name",
      'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps") order by y."user_id", y."starts_at"), '[]'::jsonb)
    from "better_supabase"."time_rule_lines" y where y."tenant_id" = v_row."tenant_id" and y."run_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_time_rule_run"(uuid) from public, anon;
grant execute on function "better_supabase"."get_time_rule_run"(uuid) to authenticated, service_role;

-- The organization's runs, newest first.
create or replace function "better_supabase"."list_time_rule_runs"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rule_runs.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'profileId', x."profile_id",
      'userId', x."user_id", 'fromDate', x."from_date", 'toDate', x."to_date",
      'status', x."status", 'minutes', x."minutes", 'createdAt', x."created_at",
      'reversedAt', x."reversed_at") order by x."created_at" desc), '[]'::jsonb)
    from "better_supabase"."time_rule_runs" x where x."tenant_id" = list_time_rule_runs.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_time_rule_runs"(uuid) from public, anon;
grant execute on function "better_supabase"."list_time_rule_runs"(uuid) to authenticated, service_role;

-- What applied runs leave for the days between two dates, per person, hour
-- type and wage component. Breaks are left out. This is what payroll export
-- and invoice suggestions read.
create or replace function "better_supabase"."time_rule_totals"(tenant uuid, from_date date, to_date date, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', time_rule_totals.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('userId', t.user_id, 'hourType', t.hour_type, 'component', t.component,
      'multiplierBps', t.multiplier_bps, 'minutes', t.minutes) order by t.user_id, t.hour_type, t.component nulls first), '[]'::jsonb)
    from (
      select y."user_id" as user_id, y."hour_type" as hour_type, y."component" as component,
        y."multiplier_bps" as multiplier_bps, sum(y."minutes")::integer as minutes
      from "better_supabase"."time_rule_lines" y join "better_supabase"."time_rule_runs" x on x."tenant_id" = y."tenant_id" and x."id" = y."run_id"
      where y."tenant_id" = time_rule_totals.tenant and x."status" = 'applied' and y."hour_type" <> 'break'
        and y."on_date" between time_rule_totals.from_date and time_rule_totals.to_date
        and (time_rule_totals.user_id is null or y."user_id" = time_rule_totals.user_id)
      group by y."user_id", y."hour_type", y."component", y."multiplier_bps"
    ) t
  );
end;
$$;
revoke execute on function "better_supabase"."time_rule_totals"(uuid, date, date, uuid) from public, anon;
grant execute on function "better_supabase"."time_rule_totals"(uuid, date, date, uuid) to authenticated, service_role;

-- The time_rule_run status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_time_rule_run_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'applied>reversed' then 'reverse' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the time rule run can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('reverse') then coalesce(better_supabase.can('tenant', new."tenant_id", 'time_rules.run'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_time_rule_run_status"() from public, anon, authenticated;
create trigger "bsb_time_rule_run_status_guard" after update on "better_supabase"."time_rule_runs"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_time_rule_run_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."time_rule_profiles" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rule_profiles" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rule_profiles" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rule_profiles" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_rules" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rules" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rules" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rules" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_rule_runs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rule_runs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rule_runs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rule_runs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_rule_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rule_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rule_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rule_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "time_rules_tenant_idx" on "better_supabase"."time_rules" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."time_rule_profiles"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What time-rules declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_time_rules"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"time-rules","level":5,"operations":{"read":"time_rules.read","manage":"time_rules.manage","run":"time_rules.run"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_time_rules"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_time_rules"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_205_time_rules.sql
-- better-supabase module: time-rules
-- @bsb-block-data time-rules
-- @bsb-hash sha256:7f12c91953e0e922aae85713485bf1e8b1ba04afb37b94cc8486570107c629fa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('time-rules', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_205_time_rules.sql
-- better-supabase module: time-rules
-- @bsb-block time-rules@1 managed
-- @bsb-hash sha256:14d69ab31eaa4441a6d7a52123a7db8c1bc1f86c7f0b69d85a2dfdef0be150f3
-- Profiles of ordered rules that turn logged hours into hour types and wage components by weekday, time band, public holiday and weekly total, with a break rule, a dry run that shows which rule claimed each stretch and how it differs from the last run, reversal by run, and totals that feed payroll export.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Time rules: profiles of ordered rules that turn logged hours into hour types
-- and wage components, a dry run that shows which rule claimed each stretch
-- and how it differs from the last run, and reversal by run.

-- A profile of rules that turn logged hours into hour types: the zone the
-- clock is read in, the type minutes get when no rule claims them, an unpaid
-- break taken off long entries, and the country and region whose public
-- holidays the rules read.
create table "better_supabase"."time_rule_profiles" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_time_rule_profiles_name_check check (length("name") >= 1 and length("name") <= 200),
  "default_type" text not null default 'regular' constraint bsb_time_rule_profiles_default_type_check check (length("default_type") >= 1 and length("default_type") <= 60),
  "break_after_minutes" integer constraint bsb_time_rule_profiles_break_after_minutes_check check ("break_after_minutes" is null or "break_after_minutes" > 0),
  "break_minutes" integer constraint bsb_time_rule_profiles_break_minutes_check check ("break_minutes" is null or "break_minutes" > 0),
  "time_zone" text not null default 'UTC' constraint bsb_time_rule_profiles_time_zone_check check (length("time_zone") >= 1 and length("time_zone") <= 100),
  "country" char(2) constraint bsb_time_rule_profiles_country_check check ("country" is null or "country" ~ '^[A-Z]{2}$'),
  "region" text constraint bsb_time_rule_profiles_region_check check ("region" is null or "region" ~ '^[A-Z0-9]{1,6}$'),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_time_rule_profiles_check check (("break_after_minutes" is null) = ("break_minutes" is null))
);
create unique index "time_rule_profiles_name_key" on "better_supabase"."time_rule_profiles" ("tenant_id", lower("name"));
alter table "better_supabase"."time_rule_profiles" enable row level security;
revoke all on "better_supabase"."time_rule_profiles" from public, anon, authenticated;
grant select on "better_supabase"."time_rule_profiles" to authenticated;
grant all on "better_supabase"."time_rule_profiles" to service_role;
create policy bsb_time_rule_profiles_read on "better_supabase"."time_rule_profiles"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- The rules of a profile in order. The first rule a minute matches claims it:
-- its hour type, its wage component (such as an evening allowance) and its
-- multiplier in basis points (12500 pays 125%). conditions is a JSON object
-- of: weekdays (ISO numbers, 1 Monday to 7 Sunday), from and to (HH:MM in
-- the profile's zone; from after to wraps midnight), publicHoliday (true or
-- false) and weeklyAfterHours (minutes past this many hours in the ISO week).
create table "better_supabase"."time_rules" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "profile_id" uuid not null references "better_supabase"."time_rule_profiles" ("id") on delete cascade,
  "position" integer not null constraint bsb_time_rules_position_check check ("position" >= 0),
  "name" text not null constraint bsb_time_rules_name_check check (length("name") >= 1 and length("name") <= 200),
  "hour_type" text not null constraint bsb_time_rules_hour_type_check check (length("hour_type") >= 1 and length("hour_type") <= 60),
  "component" text constraint bsb_time_rules_component_check check ("component" is null or length("component") >= 1 and length("component") <= 60),
  "multiplier_bps" integer not null default 10000 constraint bsb_time_rules_multiplier_bps_check check ("multiplier_bps" >= 0 and "multiplier_bps" <= 100000),
  "conditions" jsonb not null default '{}'::jsonb constraint bsb_time_rules_conditions_check check (jsonb_typeof("conditions") = 'object'),
  unique ("profile_id", "position")
);
alter table "better_supabase"."time_rules" enable row level security;
revoke all on "better_supabase"."time_rules" from public, anon, authenticated;
grant select on "better_supabase"."time_rules" to authenticated;
grant all on "better_supabase"."time_rules" to service_role;
create policy bsb_time_rules_read on "better_supabase"."time_rules"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- A run unravels the logged hours of a period, for one person or everyone,
-- by a profile. Raw time entries are never changed: a run only adds lines, and
-- reversing it takes them out of use, so what is paid goes back to the entries.
create table "better_supabase"."time_rule_runs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "profile_id" uuid not null references "better_supabase"."time_rule_profiles" ("id") on delete restrict,
  "user_id" uuid,
  "from_date" date not null,
  "to_date" date not null,
  "status" text not null default 'applied' constraint bsb_time_rule_runs_status_check check ("status" in ('applied', 'reversed')),
  "minutes" integer not null default 0 constraint bsb_time_rule_runs_minutes_check check ("minutes" >= 0),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "reversed_by" uuid,
  "reversed_at" timestamptz,
  constraint bsb_time_rule_runs_check check ("to_date" >= "from_date"),
  constraint bsb_time_rule_runs_check1 check (("status" = 'reversed') = ("reversed_at" is not null)),
  unique ("tenant_id", "id")
);
create index "time_rule_runs_tenant_idx" on "better_supabase"."time_rule_runs" ("tenant_id", "from_date" desc);
create index "time_rule_runs_profile_idx" on "better_supabase"."time_rule_runs" ("profile_id");
alter table "better_supabase"."time_rule_runs" enable row level security;
revoke all on "better_supabase"."time_rule_runs" from public, anon, authenticated;
grant select on "better_supabase"."time_rule_runs" to authenticated;
grant all on "better_supabase"."time_rule_runs" to service_role;
create policy bsb_time_rule_runs_read on "better_supabase"."time_rule_runs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- One stretch of a time entry that one rule claimed, with the minutes it
-- covers. The rule's name is kept, so a line still says what moved it after
-- the rule is edited or deleted.
create table "better_supabase"."time_rule_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "run_id" uuid not null,
  "user_id" uuid not null,
  "entry_id" uuid not null,
  "on_date" date not null,
  "starts_at" timestamptz not null,
  "ends_at" timestamptz not null,
  "minutes" integer not null constraint bsb_time_rule_lines_minutes_check check ("minutes" > 0),
  "rule_id" uuid,
  "rule_name" text not null,
  "hour_type" text not null,
  "component" text,
  "multiplier_bps" integer not null default 10000,
  foreign key ("tenant_id", "run_id") references "better_supabase"."time_rule_runs" ("tenant_id", "id") on delete cascade
);
create index "time_rule_lines_run_idx" on "better_supabase"."time_rule_lines" ("tenant_id", "run_id");
create index "time_rule_lines_user_idx" on "better_supabase"."time_rule_lines" ("tenant_id", "user_id", "on_date");
alter table "better_supabase"."time_rule_lines" enable row level security;
revoke all on "better_supabase"."time_rule_lines" from public, anon, authenticated;
grant select on "better_supabase"."time_rule_lines" to authenticated;
grant all on "better_supabase"."time_rule_lines" to service_role;
create policy bsb_time_rule_lines_read on "better_supabase"."time_rule_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- Saves a time rule profile by name, replacing the one with that name.
-- profile: { name, defaultType, breakAfterMinutes, breakMinutes, timeZone,
-- country, region }. rules, when given, replace the profile's rules, in
-- order: [{ name, hourType, component, multiplierBps, conditions }].

create or replace function "better_supabase"."save_time_rule_profile"(tenant uuid, profile jsonb, rules jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_input jsonb := coalesce(save_time_rule_profile.profile, '{}'::jsonb);
  v_row "better_supabase"."time_rule_profiles"%rowtype;
  v_rule jsonb;
  v_position integer := 0;
  v_key text;
  v_day jsonb;
  v_time text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_time_rule_profile.tenant, 'time_rules.manage'), false)) then
    raise exception 'not allowed to manage time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  if nullif(trim(v_input ->> 'name'), '') is null then
    raise exception 'a profile has a name' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end if;
  if save_time_rule_profile.rules is not null and jsonb_typeof(save_time_rule_profile.rules) <> 'array' then
    raise exception 'rules must be a list' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
  end if;
  begin
    perform now() at time zone coalesce(nullif(v_input ->> 'timeZone', ''), 'UTC');
  exception
    when invalid_parameter_value then
      raise exception 'timeZone is not a time zone' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end;
  begin
    insert into "better_supabase"."time_rule_profiles" ("tenant_id", "name", "default_type", "break_after_minutes", "break_minutes", "time_zone", "country", "region", "created_by")
    values (save_time_rule_profile.tenant, trim(v_input ->> 'name'), coalesce(nullif(v_input ->> 'defaultType', ''), 'regular'),
      (v_input ->> 'breakAfterMinutes')::integer, (v_input ->> 'breakMinutes')::integer, coalesce(nullif(v_input ->> 'timeZone', ''), 'UTC'),
      upper(nullif(v_input ->> 'country', '')), upper(nullif(v_input ->> 'region', '')), (select auth.uid()))
    on conflict ("tenant_id", lower("name")) do update set
      "default_type" = excluded."default_type", "break_after_minutes" = excluded."break_after_minutes",
      "break_minutes" = excluded."break_minutes", "time_zone" = excluded."time_zone",
      "country" = excluded."country", "region" = excluded."region", "updated_at" = now()
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'break minutes come as a pair and are above zero, and country is a two-letter code' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end;
  if save_time_rule_profile.rules is not null then
    delete from "better_supabase"."time_rules" x where x."profile_id" = v_row."id";
    for v_rule in select value from jsonb_array_elements(save_time_rule_profile.rules) loop
      if jsonb_typeof(coalesce(v_rule -> 'conditions', '{}'::jsonb)) <> 'object' then
        raise exception 'conditions is an object' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      for v_key in select jsonb_object_keys(coalesce(v_rule -> 'conditions', '{}'::jsonb)) loop
        if v_key not in ('weekdays', 'from', 'to', 'publicHoliday', 'weeklyAfterHours') then
          raise exception 'a condition is weekdays, from, to, publicHoliday or weeklyAfterHours' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
      end loop;
      if v_rule -> 'conditions' ? 'weekdays' then
        if jsonb_typeof(v_rule -> 'conditions' -> 'weekdays') <> 'array' then
          raise exception 'weekdays is a list of ISO weekday numbers, 1 Monday to 7 Sunday' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
        for v_day in select value from jsonb_array_elements(v_rule -> 'conditions' -> 'weekdays') loop
          if jsonb_typeof(v_day) <> 'number' or (v_day #>> '{}') !~ '^[1-7]$' then
            raise exception 'weekdays is a list of ISO weekday numbers, 1 Monday to 7 Sunday' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
          end if;
        end loop;
      end if;
      foreach v_key in array array['from', 'to'] loop
        v_time := v_rule -> 'conditions' ->> v_key;
        if v_rule -> 'conditions' ? v_key and (v_time is null or v_time !~ '^(([01][0-9]|2[0-3]):[0-5][0-9]|24:00)$') then
          raise exception 'from and to are times as HH:MM' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
      end loop;
      if v_rule -> 'conditions' ? 'publicHoliday' and jsonb_typeof(v_rule -> 'conditions' -> 'publicHoliday') <> 'boolean' then
        raise exception 'publicHoliday is true or false' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      if v_rule -> 'conditions' ? 'weeklyAfterHours' and (jsonb_typeof(v_rule -> 'conditions' -> 'weeklyAfterHours') <> 'number'
        or (v_rule -> 'conditions' ->> 'weeklyAfterHours')::numeric < 0) then
        raise exception 'weeklyAfterHours is a number of hours, zero or more' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      begin
        insert into "better_supabase"."time_rules" ("tenant_id", "profile_id", "position", "name", "hour_type", "component", "multiplier_bps", "conditions")
        values (v_row."tenant_id", v_row."id", v_position, coalesce(nullif(trim(v_rule ->> 'name'), ''), ''), coalesce(v_rule ->> 'hourType', ''),
          nullif(v_rule ->> 'component', ''), coalesce((v_rule ->> 'multiplierBps')::integer, 10000), coalesce(v_rule -> 'conditions', '{}'::jsonb));
      exception
        when invalid_text_representation or numeric_value_out_of_range or check_violation then
          raise exception 'a rule has a name and an hour type, and its multiplier is 0 to 100000 basis points' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end;
      v_position := v_position + 1;
    end loop;
  end if;
  perform "better_supabase".emit_event('time_rule_profile.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'name', v_row."name", 'rules', (select count(*) from "better_supabase"."time_rules" y where y."profile_id" = v_row."id")), 'time-rule-profiles/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/time-rules');
  perform better_supabase.audit_event(
    event_type => 'time_rule_profile.updated',
    category => 'configuration',
    target_type => 'time_rule_profile',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'updated a time rule profile',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'name', v_row."name", 'rules', (select count(*) from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"))
  );
  select * into v_row from "better_supabase"."time_rule_profiles" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."save_time_rule_profile"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."save_time_rule_profile"(uuid, jsonb, jsonb) to authenticated, service_role;

-- A profile with its rules.
create or replace function "better_supabase"."get_time_rule_profile"(profile_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_profiles"%rowtype;
begin
  select * into v_row from "better_supabase"."time_rule_profiles" x where x."id" = get_time_rule_profile.profile_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.read'), false)) then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_time_rule_profile"(uuid) from public, anon;
grant execute on function "better_supabase"."get_time_rule_profile"(uuid) to authenticated, service_role;

-- The organization's profiles by name.
create or replace function "better_supabase"."list_time_rule_profiles"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rule_profiles.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name",
      'defaultType', x."default_type", 'breakAfterMinutes', x."break_after_minutes", 'breakMinutes', x."break_minutes",
      'timeZone', x."time_zone", 'country', x."country", 'region', x."region",
      'createdAt', x."created_at", 'updatedAt', x."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = x."id")) order by lower(x."name")), '[]'::jsonb)
    from "better_supabase"."time_rule_profiles" x where x."tenant_id" = list_time_rule_profiles.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_time_rule_profiles"(uuid) from public, anon;
grant execute on function "better_supabase"."list_time_rule_profiles"(uuid) to authenticated, service_role;

-- Deletes a profile and its rules. A profile that runs used is kept: the
-- runs and their lines still name it.
create or replace function "better_supabase"."delete_time_rule_profile"(profile_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_profiles"%rowtype;
  v_result jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."time_rule_profiles" x where x."id" = delete_time_rule_profile.profile_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.manage'), false)) then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  if exists (select 1 from "better_supabase"."time_rule_runs" x where x."profile_id" = v_row."id") then
    raise exception 'runs used this profile; they keep it' using errcode = 'PT409', hint = 'TIME_RULES_PROFILE_IN_USE';
  end if;
  v_result := jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"));
  perform "better_supabase".emit_event('time_rule_profile.deleted', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'name', v_row."name", 'rules', (select count(*) from "better_supabase"."time_rules" y where y."profile_id" = v_row."id")), 'time-rule-profiles/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/time-rules');
  perform better_supabase.audit_event(
    event_type => 'time_rule_profile.deleted',
    category => 'configuration',
    target_type => 'time_rule_profile',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'deleted a time rule profile',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'name', v_row."name", 'rules', (select count(*) from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"))
  );
  delete from "better_supabase"."time_rule_profiles" x where x."id" = v_row."id";
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."delete_time_rule_profile"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_time_rule_profile"(uuid) to authenticated, service_role;

-- The stretches of finished time entries between two dates (in the profile's
-- zone) and which rule claimed each, as a list of { userId, entryId, on,
-- startsAt, endsAt, minutes, ruleId, ruleName, hourType, component,
-- multiplierBps }. Entries count in whole minutes. The weekly total a rule
-- reads is the person's minutes since Monday, breaks left out, so a period
-- that starts mid-week still counts the days before it. It checks no
-- permission: unravel_time does.
create or replace function "better_supabase"."time_rules_evaluate"(tenant uuid, profile_id uuid, from_date date, to_date date, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_profile "better_supabase"."time_rule_profiles"%rowtype;
  v_week_from date;
  v_week_to date;
begin
  select * into v_profile from "better_supabase"."time_rule_profiles" x where x."id" = time_rules_evaluate.profile_id and x."tenant_id" = time_rules_evaluate.tenant;
  if not found then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  v_week_from := date_trunc('week', time_rules_evaluate.from_date)::date;
  v_week_to := (date_trunc('week', time_rules_evaluate.to_date) + interval '6 days')::date;
  return (
    with rule_rows as (
      select y."id" as id, y."position" as position, y."name" as name, y."hour_type" as hour_type,
        y."component" as component, y."multiplier_bps" as multiplier_bps,
        case when y."conditions" ? 'weekdays' then array(select jsonb_array_elements_text(y."conditions" -> 'weekdays')::integer) end as weekdays,
        (y."conditions" ->> 'from')::time as t_from, (y."conditions" ->> 'to')::time as t_to,
        (y."conditions" ->> 'publicHoliday')::boolean as holiday,
        (y."conditions" ->> 'weeklyAfterHours')::numeric * 60 as weekly_after
      from "better_supabase"."time_rules" y where y."profile_id" = v_profile."id"
    ),
    scan as (
      select x."id" as entry_id, x."user_id" as user_id,
        date_trunc('minute', x."started_at") as s_at, date_trunc('minute', x."ended_at") as e_at
      from "better_supabase"."time_entries" x
      where x."tenant_id" = time_rules_evaluate.tenant
        and x."ended_at" is not null and x."archived_at" is null and x."user_id" is not null
        and (time_rules_evaluate.user_id is null or x."user_id" = time_rules_evaluate.user_id)
        and (x."started_at" at time zone v_profile."time_zone")::date between v_week_from and v_week_to
    ),
    raw as (
      select s.entry_id, s.user_id, g.at, row_number() over (partition by s.entry_id order by g.at)::integer as ord,
        (extract(epoch from s.e_at - s.s_at) / 60)::integer as entry_minutes
      from scan s
      cross join lateral generate_series(s.s_at, s.e_at - interval '1 minute', interval '1 minute') g(at)
    ),
    flagged as (
      select w.*, (w.at at time zone v_profile."time_zone") as local_ts,
        (v_profile."break_after_minutes" is not null and w.entry_minutes > v_profile."break_after_minutes"
          and w.ord > w.entry_minutes - v_profile."break_minutes") as is_break
      from raw w
    ),
    counted as (
      select f.*, f.local_ts::date as local_date,
        sum(case when f.is_break then 0 else 1 end) over (partition by f.user_id, date_trunc('week', f.local_ts) order by f.at, f.entry_id rows unbounded preceding) as week_minute
      from flagged f
    ),
    off_days as (select d.day::date as day,
          "better_supabase"."public_holiday_name"(time_rules_evaluate.tenant, d.day::date, v_profile."country", v_profile."region") as name
        from generate_series(v_week_from - 1, v_week_to + 1, interval '1 day') d(day)
        where v_profile."country" is not null),
    classified as (
      select c.entry_id, c.user_id, c.at, c.is_break, c.local_date,
        case when c.is_break then 'break' else coalesce(m.hour_type, v_profile."default_type") end as hour_type,
        case when c.is_break then null else m.id end as rule_id,
        case when c.is_break then 'break rule' else coalesce(m.name, 'default') end as rule_name,
        case when c.is_break then null else m.component end as component,
        case when c.is_break then 0 else coalesce(m.multiplier_bps, 10000) end as multiplier_bps
      from counted c
      left join off_days h on h.day = c.local_date
      left join lateral (
        select y.* from rule_rows y
        where not c.is_break
          and (y.weekdays is null or extract(isodow from c.local_ts)::integer = any (y.weekdays))
          and (y.t_from is null or y.t_to is null or case when y.t_from <= y.t_to
            then c.local_ts::time >= y.t_from and c.local_ts::time < y.t_to
            else c.local_ts::time >= y.t_from or c.local_ts::time < y.t_to end)
          and (y.t_from is null or y.t_to is not null or c.local_ts::time >= y.t_from)
          and (y.t_to is null or y.t_from is not null or c.local_ts::time < y.t_to)
          and (y.holiday is null or (h.name is not null) = y.holiday)
          and (y.weekly_after is null or c.week_minute > y.weekly_after)
        order by y.position
        limit 1
      ) m on true
      where c.local_date between time_rules_evaluate.from_date and time_rules_evaluate.to_date
    ),
    islands as (
      select k.*, k.at - (row_number() over (partition by k.entry_id, k.hour_type, k.rule_id, k.rule_name, k.component, k.multiplier_bps order by k.at))::integer * interval '1 minute' as grp
      from classified k
    ),
    spans as (
      select i.entry_id, i.user_id, min(i.local_date) as on_date, min(i.at) as starts_at, max(i.at) + interval '1 minute' as ends_at,
        count(*)::integer as minutes, i.rule_id, i.rule_name, i.hour_type, i.component, i.multiplier_bps
      from islands i
      group by i.entry_id, i.user_id, i.hour_type, i.rule_id, i.rule_name, i.component, i.multiplier_bps, i.grp
    )
    select coalesce(jsonb_agg(jsonb_build_object('userId', s.user_id, 'entryId', s.entry_id, 'on', s.on_date, 'startsAt', s.starts_at,
      'endsAt', s.ends_at, 'minutes', s.minutes, 'ruleId', s.rule_id, 'ruleName', s.rule_name, 'hourType', s.hour_type,
      'component', s.component, 'multiplierBps', s.multiplier_bps) order by s.user_id, s.starts_at), '[]'::jsonb)
    from spans s
  );
end;
$$;
revoke execute on function "better_supabase"."time_rules_evaluate"(uuid, uuid, date, date, uuid) from public, anon, authenticated;

-- Unravels the logged hours of a period by a profile, for one person or
-- everyone. A dry run (the default) saves nothing: it returns the lines, the
-- minutes per person and hour type, the minutes each rule claimed, and how the
-- result differs from the lines an earlier applied run left in the period.
-- Without dry_run it saves a run with its lines; a period an applied run
-- already covers must be reversed first.
create or replace function "better_supabase"."unravel_time"(tenant uuid, profile_id uuid, from_date date, to_date date, user_id uuid default null, dry_run boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_profile "better_supabase"."time_rule_profiles"%rowtype;
  v_spans jsonb;
  v_previous uuid;
  v_diff jsonb;
  v_run "better_supabase"."time_rule_runs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', unravel_time.tenant, 'time_rules.run'), false)) then
    raise exception 'not allowed to run time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  select * into v_profile from "better_supabase"."time_rule_profiles" x where x."id" = unravel_time.profile_id and x."tenant_id" = unravel_time.tenant;
  if not found then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  if unravel_time.from_date is null or unravel_time.to_date is null or unravel_time.to_date < unravel_time.from_date
    or unravel_time.to_date - unravel_time.from_date >= 93 then
    raise exception 'the period runs from a date to a later one, at most 93 days' using errcode = '22023', hint = 'TIME_RULES_PERIOD_INVALID';
  end if;
  v_spans := "better_supabase"."time_rules_evaluate"(unravel_time.tenant, unravel_time.profile_id, unravel_time.from_date, unravel_time.to_date, unravel_time.user_id);
  select x."id" into v_previous from "better_supabase"."time_rule_runs" x
    where x."tenant_id" = unravel_time.tenant and x."status" = 'applied'
      and x."from_date" <= unravel_time.to_date and x."to_date" >= unravel_time.from_date
      and (unravel_time.user_id is null or x."user_id" is null or x."user_id" = unravel_time.user_id)
    order by x."created_at" desc limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('userId', d.user_id, 'on', d.day, 'hourType', d.hour_type,
      'before', d.before, 'after', d.after, 'delta', d.after - d.before) order by d.user_id, d.day, d.hour_type), '[]'::jsonb)
  into v_diff
  from (
    select coalesce(b.user_id, a.user_id) as user_id, coalesce(b.day, a.day) as day, coalesce(b.hour_type, a.hour_type) as hour_type,
      coalesce(b.minutes, 0)::integer as before, coalesce(a.minutes, 0)::integer as after
    from (
      select y."user_id" as user_id, y."on_date" as day, y."hour_type" as hour_type, sum(y."minutes") as minutes
      from "better_supabase"."time_rule_lines" y join "better_supabase"."time_rule_runs" x on x."tenant_id" = y."tenant_id" and x."id" = y."run_id"
      where y."tenant_id" = unravel_time.tenant and x."status" = 'applied'
        and y."on_date" between unravel_time.from_date and unravel_time.to_date
        and (unravel_time.user_id is null or y."user_id" = unravel_time.user_id)
      group by y."user_id", y."on_date", y."hour_type"
    ) b
    full join (
      select s."userId" as user_id, s."on" as day, s."hourType" as hour_type, sum(s.minutes) as minutes
      from jsonb_to_recordset(v_spans) as s("userId" uuid, "on" date, "hourType" text, minutes integer)
      group by s."userId", s."on", s."hourType"
    ) a on a.user_id = b.user_id and a.day = b.day and a.hour_type = b.hour_type
  ) d
  where d.before <> d.after;
  if not unravel_time.dry_run then
    if v_previous is not null then
      raise exception 'an applied run already covers part of this period; reverse it first' using errcode = 'PT409', hint = 'TIME_RULES_RUN_OVERLAPS';
    end if;
    insert into "better_supabase"."time_rule_runs" ("tenant_id", "profile_id", "user_id", "from_date", "to_date", "minutes", "created_by")
    values (unravel_time.tenant, v_profile."id", unravel_time.user_id, unravel_time.from_date, unravel_time.to_date,
      (select coalesce(sum(s.minutes) filter (where s."hourType" <> 'break'), 0) from jsonb_to_recordset(v_spans) as s("hourType" text, minutes integer)),
      (select auth.uid()))
    returning * into v_run;
    insert into "better_supabase"."time_rule_lines" ("tenant_id", "run_id", "user_id", "entry_id", "on_date", "starts_at", "ends_at", "minutes", "rule_id", "rule_name", "hour_type", "component", "multiplier_bps")
    select v_run."tenant_id", v_run."id", s."userId", s."entryId", s."on", s."startsAt", s."endsAt", s.minutes, s."ruleId", s."ruleName", s."hourType", s.component, s."multiplierBps"
    from jsonb_to_recordset(v_spans) as s("userId" uuid, "entryId" uuid, "on" date, "startsAt" timestamptz, "endsAt" timestamptz, minutes integer,
      "ruleId" uuid, "ruleName" text, "hourType" text, component text, "multiplierBps" integer);
    perform "better_supabase".emit_event('time_rule_run.applied', jsonb_build_object('organizationId', v_run."tenant_id", 'id', v_run."id", 'profileId', v_run."profile_id", 'userId', v_run."user_id", 'fromDate', v_run."from_date", 'toDate', v_run."to_date", 'minutes', v_run."minutes"), 'time-rule-runs/' || v_run."id"::text, (v_run."tenant_id")::text, null, 'better-supabase/time-rules');
  perform better_supabase.audit_event(
    event_type => 'time_rule_run.applied',
    category => 'data',
    target_type => 'time_rule_run',
    record_id => v_run."id"::text,
    target_label => v_run."from_date"::text || ' to ' || v_run."to_date"::text,
    summary => 'applied a time rule run',
    tenant => (v_run."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_run."tenant_id", 'id', v_run."id", 'profileId', v_run."profile_id", 'userId', v_run."user_id", 'fromDate', v_run."from_date", 'toDate', v_run."to_date", 'minutes', v_run."minutes")
  );
  end if;
  return jsonb_build_object(
    'dryRun', unravel_time.dry_run,
    'runId', v_run."id",
    'profileId', v_profile."id",
    'fromDate', unravel_time.from_date,
    'toDate', unravel_time.to_date,
    'previousRunId', v_previous,
    'lines', v_spans,
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('userId', t.user_id, 'hourType', t.hour_type, 'component', t.component,
        'multiplierBps', t.multiplier_bps, 'minutes', t.minutes) order by t.user_id, t.hour_type, t.component nulls first), '[]'::jsonb)
      from (select s."userId" as user_id, s."hourType" as hour_type, s.component, s."multiplierBps" as multiplier_bps, sum(s.minutes)::integer as minutes
        from jsonb_to_recordset(v_spans) as s("userId" uuid, "hourType" text, component text, "multiplierBps" integer, minutes integer)
        group by s."userId", s."hourType", s.component, s."multiplierBps") t),
    'rules', (select coalesce(jsonb_agg(jsonb_build_object('ruleId', t.rule_id, 'name', t.name, 'minutes', t.minutes) order by t.minutes desc, t.name), '[]'::jsonb)
      from (select s."ruleId" as rule_id, s."ruleName" as name, sum(s.minutes)::integer as minutes
        from jsonb_to_recordset(v_spans) as s("ruleId" uuid, "ruleName" text, minutes integer)
        group by s."ruleId", s."ruleName") t),
    'diff', v_diff);
end;
$$;
revoke execute on function "better_supabase"."unravel_time"(uuid, uuid, date, date, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."unravel_time"(uuid, uuid, date, date, uuid, boolean) to authenticated, service_role;

-- Takes a run out of use. Its lines stay for the record; the time entries it
-- was built from were never changed. A reversed run cannot be applied again.
create or replace function "better_supabase"."reverse_time_rule_run"(run_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_runs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."time_rule_runs" x where x."id" = reverse_time_rule_run.run_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.run'), false)) then
    raise exception 'no such time rule run you can read' using errcode = 'P0002', hint = 'TIME_RULES_RUN_NOT_FOUND';
  end if;
  if v_row."status" = 'reversed' then
    raise exception 'the run is already reversed' using errcode = 'PT409', hint = 'TIME_RULES_RUN_REVERSED';
  end if;
  update "better_supabase"."time_rule_runs" x set "status" = 'reversed', "reversed_at" = now(), "reversed_by" = (select auth.uid())
  where x."id" = v_row."id" returning * into v_row;
  perform "better_supabase".emit_event('time_rule_run.reversed', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'profileId', v_row."profile_id", 'userId', v_row."user_id", 'fromDate', v_row."from_date", 'toDate', v_row."to_date", 'minutes', v_row."minutes"), 'time-rule-runs/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/time-rules');
  perform better_supabase.audit_event(
    event_type => 'time_rule_run.reversed',
    category => 'data',
    target_type => 'time_rule_run',
    record_id => v_row."id"::text,
    target_label => v_row."from_date"::text || ' to ' || v_row."to_date"::text,
    summary => 'reversed a time rule run',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'profileId', v_row."profile_id", 'userId', v_row."user_id", 'fromDate', v_row."from_date", 'toDate', v_row."to_date", 'minutes', v_row."minutes")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'profileId', v_row."profile_id",
      'userId', v_row."user_id", 'fromDate', v_row."from_date", 'toDate', v_row."to_date",
      'status', v_row."status", 'minutes', v_row."minutes", 'createdAt', v_row."created_at",
      'reversedAt', v_row."reversed_at");
end;
$$;
revoke execute on function "better_supabase"."reverse_time_rule_run"(uuid) from public, anon;
grant execute on function "better_supabase"."reverse_time_rule_run"(uuid) to authenticated, service_role;

-- A run with its lines.
create or replace function "better_supabase"."get_time_rule_run"(run_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_runs"%rowtype;
begin
  select * into v_row from "better_supabase"."time_rule_runs" x where x."id" = get_time_rule_run.run_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.read'), false)) then
    raise exception 'no such time rule run you can read' using errcode = 'P0002', hint = 'TIME_RULES_RUN_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'profileId', v_row."profile_id",
      'userId', v_row."user_id", 'fromDate', v_row."from_date", 'toDate', v_row."to_date",
      'status', v_row."status", 'minutes', v_row."minutes", 'createdAt', v_row."created_at",
      'reversedAt', v_row."reversed_at") || jsonb_build_object('lines', (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'userId', y."user_id", 'entryId', y."entry_id", 'on', y."on_date",
      'startsAt', y."starts_at", 'endsAt', y."ends_at", 'minutes', y."minutes", 'ruleId', y."rule_id", 'ruleName', y."rule_name",
      'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps") order by y."user_id", y."starts_at"), '[]'::jsonb)
    from "better_supabase"."time_rule_lines" y where y."tenant_id" = v_row."tenant_id" and y."run_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_time_rule_run"(uuid) from public, anon;
grant execute on function "better_supabase"."get_time_rule_run"(uuid) to authenticated, service_role;

-- The organization's runs, newest first.
create or replace function "better_supabase"."list_time_rule_runs"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rule_runs.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'profileId', x."profile_id",
      'userId', x."user_id", 'fromDate', x."from_date", 'toDate', x."to_date",
      'status', x."status", 'minutes', x."minutes", 'createdAt', x."created_at",
      'reversedAt', x."reversed_at") order by x."created_at" desc), '[]'::jsonb)
    from "better_supabase"."time_rule_runs" x where x."tenant_id" = list_time_rule_runs.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_time_rule_runs"(uuid) from public, anon;
grant execute on function "better_supabase"."list_time_rule_runs"(uuid) to authenticated, service_role;

-- What applied runs leave for the days between two dates, per person, hour
-- type and wage component. Breaks are left out. This is what payroll export
-- and invoice suggestions read.
create or replace function "better_supabase"."time_rule_totals"(tenant uuid, from_date date, to_date date, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', time_rule_totals.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('userId', t.user_id, 'hourType', t.hour_type, 'component', t.component,
      'multiplierBps', t.multiplier_bps, 'minutes', t.minutes) order by t.user_id, t.hour_type, t.component nulls first), '[]'::jsonb)
    from (
      select y."user_id" as user_id, y."hour_type" as hour_type, y."component" as component,
        y."multiplier_bps" as multiplier_bps, sum(y."minutes")::integer as minutes
      from "better_supabase"."time_rule_lines" y join "better_supabase"."time_rule_runs" x on x."tenant_id" = y."tenant_id" and x."id" = y."run_id"
      where y."tenant_id" = time_rule_totals.tenant and x."status" = 'applied' and y."hour_type" <> 'break'
        and y."on_date" between time_rule_totals.from_date and time_rule_totals.to_date
        and (time_rule_totals.user_id is null or y."user_id" = time_rule_totals.user_id)
      group by y."user_id", y."hour_type", y."component", y."multiplier_bps"
    ) t
  );
end;
$$;
revoke execute on function "better_supabase"."time_rule_totals"(uuid, date, date, uuid) from public, anon;
grant execute on function "better_supabase"."time_rule_totals"(uuid, date, date, uuid) to authenticated, service_role;

-- The time_rule_run status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_time_rule_run_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'applied>reversed' then 'reverse' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the time rule run can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('reverse') then coalesce(better_supabase.can('tenant', new."tenant_id", 'time_rules.run'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_time_rule_run_status"() from public, anon, authenticated;
create trigger "bsb_time_rule_run_status_guard" after update on "better_supabase"."time_rule_runs"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_time_rule_run_status"();
-- Records each time_rule_run status change. An import records none.
create or replace function "better_supabase"."record_time_rule_run_status"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('time_rule_run.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'time_rule_run', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'applied>reversed' then 'reverse' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'time-rule-runs/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/time-rules');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'time_rule_run', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$$;
revoke execute on function "better_supabase"."record_time_rule_run_status"() from public, anon, authenticated;
create trigger "bsb_time_rule_run_status_record" after update on "better_supabase"."time_rule_runs"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."record_time_rule_run_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."time_rule_profiles" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rule_profiles" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rule_profiles" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rule_profiles" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_rules" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rules" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rules" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rules" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_rule_runs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rule_runs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rule_runs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rule_runs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_rule_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rule_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rule_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rule_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "time_rules_tenant_idx" on "better_supabase"."time_rules" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."time_rule_profiles"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What time-rules declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_time_rules"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"time-rules","level":5,"operations":{"read":"time_rules.read","manage":"time_rules.manage","run":"time_rules.run"},"tables":[
  {"name":"better_supabase.time_rule_profiles","table":"\"better_supabase\".\"time_rule_profiles\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.time_rules","table":"\"better_supabase\".\"time_rules\"","tenant":"tenant_id"},
  {"name":"better_supabase.time_rule_runs","table":"\"better_supabase\".\"time_rule_runs\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.time_rule_lines","table":"\"better_supabase\".\"time_rule_lines\"","tenant":"tenant_id"}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_time_rules"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_time_rules"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.time_rule_profiles deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"time_rule_profile","event_prefix":"time_rule_profile"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.time_rule_runs deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"time_rule_run","event_prefix":"time_rule_run"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_205_time_rules.sql
-- better-supabase module: time-rules
-- @bsb-block-data time-rules
-- @bsb-hash sha256:7f12c91953e0e922aae85713485bf1e8b1ba04afb37b94cc8486570107c629fa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('time-rules', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_205_time_rules.sql
-- better-supabase module: time-rules
-- @bsb-block time-rules@1 managed
-- @bsb-hash sha256:483d67867cc8825d3bc38883c3b91581ba9b3850bff6f7d62d742278dd3c93e7
-- Profiles of ordered rules that turn logged hours into hour types and wage components by weekday, time band, public holiday and weekly total, with a break rule, a dry run that shows which rule claimed each stretch and how it differs from the last run, reversal by run, and totals that feed payroll export.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Time rules: profiles of ordered rules that turn logged hours into hour types
-- and wage components, a dry run that shows which rule claimed each stretch
-- and how it differs from the last run, and reversal by run.

-- A profile of rules that turn logged hours into hour types: the zone the
-- clock is read in, the type minutes get when no rule claims them, an unpaid
-- break taken off long entries, and the country and region whose public
-- holidays the rules read.
create table "app_private"."time_rule_profiles" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_time_rule_profiles_name_check check (length("name") >= 1 and length("name") <= 200),
  "default_type" text not null default 'regular' constraint bsb_time_rule_profiles_default_type_check check (length("default_type") >= 1 and length("default_type") <= 60),
  "break_after_minutes" integer constraint bsb_time_rule_profiles_break_after_minutes_check check ("break_after_minutes" is null or "break_after_minutes" > 0),
  "break_minutes" integer constraint bsb_time_rule_profiles_break_minutes_check check ("break_minutes" is null or "break_minutes" > 0),
  "time_zone" text not null default 'UTC' constraint bsb_time_rule_profiles_time_zone_check check (length("time_zone") >= 1 and length("time_zone") <= 100),
  "country" char(2) constraint bsb_time_rule_profiles_country_check check ("country" is null or "country" ~ '^[A-Z]{2}$'),
  "region" text constraint bsb_time_rule_profiles_region_check check ("region" is null or "region" ~ '^[A-Z0-9]{1,6}$'),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_time_rule_profiles_check check (("break_after_minutes" is null) = ("break_minutes" is null))
);
create unique index "time_rule_profiles_name_key" on "app_private"."time_rule_profiles" ("tenant_id", lower("name"));
alter table "app_private"."time_rule_profiles" enable row level security;
revoke all on "app_private"."time_rule_profiles" from public, anon, authenticated;
grant select on "app_private"."time_rule_profiles" to authenticated;
grant all on "app_private"."time_rule_profiles" to service_role;
create policy bsb_time_rule_profiles_read on "app_private"."time_rule_profiles"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- The rules of a profile in order. The first rule a minute matches claims it:
-- its hour type, its wage component (such as an evening allowance) and its
-- multiplier in basis points (12500 pays 125%). conditions is a JSON object
-- of: weekdays (ISO numbers, 1 Monday to 7 Sunday), from and to (HH:MM in
-- the profile's zone; from after to wraps midnight), publicHoliday (true or
-- false) and weeklyAfterHours (minutes past this many hours in the ISO week).
create table "app_private"."time_rules" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "profile_id" uuid not null references "app_private"."time_rule_profiles" ("id") on delete cascade,
  "position" integer not null constraint bsb_time_rules_position_check check ("position" >= 0),
  "name" text not null constraint bsb_time_rules_name_check check (length("name") >= 1 and length("name") <= 200),
  "hour_type" text not null constraint bsb_time_rules_hour_type_check check (length("hour_type") >= 1 and length("hour_type") <= 60),
  "component" text constraint bsb_time_rules_component_check check ("component" is null or length("component") >= 1 and length("component") <= 60),
  "multiplier_bps" integer not null default 10000 constraint bsb_time_rules_multiplier_bps_check check ("multiplier_bps" >= 0 and "multiplier_bps" <= 100000),
  "conditions" jsonb not null default '{}'::jsonb constraint bsb_time_rules_conditions_check check (jsonb_typeof("conditions") = 'object'),
  unique ("profile_id", "position")
);
alter table "app_private"."time_rules" enable row level security;
revoke all on "app_private"."time_rules" from public, anon, authenticated;
grant select on "app_private"."time_rules" to authenticated;
grant all on "app_private"."time_rules" to service_role;
create policy bsb_time_rules_read on "app_private"."time_rules"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- A run unravels the logged hours of a period, for one person or everyone,
-- by a profile. Raw time entries are never changed: a run only adds lines, and
-- reversing it takes them out of use, so what is paid goes back to the entries.
create table "app_private"."time_rule_runs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "profile_id" uuid not null references "app_private"."time_rule_profiles" ("id") on delete restrict,
  "user_id" uuid,
  "from_date" date not null,
  "to_date" date not null,
  "status" text not null default 'applied' constraint bsb_time_rule_runs_status_check check ("status" in ('applied', 'reversed')),
  "minutes" integer not null default 0 constraint bsb_time_rule_runs_minutes_check check ("minutes" >= 0),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "reversed_by" uuid,
  "reversed_at" timestamptz,
  constraint bsb_time_rule_runs_check check ("to_date" >= "from_date"),
  constraint bsb_time_rule_runs_check1 check (("status" = 'reversed') = ("reversed_at" is not null)),
  unique ("tenant_id", "id")
);
create index "time_rule_runs_tenant_idx" on "app_private"."time_rule_runs" ("tenant_id", "from_date" desc);
create index "time_rule_runs_profile_idx" on "app_private"."time_rule_runs" ("profile_id");
alter table "app_private"."time_rule_runs" enable row level security;
revoke all on "app_private"."time_rule_runs" from public, anon, authenticated;
grant select on "app_private"."time_rule_runs" to authenticated;
grant all on "app_private"."time_rule_runs" to service_role;
create policy bsb_time_rule_runs_read on "app_private"."time_rule_runs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- One stretch of a time entry that one rule claimed, with the minutes it
-- covers. The rule's name is kept, so a line still says what moved it after
-- the rule is edited or deleted.
create table "app_private"."time_rule_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "run_id" uuid not null,
  "user_id" uuid not null,
  "entry_id" uuid not null,
  "on_date" date not null,
  "starts_at" timestamptz not null,
  "ends_at" timestamptz not null,
  "minutes" integer not null constraint bsb_time_rule_lines_minutes_check check ("minutes" > 0),
  "rule_id" uuid,
  "rule_name" text not null,
  "hour_type" text not null,
  "component" text,
  "multiplier_bps" integer not null default 10000,
  foreign key ("tenant_id", "run_id") references "app_private"."time_rule_runs" ("tenant_id", "id") on delete cascade
);
create index "time_rule_lines_run_idx" on "app_private"."time_rule_lines" ("tenant_id", "run_id");
create index "time_rule_lines_user_idx" on "app_private"."time_rule_lines" ("tenant_id", "user_id", "on_date");
alter table "app_private"."time_rule_lines" enable row level security;
revoke all on "app_private"."time_rule_lines" from public, anon, authenticated;
grant select on "app_private"."time_rule_lines" to authenticated;
grant all on "app_private"."time_rule_lines" to service_role;
create policy bsb_time_rule_lines_read on "app_private"."time_rule_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- Saves a time rule profile by name, replacing the one with that name.
-- profile: { name, defaultType, breakAfterMinutes, breakMinutes, timeZone,
-- country, region }. rules, when given, replace the profile's rules, in
-- order: [{ name, hourType, component, multiplierBps, conditions }].

create or replace function "app_private"."save_time_rule_profile"(tenant uuid, profile jsonb, rules jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_input jsonb := coalesce(save_time_rule_profile.profile, '{}'::jsonb);
  v_row "app_private"."time_rule_profiles"%rowtype;
  v_rule jsonb;
  v_position integer := 0;
  v_key text;
  v_day jsonb;
  v_time text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_time_rule_profile.tenant, 'time_rules.manage'), false)) then
    raise exception 'not allowed to manage time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  if nullif(trim(v_input ->> 'name'), '') is null then
    raise exception 'a profile has a name' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end if;
  if save_time_rule_profile.rules is not null and jsonb_typeof(save_time_rule_profile.rules) <> 'array' then
    raise exception 'rules must be a list' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
  end if;
  begin
    perform now() at time zone coalesce(nullif(v_input ->> 'timeZone', ''), 'UTC');
  exception
    when invalid_parameter_value then
      raise exception 'timeZone is not a time zone' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end;
  begin
    insert into "app_private"."time_rule_profiles" ("tenant_id", "name", "default_type", "break_after_minutes", "break_minutes", "time_zone", "country", "region", "created_by")
    values (save_time_rule_profile.tenant, trim(v_input ->> 'name'), coalesce(nullif(v_input ->> 'defaultType', ''), 'regular'),
      (v_input ->> 'breakAfterMinutes')::integer, (v_input ->> 'breakMinutes')::integer, coalesce(nullif(v_input ->> 'timeZone', ''), 'UTC'),
      upper(nullif(v_input ->> 'country', '')), upper(nullif(v_input ->> 'region', '')), (select auth.uid()))
    on conflict ("tenant_id", lower("name")) do update set
      "default_type" = excluded."default_type", "break_after_minutes" = excluded."break_after_minutes",
      "break_minutes" = excluded."break_minutes", "time_zone" = excluded."time_zone",
      "country" = excluded."country", "region" = excluded."region", "updated_at" = now()
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'break minutes come as a pair and are above zero, and country is a two-letter code' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end;
  if save_time_rule_profile.rules is not null then
    delete from "app_private"."time_rules" x where x."profile_id" = v_row."id";
    for v_rule in select value from jsonb_array_elements(save_time_rule_profile.rules) loop
      if jsonb_typeof(coalesce(v_rule -> 'conditions', '{}'::jsonb)) <> 'object' then
        raise exception 'conditions is an object' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      for v_key in select jsonb_object_keys(coalesce(v_rule -> 'conditions', '{}'::jsonb)) loop
        if v_key not in ('weekdays', 'from', 'to', 'publicHoliday', 'weeklyAfterHours') then
          raise exception 'a condition is weekdays, from, to, publicHoliday or weeklyAfterHours' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
      end loop;
      if v_rule -> 'conditions' ? 'weekdays' then
        if jsonb_typeof(v_rule -> 'conditions' -> 'weekdays') <> 'array' then
          raise exception 'weekdays is a list of ISO weekday numbers, 1 Monday to 7 Sunday' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
        for v_day in select value from jsonb_array_elements(v_rule -> 'conditions' -> 'weekdays') loop
          if jsonb_typeof(v_day) <> 'number' or (v_day #>> '{}') !~ '^[1-7]$' then
            raise exception 'weekdays is a list of ISO weekday numbers, 1 Monday to 7 Sunday' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
          end if;
        end loop;
      end if;
      foreach v_key in array array['from', 'to'] loop
        v_time := v_rule -> 'conditions' ->> v_key;
        if v_rule -> 'conditions' ? v_key and (v_time is null or v_time !~ '^(([01][0-9]|2[0-3]):[0-5][0-9]|24:00)$') then
          raise exception 'from and to are times as HH:MM' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
      end loop;
      if v_rule -> 'conditions' ? 'publicHoliday' and jsonb_typeof(v_rule -> 'conditions' -> 'publicHoliday') <> 'boolean' then
        raise exception 'publicHoliday is true or false' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      if v_rule -> 'conditions' ? 'weeklyAfterHours' and (jsonb_typeof(v_rule -> 'conditions' -> 'weeklyAfterHours') <> 'number'
        or (v_rule -> 'conditions' ->> 'weeklyAfterHours')::numeric < 0) then
        raise exception 'weeklyAfterHours is a number of hours, zero or more' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      begin
        insert into "app_private"."time_rules" ("tenant_id", "profile_id", "position", "name", "hour_type", "component", "multiplier_bps", "conditions")
        values (v_row."tenant_id", v_row."id", v_position, coalesce(nullif(trim(v_rule ->> 'name'), ''), ''), coalesce(v_rule ->> 'hourType', ''),
          nullif(v_rule ->> 'component', ''), coalesce((v_rule ->> 'multiplierBps')::integer, 10000), coalesce(v_rule -> 'conditions', '{}'::jsonb));
      exception
        when invalid_text_representation or numeric_value_out_of_range or check_violation then
          raise exception 'a rule has a name and an hour type, and its multiplier is 0 to 100000 basis points' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end;
      v_position := v_position + 1;
    end loop;
  end if;
  null;
  select * into v_row from "app_private"."time_rule_profiles" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "app_private"."time_rules" y where y."profile_id" = v_row."id"));
end;
$$;
revoke execute on function "app_private"."save_time_rule_profile"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "app_private"."save_time_rule_profile"(uuid, jsonb, jsonb) to authenticated, service_role;

-- A profile with its rules.
create or replace function "app_private"."get_time_rule_profile"(profile_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."time_rule_profiles"%rowtype;
begin
  select * into v_row from "app_private"."time_rule_profiles" x where x."id" = get_time_rule_profile.profile_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.read'), false)) then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "app_private"."time_rules" y where y."profile_id" = v_row."id"));
end;
$$;
revoke execute on function "app_private"."get_time_rule_profile"(uuid) from public, anon;
grant execute on function "app_private"."get_time_rule_profile"(uuid) to authenticated, service_role;

-- The organization's profiles by name.
create or replace function "app_private"."list_time_rule_profiles"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rule_profiles.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name",
      'defaultType', x."default_type", 'breakAfterMinutes', x."break_after_minutes", 'breakMinutes', x."break_minutes",
      'timeZone', x."time_zone", 'country', x."country", 'region', x."region",
      'createdAt', x."created_at", 'updatedAt', x."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "app_private"."time_rules" y where y."profile_id" = x."id")) order by lower(x."name")), '[]'::jsonb)
    from "app_private"."time_rule_profiles" x where x."tenant_id" = list_time_rule_profiles.tenant
  );
end;
$$;
revoke execute on function "app_private"."list_time_rule_profiles"(uuid) from public, anon;
grant execute on function "app_private"."list_time_rule_profiles"(uuid) to authenticated, service_role;

-- Deletes a profile and its rules. A profile that runs used is kept: the
-- runs and their lines still name it.
create or replace function "app_private"."delete_time_rule_profile"(profile_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."time_rule_profiles"%rowtype;
  v_result jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."time_rule_profiles" x where x."id" = delete_time_rule_profile.profile_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.manage'), false)) then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  if exists (select 1 from "app_private"."time_rule_runs" x where x."profile_id" = v_row."id") then
    raise exception 'runs used this profile; they keep it' using errcode = 'PT409', hint = 'TIME_RULES_PROFILE_IN_USE';
  end if;
  v_result := jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "app_private"."time_rules" y where y."profile_id" = v_row."id"));
  null;
  delete from "app_private"."time_rule_profiles" x where x."id" = v_row."id";
  return v_result;
end;
$$;
revoke execute on function "app_private"."delete_time_rule_profile"(uuid) from public, anon;
grant execute on function "app_private"."delete_time_rule_profile"(uuid) to authenticated, service_role;

-- The stretches of finished time entries between two dates (in the profile's
-- zone) and which rule claimed each, as a list of { userId, entryId, on,
-- startsAt, endsAt, minutes, ruleId, ruleName, hourType, component,
-- multiplierBps }. Entries count in whole minutes. The weekly total a rule
-- reads is the person's minutes since Monday, breaks left out, so a period
-- that starts mid-week still counts the days before it. It checks no
-- permission: unravel_time does.
create or replace function "app_private"."time_rules_evaluate"(tenant uuid, profile_id uuid, from_date date, to_date date, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_profile "app_private"."time_rule_profiles"%rowtype;
  v_week_from date;
  v_week_to date;
begin
  select * into v_profile from "app_private"."time_rule_profiles" x where x."id" = time_rules_evaluate.profile_id and x."tenant_id" = time_rules_evaluate.tenant;
  if not found then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  v_week_from := date_trunc('week', time_rules_evaluate.from_date)::date;
  v_week_to := (date_trunc('week', time_rules_evaluate.to_date) + interval '6 days')::date;
  return (
    with rule_rows as (
      select y."id" as id, y."position" as position, y."name" as name, y."hour_type" as hour_type,
        y."component" as component, y."multiplier_bps" as multiplier_bps,
        case when y."conditions" ? 'weekdays' then array(select jsonb_array_elements_text(y."conditions" -> 'weekdays')::integer) end as weekdays,
        (y."conditions" ->> 'from')::time as t_from, (y."conditions" ->> 'to')::time as t_to,
        (y."conditions" ->> 'publicHoliday')::boolean as holiday,
        (y."conditions" ->> 'weeklyAfterHours')::numeric * 60 as weekly_after
      from "app_private"."time_rules" y where y."profile_id" = v_profile."id"
    ),
    scan as (
      select x."id" as entry_id, x."user_id" as user_id,
        date_trunc('minute', x."started_at") as s_at, date_trunc('minute', x."ended_at") as e_at
      from "better_supabase"."time_entries" x
      where x."tenant_id" = time_rules_evaluate.tenant
        and x."ended_at" is not null and x."archived_at" is null and x."user_id" is not null
        and (time_rules_evaluate.user_id is null or x."user_id" = time_rules_evaluate.user_id)
        and (x."started_at" at time zone v_profile."time_zone")::date between v_week_from and v_week_to
    ),
    raw as (
      select s.entry_id, s.user_id, g.at, row_number() over (partition by s.entry_id order by g.at)::integer as ord,
        (extract(epoch from s.e_at - s.s_at) / 60)::integer as entry_minutes
      from scan s
      cross join lateral generate_series(s.s_at, s.e_at - interval '1 minute', interval '1 minute') g(at)
    ),
    flagged as (
      select w.*, (w.at at time zone v_profile."time_zone") as local_ts,
        (v_profile."break_after_minutes" is not null and w.entry_minutes > v_profile."break_after_minutes"
          and w.ord > w.entry_minutes - v_profile."break_minutes") as is_break
      from raw w
    ),
    counted as (
      select f.*, f.local_ts::date as local_date,
        sum(case when f.is_break then 0 else 1 end) over (partition by f.user_id, date_trunc('week', f.local_ts) order by f.at, f.entry_id rows unbounded preceding) as week_minute
      from flagged f
    ),
    off_days as (select null::date as day, null::text as name where false),
    classified as (
      select c.entry_id, c.user_id, c.at, c.is_break, c.local_date,
        case when c.is_break then 'break' else coalesce(m.hour_type, v_profile."default_type") end as hour_type,
        case when c.is_break then null else m.id end as rule_id,
        case when c.is_break then 'break rule' else coalesce(m.name, 'default') end as rule_name,
        case when c.is_break then null else m.component end as component,
        case when c.is_break then 0 else coalesce(m.multiplier_bps, 10000) end as multiplier_bps
      from counted c
      left join off_days h on h.day = c.local_date
      left join lateral (
        select y.* from rule_rows y
        where not c.is_break
          and (y.weekdays is null or extract(isodow from c.local_ts)::integer = any (y.weekdays))
          and (y.t_from is null or y.t_to is null or case when y.t_from <= y.t_to
            then c.local_ts::time >= y.t_from and c.local_ts::time < y.t_to
            else c.local_ts::time >= y.t_from or c.local_ts::time < y.t_to end)
          and (y.t_from is null or y.t_to is not null or c.local_ts::time >= y.t_from)
          and (y.t_to is null or y.t_from is not null or c.local_ts::time < y.t_to)
          and (y.holiday is null or (h.name is not null) = y.holiday)
          and (y.weekly_after is null or c.week_minute > y.weekly_after)
        order by y.position
        limit 1
      ) m on true
      where c.local_date between time_rules_evaluate.from_date and time_rules_evaluate.to_date
    ),
    islands as (
      select k.*, k.at - (row_number() over (partition by k.entry_id, k.hour_type, k.rule_id, k.rule_name, k.component, k.multiplier_bps order by k.at))::integer * interval '1 minute' as grp
      from classified k
    ),
    spans as (
      select i.entry_id, i.user_id, min(i.local_date) as on_date, min(i.at) as starts_at, max(i.at) + interval '1 minute' as ends_at,
        count(*)::integer as minutes, i.rule_id, i.rule_name, i.hour_type, i.component, i.multiplier_bps
      from islands i
      group by i.entry_id, i.user_id, i.hour_type, i.rule_id, i.rule_name, i.component, i.multiplier_bps, i.grp
    )
    select coalesce(jsonb_agg(jsonb_build_object('userId', s.user_id, 'entryId', s.entry_id, 'on', s.on_date, 'startsAt', s.starts_at,
      'endsAt', s.ends_at, 'minutes', s.minutes, 'ruleId', s.rule_id, 'ruleName', s.rule_name, 'hourType', s.hour_type,
      'component', s.component, 'multiplierBps', s.multiplier_bps) order by s.user_id, s.starts_at), '[]'::jsonb)
    from spans s
  );
end;
$$;
revoke execute on function "app_private"."time_rules_evaluate"(uuid, uuid, date, date, uuid) from public, anon, authenticated;

-- Unravels the logged hours of a period by a profile, for one person or
-- everyone. A dry run (the default) saves nothing: it returns the lines, the
-- minutes per person and hour type, the minutes each rule claimed, and how the
-- result differs from the lines an earlier applied run left in the period.
-- Without dry_run it saves a run with its lines; a period an applied run
-- already covers must be reversed first.
create or replace function "app_private"."unravel_time"(tenant uuid, profile_id uuid, from_date date, to_date date, user_id uuid default null, dry_run boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_profile "app_private"."time_rule_profiles"%rowtype;
  v_spans jsonb;
  v_previous uuid;
  v_diff jsonb;
  v_run "app_private"."time_rule_runs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', unravel_time.tenant, 'time_rules.run'), false)) then
    raise exception 'not allowed to run time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  select * into v_profile from "app_private"."time_rule_profiles" x where x."id" = unravel_time.profile_id and x."tenant_id" = unravel_time.tenant;
  if not found then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  if unravel_time.from_date is null or unravel_time.to_date is null or unravel_time.to_date < unravel_time.from_date
    or unravel_time.to_date - unravel_time.from_date >= 93 then
    raise exception 'the period runs from a date to a later one, at most 93 days' using errcode = '22023', hint = 'TIME_RULES_PERIOD_INVALID';
  end if;
  v_spans := "app_private"."time_rules_evaluate"(unravel_time.tenant, unravel_time.profile_id, unravel_time.from_date, unravel_time.to_date, unravel_time.user_id);
  select x."id" into v_previous from "app_private"."time_rule_runs" x
    where x."tenant_id" = unravel_time.tenant and x."status" = 'applied'
      and x."from_date" <= unravel_time.to_date and x."to_date" >= unravel_time.from_date
      and (unravel_time.user_id is null or x."user_id" is null or x."user_id" = unravel_time.user_id)
    order by x."created_at" desc limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('userId', d.user_id, 'on', d.day, 'hourType', d.hour_type,
      'before', d.before, 'after', d.after, 'delta', d.after - d.before) order by d.user_id, d.day, d.hour_type), '[]'::jsonb)
  into v_diff
  from (
    select coalesce(b.user_id, a.user_id) as user_id, coalesce(b.day, a.day) as day, coalesce(b.hour_type, a.hour_type) as hour_type,
      coalesce(b.minutes, 0)::integer as before, coalesce(a.minutes, 0)::integer as after
    from (
      select y."user_id" as user_id, y."on_date" as day, y."hour_type" as hour_type, sum(y."minutes") as minutes
      from "app_private"."time_rule_lines" y join "app_private"."time_rule_runs" x on x."tenant_id" = y."tenant_id" and x."id" = y."run_id"
      where y."tenant_id" = unravel_time.tenant and x."status" = 'applied'
        and y."on_date" between unravel_time.from_date and unravel_time.to_date
        and (unravel_time.user_id is null or y."user_id" = unravel_time.user_id)
      group by y."user_id", y."on_date", y."hour_type"
    ) b
    full join (
      select s."userId" as user_id, s."on" as day, s."hourType" as hour_type, sum(s.minutes) as minutes
      from jsonb_to_recordset(v_spans) as s("userId" uuid, "on" date, "hourType" text, minutes integer)
      group by s."userId", s."on", s."hourType"
    ) a on a.user_id = b.user_id and a.day = b.day and a.hour_type = b.hour_type
  ) d
  where d.before <> d.after;
  if not unravel_time.dry_run then
    if v_previous is not null then
      raise exception 'an applied run already covers part of this period; reverse it first' using errcode = 'PT409', hint = 'TIME_RULES_RUN_OVERLAPS';
    end if;
    insert into "app_private"."time_rule_runs" ("tenant_id", "profile_id", "user_id", "from_date", "to_date", "minutes", "created_by")
    values (unravel_time.tenant, v_profile."id", unravel_time.user_id, unravel_time.from_date, unravel_time.to_date,
      (select coalesce(sum(s.minutes) filter (where s."hourType" <> 'break'), 0) from jsonb_to_recordset(v_spans) as s("hourType" text, minutes integer)),
      (select auth.uid()))
    returning * into v_run;
    insert into "app_private"."time_rule_lines" ("tenant_id", "run_id", "user_id", "entry_id", "on_date", "starts_at", "ends_at", "minutes", "rule_id", "rule_name", "hour_type", "component", "multiplier_bps")
    select v_run."tenant_id", v_run."id", s."userId", s."entryId", s."on", s."startsAt", s."endsAt", s.minutes, s."ruleId", s."ruleName", s."hourType", s.component, s."multiplierBps"
    from jsonb_to_recordset(v_spans) as s("userId" uuid, "entryId" uuid, "on" date, "startsAt" timestamptz, "endsAt" timestamptz, minutes integer,
      "ruleId" uuid, "ruleName" text, "hourType" text, component text, "multiplierBps" integer);
    null;
  end if;
  return jsonb_build_object(
    'dryRun', unravel_time.dry_run,
    'runId', v_run."id",
    'profileId', v_profile."id",
    'fromDate', unravel_time.from_date,
    'toDate', unravel_time.to_date,
    'previousRunId', v_previous,
    'lines', v_spans,
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('userId', t.user_id, 'hourType', t.hour_type, 'component', t.component,
        'multiplierBps', t.multiplier_bps, 'minutes', t.minutes) order by t.user_id, t.hour_type, t.component nulls first), '[]'::jsonb)
      from (select s."userId" as user_id, s."hourType" as hour_type, s.component, s."multiplierBps" as multiplier_bps, sum(s.minutes)::integer as minutes
        from jsonb_to_recordset(v_spans) as s("userId" uuid, "hourType" text, component text, "multiplierBps" integer, minutes integer)
        group by s."userId", s."hourType", s.component, s."multiplierBps") t),
    'rules', (select coalesce(jsonb_agg(jsonb_build_object('ruleId', t.rule_id, 'name', t.name, 'minutes', t.minutes) order by t.minutes desc, t.name), '[]'::jsonb)
      from (select s."ruleId" as rule_id, s."ruleName" as name, sum(s.minutes)::integer as minutes
        from jsonb_to_recordset(v_spans) as s("ruleId" uuid, "ruleName" text, minutes integer)
        group by s."ruleId", s."ruleName") t),
    'diff', v_diff);
end;
$$;
revoke execute on function "app_private"."unravel_time"(uuid, uuid, date, date, uuid, boolean) from public, anon;
grant execute on function "app_private"."unravel_time"(uuid, uuid, date, date, uuid, boolean) to authenticated, service_role;

-- Takes a run out of use. Its lines stay for the record; the time entries it
-- was built from were never changed. A reversed run cannot be applied again.
create or replace function "app_private"."reverse_time_rule_run"(run_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."time_rule_runs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."time_rule_runs" x where x."id" = reverse_time_rule_run.run_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.run'), false)) then
    raise exception 'no such time rule run you can read' using errcode = 'P0002', hint = 'TIME_RULES_RUN_NOT_FOUND';
  end if;
  if v_row."status" = 'reversed' then
    raise exception 'the run is already reversed' using errcode = 'PT409', hint = 'TIME_RULES_RUN_REVERSED';
  end if;
  update "app_private"."time_rule_runs" x set "status" = 'reversed', "reversed_at" = now(), "reversed_by" = (select auth.uid())
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'profileId', v_row."profile_id",
      'userId', v_row."user_id", 'fromDate', v_row."from_date", 'toDate', v_row."to_date",
      'status', v_row."status", 'minutes', v_row."minutes", 'createdAt', v_row."created_at",
      'reversedAt', v_row."reversed_at");
end;
$$;
revoke execute on function "app_private"."reverse_time_rule_run"(uuid) from public, anon;
grant execute on function "app_private"."reverse_time_rule_run"(uuid) to authenticated, service_role;

-- A run with its lines.
create or replace function "app_private"."get_time_rule_run"(run_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."time_rule_runs"%rowtype;
begin
  select * into v_row from "app_private"."time_rule_runs" x where x."id" = get_time_rule_run.run_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.read'), false)) then
    raise exception 'no such time rule run you can read' using errcode = 'P0002', hint = 'TIME_RULES_RUN_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'profileId', v_row."profile_id",
      'userId', v_row."user_id", 'fromDate', v_row."from_date", 'toDate', v_row."to_date",
      'status', v_row."status", 'minutes', v_row."minutes", 'createdAt', v_row."created_at",
      'reversedAt', v_row."reversed_at") || jsonb_build_object('lines', (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'userId', y."user_id", 'entryId', y."entry_id", 'on', y."on_date",
      'startsAt', y."starts_at", 'endsAt', y."ends_at", 'minutes', y."minutes", 'ruleId', y."rule_id", 'ruleName', y."rule_name",
      'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps") order by y."user_id", y."starts_at"), '[]'::jsonb)
    from "app_private"."time_rule_lines" y where y."tenant_id" = v_row."tenant_id" and y."run_id" = v_row."id"));
end;
$$;
revoke execute on function "app_private"."get_time_rule_run"(uuid) from public, anon;
grant execute on function "app_private"."get_time_rule_run"(uuid) to authenticated, service_role;

-- The organization's runs, newest first.
create or replace function "app_private"."list_time_rule_runs"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rule_runs.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'profileId', x."profile_id",
      'userId', x."user_id", 'fromDate', x."from_date", 'toDate', x."to_date",
      'status', x."status", 'minutes', x."minutes", 'createdAt', x."created_at",
      'reversedAt', x."reversed_at") order by x."created_at" desc), '[]'::jsonb)
    from "app_private"."time_rule_runs" x where x."tenant_id" = list_time_rule_runs.tenant
  );
end;
$$;
revoke execute on function "app_private"."list_time_rule_runs"(uuid) from public, anon;
grant execute on function "app_private"."list_time_rule_runs"(uuid) to authenticated, service_role;

-- What applied runs leave for the days between two dates, per person, hour
-- type and wage component. Breaks are left out. This is what payroll export
-- and invoice suggestions read.
create or replace function "app_private"."time_rule_totals"(tenant uuid, from_date date, to_date date, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', time_rule_totals.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('userId', t.user_id, 'hourType', t.hour_type, 'component', t.component,
      'multiplierBps', t.multiplier_bps, 'minutes', t.minutes) order by t.user_id, t.hour_type, t.component nulls first), '[]'::jsonb)
    from (
      select y."user_id" as user_id, y."hour_type" as hour_type, y."component" as component,
        y."multiplier_bps" as multiplier_bps, sum(y."minutes")::integer as minutes
      from "app_private"."time_rule_lines" y join "app_private"."time_rule_runs" x on x."tenant_id" = y."tenant_id" and x."id" = y."run_id"
      where y."tenant_id" = time_rule_totals.tenant and x."status" = 'applied' and y."hour_type" <> 'break'
        and y."on_date" between time_rule_totals.from_date and time_rule_totals.to_date
        and (time_rule_totals.user_id is null or y."user_id" = time_rule_totals.user_id)
      group by y."user_id", y."hour_type", y."component", y."multiplier_bps"
    ) t
  );
end;
$$;
revoke execute on function "app_private"."time_rule_totals"(uuid, date, date, uuid) from public, anon;
grant execute on function "app_private"."time_rule_totals"(uuid, date, date, uuid) to authenticated, service_role;

-- The time_rule_run status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "app_private"."guard_time_rule_run_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'applied>reversed' then 'reverse' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the time rule run can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('reverse') then coalesce(better_supabase.can('tenant', new."tenant_id", 'time_rules.run'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "app_private"."guard_time_rule_run_status"() from public, anon, authenticated;
create trigger "bsb_time_rule_run_status_guard" after update on "app_private"."time_rule_runs"
for each row when (old."status" is distinct from new."status")
execute function "app_private"."guard_time_rule_run_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."time_rule_profiles" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."time_rule_profiles" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."time_rule_profiles" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."time_rule_profiles" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."time_rules" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."time_rules" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."time_rules" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."time_rules" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."time_rule_runs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."time_rule_runs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."time_rule_runs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."time_rule_runs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."time_rule_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."time_rule_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."time_rule_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."time_rule_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "time_rules_tenant_idx" on "app_private"."time_rules" ("tenant_id");

create trigger bsb_updated_at before update on "app_private"."time_rule_profiles"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What time-rules declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_time_rules"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"time-rules","level":5,"operations":{"read":"time_rules.read","manage":"time_rules.manage","run":"time_rules.run"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_time_rules"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_time_rules"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_205_time_rules.sql
-- better-supabase module: time-rules
-- @bsb-block-data time-rules
-- @bsb-hash sha256:7f12c91953e0e922aae85713485bf1e8b1ba04afb37b94cc8486570107c629fa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('time-rules', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_205_time_rules.sql
-- better-supabase module: time-rules
-- @bsb-block time-rules@1 managed
-- @bsb-hash sha256:0f694d5e29af4ca9c5eba9cd8d3c5efd5290ffab801bdc2fb50f3092a70b7f63
-- Profiles of ordered rules that turn logged hours into hour types and wage components by weekday, time band, public holiday and weekly total, with a break rule, a dry run that shows which rule claimed each stretch and how it differs from the last run, reversal by run, and totals that feed payroll export.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Time rules: profiles of ordered rules that turn logged hours into hour types
-- and wage components, a dry run that shows which rule claimed each stretch
-- and how it differs from the last run, and reversal by run.

-- A profile of rules that turn logged hours into hour types: the zone the
-- clock is read in, the type minutes get when no rule claims them, an unpaid
-- break taken off long entries, and the country and region whose public
-- holidays the rules read.
create table "better_supabase"."time_rule_profiles" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_time_rule_profiles_name_check check (length("name") >= 1 and length("name") <= 200),
  "default_type" text not null default 'regular' constraint bsb_time_rule_profiles_default_type_check check (length("default_type") >= 1 and length("default_type") <= 60),
  "break_after_minutes" integer constraint bsb_time_rule_profiles_break_after_minutes_check check ("break_after_minutes" is null or "break_after_minutes" > 0),
  "break_minutes" integer constraint bsb_time_rule_profiles_break_minutes_check check ("break_minutes" is null or "break_minutes" > 0),
  "time_zone" text not null default 'UTC' constraint bsb_time_rule_profiles_time_zone_check check (length("time_zone") >= 1 and length("time_zone") <= 100),
  "country" char(2) constraint bsb_time_rule_profiles_country_check check ("country" is null or "country" ~ '^[A-Z]{2}$'),
  "region" text constraint bsb_time_rule_profiles_region_check check ("region" is null or "region" ~ '^[A-Z0-9]{1,6}$'),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_time_rule_profiles_check check (("break_after_minutes" is null) = ("break_minutes" is null))
);
create unique index "time_rule_profiles_name_key" on "better_supabase"."time_rule_profiles" ("tenant_id", lower("name"));
alter table "better_supabase"."time_rule_profiles" enable row level security;
revoke all on "better_supabase"."time_rule_profiles" from public, anon, authenticated;
grant select on "better_supabase"."time_rule_profiles" to authenticated;
grant all on "better_supabase"."time_rule_profiles" to service_role;
create policy bsb_time_rule_profiles_read on "better_supabase"."time_rule_profiles"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- The rules of a profile in order. The first rule a minute matches claims it:
-- its hour type, its wage component (such as an evening allowance) and its
-- multiplier in basis points (12500 pays 125%). conditions is a JSON object
-- of: weekdays (ISO numbers, 1 Monday to 7 Sunday), from and to (HH:MM in
-- the profile's zone; from after to wraps midnight), publicHoliday (true or
-- false) and weeklyAfterHours (minutes past this many hours in the ISO week).
create table "better_supabase"."time_rules" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "profile_id" uuid not null references "better_supabase"."time_rule_profiles" ("id") on delete cascade,
  "position" integer not null constraint bsb_time_rules_position_check check ("position" >= 0),
  "name" text not null constraint bsb_time_rules_name_check check (length("name") >= 1 and length("name") <= 200),
  "hour_type" text not null constraint bsb_time_rules_hour_type_check check (length("hour_type") >= 1 and length("hour_type") <= 60),
  "component" text constraint bsb_time_rules_component_check check ("component" is null or length("component") >= 1 and length("component") <= 60),
  "multiplier_bps" integer not null default 10000 constraint bsb_time_rules_multiplier_bps_check check ("multiplier_bps" >= 0 and "multiplier_bps" <= 100000),
  "conditions" jsonb not null default '{}'::jsonb constraint bsb_time_rules_conditions_check check (jsonb_typeof("conditions") = 'object'),
  unique ("profile_id", "position")
);
alter table "better_supabase"."time_rules" enable row level security;
revoke all on "better_supabase"."time_rules" from public, anon, authenticated;
grant select on "better_supabase"."time_rules" to authenticated;
grant all on "better_supabase"."time_rules" to service_role;
create policy bsb_time_rules_read on "better_supabase"."time_rules"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- A run unravels the logged hours of a period, for one person or everyone,
-- by a profile. Raw time entries are never changed: a run only adds lines, and
-- reversing it takes them out of use, so what is paid goes back to the entries.
create table "better_supabase"."time_rule_runs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "profile_id" uuid not null references "better_supabase"."time_rule_profiles" ("id") on delete restrict,
  "user_id" uuid,
  "from_date" date not null,
  "to_date" date not null,
  "status" text not null default 'applied' constraint bsb_time_rule_runs_status_check check ("status" in ('applied', 'reversed')),
  "minutes" integer not null default 0 constraint bsb_time_rule_runs_minutes_check check ("minutes" >= 0),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "reversed_by" uuid,
  "reversed_at" timestamptz,
  constraint bsb_time_rule_runs_check check ("to_date" >= "from_date"),
  constraint bsb_time_rule_runs_check1 check (("status" = 'reversed') = ("reversed_at" is not null)),
  unique ("tenant_id", "id")
);
create index "time_rule_runs_tenant_idx" on "better_supabase"."time_rule_runs" ("tenant_id", "from_date" desc);
create index "time_rule_runs_profile_idx" on "better_supabase"."time_rule_runs" ("profile_id");
alter table "better_supabase"."time_rule_runs" enable row level security;
revoke all on "better_supabase"."time_rule_runs" from public, anon, authenticated;
grant select on "better_supabase"."time_rule_runs" to authenticated;
grant all on "better_supabase"."time_rule_runs" to service_role;
create policy bsb_time_rule_runs_read on "better_supabase"."time_rule_runs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- One stretch of a time entry that one rule claimed, with the minutes it
-- covers. The rule's name is kept, so a line still says what moved it after
-- the rule is edited or deleted.
create table "better_supabase"."time_rule_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "run_id" uuid not null,
  "user_id" uuid not null,
  "entry_id" uuid not null,
  "on_date" date not null,
  "starts_at" timestamptz not null,
  "ends_at" timestamptz not null,
  "minutes" integer not null constraint bsb_time_rule_lines_minutes_check check ("minutes" > 0),
  "rule_id" uuid,
  "rule_name" text not null,
  "hour_type" text not null,
  "component" text,
  "multiplier_bps" integer not null default 10000,
  foreign key ("tenant_id", "run_id") references "better_supabase"."time_rule_runs" ("tenant_id", "id") on delete cascade
);
create index "time_rule_lines_run_idx" on "better_supabase"."time_rule_lines" ("tenant_id", "run_id");
create index "time_rule_lines_user_idx" on "better_supabase"."time_rule_lines" ("tenant_id", "user_id", "on_date");
alter table "better_supabase"."time_rule_lines" enable row level security;
revoke all on "better_supabase"."time_rule_lines" from public, anon, authenticated;
grant select on "better_supabase"."time_rule_lines" to authenticated;
grant all on "better_supabase"."time_rule_lines" to service_role;
create policy bsb_time_rule_lines_read on "better_supabase"."time_rule_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- Saves a time rule profile by name, replacing the one with that name.
-- profile: { name, defaultType, breakAfterMinutes, breakMinutes, timeZone,
-- country, region }. rules, when given, replace the profile's rules, in
-- order: [{ name, hourType, component, multiplierBps, conditions }].

create or replace function "better_supabase"."save_time_rule_profile"(tenant uuid, profile jsonb, rules jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_input jsonb := coalesce(save_time_rule_profile.profile, '{}'::jsonb);
  v_row "better_supabase"."time_rule_profiles"%rowtype;
  v_rule jsonb;
  v_position integer := 0;
  v_key text;
  v_day jsonb;
  v_time text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_time_rule_profile.tenant, 'time_rules.manage'), false)) then
    raise exception 'not allowed to manage time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  if nullif(trim(v_input ->> 'name'), '') is null then
    raise exception 'a profile has a name' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end if;
  if save_time_rule_profile.rules is not null and jsonb_typeof(save_time_rule_profile.rules) <> 'array' then
    raise exception 'rules must be a list' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
  end if;
  begin
    perform now() at time zone coalesce(nullif(v_input ->> 'timeZone', ''), 'UTC');
  exception
    when invalid_parameter_value then
      raise exception 'timeZone is not a time zone' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end;
  begin
    insert into "better_supabase"."time_rule_profiles" ("tenant_id", "name", "default_type", "break_after_minutes", "break_minutes", "time_zone", "country", "region", "created_by")
    values (save_time_rule_profile.tenant, trim(v_input ->> 'name'), coalesce(nullif(v_input ->> 'defaultType', ''), 'regular'),
      (v_input ->> 'breakAfterMinutes')::integer, (v_input ->> 'breakMinutes')::integer, coalesce(nullif(v_input ->> 'timeZone', ''), 'UTC'),
      upper(nullif(v_input ->> 'country', '')), upper(nullif(v_input ->> 'region', '')), (select auth.uid()))
    on conflict ("tenant_id", lower("name")) do update set
      "default_type" = excluded."default_type", "break_after_minutes" = excluded."break_after_minutes",
      "break_minutes" = excluded."break_minutes", "time_zone" = excluded."time_zone",
      "country" = excluded."country", "region" = excluded."region", "updated_at" = now()
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'break minutes come as a pair and are above zero, and country is a two-letter code' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end;
  if save_time_rule_profile.rules is not null then
    delete from "better_supabase"."time_rules" x where x."profile_id" = v_row."id";
    for v_rule in select value from jsonb_array_elements(save_time_rule_profile.rules) loop
      if jsonb_typeof(coalesce(v_rule -> 'conditions', '{}'::jsonb)) <> 'object' then
        raise exception 'conditions is an object' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      for v_key in select jsonb_object_keys(coalesce(v_rule -> 'conditions', '{}'::jsonb)) loop
        if v_key not in ('weekdays', 'from', 'to', 'publicHoliday', 'weeklyAfterHours') then
          raise exception 'a condition is weekdays, from, to, publicHoliday or weeklyAfterHours' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
      end loop;
      if v_rule -> 'conditions' ? 'weekdays' then
        if jsonb_typeof(v_rule -> 'conditions' -> 'weekdays') <> 'array' then
          raise exception 'weekdays is a list of ISO weekday numbers, 1 Monday to 7 Sunday' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
        for v_day in select value from jsonb_array_elements(v_rule -> 'conditions' -> 'weekdays') loop
          if jsonb_typeof(v_day) <> 'number' or (v_day #>> '{}') !~ '^[1-7]$' then
            raise exception 'weekdays is a list of ISO weekday numbers, 1 Monday to 7 Sunday' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
          end if;
        end loop;
      end if;
      foreach v_key in array array['from', 'to'] loop
        v_time := v_rule -> 'conditions' ->> v_key;
        if v_rule -> 'conditions' ? v_key and (v_time is null or v_time !~ '^(([01][0-9]|2[0-3]):[0-5][0-9]|24:00)$') then
          raise exception 'from and to are times as HH:MM' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
      end loop;
      if v_rule -> 'conditions' ? 'publicHoliday' and jsonb_typeof(v_rule -> 'conditions' -> 'publicHoliday') <> 'boolean' then
        raise exception 'publicHoliday is true or false' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      if v_rule -> 'conditions' ? 'weeklyAfterHours' and (jsonb_typeof(v_rule -> 'conditions' -> 'weeklyAfterHours') <> 'number'
        or (v_rule -> 'conditions' ->> 'weeklyAfterHours')::numeric < 0) then
        raise exception 'weeklyAfterHours is a number of hours, zero or more' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      begin
        insert into "better_supabase"."time_rules" ("tenant_id", "profile_id", "position", "name", "hour_type", "component", "multiplier_bps", "conditions")
        values (v_row."tenant_id", v_row."id", v_position, coalesce(nullif(trim(v_rule ->> 'name'), ''), ''), coalesce(v_rule ->> 'hourType', ''),
          nullif(v_rule ->> 'component', ''), coalesce((v_rule ->> 'multiplierBps')::integer, 10000), coalesce(v_rule -> 'conditions', '{}'::jsonb));
      exception
        when invalid_text_representation or numeric_value_out_of_range or check_violation then
          raise exception 'a rule has a name and an hour type, and its multiplier is 0 to 100000 basis points' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end;
      v_position := v_position + 1;
    end loop;
  end if;
  null;
  select * into v_row from "better_supabase"."time_rule_profiles" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."save_time_rule_profile"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."save_time_rule_profile"(uuid, jsonb, jsonb) to authenticated, service_role;

-- A profile with its rules.
create or replace function "better_supabase"."get_time_rule_profile"(profile_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_profiles"%rowtype;
begin
  select * into v_row from "better_supabase"."time_rule_profiles" x where x."id" = get_time_rule_profile.profile_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.read'), false)) then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_time_rule_profile"(uuid) from public, anon;
grant execute on function "better_supabase"."get_time_rule_profile"(uuid) to authenticated, service_role;

-- The organization's profiles by name.
create or replace function "better_supabase"."list_time_rule_profiles"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rule_profiles.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name",
      'defaultType', x."default_type", 'breakAfterMinutes', x."break_after_minutes", 'breakMinutes', x."break_minutes",
      'timeZone', x."time_zone", 'country', x."country", 'region', x."region",
      'createdAt', x."created_at", 'updatedAt', x."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = x."id")) order by lower(x."name")), '[]'::jsonb)
    from "better_supabase"."time_rule_profiles" x where x."tenant_id" = list_time_rule_profiles.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_time_rule_profiles"(uuid) from public, anon;
grant execute on function "better_supabase"."list_time_rule_profiles"(uuid) to authenticated, service_role;

-- Deletes a profile and its rules. A profile that runs used is kept: the
-- runs and their lines still name it.
create or replace function "better_supabase"."delete_time_rule_profile"(profile_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_profiles"%rowtype;
  v_result jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."time_rule_profiles" x where x."id" = delete_time_rule_profile.profile_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.manage'), false)) then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  if exists (select 1 from "better_supabase"."time_rule_runs" x where x."profile_id" = v_row."id") then
    raise exception 'runs used this profile; they keep it' using errcode = 'PT409', hint = 'TIME_RULES_PROFILE_IN_USE';
  end if;
  v_result := jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"));
  null;
  delete from "better_supabase"."time_rule_profiles" x where x."id" = v_row."id";
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."delete_time_rule_profile"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_time_rule_profile"(uuid) to authenticated, service_role;

-- The stretches of finished time entries between two dates (in the profile's
-- zone) and which rule claimed each, as a list of { userId, entryId, on,
-- startsAt, endsAt, minutes, ruleId, ruleName, hourType, component,
-- multiplierBps }. Entries count in whole minutes. The weekly total a rule
-- reads is the person's minutes since Monday, breaks left out, so a period
-- that starts mid-week still counts the days before it. It checks no
-- permission: unravel_time does.
create or replace function "better_supabase"."time_rules_evaluate"(tenant uuid, profile_id uuid, from_date date, to_date date, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_profile "better_supabase"."time_rule_profiles"%rowtype;
  v_week_from date;
  v_week_to date;
begin
  select * into v_profile from "better_supabase"."time_rule_profiles" x where x."id" = time_rules_evaluate.profile_id and x."tenant_id" = time_rules_evaluate.tenant;
  if not found then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  v_week_from := date_trunc('week', time_rules_evaluate.from_date)::date;
  v_week_to := (date_trunc('week', time_rules_evaluate.to_date) + interval '6 days')::date;
  return (
    with rule_rows as (
      select y."id" as id, y."position" as position, y."name" as name, y."hour_type" as hour_type,
        y."component" as component, y."multiplier_bps" as multiplier_bps,
        case when y."conditions" ? 'weekdays' then array(select jsonb_array_elements_text(y."conditions" -> 'weekdays')::integer) end as weekdays,
        (y."conditions" ->> 'from')::time as t_from, (y."conditions" ->> 'to')::time as t_to,
        (y."conditions" ->> 'publicHoliday')::boolean as holiday,
        (y."conditions" ->> 'weeklyAfterHours')::numeric * 60 as weekly_after
      from "better_supabase"."time_rules" y where y."profile_id" = v_profile."id"
    ),
    scan as (
      select x."id" as entry_id, x."user_id" as user_id,
        date_trunc('minute', x."started_at") as s_at, date_trunc('minute', x."ended_at") as e_at
      from "better_supabase"."time_entries" x
      where x."tenant_id" = time_rules_evaluate.tenant
        and x."ended_at" is not null and x."archived_at" is null and x."user_id" is not null
        and (time_rules_evaluate.user_id is null or x."user_id" = time_rules_evaluate.user_id)
        and (x."started_at" at time zone v_profile."time_zone")::date between v_week_from and v_week_to
    ),
    raw as (
      select s.entry_id, s.user_id, g.at, row_number() over (partition by s.entry_id order by g.at)::integer as ord,
        (extract(epoch from s.e_at - s.s_at) / 60)::integer as entry_minutes
      from scan s
      cross join lateral generate_series(s.s_at, s.e_at - interval '1 minute', interval '1 minute') g(at)
    ),
    flagged as (
      select w.*, (w.at at time zone v_profile."time_zone") as local_ts,
        (v_profile."break_after_minutes" is not null and w.entry_minutes > v_profile."break_after_minutes"
          and w.ord > w.entry_minutes - v_profile."break_minutes") as is_break
      from raw w
    ),
    counted as (
      select f.*, f.local_ts::date as local_date,
        sum(case when f.is_break then 0 else 1 end) over (partition by f.user_id, date_trunc('week', f.local_ts) order by f.at, f.entry_id rows unbounded preceding) as week_minute
      from flagged f
    ),
    off_days as (select null::date as day, null::text as name where false),
    classified as (
      select c.entry_id, c.user_id, c.at, c.is_break, c.local_date,
        case when c.is_break then 'break' else coalesce(m.hour_type, v_profile."default_type") end as hour_type,
        case when c.is_break then null else m.id end as rule_id,
        case when c.is_break then 'break rule' else coalesce(m.name, 'default') end as rule_name,
        case when c.is_break then null else m.component end as component,
        case when c.is_break then 0 else coalesce(m.multiplier_bps, 10000) end as multiplier_bps
      from counted c
      left join off_days h on h.day = c.local_date
      left join lateral (
        select y.* from rule_rows y
        where not c.is_break
          and (y.weekdays is null or extract(isodow from c.local_ts)::integer = any (y.weekdays))
          and (y.t_from is null or y.t_to is null or case when y.t_from <= y.t_to
            then c.local_ts::time >= y.t_from and c.local_ts::time < y.t_to
            else c.local_ts::time >= y.t_from or c.local_ts::time < y.t_to end)
          and (y.t_from is null or y.t_to is not null or c.local_ts::time >= y.t_from)
          and (y.t_to is null or y.t_from is not null or c.local_ts::time < y.t_to)
          and (y.holiday is null or (h.name is not null) = y.holiday)
          and (y.weekly_after is null or c.week_minute > y.weekly_after)
        order by y.position
        limit 1
      ) m on true
      where c.local_date between time_rules_evaluate.from_date and time_rules_evaluate.to_date
    ),
    islands as (
      select k.*, k.at - (row_number() over (partition by k.entry_id, k.hour_type, k.rule_id, k.rule_name, k.component, k.multiplier_bps order by k.at))::integer * interval '1 minute' as grp
      from classified k
    ),
    spans as (
      select i.entry_id, i.user_id, min(i.local_date) as on_date, min(i.at) as starts_at, max(i.at) + interval '1 minute' as ends_at,
        count(*)::integer as minutes, i.rule_id, i.rule_name, i.hour_type, i.component, i.multiplier_bps
      from islands i
      group by i.entry_id, i.user_id, i.hour_type, i.rule_id, i.rule_name, i.component, i.multiplier_bps, i.grp
    )
    select coalesce(jsonb_agg(jsonb_build_object('userId', s.user_id, 'entryId', s.entry_id, 'on', s.on_date, 'startsAt', s.starts_at,
      'endsAt', s.ends_at, 'minutes', s.minutes, 'ruleId', s.rule_id, 'ruleName', s.rule_name, 'hourType', s.hour_type,
      'component', s.component, 'multiplierBps', s.multiplier_bps) order by s.user_id, s.starts_at), '[]'::jsonb)
    from spans s
  );
end;
$$;
revoke execute on function "better_supabase"."time_rules_evaluate"(uuid, uuid, date, date, uuid) from public, anon, authenticated;

-- Unravels the logged hours of a period by a profile, for one person or
-- everyone. A dry run (the default) saves nothing: it returns the lines, the
-- minutes per person and hour type, the minutes each rule claimed, and how the
-- result differs from the lines an earlier applied run left in the period.
-- Without dry_run it saves a run with its lines; a period an applied run
-- already covers must be reversed first.
create or replace function "better_supabase"."unravel_time"(tenant uuid, profile_id uuid, from_date date, to_date date, user_id uuid default null, dry_run boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_profile "better_supabase"."time_rule_profiles"%rowtype;
  v_spans jsonb;
  v_previous uuid;
  v_diff jsonb;
  v_run "better_supabase"."time_rule_runs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', unravel_time.tenant, 'time_rules.run'), false)) then
    raise exception 'not allowed to run time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  select * into v_profile from "better_supabase"."time_rule_profiles" x where x."id" = unravel_time.profile_id and x."tenant_id" = unravel_time.tenant;
  if not found then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  if unravel_time.from_date is null or unravel_time.to_date is null or unravel_time.to_date < unravel_time.from_date
    or unravel_time.to_date - unravel_time.from_date >= 93 then
    raise exception 'the period runs from a date to a later one, at most 93 days' using errcode = '22023', hint = 'TIME_RULES_PERIOD_INVALID';
  end if;
  v_spans := "better_supabase"."time_rules_evaluate"(unravel_time.tenant, unravel_time.profile_id, unravel_time.from_date, unravel_time.to_date, unravel_time.user_id);
  select x."id" into v_previous from "better_supabase"."time_rule_runs" x
    where x."tenant_id" = unravel_time.tenant and x."status" = 'applied'
      and x."from_date" <= unravel_time.to_date and x."to_date" >= unravel_time.from_date
      and (unravel_time.user_id is null or x."user_id" is null or x."user_id" = unravel_time.user_id)
    order by x."created_at" desc limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('userId', d.user_id, 'on', d.day, 'hourType', d.hour_type,
      'before', d.before, 'after', d.after, 'delta', d.after - d.before) order by d.user_id, d.day, d.hour_type), '[]'::jsonb)
  into v_diff
  from (
    select coalesce(b.user_id, a.user_id) as user_id, coalesce(b.day, a.day) as day, coalesce(b.hour_type, a.hour_type) as hour_type,
      coalesce(b.minutes, 0)::integer as before, coalesce(a.minutes, 0)::integer as after
    from (
      select y."user_id" as user_id, y."on_date" as day, y."hour_type" as hour_type, sum(y."minutes") as minutes
      from "better_supabase"."time_rule_lines" y join "better_supabase"."time_rule_runs" x on x."tenant_id" = y."tenant_id" and x."id" = y."run_id"
      where y."tenant_id" = unravel_time.tenant and x."status" = 'applied'
        and y."on_date" between unravel_time.from_date and unravel_time.to_date
        and (unravel_time.user_id is null or y."user_id" = unravel_time.user_id)
      group by y."user_id", y."on_date", y."hour_type"
    ) b
    full join (
      select s."userId" as user_id, s."on" as day, s."hourType" as hour_type, sum(s.minutes) as minutes
      from jsonb_to_recordset(v_spans) as s("userId" uuid, "on" date, "hourType" text, minutes integer)
      group by s."userId", s."on", s."hourType"
    ) a on a.user_id = b.user_id and a.day = b.day and a.hour_type = b.hour_type
  ) d
  where d.before <> d.after;
  if not unravel_time.dry_run then
    if v_previous is not null then
      raise exception 'an applied run already covers part of this period; reverse it first' using errcode = 'PT409', hint = 'TIME_RULES_RUN_OVERLAPS';
    end if;
    insert into "better_supabase"."time_rule_runs" ("tenant_id", "profile_id", "user_id", "from_date", "to_date", "minutes", "created_by")
    values (unravel_time.tenant, v_profile."id", unravel_time.user_id, unravel_time.from_date, unravel_time.to_date,
      (select coalesce(sum(s.minutes) filter (where s."hourType" <> 'break'), 0) from jsonb_to_recordset(v_spans) as s("hourType" text, minutes integer)),
      (select auth.uid()))
    returning * into v_run;
    insert into "better_supabase"."time_rule_lines" ("tenant_id", "run_id", "user_id", "entry_id", "on_date", "starts_at", "ends_at", "minutes", "rule_id", "rule_name", "hour_type", "component", "multiplier_bps")
    select v_run."tenant_id", v_run."id", s."userId", s."entryId", s."on", s."startsAt", s."endsAt", s.minutes, s."ruleId", s."ruleName", s."hourType", s.component, s."multiplierBps"
    from jsonb_to_recordset(v_spans) as s("userId" uuid, "entryId" uuid, "on" date, "startsAt" timestamptz, "endsAt" timestamptz, minutes integer,
      "ruleId" uuid, "ruleName" text, "hourType" text, component text, "multiplierBps" integer);
    null;
  end if;
  return jsonb_build_object(
    'dryRun', unravel_time.dry_run,
    'runId', v_run."id",
    'profileId', v_profile."id",
    'fromDate', unravel_time.from_date,
    'toDate', unravel_time.to_date,
    'previousRunId', v_previous,
    'lines', v_spans,
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('userId', t.user_id, 'hourType', t.hour_type, 'component', t.component,
        'multiplierBps', t.multiplier_bps, 'minutes', t.minutes) order by t.user_id, t.hour_type, t.component nulls first), '[]'::jsonb)
      from (select s."userId" as user_id, s."hourType" as hour_type, s.component, s."multiplierBps" as multiplier_bps, sum(s.minutes)::integer as minutes
        from jsonb_to_recordset(v_spans) as s("userId" uuid, "hourType" text, component text, "multiplierBps" integer, minutes integer)
        group by s."userId", s."hourType", s.component, s."multiplierBps") t),
    'rules', (select coalesce(jsonb_agg(jsonb_build_object('ruleId', t.rule_id, 'name', t.name, 'minutes', t.minutes) order by t.minutes desc, t.name), '[]'::jsonb)
      from (select s."ruleId" as rule_id, s."ruleName" as name, sum(s.minutes)::integer as minutes
        from jsonb_to_recordset(v_spans) as s("ruleId" uuid, "ruleName" text, minutes integer)
        group by s."ruleId", s."ruleName") t),
    'diff', v_diff);
end;
$$;
revoke execute on function "better_supabase"."unravel_time"(uuid, uuid, date, date, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."unravel_time"(uuid, uuid, date, date, uuid, boolean) to authenticated, service_role;

-- Takes a run out of use. Its lines stay for the record; the time entries it
-- was built from were never changed. A reversed run cannot be applied again.
create or replace function "better_supabase"."reverse_time_rule_run"(run_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_runs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."time_rule_runs" x where x."id" = reverse_time_rule_run.run_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.run'), false)) then
    raise exception 'no such time rule run you can read' using errcode = 'P0002', hint = 'TIME_RULES_RUN_NOT_FOUND';
  end if;
  if v_row."status" = 'reversed' then
    raise exception 'the run is already reversed' using errcode = 'PT409', hint = 'TIME_RULES_RUN_REVERSED';
  end if;
  update "better_supabase"."time_rule_runs" x set "status" = 'reversed', "reversed_at" = now(), "reversed_by" = (select auth.uid())
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'profileId', v_row."profile_id",
      'userId', v_row."user_id", 'fromDate', v_row."from_date", 'toDate', v_row."to_date",
      'status', v_row."status", 'minutes', v_row."minutes", 'createdAt', v_row."created_at",
      'reversedAt', v_row."reversed_at");
end;
$$;
revoke execute on function "better_supabase"."reverse_time_rule_run"(uuid) from public, anon;
grant execute on function "better_supabase"."reverse_time_rule_run"(uuid) to authenticated, service_role;

-- A run with its lines.
create or replace function "better_supabase"."get_time_rule_run"(run_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_runs"%rowtype;
begin
  select * into v_row from "better_supabase"."time_rule_runs" x where x."id" = get_time_rule_run.run_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.read'), false)) then
    raise exception 'no such time rule run you can read' using errcode = 'P0002', hint = 'TIME_RULES_RUN_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'profileId', v_row."profile_id",
      'userId', v_row."user_id", 'fromDate', v_row."from_date", 'toDate', v_row."to_date",
      'status', v_row."status", 'minutes', v_row."minutes", 'createdAt', v_row."created_at",
      'reversedAt', v_row."reversed_at") || jsonb_build_object('lines', (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'userId', y."user_id", 'entryId', y."entry_id", 'on', y."on_date",
      'startsAt', y."starts_at", 'endsAt', y."ends_at", 'minutes', y."minutes", 'ruleId', y."rule_id", 'ruleName', y."rule_name",
      'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps") order by y."user_id", y."starts_at"), '[]'::jsonb)
    from "better_supabase"."time_rule_lines" y where y."tenant_id" = v_row."tenant_id" and y."run_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_time_rule_run"(uuid) from public, anon;
grant execute on function "better_supabase"."get_time_rule_run"(uuid) to authenticated, service_role;

-- The organization's runs, newest first.
create or replace function "better_supabase"."list_time_rule_runs"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rule_runs.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'profileId', x."profile_id",
      'userId', x."user_id", 'fromDate', x."from_date", 'toDate', x."to_date",
      'status', x."status", 'minutes', x."minutes", 'createdAt', x."created_at",
      'reversedAt', x."reversed_at") order by x."created_at" desc), '[]'::jsonb)
    from "better_supabase"."time_rule_runs" x where x."tenant_id" = list_time_rule_runs.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_time_rule_runs"(uuid) from public, anon;
grant execute on function "better_supabase"."list_time_rule_runs"(uuid) to authenticated, service_role;

-- What applied runs leave for the days between two dates, per person, hour
-- type and wage component. Breaks are left out. This is what payroll export
-- and invoice suggestions read.
create or replace function "better_supabase"."time_rule_totals"(tenant uuid, from_date date, to_date date, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', time_rule_totals.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('userId', t.user_id, 'hourType', t.hour_type, 'component', t.component,
      'multiplierBps', t.multiplier_bps, 'minutes', t.minutes) order by t.user_id, t.hour_type, t.component nulls first), '[]'::jsonb)
    from (
      select y."user_id" as user_id, y."hour_type" as hour_type, y."component" as component,
        y."multiplier_bps" as multiplier_bps, sum(y."minutes")::integer as minutes
      from "better_supabase"."time_rule_lines" y join "better_supabase"."time_rule_runs" x on x."tenant_id" = y."tenant_id" and x."id" = y."run_id"
      where y."tenant_id" = time_rule_totals.tenant and x."status" = 'applied' and y."hour_type" <> 'break'
        and y."on_date" between time_rule_totals.from_date and time_rule_totals.to_date
        and (time_rule_totals.user_id is null or y."user_id" = time_rule_totals.user_id)
      group by y."user_id", y."hour_type", y."component", y."multiplier_bps"
    ) t
  );
end;
$$;
revoke execute on function "better_supabase"."time_rule_totals"(uuid, date, date, uuid) from public, anon;
grant execute on function "better_supabase"."time_rule_totals"(uuid, date, date, uuid) to authenticated, service_role;

-- The time_rule_run status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_time_rule_run_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'applied>reversed' then 'reverse' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the time rule run can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('reverse') then coalesce(better_supabase.can('tenant', new."tenant_id", 'time_rules.run'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_time_rule_run_status"() from public, anon, authenticated;
create trigger "bsb_time_rule_run_status_guard" after update on "better_supabase"."time_rule_runs"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_time_rule_run_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."time_rule_profiles" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rule_profiles" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rule_profiles" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rule_profiles" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_rules" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rules" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rules" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rules" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_rule_runs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rule_runs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rule_runs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rule_runs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_rule_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rule_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rule_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rule_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "time_rules_tenant_idx" on "better_supabase"."time_rules" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."time_rule_profiles"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What time-rules declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_time_rules"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"time-rules","level":5,"operations":{"read":"time_rules.read","manage":"time_rules.manage","run":"time_rules.run"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_time_rules"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_time_rules"() to service_role;

-- blocks.time-rules.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."save_time_rule_profile"(tenant uuid, profile jsonb, rules jsonb default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."save_time_rule_profile"($1, $2, $3) $$;
revoke execute on function "api"."save_time_rule_profile"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "api"."save_time_rule_profile"(uuid, jsonb, jsonb) to authenticated, service_role;

create or replace function "api"."get_time_rule_profile"(profile_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_time_rule_profile"($1) $$;
revoke execute on function "api"."get_time_rule_profile"(uuid) from public, anon;
grant execute on function "api"."get_time_rule_profile"(uuid) to authenticated, service_role;

create or replace function "api"."list_time_rule_profiles"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_time_rule_profiles"($1) $$;
revoke execute on function "api"."list_time_rule_profiles"(uuid) from public, anon;
grant execute on function "api"."list_time_rule_profiles"(uuid) to authenticated, service_role;

create or replace function "api"."delete_time_rule_profile"(profile_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_time_rule_profile"($1) $$;
revoke execute on function "api"."delete_time_rule_profile"(uuid) from public, anon;
grant execute on function "api"."delete_time_rule_profile"(uuid) to authenticated, service_role;

create or replace function "api"."unravel_time"(tenant uuid, profile_id uuid, from_date date, to_date date, user_id uuid default null, dry_run boolean default true)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."unravel_time"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."unravel_time"(uuid, uuid, date, date, uuid, boolean) from public, anon;
grant execute on function "api"."unravel_time"(uuid, uuid, date, date, uuid, boolean) to authenticated, service_role;

create or replace function "api"."reverse_time_rule_run"(run_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."reverse_time_rule_run"($1) $$;
revoke execute on function "api"."reverse_time_rule_run"(uuid) from public, anon;
grant execute on function "api"."reverse_time_rule_run"(uuid) to authenticated, service_role;

create or replace function "api"."get_time_rule_run"(run_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_time_rule_run"($1) $$;
revoke execute on function "api"."get_time_rule_run"(uuid) from public, anon;
grant execute on function "api"."get_time_rule_run"(uuid) to authenticated, service_role;

create or replace function "api"."list_time_rule_runs"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_time_rule_runs"($1) $$;
revoke execute on function "api"."list_time_rule_runs"(uuid) from public, anon;
grant execute on function "api"."list_time_rule_runs"(uuid) to authenticated, service_role;

create or replace function "api"."time_rule_totals"(tenant uuid, from_date date, to_date date, user_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."time_rule_totals"($1, $2, $3, $4) $$;
revoke execute on function "api"."time_rule_totals"(uuid, date, date, uuid) from public, anon;
grant execute on function "api"."time_rule_totals"(uuid, date, date, uuid) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_205_time_rules.sql
-- better-supabase module: time-rules
-- @bsb-block-data time-rules
-- @bsb-hash sha256:7f12c91953e0e922aae85713485bf1e8b1ba04afb37b94cc8486570107c629fa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('time-rules', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_205_time_rules.sql
-- better-supabase module: time-rules
-- @bsb-block time-rules@1 managed
-- @bsb-hash sha256:5ed6b3c3558bdf5ab5140109956d22eedab74f0e06ec5610d2788ecf6658fc7f
-- Profiles of ordered rules that turn logged hours into hour types and wage components by weekday, time band, public holiday and weekly total, with a break rule, a dry run that shows which rule claimed each stretch and how it differs from the last run, reversal by run, and totals that feed payroll export.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Time rules: profiles of ordered rules that turn logged hours into hour types
-- and wage components, a dry run that shows which rule claimed each stretch
-- and how it differs from the last run, and reversal by run.

-- A profile of rules that turn logged hours into hour types: the zone the
-- clock is read in, the type minutes get when no rule claims them, an unpaid
-- break taken off long entries, and the country and region whose public
-- holidays the rules read.
-- better_supabase.time_rule_profiles is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."time_rule_profiles" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."time_rule_profiles" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."time_rule_profiles" add column if not exists "name" text constraint bsb_time_rule_profiles_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."time_rule_profiles" add column if not exists "default_type" text not null default 'regular' constraint bsb_time_rule_profiles_default_type_check check (length("default_type") >= 1 and length("default_type") <= 60);
alter table "better_supabase"."time_rule_profiles" add column if not exists "break_after_minutes" integer constraint bsb_time_rule_profiles_break_after_minutes_check check ("break_after_minutes" is null or "break_after_minutes" > 0);
alter table "better_supabase"."time_rule_profiles" add column if not exists "break_minutes" integer constraint bsb_time_rule_profiles_break_minutes_check check ("break_minutes" is null or "break_minutes" > 0);
alter table "better_supabase"."time_rule_profiles" add column if not exists "time_zone" text not null default 'UTC' constraint bsb_time_rule_profiles_time_zone_check check (length("time_zone") >= 1 and length("time_zone") <= 100);
alter table "better_supabase"."time_rule_profiles" add column if not exists "country" char(2) constraint bsb_time_rule_profiles_country_check check ("country" is null or "country" ~ '^[A-Z]{2}$');
alter table "better_supabase"."time_rule_profiles" add column if not exists "region" text constraint bsb_time_rule_profiles_region_check check ("region" is null or "region" ~ '^[A-Z0-9]{1,6}$');
alter table "better_supabase"."time_rule_profiles" add column if not exists "created_by" uuid;
alter table "better_supabase"."time_rule_profiles" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."time_rule_profiles" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "time_rule_profiles_id_idx" on "better_supabase"."time_rule_profiles" ("id");
create unique index if not exists "time_rule_profiles_name_key" on "better_supabase"."time_rule_profiles" ("tenant_id", lower("name"));
alter table "better_supabase"."time_rule_profiles" enable row level security;
grant select on "better_supabase"."time_rule_profiles" to authenticated;
grant all on "better_supabase"."time_rule_profiles" to service_role;
create policy bsb_time_rule_profiles_select on "better_supabase"."time_rule_profiles"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- The rules of a profile in order. The first rule a minute matches claims it:
-- its hour type, its wage component (such as an evening allowance) and its
-- multiplier in basis points (12500 pays 125%). conditions is a JSON object
-- of: weekdays (ISO numbers, 1 Monday to 7 Sunday), from and to (HH:MM in
-- the profile's zone; from after to wraps midnight), publicHoliday (true or
-- false) and weeklyAfterHours (minutes past this many hours in the ISO week).
-- better_supabase.time_rules is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."time_rules" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."time_rules" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."time_rules" add column if not exists "profile_id" uuid references "better_supabase"."time_rule_profiles" ("id") on delete cascade;
alter table "better_supabase"."time_rules" add column if not exists "position" integer constraint bsb_time_rules_position_check check ("position" >= 0);
alter table "better_supabase"."time_rules" add column if not exists "name" text constraint bsb_time_rules_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."time_rules" add column if not exists "hour_type" text constraint bsb_time_rules_hour_type_check check (length("hour_type") >= 1 and length("hour_type") <= 60);
alter table "better_supabase"."time_rules" add column if not exists "component" text constraint bsb_time_rules_component_check check ("component" is null or length("component") >= 1 and length("component") <= 60);
alter table "better_supabase"."time_rules" add column if not exists "multiplier_bps" integer not null default 10000 constraint bsb_time_rules_multiplier_bps_check check ("multiplier_bps" >= 0 and "multiplier_bps" <= 100000);
alter table "better_supabase"."time_rules" add column if not exists "conditions" jsonb not null default '{}'::jsonb constraint bsb_time_rules_conditions_check check (jsonb_typeof("conditions") = 'object');
create index if not exists "time_rules_id_idx" on "better_supabase"."time_rules" ("id");
create index if not exists "time_rules_profile_id_idx" on "better_supabase"."time_rules" ("profile_id");
alter table "better_supabase"."time_rules" enable row level security;
grant select on "better_supabase"."time_rules" to authenticated;
grant all on "better_supabase"."time_rules" to service_role;
create policy bsb_time_rules_select on "better_supabase"."time_rules"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- A run unravels the logged hours of a period, for one person or everyone,
-- by a profile. Raw time entries are never changed: a run only adds lines, and
-- reversing it takes them out of use, so what is paid goes back to the entries.
-- better_supabase.time_rule_runs is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."time_rule_runs" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."time_rule_runs" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."time_rule_runs" add column if not exists "profile_id" uuid references "better_supabase"."time_rule_profiles" ("id") on delete restrict;
alter table "better_supabase"."time_rule_runs" add column if not exists "user_id" uuid;
alter table "better_supabase"."time_rule_runs" add column if not exists "from_date" date;
alter table "better_supabase"."time_rule_runs" add column if not exists "to_date" date;
alter table "better_supabase"."time_rule_runs" add column if not exists "status" text not null default 'applied' constraint bsb_time_rule_runs_status_check check ("status" in ('applied', 'reversed'));
alter table "better_supabase"."time_rule_runs" add column if not exists "minutes" integer not null default 0 constraint bsb_time_rule_runs_minutes_check check ("minutes" >= 0);
alter table "better_supabase"."time_rule_runs" add column if not exists "created_by" uuid;
alter table "better_supabase"."time_rule_runs" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."time_rule_runs" add column if not exists "reversed_by" uuid;
alter table "better_supabase"."time_rule_runs" add column if not exists "reversed_at" timestamptz;
create index if not exists "time_rule_runs_id_idx" on "better_supabase"."time_rule_runs" ("id");
create index if not exists "time_rule_runs_tenant_idx" on "better_supabase"."time_rule_runs" ("tenant_id", "from_date" desc);
create index if not exists "time_rule_runs_profile_idx" on "better_supabase"."time_rule_runs" ("profile_id");
alter table "better_supabase"."time_rule_runs" enable row level security;
grant select on "better_supabase"."time_rule_runs" to authenticated;
grant all on "better_supabase"."time_rule_runs" to service_role;
create policy bsb_time_rule_runs_select on "better_supabase"."time_rule_runs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- One stretch of a time entry that one rule claimed, with the minutes it
-- covers. The rule's name is kept, so a line still says what moved it after
-- the rule is edited or deleted.
-- better_supabase.time_rule_lines is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."time_rule_lines" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."time_rule_lines" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."time_rule_lines" add column if not exists "run_id" uuid;
alter table "better_supabase"."time_rule_lines" add column if not exists "user_id" uuid;
alter table "better_supabase"."time_rule_lines" add column if not exists "entry_id" uuid;
alter table "better_supabase"."time_rule_lines" add column if not exists "on_date" date;
alter table "better_supabase"."time_rule_lines" add column if not exists "starts_at" timestamptz;
alter table "better_supabase"."time_rule_lines" add column if not exists "ends_at" timestamptz;
alter table "better_supabase"."time_rule_lines" add column if not exists "minutes" integer constraint bsb_time_rule_lines_minutes_check check ("minutes" > 0);
alter table "better_supabase"."time_rule_lines" add column if not exists "rule_id" uuid;
alter table "better_supabase"."time_rule_lines" add column if not exists "rule_name" text;
alter table "better_supabase"."time_rule_lines" add column if not exists "hour_type" text;
alter table "better_supabase"."time_rule_lines" add column if not exists "component" text;
alter table "better_supabase"."time_rule_lines" add column if not exists "multiplier_bps" integer not null default 10000;
create index if not exists "time_rule_lines_id_idx" on "better_supabase"."time_rule_lines" ("id");
create index if not exists "time_rule_lines_run_idx" on "better_supabase"."time_rule_lines" ("tenant_id", "run_id");
create index if not exists "time_rule_lines_user_idx" on "better_supabase"."time_rule_lines" ("tenant_id", "user_id", "on_date");
alter table "better_supabase"."time_rule_lines" enable row level security;
grant select on "better_supabase"."time_rule_lines" to authenticated;
grant all on "better_supabase"."time_rule_lines" to service_role;
create policy bsb_time_rule_lines_select on "better_supabase"."time_rule_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- Saves a time rule profile by name, replacing the one with that name.
-- profile: { name, defaultType, breakAfterMinutes, breakMinutes, timeZone,
-- country, region }. rules, when given, replace the profile's rules, in
-- order: [{ name, hourType, component, multiplierBps, conditions }].

create or replace function "better_supabase"."save_time_rule_profile"(tenant uuid, profile jsonb, rules jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_input jsonb := coalesce(save_time_rule_profile.profile, '{}'::jsonb);
  v_row "better_supabase"."time_rule_profiles"%rowtype;
  v_rule jsonb;
  v_position integer := 0;
  v_key text;
  v_day jsonb;
  v_time text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_time_rule_profile.tenant, 'time_rules.manage'), false)) then
    raise exception 'not allowed to manage time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  if nullif(trim(v_input ->> 'name'), '') is null then
    raise exception 'a profile has a name' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end if;
  if save_time_rule_profile.rules is not null and jsonb_typeof(save_time_rule_profile.rules) <> 'array' then
    raise exception 'rules must be a list' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
  end if;
  begin
    perform now() at time zone coalesce(nullif(v_input ->> 'timeZone', ''), 'UTC');
  exception
    when invalid_parameter_value then
      raise exception 'timeZone is not a time zone' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end;
  begin
    insert into "better_supabase"."time_rule_profiles" ("tenant_id", "name", "default_type", "break_after_minutes", "break_minutes", "time_zone", "country", "region", "created_by")
    values (save_time_rule_profile.tenant, trim(v_input ->> 'name'), coalesce(nullif(v_input ->> 'defaultType', ''), 'regular'),
      (v_input ->> 'breakAfterMinutes')::integer, (v_input ->> 'breakMinutes')::integer, coalesce(nullif(v_input ->> 'timeZone', ''), 'UTC'),
      upper(nullif(v_input ->> 'country', '')), upper(nullif(v_input ->> 'region', '')), (select auth.uid()))
    on conflict ("tenant_id", lower("name")) do update set
      "default_type" = excluded."default_type", "break_after_minutes" = excluded."break_after_minutes",
      "break_minutes" = excluded."break_minutes", "time_zone" = excluded."time_zone",
      "country" = excluded."country", "region" = excluded."region", "updated_at" = now()
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'break minutes come as a pair and are above zero, and country is a two-letter code' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end;
  if save_time_rule_profile.rules is not null then
    delete from "better_supabase"."time_rules" x where x."profile_id" = v_row."id";
    for v_rule in select value from jsonb_array_elements(save_time_rule_profile.rules) loop
      if jsonb_typeof(coalesce(v_rule -> 'conditions', '{}'::jsonb)) <> 'object' then
        raise exception 'conditions is an object' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      for v_key in select jsonb_object_keys(coalesce(v_rule -> 'conditions', '{}'::jsonb)) loop
        if v_key not in ('weekdays', 'from', 'to', 'publicHoliday', 'weeklyAfterHours') then
          raise exception 'a condition is weekdays, from, to, publicHoliday or weeklyAfterHours' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
      end loop;
      if v_rule -> 'conditions' ? 'weekdays' then
        if jsonb_typeof(v_rule -> 'conditions' -> 'weekdays') <> 'array' then
          raise exception 'weekdays is a list of ISO weekday numbers, 1 Monday to 7 Sunday' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
        for v_day in select value from jsonb_array_elements(v_rule -> 'conditions' -> 'weekdays') loop
          if jsonb_typeof(v_day) <> 'number' or (v_day #>> '{}') !~ '^[1-7]$' then
            raise exception 'weekdays is a list of ISO weekday numbers, 1 Monday to 7 Sunday' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
          end if;
        end loop;
      end if;
      foreach v_key in array array['from', 'to'] loop
        v_time := v_rule -> 'conditions' ->> v_key;
        if v_rule -> 'conditions' ? v_key and (v_time is null or v_time !~ '^(([01][0-9]|2[0-3]):[0-5][0-9]|24:00)$') then
          raise exception 'from and to are times as HH:MM' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
      end loop;
      if v_rule -> 'conditions' ? 'publicHoliday' and jsonb_typeof(v_rule -> 'conditions' -> 'publicHoliday') <> 'boolean' then
        raise exception 'publicHoliday is true or false' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      if v_rule -> 'conditions' ? 'weeklyAfterHours' and (jsonb_typeof(v_rule -> 'conditions' -> 'weeklyAfterHours') <> 'number'
        or (v_rule -> 'conditions' ->> 'weeklyAfterHours')::numeric < 0) then
        raise exception 'weeklyAfterHours is a number of hours, zero or more' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      begin
        insert into "better_supabase"."time_rules" ("tenant_id", "profile_id", "position", "name", "hour_type", "component", "multiplier_bps", "conditions")
        values (v_row."tenant_id", v_row."id", v_position, coalesce(nullif(trim(v_rule ->> 'name'), ''), ''), coalesce(v_rule ->> 'hourType', ''),
          nullif(v_rule ->> 'component', ''), coalesce((v_rule ->> 'multiplierBps')::integer, 10000), coalesce(v_rule -> 'conditions', '{}'::jsonb));
      exception
        when invalid_text_representation or numeric_value_out_of_range or check_violation then
          raise exception 'a rule has a name and an hour type, and its multiplier is 0 to 100000 basis points' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end;
      v_position := v_position + 1;
    end loop;
  end if;
  null;
  select * into v_row from "better_supabase"."time_rule_profiles" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."save_time_rule_profile"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."save_time_rule_profile"(uuid, jsonb, jsonb) to authenticated, service_role;

-- A profile with its rules.
create or replace function "better_supabase"."get_time_rule_profile"(profile_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_profiles"%rowtype;
begin
  select * into v_row from "better_supabase"."time_rule_profiles" x where x."id" = get_time_rule_profile.profile_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.read'), false)) then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_time_rule_profile"(uuid) from public, anon;
grant execute on function "better_supabase"."get_time_rule_profile"(uuid) to authenticated, service_role;

-- The organization's profiles by name.
create or replace function "better_supabase"."list_time_rule_profiles"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rule_profiles.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name",
      'defaultType', x."default_type", 'breakAfterMinutes', x."break_after_minutes", 'breakMinutes', x."break_minutes",
      'timeZone', x."time_zone", 'country', x."country", 'region', x."region",
      'createdAt', x."created_at", 'updatedAt', x."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = x."id")) order by lower(x."name")), '[]'::jsonb)
    from "better_supabase"."time_rule_profiles" x where x."tenant_id" = list_time_rule_profiles.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_time_rule_profiles"(uuid) from public, anon;
grant execute on function "better_supabase"."list_time_rule_profiles"(uuid) to authenticated, service_role;

-- Deletes a profile and its rules. A profile that runs used is kept: the
-- runs and their lines still name it.
create or replace function "better_supabase"."delete_time_rule_profile"(profile_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_profiles"%rowtype;
  v_result jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."time_rule_profiles" x where x."id" = delete_time_rule_profile.profile_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.manage'), false)) then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  if exists (select 1 from "better_supabase"."time_rule_runs" x where x."profile_id" = v_row."id") then
    raise exception 'runs used this profile; they keep it' using errcode = 'PT409', hint = 'TIME_RULES_PROFILE_IN_USE';
  end if;
  v_result := jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"));
  null;
  delete from "better_supabase"."time_rule_profiles" x where x."id" = v_row."id";
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."delete_time_rule_profile"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_time_rule_profile"(uuid) to authenticated, service_role;

-- The stretches of finished time entries between two dates (in the profile's
-- zone) and which rule claimed each, as a list of { userId, entryId, on,
-- startsAt, endsAt, minutes, ruleId, ruleName, hourType, component,
-- multiplierBps }. Entries count in whole minutes. The weekly total a rule
-- reads is the person's minutes since Monday, breaks left out, so a period
-- that starts mid-week still counts the days before it. It checks no
-- permission: unravel_time does.
create or replace function "better_supabase"."time_rules_evaluate"(tenant uuid, profile_id uuid, from_date date, to_date date, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_profile "better_supabase"."time_rule_profiles"%rowtype;
  v_week_from date;
  v_week_to date;
begin
  select * into v_profile from "better_supabase"."time_rule_profiles" x where x."id" = time_rules_evaluate.profile_id and x."tenant_id" = time_rules_evaluate.tenant;
  if not found then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  v_week_from := date_trunc('week', time_rules_evaluate.from_date)::date;
  v_week_to := (date_trunc('week', time_rules_evaluate.to_date) + interval '6 days')::date;
  return (
    with rule_rows as (
      select y."id" as id, y."position" as position, y."name" as name, y."hour_type" as hour_type,
        y."component" as component, y."multiplier_bps" as multiplier_bps,
        case when y."conditions" ? 'weekdays' then array(select jsonb_array_elements_text(y."conditions" -> 'weekdays')::integer) end as weekdays,
        (y."conditions" ->> 'from')::time as t_from, (y."conditions" ->> 'to')::time as t_to,
        (y."conditions" ->> 'publicHoliday')::boolean as holiday,
        (y."conditions" ->> 'weeklyAfterHours')::numeric * 60 as weekly_after
      from "better_supabase"."time_rules" y where y."profile_id" = v_profile."id"
    ),
    scan as (
      select x."id" as entry_id, x."user_id" as user_id,
        date_trunc('minute', x."started_at") as s_at, date_trunc('minute', x."ended_at") as e_at
      from "better_supabase"."time_entries" x
      where x."tenant_id" = time_rules_evaluate.tenant
        and x."ended_at" is not null and x."archived_at" is null and x."user_id" is not null
        and (time_rules_evaluate.user_id is null or x."user_id" = time_rules_evaluate.user_id)
        and (x."started_at" at time zone v_profile."time_zone")::date between v_week_from and v_week_to
    ),
    raw as (
      select s.entry_id, s.user_id, g.at, row_number() over (partition by s.entry_id order by g.at)::integer as ord,
        (extract(epoch from s.e_at - s.s_at) / 60)::integer as entry_minutes
      from scan s
      cross join lateral generate_series(s.s_at, s.e_at - interval '1 minute', interval '1 minute') g(at)
    ),
    flagged as (
      select w.*, (w.at at time zone v_profile."time_zone") as local_ts,
        (v_profile."break_after_minutes" is not null and w.entry_minutes > v_profile."break_after_minutes"
          and w.ord > w.entry_minutes - v_profile."break_minutes") as is_break
      from raw w
    ),
    counted as (
      select f.*, f.local_ts::date as local_date,
        sum(case when f.is_break then 0 else 1 end) over (partition by f.user_id, date_trunc('week', f.local_ts) order by f.at, f.entry_id rows unbounded preceding) as week_minute
      from flagged f
    ),
    off_days as (select null::date as day, null::text as name where false),
    classified as (
      select c.entry_id, c.user_id, c.at, c.is_break, c.local_date,
        case when c.is_break then 'break' else coalesce(m.hour_type, v_profile."default_type") end as hour_type,
        case when c.is_break then null else m.id end as rule_id,
        case when c.is_break then 'break rule' else coalesce(m.name, 'default') end as rule_name,
        case when c.is_break then null else m.component end as component,
        case when c.is_break then 0 else coalesce(m.multiplier_bps, 10000) end as multiplier_bps
      from counted c
      left join off_days h on h.day = c.local_date
      left join lateral (
        select y.* from rule_rows y
        where not c.is_break
          and (y.weekdays is null or extract(isodow from c.local_ts)::integer = any (y.weekdays))
          and (y.t_from is null or y.t_to is null or case when y.t_from <= y.t_to
            then c.local_ts::time >= y.t_from and c.local_ts::time < y.t_to
            else c.local_ts::time >= y.t_from or c.local_ts::time < y.t_to end)
          and (y.t_from is null or y.t_to is not null or c.local_ts::time >= y.t_from)
          and (y.t_to is null or y.t_from is not null or c.local_ts::time < y.t_to)
          and (y.holiday is null or (h.name is not null) = y.holiday)
          and (y.weekly_after is null or c.week_minute > y.weekly_after)
        order by y.position
        limit 1
      ) m on true
      where c.local_date between time_rules_evaluate.from_date and time_rules_evaluate.to_date
    ),
    islands as (
      select k.*, k.at - (row_number() over (partition by k.entry_id, k.hour_type, k.rule_id, k.rule_name, k.component, k.multiplier_bps order by k.at))::integer * interval '1 minute' as grp
      from classified k
    ),
    spans as (
      select i.entry_id, i.user_id, min(i.local_date) as on_date, min(i.at) as starts_at, max(i.at) + interval '1 minute' as ends_at,
        count(*)::integer as minutes, i.rule_id, i.rule_name, i.hour_type, i.component, i.multiplier_bps
      from islands i
      group by i.entry_id, i.user_id, i.hour_type, i.rule_id, i.rule_name, i.component, i.multiplier_bps, i.grp
    )
    select coalesce(jsonb_agg(jsonb_build_object('userId', s.user_id, 'entryId', s.entry_id, 'on', s.on_date, 'startsAt', s.starts_at,
      'endsAt', s.ends_at, 'minutes', s.minutes, 'ruleId', s.rule_id, 'ruleName', s.rule_name, 'hourType', s.hour_type,
      'component', s.component, 'multiplierBps', s.multiplier_bps) order by s.user_id, s.starts_at), '[]'::jsonb)
    from spans s
  );
end;
$$;
revoke execute on function "better_supabase"."time_rules_evaluate"(uuid, uuid, date, date, uuid) from public, anon, authenticated;

-- Unravels the logged hours of a period by a profile, for one person or
-- everyone. A dry run (the default) saves nothing: it returns the lines, the
-- minutes per person and hour type, the minutes each rule claimed, and how the
-- result differs from the lines an earlier applied run left in the period.
-- Without dry_run it saves a run with its lines; a period an applied run
-- already covers must be reversed first.
create or replace function "better_supabase"."unravel_time"(tenant uuid, profile_id uuid, from_date date, to_date date, user_id uuid default null, dry_run boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_profile "better_supabase"."time_rule_profiles"%rowtype;
  v_spans jsonb;
  v_previous uuid;
  v_diff jsonb;
  v_run "better_supabase"."time_rule_runs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', unravel_time.tenant, 'time_rules.run'), false)) then
    raise exception 'not allowed to run time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  select * into v_profile from "better_supabase"."time_rule_profiles" x where x."id" = unravel_time.profile_id and x."tenant_id" = unravel_time.tenant;
  if not found then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  if unravel_time.from_date is null or unravel_time.to_date is null or unravel_time.to_date < unravel_time.from_date
    or unravel_time.to_date - unravel_time.from_date >= 93 then
    raise exception 'the period runs from a date to a later one, at most 93 days' using errcode = '22023', hint = 'TIME_RULES_PERIOD_INVALID';
  end if;
  v_spans := "better_supabase"."time_rules_evaluate"(unravel_time.tenant, unravel_time.profile_id, unravel_time.from_date, unravel_time.to_date, unravel_time.user_id);
  select x."id" into v_previous from "better_supabase"."time_rule_runs" x
    where x."tenant_id" = unravel_time.tenant and x."status" = 'applied'
      and x."from_date" <= unravel_time.to_date and x."to_date" >= unravel_time.from_date
      and (unravel_time.user_id is null or x."user_id" is null or x."user_id" = unravel_time.user_id)
    order by x."created_at" desc limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('userId', d.user_id, 'on', d.day, 'hourType', d.hour_type,
      'before', d.before, 'after', d.after, 'delta', d.after - d.before) order by d.user_id, d.day, d.hour_type), '[]'::jsonb)
  into v_diff
  from (
    select coalesce(b.user_id, a.user_id) as user_id, coalesce(b.day, a.day) as day, coalesce(b.hour_type, a.hour_type) as hour_type,
      coalesce(b.minutes, 0)::integer as before, coalesce(a.minutes, 0)::integer as after
    from (
      select y."user_id" as user_id, y."on_date" as day, y."hour_type" as hour_type, sum(y."minutes") as minutes
      from "better_supabase"."time_rule_lines" y join "better_supabase"."time_rule_runs" x on x."tenant_id" = y."tenant_id" and x."id" = y."run_id"
      where y."tenant_id" = unravel_time.tenant and x."status" = 'applied'
        and y."on_date" between unravel_time.from_date and unravel_time.to_date
        and (unravel_time.user_id is null or y."user_id" = unravel_time.user_id)
      group by y."user_id", y."on_date", y."hour_type"
    ) b
    full join (
      select s."userId" as user_id, s."on" as day, s."hourType" as hour_type, sum(s.minutes) as minutes
      from jsonb_to_recordset(v_spans) as s("userId" uuid, "on" date, "hourType" text, minutes integer)
      group by s."userId", s."on", s."hourType"
    ) a on a.user_id = b.user_id and a.day = b.day and a.hour_type = b.hour_type
  ) d
  where d.before <> d.after;
  if not unravel_time.dry_run then
    if v_previous is not null then
      raise exception 'an applied run already covers part of this period; reverse it first' using errcode = 'PT409', hint = 'TIME_RULES_RUN_OVERLAPS';
    end if;
    insert into "better_supabase"."time_rule_runs" ("tenant_id", "profile_id", "user_id", "from_date", "to_date", "minutes", "created_by")
    values (unravel_time.tenant, v_profile."id", unravel_time.user_id, unravel_time.from_date, unravel_time.to_date,
      (select coalesce(sum(s.minutes) filter (where s."hourType" <> 'break'), 0) from jsonb_to_recordset(v_spans) as s("hourType" text, minutes integer)),
      (select auth.uid()))
    returning * into v_run;
    insert into "better_supabase"."time_rule_lines" ("tenant_id", "run_id", "user_id", "entry_id", "on_date", "starts_at", "ends_at", "minutes", "rule_id", "rule_name", "hour_type", "component", "multiplier_bps")
    select v_run."tenant_id", v_run."id", s."userId", s."entryId", s."on", s."startsAt", s."endsAt", s.minutes, s."ruleId", s."ruleName", s."hourType", s.component, s."multiplierBps"
    from jsonb_to_recordset(v_spans) as s("userId" uuid, "entryId" uuid, "on" date, "startsAt" timestamptz, "endsAt" timestamptz, minutes integer,
      "ruleId" uuid, "ruleName" text, "hourType" text, component text, "multiplierBps" integer);
    null;
  end if;
  return jsonb_build_object(
    'dryRun', unravel_time.dry_run,
    'runId', v_run."id",
    'profileId', v_profile."id",
    'fromDate', unravel_time.from_date,
    'toDate', unravel_time.to_date,
    'previousRunId', v_previous,
    'lines', v_spans,
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('userId', t.user_id, 'hourType', t.hour_type, 'component', t.component,
        'multiplierBps', t.multiplier_bps, 'minutes', t.minutes) order by t.user_id, t.hour_type, t.component nulls first), '[]'::jsonb)
      from (select s."userId" as user_id, s."hourType" as hour_type, s.component, s."multiplierBps" as multiplier_bps, sum(s.minutes)::integer as minutes
        from jsonb_to_recordset(v_spans) as s("userId" uuid, "hourType" text, component text, "multiplierBps" integer, minutes integer)
        group by s."userId", s."hourType", s.component, s."multiplierBps") t),
    'rules', (select coalesce(jsonb_agg(jsonb_build_object('ruleId', t.rule_id, 'name', t.name, 'minutes', t.minutes) order by t.minutes desc, t.name), '[]'::jsonb)
      from (select s."ruleId" as rule_id, s."ruleName" as name, sum(s.minutes)::integer as minutes
        from jsonb_to_recordset(v_spans) as s("ruleId" uuid, "ruleName" text, minutes integer)
        group by s."ruleId", s."ruleName") t),
    'diff', v_diff);
end;
$$;
revoke execute on function "better_supabase"."unravel_time"(uuid, uuid, date, date, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."unravel_time"(uuid, uuid, date, date, uuid, boolean) to authenticated, service_role;

-- Takes a run out of use. Its lines stay for the record; the time entries it
-- was built from were never changed. A reversed run cannot be applied again.
create or replace function "better_supabase"."reverse_time_rule_run"(run_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_runs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."time_rule_runs" x where x."id" = reverse_time_rule_run.run_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.run'), false)) then
    raise exception 'no such time rule run you can read' using errcode = 'P0002', hint = 'TIME_RULES_RUN_NOT_FOUND';
  end if;
  if v_row."status" = 'reversed' then
    raise exception 'the run is already reversed' using errcode = 'PT409', hint = 'TIME_RULES_RUN_REVERSED';
  end if;
  update "better_supabase"."time_rule_runs" x set "status" = 'reversed', "reversed_at" = now(), "reversed_by" = (select auth.uid())
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'profileId', v_row."profile_id",
      'userId', v_row."user_id", 'fromDate', v_row."from_date", 'toDate', v_row."to_date",
      'status', v_row."status", 'minutes', v_row."minutes", 'createdAt', v_row."created_at",
      'reversedAt', v_row."reversed_at");
end;
$$;
revoke execute on function "better_supabase"."reverse_time_rule_run"(uuid) from public, anon;
grant execute on function "better_supabase"."reverse_time_rule_run"(uuid) to authenticated, service_role;

-- A run with its lines.
create or replace function "better_supabase"."get_time_rule_run"(run_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_runs"%rowtype;
begin
  select * into v_row from "better_supabase"."time_rule_runs" x where x."id" = get_time_rule_run.run_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'time_rules.read'), false)) then
    raise exception 'no such time rule run you can read' using errcode = 'P0002', hint = 'TIME_RULES_RUN_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'profileId', v_row."profile_id",
      'userId', v_row."user_id", 'fromDate', v_row."from_date", 'toDate', v_row."to_date",
      'status', v_row."status", 'minutes', v_row."minutes", 'createdAt', v_row."created_at",
      'reversedAt', v_row."reversed_at") || jsonb_build_object('lines', (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'userId', y."user_id", 'entryId', y."entry_id", 'on', y."on_date",
      'startsAt', y."starts_at", 'endsAt', y."ends_at", 'minutes', y."minutes", 'ruleId', y."rule_id", 'ruleName', y."rule_name",
      'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps") order by y."user_id", y."starts_at"), '[]'::jsonb)
    from "better_supabase"."time_rule_lines" y where y."tenant_id" = v_row."tenant_id" and y."run_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_time_rule_run"(uuid) from public, anon;
grant execute on function "better_supabase"."get_time_rule_run"(uuid) to authenticated, service_role;

-- The organization's runs, newest first.
create or replace function "better_supabase"."list_time_rule_runs"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rule_runs.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'profileId', x."profile_id",
      'userId', x."user_id", 'fromDate', x."from_date", 'toDate', x."to_date",
      'status', x."status", 'minutes', x."minutes", 'createdAt', x."created_at",
      'reversedAt', x."reversed_at") order by x."created_at" desc), '[]'::jsonb)
    from "better_supabase"."time_rule_runs" x where x."tenant_id" = list_time_rule_runs.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_time_rule_runs"(uuid) from public, anon;
grant execute on function "better_supabase"."list_time_rule_runs"(uuid) to authenticated, service_role;

-- What applied runs leave for the days between two dates, per person, hour
-- type and wage component. Breaks are left out. This is what payroll export
-- and invoice suggestions read.
create or replace function "better_supabase"."time_rule_totals"(tenant uuid, from_date date, to_date date, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', time_rule_totals.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('userId', t.user_id, 'hourType', t.hour_type, 'component', t.component,
      'multiplierBps', t.multiplier_bps, 'minutes', t.minutes) order by t.user_id, t.hour_type, t.component nulls first), '[]'::jsonb)
    from (
      select y."user_id" as user_id, y."hour_type" as hour_type, y."component" as component,
        y."multiplier_bps" as multiplier_bps, sum(y."minutes")::integer as minutes
      from "better_supabase"."time_rule_lines" y join "better_supabase"."time_rule_runs" x on x."tenant_id" = y."tenant_id" and x."id" = y."run_id"
      where y."tenant_id" = time_rule_totals.tenant and x."status" = 'applied' and y."hour_type" <> 'break'
        and y."on_date" between time_rule_totals.from_date and time_rule_totals.to_date
        and (time_rule_totals.user_id is null or y."user_id" = time_rule_totals.user_id)
      group by y."user_id", y."hour_type", y."component", y."multiplier_bps"
    ) t
  );
end;
$$;
revoke execute on function "better_supabase"."time_rule_totals"(uuid, date, date, uuid) from public, anon;
grant execute on function "better_supabase"."time_rule_totals"(uuid, date, date, uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."time_rule_profiles" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rule_profiles" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rule_profiles" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rule_profiles" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_rules" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rules" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rules" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rules" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_rule_runs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rule_runs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rule_runs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rule_runs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_rule_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rule_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rule_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rule_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index if not exists "time_rules_tenant_idx" on "better_supabase"."time_rules" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."time_rule_profiles"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What time-rules declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_time_rules"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"time-rules","level":5,"operations":{"read":"time_rules.read","manage":"time_rules.manage","run":"time_rules.run"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_time_rules"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_time_rules"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_205_time_rules.sql
-- better-supabase module: time-rules
-- @bsb-block-data time-rules
-- @bsb-hash sha256:7f12c91953e0e922aae85713485bf1e8b1ba04afb37b94cc8486570107c629fa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('time-rules', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_205_time_rules.sql
-- better-supabase module: time-rules
-- @bsb-block time-rules@1 managed
-- @bsb-hash sha256:7a71674fa7fa0b8c6771af00304636f3713859895fb68be2d14ae23d48bda33c
-- Profiles of ordered rules that turn logged hours into hour types and wage components by weekday, time band, public holiday and weekly total, with a break rule, a dry run that shows which rule claimed each stretch and how it differs from the last run, reversal by run, and totals that feed payroll export.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Time rules: profiles of ordered rules that turn logged hours into hour types
-- and wage components, a dry run that shows which rule claimed each stretch
-- and how it differs from the last run, and reversal by run.

-- A profile of rules that turn logged hours into hour types: the zone the
-- clock is read in, the type minutes get when no rule claims them, an unpaid
-- break taken off long entries, and the country and region whose public
-- holidays the rules read.
create table "better_supabase"."time_rule_profiles" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "name" text not null constraint bsb_time_rule_profiles_name_check check (length("name") >= 1 and length("name") <= 200),
  "default_type" text not null default 'regular' constraint bsb_time_rule_profiles_default_type_check check (length("default_type") >= 1 and length("default_type") <= 60),
  "break_after_minutes" integer constraint bsb_time_rule_profiles_break_after_minutes_check check ("break_after_minutes" is null or "break_after_minutes" > 0),
  "break_minutes" integer constraint bsb_time_rule_profiles_break_minutes_check check ("break_minutes" is null or "break_minutes" > 0),
  "time_zone" text not null default 'UTC' constraint bsb_time_rule_profiles_time_zone_check check (length("time_zone") >= 1 and length("time_zone") <= 100),
  "country" char(2) constraint bsb_time_rule_profiles_country_check check ("country" is null or "country" ~ '^[A-Z]{2}$'),
  "region" text constraint bsb_time_rule_profiles_region_check check ("region" is null or "region" ~ '^[A-Z0-9]{1,6}$'),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_time_rule_profiles_check check (("break_after_minutes" is null) = ("break_minutes" is null))
);
create unique index "time_rule_profiles_name_key" on "better_supabase"."time_rule_profiles" ("org_id", lower("name"));
alter table "better_supabase"."time_rule_profiles" enable row level security;
revoke all on "better_supabase"."time_rule_profiles" from public, anon, authenticated;
grant select on "better_supabase"."time_rule_profiles" to authenticated;
grant all on "better_supabase"."time_rule_profiles" to service_role;
create policy bsb_time_rule_profiles_read on "better_supabase"."time_rule_profiles"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- The rules of a profile in order. The first rule a minute matches claims it:
-- its hour type, its wage component (such as an evening allowance) and its
-- multiplier in basis points (12500 pays 125%). conditions is a JSON object
-- of: weekdays (ISO numbers, 1 Monday to 7 Sunday), from and to (HH:MM in
-- the profile's zone; from after to wraps midnight), publicHoliday (true or
-- false) and weeklyAfterHours (minutes past this many hours in the ISO week).
create table "better_supabase"."time_rules" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "profile_id" uuid not null references "better_supabase"."time_rule_profiles" ("id") on delete cascade,
  "position" integer not null constraint bsb_time_rules_position_check check ("position" >= 0),
  "name" text not null constraint bsb_time_rules_name_check check (length("name") >= 1 and length("name") <= 200),
  "hour_type" text not null constraint bsb_time_rules_hour_type_check check (length("hour_type") >= 1 and length("hour_type") <= 60),
  "component" text constraint bsb_time_rules_component_check check ("component" is null or length("component") >= 1 and length("component") <= 60),
  "multiplier_bps" integer not null default 10000 constraint bsb_time_rules_multiplier_bps_check check ("multiplier_bps" >= 0 and "multiplier_bps" <= 100000),
  "conditions" jsonb not null default '{}'::jsonb constraint bsb_time_rules_conditions_check check (jsonb_typeof("conditions") = 'object'),
  unique ("profile_id", "position")
);
alter table "better_supabase"."time_rules" enable row level security;
revoke all on "better_supabase"."time_rules" from public, anon, authenticated;
grant select on "better_supabase"."time_rules" to authenticated;
grant all on "better_supabase"."time_rules" to service_role;
create policy bsb_time_rules_read on "better_supabase"."time_rules"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- A run unravels the logged hours of a period, for one person or everyone,
-- by a profile. Raw time entries are never changed: a run only adds lines, and
-- reversing it takes them out of use, so what is paid goes back to the entries.
create table "better_supabase"."time_rule_runs" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "profile_id" uuid not null references "better_supabase"."time_rule_profiles" ("id") on delete restrict,
  "user_id" uuid,
  "from_date" date not null,
  "to_date" date not null,
  "status" text not null default 'applied' constraint bsb_time_rule_runs_status_check check ("status" in ('applied', 'reversed')),
  "minutes" integer not null default 0 constraint bsb_time_rule_runs_minutes_check check ("minutes" >= 0),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "reversed_by" uuid,
  "reversed_at" timestamptz,
  constraint bsb_time_rule_runs_check check ("to_date" >= "from_date"),
  constraint bsb_time_rule_runs_check1 check (("status" = 'reversed') = ("reversed_at" is not null)),
  unique ("org_id", "id")
);
create index "time_rule_runs_tenant_idx" on "better_supabase"."time_rule_runs" ("org_id", "from_date" desc);
create index "time_rule_runs_profile_idx" on "better_supabase"."time_rule_runs" ("profile_id");
alter table "better_supabase"."time_rule_runs" enable row level security;
revoke all on "better_supabase"."time_rule_runs" from public, anon, authenticated;
grant select on "better_supabase"."time_rule_runs" to authenticated;
grant all on "better_supabase"."time_rule_runs" to service_role;
create policy bsb_time_rule_runs_read on "better_supabase"."time_rule_runs"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- One stretch of a time entry that one rule claimed, with the minutes it
-- covers. The rule's name is kept, so a line still says what moved it after
-- the rule is edited or deleted.
create table "better_supabase"."time_rule_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "run_id" uuid not null,
  "user_id" uuid not null,
  "entry_id" uuid not null,
  "on_date" date not null,
  "starts_at" timestamptz not null,
  "ends_at" timestamptz not null,
  "minutes" integer not null constraint bsb_time_rule_lines_minutes_check check ("minutes" > 0),
  "rule_id" uuid,
  "rule_name" text not null,
  "hour_type" text not null,
  "component" text,
  "multiplier_bps" integer not null default 10000,
  foreign key ("org_id", "run_id") references "better_supabase"."time_rule_runs" ("org_id", "id") on delete cascade
);
create index "time_rule_lines_run_idx" on "better_supabase"."time_rule_lines" ("org_id", "run_id");
create index "time_rule_lines_user_idx" on "better_supabase"."time_rule_lines" ("org_id", "user_id", "on_date");
alter table "better_supabase"."time_rule_lines" enable row level security;
revoke all on "better_supabase"."time_rule_lines" from public, anon, authenticated;
grant select on "better_supabase"."time_rule_lines" to authenticated;
grant all on "better_supabase"."time_rule_lines" to service_role;
create policy bsb_time_rule_lines_read on "better_supabase"."time_rule_lines"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))));

-- Saves a time rule profile by name, replacing the one with that name.
-- profile: { name, defaultType, breakAfterMinutes, breakMinutes, timeZone,
-- country, region }. rules, when given, replace the profile's rules, in
-- order: [{ name, hourType, component, multiplierBps, conditions }].

create or replace function "better_supabase"."save_time_rule_profile"(tenant uuid, profile jsonb, rules jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_input jsonb := coalesce(save_time_rule_profile.profile, '{}'::jsonb);
  v_row "better_supabase"."time_rule_profiles"%rowtype;
  v_rule jsonb;
  v_position integer := 0;
  v_key text;
  v_day jsonb;
  v_time text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_time_rule_profile.tenant, 'time_rules.manage'), false)) then
    raise exception 'not allowed to manage time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  if nullif(trim(v_input ->> 'name'), '') is null then
    raise exception 'a profile has a name' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end if;
  if save_time_rule_profile.rules is not null and jsonb_typeof(save_time_rule_profile.rules) <> 'array' then
    raise exception 'rules must be a list' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
  end if;
  begin
    perform now() at time zone coalesce(nullif(v_input ->> 'timeZone', ''), 'UTC');
  exception
    when invalid_parameter_value then
      raise exception 'timeZone is not a time zone' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end;
  begin
    insert into "better_supabase"."time_rule_profiles" ("org_id", "name", "default_type", "break_after_minutes", "break_minutes", "time_zone", "country", "region", "created_by")
    values (save_time_rule_profile.tenant, trim(v_input ->> 'name'), coalesce(nullif(v_input ->> 'defaultType', ''), 'regular'),
      (v_input ->> 'breakAfterMinutes')::integer, (v_input ->> 'breakMinutes')::integer, coalesce(nullif(v_input ->> 'timeZone', ''), 'UTC'),
      upper(nullif(v_input ->> 'country', '')), upper(nullif(v_input ->> 'region', '')), (select auth.uid()))
    on conflict ("org_id", lower("name")) do update set
      "default_type" = excluded."default_type", "break_after_minutes" = excluded."break_after_minutes",
      "break_minutes" = excluded."break_minutes", "time_zone" = excluded."time_zone",
      "country" = excluded."country", "region" = excluded."region", "updated_at" = now()
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'break minutes come as a pair and are above zero, and country is a two-letter code' using errcode = '22023', hint = 'TIME_RULES_PROFILE_INVALID';
  end;
  if save_time_rule_profile.rules is not null then
    delete from "better_supabase"."time_rules" x where x."profile_id" = v_row."id";
    for v_rule in select value from jsonb_array_elements(save_time_rule_profile.rules) loop
      if jsonb_typeof(coalesce(v_rule -> 'conditions', '{}'::jsonb)) <> 'object' then
        raise exception 'conditions is an object' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      for v_key in select jsonb_object_keys(coalesce(v_rule -> 'conditions', '{}'::jsonb)) loop
        if v_key not in ('weekdays', 'from', 'to', 'publicHoliday', 'weeklyAfterHours') then
          raise exception 'a condition is weekdays, from, to, publicHoliday or weeklyAfterHours' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
      end loop;
      if v_rule -> 'conditions' ? 'weekdays' then
        if jsonb_typeof(v_rule -> 'conditions' -> 'weekdays') <> 'array' then
          raise exception 'weekdays is a list of ISO weekday numbers, 1 Monday to 7 Sunday' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
        for v_day in select value from jsonb_array_elements(v_rule -> 'conditions' -> 'weekdays') loop
          if jsonb_typeof(v_day) <> 'number' or (v_day #>> '{}') !~ '^[1-7]$' then
            raise exception 'weekdays is a list of ISO weekday numbers, 1 Monday to 7 Sunday' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
          end if;
        end loop;
      end if;
      foreach v_key in array array['from', 'to'] loop
        v_time := v_rule -> 'conditions' ->> v_key;
        if v_rule -> 'conditions' ? v_key and (v_time is null or v_time !~ '^(([01][0-9]|2[0-3]):[0-5][0-9]|24:00)$') then
          raise exception 'from and to are times as HH:MM' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
        end if;
      end loop;
      if v_rule -> 'conditions' ? 'publicHoliday' and jsonb_typeof(v_rule -> 'conditions' -> 'publicHoliday') <> 'boolean' then
        raise exception 'publicHoliday is true or false' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      if v_rule -> 'conditions' ? 'weeklyAfterHours' and (jsonb_typeof(v_rule -> 'conditions' -> 'weeklyAfterHours') <> 'number'
        or (v_rule -> 'conditions' ->> 'weeklyAfterHours')::numeric < 0) then
        raise exception 'weeklyAfterHours is a number of hours, zero or more' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end if;
      begin
        insert into "better_supabase"."time_rules" ("org_id", "profile_id", "position", "name", "hour_type", "component", "multiplier_bps", "conditions")
        values (v_row."org_id", v_row."id", v_position, coalesce(nullif(trim(v_rule ->> 'name'), ''), ''), coalesce(v_rule ->> 'hourType', ''),
          nullif(v_rule ->> 'component', ''), coalesce((v_rule ->> 'multiplierBps')::integer, 10000), coalesce(v_rule -> 'conditions', '{}'::jsonb));
      exception
        when invalid_text_representation or numeric_value_out_of_range or check_violation then
          raise exception 'a rule has a name and an hour type, and its multiplier is 0 to 100000 basis points' using errcode = '22023', hint = 'TIME_RULES_RULE_INVALID';
      end;
      v_position := v_position + 1;
    end loop;
  end if;
  null;
  select * into v_row from "better_supabase"."time_rule_profiles" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."save_time_rule_profile"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."save_time_rule_profile"(uuid, jsonb, jsonb) to authenticated, service_role;

-- A profile with its rules.
create or replace function "better_supabase"."get_time_rule_profile"(profile_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_profiles"%rowtype;
begin
  select * into v_row from "better_supabase"."time_rule_profiles" x where x."id" = get_time_rule_profile.profile_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'time_rules.read'), false)) then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_time_rule_profile"(uuid) from public, anon;
grant execute on function "better_supabase"."get_time_rule_profile"(uuid) to authenticated, service_role;

-- The organization's profiles by name.
create or replace function "better_supabase"."list_time_rule_profiles"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rule_profiles.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name",
      'defaultType', x."default_type", 'breakAfterMinutes', x."break_after_minutes", 'breakMinutes', x."break_minutes",
      'timeZone', x."time_zone", 'country', x."country", 'region', x."region",
      'createdAt', x."created_at", 'updatedAt', x."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = x."id")) order by lower(x."name")), '[]'::jsonb)
    from "better_supabase"."time_rule_profiles" x where x."org_id" = list_time_rule_profiles.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_time_rule_profiles"(uuid) from public, anon;
grant execute on function "better_supabase"."list_time_rule_profiles"(uuid) to authenticated, service_role;

-- Deletes a profile and its rules. A profile that runs used is kept: the
-- runs and their lines still name it.
create or replace function "better_supabase"."delete_time_rule_profile"(profile_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_profiles"%rowtype;
  v_result jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."time_rule_profiles" x where x."id" = delete_time_rule_profile.profile_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'time_rules.manage'), false)) then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  if exists (select 1 from "better_supabase"."time_rule_runs" x where x."profile_id" = v_row."id") then
    raise exception 'runs used this profile; they keep it' using errcode = 'PT409', hint = 'TIME_RULES_PROFILE_IN_USE';
  end if;
  v_result := jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'name', v_row."name",
      'defaultType', v_row."default_type", 'breakAfterMinutes', v_row."break_after_minutes", 'breakMinutes', v_row."break_minutes",
      'timeZone', v_row."time_zone", 'country', v_row."country", 'region', v_row."region",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at",
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'name', y."name",
        'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps",
        'conditions', y."conditions") order by y."position"), '[]'::jsonb)
        from "better_supabase"."time_rules" y where y."profile_id" = v_row."id"));
  null;
  delete from "better_supabase"."time_rule_profiles" x where x."id" = v_row."id";
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."delete_time_rule_profile"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_time_rule_profile"(uuid) to authenticated, service_role;

-- The stretches of finished time entries between two dates (in the profile's
-- zone) and which rule claimed each, as a list of { userId, entryId, on,
-- startsAt, endsAt, minutes, ruleId, ruleName, hourType, component,
-- multiplierBps }. Entries count in whole minutes. The weekly total a rule
-- reads is the person's minutes since Monday, breaks left out, so a period
-- that starts mid-week still counts the days before it. It checks no
-- permission: unravel_time does.
create or replace function "better_supabase"."time_rules_evaluate"(tenant uuid, profile_id uuid, from_date date, to_date date, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_profile "better_supabase"."time_rule_profiles"%rowtype;
  v_week_from date;
  v_week_to date;
begin
  select * into v_profile from "better_supabase"."time_rule_profiles" x where x."id" = time_rules_evaluate.profile_id and x."org_id" = time_rules_evaluate.tenant;
  if not found then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  v_week_from := date_trunc('week', time_rules_evaluate.from_date)::date;
  v_week_to := (date_trunc('week', time_rules_evaluate.to_date) + interval '6 days')::date;
  return (
    with rule_rows as (
      select y."id" as id, y."position" as position, y."name" as name, y."hour_type" as hour_type,
        y."component" as component, y."multiplier_bps" as multiplier_bps,
        case when y."conditions" ? 'weekdays' then array(select jsonb_array_elements_text(y."conditions" -> 'weekdays')::integer) end as weekdays,
        (y."conditions" ->> 'from')::time as t_from, (y."conditions" ->> 'to')::time as t_to,
        (y."conditions" ->> 'publicHoliday')::boolean as holiday,
        (y."conditions" ->> 'weeklyAfterHours')::numeric * 60 as weekly_after
      from "better_supabase"."time_rules" y where y."profile_id" = v_profile."id"
    ),
    scan as (
      select x."id" as entry_id, x."user_id" as user_id,
        date_trunc('minute', x."started_at") as s_at, date_trunc('minute', x."ended_at") as e_at
      from "better_supabase"."time_entries" x
      where x."org_id" = time_rules_evaluate.tenant
        and x."ended_at" is not null and x."archived_at" is null and x."user_id" is not null
        and (time_rules_evaluate.user_id is null or x."user_id" = time_rules_evaluate.user_id)
        and (x."started_at" at time zone v_profile."time_zone")::date between v_week_from and v_week_to
    ),
    raw as (
      select s.entry_id, s.user_id, g.at, row_number() over (partition by s.entry_id order by g.at)::integer as ord,
        (extract(epoch from s.e_at - s.s_at) / 60)::integer as entry_minutes
      from scan s
      cross join lateral generate_series(s.s_at, s.e_at - interval '1 minute', interval '1 minute') g(at)
    ),
    flagged as (
      select w.*, (w.at at time zone v_profile."time_zone") as local_ts,
        (v_profile."break_after_minutes" is not null and w.entry_minutes > v_profile."break_after_minutes"
          and w.ord > w.entry_minutes - v_profile."break_minutes") as is_break
      from raw w
    ),
    counted as (
      select f.*, f.local_ts::date as local_date,
        sum(case when f.is_break then 0 else 1 end) over (partition by f.user_id, date_trunc('week', f.local_ts) order by f.at, f.entry_id rows unbounded preceding) as week_minute
      from flagged f
    ),
    off_days as (select null::date as day, null::text as name where false),
    classified as (
      select c.entry_id, c.user_id, c.at, c.is_break, c.local_date,
        case when c.is_break then 'break' else coalesce(m.hour_type, v_profile."default_type") end as hour_type,
        case when c.is_break then null else m.id end as rule_id,
        case when c.is_break then 'break rule' else coalesce(m.name, 'default') end as rule_name,
        case when c.is_break then null else m.component end as component,
        case when c.is_break then 0 else coalesce(m.multiplier_bps, 10000) end as multiplier_bps
      from counted c
      left join off_days h on h.day = c.local_date
      left join lateral (
        select y.* from rule_rows y
        where not c.is_break
          and (y.weekdays is null or extract(isodow from c.local_ts)::integer = any (y.weekdays))
          and (y.t_from is null or y.t_to is null or case when y.t_from <= y.t_to
            then c.local_ts::time >= y.t_from and c.local_ts::time < y.t_to
            else c.local_ts::time >= y.t_from or c.local_ts::time < y.t_to end)
          and (y.t_from is null or y.t_to is not null or c.local_ts::time >= y.t_from)
          and (y.t_to is null or y.t_from is not null or c.local_ts::time < y.t_to)
          and (y.holiday is null or (h.name is not null) = y.holiday)
          and (y.weekly_after is null or c.week_minute > y.weekly_after)
        order by y.position
        limit 1
      ) m on true
      where c.local_date between time_rules_evaluate.from_date and time_rules_evaluate.to_date
    ),
    islands as (
      select k.*, k.at - (row_number() over (partition by k.entry_id, k.hour_type, k.rule_id, k.rule_name, k.component, k.multiplier_bps order by k.at))::integer * interval '1 minute' as grp
      from classified k
    ),
    spans as (
      select i.entry_id, i.user_id, min(i.local_date) as on_date, min(i.at) as starts_at, max(i.at) + interval '1 minute' as ends_at,
        count(*)::integer as minutes, i.rule_id, i.rule_name, i.hour_type, i.component, i.multiplier_bps
      from islands i
      group by i.entry_id, i.user_id, i.hour_type, i.rule_id, i.rule_name, i.component, i.multiplier_bps, i.grp
    )
    select coalesce(jsonb_agg(jsonb_build_object('userId', s.user_id, 'entryId', s.entry_id, 'on', s.on_date, 'startsAt', s.starts_at,
      'endsAt', s.ends_at, 'minutes', s.minutes, 'ruleId', s.rule_id, 'ruleName', s.rule_name, 'hourType', s.hour_type,
      'component', s.component, 'multiplierBps', s.multiplier_bps) order by s.user_id, s.starts_at), '[]'::jsonb)
    from spans s
  );
end;
$$;
revoke execute on function "better_supabase"."time_rules_evaluate"(uuid, uuid, date, date, uuid) from public, anon, authenticated;

-- Unravels the logged hours of a period by a profile, for one person or
-- everyone. A dry run (the default) saves nothing: it returns the lines, the
-- minutes per person and hour type, the minutes each rule claimed, and how the
-- result differs from the lines an earlier applied run left in the period.
-- Without dry_run it saves a run with its lines; a period an applied run
-- already covers must be reversed first.
create or replace function "better_supabase"."unravel_time"(tenant uuid, profile_id uuid, from_date date, to_date date, user_id uuid default null, dry_run boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_profile "better_supabase"."time_rule_profiles"%rowtype;
  v_spans jsonb;
  v_previous uuid;
  v_diff jsonb;
  v_run "better_supabase"."time_rule_runs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', unravel_time.tenant, 'time_rules.run'), false)) then
    raise exception 'not allowed to run time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  select * into v_profile from "better_supabase"."time_rule_profiles" x where x."id" = unravel_time.profile_id and x."org_id" = unravel_time.tenant;
  if not found then
    raise exception 'no such time rule profile you can read' using errcode = 'P0002', hint = 'TIME_RULES_PROFILE_NOT_FOUND';
  end if;
  if unravel_time.from_date is null or unravel_time.to_date is null or unravel_time.to_date < unravel_time.from_date
    or unravel_time.to_date - unravel_time.from_date >= 93 then
    raise exception 'the period runs from a date to a later one, at most 93 days' using errcode = '22023', hint = 'TIME_RULES_PERIOD_INVALID';
  end if;
  v_spans := "better_supabase"."time_rules_evaluate"(unravel_time.tenant, unravel_time.profile_id, unravel_time.from_date, unravel_time.to_date, unravel_time.user_id);
  select x."id" into v_previous from "better_supabase"."time_rule_runs" x
    where x."org_id" = unravel_time.tenant and x."status" = 'applied'
      and x."from_date" <= unravel_time.to_date and x."to_date" >= unravel_time.from_date
      and (unravel_time.user_id is null or x."user_id" is null or x."user_id" = unravel_time.user_id)
    order by x."created_at" desc limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('userId', d.user_id, 'on', d.day, 'hourType', d.hour_type,
      'before', d.before, 'after', d.after, 'delta', d.after - d.before) order by d.user_id, d.day, d.hour_type), '[]'::jsonb)
  into v_diff
  from (
    select coalesce(b.user_id, a.user_id) as user_id, coalesce(b.day, a.day) as day, coalesce(b.hour_type, a.hour_type) as hour_type,
      coalesce(b.minutes, 0)::integer as before, coalesce(a.minutes, 0)::integer as after
    from (
      select y."user_id" as user_id, y."on_date" as day, y."hour_type" as hour_type, sum(y."minutes") as minutes
      from "better_supabase"."time_rule_lines" y join "better_supabase"."time_rule_runs" x on x."org_id" = y."org_id" and x."id" = y."run_id"
      where y."org_id" = unravel_time.tenant and x."status" = 'applied'
        and y."on_date" between unravel_time.from_date and unravel_time.to_date
        and (unravel_time.user_id is null or y."user_id" = unravel_time.user_id)
      group by y."user_id", y."on_date", y."hour_type"
    ) b
    full join (
      select s."userId" as user_id, s."on" as day, s."hourType" as hour_type, sum(s.minutes) as minutes
      from jsonb_to_recordset(v_spans) as s("userId" uuid, "on" date, "hourType" text, minutes integer)
      group by s."userId", s."on", s."hourType"
    ) a on a.user_id = b.user_id and a.day = b.day and a.hour_type = b.hour_type
  ) d
  where d.before <> d.after;
  if not unravel_time.dry_run then
    if v_previous is not null then
      raise exception 'an applied run already covers part of this period; reverse it first' using errcode = 'PT409', hint = 'TIME_RULES_RUN_OVERLAPS';
    end if;
    insert into "better_supabase"."time_rule_runs" ("org_id", "profile_id", "user_id", "from_date", "to_date", "minutes", "created_by")
    values (unravel_time.tenant, v_profile."id", unravel_time.user_id, unravel_time.from_date, unravel_time.to_date,
      (select coalesce(sum(s.minutes) filter (where s."hourType" <> 'break'), 0) from jsonb_to_recordset(v_spans) as s("hourType" text, minutes integer)),
      (select auth.uid()))
    returning * into v_run;
    insert into "better_supabase"."time_rule_lines" ("org_id", "run_id", "user_id", "entry_id", "on_date", "starts_at", "ends_at", "minutes", "rule_id", "rule_name", "hour_type", "component", "multiplier_bps")
    select v_run."org_id", v_run."id", s."userId", s."entryId", s."on", s."startsAt", s."endsAt", s.minutes, s."ruleId", s."ruleName", s."hourType", s.component, s."multiplierBps"
    from jsonb_to_recordset(v_spans) as s("userId" uuid, "entryId" uuid, "on" date, "startsAt" timestamptz, "endsAt" timestamptz, minutes integer,
      "ruleId" uuid, "ruleName" text, "hourType" text, component text, "multiplierBps" integer);
    null;
  end if;
  return jsonb_build_object(
    'dryRun', unravel_time.dry_run,
    'runId', v_run."id",
    'profileId', v_profile."id",
    'fromDate', unravel_time.from_date,
    'toDate', unravel_time.to_date,
    'previousRunId', v_previous,
    'lines', v_spans,
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('userId', t.user_id, 'hourType', t.hour_type, 'component', t.component,
        'multiplierBps', t.multiplier_bps, 'minutes', t.minutes) order by t.user_id, t.hour_type, t.component nulls first), '[]'::jsonb)
      from (select s."userId" as user_id, s."hourType" as hour_type, s.component, s."multiplierBps" as multiplier_bps, sum(s.minutes)::integer as minutes
        from jsonb_to_recordset(v_spans) as s("userId" uuid, "hourType" text, component text, "multiplierBps" integer, minutes integer)
        group by s."userId", s."hourType", s.component, s."multiplierBps") t),
    'rules', (select coalesce(jsonb_agg(jsonb_build_object('ruleId', t.rule_id, 'name', t.name, 'minutes', t.minutes) order by t.minutes desc, t.name), '[]'::jsonb)
      from (select s."ruleId" as rule_id, s."ruleName" as name, sum(s.minutes)::integer as minutes
        from jsonb_to_recordset(v_spans) as s("ruleId" uuid, "ruleName" text, minutes integer)
        group by s."ruleId", s."ruleName") t),
    'diff', v_diff);
end;
$$;
revoke execute on function "better_supabase"."unravel_time"(uuid, uuid, date, date, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."unravel_time"(uuid, uuid, date, date, uuid, boolean) to authenticated, service_role;

-- Takes a run out of use. Its lines stay for the record; the time entries it
-- was built from were never changed. A reversed run cannot be applied again.
create or replace function "better_supabase"."reverse_time_rule_run"(run_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_runs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."time_rule_runs" x where x."id" = reverse_time_rule_run.run_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'time_rules.run'), false)) then
    raise exception 'no such time rule run you can read' using errcode = 'P0002', hint = 'TIME_RULES_RUN_NOT_FOUND';
  end if;
  if v_row."status" = 'reversed' then
    raise exception 'the run is already reversed' using errcode = 'PT409', hint = 'TIME_RULES_RUN_REVERSED';
  end if;
  update "better_supabase"."time_rule_runs" x set "status" = 'reversed', "reversed_at" = now(), "reversed_by" = (select auth.uid())
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'profileId', v_row."profile_id",
      'userId', v_row."user_id", 'fromDate', v_row."from_date", 'toDate', v_row."to_date",
      'status', v_row."status", 'minutes', v_row."minutes", 'createdAt', v_row."created_at",
      'reversedAt', v_row."reversed_at");
end;
$$;
revoke execute on function "better_supabase"."reverse_time_rule_run"(uuid) from public, anon;
grant execute on function "better_supabase"."reverse_time_rule_run"(uuid) to authenticated, service_role;

-- A run with its lines.
create or replace function "better_supabase"."get_time_rule_run"(run_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rule_runs"%rowtype;
begin
  select * into v_row from "better_supabase"."time_rule_runs" x where x."id" = get_time_rule_run.run_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'time_rules.read'), false)) then
    raise exception 'no such time rule run you can read' using errcode = 'P0002', hint = 'TIME_RULES_RUN_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'profileId', v_row."profile_id",
      'userId', v_row."user_id", 'fromDate', v_row."from_date", 'toDate', v_row."to_date",
      'status', v_row."status", 'minutes', v_row."minutes", 'createdAt', v_row."created_at",
      'reversedAt', v_row."reversed_at") || jsonb_build_object('lines', (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'userId', y."user_id", 'entryId', y."entry_id", 'on', y."on_date",
      'startsAt', y."starts_at", 'endsAt', y."ends_at", 'minutes', y."minutes", 'ruleId', y."rule_id", 'ruleName', y."rule_name",
      'hourType', y."hour_type", 'component', y."component", 'multiplierBps', y."multiplier_bps") order by y."user_id", y."starts_at"), '[]'::jsonb)
    from "better_supabase"."time_rule_lines" y where y."org_id" = v_row."org_id" and y."run_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_time_rule_run"(uuid) from public, anon;
grant execute on function "better_supabase"."get_time_rule_run"(uuid) to authenticated, service_role;

-- The organization's runs, newest first.
create or replace function "better_supabase"."list_time_rule_runs"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rule_runs.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'profileId', x."profile_id",
      'userId', x."user_id", 'fromDate', x."from_date", 'toDate', x."to_date",
      'status', x."status", 'minutes', x."minutes", 'createdAt', x."created_at",
      'reversedAt', x."reversed_at") order by x."created_at" desc), '[]'::jsonb)
    from "better_supabase"."time_rule_runs" x where x."org_id" = list_time_rule_runs.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_time_rule_runs"(uuid) from public, anon;
grant execute on function "better_supabase"."list_time_rule_runs"(uuid) to authenticated, service_role;

-- What applied runs leave for the days between two dates, per person, hour
-- type and wage component. Breaks are left out. This is what payroll export
-- and invoice suggestions read.
create or replace function "better_supabase"."time_rule_totals"(tenant uuid, from_date date, to_date date, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', time_rule_totals.tenant, 'time_rules.read'), false)) then
    raise exception 'not allowed to read time rules' using errcode = '42501', hint = 'TIME_RULES_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('userId', t.user_id, 'hourType', t.hour_type, 'component', t.component,
      'multiplierBps', t.multiplier_bps, 'minutes', t.minutes) order by t.user_id, t.hour_type, t.component nulls first), '[]'::jsonb)
    from (
      select y."user_id" as user_id, y."hour_type" as hour_type, y."component" as component,
        y."multiplier_bps" as multiplier_bps, sum(y."minutes")::integer as minutes
      from "better_supabase"."time_rule_lines" y join "better_supabase"."time_rule_runs" x on x."org_id" = y."org_id" and x."id" = y."run_id"
      where y."org_id" = time_rule_totals.tenant and x."status" = 'applied' and y."hour_type" <> 'break'
        and y."on_date" between time_rule_totals.from_date and time_rule_totals.to_date
        and (time_rule_totals.user_id is null or y."user_id" = time_rule_totals.user_id)
      group by y."user_id", y."hour_type", y."component", y."multiplier_bps"
    ) t
  );
end;
$$;
revoke execute on function "better_supabase"."time_rule_totals"(uuid, date, date, uuid) from public, anon;
grant execute on function "better_supabase"."time_rule_totals"(uuid, date, date, uuid) to authenticated, service_role;

-- The time_rule_run status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_time_rule_run_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'applied>reversed' then 'reverse' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the time rule run can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('reverse') then coalesce(better_supabase.can('tenant', new."org_id", 'time_rules.run'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_time_rule_run_status"() from public, anon, authenticated;
create trigger "bsb_time_rule_run_status_guard" after update on "better_supabase"."time_rule_runs"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_time_rule_run_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."time_rule_profiles" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rule_profiles" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rule_profiles" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rule_profiles" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_rules" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rules" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rules" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rules" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_rule_runs" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rule_runs" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rule_runs" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rule_runs" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_rule_lines" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('time_rules.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rule_lines" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rule_lines" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rule_lines" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "time_rules_tenant_idx" on "better_supabase"."time_rules" ("org_id");

create trigger bsb_updated_at before update on "better_supabase"."time_rule_profiles"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What time-rules declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_time_rules"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"time-rules","level":5,"operations":{"read":"time_rules.read","manage":"time_rules.manage","run":"time_rules.run"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_time_rules"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_time_rules"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_205_time_rules.sql
-- better-supabase module: time-rules
-- @bsb-block-data time-rules
-- @bsb-hash sha256:7f12c91953e0e922aae85713485bf1e8b1ba04afb37b94cc8486570107c629fa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('time-rules', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
