import type { BlockSqlContext } from "../context.ts";
import type { MaintenanceSql } from "./maintenance-sql.ts";

import { archiveRestoreFunctions, archivedListFilter } from "../archive-sql.ts";
import { getFunction } from "../get-template.ts";
import {
  filterAny,
  filterFirst,
  filterFlag,
  listBody,
  listDeclare,
  pageFunction,
  searchPattern,
} from "../list-template.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import { triggerGrant, userGrant } from "../shared.ts";
import { maintenanceSql } from "./maintenance-sql.ts";
import {
  MAINTENANCE_CALIBRATION_RESULTS,
  MAINTENANCE_PLAN_KINDS,
  MAINTENANCE_PRIORITIES,
} from "./maintenance-values.ts";

const list = (values: readonly string[]): string =>
  values.map((value) => `'${value}'`).join(", ");

/**
 * Whether an active plan with no open work order falls due by `at` on its date,
 * or within `margin` units of its meter.
 */
function dueBy(
  ctx: BlockSqlContext,
  q: MaintenanceSql,
  row: string,
  at: string,
  margin: string,
): string {
  const { m, p, meters } = q;

  return `(${row}.${p("status")} = 'active'${ctx.has("plans", "archivedAt") ? ` and ${row}.${p("archivedAt")} is null` : ""} and ${row}.${p("workOrder")} is null and (
      (${row}.${p("kind")} in ('time', 'rrule', 'time_or_meter') and ${row}.${p("nextDueAt")} - ${ctx.has("plans", "leadDays") ? `${row}.${p("leadDays")}` : "0"} * interval '1 day' <= ${at})
      or (${row}.${p("kind")} in ('meter', 'time_or_meter') and exists (
        select 1 from ${meters} z
        where z.${m("id")} = ${row}.${p("meter")} and z.${m("reading")} + ${margin} >= coalesce(${row}.${p("lastDoneValue")}, 0) + ${row}.${p("everyValue")}
      ))
    ))`;
}

/** The plan json with its parts and whether it is due. */
export function planView(
  ctx: BlockSqlContext,
  q: MaintenanceSql,
  row: string,
): string {
  const { m, s, p, meters, parts } = q;

  return `${q.planJson(row)} || jsonb_build_object(
    'due', ${dueBy(ctx, q, row, "now()", "0")},
    'nextDueValue', case when ${row}.${p("kind")} in ('meter', 'time_or_meter') then (coalesce(${row}.${p("lastDoneValue")}, 0) + ${row}.${p("everyValue")})::text end,
    'meterReading', (select z.${m("reading")}::text from ${meters} z where z.${m("id")} = ${row}.${p("meter")}),
    'parts', coalesce((
      select jsonb_agg(jsonb_build_object('id', y.${s("id")}, 'name', y.${s("name")}, 'quantity', y.${s("quantity")}::text, 'variantId', y.${s("variant")}) order by y.${s("name")}, y.${s("id")})
      from ${parts} y where y.${s("plan")} = ${row}.${p("id")}
    ), '[]'::jsonb))`;
}

/** The first occurrence of an RRULE after an instant, looking ten years ahead. */
function nextOccurrence(ctx: BlockSqlContext): string {
  const fn = ctx.fn("maintenance_next_occurrence");
  const name = "maintenance_next_occurrence";

  return `
-- The first occurrence of an RRULE strictly after an instant, or null when
-- the rule has ended (COUNT or UNTIL) or has none within ten years.
create or replace function ${fn}(dtstart timestamptz, tz text, rrule text, after timestamptz)
returns timestamptz
language sql
stable
set search_path = ''
as $$
  select min(s) from better_supabase.rrule_occurrences(
    ${name}.rrule, ${name}.dtstart, ${name}.tz,
    tstzrange(${name}.after + interval '1 microsecond', ${name}.after + interval '10 years', '[)')) s;
$$;
${userGrant(`${fn}(timestamptz, text, text, timestamptz)`)}
`;
}

function planFunctions(ctx: BlockSqlContext, q: MaintenanceSql): string {
  const { fn, p, s, m, plans, parts, meters } = q;
  const idType = ctx.idType;

  const parse = (src: string): string => `begin
    v_title := trim(${src} ->> 'title');
    v_kind := ${src} ->> 'kind';
    v_days := (${src} ->> 'everyDays')::integer;
    v_lead := (${src} ->> 'leadDays')::integer;
    v_value := (${src} ->> 'everyValue')::numeric;
    v_meter := nullif(${src} ->> 'meterId', '')::uuid;
    v_asset := nullif(${src} ->> 'assetId', '')::uuid;
    v_priority := coalesce(nullif(${src} ->> 'priority', ''), 'normal');
    v_rrule := nullif(trim(${src} ->> 'rrule'), '');
    v_dtstart := (${src} ->> 'dtstart')::timestamptz;
    v_tz := coalesce(nullif(trim(${src} ->> 'tz'), ''), 'UTC');
    if ${src} ? 'requiredQualifications' then
      if jsonb_typeof(${src} -> 'requiredQualifications') is distinct from 'array' then
        ${q.invalid("requiredQualifications is a list of qualification type keys")}
      end if;
      select coalesce(array_agg(distinct k), '{}') into v_required from jsonb_array_elements_text(${src} -> 'requiredQualifications') k;
    end if;
  exception when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or invalid_parameter_value then
    ${q.invalid("everyDays, leadDays and everyValue are numbers, meterId and assetId are ids, dtstart is a timestamp and requiredQualifications holds keys")}
  end;`;

  const checks = (
    tenant: string,
  ): string => `if coalesce(length(v_title), 0) not between 1 and 200 then
    ${q.invalid("a plan needs a title of 1 to 200 characters")}
  end if;
  if v_kind = 'time' and (v_days is null or v_days < 1 or v_meter is not null or v_value is not null) then
    ${q.invalid("a time plan needs everyDays of at least 1 and no meter")}
  end if;
  if v_kind = 'meter' and (v_meter is null or v_value is null or v_value <= 0 or v_days is not null) then
    ${q.invalid("a meter plan needs a meterId and an everyValue above 0")}
  end if;
  if v_kind = 'time_or_meter' and (v_days is null or v_days < 1 or v_meter is null or v_value is null or v_value <= 0) then
    ${q.invalid("a time_or_meter plan needs everyDays of at least 1, a meterId and an everyValue above 0")}
  end if;
  if v_kind = 'rrule' and (v_rrule is null or v_dtstart is null or v_days is not null or v_meter is not null or v_value is not null) then
    ${q.invalid("a calendar plan needs an rrule and a dtstart, and no everyDays or meter")}
  end if;
  if v_kind in ('time', 'meter', 'time_or_meter') and (v_rrule is not null or v_dtstart is not null) then
    ${q.invalid("only a plan of kind rrule takes an rrule and a dtstart")}
  end if;
  if v_kind = 'rrule' and (length(v_rrule) > 500 or v_rrule !~* '(^|[:;])FREQ=(DAILY|WEEKLY|MONTHLY|YEARLY)(;|$)') then
    ${q.invalid("the rrule needs FREQ of DAILY, WEEKLY, MONTHLY or YEARLY and at most 500 characters")}
  end if;
  if v_kind = 'rrule' and not exists (select 1 from pg_catalog.pg_timezone_names n where n.name = v_tz) then
    ${q.invalid("tz is an IANA time zone name")}
  end if;
  if v_lead is not null and v_lead not between 0 and 365 then
    ${q.invalid("leadDays is 0 to 365 days")}
  end if;
  if v_kind is null or v_kind not in (${list(MAINTENANCE_PLAN_KINDS)}) then
    ${q.invalid("the kind is time, meter, rrule or time_or_meter")}
  end if;
  ${q.knownQualifications(tenant, "v_required")}
  if v_priority not in (${list(MAINTENANCE_PRIORITIES)}) then
    ${q.invalid("the priority is low, normal, high or urgent")}
  end if;`;

  const partsInsert = (plan: string, tenant: string, src: string): string => `
  if ${src} ? 'parts' then
    if jsonb_typeof(${src} -> 'parts') is distinct from 'array' then
      ${q.invalid("parts must be a list")}
    end if;
    delete from ${parts} y where y.${s("plan")} = ${plan};
    insert into ${parts} (${s("tenant")}, ${s("plan")}, ${s("name")}, ${s("quantity")}, ${s("variant")})
    select ${tenant}, ${plan}, trim(e ->> 'name'), coalesce((e ->> 'quantity')::numeric, 1), nullif(e ->> 'variantId', '')::uuid
    from jsonb_array_elements(${src} -> 'parts') e;
  end if;`;

  return `
-- Creates a plan. input is { title, kind: 'time' | 'meter' | 'rrule',
-- everyDays, meterId, everyValue, rrule, dtstart, tz, requiredQualifications,
-- assetId, priority, parts: [{ name, quantity, variantId }] }. A time plan
-- falls due everyDays from now; a meter plan everyValue units above the
-- meter's reading; an rrule plan on the next occurrence of its RRULE after
-- now. requiredQualifications are qualification type keys the technician of
-- its work order must hold. Needs maintenance.manage.
create or replace function ${fn("create_maintenance_plan")}(tenant ${idType}, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${plans};
  v_title text;
  v_kind text;
  v_days integer;
  v_lead integer;
  v_value numeric;
  v_meter uuid;
  v_asset uuid;
  v_priority text;
  v_rrule text;
  v_dtstart timestamptz;
  v_tz text;
  v_required text[] := '{}';
  v_reading numeric;
begin
  if not ${q.allowed("create_maintenance_plan.tenant", q.manage)} then
    ${q.forbidden("not allowed to manage maintenance plans")}
  end if;
  if jsonb_typeof(create_maintenance_plan.input) is distinct from 'object' then
    ${q.invalid("input must be an object")}
  end if;
  ${parse("create_maintenance_plan.input")}
  ${checks("create_maintenance_plan.tenant")}
  if v_meter is not null then
    ${loadRecordUnguarded(
      `select z.${m("reading")} into v_reading from ${meters} z
    where z.${m("id")} = v_meter and z.${m("tenant")} = create_maintenance_plan.tenant;`,
      q.meterMissing,
      "organization argument",
      4,
    )}
  end if;
  ${ctx.hook("before_maintenance_plan_create", [
    [idType, "create_maintenance_plan.tenant"],
    ["jsonb", "create_maintenance_plan.input"],
  ])}
  begin
    insert into ${plans} (${p("tenant")}, ${p("title")}, ${p("asset")}, ${p("kind")}, ${p("everyDays")}, ${p("meter")}, ${p("everyValue")}, ${p("priority")}, ${p("lastDoneValue")}, ${p("rrule")}, ${p("dtstart")}, ${p("tz")}, ${p("requiredQualifications")}, ${ctx.has("plans", "leadDays") ? `${p("leadDays")}, ` : ""}${p("nextDueAt")}, ${p("createdBy")})
    values (create_maintenance_plan.tenant, v_title, v_asset, v_kind, v_days, v_meter, v_value, v_priority, v_reading,
      v_rrule, v_dtstart, v_tz, v_required,${ctx.has("plans", "leadDays") ? " coalesce(v_lead, 0)," : ""}
      case v_kind
        when 'time' then now() + v_days * interval '1 day'
        when 'time_or_meter' then now() + v_days * interval '1 day'
        when 'rrule' then ${q.nextOccurrence("v_dtstart", "v_tz", "v_rrule", "now()")}
      end, auth.uid())
    returning * into v_row;${partsInsert(`v_row.${p("id")}`, `v_row.${p("tenant")}`, "create_maintenance_plan.input")}
  exception when check_violation or not_null_violation or invalid_text_representation then
    ${q.invalid("a part needs a name of 1 to 200 characters and a quantity above 0")}
  end;
  ${q.recordPlan("maintenance_plan.created", "v_row", "maintenance plan created")}
  ${ctx.hook("after_maintenance_plan_create", [["uuid", `v_row.${p("id")}`]])}
  return ${planView(ctx, q, "v_row")};
end;
$$;
${userGrant(`${fn("create_maintenance_plan")}(${idType}, jsonb)`)}

-- Changes a plan: title, priority, assetId, everyDays, everyValue, rrule,
-- dtstart, tz, requiredQualifications, status ('active' or 'paused') and parts. The kind and the meter stay. Needs
-- maintenance.manage.
create or replace function ${fn("update_maintenance_plan")}(plan_id uuid, changes jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${plans};
  v_title text;
  v_kind text;
  v_days integer;
  v_lead integer;
  v_value numeric;
  v_meter uuid;
  v_asset uuid;
  v_priority text;
  v_rrule text;
  v_dtstart timestamptz;
  v_tz text;
  v_required text[];
  v_status text;
begin
  select * into v_row from ${plans} x where x.${p("id")} = update_maintenance_plan.plan_id for update;
  if not found or not ${q.allowed(`v_row.${p("tenant")}`, q.read)} then
    ${q.planMissing}
  end if;
  if not ${q.allowed(`v_row.${p("tenant")}`, q.manage)} then
    ${q.forbidden("not allowed to manage maintenance plans")}
  end if;
  if jsonb_typeof(update_maintenance_plan.changes) is distinct from 'object' then
    ${q.invalid("changes must be an object")}
  end if;
  if update_maintenance_plan.changes ? 'kind' or update_maintenance_plan.changes ? 'meterId' then
    ${q.invalid("a plan keeps its kind and meter")}
  end if;
  ${parse("update_maintenance_plan.changes")}
  v_kind := v_row.${p("kind")};
  v_meter := v_row.${p("meter")};
  v_title := case when update_maintenance_plan.changes ? 'title' then v_title else v_row.${p("title")} end;
  v_days := case when update_maintenance_plan.changes ? 'everyDays' then v_days else v_row.${p("everyDays")} end;${ctx.has("plans", "leadDays") ? `\n  v_lead := case when update_maintenance_plan.changes ? 'leadDays' then v_lead else v_row.${p("leadDays")} end;` : ""}
  v_value := case when update_maintenance_plan.changes ? 'everyValue' then v_value else v_row.${p("everyValue")} end;
  v_asset := case when update_maintenance_plan.changes ? 'assetId' then v_asset else v_row.${p("asset")} end;
  v_priority := case when update_maintenance_plan.changes ? 'priority' then v_priority else v_row.${p("priority")} end;
  v_rrule := case when update_maintenance_plan.changes ? 'rrule' then v_rrule else v_row.${p("rrule")} end;
  v_dtstart := case when update_maintenance_plan.changes ? 'dtstart' then v_dtstart else v_row.${p("dtstart")} end;
  v_tz := case when update_maintenance_plan.changes ? 'tz' then v_tz else v_row.${p("tz")} end;
  v_required := case when update_maintenance_plan.changes ? 'requiredQualifications' then v_required else v_row.${p("requiredQualifications")} end;
  v_status := coalesce(update_maintenance_plan.changes ->> 'status', v_row.${p("status")});
  if v_status not in ('active', 'paused') then
    ${q.invalid("the status is active or paused")}
  end if;
  ${checks(`v_row.${p("tenant")}`)}
  begin
    update ${plans} x set
      ${p("title")} = v_title, ${p("asset")} = v_asset, ${p("everyDays")} = v_days, ${p("everyValue")} = v_value,
      ${p("priority")} = v_priority, ${p("status")} = v_status,${ctx.has("plans", "leadDays") ? ` ${p("leadDays")} = coalesce(v_lead, 0),` : ""}
      ${p("rrule")} = v_rrule, ${p("dtstart")} = v_dtstart, ${p("tz")} = v_tz, ${p("requiredQualifications")} = v_required,
      ${p("nextDueAt")} = case v_kind
        when 'time' then coalesce(x.${p("lastDoneAt")}, x.${p("createdAt")}) + v_days * interval '1 day'
        when 'time_or_meter' then coalesce(x.${p("lastDoneAt")}, x.${p("createdAt")}) + v_days * interval '1 day'
        when 'rrule' then case
          when update_maintenance_plan.changes ? 'rrule' or update_maintenance_plan.changes ? 'dtstart' or update_maintenance_plan.changes ? 'tz'
            then ${q.nextOccurrence("v_dtstart", "v_tz", "v_rrule", "now()")}
          else x.${p("nextDueAt")}
        end
      end,
      ${p("updatedAt")} = now()
    where x.${p("id")} = v_row.${p("id")}
    returning * into v_row;${partsInsert(`v_row.${p("id")}`, `v_row.${p("tenant")}`, "update_maintenance_plan.changes")}
  exception when check_violation or not_null_violation or invalid_text_representation then
    ${q.invalid("a part needs a name of 1 to 200 characters and a quantity above 0")}
  end;
  ${q.recordPlan("maintenance_plan.updated", "v_row", "maintenance plan updated")}
  return ${planView(ctx, q, "v_row")};
end;
$$;
${userGrant(`${fn("update_maintenance_plan")}(uuid, jsonb)`)}

${
  ctx.has("plans", "archivedAt")
    ? archiveRestoreFunctions(ctx, {
        entity: "maintenance_plan",
        arg: "plan_id",
        rowType: plans,
        table: plans,
        id: p("id"),
        archivedAt: p("archivedAt"),
        updatedAt: p("updatedAt"),
        json: q.planJson("v_row"),
        archiveNote:
          "Archives a plan: it stops opening work orders and leaves the list, and keeps its parts and its open work order. Needs maintenance.manage.",
        restoreNote:
          "Brings an archived plan back to the list and the schedule. Needs maintenance.manage.",
        load: (
          name,
        ) => `select * into v_row from ${plans} x where x.${p("id")} = ${name}.plan_id for update;
  if not found or not ${q.allowed(`v_row.${p("tenant")}`, q.read)} then
    ${q.planMissing}
  end if;
  if not ${q.allowed(`v_row.${p("tenant")}`, q.manage)} then
    ${q.forbidden("not allowed to manage maintenance plans")}
  end if;`,
        record: (type) =>
          q.recordPlan(
            type,
            "v_row",
            `maintenance plan ${type.endsWith("archived") ? "archived" : "restored"}`,
          ),
      })
    : ""
}
-- Removes a plan and its parts for good. Archive keeps them. Its open work
-- order stays. Needs maintenance.manage, or permissions.purge.
create or replace function ${fn("purge_maintenance_plan")}(plan_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${plans};
begin
  select * into v_row from ${plans} x where x.${p("id")} = purge_maintenance_plan.plan_id for update;
  if not found or not ${q.allowed(`v_row.${p("tenant")}`, q.read)} then
    ${q.planMissing}
  end if;
  if not ${q.allowed(`v_row.${p("tenant")}`, q.purge)} then
    ${q.forbidden("not allowed to manage maintenance plans")}
  end if;
  delete from ${plans} x where x.${p("id")} = v_row.${p("id")};
  ${q.recordPlan("maintenance_plan.purged", "v_row", "maintenance plan purged")}
  return ${q.planJson("v_row")};
end;
$$;
${userGrant(`${fn("purge_maintenance_plan")}(uuid)`)}
`;
}

function meterFunctions(ctx: BlockSqlContext, q: MaintenanceSql): string {
  const { fn, m, r, meters, readings } = q;
  const idType = ctx.idType;

  const meterPage = {
    name: "page_maintenance_meters",
    from: meters,
    alias: "x",
    where: [
      `x.${m("tenant")} = page_maintenance_meters.tenant`,
      filterAny("unit", `x.${m("unit")}`),
      filterAny("assetId", `x.${m("asset")}`, "uuid"),
      `(v_search is null or x.${m("name")} ilike v_search)`,
    ],
    keys: [
      { expr: `lower(x.${m("name")})`, dir: "asc", type: "text" },
      { expr: `x.${m("id")}`, dir: "asc", type: "uuid" },
    ],
    sorts: {
      name: [
        { expr: `lower(x.${m("name")})`, dir: "asc", type: "text" },
        { expr: `x.${m("id")}`, dir: "asc", type: "uuid" },
      ],
      readAt: [
        {
          expr: `coalesce(x.${m("readAt")}, '-infinity'::timestamptz)`,
          dir: "desc",
          type: "timestamptz",
        },
        { expr: `x.${m("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: { unit: `x.${m("unit")}`, assetId: `x.${m("asset")}::text` },
    rowJson: q.meterJson("x"),
    defaultLimit: 50,
    maxLimit: 200,
    invalid: q.invalid,
  } as const;

  return `
-- Adds a meter, for example hours run or kilometres, optionally on an asset.
-- Needs maintenance.manage.
create or replace function ${fn("create_maintenance_meter")}(tenant ${idType}, name text, unit text, asset_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${meters};
begin
  if not ${q.allowed("create_maintenance_meter.tenant", q.manage)} then
    ${q.forbidden("not allowed to manage maintenance plans")}
  end if;
  begin
    insert into ${meters} (${m("tenant")}, ${m("name")}, ${m("unit")}, ${m("asset")})
    values (create_maintenance_meter.tenant, trim(create_maintenance_meter.name), trim(create_maintenance_meter.unit), create_maintenance_meter.asset_id)
    returning * into v_row;
  exception when check_violation or not_null_violation then
    ${q.invalid("a meter needs a name of 1 to 200 characters and a unit of 1 to 30")}
  end;
  return ${q.meterJson("v_row")};
end;
$$;
${userGrant(`${fn("create_maintenance_meter")}(${idType}, text, text, uuid)`)}

-- Records a reading. A reading never goes below the meter's latest one, and
-- one taken earlier than the latest is kept in the history only. Needs
-- maintenance.record.
create or replace function ${fn("record_meter_reading")}(meter_id uuid, value numeric, read_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${meters};
  v_at timestamptz := coalesce(record_meter_reading.read_at, now());
begin
  select * into v_row from ${meters} x where x.${m("id")} = record_meter_reading.meter_id for update;
  if not found or not ${q.allowed(`v_row.${m("tenant")}`, q.read)} then
    ${q.meterMissing}
  end if;
  if not ${q.allowed(`v_row.${m("tenant")}`, q.record)} then
    ${q.forbidden("not allowed to record meter readings")}
  end if;
  if record_meter_reading.value is null or record_meter_reading.value < 0 then
    ${q.invalid("a reading is a number of 0 or more")}
  end if;
  if (v_row.${m("readAt")} is null or v_at >= v_row.${m("readAt")}) and record_meter_reading.value < v_row.${m("reading")} then
    ${q.invalid("a reading is not below the previous one")}
  end if;
  insert into ${readings} (${r("tenant")}, ${r("meter")}, ${r("value")}, ${r("readAt")}, ${r("readBy")})
  values (v_row.${m("tenant")}, v_row.${m("id")}, record_meter_reading.value, v_at, auth.uid());
  if v_row.${m("readAt")} is null or v_at >= v_row.${m("readAt")} then
    update ${meters} x set ${m("reading")} = record_meter_reading.value, ${m("readAt")} = v_at
    where x.${m("id")} = v_row.${m("id")}
    returning * into v_row;
  end if;
  ${ctx.record({
    type: "maintenance_meter_reading.recorded",
    payload: `jsonb_build_object('organizationId', v_row.${m("tenant")}, 'meterId', v_row.${m("id")}, 'value', record_meter_reading.value::text, 'readAt', v_at)`,
    subject: `'maintenance-meters/' || v_row.${m("id")}::text`,
    tenant: `v_row.${m("tenant")}`,
    audit: false,
  })}
  return ${q.meterJson("v_row")};
end;
$$;
${userGrant(`${fn("record_meter_reading")}(uuid, numeric, timestamptz)`)}

-- The meters of an organization with their latest reading.
create or replace function ${fn("list_maintenance_meters")}(tenant ${idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not ${q.allowed("list_maintenance_meters.tenant", q.read)} then
    ${q.forbidden("not allowed to read maintenance")}
  end if;
  return coalesce((
    select jsonb_agg(${q.meterJson("x")} order by x.${m("name")}, x.${m("id")})
    from ${meters} x where x.${m("tenant")} = list_maintenance_meters.tenant
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_maintenance_meters")}(${idType})`)}

-- The meters of an organization as a keyset page, by name unless sort says
-- otherwise (ADR 1077). filters may hold unit and assetId (a value or a
-- list), search, sort (name, readAt), direction, facet, count, limit and
-- after.
${pageFunction({
  name: fn("page_maintenance_meters"),
  idType,
  list: meterPage,
  allowed: q.allowed("page_maintenance_meters.tenant", q.read),
  forbidden: q.forbidden("not allowed to read maintenance"),
  grant: userGrant(`${fn("page_maintenance_meters")}(${idType}, jsonb)`),
})}
-- One meter the caller may read, or null.
${getFunction({
  name: fn("get_maintenance_meter"),
  bare: "get_maintenance_meter",
  arg: "meter_id",
  from: meters,
  idColumn: m("id"),
  tenantColumn: m("tenant"),
  tenantType: idType,
  rowJson: q.meterJson("x"),
  allowed: (tenant) => q.allowed(tenant, q.read),
  forbidden: q.forbidden("not allowed to read maintenance"),
  hide: true,
  grant: userGrant(`${fn("get_maintenance_meter")}(uuid)`),
})}`;
}

function calibrationFunctions(ctx: BlockSqlContext, q: MaintenanceSql): string {
  const { fn, c, calibrations } = q;
  const idType = ctx.idType;

  const list = {
    name: "list_calibrations",
    from: calibrations,
    alias: "x",
    where: [
      `x.${c("tenant")} = list_calibrations.tenant`,
      `(v_search is null or coalesce(x.${c("reference")}, '') ilike v_search or coalesce(x.${c("instrument")}, '') ilike v_search)`,
      filterAny("assetId", `x.${c("asset")}`, "uuid"),
      `(${filterFirst("dueBefore")} is null or x.${c("dueAt")} <= (${filterFirst("dueBefore")})::timestamptz)`,
    ],
    keys: [
      { expr: `x.${c("performedAt")}`, dir: "desc", type: "timestamptz" },
      { expr: `x.${c("id")}`, dir: "asc", type: "uuid" },
    ],
    sorts: {
      performedAt: [
        { expr: `x.${c("performedAt")}`, dir: "desc", type: "timestamptz" },
        { expr: `x.${c("id")}`, dir: "asc", type: "uuid" },
      ],
      dueAt: [
        {
          expr: `coalesce(x.${c("dueAt")}, 'infinity'::timestamptz)`,
          dir: "asc",
          type: "timestamptz",
        },
        { expr: `x.${c("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: { result: `x.${c("result")}` },
    rowJson: q.calibrationJson("x"),
    invalid: q.invalid,
  } as const;

  return `
-- Records a calibration. input is { assetId, instrument, performedAt, dueAt,
-- result: 'pass' | 'fail' | 'adjusted', reference, qualifications }. The
-- caller must hold every qualification type key in qualifications on the day
-- of performedAt. Needs maintenance.record.
create or replace function ${fn("record_calibration")}(tenant ${idType}, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${calibrations};
  v_key text;
  v_quals text[] := '{}';
  v_at timestamptz;
begin
  if not ${q.allowed("record_calibration.tenant", q.record)} then
    ${q.forbidden("not allowed to record calibrations")}
  end if;
  if jsonb_typeof(record_calibration.input) is distinct from 'object' then
    ${q.invalid("input must be an object")}
  end if;
  if record_calibration.input ? 'qualifications' then
    if jsonb_typeof(record_calibration.input -> 'qualifications') is distinct from 'array' then
      ${q.invalid("qualifications is a list of qualification type keys")}
    end if;
    select coalesce(array_agg(distinct k), '{}') into v_quals from jsonb_array_elements_text(record_calibration.input -> 'qualifications') k;
  end if;
  begin
    v_at := (record_calibration.input ->> 'performedAt')::timestamptz;
  exception when invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    ${q.invalid("performedAt is a timestamp")}
  end;
  ${q.knownQualifications("record_calibration.tenant", "v_quals")}
  if cardinality(v_quals) > 0 and auth.uid() is null then
    ${q.invalid("a calibration with qualifications needs a signed-in person who performed it")}
  end if;
  ${q.holdsQualifications("record_calibration.tenant", "v_quals", "auth.uid()", "v_at::date")}
  begin
    insert into ${calibrations} (${c("tenant")}, ${c("asset")}, ${c("instrument")}, ${c("performedAt")}, ${c("dueAt")}, ${c("result")}, ${c("reference")}, ${c("performedBy")}, ${c("qualifications")})
    values (record_calibration.tenant, nullif(record_calibration.input ->> 'assetId', '')::uuid, trim(record_calibration.input ->> 'instrument'),
      v_at, (record_calibration.input ->> 'dueAt')::timestamptz,
      record_calibration.input ->> 'result', nullif(trim(record_calibration.input ->> 'reference'), ''), auth.uid(), v_quals)
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    ${q.invalid(`a calibration needs an instrument, a performedAt, a dueAt on or after it, and a result of ${MAINTENANCE_CALIBRATION_RESULTS.join(", ")}`)}
  end;
  ${ctx.record({
    type: "maintenance_calibration.recorded",
    payload: `jsonb_build_object('organizationId', v_row.${c("tenant")}, 'id', v_row.${c("id")}, 'assetId', v_row.${c("asset")}, 'instrument', v_row.${c("instrument")}, 'result', v_row.${c("result")})`,
    subject: `'maintenance-calibrations/' || v_row.${c("id")}::text`,
    tenant: `v_row.${c("tenant")}`,
    audit: false,
  })}
  return ${q.calibrationJson("v_row")};
end;
$$;
${userGrant(`${fn("record_calibration")}(${idType}, jsonb)`)}

-- One calibration, as listed. Needs maintenance.read.
create or replace function ${fn("get_calibration")}(calibration_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${calibrations};
begin
  select * into v_row from ${calibrations} x where x.${c("id")} = get_calibration.calibration_id;
  if not found or not ${q.allowed(`v_row.${c("tenant")}`, q.read)} then
    ${q.calibrationMissing}
  end if;
  return ${q.calibrationJson("v_row")};
end;
$$;
${userGrant(`${fn("get_calibration")}(uuid)`)}

-- Calibrations, newest first. filters is { assetId (a value or a list of them),
-- dueBefore, sort, direction, facet, count, limit, after, paged, total,
-- totalCap } (ADR 0749).
create or replace function ${fn("list_calibrations")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_calibrations.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(list)}
begin
  if not ${q.allowed("list_calibrations.tenant", q.read)} then
    ${q.forbidden("not allowed to read maintenance")}
  end if;
  ${listBody(list)}
end;
$$;
${userGrant(`${fn("list_calibrations")}(${idType}, jsonb)`)}
`;
}

function dispatchFunctions(ctx: BlockSqlContext, q: MaintenanceSql): string {
  const { fn, p, s, plans, parts } = q;
  const idType = ctx.idType;

  const list_list_maintenance_plans = {
    name: "list_maintenance_plans",
    from: plans,
    alias: "x",
    where: [
      `x.${p("tenant")} = list_maintenance_plans.tenant`,
      `(v_search is null or x.${p("title")} ilike v_search)`,
      filterAny("status", `x.${p("status")}`),
      filterAny("kind", `x.${p("kind")}`),
      filterAny("assetId", `x.${p("asset")}`, "uuid"),
      `(not ${filterFlag("due")} or ${dueBy(ctx, q, "x", "now()", "0")})`,
      `((${filterFirst("dueWithinDays")} is null and ${filterFirst("meterMargin")} is null) or ${dueBy(ctx, q, "x", `now() + coalesce(${filterFirst("dueWithinDays")}::integer, 0) * interval '1 day'`, `coalesce(${filterFirst("meterMargin")}::numeric, 0)`)})`,
      ...(ctx.has("plans", "archivedAt")
        ? [archivedListFilter("x", p("archivedAt"))]
        : []),
    ],
    keys: [
      {
        expr: `coalesce(x.${p("nextDueAt")}, 'infinity'::timestamptz)`,
        dir: "asc",
        type: "timestamptz",
      },
      { expr: `x.${p("id")}`, dir: "asc", type: "uuid" },
    ],
    sorts: {
      nextDueAt: [
        {
          expr: `coalesce(x.${p("nextDueAt")}, 'infinity'::timestamptz)`,
          dir: "asc",
          type: "timestamptz",
        },
        { expr: `x.${p("id")}`, dir: "asc", type: "uuid" },
      ],
      title: [
        { expr: `x.${p("title")}`, dir: "asc", type: "text" },
        { expr: `x.${p("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: { status: `x.${p("status")}`, kind: `x.${p("kind")}` },
    rowJson: planView(ctx, q, "x"),
    invalid: q.invalid,
  } as const;

  const plansSql = `
-- One plan with its parts and whether it is due now. Needs maintenance.read.
create or replace function ${fn("get_maintenance_plan")}(plan_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${plans};
begin
  select * into v_row from ${plans} x where x.${p("id")} = get_maintenance_plan.plan_id;
  if not found or not ${q.allowed(`v_row.${p("tenant")}`, q.read)} then
    ${q.planMissing}
  end if;
  return ${planView(ctx, q, "v_row")};
end;
$$;
${userGrant(`${fn("get_maintenance_plan")}(uuid)`)}

-- Plans of an organization, soonest due first. filters is { status, kind,
-- assetId (each a value or a list of them), due: true, sort, direction, facet,
-- count, limit, after, paged, total, totalCap } (ADR 0749). Each plan
-- carries its parts and whether it is due now.
create or replace function ${fn("list_maintenance_plans")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_maintenance_plans.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(list_list_maintenance_plans)}
begin
  if not ${q.allowed("list_maintenance_plans.tenant", q.read)} then
    ${q.forbidden("not allowed to read maintenance")}
  end if;
  ${listBody(list_list_maintenance_plans)}
end;
$$;
${userGrant(`${fn("list_maintenance_plans")}(${idType}, jsonb)`)}
`;

  if (!ctx.installed("dispatch")) {
    return plansSql;
  }

  const dispatch = ctx.of("dispatch");
  const w = (column: string): string => dispatch.col("workOrders", column);
  const orders = dispatch.table("workOrders");
  const trigger = ctx.naming.rename("bsb_maintenance_work_order");

  return `${plansSql}
-- Opens a dispatch work order for every active plan that is due and has none
-- open, with the plan's spare parts on it. It returns [{ planId, workOrderId }].
-- The caller needs maintenance.manage and the dispatch permission to create
-- work orders. Run it on a schedule with the service role.
create or replace function ${fn("generate_maintenance_work_orders")}(tenant ${idType})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_plan ${plans};
  v_view jsonb;
  v_order jsonb;
  v_part record;
  v_made jsonb := '[]'::jsonb;
begin
  if not ${q.allowed("generate_maintenance_work_orders.tenant", q.manage)} then
    ${q.forbidden("not allowed to manage maintenance plans")}
  end if;
  for v_plan in
    select * from ${plans} x
    where x.${p("tenant")} = generate_maintenance_work_orders.tenant and x.${p("status")} = 'active'${ctx.has("plans", "archivedAt") ? ` and x.${p("archivedAt")} is null` : ""} and x.${p("workOrder")} is null
    order by x.${p("nextDueAt")} nulls last, x.${p("id")}
    for update
  loop
    v_view := ${planView(ctx, q, "v_plan")};
    continue when not (v_view ->> 'due')::boolean;
    v_order := ${dispatch.fn("create_work_order")}(
      tenant => v_plan.${p("tenant")},
      title => v_plan.${p("title")},
      priority => v_plan.${p("priority")},
      asset_id => v_plan.${p("asset")});
    for v_part in
      select y.${s("name")} as name, y.${s("quantity")} as quantity, y.${s("variant")} as variant
      from ${parts} y where y.${s("plan")} = v_plan.${p("id")} order by y.${s("name")}, y.${s("id")}
    loop
      perform ${dispatch.fn("record_work_order_part")}(
        work_order_id => (v_order ->> 'id')::uuid,
        name => v_part.name,
        quantity => v_part.quantity,
        asset_id => v_plan.${p("asset")},
        variant_id => v_part.variant);
    end loop;
    update ${plans} x set ${p("workOrder")} = (v_order ->> 'id')::uuid, ${p("updatedAt")} = now()
    where x.${p("id")} = v_plan.${p("id")}
    returning * into v_plan;
    ${q.recordPlan("maintenance_plan.triggered", "v_plan", "maintenance work order opened", `, 'workOrderId', v_plan.${p("workOrder")}`)}
    v_made := v_made || jsonb_build_array(jsonb_build_object('planId', v_plan.${p("id")}, 'workOrderId', v_plan.${p("workOrder")}));
  end loop;
  return v_made;
end;
$$;
${userGrant(`${fn("generate_maintenance_work_orders")}(${idType})`)}

-- A plan's next due date moves when its work order is done, and a cancelled
-- work order frees the plan to open another one.
create or replace function ${fn("maintenance_work_order_closed")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_plan ${plans};
  v_done timestamptz;
  v_reading numeric;
begin
  ${loadRecordUnguarded(`select * into v_plan from ${plans} x where x.${p("workOrder")} = new.${w("id")} for update;`, `return new;`, "row being written")}
  if new.${w("status")}::text = 'cancelled' then
    update ${plans} x set ${p("workOrder")} = null, ${p("updatedAt")} = now() where x.${p("id")} = v_plan.${p("id")};
    return new;
  end if;
  v_done := coalesce(new.${w("completedAt")}, now());
  select z.${q.m("reading")} into v_reading from ${q.meters} z where z.${q.m("id")} = v_plan.${p("meter")};
  update ${plans} x set
    ${p("workOrder")} = null,
    ${p("lastDoneAt")} = v_done,
    ${p("lastDoneValue")} = v_reading,
    ${p("nextDueAt")} = case x.${p("kind")}
      when 'time' then v_done + x.${p("everyDays")} * interval '1 day'
      when 'time_or_meter' then v_done + x.${p("everyDays")} * interval '1 day'
      -- Done early counts for the occurrence it was due on; done late skips the missed ones.
      when 'rrule' then ${q.nextOccurrence(`x.${p("dtstart")}`, `x.${p("tz")}`, `x.${p("rrule")}`, `greatest(v_done, coalesce(x.${p("nextDueAt")}, v_done))`)}
    end,
    ${p("updatedAt")} = now()
  where x.${p("id")} = v_plan.${p("id")}
  returning * into v_plan;
  ${q.recordPlan("maintenance_plan.completed", "v_plan", "maintenance work order done", `, 'workOrderId', new.${w("id")}`)}
  return new;
end;
$$;
${triggerGrant(`${fn("maintenance_work_order_closed")}()`)}${assignmentTrigger(ctx, q, w, orders)}
drop trigger if exists ${trigger} on ${orders};
create trigger ${trigger} after update of ${w("status")} on ${orders}
  for each row when (new.${w("status")}::text in ('done', 'cancelled') and old.${w("status")}::text is distinct from new.${w("status")}::text)
  execute function ${fn("maintenance_work_order_closed")}();
`;
}

/** A work order's technician must hold the qualifications its plan requires. */
function assignmentTrigger(
  ctx: BlockSqlContext,
  q: MaintenanceSql,
  w: (column: string) => string,
  orders: string,
): string {
  if (!ctx.installed("qualifications")) {
    return "";
  }

  const { fn, p, plans } = q;
  const trigger = ctx.naming.rename("bsb_maintenance_work_order_technician");

  return `

-- Assigning a technician to the work order of a plan that requires
-- qualifications fails unless the technician holds them today.
create or replace function ${fn("maintenance_work_order_assigned")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_plan ${plans};
  v_key text;
begin
  for v_plan in
    select * from ${plans} x
    where x.${p("workOrder")} = new.${w("id")} and cardinality(x.${p("requiredQualifications")}) > 0
  loop
    ${q.holdsQualifications(`new.${w("tenant")}`, `v_plan.${p("requiredQualifications")}`, `new.${w("technician")}`, "current_date")}
  end loop;
  return new;
end;
$$;
${triggerGrant(`${fn("maintenance_work_order_assigned")}()`)}
drop trigger if exists ${trigger} on ${orders};
create trigger ${trigger} before update of ${w("technician")} on ${orders}
  for each row when (new.${w("technician")} is not null and old.${w("technician")} is distinct from new.${w("technician")})
  execute function ${fn("maintenance_work_order_assigned")}();
`;
}

export function maintenanceFunctions(ctx: BlockSqlContext): string {
  const q = maintenanceSql(ctx);

  return `${nextOccurrence(ctx)}${planFunctions(ctx, q)}${meterFunctions(ctx, q)}${calibrationFunctions(ctx, q)}${dispatchFunctions(ctx, q)}`;
}
