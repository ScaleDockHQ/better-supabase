import type { SickLeaveEvents } from "../../blocks/sick-leave/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import { percentToBpsStep } from "../codes.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  conflict,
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

/** The keys the case reads return next to the extra columns. */
const RESERVED = ["fields", "updates"] as const;

const CASE_PAYLOAD = [
  "organizationId",
  "id",
  "userId",
  "startedOn",
  "expectedReturnOn",
  "returnedOn",
  "absenceBps",
  "status",
] as const;

const EVENTS: BlockSqlEvents<SickLeaveEvents> = {
  "sick_leave.reported": { subject: "sick-leave-cases", payload: CASE_PAYLOAD },
  "sick_leave.updated": { subject: "sick-leave-cases", payload: CASE_PAYLOAD },
  "sick_leave.recovered": {
    subject: "sick-leave-cases",
    payload: CASE_PAYLOAD,
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    sick_leave_case: { table: "cases", singular: "sick_leave_case" },
  },
  events: EVENTS,
  tables: {
    cases: {
      name: "sick_leave_cases",
      app: {},
      lifecycle: { tenant: "tenant", user: "reportedBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        userId: "user_id",
        startedOn: "started_on",
        expectedReturnOn: "expected_return_on",
        returnedOn: "returned_on",
        status: "status",
        absenceBps: "absence_bps",
        note: "note",
        reportedBy: "reported_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    updates: {
      name: "sick_leave_updates",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        case: "case_id",
        on: "on_date",
        absenceBps: "absence_bps",
        expectedReturnOn: "expected_return_on",
        note: "note",
        createdBy: "created_by",
        createdAt: "created_at",
      },
    },
  },
};

function tables(ctx: BlockSqlContext): string {
  const cases = ctx.table("cases");
  const updates = ctx.table("updates");
  const k = (column: string): string => ctx.col("cases", column);
  const u = (column: string): string => ctx.col("updates", column);
  const read = ctx.permission("read", moduleOperations("sick-leave").read);

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  return `
-- A person's absence through illness, from the first sick day to recovery.
-- It records dates and how much of the work the person can do, never the
-- illness: the note is for logistics, such as how to reach the person.
create table if not exists ${cases} (
  ${k("id")} uuid primary key default gen_random_uuid(),
  ${k("tenant")} ${ctx.idType} not null,
  ${k("userId")} uuid not null,
  ${k("startedOn")} date not null,
  ${k("expectedReturnOn")} date,
  ${k("returnedOn")} date,
  ${k("status")} text not null default 'open' check (${k("status")} in ('open', 'recovered')),
  -- How much of the person's work is out, in basis points: 10000 is fully
  -- sick, 5000 half.
  ${k("absenceBps")} integer not null default 10000 check (${k("absenceBps")} between 1 and 10000),
  ${k("note")} text check (${k("note")} is null or length(${k("note")}) <= 500),
  ${k("reportedBy")} uuid,
  ${k("createdAt")} timestamptz not null default now(),
  ${k("updatedAt")} timestamptz not null default now(),
  check (${k("expectedReturnOn")} is null or ${k("expectedReturnOn")} >= ${k("startedOn")}),
  check (${k("returnedOn")} is null or ${k("returnedOn")} >= ${k("startedOn")}),
  check ((${k("status")} = 'recovered') = (${k("returnedOn")} is not null))
);
create unique index if not exists ${index("cases", "open_key")} on ${cases} (${k("tenant")}, ${k("userId")}) where ${k("status")} = 'open';
create index if not exists ${index("cases", "user_idx")} on ${cases} (${k("tenant")}, ${k("userId")}, ${k("startedOn")} desc);
${lockTable(cases, { read: true })}
drop policy if exists ${index("cases", "read")} on ${cases};
${renderPolicy(makePolicy({ table: cases, name: index("cases", "read"), command: "select", roles: ["authenticated"], using: `${ctx.scope.check(k("tenant"), read)} or ${k("userId")} = (select auth.uid())` }), { target: cases })}

-- The changes to a case: the share of work out and the expected return as they were
-- set on a day, kept so the history of the absence can be read back.
create table if not exists ${updates} (
  ${u("id")} uuid primary key default gen_random_uuid(),
  ${u("tenant")} ${ctx.idType} not null,
  ${u("case")} uuid not null references ${cases} (${k("id")}) on delete cascade,
  ${u("on")} date not null,
  ${u("absenceBps")} integer not null check (${u("absenceBps")} between 1 and 10000),
  ${u("expectedReturnOn")} date,
  ${u("note")} text check (${u("note")} is null or length(${u("note")}) <= 500),
  ${u("createdBy")} uuid,
  ${u("createdAt")} timestamptz not null default now()
);
create index if not exists ${index("updates", "case_idx")} on ${updates} (${u("case")}, ${u("on")}, ${u("createdAt")});
${lockTable(updates, { read: true })}
drop policy if exists ${index("updates", "read")} on ${updates};
${renderPolicy(makePolicy({ table: updates, name: index("updates", "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(u("tenant"), read) }), { target: updates })}
`;
}

function functions(ctx: BlockSqlContext): string {
  const cases = ctx.table("cases");
  const updates = ctx.table("updates");
  const k = (column: string): string => ctx.col("cases", column);
  const u = (column: string): string => ctx.col("updates", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const extras = ctx.extraColumns("cases", RESERVED);
  const extra = extraFieldsArg(extras);
  const ops = moduleOperations("sick-leave");
  const read = ctx.permission("read", ops.read);
  const report = ctx.permission("report", ops.report);
  const manage = ctx.permission("manage", ops.manage);

  const holidays = ctx.installed("public-holidays")
    ? ctx.of("public-holidays")
    : undefined;

  const invalid = (message: string): string =>
    fail("SICK_LEAVE_INVALID", message, "22023");

  const forbidden = fail(
    "SICK_LEAVE_FORBIDDEN",
    "not allowed to manage this sick leave",
  );

  const missing = fail(
    "SICK_LEAVE_CASE_NOT_FOUND",
    "no such sick leave case you can read",
    "P0002",
  );

  const caseJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${k("id")}, 'organizationId', ${row}.${k("tenant")}, 'userId', ${row}.${k("userId")},
      'startedOn', ${row}.${k("startedOn")}, 'expectedReturnOn', ${row}.${k("expectedReturnOn")}, 'returnedOn', ${row}.${k("returnedOn")},
      'status', ${row}.${k("status")}, 'absenceBps', ${row}.${k("absenceBps")}, 'note', ${row}.${k("note")},
      'reportedBy', ${row}.${k("reportedBy")}, 'createdAt', ${row}.${k("createdAt")}, 'updatedAt', ${row}.${k("updatedAt")},
      'updates', (select coalesce(jsonb_agg(jsonb_build_object('on', y.${u("on")}, 'absenceBps', y.${u("absenceBps")},
        'expectedReturnOn', y.${u("expectedReturnOn")}, 'note', y.${u("note")}) order by y.${u("on")}, y.${u("createdAt")}), '[]'::jsonb)
        from ${updates} y where y.${u("case")} = ${row}.${k("id")})${extraFieldsJson(row, extras)})`;

  const event = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${k("tenant")}, 'id', ${row}.${k("id")}, 'userId', ${row}.${k("userId")}, 'startedOn', ${row}.${k("startedOn")}, 'expectedReturnOn', ${row}.${k("expectedReturnOn")}, 'returnedOn', ${row}.${k("returnedOn")}, 'absenceBps', ${row}.${k("absenceBps")}, 'status', ${row}.${k("status")})`,
      subject: `'sick-leave-cases/' || ${row}.${k("id")}::text`,
      tenant: `${row}.${k("tenant")}`,
      audit: {
        category: "data",
        targetType: "sick_leave_case",
        recordId: `${row}.${k("id")}::text`,
        targetLabel: `${row}.${k("userId")}::text`,
        summary: `'${summary}'`,
      },
    });

  // The caller may act on a case when it is their own and they may report, or
  // they manage sick leave.
  const mayAct = (row: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", `${row}.${k("tenant")}`, manage)}
      or (${row}.${k("userId")} = (select auth.uid()) and ${ctx.can("tenant", `${row}.${k("tenant")}`, report)}))`;

  const history = (row: string, on: string, note: string): string =>
    `insert into ${updates} (${u("tenant")}, ${u("case")}, ${u("on")}, ${u("absenceBps")}, ${u("expectedReturnOn")}, ${u("note")}, ${u("createdBy")})
  values (${row}.${k("tenant")}, ${row}.${k("id")}, ${on}, ${row}.${k("absenceBps")}, ${row}.${k("expectedReturnOn")}, ${note}, (select auth.uid()));`;

  return `
-- Reports a person sick from started_on (today by default): fully, or for a
-- share of their work (absence_bps). The person is the caller by default; reporting
-- for someone else needs sick_leave.manage. A person has one open case.
${extra.drop(fn("report_sick"), `${idType}, uuid, date, date, integer, text`)}
create or replace function ${fn("report_sick")}(tenant ${idType}, user_id uuid default null, started_on date default null, expected_return_on date default null, absence_bps integer default 10000, note text default null${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := coalesce(report_sick.user_id, (select auth.uid()));
  v_row ${cases}%rowtype;
begin
  if v_user is null then
    ${invalid("name the person who is sick")}
  end if;
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "report_sick.tenant", manage)}
    or (v_user = (select auth.uid()) and ${ctx.can("tenant", "report_sick.tenant", report)})) then
    ${forbidden}
  end if;
  begin
    insert into ${cases} (${k("tenant")}, ${k("userId")}, ${k("startedOn")}, ${k("expectedReturnOn")}, ${k("absenceBps")}, ${k("note")}, ${k("reportedBy")})
    values (report_sick.tenant, v_user, coalesce(report_sick.started_on, current_date), report_sick.expected_return_on,
      coalesce(report_sick.absence_bps, 10000), nullif(trim(report_sick.note), ''), (select auth.uid()))
    returning * into v_row;
  exception
    when unique_violation then
      ${conflict("SICK_LEAVE_CASE_OPEN", "the person already has an open sick leave case")}
    when check_violation then
      ${invalid("the expected return is not before the start, the share is 1 to 10000 basis points and the note is up to 500 characters")}
  end;${writeExtraColumns(cases, extras, "report_sick.fields", `x.${k("id")} = v_row.${k("id")}`, "v_row")}
  ${history("v_row", `v_row.${k("startedOn")}`, "null")}
  ${event("sick_leave.reported", "v_row", "reported sick leave")}
  return ${caseJson("v_row")};
end;
$$;
${userGrant(`${fn("report_sick")}(${idType}, uuid, date, date, integer, text${extra.type})`)}

-- Changes an open case: the share of work out and the expected return, as of a
-- day (today by default). What it leaves out stays as it was.
create or replace function ${fn("update_sick_leave")}(case_id uuid, absence_bps integer default null, expected_return_on date default null, note text default null, on_date date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${cases}%rowtype;
begin
  select * into v_row from ${cases} x where x.${k("id")} = update_sick_leave.case_id for update;
  if not found or not ${mayAct("v_row")} then
    ${missing}
  end if;
  if v_row.${k("status")} <> 'open' then
    ${conflict("SICK_LEAVE_CASE_CLOSED", "the person has recovered; report a new case")}
  end if;
  begin
    update ${cases} x set ${k("absenceBps")} = coalesce(update_sick_leave.absence_bps, x.${k("absenceBps")}),
      ${k("expectedReturnOn")} = coalesce(update_sick_leave.expected_return_on, x.${k("expectedReturnOn")}),
      ${k("note")} = coalesce(nullif(trim(update_sick_leave.note), ''), x.${k("note")}), ${k("updatedAt")} = now()
    where x.${k("id")} = v_row.${k("id")} returning * into v_row;
  exception
    when check_violation then
      ${invalid("the expected return is not before the start, the share is 1 to 10000 basis points and the note is up to 500 characters")}
  end;
  ${history("v_row", "coalesce(update_sick_leave.on_date, current_date)", "nullif(trim(update_sick_leave.note), '')")}
  ${event("sick_leave.updated", "v_row", "updated sick leave")}
  return ${caseJson("v_row")};
end;
$$;
${userGrant(`${fn("update_sick_leave")}(uuid, integer, date, text, date)`)}

-- Closes an open case: the person is back on returned_on (today by default).
create or replace function ${fn("recover_sick_leave")}(case_id uuid, returned_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${cases}%rowtype;
begin
  select * into v_row from ${cases} x where x.${k("id")} = recover_sick_leave.case_id for update;
  if not found or not ${mayAct("v_row")} then
    ${missing}
  end if;
  if v_row.${k("status")} <> 'open' then
    ${conflict("SICK_LEAVE_CASE_CLOSED", "the person has already recovered")}
  end if;
  begin
    update ${cases} x set ${k("status")} = 'recovered', ${k("returnedOn")} = coalesce(recover_sick_leave.returned_on, current_date), ${k("updatedAt")} = now()
    where x.${k("id")} = v_row.${k("id")} returning * into v_row;
  exception
    when check_violation then
      ${invalid("the person cannot be back before the first sick day")}
  end;
  ${event("sick_leave.recovered", "v_row", "recorded a recovery")}
  return ${caseJson("v_row")};
end;
$$;
${userGrant(`${fn("recover_sick_leave")}(uuid, date)`)}

-- A case with its history.
create or replace function ${fn("get_sick_leave_case")}(case_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${cases}%rowtype;
begin
  select * into v_row from ${cases} x where x.${k("id")} = get_sick_leave_case.case_id;
  if not found or not (${SERVICE_CALLER} or ${ctx.can("tenant", `v_row.${k("tenant")}`, read)} or v_row.${k("userId")} = (select auth.uid())) then
    ${missing}
  end if;
  return ${caseJson("v_row")};
end;
$$;
${userGrant(`${fn("get_sick_leave_case")}(uuid)`)}

-- The organization's cases, newest first, by status and person. Needs
-- sick_leave.read; a person lists their own without it.
create or replace function ${fn("list_sick_leave")}(tenant ${idType}, status text default null, user_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "list_sick_leave.tenant", read)}
    or (list_sick_leave.user_id is not null and list_sick_leave.user_id = (select auth.uid()))) then
    ${fail("SICK_LEAVE_FORBIDDEN", "not allowed to read sick leave")}
  end if;
  return (
    select coalesce(jsonb_agg(${caseJson("x")} order by x.${k("startedOn")} desc, x.${k("createdAt")} desc), '[]'::jsonb)
    from ${cases} x
    where x.${k("tenant")} = list_sick_leave.tenant
      and (list_sick_leave.status is null or x.${k("status")} = list_sick_leave.status)
      and (list_sick_leave.user_id is null or x.${k("userId")} = list_sick_leave.user_id)
  );
end;
$$;
${userGrant(`${fn("list_sick_leave")}(${idType}, text, uuid)`)}

-- How long a case lasts: calendar days, and working days (Monday to Friday)
-- less the public holidays of a country and region when public holidays are
-- installed. An open case counts to today.
create or replace function ${fn("sick_leave_days")}(case_id uuid, country text default null, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${cases}%rowtype;
  v_until date;
  v_working integer;
  v_holidays integer;
begin
  select * into v_row from ${cases} x where x.${k("id")} = sick_leave_days.case_id;
  if not found or not (${SERVICE_CALLER} or ${ctx.can("tenant", `v_row.${k("tenant")}`, read)} or v_row.${k("userId")} = (select auth.uid())) then
    ${missing}
  end if;
  v_until := coalesce(v_row.${k("returnedOn")} - 1, current_date);
  if v_until < v_row.${k("startedOn")} then
    v_until := v_row.${k("startedOn")} - 1;
  end if;
  select count(*) filter (where extract(isodow from d) < 6),
    ${
      holidays === undefined
        ? "0"
        : `count(*) filter (where extract(isodow from d) < 6 and sick_leave_days.country is not null
      and ${holidays.fn("public_holiday_name")}(v_row.${k("tenant")}, d::date, sick_leave_days.country, sick_leave_days.region) is not null)`
    }
  into v_working, v_holidays
  from generate_series(v_row.${k("startedOn")}, v_until, interval '1 day') d;
  return jsonb_build_object('caseId', v_row.${k("id")}, 'calendarDays', greatest(v_until - v_row.${k("startedOn")} + 1, 0),
    'workingDays', v_working - v_holidays, 'publicHolidays', v_holidays);
end;
$$;
${userGrant(`${fn("sick_leave_days")}(uuid, text, text)`)}
`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  return `${schemaPreamble(ctx)}
-- Sick leave: a case per absence with a partial-sickness share, an expected
-- return and a history, and the working days it covers net of public
-- holidays. No diagnosis is stored.
${tables(ctx)}${functions(ctx)}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(ctx.extraColumns("cases", RESERVED)).contract;

  return [
    {
      name: "report_sick",
      args: ["{id}", "uuid", "date", "date", "integer", "text", ...extra],
      returns: "jsonb",
    },
    {
      name: "update_sick_leave",
      args: ["uuid", "integer", "date", "text", "date"],
      returns: "jsonb",
    },
    { name: "recover_sick_leave", args: ["uuid", "date"], returns: "jsonb" },
    { name: "get_sick_leave_case", args: ["uuid"], returns: "jsonb" },
    {
      name: "list_sick_leave",
      args: ["{id}", "text", "uuid"],
      returns: "jsonb",
    },
    {
      name: "sick_leave_days",
      args: ["uuid", "text", "text"],
      returns: "jsonb",
    },
  ];
}

/** Version 1 to 2: `percent` becomes `absence_bps` on cases and updates. */
function absenceBpsUpgrade(ctx: BlockSqlContext): string {
  const report = `${ctx.fn("report_sick")}(${ctx.idType}, uuid, date, date, integer, text`;

  return [
    percentToBpsStep(ctx, {
      table: "cases",
      was: "percent",
      column: "absenceBps",
      defaultBps: 10_000,
      checks: (column) => [`${column} between 1 and 10000`],
    }),
    percentToBpsStep(ctx, {
      table: "updates",
      was: "percent",
      column: "absenceBps",
      checks: (column) => [`${column} between 1 and 10000`],
    }),
    // Postgres keeps the argument names of a function it replaces.
    `drop function if exists ${report});
drop function if exists ${report}, jsonb);
drop function if exists ${ctx.fn("update_sick_leave")}(uuid, integer, date, text, date);`,
  ]
    .filter((statement) => statement !== "")
    .join("\n");
}

export const SICK_LEAVE: BlockSqlDefinition = {
  name: "sick-leave",
  scopes: ["tenant"],
  title: "Sick leave",
  description:
    "Sick leave cases per person with a partial-sickness share, an expected return, a history of changes and the working days a case covers net of public holidays. No diagnosis is stored.",
  requires: ["memberships", "permissions"],
  integrates: ["outbox", "audit", "public-holidays"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 2,
  upgrades: [
    {
      from: 1,
      description:
        "sick_leave_cases.percent and sick_leave_updates.percent become absence_bps in basis points (10000 is fully sick); the step multiplies each stored percentage by 100. report_sick and update_sick_leave take absence_bps instead of percent.",
      sql: absenceBpsUpgrade,
    },
  ],
  names: NAMES,
  contract,
  build,
};
