import type { PublicHolidaysEvents } from "../../blocks/public-holidays/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  extraFieldsArg,
  extraFieldsJson,
  fail,
  lockTable,
  SERVICE_CALLER,
  schemaPreamble,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";
import { holidayData } from "./public-holidays-data.ts";

/** The keys the calendar reads return next to the extra columns. */
const RESERVED = ["fields", "holidays"] as const;

const CALENDAR_PAYLOAD = [
  "organizationId",
  "id",
  "country",
  "region",
  "name",
] as const;

const EVENTS: BlockSqlEvents<PublicHolidaysEvents> = {
  "holiday_calendar.created": {
    subject: "holiday-calendars",
    payload: CALENDAR_PAYLOAD,
  },
  "holiday_calendar.seeded": {
    subject: "holiday-calendars",
    payload: [...CALENDAR_PAYLOAD, "added"],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    holiday_calendar: { table: "calendars", singular: "holiday_calendar" },
  },
  events: EVENTS,
  tables: {
    calendars: {
      name: "holiday_calendars",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        country: "country",
        region: "region",
        name: "name",
        createdAt: "created_at",
      },
    },
    holidays: {
      name: "public_holidays",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        calendar: "calendar_id",
        on: "on_date",
        name: "name",
      },
    },
  },
};

function tables(ctx: BlockSqlContext): string {
  const calendars = ctx.table("calendars");
  const holidays = ctx.table("holidays");
  const c = (column: string): string => ctx.col("calendars", column);
  const h = (column: string): string => ctx.col("holidays", column);
  const read = ctx.permission("read", moduleOperations("public-holidays").read);

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, table: string, tenant: string): string =>
    `drop policy if exists ${index(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: index(logical, "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(tenant, read) }), { target: table })}`;

  return `
-- A holiday calendar of one country, or of one region of it, which holds the
-- national days and the region's own.
create table if not exists ${calendars} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("country")} char(2) not null check (${c("country")} ~ '^[A-Z]{2}$'),
  ${c("region")} text check (${c("region")} is null or ${c("region")} ~ '^[A-Z0-9]{1,6}$'),
  ${c("name")} text not null check (length(${c("name")}) between 1 and 200),
  ${c("createdAt")} timestamptz not null default now()
);
create unique index if not exists ${index("calendars", "place_key")} on ${calendars} (${c("tenant")}, ${c("country")}, coalesce(${c("region")}, ''));
${lockTable(calendars, { read: true })}
${readPolicy("calendars", calendars, c("tenant"))}

create table if not exists ${holidays} (
  ${h("id")} uuid primary key default gen_random_uuid(),
  ${h("tenant")} ${ctx.idType} not null,
  ${h("calendar")} uuid not null references ${calendars} (${c("id")}) on delete cascade,
  ${h("on")} date not null,
  ${h("name")} text not null check (length(${h("name")}) between 1 and 200),
  unique (${h("calendar")}, ${h("on")})
);
create index if not exists ${index("holidays", "on_idx")} on ${holidays} (${h("tenant")}, ${h("on")});
${lockTable(holidays, { read: true })}
${readPolicy("holidays", holidays, h("tenant"))}
`;
}

function functions(ctx: BlockSqlContext): string {
  const calendars = ctx.table("calendars");
  const holidays = ctx.table("holidays");
  const c = (column: string): string => ctx.col("calendars", column);
  const h = (column: string): string => ctx.col("holidays", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const extras = ctx.extraColumns("calendars", RESERVED);
  const extra = extraFieldsArg(extras);
  const ops = moduleOperations("public-holidays");
  const read = ctx.permission("read", ops.read);
  const manage = ctx.permission("manage", ops.manage);
  const data = sqlString(JSON.stringify(holidayData()));

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const invalid = (message: string): string =>
    fail("PUBLIC_HOLIDAYS_INVALID", message, "22023");

  const forbidden = fail(
    "PUBLIC_HOLIDAYS_FORBIDDEN",
    "not allowed to manage public holidays",
  );

  const missing = fail(
    "PUBLIC_HOLIDAYS_CALENDAR_NOT_FOUND",
    "no such holiday calendar you can read",
    "P0002",
  );

  const calendarJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${c("id")}, 'organizationId', ${row}.${c("tenant")}, 'country', ${row}.${c("country")},
      'region', ${row}.${c("region")}, 'name', ${row}.${c("name")}, 'createdAt', ${row}.${c("createdAt")},
      'holidays', (select count(*) from ${holidays} y where y.${h("calendar")} = ${row}.${c("id")})${extraFieldsJson(row, extras)})`;

  const record = (type: string, row: string, extra = ""): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${c("tenant")}, 'id', ${row}.${c("id")}, 'country', ${row}.${c("country")}, 'region', ${row}.${c("region")}, 'name', ${row}.${c("name")}${extra})`,
      subject: `'holiday-calendars/' || ${row}.${c("id")}::text`,
      tenant: `${row}.${c("tenant")}`,
      audit: {
        category: "configuration",
        targetType: "holiday_calendar",
        recordId: `${row}.${c("id")}::text`,
        targetLabel: `${row}.${c("name")}`,
        summary: type.endsWith("seeded")
          ? "'seeded a holiday calendar'"
          : "'created a holiday calendar'",
      },
    });

  return `
-- The calendar of a country or region, created when it is missing. region is
-- null for the country's national calendar.
${extra.drop(fn("save_holiday_calendar"), `${idType}, text, text, text`)}
create or replace function ${fn("save_holiday_calendar")}(tenant ${idType}, country text, region text default null, name text default null${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${calendars}%rowtype;
  v_country text := upper(trim(save_holiday_calendar.country));
  v_region text := nullif(upper(trim(coalesce(save_holiday_calendar.region, ''))), '');
begin
  if not ${can("save_holiday_calendar.tenant", manage)} then
    ${forbidden}
  end if;
  if v_country !~ '^[A-Z]{2}$' or (v_region is not null and v_region !~ '^[A-Z0-9]{1,6}$') then
    ${invalid("country is a two-letter code and region is up to six letters or digits")}
  end if;
  select * into v_row from ${calendars} x
    where x.${c("tenant")} = save_holiday_calendar.tenant and x.${c("country")} = v_country and x.${c("region")} is not distinct from v_region;
  if found then
    if nullif(trim(save_holiday_calendar.name), '') is not null then
      update ${calendars} x set ${c("name")} = trim(save_holiday_calendar.name) where x.${c("id")} = v_row.${c("id")} returning * into v_row;
    end if;
  else
    insert into ${calendars} (${c("tenant")}, ${c("country")}, ${c("region")}, ${c("name")})
    values (save_holiday_calendar.tenant, v_country, v_region,
      coalesce(nullif(trim(save_holiday_calendar.name), ''), 'Public holidays (' || v_country || coalesce(' ' || v_region, '') || ')'))
    returning * into v_row;
    ${record("holiday_calendar.created", "v_row")}
  end if;${writeExtraColumns(calendars, extras, "save_holiday_calendar.fields", `x.${c("id")} = v_row.${c("id")}`, "v_row")}
  return ${calendarJson("v_row")};
end;
$$;
${userGrant(`${fn("save_holiday_calendar")}(${idType}, text, text, text${extra.type})`)}

-- Fills the calendar of a country, or of one of its regions, with the built-in
-- days of 2026 to 2030: the national days, and for a region its own on top.
-- Days already on the calendar keep their names. Returns the calendar and how
-- many days were added. A country the module has no days for gets an empty
-- calendar to fill by hand.
create or replace function ${fn("seed_public_holidays")}(tenant ${idType}, country text, region text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_data jsonb := ${data}::jsonb;
  v_country text := upper(trim(seed_public_holidays.country));
  v_region text := nullif(upper(trim(coalesce(seed_public_holidays.region, ''))), '');
  v_calendar jsonb;
  v_row ${calendars}%rowtype;
  v_added integer := 0;
begin
  if not ${can("seed_public_holidays.tenant", manage)} then
    ${forbidden}
  end if;
  if v_region is not null and not (v_data -> v_country ? v_region) then
    ${invalid("no built-in days for that region; add them by hand")}
  end if;
  v_calendar := ${fn("save_holiday_calendar")}(seed_public_holidays.tenant, v_country, v_region, null${extra.param === "" ? "" : ", null"});
  select * into v_row from ${calendars} x where x.${c("id")} = (v_calendar ->> 'id')::uuid;
  insert into ${holidays} (${h("tenant")}, ${h("calendar")}, ${h("on")}, ${h("name")})
  select v_row.${c("tenant")}, v_row.${c("id")}, (d ->> 0)::date, d ->> 1
  from jsonb_array_elements(coalesce(v_data -> v_country -> '', '[]'::jsonb) || case when v_region is null then '[]'::jsonb else coalesce(v_data -> v_country -> v_region, '[]'::jsonb) end) d
  on conflict (${h("calendar")}, ${h("on")}) do nothing;
  get diagnostics v_added = row_count;
  ${record("holiday_calendar.seeded", "v_row", ", 'added', v_added")}
  return ${calendarJson("v_row")} || jsonb_build_object('added', v_added);
end;
$$;
${userGrant(`${fn("seed_public_holidays")}(${idType}, text, text)`)}

-- Adds a day to a calendar, or renames the day it already has on that date.
create or replace function ${fn("upsert_public_holiday")}(calendar_id uuid, on_date date, name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${calendars}%rowtype;
begin
  select * into v_row from ${calendars} x where x.${c("id")} = upsert_public_holiday.calendar_id;
  if not found or not ${can(`v_row.${c("tenant")}`, manage)} then
    ${missing}
  end if;
  if upsert_public_holiday.on_date is null or nullif(trim(upsert_public_holiday.name), '') is null then
    ${invalid("a holiday has a date and a name")}
  end if;
  insert into ${holidays} (${h("tenant")}, ${h("calendar")}, ${h("on")}, ${h("name")})
  values (v_row.${c("tenant")}, v_row.${c("id")}, upsert_public_holiday.on_date, trim(upsert_public_holiday.name))
  on conflict (${h("calendar")}, ${h("on")}) do update set ${h("name")} = excluded.${h("name")};
  return jsonb_build_object('calendarId', v_row.${c("id")}, 'on', upsert_public_holiday.on_date, 'name', trim(upsert_public_holiday.name));
end;
$$;
${userGrant(`${fn("upsert_public_holiday")}(uuid, date, text)`)}

-- Removes the day a calendar has on a date. Returns whether it had one.
create or replace function ${fn("delete_public_holiday")}(calendar_id uuid, on_date date)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${calendars}%rowtype;
  v_count integer;
begin
  select * into v_row from ${calendars} x where x.${c("id")} = delete_public_holiday.calendar_id;
  if not found or not ${can(`v_row.${c("tenant")}`, manage)} then
    ${missing}
  end if;
  delete from ${holidays} x where x.${h("calendar")} = v_row.${c("id")} and x.${h("on")} = delete_public_holiday.on_date;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
${userGrant(`${fn("delete_public_holiday")}(uuid, date)`)}

-- The organization's holiday calendars with how many days each holds.
create or replace function ${fn("list_holiday_calendars")}(tenant ${idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not ${can("list_holiday_calendars.tenant", read)} then
    ${fail("PUBLIC_HOLIDAYS_FORBIDDEN", "not allowed to read public holidays")}
  end if;
  return (
    select coalesce(jsonb_agg(${calendarJson("x")} order by x.${c("country")}, x.${c("region")} nulls first), '[]'::jsonb)
    from ${calendars} x where x.${c("tenant")} = list_holiday_calendars.tenant
  );
end;
$$;
${userGrant(`${fn("list_holiday_calendars")}(${idType})`)}

-- The calendar a place uses: its region's when it has one, else the country's.
create or replace function ${fn("holiday_calendar_for")}(tenant ${idType}, country text, region text default null)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x.${c("id")} from ${calendars} x
  where x.${c("tenant")} = holiday_calendar_for.tenant and x.${c("country")} = upper(holiday_calendar_for.country)
    and (x.${c("region")} is null or x.${c("region")} = upper(holiday_calendar_for.region))
  order by (x.${c("region")} is not null) desc
  limit 1
$$;
revoke execute on function ${fn("holiday_calendar_for")}(${idType}, text, text) from public, anon, authenticated;

-- The name of the public holiday on a date at a place, or null. The other
-- blocks that skip holidays call this; it checks no permission.
create or replace function ${fn("public_holiday_name")}(tenant ${idType}, on_date date, country text, region text default null)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select x.${h("name")} from ${holidays} x
  where x.${h("calendar")} = ${fn("holiday_calendar_for")}(public_holiday_name.tenant, public_holiday_name.country, public_holiday_name.region)
    and x.${h("on")} = public_holiday_name.on_date
$$;
revoke execute on function ${fn("public_holiday_name")}(${idType}, date, text, text) from public, anon, authenticated;

-- Whether a date is a public holiday at a place: { isHoliday, name }.
create or replace function ${fn("public_holiday_on")}(tenant ${idType}, on_date date, country text, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_name text;
begin
  if not ${can("public_holiday_on.tenant", read)} then
    ${fail("PUBLIC_HOLIDAYS_FORBIDDEN", "not allowed to read public holidays")}
  end if;
  v_name := ${fn("public_holiday_name")}(public_holiday_on.tenant, public_holiday_on.on_date, public_holiday_on.country, public_holiday_on.region);
  return jsonb_build_object('on', public_holiday_on.on_date, 'isHoliday', v_name is not null, 'name', v_name);
end;
$$;
${userGrant(`${fn("public_holiday_on")}(${idType}, date, text, text)`)}

-- The holidays of a place between two dates, oldest first.
create or replace function ${fn("list_public_holidays")}(tenant ${idType}, from_date date, to_date date, country text, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not ${can("list_public_holidays.tenant", read)} then
    ${fail("PUBLIC_HOLIDAYS_FORBIDDEN", "not allowed to read public holidays")}
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('on', x.${h("on")}, 'name', x.${h("name")}) order by x.${h("on")}), '[]'::jsonb)
    from ${holidays} x
    where x.${h("calendar")} = ${fn("holiday_calendar_for")}(list_public_holidays.tenant, list_public_holidays.country, list_public_holidays.region)
      and x.${h("on")} between list_public_holidays.from_date and list_public_holidays.to_date
  );
end;
$$;
${userGrant(`${fn("list_public_holidays")}(${idType}, date, date, text, text)`)}
`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  return `${schemaPreamble(ctx)}
-- Public holidays: a calendar per country or region, seeded from built-in
-- days for 2026 to 2030 and edited by hand. Attendance, sick leave and time
-- rules read it; nothing here posts or blocks anything.
${tables(ctx)}${functions(ctx)}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(
    ctx.extraColumns("calendars", RESERVED),
  ).contract;

  return [
    {
      name: "save_holiday_calendar",
      args: ["{id}", "text", "text", "text", ...extra],
      returns: "jsonb",
    },
    {
      name: "seed_public_holidays",
      args: ["{id}", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "upsert_public_holiday",
      args: ["uuid", "date", "text"],
      returns: "jsonb",
    },
    {
      name: "delete_public_holiday",
      args: ["uuid", "date"],
      returns: "boolean",
    },
    { name: "list_holiday_calendars", args: ["{id}"], returns: "jsonb" },
    {
      name: "public_holiday_on",
      args: ["{id}", "date", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "list_public_holidays",
      args: ["{id}", "date", "date", "text", "text"],
      returns: "jsonb",
    },
  ];
}

export const PUBLIC_HOLIDAYS: BlockSqlDefinition = {
  name: "public-holidays",
  scopes: ["tenant"],
  title: "Public holidays",
  description:
    "Public holiday calendars per country and region, seeded from built-in days for 2026 to 2030 and edited by hand, with a lookup that attendance, sick leave and time rules use to tell a holiday from a working day.",
  requires: ["memberships", "permissions"],
  integrates: ["outbox", "audit"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  build,
  internal: ["holiday_calendar_for", "public_holiday_name"],
};
