import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlTableSpec,
} from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  fail,
  lockTable,
  serviceGrant,
  triggerGrant,
  userGrant,
} from "../shared.ts";
import {
  calendarFeatures,
  ownerText,
  recurrenceSql,
} from "./calendar-features.ts";
import {
  cycleWeekOf,
  defaultHoursFunctions,
  unusedWorkingHoursColumns,
  workingHoursPeople,
  workingHoursSettings,
} from "./calendar-working-hours.ts";
import {
  leaveEndPart,
  leaveRequestUser,
  leaveStartPart,
} from "./leave-feed.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The weekly hours a member works, in their own time zone. */
export const WORKING_HOURS_TABLE: BlockSqlTableSpec = {
  name: "calendar_working_hours",
  app: { unused: unusedWorkingHoursColumns },
  lifecycle: { tenant: "tenant", user: "user", export: true },
  optionalTable: true,
  columns: {
    id: "id",
    tenant: "tenant_id",
    user: "user_id",
    employee: "employee_id",
    weekday: "weekday",
    cycleWeek: "cycle_week",
    startsAt: "starts_at",
    endsAt: "ends_at",
    tz: "tz",
  },
  optional: ["user", "employee", "cycleWeek"],
};

export const EVENT_KINDS = "('event', 'out_of_office', 'focus_time')";
export const TRANSPARENCIES = "('opaque', 'transparent')";

/** The longest window one free/busy query covers. */
const MAX_DAYS = 62;

/** The most members one free/busy query covers. */
const MAX_USERS = 100;

/**
 * `calendar_rule_starts` (or `name`, so another block can render its own copy
 * without depending on calendar): the occurrence starts of an RRULE in
 * [range_start, range_end), a wrapper over `better_supabase.rrule_occurrences`
 * (the recurrence module), which expands the same rules as `expandRule` in
 * TypeScript.
 */
function ruleStarts(
  ctx: BlockSqlContext,
  name = "calendar_rule_starts",
): string {
  const fn = ctx.fn(name);

  return `
create or replace function ${fn}(dtstart timestamptz, tz text, rrule text, range_start timestamptz, range_end timestamptz)
returns setof timestamptz
language plpgsql
stable
set search_path = ''
as $$
begin
  if ${name}.dtstart is null or ${name}.range_start is null or ${name}.range_end is null then
    return;
  end if;
  return query select o from better_supabase.rrule_occurrences(${name}.rrule, ${name}.dtstart, ${name}.tz, tstzrange(${name}.range_start, ${name}.range_end, '[)')) o;
end;
$$;
${userGrant(`${fn}(timestamptz, text, text, timestamptz, timestamptz)`)}
`;
}

/** The leave rows of approved, not cancelled requests as out-of-office blocks. */
function leaveBlocks(ctx: BlockSqlContext, hoursTz: string): string {
  if (!ctx.installed("leave")) {
    return "";
  }

  const leave = ctx.of("leave");

  if (leave.mode === "custom") {
    return "";
  }

  const r = (column: string) => `r.${leave.col("requests", column)}`;

  return `
  union all
  select ${leaveRequestUser(leave, "r")}, 'out_of_office'::text, t.s, t.en, null::uuid, true
  from ${leave.table("requests")} r
  cross join lateral (select ${hoursTz} as tz) z
  cross join lateral (
    select
      (case when ${leaveStartPart(leave, "r")} = 'afternoon' then ${r("startsOn")} + time '12:00' else ${r("startsOn")}::timestamp end) at time zone z.tz as s,
      (case when ${leaveEndPart(leave, "r")} = 'morning' then ${r("endsOn")} + time '12:00' else (${r("endsOn")} + 1)::timestamp end) at time zone z.tz as en
  ) t
  where ${r("tenant")} = calendar_busy_blocks.tenant
    and ${leaveRequestUser(leave, "r")} = any (calendar_busy_blocks.user_ids)
    and ${r("approvedAt")} is not null
    and ${r("cancelledAt")} is null
    and ${leaveStartPart(leave, "r")} <> 'hours'
    and ${leaveEndPart(leave, "r")} <> 'hours'
    and t.s < calendar_busy_blocks.range_end
    and t.en > calendar_busy_blocks.range_start`;
}

/**
 * `calendar_busy_blocks`: when each member is busy, from the events on the
 * calendars they own, the events they are invited to and haven't declined, and
 * approved leave. Series expand with `calendar_rule_starts`, without their
 * EXDATEs and overridden occurrences. Cancelled and transparent events don't
 * count. Only other functions call it.
 */
function busyBlocks(ctx: BlockSqlContext): string {
  const fn = ctx.fn("calendar_busy_blocks");
  const calendars = ctx.table("calendars");
  const events = ctx.table("events");
  const k = (column: string) => `k.${ctx.col("calendars", column)}`;
  const e = (column: string) => `e.${ctx.col("events", column)}`;
  const kind = ctx.has("events", "kind") ? e("kind") : "'event'::text";

  const opaque = ctx.has("events", "transparency")
    ? ctx.is("events", "transparency", e("transparency"), ["transparent"], true)
    : "true";

  const declines = ctx.has("events", "autoDecline")
    ? `(${ctx.has("events", "kind") ? ctx.is("events", "kind", kind, ["event"], true) : `${kind} <> 'event'`} and ${e("autoDecline")})`
    : "false";

  const sources: string[] = [];
  const features = calendarFeatures(ctx);
  const recurrence = recurrenceSql(ctx);
  const rdates = recurrence.rdates("e.");

  if (ctx.has("calendars", "ownerType") && ctx.has("calendars", "ownerId")) {
    sources.push(`select m.u as user_id, e.${ctx.col("events", "id")} as event_id
    from unnest(calendar_busy_blocks.user_ids) m (u)
    join ${calendars} k on ${k("tenant")} = calendar_busy_blocks.tenant and ${k("ownerType")} = 'user' and ${ownerText(ctx, "k.")} = m.u::text
    join ${events} e on ${e("calendar")} = ${k("id")}`);
  } else if (features.access && ctx.has("calendars", "ownerId")) {
    sources.push(`select m.u as user_id, e.${ctx.col("events", "id")} as event_id
    from unnest(calendar_busy_blocks.user_ids) m (u)
    join ${calendars} k on ${k("tenant")} = calendar_busy_blocks.tenant and ${k("ownerId")}::text = m.u::text
    join ${events} e on ${e("calendar")} = ${k("id")}`);
  }

  if (ctx.hasTable("attendees")) {
    const a = (column: string) => `a.${ctx.col("attendees", column)}`;
    const d = (column: string) => `d.${ctx.col("attendees", column)}`;

    sources.push(`select ${a("user")} as user_id, e.${ctx.col("events", "id")} as event_id
    from ${ctx.table("attendees")} a
    join ${events} e on (${e("id")} = ${a("event")} or ${e("recurrence")} = ${a("event")})
    where ${a("tenant")} = calendar_busy_blocks.tenant
      and ${a("user")} = any (calendar_busy_blocks.user_ids)
      and ${ctx.is("attendees", "response", a("response"), ["declined"], true)}
      and not exists (
        select 1 from ${ctx.table("attendees")} d
        where ${d("event")} = ${e("id")} and ${d("user")} = ${a("user")} and ${ctx.is("attendees", "response", d("response"), ["declined"])}
      )`);
  }

  const hoursTz = ctx.hasTable("workingHours")
    ? `coalesce((select h.${ctx.col("workingHours", "tz")} from ${ctx.table("workingHours")} h where h.${ctx.col("workingHours", "tenant")} = calendar_busy_blocks.tenant and ${workingHoursPeople(ctx).userOf(`h.${workingHoursPeople(ctx).col}`)} = ${ctx.installed("leave") ? leaveRequestUser(ctx.of("leave"), "r") : "r.user_id"} limit 1), 'UTC')`
    : "'UTC'";

  const eventBlocks =
    sources.length === 0
      ? `select null::uuid, null::text, null::timestamptz, null::timestamptz, null::uuid, null::boolean where false`
      : `select c.user_id, c.kind, c.starts_at, c.ends_at, c.event_id, c.declines
  from candidates c
  where c.rrule is null and c.starts_at < calendar_busy_blocks.range_end and c.ends_at > calendar_busy_blocks.range_start
  union all
  select c.user_id, c.kind, s.at, s.at + (c.ends_at - c.starts_at), c.event_id, c.declines
  from candidates c
  cross join lateral ${ctx.fn("calendar_rule_starts")}(c.starts_at, c.tz, c.rrule, calendar_busy_blocks.range_start - (c.ends_at - c.starts_at), calendar_busy_blocks.range_end) s (at)
  where c.rrule is not null and c.recurrence is null
    and c.starts_at < calendar_busy_blocks.range_end
    and s.at + (c.ends_at - c.starts_at) > calendar_busy_blocks.range_start
    and not (s.at = any (c.exdates))
    and not exists (
      select 1 from ${events} o
      where o.${ctx.col("events", "recurrence")} = c.event_id and o.${ctx.col("events", "originalStart")} = s.at
    )${
      rdates === undefined
        ? ""
        : `
  union all
  select c.user_id, c.kind, r.at, r.at + (c.ends_at - c.starts_at), c.event_id, c.declines
  from candidates c
  cross join lateral unnest(c.rdates) r (at)
  where c.recurrence is null
    and r.at < calendar_busy_blocks.range_end
    and r.at + (c.ends_at - c.starts_at) > calendar_busy_blocks.range_start
    and not (r.at = any (c.exdates))
    and not exists (
      select 1 from ${events} o
      where o.${ctx.col("events", "recurrence")} = c.event_id and o.${ctx.col("events", "originalStart")} = r.at
    )`
    }`;

  const candidates =
    sources.length === 0
      ? ""
      : `with sources as (
    ${sources.join("\n    union\n    ")}
  ),
  candidates as (
    select distinct s.user_id, ${e("id")} as event_id, ${kind} as kind, ${e("startsAt")} as starts_at, ${e("endsAt")} as ends_at,
      ${e("tz")} as tz, ${recurrence.rule("e.")} as rrule, ${e("recurrence")} as recurrence, ${recurrence.exdates("e.")} as exdates, ${declines} as declines${rdates === undefined ? "" : `, ${rdates} as rdates`}
    from sources s
    join ${events} e on ${e("id")} = s.event_id
    where ${e("tenant")} = calendar_busy_blocks.tenant
      and ${ctx.is("events", "status", e("status"), ["cancelled"], true)}
      and ${opaque}
      and ${e("startsAt")} < calendar_busy_blocks.range_end
  )
  `;

  return `
create or replace function ${fn}(tenant ${ctx.idType}, user_ids uuid[], range_start timestamptz, range_end timestamptz)
returns table (user_id uuid, kind text, starts_at timestamptz, ends_at timestamptz, event_id uuid, declines boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return query
  ${candidates}${eventBlocks}${leaveBlocks(ctx, hoursTz)};
end;
$$;
${serviceGrant(`${fn}(${ctx.idType}, uuid[], timestamptz, timestamptz)`)}
`;
}

/** A jsonb array of `{ startsAt, endsAt }` for a tstzmultirange. */
const rangesJson = (multirange: string): string =>
  `coalesce((select jsonb_agg(jsonb_build_object('startsAt', lower(x), 'endsAt', upper(x)) order by lower(x)) from unnest(${multirange}) x), '[]'::jsonb)`;

function workingHoursFunctions(ctx: BlockSqlContext): string {
  if (!ctx.hasTable("workingHours")) {
    return "";
  }

  const hours = ctx.table("workingHours");
  const h = (column: string) => ctx.col("workingHours", column);
  const perms = moduleOperations("calendar");
  const manage = ctx.permission("manage", perms.manage);
  const read = ctx.permission("read", perms.read);

  const allowed = (tenant: string, key: string) =>
    `(auth.role() = 'service_role' or ${ctx.scope.can(tenant, key)})`;

  const settings = workingHoursSettings(ctx);
  const people = workingHoursPeople(ctx);
  const byEmployee = settings.employee;
  const cycle = settings.cycleWeeks > 1;
  const person = people.col;
  const staff = byEmployee ? ctx.of("employees") : undefined;

  const st = (column: string): string => staff?.col("employees", column) ?? "";

  const resolve = byEmployee
    ? `coalesce(set_calendar_working_hours.employee_id, (select we.${st("id")} from ${staff?.table("employees") ?? ""} we where we.${st("tenant")} = set_calendar_working_hours.tenant and we.${st("user")} = coalesce(set_calendar_working_hours.user_id, auth.uid()) limit 1))`
    : "coalesce(set_calendar_working_hours.user_id, auth.uid())";

  const userToo = byEmployee && ctx.has("workingHours", "user");

  const cycleCheck = cycle
    ? `
        or coalesce(x ->> 'week', '1') !~ '^[1-${settings.cycleWeeks}]$'`
    : "";

  return `${defaultHoursFunctions(ctx)}
-- Replaces a member's weekly hours: hours is [{ weekday, start, end }] with
-- ISO weekdays (1 is Monday) and local times in tz. Members set their own;
-- calendar managers set anyone's. An empty list clears them.
create or replace function ${ctx.fn("set_calendar_working_hours")}(tenant ${ctx.idType}, user_id uuid, tz text, hours jsonb${byEmployee ? ", employee_id uuid default null" : ""})
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := ${resolve};
  v_count integer;
begin
  if v_user is null then
    ${fail("CALENDAR_FORBIDDEN", byEmployee ? "sign in as an employee or pass an employee id" : "sign in or pass a user id")}
  end if;${
    byEmployee
      ? `
  if not exists (select 1 from ${staff?.table("employees") ?? ""} we where we.${st("tenant")} = set_calendar_working_hours.tenant and we.${st("id")} = v_user) then
    ${fail("CALENDAR_FORBIDDEN", "the employee isn't in this organization")}
  end if;`
      : ""
  }
  if not (
    ${allowed("set_calendar_working_hours.tenant", manage)}
    or (coalesce(${people.userOf("v_user")} = auth.uid(), false) and ${ctx.scope.can("set_calendar_working_hours.tenant", read)})
  ) then
    ${fail("CALENDAR_FORBIDDEN", "not allowed to set these working hours")}
  end if;
  if not exists (select 1 from pg_catalog.pg_timezone_names where name = coalesce(set_calendar_working_hours.tz, 'UTC')) then
    ${fail("CALENDAR_TZ_INVALID", "tz must be an IANA time zone", "22023")}
  end if;
  if jsonb_typeof(coalesce(set_calendar_working_hours.hours, '[]'::jsonb)) <> 'array' or exists (
    select 1 from jsonb_array_elements(coalesce(set_calendar_working_hours.hours, '[]'::jsonb)) x
    where case
      when jsonb_typeof(x) <> 'object'
        or coalesce(x ->> 'weekday', '') !~ '^[1-7]$'
        or coalesce(x ->> 'start', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
        or coalesce(x ->> 'end', '') !~ '^(([01][0-9]|2[0-3]):[0-5][0-9]|24:00)$'${cycleCheck} then true
      else x ->> 'end' <> '24:00' and (x ->> 'end')::time <= (x ->> 'start')::time
    end
  ) then
    ${fail("CALENDAR_HOURS_INVALID", `hours must be [{ weekday 1-7, start HH:MM, end HH:MM${cycle ? `, week 1-${settings.cycleWeeks}` : ""} }] with end after start`, "22023")}
  end if;
  delete from ${hours} where ${h("tenant")} = set_calendar_working_hours.tenant and ${person} = v_user;
  insert into ${hours} (${h("tenant")}, ${person}${userToo ? `, ${h("user")}` : ""}, ${h("weekday")}${cycle ? `, ${h("cycleWeek")}` : ""}, ${h("startsAt")}, ${h("endsAt")}, ${h("tz")})
  select distinct set_calendar_working_hours.tenant, v_user${userToo ? `, ${people.userOf("v_user")}` : ""}, (x ->> 'weekday')::smallint${cycle ? ", coalesce((x ->> 'week')::smallint, 1)" : ""}, (x ->> 'start')::time, (x ->> 'end')::time, coalesce(set_calendar_working_hours.tz, 'UTC')
  from jsonb_array_elements(coalesce(set_calendar_working_hours.hours, '[]'::jsonb)) x;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
${userGrant(`${ctx.fn("set_calendar_working_hours")}(${ctx.idType}, uuid, text, jsonb${byEmployee ? ", uuid" : ""})`)}

-- [{ userId, tz, hours: [{ weekday, start, end }] }] for the members that set
-- working hours. Runs as the caller, so the table's policy decides.
create or replace function ${ctx.fn("list_calendar_working_hours")}(tenant ${ctx.idType}, user_ids uuid[]${byEmployee ? ", employee_ids uuid[] default null" : ""})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('userId', ${byEmployee ? people.userOf("w.user_id") : "w.user_id"}${byEmployee ? ", 'employeeId', w.user_id" : ""}, 'tz', w.tz, 'hours', w.hours) order by w.user_id), '[]'::jsonb)
  from (
    select h.${person} as user_id, min(h.${h("tz")}) as tz,
      jsonb_agg(jsonb_build_object('weekday', h.${h("weekday")}${cycle ? `, 'week', h.${h("cycleWeek")}` : ""}, 'start', to_char(h.${h("startsAt")}, 'HH24:MI'), 'end', case when h.${h("endsAt")} = time '24:00' then '24:00' else to_char(h.${h("endsAt")}, 'HH24:MI') end) order by ${cycle ? `h.${h("cycleWeek")}, ` : ""}h.${h("weekday")}, h.${h("startsAt")}) as hours
    from ${hours} h
    where h.${h("tenant")} = list_calendar_working_hours.tenant
      and (list_calendar_working_hours.user_ids is null or ${byEmployee ? people.userOf(`h.${person}`) : `h.${h("user")}`} = any (list_calendar_working_hours.user_ids))${
        byEmployee
          ? `
      and (list_calendar_working_hours.employee_ids is null or h.${person} = any (list_calendar_working_hours.employee_ids))`
          : ""
      }
    group by h.${person}
  ) w
$$;
${userGrant(`${ctx.fn("list_calendar_working_hours")}(${ctx.idType}, uuid[]${byEmployee ? ", uuid[]" : ""})`)}
`;
}

/**
 * The free/busy `hours` CTE with employee owners, a rota of several weeks or
 * the organization's default week: rows of (user_id, tz, during, brk), where
 * brk marks a default break that comes off the working hours.
 */
function extendedHours(ctx: BlockSqlContext): string {
  const settings = workingHoursSettings(ctx);
  const people = workingHoursPeople(ctx);
  const h = (column: string) => `h.${ctx.col("workingHours", column)}`;
  const user = people.userOf(`h.${people.col}`);

  const days = (tz: string): string => `cross join lateral generate_series(
      ((calendar_free_busy.range_start at time zone ${tz})::date - 1)::timestamp,
      ((calendar_free_busy.range_end at time zone ${tz})::date)::timestamp,
      interval '1 day'
    ) d (day)`;

  const week = (column: string): string =>
    settings.cycleWeeks > 1
      ? `
      and ${column} = ${cycleWeekOf(settings, "d.day")}`
      : "";

  const own = `
    select ${user} as user_id, ${h("tz")} as tz,
      tstzrange((d.day + ${h("startsAt")}) at time zone ${h("tz")}, (d.day + ${h("endsAt")}) at time zone ${h("tz")}) * v_window as during,
      false as brk
    from ${ctx.table("workingHours")} h
    ${days(h("tz"))}
    where ${h("tenant")} = calendar_free_busy.tenant
      and ${user} = any (calendar_free_busy.user_ids)
      and extract(isodow from d.day) = ${h("weekday")}${week(h("cycleWeek"))}`;

  if (!settings.defaults) {
    return `,
  hours as (${own}
  )`;
  }

  const f = (column: string) => `f.${ctx.col("defaultHours", column)}`;

  return `,
  hours as (${own}
    union all
    select m.user_id, ${f("tz")},
      tstzrange((d.day + ${f("startsAt")}) at time zone ${f("tz")}, (d.day + ${f("endsAt")}) at time zone ${f("tz")}) * v_window,
      ${f("kind")} = 'break'
    from unnest(calendar_free_busy.user_ids) m (user_id)
    cross join ${ctx.table("defaultHours")} f
    ${days(f("tz"))}
    where ${f("tenant")} = calendar_free_busy.tenant
      and m.user_id is not null
      and not ${f("paid")}
      and extract(isodow from d.day) = ${f("weekday")}${week(f("cycleWeek"))}
      and not exists (
        select 1 from ${ctx.table("workingHours")} h
        where ${h("tenant")} = calendar_free_busy.tenant and ${user} = m.user_id
      )
  )`;
}

function freeBusy(ctx: BlockSqlContext): string {
  const fn = ctx.fn("calendar_free_busy");
  const perms = moduleOperations("calendar");
  const read = ctx.permission("read", perms.read);
  const h = (column: string) => `h.${ctx.col("workingHours", column)}`;

  const settings = ctx.hasTable("workingHours")
    ? workingHoursSettings(ctx)
    : undefined;

  const plain =
    settings === undefined ||
    (!settings.employee && settings.cycleWeeks === 1 && !settings.defaults);

  const table = ctx.hasTable("workingHours");

  const plainHours = (): string => `,
  hours as (
    select ${h("user")} as user_id, ${h("tz")} as tz,
      tstzrange((d.day + ${h("startsAt")}) at time zone ${h("tz")}, (d.day + ${h("endsAt")}) at time zone ${h("tz")}) * v_window as during
    from ${ctx.table("workingHours")} h
    cross join lateral generate_series(
      ((calendar_free_busy.range_start at time zone ${h("tz")})::date - 1)::timestamp,
      ((calendar_free_busy.range_end at time zone ${h("tz")})::date)::timestamp,
      interval '1 day'
    ) d (day)
    where ${h("tenant")} = calendar_free_busy.tenant
      and ${h("user")} = any (calendar_free_busy.user_ids)
      and extract(isodow from d.day) = ${h("weekday")}
  )`;

  const plainWorking = (): string => `,
      'tz', (select min(w.tz) from hours w where w.user_id = u.user_id),
      'workingHours', case when exists (select 1 from hours w where w.user_id = u.user_id)
        then ${rangesJson("(select range_agg(w.during) from hours w where w.user_id = u.user_id)")} end`;

  const extendedWorking = (): string => `,
      'tz', (select min(w.tz) from hours w where w.user_id = u.user_id),
      'workingHours', case when exists (select 1 from hours w where w.user_id = u.user_id and not w.brk)
        then ${rangesJson("(select range_agg(w.during) filter (where not w.brk) - coalesce(range_agg(w.during) filter (where w.brk), '{}'::tstzmultirange) from hours w where w.user_id = u.user_id)")} end`;

  const hours = table ? (plain ? plainHours() : extendedHours(ctx)) : "";
  const working = table ? (plain ? plainWorking() : extendedWorking()) : "";

  const of = (filter: string) =>
    rangesJson(
      `(select range_agg(b.during) from blocks b where b.user_id = u.user_id${filter})`,
    );

  return `
-- Busy, out-of-office and focus-time ranges per member, merged and clipped to
-- [range_start, range_end), with their working hours in it. It answers when
-- people are busy, never why: it returns no titles.
create or replace function ${fn}(tenant ${ctx.idType}, user_ids uuid[], range_start timestamptz, range_end timestamptz)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_window tstzrange;
begin
  if calendar_free_busy.range_start is null or calendar_free_busy.range_end is null
    or calendar_free_busy.range_end <= calendar_free_busy.range_start
    or calendar_free_busy.range_end - calendar_free_busy.range_start > interval '${MAX_DAYS} days' then
    ${fail("CALENDAR_RANGE_INVALID", `the range must end after it starts and cover at most ${MAX_DAYS} days`, "22023")}
  end if;
  if coalesce(cardinality(calendar_free_busy.user_ids), 0) not between 1 and ${MAX_USERS} then
    ${fail("CALENDAR_RANGE_INVALID", `ask for 1 to ${MAX_USERS} members`, "22023")}
  end if;
  if not (auth.role() = 'service_role' or ${ctx.scope.can("calendar_free_busy.tenant", read)}) then
    ${fail("CALENDAR_FORBIDDEN", "not allowed to read this calendar")}
  end if;
  v_window := tstzrange(calendar_free_busy.range_start, calendar_free_busy.range_end);
  return (
    with blocks as (
      select b.user_id, b.kind, tstzrange(b.starts_at, b.ends_at) * v_window as during
      from ${ctx.fn("calendar_busy_blocks")}(calendar_free_busy.tenant, calendar_free_busy.user_ids, calendar_free_busy.range_start, calendar_free_busy.range_end) b
    )${hours},
    members as (
      select m.user_id, min(m.ord) as ord
      from unnest(calendar_free_busy.user_ids) with ordinality m (user_id, ord)
      where m.user_id is not null
      group by m.user_id
    )
    select coalesce(jsonb_agg(jsonb_build_object(
      'userId', u.user_id,
      'busy', ${of("")},
      'outOfOffice', ${of(" and b.kind = 'out_of_office'")},
      'focusTime', ${of(" and b.kind = 'focus_time'")}${working}
    ) order by u.ord), '[]'::jsonb)
    from members u
  );
end;
$$;
${userGrant(`${fn}(${ctx.idType}, uuid[], timestamptz, timestamptz)`)}
`;
}

/**
 * Auto-decline: an invitation to a single event (or one occurrence override)
 * starts declined when the invitee has approved leave, or an out-of-office or
 * focus-time block with auto_decline, over it. Saving such a block declines the
 * open invitations it covers. Series are left alone, and an answer the invitee
 * already gave is never changed.
 */
function autoDecline(ctx: BlockSqlContext): string {
  if (!ctx.hasTable("attendees") || !ctx.has("events", "kind")) {
    return "";
  }

  const events = ctx.table("events");
  const attendees = ctx.table("attendees");
  const e = (column: string) => ctx.col("events", column);
  const a = (column: string) => ctx.col("attendees", column);
  const busy = ctx.fn("calendar_busy_blocks");
  const invite = ctx.fn("calendar_attendee_auto_decline");
  const block = ctx.fn("calendar_block_auto_decline");

  const inviteTrigger = sqlIdent(
    `bsb_${ctx.tableName("attendees").name}_auto_decline`,
  );

  const features = calendarFeatures(ctx);
  const recurrence = recurrenceSql(ctx);

  const owned =
    ctx.has("calendars", "ownerType") &&
    ctx.has("calendars", "ownerId") &&
    ctx.has("events", "autoDecline");

  const blockSql = owned
    ? `
create or replace function ${block}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner uuid;
begin
  select case when ${ownerText(ctx, "k.")} ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then ${ownerText(ctx, "k.")}::uuid end
    into v_owner
  from ${ctx.table("calendars")} k
  where k.${ctx.col("calendars", "id")} = new.${e("calendar")} and k.${ctx.col("calendars", "ownerType")} = 'user';
  if v_owner is null${features.table ? ` or ${recurrence.recurring("new.")}` : ""} then
    return null;
  end if;
  update ${attendees} a set ${a("response")} = ${ctx.value("attendees", "response", "declined")}
  from ${events} x
  where a.${a("event")} = x.${e("id")}
    and a.${a("user")} = v_owner
    and ${ctx.is("attendees", "response", `a.${a("response")}`, ["needs-action"])}
    and x.${e("tenant")} = new.${e("tenant")}
    and x.${e("id")} <> new.${e("id")}
    and ${recurrence.single("x.")}
    and ${ctx.is("events", "kind", `x.${e("kind")}`, ["event"])}
    and ${ctx.is("events", "status", `x.${e("status")}`, ["cancelled"], true)}
    and x.${e("startsAt")} < new.${e("endsAt")}
    and x.${e("endsAt")} > new.${e("startsAt")};
  return null;
end;
$$;
${triggerGrant(`${block}()`)}
drop trigger if exists ${sqlIdent(`bsb_${ctx.tableName("events").name}_auto_decline`)} on ${events};
create trigger ${sqlIdent(`bsb_${ctx.tableName("events").name}_auto_decline`)}
after insert or update of ${e("startsAt")}, ${e("endsAt")}, ${e("kind")}, ${e("autoDecline")}, ${e("status")} on ${events}
for each row
when (${ctx.is("events", "kind", `new.${e("kind")}`, ["event"], true)} and new.${e("autoDecline")} and ${ctx.is("events", "status", `new.${e("status")}`, ["cancelled"], true)}${features.table ? "" : ` and ${recurrence.single("new.")}`})
execute function ${block}();
`
    : "";

  return `
create or replace function ${invite}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_event record;
begin
  select x.${e("tenant")} as tenant, x.${e("startsAt")} as starts_at, x.${e("endsAt")} as ends_at
    into v_event
  from ${events} x
  where x.${e("id")} = new.${a("event")} and ${recurrence.single("x.")} and ${ctx.is("events", "kind", `x.${e("kind")}`, ["event"])} and ${ctx.is("events", "status", `x.${e("status")}`, ["cancelled"], true)};
  if found and exists (
    select 1 from ${busy}(v_event.tenant, array[new.${a("user")}], v_event.starts_at, v_event.ends_at) b
    where b.declines and b.event_id is distinct from new.${a("event")}
  ) then
    new.${a("response")} := ${ctx.value("attendees", "response", "declined")};
  end if;
  return new;
end;
$$;
${triggerGrant(`${invite}()`)}
drop trigger if exists ${inviteTrigger} on ${attendees};
create trigger ${inviteTrigger}
before insert or update of ${a("user")} on ${attendees}
for each row
when (new.${a("user")} is not null and ${ctx.is("attendees", "response", `new.${a("response")}`, ["needs-action"])})
execute function ${invite}();
${blockSql}`;
}

/** The working-hours table, created with the calendar's tables. */
export function workingHoursTable(ctx: BlockSqlContext): string {
  if (!ctx.manages || !ctx.hasTable("workingHours")) {
    return "";
  }

  const hours = ctx.table("workingHours");
  const h = (column: string) => ctx.col("workingHours", column);
  const name = ctx.tableName("workingHours").name;
  const read = ctx.permission("read", moduleOperations("calendar").read);

  const settings = workingHoursSettings(ctx);
  const people = workingHoursPeople(ctx);
  const cycle = settings.cycleWeeks > 1;

  const person = settings.employee
    ? `${ctx.has("workingHours", "user") ? `${h("user")} uuid,\n  ` : ""}${h("employee")} uuid not null`
    : `${h("user")} uuid not null`;

  const week = cycle
    ? `\n  ${h("cycleWeek")} smallint not null default 1 check (${h("cycleWeek")} between 1 and ${settings.cycleWeeks}),`
    : "";

  const own = settings.employee
    ? `${people.userOf(people.col)} = (select auth.uid())`
    : `${h("user")} = (select auth.uid())`;

  return `create table if not exists ${hours} (
  ${h("id")} uuid primary key default gen_random_uuid(),
  ${h("tenant")} ${ctx.idType} not null,
  ${person},
  ${h("weekday")} smallint not null check (${h("weekday")} between 1 and 7),${week}
  ${h("startsAt")} time not null,
  ${h("endsAt")} time not null,
  ${h("tz")} text not null default 'UTC',
  check (${h("endsAt")} > ${h("startsAt")}),
  unique (${h("tenant")}, ${people.col}, ${h("weekday")}, ${cycle ? `${h("cycleWeek")}, ` : ""}${h("startsAt")})
);
${lockTable(hours, { read: true })}
${renderPolicy(makePolicy({ table: hours, name: `${name}_read`, command: "select", roles: ["authenticated"], using: `${ctx.scope.check(h("tenant"), read)} or ${own}` }), { target: hours })}
`;
}

/** Availability: working hours, free/busy and auto-decline. */
export function availabilitySql(ctx: BlockSqlContext): string {
  return `${ruleStarts(ctx)}${busyBlocks(ctx)}${workingHoursFunctions(ctx)}${freeBusy(ctx)}${autoDecline(ctx)}`;
}

export function availabilityContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "calendar_rule_starts",
      args: ["timestamptz", "text", "text", "timestamptz", "timestamptz"],
      returns: "setof timestamptz",
    },
    {
      name: "calendar_free_busy",
      args: ["{id}", "uuid[]", "timestamptz", "timestamptz"],
      returns: "jsonb",
    },
    ...(ctx.hasTable("workingHours")
      ? [
          {
            name: "set_calendar_working_hours",
            args: workingHoursSettings(ctx).employee
              ? ["{id}", "uuid", "text", "jsonb", "uuid"]
              : ["{id}", "uuid", "text", "jsonb"],
            returns: "integer",
          },
          {
            name: "list_calendar_working_hours",
            args: workingHoursSettings(ctx).employee
              ? ["{id}", "uuid[]", "uuid[]"]
              : ["{id}", "uuid[]"],
            returns: "jsonb",
          },
          ...(workingHoursSettings(ctx).defaults
            ? [
                {
                  name: "set_calendar_default_hours",
                  args: ["{id}", "text", "jsonb", "jsonb"],
                  returns: "integer",
                },
                {
                  name: "get_calendar_default_hours",
                  args: ["{id}"],
                  returns: "jsonb",
                },
              ]
            : []),
        ]
      : []),
  ];
}
