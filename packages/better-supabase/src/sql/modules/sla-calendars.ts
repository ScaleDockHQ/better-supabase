import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { recordGuard, requireTouched } from "../record-guard.ts";
import { fail, userGrant } from "../shared.ts";
import {
  registeredIdMatches,
  registeredSubjects,
} from "../subject-registry.ts";

/** The `automations` block's context, whose rule fields criteria read. */
export function automationRules(
  ctx: BlockSqlContext,
): ReturnType<BlockSqlContext["of"]> | undefined {
  return ctx.installed("automations") ? ctx.of("automations") : undefined;
}

/** The permission checks the SLA functions share. */
interface SlaChecks {
  readonly read: string;
  readonly manage: string;
  readonly service: string;
}

/** `sla_holidays`: the dates of a holiday calendar. */
export function holidaysSql(ctx: BlockSqlContext): string {
  const fn = (name: string): string => ctx.fn(name);
  const t = (table: string): string => ctx.table(table);
  const c = (column: string): string => ctx.col("calendars", column);
  const policyHas = (column: string): boolean => ctx.has("policies", column);

  return `-- The dates of a holiday calendar, or null without one.
create or replace function ${fn("sla_holidays")}(calendar uuid)
returns date[]
language sql
stable
security definer
set search_path = ''
as $$
  select ${policyHas("calendar") ? `(select coalesce(array_agg((h ->> 'on')::date), '{}'::date[]) from ${t("calendars")} c cross join lateral jsonb_array_elements(c.${c("holidays")}) h where c.${c("id")} = sla_holidays.calendar)` : "null::date[]"}
$$;
revoke execute on function ${fn("sla_holidays")}(uuid) from public, anon, authenticated;
grant execute on function ${fn("sla_holidays")}(uuid) to service_role;

-- The time zone of a holiday calendar, or null for the configured one.
create or replace function ${fn("sla_time_zone")}(calendar uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select ${policyHas("calendar") ? `(select c.${c("timeZone")} from ${t("calendars")} c where c.${c("id")} = sla_time_zone.calendar)` : "null::text"}
$$;
revoke execute on function ${fn("sla_time_zone")}(uuid) from public, anon, authenticated;
grant execute on function ${fn("sla_time_zone")}(uuid) to service_role;`;
}

/**
 * The holiday calendar functions and \`sla_subject_row\`, which criteria read a
 * record through.
 */
export function calendarSql(ctx: BlockSqlContext, checks: SlaChecks): string {
  const { read, manage, service } = checks;
  const fn = (name: string): string => ctx.fn(name);
  const t = (table: string): string => ctx.table(table);
  const c = (column: string): string => ctx.col("calendars", column);
  const policyHas = (column: string): boolean => ctx.has("policies", column);
  const rules = automationRules(ctx);

  return `${
    policyHas("calendar")
      ? `-- Creates or changes a holiday calendar: attrs is { name, holidays, timeZone }
-- with holidays as [{ on: 'YYYY-MM-DD', name }]; holidays replaces the list.
-- timeZone is an IANA zone for its business hours, or null for the
-- configured one.
create or replace function ${fn("upsert_sla_calendar")}(tenant ${ctx.idType}, calendar uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := upsert_sla_calendar.calendar;
begin
  if not (${service} or ${ctx.scope.can("upsert_sla_calendar.tenant", manage)}) then
    ${fail("SLA_FORBIDDEN", "not allowed to manage service levels")}
  end if;
  if jsonb_typeof(upsert_sla_calendar.attrs) is distinct from 'object' then
    ${fail("SLA_CALENDAR_INVALID", "attrs must be an object", "22023")}
  end if;
  if upsert_sla_calendar.attrs ? 'holidays' and (
    jsonb_typeof(upsert_sla_calendar.attrs -> 'holidays') is distinct from 'array'
    or jsonb_array_length(upsert_sla_calendar.attrs -> 'holidays') > 1000
    or exists (
      select 1 from jsonb_array_elements(upsert_sla_calendar.attrs -> 'holidays') h
      where jsonb_typeof(h) <> 'object' or coalesce(h ->> 'on', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
    )
  ) then
    ${fail("SLA_CALENDAR_INVALID", "holidays are a list of { on: YYYY-MM-DD, name }", "22023")}
  end if;
  if nullif(upsert_sla_calendar.attrs ->> 'timeZone', '') is not null and not exists (
    select 1 from pg_catalog.pg_timezone_names z where z.name = upsert_sla_calendar.attrs ->> 'timeZone'
  ) then
    ${fail("SLA_CALENDAR_TIME_ZONE_INVALID", "timeZone must be an IANA time zone, such as Europe/Amsterdam", "22023")}
  end if;
  begin
    if v_id is null then
      insert into ${t("calendars")} (${c("tenant")}, ${c("name")}, ${c("holidays")}, ${c("timeZone")})
      values (upsert_sla_calendar.tenant, upsert_sla_calendar.attrs ->> 'name', coalesce(upsert_sla_calendar.attrs -> 'holidays', '[]'::jsonb), nullif(upsert_sla_calendar.attrs ->> 'timeZone', ''))
      returning ${c("id")} into v_id;
    else
      ${requireTouched(
        `update ${t("calendars")} x set
        ${c("name")} = coalesce(upsert_sla_calendar.attrs ->> 'name', x.${c("name")}),
        ${c("holidays")} = coalesce(upsert_sla_calendar.attrs -> 'holidays', x.${c("holidays")}),
        ${c("timeZone")} = case when upsert_sla_calendar.attrs ? 'timeZone' then nullif(upsert_sla_calendar.attrs ->> 'timeZone', '') else x.${c("timeZone")} end,
        ${c("updatedAt")} = now()
      where x.${c("id")} = v_id and x.${c("tenant")} = upsert_sla_calendar.tenant;`,
        fail("SLA_CALENDAR_NOT_FOUND", "calendar not found", "P0002"),
        6,
      )}
    end if;
  exception when unique_violation then
    ${fail("SLA_CALENDAR_TAKEN", "another calendar in this organization has this name", "23505")}
  when check_violation or not_null_violation or invalid_datetime_format or datetime_field_overflow then
    ${fail("SLA_CALENDAR_INVALID", "a calendar needs a name and valid dates", "22023")}
  end;
  return (select to_jsonb(x) from ${t("calendars")} x where x.${c("id")} = v_id);
end;
$$;
${userGrant(`${fn("upsert_sla_calendar")}(${ctx.idType}, uuid, jsonb)`)}

-- The organization's holiday calendars by name.
create or replace function ${fn("list_sla_calendars")}(tenant ${ctx.idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${service} or ${ctx.scope.can("list_sla_calendars.tenant", read)}) then
    ${fail("SLA_FORBIDDEN", "not allowed to read service levels")}
  end if;
  return coalesce((
    select jsonb_agg(to_jsonb(x) order by x.${c("name")})
    from ${t("calendars")} x where x.${c("tenant")} = list_sla_calendars.tenant
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_sla_calendars")}(${ctx.idType})`)}

-- Removes a calendar; policies that used it count every working day again.
create or replace function ${fn("delete_sla_calendar")}(calendar uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
begin
  select x.${c("tenant")} into v_tenant from ${t("calendars")} x where x.${c("id")} = delete_sla_calendar.calendar;
  if v_tenant is null then
    return false;
  end if;
  ${recordGuard({
    scope: ctx.scope,
    tenant: "v_tenant",
    read,
    write: manage,
    missing: "return false;",
    forbidden: fail("SLA_FORBIDDEN", "not allowed to manage service levels"),
    service,
  })}
  delete from ${t("calendars")} x where x.${c("id")} = delete_sla_calendar.calendar;
  return true;
end;
$$;
${userGrant(`${fn("delete_sla_calendar")}(uuid)`)}

`
      : ""
  }${
    policyHas("criteria") && rules !== undefined
      ? `-- The columns of a record, as the rule fields' columns name them. Reads the
-- table directly, so only definer code calls it. PL/pgSQL binds the subject
-- tables at call time, so a module installed later can register a subject.
create or replace function ${fn("sla_subject_row")}(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
${subjectRowBody(ctx)}
end;
$$;
revoke execute on function ${fn("sla_subject_row")}(text, text) from public, anon, authenticated;
grant execute on function ${fn("sla_subject_row")}(text, text) to service_role;

`
      : ""
  }-`;
}

/**
 * The body of `sla_subject_row`: a case over the registered subjects with a
 * tenant, or a plain null when there are none, since a case needs one when.
 */
function subjectRowBody(ctx: BlockSqlContext): string {
  const whens = registeredSubjects(ctx.subjects, ctx.naming)
    .filter((subject) => subject.tenant !== undefined)
    .map(
      (subject) =>
        `    when ${sqlString(subject.type)} then (select to_jsonb(s) from ${subject.qualified} s where ${registeredIdMatches(subject, "sla_subject_row.subject_id")})`,
    );

  return whens.length === 0
    ? "  return null::jsonb;"
    : `  return case sla_subject_row.subject_type
${whens.join("\n")}
    else null::jsonb
  end;`;
}
