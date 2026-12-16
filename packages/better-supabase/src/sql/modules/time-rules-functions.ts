import type { BlockSqlContext } from "../context.ts";

import { loadRecordUnguarded } from "../record-guard.ts";
import {
  conflict,
  extraFieldsArg,
  extraFieldsJson,
  fail,
  SERVICE_CALLER,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";
import { entryEnded, entryLive } from "./time-entries-owner.ts";

/** The keys the profile reads return next to the extra columns. */
export const TIME_RULE_RESERVED = ["fields", "rules"] as const;

/** The longest period one run covers, in days. */
const MAX_DAYS = 93;

/** The time rules module's functions. */
export function timeRuleFunctions(ctx: BlockSqlContext): string {
  const time = ctx.of("time-entries");
  const profiles = ctx.table("profiles");
  const rules = ctx.table("rules");
  const runs = ctx.table("runs");
  const lines = ctx.table("lines");
  const p = (column: string): string => ctx.col("profiles", column);
  const r = (column: string): string => ctx.col("rules", column);
  const n = (column: string): string => ctx.col("runs", column);
  const l = (column: string): string => ctx.col("lines", column);
  const e = (column: string): string => time.col("entries", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const extras = ctx.extraColumns("profiles", TIME_RULE_RESERVED);
  const extra = extraFieldsArg(extras);
  const ops = moduleOperations("time-rules");
  const read = ctx.permission("read", ops.read);
  const manage = ctx.permission("manage", ops.manage);
  const run = ctx.permission("run", ops.run);

  const holidays = ctx.installed("public-holidays")
    ? ctx.of("public-holidays")
    : undefined;

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const invalid = (code: string, message: string): string =>
    fail(code, message, "22023");

  const profileMissing = fail(
    "TIME_RULES_PROFILE_NOT_FOUND",
    "no such time rule profile you can read",
    "P0002",
  );

  const runMissing = fail(
    "TIME_RULES_RUN_NOT_FOUND",
    "no such time rule run you can read",
    "P0002",
  );

  const profileJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${p("id")}, 'organizationId', ${row}.${p("tenant")}, 'name', ${row}.${p("name")},
      'defaultType', ${row}.${p("defaultType")}, 'breakAfterMinutes', ${row}.${p("breakAfterMinutes")}, 'breakMinutes', ${row}.${p("breakMinutes")},
      'timeZone', ${row}.${p("timeZone")}, 'country', ${row}.${p("country")}, 'region', ${row}.${p("region")},
      'createdAt', ${row}.${p("createdAt")}, 'updatedAt', ${row}.${p("updatedAt")},
      'rules', (select coalesce(jsonb_agg(jsonb_build_object('id', y.${r("id")}, 'position', y.${r("position")}, 'name', y.${r("name")},
        'hourType', y.${r("hourType")}, 'component', y.${r("component")}, 'multiplierBps', y.${r("multiplierBps")},
        'conditions', y.${r("conditions")}) order by y.${r("position")}), '[]'::jsonb)
        from ${rules} y where y.${r("profile")} = ${row}.${p("id")})${extraFieldsJson(row, extras)})`;

  const runJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${n("id")}, 'organizationId', ${row}.${n("tenant")}, 'profileId', ${row}.${n("profile")},
      'userId', ${row}.${n("userId")}, 'fromDate', ${row}.${n("fromDate")}, 'toDate', ${row}.${n("toDate")},
      'status', ${row}.${n("status")}, 'minutes', ${row}.${n("minutes")}, 'createdAt', ${row}.${n("createdAt")},
      'reversedAt', ${row}.${n("reversedAt")})`;

  const profileEvent = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${p("tenant")}, 'id', ${row}.${p("id")}, 'name', ${row}.${p("name")}, 'rules', (select count(*) from ${rules} y where y.${r("profile")} = ${row}.${p("id")}))`,
      subject: `'time-rule-profiles/' || ${row}.${p("id")}::text`,
      tenant: `${row}.${p("tenant")}`,
      audit: {
        category: "configuration",
        targetType: "time_rule_profile",
        recordId: `${row}.${p("id")}::text`,
        targetLabel: `${row}.${p("name")}`,
        summary: `'${summary}'`,
      },
    });

  const runEvent = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${n("tenant")}, 'id', ${row}.${n("id")}, 'profileId', ${row}.${n("profile")}, 'userId', ${row}.${n("userId")}, 'fromDate', ${row}.${n("fromDate")}, 'toDate', ${row}.${n("toDate")}, 'minutes', ${row}.${n("minutes")})`,
      subject: `'time-rule-runs/' || ${row}.${n("id")}::text`,
      tenant: `${row}.${n("tenant")}`,
      audit: {
        category: "data",
        targetType: "time_rule_run",
        recordId: `${row}.${n("id")}::text`,
        targetLabel: `${row}.${n("fromDate")}::text || ' to ' || ${row}.${n("toDate")}::text`,
        summary: `'${summary}'`,
      },
    });

  const holiday =
    holidays === undefined
      ? "select null::date as day, null::text as name where false"
      : `select d.day::date as day,
          ${holidays.fn("public_holiday_name")}(time_rules_evaluate.tenant, d.day::date, v_profile.${p("country")}, v_profile.${p("region")}) as name
        from generate_series(v_week_from - 1, v_week_to + 1, interval '1 day') d(day)
        where v_profile.${p("country")} is not null`;

  return `
-- Saves a time rule profile by name, replacing the one with that name.
-- profile: { name, defaultType, breakAfterMinutes, breakMinutes, timeZone,
-- country, region }. rules, when given, replace the profile's rules, in
-- order: [{ name, hourType, component, multiplierBps, conditions }].
${extra.drop(fn("save_time_rule_profile"), `${idType}, jsonb, jsonb`)}
create or replace function ${fn("save_time_rule_profile")}(tenant ${idType}, profile jsonb, rules jsonb default null${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_input jsonb := coalesce(save_time_rule_profile.profile, '{}'::jsonb);
  v_row ${profiles}%rowtype;
  v_rule jsonb;
  v_position integer := 0;
  v_key text;
  v_day jsonb;
  v_time text;
begin
  if not ${can("save_time_rule_profile.tenant", manage)} then
    ${fail("TIME_RULES_FORBIDDEN", "not allowed to manage time rules")}
  end if;
  if nullif(trim(v_input ->> 'name'), '') is null then
    ${invalid("TIME_RULES_PROFILE_INVALID", "a profile has a name")}
  end if;
  if save_time_rule_profile.rules is not null and jsonb_typeof(save_time_rule_profile.rules) <> 'array' then
    ${invalid("TIME_RULES_RULE_INVALID", "rules must be a list")}
  end if;
  begin
    perform now() at time zone coalesce(nullif(v_input ->> 'timeZone', ''), 'UTC');
  exception
    when invalid_parameter_value then
      ${invalid("TIME_RULES_PROFILE_INVALID", "timeZone is not a time zone")}
  end;
  begin
    insert into ${profiles} (${p("tenant")}, ${p("name")}, ${p("defaultType")}, ${p("breakAfterMinutes")}, ${p("breakMinutes")}, ${p("timeZone")}, ${p("country")}, ${p("region")}, ${p("createdBy")})
    values (save_time_rule_profile.tenant, trim(v_input ->> 'name'), coalesce(nullif(v_input ->> 'defaultType', ''), 'regular'),
      (v_input ->> 'breakAfterMinutes')::integer, (v_input ->> 'breakMinutes')::integer, coalesce(nullif(v_input ->> 'timeZone', ''), 'UTC'),
      upper(nullif(v_input ->> 'country', '')), upper(nullif(v_input ->> 'region', '')), (select auth.uid()))
    on conflict (${p("tenant")}, lower(${p("name")})) do update set
      ${p("defaultType")} = excluded.${p("defaultType")}, ${p("breakAfterMinutes")} = excluded.${p("breakAfterMinutes")},
      ${p("breakMinutes")} = excluded.${p("breakMinutes")}, ${p("timeZone")} = excluded.${p("timeZone")},
      ${p("country")} = excluded.${p("country")}, ${p("region")} = excluded.${p("region")}, ${p("updatedAt")} = now()
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      ${invalid("TIME_RULES_PROFILE_INVALID", "break minutes come as a pair and are above zero, and country is a two-letter code")}
  end;${writeExtraColumns(profiles, extras, "save_time_rule_profile.fields", `x.${p("id")} = v_row.${p("id")}`, "v_row")}
  if save_time_rule_profile.rules is not null then
    delete from ${rules} x where x.${r("profile")} = v_row.${p("id")};
    for v_rule in select value from jsonb_array_elements(save_time_rule_profile.rules) loop
      if jsonb_typeof(coalesce(v_rule -> 'conditions', '{}'::jsonb)) <> 'object' then
        ${invalid("TIME_RULES_RULE_INVALID", "conditions is an object")}
      end if;
      for v_key in select jsonb_object_keys(coalesce(v_rule -> 'conditions', '{}'::jsonb)) loop
        if v_key not in ('weekdays', 'from', 'to', 'publicHoliday', 'weeklyAfterHours') then
          ${invalid("TIME_RULES_RULE_INVALID", "a condition is weekdays, from, to, publicHoliday or weeklyAfterHours")}
        end if;
      end loop;
      if v_rule -> 'conditions' ? 'weekdays' then
        if jsonb_typeof(v_rule -> 'conditions' -> 'weekdays') <> 'array' then
          ${invalid("TIME_RULES_RULE_INVALID", "weekdays is a list of ISO weekday numbers, 1 Monday to 7 Sunday")}
        end if;
        for v_day in select value from jsonb_array_elements(v_rule -> 'conditions' -> 'weekdays') loop
          if jsonb_typeof(v_day) <> 'number' or (v_day #>> '{}') !~ '^[1-7]$' then
            ${invalid("TIME_RULES_RULE_INVALID", "weekdays is a list of ISO weekday numbers, 1 Monday to 7 Sunday")}
          end if;
        end loop;
      end if;
      foreach v_key in array array['from', 'to'] loop
        v_time := v_rule -> 'conditions' ->> v_key;
        if v_rule -> 'conditions' ? v_key and (v_time is null or v_time !~ '^(([01][0-9]|2[0-3]):[0-5][0-9]|24:00)$') then
          ${invalid("TIME_RULES_RULE_INVALID", "from and to are times as HH:MM")}
        end if;
      end loop;
      if v_rule -> 'conditions' ? 'publicHoliday' and jsonb_typeof(v_rule -> 'conditions' -> 'publicHoliday') <> 'boolean' then
        ${invalid("TIME_RULES_RULE_INVALID", "publicHoliday is true or false")}
      end if;
      if v_rule -> 'conditions' ? 'weeklyAfterHours' and (jsonb_typeof(v_rule -> 'conditions' -> 'weeklyAfterHours') <> 'number'
        or (v_rule -> 'conditions' ->> 'weeklyAfterHours')::numeric < 0) then
        ${invalid("TIME_RULES_RULE_INVALID", "weeklyAfterHours is a number of hours, zero or more")}
      end if;
      begin
        insert into ${rules} (${r("tenant")}, ${r("profile")}, ${r("position")}, ${r("name")}, ${r("hourType")}, ${r("component")}, ${r("multiplierBps")}, ${r("conditions")})
        values (v_row.${p("tenant")}, v_row.${p("id")}, v_position, coalesce(nullif(trim(v_rule ->> 'name'), ''), ''), coalesce(v_rule ->> 'hourType', ''),
          nullif(v_rule ->> 'component', ''), coalesce((v_rule ->> 'multiplierBps')::integer, 10000), coalesce(v_rule -> 'conditions', '{}'::jsonb));
      exception
        when invalid_text_representation or numeric_value_out_of_range or check_violation then
          ${invalid("TIME_RULES_RULE_INVALID", "a rule has a name and an hour type, and its multiplier is 0 to 100000 basis points")}
      end;
      v_position := v_position + 1;
    end loop;
  end if;
  ${profileEvent("time_rule_profile.updated", "v_row", "updated a time rule profile")}
  select * into v_row from ${profiles} x where x.${p("id")} = v_row.${p("id")};
  return ${profileJson("v_row")};
end;
$$;
${userGrant(`${fn("save_time_rule_profile")}(${idType}, jsonb, jsonb${extra.type})`)}

-- A profile with its rules.
create or replace function ${fn("get_time_rule_profile")}(profile_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${profiles}%rowtype;
begin
  select * into v_row from ${profiles} x where x.${p("id")} = get_time_rule_profile.profile_id;
  if not found or not ${can(`v_row.${p("tenant")}`, read)} then
    ${profileMissing}
  end if;
  return ${profileJson("v_row")};
end;
$$;
${userGrant(`${fn("get_time_rule_profile")}(uuid)`)}

-- The organization's profiles by name.
create or replace function ${fn("list_time_rule_profiles")}(tenant ${idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not ${can("list_time_rule_profiles.tenant", read)} then
    ${fail("TIME_RULES_FORBIDDEN", "not allowed to read time rules")}
  end if;
  return (
    select coalesce(jsonb_agg(${profileJson("x")} order by lower(x.${p("name")})), '[]'::jsonb)
    from ${profiles} x where x.${p("tenant")} = list_time_rule_profiles.tenant
  );
end;
$$;
${userGrant(`${fn("list_time_rule_profiles")}(${idType})`)}

-- Deletes a profile and its rules. A profile that runs used is kept: the
-- runs and their lines still name it.
create or replace function ${fn("delete_time_rule_profile")}(profile_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${profiles}%rowtype;
  v_result jsonb;
begin
  select * into v_row from ${profiles} x where x.${p("id")} = delete_time_rule_profile.profile_id;
  if not found or not ${can(`v_row.${p("tenant")}`, manage)} then
    ${profileMissing}
  end if;
  if exists (select 1 from ${runs} x where x.${n("profile")} = v_row.${p("id")}) then
    ${conflict("TIME_RULES_PROFILE_IN_USE", "runs used this profile; they keep it")}
  end if;
  v_result := ${profileJson("v_row")};
  ${profileEvent("time_rule_profile.deleted", "v_row", "deleted a time rule profile")}
  delete from ${profiles} x where x.${p("id")} = v_row.${p("id")};
  return v_result;
end;
$$;
${userGrant(`${fn("delete_time_rule_profile")}(uuid)`)}

-- The stretches of finished time entries between two dates (in the profile's
-- zone) and which rule claimed each, as a list of { userId, entryId, on,
-- startsAt, endsAt, minutes, ruleId, ruleName, hourType, component,
-- multiplierBps }. Entries count in whole minutes. The weekly total a rule
-- reads is the person's minutes since Monday, breaks left out, so a period
-- that starts mid-week still counts the days before it. It checks no
-- permission: unravel_time does.
create or replace function ${fn("time_rules_evaluate")}(tenant ${idType}, profile_id uuid, from_date date, to_date date, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_profile ${profiles}%rowtype;
  v_week_from date;
  v_week_to date;
begin
  ${loadRecordUnguarded(`select * into v_profile from ${profiles} x where x.${p("id")} = time_rules_evaluate.profile_id and x.${p("tenant")} = time_rules_evaluate.tenant;`, profileMissing, "internal function")}
  v_week_from := date_trunc('week', time_rules_evaluate.from_date)::date;
  v_week_to := (date_trunc('week', time_rules_evaluate.to_date) + interval '6 days')::date;
  return (
    with rule_rows as (
      select y.${r("id")} as id, y.${r("position")} as position, y.${r("name")} as name, y.${r("hourType")} as hour_type,
        y.${r("component")} as component, y.${r("multiplierBps")} as multiplier_bps,
        case when y.${r("conditions")} ? 'weekdays' then array(select jsonb_array_elements_text(y.${r("conditions")} -> 'weekdays')::integer) end as weekdays,
        (y.${r("conditions")} ->> 'from')::time as t_from, (y.${r("conditions")} ->> 'to')::time as t_to,
        (y.${r("conditions")} ->> 'publicHoliday')::boolean as holiday,
        (y.${r("conditions")} ->> 'weeklyAfterHours')::numeric * 60 as weekly_after
      from ${rules} y where y.${r("profile")} = v_profile.${p("id")}
    ),
    scan as (
      select x.${e("id")} as entry_id, x.${e("user")} as user_id,
        date_trunc('minute', x.${e("startedAt")}) as s_at, date_trunc('minute', ${entryEnded(time, "x")}) as e_at
      from ${time.table("entries")} x
      where x.${e("tenant")} = time_rules_evaluate.tenant
        and ${entryEnded(time, "x")} is not null and ${entryLive(time, "x")} and x.${e("user")} is not null
        and (time_rules_evaluate.user_id is null or x.${e("user")} = time_rules_evaluate.user_id)
        and (x.${e("startedAt")} at time zone v_profile.${p("timeZone")})::date between v_week_from and v_week_to
    ),
    raw as (
      select s.entry_id, s.user_id, g.at, row_number() over (partition by s.entry_id order by g.at)::integer as ord,
        (extract(epoch from s.e_at - s.s_at) / 60)::integer as entry_minutes
      from scan s
      cross join lateral generate_series(s.s_at, s.e_at - interval '1 minute', interval '1 minute') g(at)
    ),
    flagged as (
      select w.*, (w.at at time zone v_profile.${p("timeZone")}) as local_ts,
        (v_profile.${p("breakAfterMinutes")} is not null and w.entry_minutes > v_profile.${p("breakAfterMinutes")}
          and w.ord > w.entry_minutes - v_profile.${p("breakMinutes")}) as is_break
      from raw w
    ),
    counted as (
      select f.*, f.local_ts::date as local_date,
        sum(case when f.is_break then 0 else 1 end) over (partition by f.user_id, date_trunc('week', f.local_ts) order by f.at, f.entry_id rows unbounded preceding) as week_minute
      from flagged f
    ),
    off_days as (${holiday}),
    classified as (
      select c.entry_id, c.user_id, c.at, c.is_break, c.local_date,
        case when c.is_break then 'break' else coalesce(m.hour_type, v_profile.${p("defaultType")}) end as hour_type,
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
revoke execute on function ${fn("time_rules_evaluate")}(${idType}, uuid, date, date, uuid) from public, anon, authenticated;

-- Unravels the logged hours of a period by a profile, for one person or
-- everyone. A dry run (the default) saves nothing: it returns the lines, the
-- minutes per person and hour type, the minutes each rule claimed, and how the
-- result differs from the lines an earlier applied run left in the period.
-- Without dry_run it saves a run with its lines; a period an applied run
-- already covers must be reversed first.
create or replace function ${fn("unravel_time")}(tenant ${idType}, profile_id uuid, from_date date, to_date date, user_id uuid default null, dry_run boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_profile ${profiles}%rowtype;
  v_spans jsonb;
  v_previous uuid;
  v_diff jsonb;
  v_run ${runs}%rowtype;
begin
  if not ${can("unravel_time.tenant", run)} then
    ${fail("TIME_RULES_FORBIDDEN", "not allowed to run time rules")}
  end if;
  ${loadRecordUnguarded(`select * into v_profile from ${profiles} x where x.${p("id")} = unravel_time.profile_id and x.${p("tenant")} = unravel_time.tenant;`, profileMissing, "organization argument")}
  if unravel_time.from_date is null or unravel_time.to_date is null or unravel_time.to_date < unravel_time.from_date
    or unravel_time.to_date - unravel_time.from_date >= ${MAX_DAYS} then
    ${invalid("TIME_RULES_PERIOD_INVALID", `the period runs from a date to a later one, at most ${MAX_DAYS} days`)}
  end if;
  v_spans := ${fn("time_rules_evaluate")}(unravel_time.tenant, unravel_time.profile_id, unravel_time.from_date, unravel_time.to_date, unravel_time.user_id);
  select x.${n("id")} into v_previous from ${runs} x
    where x.${n("tenant")} = unravel_time.tenant and x.${n("status")} = 'applied'
      and x.${n("fromDate")} <= unravel_time.to_date and x.${n("toDate")} >= unravel_time.from_date
      and (unravel_time.user_id is null or x.${n("userId")} is null or x.${n("userId")} = unravel_time.user_id)
    order by x.${n("createdAt")} desc limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('userId', d.user_id, 'on', d.day, 'hourType', d.hour_type,
      'before', d.before, 'after', d.after, 'delta', d.after - d.before) order by d.user_id, d.day, d.hour_type), '[]'::jsonb)
  into v_diff
  from (
    select coalesce(b.user_id, a.user_id) as user_id, coalesce(b.day, a.day) as day, coalesce(b.hour_type, a.hour_type) as hour_type,
      coalesce(b.minutes, 0)::integer as before, coalesce(a.minutes, 0)::integer as after
    from (
      select y.${l("userId")} as user_id, y.${l("on")} as day, y.${l("hourType")} as hour_type, sum(y.${l("minutes")}) as minutes
      from ${lines} y join ${runs} x on x.${n("tenant")} = y.${l("tenant")} and x.${n("id")} = y.${l("run")}
      where y.${l("tenant")} = unravel_time.tenant and x.${n("status")} = 'applied'
        and y.${l("on")} between unravel_time.from_date and unravel_time.to_date
        and (unravel_time.user_id is null or y.${l("userId")} = unravel_time.user_id)
      group by y.${l("userId")}, y.${l("on")}, y.${l("hourType")}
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
      ${conflict("TIME_RULES_RUN_OVERLAPS", "an applied run already covers part of this period; reverse it first")}
    end if;
    insert into ${runs} (${n("tenant")}, ${n("profile")}, ${n("userId")}, ${n("fromDate")}, ${n("toDate")}, ${n("minutes")}, ${n("createdBy")})
    values (unravel_time.tenant, v_profile.${p("id")}, unravel_time.user_id, unravel_time.from_date, unravel_time.to_date,
      (select coalesce(sum(s.minutes) filter (where s."hourType" <> 'break'), 0) from jsonb_to_recordset(v_spans) as s("hourType" text, minutes integer)),
      (select auth.uid()))
    returning * into v_run;
    insert into ${lines} (${l("tenant")}, ${l("run")}, ${l("userId")}, ${l("entry")}, ${l("on")}, ${l("startsAt")}, ${l("endsAt")}, ${l("minutes")}, ${l("rule")}, ${l("ruleName")}, ${l("hourType")}, ${l("component")}, ${l("multiplierBps")})
    select v_run.${n("tenant")}, v_run.${n("id")}, s."userId", s."entryId", s."on", s."startsAt", s."endsAt", s.minutes, s."ruleId", s."ruleName", s."hourType", s.component, s."multiplierBps"
    from jsonb_to_recordset(v_spans) as s("userId" uuid, "entryId" uuid, "on" date, "startsAt" timestamptz, "endsAt" timestamptz, minutes integer,
      "ruleId" uuid, "ruleName" text, "hourType" text, component text, "multiplierBps" integer);
    ${runEvent("time_rule_run.applied", "v_run", "applied a time rule run")}
  end if;
  return jsonb_build_object(
    'dryRun', unravel_time.dry_run,
    'runId', v_run.${n("id")},
    'profileId', v_profile.${p("id")},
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
${userGrant(`${fn("unravel_time")}(${idType}, uuid, date, date, uuid, boolean)`)}

-- Takes a run out of use. Its lines stay for the record; the time entries it
-- was built from were never changed. A reversed run cannot be applied again.
create or replace function ${fn("reverse_time_rule_run")}(run_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${runs}%rowtype;
begin
  select * into v_row from ${runs} x where x.${n("id")} = reverse_time_rule_run.run_id for update;
  if not found or not ${can(`v_row.${n("tenant")}`, run)} then
    ${runMissing}
  end if;
  if v_row.${n("status")} = 'reversed' then
    ${conflict("TIME_RULES_RUN_REVERSED", "the run is already reversed")}
  end if;
  update ${runs} x set ${n("status")} = 'reversed', ${n("reversedAt")} = now(), ${n("reversedBy")} = (select auth.uid())
  where x.${n("id")} = v_row.${n("id")} returning * into v_row;
  ${runEvent("time_rule_run.reversed", "v_row", "reversed a time rule run")}
  return ${runJson("v_row")};
end;
$$;
${userGrant(`${fn("reverse_time_rule_run")}(uuid)`)}

-- A run with its lines.
create or replace function ${fn("get_time_rule_run")}(run_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${runs}%rowtype;
begin
  select * into v_row from ${runs} x where x.${n("id")} = get_time_rule_run.run_id;
  if not found or not ${can(`v_row.${n("tenant")}`, read)} then
    ${runMissing}
  end if;
  return ${runJson("v_row")} || jsonb_build_object('lines', (
    select coalesce(jsonb_agg(jsonb_build_object('id', y.${l("id")}, 'userId', y.${l("userId")}, 'entryId', y.${l("entry")}, 'on', y.${l("on")},
      'startsAt', y.${l("startsAt")}, 'endsAt', y.${l("endsAt")}, 'minutes', y.${l("minutes")}, 'ruleId', y.${l("rule")}, 'ruleName', y.${l("ruleName")},
      'hourType', y.${l("hourType")}, 'component', y.${l("component")}, 'multiplierBps', y.${l("multiplierBps")}) order by y.${l("userId")}, y.${l("startsAt")}), '[]'::jsonb)
    from ${lines} y where y.${l("tenant")} = v_row.${n("tenant")} and y.${l("run")} = v_row.${n("id")}));
end;
$$;
${userGrant(`${fn("get_time_rule_run")}(uuid)`)}

-- The organization's runs, newest first.
create or replace function ${fn("list_time_rule_runs")}(tenant ${idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not ${can("list_time_rule_runs.tenant", read)} then
    ${fail("TIME_RULES_FORBIDDEN", "not allowed to read time rules")}
  end if;
  return (
    select coalesce(jsonb_agg(${runJson("x")} order by x.${n("createdAt")} desc), '[]'::jsonb)
    from ${runs} x where x.${n("tenant")} = list_time_rule_runs.tenant
  );
end;
$$;
${userGrant(`${fn("list_time_rule_runs")}(${idType})`)}

-- What applied runs leave for the days between two dates, per person, hour
-- type and wage component. Breaks are left out. This is what payroll export
-- and invoice suggestions read.
create or replace function ${fn("time_rule_totals")}(tenant ${idType}, from_date date, to_date date, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not ${can("time_rule_totals.tenant", read)} then
    ${fail("TIME_RULES_FORBIDDEN", "not allowed to read time rules")}
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('userId', t.user_id, 'hourType', t.hour_type, 'component', t.component,
      'multiplierBps', t.multiplier_bps, 'minutes', t.minutes) order by t.user_id, t.hour_type, t.component nulls first), '[]'::jsonb)
    from (
      select y.${l("userId")} as user_id, y.${l("hourType")} as hour_type, y.${l("component")} as component,
        y.${l("multiplierBps")} as multiplier_bps, sum(y.${l("minutes")})::integer as minutes
      from ${lines} y join ${runs} x on x.${n("tenant")} = y.${l("tenant")} and x.${n("id")} = y.${l("run")}
      where y.${l("tenant")} = time_rule_totals.tenant and x.${n("status")} = 'applied' and y.${l("hourType")} <> 'break'
        and y.${l("on")} between time_rule_totals.from_date and time_rule_totals.to_date
        and (time_rule_totals.user_id is null or y.${l("userId")} = time_rule_totals.user_id)
      group by y.${l("userId")}, y.${l("hourType")}, y.${l("component")}, y.${l("multiplierBps")}
    ) t
  );
end;
$$;
${userGrant(`${fn("time_rule_totals")}(${idType}, date, date, uuid)`)}
`;
}
