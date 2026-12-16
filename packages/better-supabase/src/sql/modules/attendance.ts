import type { AttendanceEvents } from "../../blocks/attendance/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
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

/** The keys the record reads return next to the extra columns. */
const RESERVED = ["fields"] as const;

const RECORD_PAYLOAD = [
  "organizationId",
  "id",
  "userId",
  "clockIn",
  "clockOut",
  "source",
] as const;

const EVENTS: BlockSqlEvents<AttendanceEvents> = {
  "attendance.started": {
    subject: "attendance-records",
    payload: RECORD_PAYLOAD,
  },
  "attendance.ended": {
    subject: "attendance-records",
    payload: RECORD_PAYLOAD,
  },
  "attendance.corrected": {
    subject: "attendance-records",
    payload: RECORD_PAYLOAD,
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    attendance_record: { table: "records", singular: "attendance_record" },
  },
  events: EVENTS,
  tables: {
    records: {
      name: "attendance_records",
      app: {},
      lifecycle: { tenant: "tenant", user: "userId", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        userId: "user_id",
        clockIn: "clock_in_at",
        clockOut: "clock_out_at",
        breakSeconds: "break_seconds",
        source: "source",
        location: "location",
        note: "note",
        correctedAt: "corrected_at",
        correctedBy: "corrected_by",
        correctionReason: "correction_reason",
        createdBy: "created_by",
        createdAt: "created_at",
      },
    },
  },
};

function tables(ctx: BlockSqlContext): string {
  const records = ctx.table("records");
  const a = (column: string): string => ctx.col("records", column);
  const read = ctx.permission("read", moduleOperations("attendance").read);

  const index = (suffix: string): string =>
    sqlIdent(`${ctx.tableName("records").name}_${suffix}`);

  return `
-- One stretch of presence of a person: clocked in, and clocked out when it
-- ends. A person has at most one open record. Breaks are seconds taken off.
create table if not exists ${records} (
  ${a("id")} uuid primary key default gen_random_uuid(),
  ${a("tenant")} ${ctx.idType} not null,
  ${a("userId")} uuid not null,
  ${a("clockIn")} timestamptz not null,
  ${a("clockOut")} timestamptz,
  ${a("breakSeconds")} integer not null default 0 check (${a("breakSeconds")} >= 0),
  ${a("source")} text not null default 'web' check (${a("source")} in ('web', 'mobile', 'kiosk', 'manual')),
  ${a("location")} text check (${a("location")} is null or length(${a("location")}) <= 200),
  ${a("note")} text check (${a("note")} is null or length(${a("note")}) <= 2000),
  ${a("correctedAt")} timestamptz,
  ${a("correctedBy")} uuid,
  ${a("correctionReason")} text check (${a("correctionReason")} is null or length(${a("correctionReason")}) <= 2000),
  ${a("createdBy")} uuid,
  ${a("createdAt")} timestamptz not null default now(),
  check (${a("clockOut")} is null or ${a("clockOut")} > ${a("clockIn")}),
  check (${a("clockOut")} is null or ${a("breakSeconds")} <= extract(epoch from ${a("clockOut")} - ${a("clockIn")}))
);
create unique index if not exists ${index("open_key")} on ${records} (${a("tenant")}, ${a("userId")}) where ${a("clockOut")} is null;
create index if not exists ${index("user_idx")} on ${records} (${a("tenant")}, ${a("userId")}, ${a("clockIn")} desc);
${lockTable(records, { read: true })}
drop policy if exists ${index("read")} on ${records};
${renderPolicy(makePolicy({ table: records, name: index("read"), command: "select", roles: ["authenticated"], using: `${ctx.scope.check(a("tenant"), read)} or ${a("userId")} = (select auth.uid())` }), { target: records })}
`;
}

function functions(ctx: BlockSqlContext): string {
  const records = ctx.table("records");
  const a = (column: string): string => ctx.col("records", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const extras = ctx.extraColumns("records", RESERVED);
  const extra = extraFieldsArg(extras);
  const ops = moduleOperations("attendance");
  const read = ctx.permission("read", ops.read);
  const record = ctx.permission("record", ops.record);
  const manage = ctx.permission("manage", ops.manage);

  const holidays = ctx.installed("public-holidays")
    ? ctx.of("public-holidays")
    : undefined;

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const invalid = (code: string, message: string): string =>
    fail(code, message, "22023");

  const forbidden = fail(
    "ATTENDANCE_FORBIDDEN",
    "not allowed to record attendance",
  );

  const missing = fail(
    "ATTENDANCE_RECORD_NOT_FOUND",
    "no such attendance record you can read",
    "P0002",
  );

  const recordJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${a("id")}, 'organizationId', ${row}.${a("tenant")}, 'userId', ${row}.${a("userId")},
      'clockIn', ${row}.${a("clockIn")}, 'clockOut', ${row}.${a("clockOut")}, 'breakSeconds', ${row}.${a("breakSeconds")},
      'workedSeconds', case when ${row}.${a("clockOut")} is null then null
        else (extract(epoch from ${row}.${a("clockOut")} - ${row}.${a("clockIn")}) - ${row}.${a("breakSeconds")})::integer end,
      'source', ${row}.${a("source")}, 'location', ${row}.${a("location")}, 'note', ${row}.${a("note")},
      'correctedAt', ${row}.${a("correctedAt")}, 'correctionReason', ${row}.${a("correctionReason")}, 'createdAt', ${row}.${a("createdAt")}${extraFieldsJson(row, extras)})`;

  const event = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${a("tenant")}, 'id', ${row}.${a("id")}, 'userId', ${row}.${a("userId")}, 'clockIn', ${row}.${a("clockIn")}, 'clockOut', ${row}.${a("clockOut")}, 'source', ${row}.${a("source")})`,
      subject: `'attendance-records/' || ${row}.${a("id")}::text`,
      tenant: `${row}.${a("tenant")}`,
      audit: {
        category: "data",
        targetType: "attendance_record",
        recordId: `${row}.${a("id")}::text`,
        targetLabel: `${row}.${a("userId")}::text`,
        summary: `'${summary}'`,
      },
    });

  // A person records their own time with attendance.record; recording for
  // someone else, or in the past or future, takes attendance.manage.
  const actor = (name: string, tenant: string): string => `
  v_user := coalesce(${name}.user_id, (select auth.uid()));
  if v_user is null then
    ${invalid("ATTENDANCE_USER_REQUIRED", "name the person to record")}
  end if;
  if not (${SERVICE_CALLER} or (v_user = (select auth.uid()) and ${ctx.can("tenant", tenant, record)}) or ${ctx.can("tenant", tenant, manage)}) then
    ${forbidden}
  end if;`;

  return `
-- Clocks a person in now, or at \`at\` (manage only, and never in the future by
-- more than a minute for a person recording their own time). The person is the
-- caller by default.
${extra.drop(fn("clock_in"), `${idType}, uuid, timestamptz, text, text, text`)}
create or replace function ${fn("clock_in")}(tenant ${idType}, user_id uuid default null, at timestamptz default null, source text default 'web', location text default null, note text default null${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid;
  v_at timestamptz := coalesce(clock_in.at, now());
  v_row ${records}%rowtype;
begin${actor("clock_in", "clock_in.tenant")}
  if clock_in.at is not null and not (${SERVICE_CALLER} or ${ctx.can("tenant", "clock_in.tenant", manage)}) then
    ${forbidden}
  end if;
  begin
    insert into ${records} (${a("tenant")}, ${a("userId")}, ${a("clockIn")}, ${a("source")}, ${a("location")}, ${a("note")}, ${a("createdBy")})
    values (clock_in.tenant, v_user, v_at, coalesce(nullif(clock_in.source, ''), 'web'), nullif(trim(clock_in.location), ''), nullif(trim(clock_in.note), ''), (select auth.uid()))
    returning * into v_row;
  exception
    when unique_violation then
      ${conflict("ATTENDANCE_ALREADY_CLOCKED_IN", "the person is already clocked in")}
    when check_violation then
      ${invalid("ATTENDANCE_INVALID", "source is web, mobile, kiosk or manual, and the note is up to 2000 characters")}
  end;${writeExtraColumns(records, extras, "clock_in.fields", `x.${a("id")} = v_row.${a("id")}`, "v_row")}
  ${event("attendance.started", "v_row", "clocked in")}
  return ${recordJson("v_row")};
end;
$$;
${userGrant(`${fn("clock_in")}(${idType}, uuid, timestamptz, text, text, text${extra.type})`)}

-- Clocks a person out, closing the open record, with the seconds of break to
-- take off. The person is the caller by default.
create or replace function ${fn("clock_out")}(tenant ${idType}, user_id uuid default null, at timestamptz default null, break_seconds integer default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid;
  v_at timestamptz := coalesce(clock_out.at, now());
  v_row ${records}%rowtype;
begin${actor("clock_out", "clock_out.tenant")}
  if clock_out.at is not null and not (${SERVICE_CALLER} or ${ctx.can("tenant", "clock_out.tenant", manage)}) then
    ${forbidden}
  end if;
  ${loadRecordUnguarded(
    `select * into v_row from ${records} x
    where x.${a("tenant")} = clock_out.tenant and x.${a("userId")} = v_user and x.${a("clockOut")} is null for update;`,
    fail("ATTENDANCE_NOT_CLOCKED_IN", "the person is not clocked in", "P0002"),
    "organization argument",
  )}
  begin
    update ${records} x set ${a("clockOut")} = v_at, ${a("breakSeconds")} = coalesce(clock_out.break_seconds, 0)
    where x.${a("id")} = v_row.${a("id")} returning * into v_row;
  exception
    when check_violation then
      ${invalid("ATTENDANCE_INVALID", "clock out after clocking in, and take off no more break than the time worked")}
  end;
  ${event("attendance.ended", "v_row", "clocked out")}
  return ${recordJson("v_row")};
end;
$$;
${userGrant(`${fn("clock_out")}(${idType}, uuid, timestamptz, integer)`)}

-- Corrects a record's times and break. A reason is required and stays on the
-- record. Needs attendance.manage.
create or replace function ${fn("correct_attendance")}(record_id uuid, clock_in timestamptz, clock_out timestamptz, break_seconds integer, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${records}%rowtype;
begin
  select * into v_row from ${records} x where x.${a("id")} = correct_attendance.record_id for update;
  if not found or not (${can(`v_row.${a("tenant")}`, read)} or ${can(`v_row.${a("tenant")}`, manage)}
      or (v_row.${a("userId")} = (select auth.uid()) and ${can(`v_row.${a("tenant")}`, record)})) then
    ${missing}
  end if;
  if not ${can(`v_row.${a("tenant")}`, manage)} then
    ${forbidden}
  end if;
  if nullif(trim(correct_attendance.reason), '') is null or correct_attendance.clock_in is null then
    ${invalid("ATTENDANCE_INVALID", "a correction has a clock-in time and a reason")}
  end if;
  begin
    update ${records} x set ${a("clockIn")} = correct_attendance.clock_in, ${a("clockOut")} = correct_attendance.clock_out,
      ${a("breakSeconds")} = coalesce(correct_attendance.break_seconds, 0), ${a("correctedAt")} = now(),
      ${a("correctedBy")} = (select auth.uid()), ${a("correctionReason")} = trim(correct_attendance.reason)
    where x.${a("id")} = v_row.${a("id")} returning * into v_row;
  exception
    when unique_violation then
      ${conflict("ATTENDANCE_ALREADY_CLOCKED_IN", "the person has another open record")}
    when check_violation then
      ${invalid("ATTENDANCE_INVALID", "clock out after clocking in, and take off no more break than the time worked")}
  end;
  ${event("attendance.corrected", "v_row", "corrected an attendance record")}
  return ${recordJson("v_row")};
end;
$$;
${userGrant(`${fn("correct_attendance")}(uuid, timestamptz, timestamptz, integer, text)`)}

-- Records that start between two dates (inclusive, in time_zone), newest
-- first. Without user_id: everyone's, which needs attendance.read; a person
-- lists their own with attendance.record.
create or replace function ${fn("list_attendance")}(tenant ${idType}, from_date date, to_date date, user_id uuid default null, time_zone text default 'UTC')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "list_attendance.tenant", read)}
    or (list_attendance.user_id is not null and list_attendance.user_id = (select auth.uid()) and ${ctx.can("tenant", "list_attendance.tenant", record)})) then
    ${fail("ATTENDANCE_FORBIDDEN", "not allowed to read attendance")}
  end if;
  return (
    select coalesce(jsonb_agg(${recordJson("x")} order by x.${a("clockIn")} desc), '[]'::jsonb)
    from ${records} x
    where x.${a("tenant")} = list_attendance.tenant
      and (list_attendance.user_id is null or x.${a("userId")} = list_attendance.user_id)
      and (x.${a("clockIn")} at time zone list_attendance.time_zone)::date between list_attendance.from_date and list_attendance.to_date
  );
end;
$$;
${userGrant(`${fn("list_attendance")}(${idType}, date, date, uuid, text)`)}

-- Hours per person and day in time_zone: the seconds worked, how many records
-- and, when a country is given and public holidays are installed, the holiday
-- the day falls on. A record counts on the day it started.
create or replace function ${fn("attendance_summary")}(tenant ${idType}, from_date date, to_date date, user_id uuid default null, time_zone text default 'UTC', country text default null, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "attendance_summary.tenant", read)}
    or (attendance_summary.user_id is not null and attendance_summary.user_id = (select auth.uid()) and ${ctx.can("tenant", "attendance_summary.tenant", record)})) then
    ${fail("ATTENDANCE_FORBIDDEN", "not allowed to read attendance")}
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('userId', d.user_id, 'on', d.day, 'workedSeconds', d.worked, 'records', d.records,
      'open', d.open, 'holiday', ${holidays === undefined ? "null" : `case when attendance_summary.country is null then null else ${holidays.fn("public_holiday_name")}(attendance_summary.tenant, d.day, attendance_summary.country, attendance_summary.region) end`})
      order by d.day, d.user_id), '[]'::jsonb)
    from (
      select x.${a("userId")} as user_id, (x.${a("clockIn")} at time zone attendance_summary.time_zone)::date as day,
        sum(case when x.${a("clockOut")} is null then 0
          else extract(epoch from x.${a("clockOut")} - x.${a("clockIn")}) - x.${a("breakSeconds")} end)::integer as worked,
        count(*)::integer as records, bool_or(x.${a("clockOut")} is null) as open
      from ${records} x
      where x.${a("tenant")} = attendance_summary.tenant
        and (attendance_summary.user_id is null or x.${a("userId")} = attendance_summary.user_id)
        and (x.${a("clockIn")} at time zone attendance_summary.time_zone)::date between attendance_summary.from_date and attendance_summary.to_date
      group by x.${a("userId")}, (x.${a("clockIn")} at time zone attendance_summary.time_zone)::date
    ) d
  );
end;
$$;
${userGrant(`${fn("attendance_summary")}(${idType}, date, date, uuid, text, text, text)`)}
`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  return `${schemaPreamble(ctx)}
-- Attendance: clock in and out records with corrections, and daily hours per
-- person that mark public holidays. Time entries and shifts are separate; this
-- is the record of presence.
${tables(ctx)}${functions(ctx)}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(ctx.extraColumns("records", RESERVED)).contract;

  return [
    {
      name: "clock_in",
      args: ["{id}", "uuid", "timestamptz", "text", "text", "text", ...extra],
      returns: "jsonb",
    },
    {
      name: "clock_out",
      args: ["{id}", "uuid", "timestamptz", "integer"],
      returns: "jsonb",
    },
    {
      name: "correct_attendance",
      args: ["uuid", "timestamptz", "timestamptz", "integer", "text"],
      returns: "jsonb",
    },
    {
      name: "list_attendance",
      args: ["{id}", "date", "date", "uuid", "text"],
      returns: "jsonb",
    },
    {
      name: "attendance_summary",
      args: ["{id}", "date", "date", "uuid", "text", "text", "text"],
      returns: "jsonb",
    },
  ];
}

export const ATTENDANCE: BlockSqlDefinition = {
  name: "attendance",
  scopes: ["tenant"],
  title: "Attendance",
  description:
    "Clock in and clock out records per person with breaks, one open record at a time, corrections with a reason, and daily hours per person that mark public holidays.",
  requires: ["memberships", "permissions"],
  integrates: ["outbox", "audit", "public-holidays"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  build,
};
