import type { BlockSqlContext, BlockSqlTableSpec } from "../context.ts";

import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { fail, lockTable, userGrant } from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";

const WHERE = "blocks.calendar.options.workingHours";

/** The organization's default week, with its breaks. */
export const DEFAULT_HOURS_TABLE: BlockSqlTableSpec = {
  name: "calendar_default_hours",
  app: { onlyWhenMapped: true },
  optionalTable: true,
  columns: {
    id: "id",
    tenant: "tenant_id",
    kind: "kind",
    weekday: "weekday",
    cycleWeek: "cycle_week",
    startsAt: "starts_at",
    endsAt: "ends_at",
    paid: "paid",
    label: "label",
    tz: "tz",
  },
};

export interface WorkingHoursSettings {
  readonly employee: boolean;
  readonly cycleWeeks: number;
  readonly cycleAnchor: string;
  readonly defaults: boolean;
}

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

/** The parsed `workingHours` option; every field off by default. */
export function workingHoursSettings(
  ctx: BlockSqlContext,
): WorkingHoursSettings {
  const raw: unknown = ctx.option("workingHours");
  const value = isRecord(raw) ? raw : {};

  if (raw !== undefined && !isRecord(raw)) {
    throw new TypeError(`${WHERE} takes an object`);
  }

  const owner = value["owner"] ?? "user";

  if (owner !== "user" && owner !== "employee") {
    throw new TypeError(`${WHERE}.owner takes "user" or "employee"`);
  }

  const cycleWeeks = value["cycleWeeks"] ?? 1;

  if (
    typeof cycleWeeks !== "number" ||
    !Number.isInteger(cycleWeeks) ||
    cycleWeeks < 1 ||
    cycleWeeks > 4
  ) {
    throw new TypeError(`${WHERE}.cycleWeeks takes 1 to 4`);
  }

  const cycleAnchor = value["cycleAnchor"] ?? "2001-01-01";

  if (
    typeof cycleAnchor !== "string" ||
    !/^\d{4}-\d{2}-\d{2}$/.test(cycleAnchor) ||
    Number.isNaN(Date.parse(`${cycleAnchor}T00:00:00Z`)) ||
    new Date(`${cycleAnchor}T00:00:00Z`).getUTCDay() !== 1
  ) {
    throw new TypeError(`${WHERE}.cycleAnchor takes a Monday, YYYY-MM-DD`);
  }

  const defaults = value["defaults"] ?? false;

  if (typeof defaults !== "boolean") {
    throw new TypeError(`${WHERE}.defaults takes true or false`);
  }

  const employee = owner === "employee";

  if (employee) {
    if (!ctx.installed("employees") || ctx.of("employees").mode === "custom") {
      throw new TypeError(
        `${WHERE}.owner "employee" needs the employees block's tables`,
      );
    }

    if (!ctx.has("workingHours", "employee")) {
      throw new TypeError(
        `${WHERE}.owner "employee" needs columns.workingHours.employee`,
      );
    }
  } else if (!ctx.has("workingHours", "user")) {
    throw new TypeError(
      `blocks.calendar.columns.workingHours.user can be null only with ${WHERE}.owner "employee"`,
    );
  }

  if (cycleWeeks > 1 && !ctx.has("workingHours", "cycleWeek")) {
    throw new TypeError(
      `${WHERE}.cycleWeeks needs columns.workingHours.cycleWeek`,
    );
  }

  if (defaults && !ctx.hasTable("defaultHours")) {
    throw new TypeError(`${WHERE}.defaults needs the defaultHours table`);
  }

  return { employee, cycleWeeks, cycleAnchor, defaults };
}

/** The working-hours columns a default render leaves out. */
export function unusedWorkingHoursColumns(
  ctx: BlockSqlContext,
): readonly string[] {
  const settings = workingHoursSettings(ctx);

  return [
    ...(settings.employee ? [] : ["employee"]),
    ...(settings.cycleWeeks > 1 ? [] : ["cycleWeek"]),
  ];
}

/** The rota week (1 to `cycleWeeks`) of the date expression `day`. */
export function cycleWeekOf(
  settings: WorkingHoursSettings,
  day: string,
): string {
  const n = settings.cycleWeeks;

  return `(((floor((${day}::date - date '${settings.cycleAnchor}') / 7.0)::integer % ${n}) + ${n}) % ${n} + 1)`;
}

/** The SQL helpers working hours read the person through. */
export interface WorkingHoursPeople {
  /** The person column of `calendar_working_hours`. */
  readonly col: string;
  /** The user (uuid, null without an account) behind person `id`. */
  readonly userOf: (id: string) => string;
}

export function workingHoursPeople(ctx: BlockSqlContext): WorkingHoursPeople {
  const settings = workingHoursSettings(ctx);

  if (!settings.employee) {
    return { col: ctx.col("workingHours", "user"), userOf: (id) => id };
  }

  const staff = ctx.of("employees");
  const e = (column: string): string => staff.col("employees", column);

  return {
    col: ctx.col("workingHours", "employee"),
    userOf: (id) =>
      `(select wo.${e("user")} from ${staff.table("employees")} wo where wo.${e("id")} = ${id})`,
  };
}

/** The `calendar_default_hours` table, when `defaults` is on. */
export function defaultHoursTable(ctx: BlockSqlContext): string {
  if (
    !ctx.manages ||
    !ctx.hasTable("workingHours") ||
    !workingHoursSettings(ctx).defaults ||
    !ctx.owns("defaultHours")
  ) {
    return "";
  }

  const settings = workingHoursSettings(ctx);
  const table = ctx.table("defaultHours");
  const d = (column: string): string => ctx.col("defaultHours", column);
  const name = ctx.tableName("defaultHours").name;
  const read = ctx.permission("read", moduleOperations("calendar").read);

  return `
-- The organization's default week: work stretches and breaks, which free/busy
-- uses for people who set no working hours of their own.
create table if not exists ${table} (
  ${d("id")} uuid primary key default gen_random_uuid(),
  ${d("tenant")} ${ctx.idType} not null,
  ${d("kind")} text not null default 'work' check (${d("kind")} in ('work', 'break')),
  ${d("weekday")} smallint not null check (${d("weekday")} between 1 and 7),
  ${d("cycleWeek")} smallint not null default 1 check (${d("cycleWeek")} between 1 and ${settings.cycleWeeks}),
  ${d("startsAt")} time not null,
  ${d("endsAt")} time not null,
  -- Breaks only: whether the break counts as worked time.
  ${d("paid")} boolean not null default false,
  ${d("label")} text check (${d("label")} is null or length(${d("label")}) <= 200),
  ${d("tz")} text not null default 'UTC',
  check (${d("endsAt")} > ${d("startsAt")}),
  unique (${d("tenant")}, ${d("kind")}, ${d("weekday")}, ${d("cycleWeek")}, ${d("startsAt")})
);
${lockTable(table, { read: true })}
${renderPolicy(makePolicy({ table, name: `${name}_read`, command: "select", roles: ["authenticated"], using: ctx.scope.check(d("tenant"), read) }), { target: table })}
`;
}

/** `set_calendar_default_hours` and `get_calendar_default_hours`. */
export function defaultHoursFunctions(ctx: BlockSqlContext): string {
  if (!ctx.hasTable("workingHours") || !workingHoursSettings(ctx).defaults) {
    return "";
  }

  const settings = workingHoursSettings(ctx);
  const table = ctx.table("defaultHours");
  const d = (column: string): string => ctx.col("defaultHours", column);
  const perms = moduleOperations("calendar");
  const manage = ctx.permission("manage", perms.manage);
  const read = ctx.permission("read", perms.read);
  const set = ctx.fn("set_calendar_default_hours");
  const get = ctx.fn("get_calendar_default_hours");

  const invalid = (
    list: string,
    extra: string,
  ): string => `jsonb_typeof(coalesce(${list}, '[]'::jsonb)) <> 'array' or exists (
    select 1 from jsonb_array_elements(coalesce(${list}, '[]'::jsonb)) x
    where case
      when jsonb_typeof(x) <> 'object'
        or coalesce(x ->> 'weekday', '') !~ '^[1-7]$'
        or coalesce(x ->> 'week', '1') !~ '^[1-${settings.cycleWeeks}]$'
        or coalesce(x ->> 'start', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
        or coalesce(x ->> 'end', '') !~ '^(([01][0-9]|2[0-3]):[0-5][0-9]|24:00)$'${extra} then true
      else x ->> 'end' <> '24:00' and (x ->> 'end')::time <= (x ->> 'start')::time
    end
  )`;

  const stretch = (row: string, extra: string): string =>
    `jsonb_build_object('weekday', ${row}.${d("weekday")}, 'week', ${row}.${d("cycleWeek")}, 'start', to_char(${row}.${d("startsAt")}, 'HH24:MI'), 'end', case when ${row}.${d("endsAt")} = time '24:00' then '24:00' else to_char(${row}.${d("endsAt")}, 'HH24:MI') end${extra})`;

  return `
-- Replaces the organization's default week: hours and breaks are
-- [{ weekday, start, end, week? }], breaks also take paid and label. Needs
-- calendar manage. Empty lists clear it.
create or replace function ${set}(tenant ${ctx.idType}, tz text, hours jsonb, breaks jsonb default '[]'::jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_count integer;
begin
  if not (auth.role() = 'service_role' or ${ctx.scope.can("tenant", manage)}) then
    ${fail("CALENDAR_FORBIDDEN", "not allowed to set the default working hours")}
  end if;
  if not exists (select 1 from pg_catalog.pg_timezone_names where name = coalesce(tz, 'UTC')) then
    ${fail("CALENDAR_TZ_INVALID", "tz must be an IANA time zone", "22023")}
  end if;
  if ${invalid("hours", "")} or ${invalid(
    "breaks",
    `
        or coalesce(x ->> 'paid', 'false') not in ('true', 'false')
        or length(coalesce(x ->> 'label', '')) > 200`,
  )} then
    ${fail("CALENDAR_HOURS_INVALID", "hours and breaks must be [{ weekday 1-7, start HH:MM, end HH:MM, week }] with end after start", "22023")}
  end if;
  delete from ${table} x where x.${d("tenant")} = tenant;
  insert into ${table} (${d("tenant")}, ${d("kind")}, ${d("weekday")}, ${d("cycleWeek")}, ${d("startsAt")}, ${d("endsAt")}, ${d("paid")}, ${d("label")}, ${d("tz")})
  select distinct on (y.kind, y.weekday, y.week, y.starts_at) tenant, y.kind, y.weekday, y.week, y.starts_at, y.ends_at, y.paid, y.label, coalesce(tz, 'UTC')
  from (
    select 'work' as kind, (x ->> 'weekday')::smallint as weekday, coalesce((x ->> 'week')::smallint, 1) as week, (x ->> 'start')::time as starts_at, (x ->> 'end')::time as ends_at, false as paid, null::text as label
    from jsonb_array_elements(coalesce(hours, '[]'::jsonb)) x
    union all
    select 'break', (x ->> 'weekday')::smallint, coalesce((x ->> 'week')::smallint, 1), (x ->> 'start')::time, (x ->> 'end')::time, coalesce((x ->> 'paid')::boolean, false), nullif(trim(x ->> 'label'), '')
    from jsonb_array_elements(coalesce(breaks, '[]'::jsonb)) x
  ) y;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
${userGrant(`${set}(${ctx.idType}, text, jsonb, jsonb)`)}

-- { tz, hours, breaks } of the organization's default week, or null when it
-- has none. Needs calendar read.
create or replace function ${get}(tenant ${ctx.idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (auth.role() = 'service_role' or ${ctx.scope.can("tenant", read)}) then
    ${fail("CALENDAR_FORBIDDEN", "not allowed to read this calendar")}
  end if;
  return (
    select jsonb_build_object(
      'tz', min(x.${d("tz")}),
      'hours', coalesce(jsonb_agg(${stretch("x", "")} order by x.${d("cycleWeek")}, x.${d("weekday")}, x.${d("startsAt")}) filter (where x.${d("kind")} = 'work'), '[]'::jsonb),
      'breaks', coalesce(jsonb_agg(${stretch("x", `, 'paid', x.${d("paid")}, 'label', x.${d("label")}`)} order by x.${d("cycleWeek")}, x.${d("weekday")}, x.${d("startsAt")}) filter (where x.${d("kind")} = 'break'), '[]'::jsonb)
    )
    from ${table} x
    where x.${d("tenant")} = tenant
    having count(*) > 0
  );
end;
$$;
${userGrant(`${get}(${ctx.idType})`)}
`;
}
