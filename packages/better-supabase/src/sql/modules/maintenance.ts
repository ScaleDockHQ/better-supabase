import type { MaintenanceEvents } from "../../blocks/maintenance/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { MaintenanceSql } from "./maintenance-sql.ts";

import { sqlIdent } from "../../core/template.ts";
import { archiveRestoreContract } from "../archive-sql.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { lockTable, schemaPreamble } from "../shared.ts";
import { maintenanceExtensionsSql } from "./maintenance-extensions.ts";
import { maintenanceFunctions } from "./maintenance-functions.ts";
import {
  maintenanceMeterHelpers,
  meterHistoryContract,
} from "./maintenance-meters.ts";
import { METER_READING_HISTORY, maintenanceSql } from "./maintenance-sql.ts";
import {
  maintenanceTaskFunctions,
  maintenanceTasks,
} from "./maintenance-tasks.ts";
import {
  MAINTENANCE_CALIBRATION_RESULTS,
  MAINTENANCE_PLAN_KINDS,
  MAINTENANCE_PLAN_STATUSES,
  MAINTENANCE_PRIORITIES,
} from "./maintenance-values.ts";

const PLAN = ["organizationId", "id", "title", "kind", "status"] as const;

const plan = { subject: "maintenance-plans", payload: PLAN } as const;

const EVENTS: BlockSqlEvents<MaintenanceEvents> = {
  "maintenance_plan.created": plan,
  "maintenance_plan.updated": plan,
  "maintenance_plan.archived": plan,
  "maintenance_plan.restored": plan,
  "maintenance_plan.purged": plan,
  "maintenance_plan.triggered": {
    subject: "maintenance-plans",
    payload: [...PLAN, "workOrderId"],
  },
  "maintenance_plan.completed": {
    subject: "maintenance-plans",
    payload: [...PLAN, "workOrderId"],
  },
  "maintenance_plan.task_opened": {
    subject: "maintenance-plans",
    payload: [...PLAN, "taskId"],
  },
  "maintenance_plan.task_completed": {
    subject: "maintenance-plans",
    payload: [...PLAN, "taskId"],
  },
  "maintenance_meter_reading.recorded": {
    subject: "maintenance-meters",
    payload: ["organizationId", "meterId", "value", "readAt"],
  },
  "maintenance_meter_reading.corrected": {
    subject: "maintenance-meters",
    payload: ["organizationId", "meterId", "readingId", "value", "reason"],
  },
  "maintenance_meter.replaced": {
    subject: "maintenance-meters",
    payload: ["organizationId", "meterId", "value", "readAt", "reason"],
  },
  "maintenance_calibration.recorded": {
    subject: "maintenance-calibrations",
    payload: ["organizationId", "id", "assetId", "instrument", "result"],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    maintenance_plan: {
      table: "plans",
      singular: "maintenance_plan",
      primary: true,
      subject: {
        title: "title",
        permissions: { read: "read", write: "manage" },
        search: { title: "title", body: [] },
      },
    },
    maintenance_plan_part: {
      table: "parts",
      singular: "maintenance_plan_part",
    },
    maintenance_meter: { table: "meters", singular: "maintenance_meter" },
    maintenance_meter_reading: {
      table: "readings",
      singular: "maintenance_meter_reading",
    },
    maintenance_calibration: {
      table: "calibrations",
      singular: "maintenance_calibration",
    },
  },
  events: EVENTS,
  hooks: ["before_maintenance_plan_create", "after_maintenance_plan_create"],
  options: ["workItems", "requalifyOnCompletion"],
  tables: {
    plans: {
      name: "maintenance_plans",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      optional: ["archivedAt", "leadDays"],
      columns: {
        id: "id",
        tenant: "tenant_id",
        title: "title",
        asset: "asset_id",
        kind: "kind",
        everyDays: "every_days",
        meter: "meter_id",
        everyValue: "every_value",
        priority: "priority",
        status: "status",
        lastDoneAt: "last_done_at",
        lastDoneValue: "last_done_value",
        nextDueAt: "next_due_at",
        workOrder: "work_order_id",
        task: "task_id",
        rrule: "rrule",
        dtstart: "dtstart",
        tz: "tz",
        requiredQualifications: "required_qualifications",
        leadDays: "lead_days",
        archivedAt: "archived_at",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    parts: {
      name: "maintenance_plan_parts",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        plan: "plan_id",
        name: "name",
        quantity: "quantity",
        variant: "variant_id",
      },
    },
    meters: {
      name: "maintenance_meters",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      optional: ["assetUnit", "carried"],
      columns: {
        id: "id",
        tenant: "tenant_id",
        name: "name",
        unit: "unit",
        asset: "asset_id",
        assetUnit: "asset_unit",
        reading: "reading",
        carried: "carried",
        readAt: "read_at",
        createdAt: "created_at",
      },
    },
    readings: {
      name: "maintenance_meter_readings",
      app: {},
      lifecycle: { tenant: "tenant", user: "readBy", export: true },
      optional: [...METER_READING_HISTORY],
      columns: {
        id: "id",
        tenant: "tenant_id",
        meter: "meter_id",
        value: "value",
        readAt: "read_at",
        readBy: "read_by",
        replaced: "replaced",
        reason: "reason",
        assetReading: "asset_reading_id",
        corrects: "corrects_id",
        voidedAt: "voided_at",
        voidedBy: "voided_by",
        createdAt: "created_at",
      },
    },
    calibrations: {
      name: "maintenance_calibrations",
      app: {},
      lifecycle: { tenant: "tenant", user: "performedBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        asset: "asset_id",
        instrument: "instrument",
        performedAt: "performed_at",
        dueAt: "due_at",
        result: "result",
        reference: "reference",
        performedBy: "performed_by",
        qualifications: "qualifications",
      },
    },
  },
};

const list = (values: readonly string[]): string =>
  values.map((value) => `'${value}'`).join(", ");

/** Adds the columns newer than the first release to an installed table. */
function meterColumns(ctx: BlockSqlContext, q: MaintenanceSql): string {
  const { m, meters } = q;

  const add = (column: string, type: string): string =>
    ctx.has("meters", column)
      ? `alter table ${meters} add column if not exists ${m(column)} ${type};\n`
      : "";

  const followed = ctx.has("meters", "assetUnit")
    ? `create unique index if not exists ${sqlIdent(`${ctx.tableName("meters").name}_asset_unit_key`)} on ${meters} (${m("asset")}, ${m("assetUnit")}) where ${m("assetUnit")} is not null;\n`
    : "";

  return `${add("assetUnit", "text")}${add("carried", "numeric not null default 0")}${followed}`;
}

/**
 * The columns a correction and a replacement need. `created_at` stays null on
 * readings recorded before it existed and orders readings of the same instant.
 */
function readingColumns(ctx: BlockSqlContext, q: MaintenanceSql): string {
  if (!q.history) {
    return "";
  }

  const { r, readings } = q;

  const name = (suffix: string): string =>
    sqlIdent(`${ctx.tableName("readings").name}_${suffix}`);

  return `-- replaced marks the first reading of a new or reset meter, and reason says
-- why. A corrected reading stays, voided, and the row that replaces it points
-- at it. asset_reading_id is the asset's own reading this row mirrors.
alter table ${readings} add column if not exists ${r("replaced")} boolean not null default false;
alter table ${readings} add column if not exists ${r("reason")} text;
alter table ${readings} add column if not exists ${r("assetReading")} uuid;
alter table ${readings} add column if not exists ${r("corrects")} uuid;
alter table ${readings} add column if not exists ${r("voidedAt")} timestamptz;
alter table ${readings} add column if not exists ${r("voidedBy")} uuid;
alter table ${readings} add column if not exists ${r("createdAt")} timestamptz;
alter table ${readings} alter column ${r("createdAt")} set default clock_timestamp();
create index if not exists ${name("asset_reading_idx")} on ${readings} (${r("assetReading")}) where ${r("assetReading")} is not null;
`;
}

function tables(ctx: BlockSqlContext): string {
  const q = maintenanceSql(ctx);
  const tasks = maintenanceTasks(ctx);
  const { p, s, m, r, c, plans, parts, meters, readings, calibrations } = q;

  const name = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const appKey = (logical: string, what: string, columns: string): string =>
    ctx.owns(logical)
      ? ""
      : `\ncreate unique index if not exists ${sqlIdent(`bsb_${ctx.tableName(logical).name}_${what}_key`)} on ${ctx.table(logical)} (${columns});`;

  const readPolicy = (logical: string, tenant: string): string =>
    renderPolicy(
      makePolicy({
        table: ctx.table(logical),
        name: ctx.owns(logical)
          ? name(logical, "read")
          : sqlIdent(`bsb_${ctx.tableName(logical).name}_read`),
        command: "select",
        roles: ["authenticated"],
        using: ctx.scope.check(tenant, q.read),
      }),
      { target: ctx.table(logical) },
    );

  return `
create table if not exists ${meters} (
  ${m("id")} uuid primary key default gen_random_uuid(),
  ${m("tenant")} ${ctx.idType} not null,
  ${m("name")} text not null check (length(${m("name")}) between 1 and 200),
  ${m("unit")} text not null check (length(${m("unit")}) between 1 and 30),
  ${m("asset")} uuid,${ctx.has("meters", "assetUnit") ? `\n  -- The unit of the asset's own readings this meter follows, if it does.\n  ${m("assetUnit")} text,` : ""}
  -- The latest reading, as the meter shows it.
  ${m("reading")} numeric not null default 0 check (${m("reading")} >= 0),${ctx.has("meters", "carried") ? `\n  -- What earlier meters counted, so reading + carried is the lifetime total.\n  ${m("carried")} numeric not null default 0,` : ""}
  ${m("readAt")} timestamptz,
  ${m("createdAt")} timestamptz not null default now(),
  unique (${m("tenant")}, ${m("id")})
);${appKey("meters", "tenant_id", `${m("tenant")}, ${m("id")}`)}
${meterColumns(ctx, q)}create index if not exists ${name("meters", "asset_idx")} on ${meters} (${m("tenant")}, ${m("asset")});
${lockTable(meters, { read: true })}
${readPolicy("meters", m("tenant"))}

create table if not exists ${readings} (
  ${r("id")} uuid primary key default gen_random_uuid(),
  ${r("tenant")} ${ctx.idType} not null,
  ${r("meter")} uuid not null,
  ${r("value")} numeric not null check (${r("value")} >= 0),
  ${r("readAt")} timestamptz not null default now(),
  ${r("readBy")} uuid,
  foreign key (${r("tenant")}, ${r("meter")}) references ${meters} (${m("tenant")}, ${m("id")}) on delete cascade
);
${readingColumns(ctx, q)}create index if not exists ${name("readings", "meter_idx")} on ${readings} (${r("tenant")}, ${r("meter")}, ${r("readAt")} desc);
${lockTable(readings, { read: true })}
${readPolicy("readings", r("tenant"))}

create table if not exists ${plans} (
  ${p("id")} uuid primary key default gen_random_uuid(),
  ${p("tenant")} ${ctx.idType} not null,
  ${p("title")} text not null check (length(${p("title")}) between 1 and 200),
  ${p("asset")} uuid,
  ${p("kind")} text not null check (${p("kind")} in (${list(MAINTENANCE_PLAN_KINDS)})),
  -- A time plan falls due every_days after it was last done.
  ${p("everyDays")} integer check (${p("everyDays")} is null or ${p("everyDays")} > 0),
  -- A meter plan falls due every_value units of the meter after it was last
  -- done. A time_or_meter plan has both and falls due at whichever comes first.
  ${p("meter")} uuid,
  ${p("everyValue")} numeric check (${p("everyValue")} is null or ${p("everyValue")} > 0),
  ${p("priority")} text not null default 'normal' check (${p("priority")} in (${list(MAINTENANCE_PRIORITIES)})),
  ${p("status")} text not null default 'active' check (${p("status")} in (${list(MAINTENANCE_PLAN_STATUSES)})),
  ${p("lastDoneAt")} timestamptz,
  ${p("lastDoneValue")} numeric,
  ${p("nextDueAt")} timestamptz,
  -- The open work order, so a plan never has two at once.
  ${p("workOrder")} uuid,
  -- An rrule plan (RFC 5545: FREQ DAILY to YEARLY with INTERVAL, COUNT, UNTIL,
  -- BYDAY, BYMONTHDAY, BYMONTH, BYSETPOS and WKST) falls due on each
  -- occurrence from dtstart, read in the time zone tz.
  ${p("rrule")} text check (${p("rrule")} is null or length(${p("rrule")}) between 1 and 500),
  ${p("dtstart")} timestamptz,
  ${p("tz")} text not null default 'UTC',
  -- Qualification type keys the technician of the work order must hold.
  ${p("requiredQualifications")} text[] not null default '{}',${ctx.has("plans", "leadDays") ? `\n  -- The work order opens this many days before the plan falls due.\n  ${p("leadDays")} integer not null default 0 check (${p("leadDays")} between 0 and 365),` : ""}${ctx.has("plans", "archivedAt") ? `\n  ${p("archivedAt")} timestamptz,` : ""}
  ${p("createdBy")} uuid,
  ${p("createdAt")} timestamptz not null default now(),
  ${p("updatedAt")} timestamptz not null default now(),
  unique (${p("tenant")}, ${p("id")}),
  foreign key (${p("tenant")}, ${p("meter")}) references ${meters} (${m("tenant")}, ${m("id")}) on delete no action,
  check (
    (${p("kind")} = 'time' and ${p("everyDays")} is not null and ${p("meter")} is null and ${p("everyValue")} is null and ${p("rrule")} is null)
    or (${p("kind")} = 'meter' and ${p("everyDays")} is null and ${p("meter")} is not null and ${p("everyValue")} is not null and ${p("rrule")} is null)
    or (${p("kind")} = 'time_or_meter' and ${p("everyDays")} is not null and ${p("meter")} is not null and ${p("everyValue")} is not null and ${p("rrule")} is null)
    or (${p("kind")} = 'rrule' and ${p("everyDays")} is null and ${p("meter")} is null and ${p("everyValue")} is null and ${p("rrule")} is not null and ${p("dtstart")} is not null)
  )
);${appKey("plans", "tenant_id", `${p("tenant")}, ${p("id")}`)}
create index if not exists ${name("plans", "tenant_idx")} on ${plans} (${p("tenant")}, ${p("status")}, ${p("nextDueAt")});
create index if not exists ${name("plans", "list_idx")} on ${plans} (${p("tenant")}, (coalesce(${p("nextDueAt")}, 'infinity'::timestamptz)), ${p("id")});
create index if not exists ${name("plans", "asset_idx")} on ${plans} (${p("tenant")}, ${p("asset")});
create index if not exists ${name("plans", "meter_idx")} on ${plans} (${p("tenant")}, ${p("meter")});
create index if not exists ${name("plans", "work_order_idx")} on ${plans} (${p("workOrder")}) where ${p("workOrder")} is not null;${
    tasks === undefined
      ? ""
      : `
-- The open task, when the plans open tasks (options.workItems).
alter table ${plans} add column if not exists ${p("task")} uuid references ${tasks.table("items")} (${tasks.col("items", "id")}) on delete set null;
create index if not exists ${name("plans", "task_idx")} on ${plans} (${p("task")}) where ${p("task")} is not null;`
  }
${ctx.has("plans", "leadDays") ? `alter table ${plans} add column if not exists ${p("leadDays")} integer not null default 0 check (${p("leadDays")} between 0 and 365);\n` : ""}${lockTable(plans, { read: true })}
${readPolicy("plans", p("tenant"))}

-- The spare parts a plan's work order carries, copied to it when it opens.
create table if not exists ${parts} (
  ${s("id")} uuid primary key default gen_random_uuid(),
  ${s("tenant")} ${ctx.idType} not null,
  ${s("plan")} uuid not null,
  ${s("name")} text not null check (length(${s("name")}) between 1 and 200),
  ${s("quantity")} numeric not null default 1 check (${s("quantity")} > 0),
  ${s("variant")} uuid,
  foreign key (${s("tenant")}, ${s("plan")}) references ${plans} (${p("tenant")}, ${p("id")}) on delete cascade
);
create index if not exists ${name("parts", "plan_idx")} on ${parts} (${s("tenant")}, ${s("plan")});
create index if not exists ${name("parts", "plan_lookup_idx")} on ${parts} (${s("plan")});
${lockTable(parts, { read: true })}
${readPolicy("parts", s("tenant"))}

create table if not exists ${calibrations} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("asset")} uuid,
  ${c("instrument")} text not null check (length(${c("instrument")}) between 1 and 200),
  ${c("performedAt")} timestamptz not null,
  ${c("dueAt")} timestamptz,
  ${c("result")} text not null check (${c("result")} in (${list(MAINTENANCE_CALIBRATION_RESULTS)})),
  ${c("reference")} text check (${c("reference")} is null or length(${c("reference")}) <= 200),
  ${c("performedBy")} uuid,
  -- Qualification type keys the person who calibrated held and the work needs.
  ${c("qualifications")} text[] not null default '{}',
  check (${c("dueAt")} is null or ${c("dueAt")} >= ${c("performedAt")})
);
create index if not exists ${name("calibrations", "asset_idx")} on ${calibrations} (${c("tenant")}, ${c("asset")}, ${c("performedAt")} desc);
create index if not exists ${name("calibrations", "list_idx")} on ${calibrations} (${c("tenant")}, ${c("performedAt")} desc, ${c("id")});
create index if not exists ${name("calibrations", "due_idx")} on ${calibrations} (${c("tenant")}, ${c("dueAt")});
${lockTable(calibrations, { read: true })}
${readPolicy("calibrations", c("tenant"))}
`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  if (ctx.installed("dispatch") && ctx.of("dispatch").mode === "custom") {
    throw new TypeError(
      "blocks.maintenance needs the dispatch tables for its work orders; dispatch can't be in custom mode",
    );
  }

  return `${schemaPreamble(ctx)}
-- Preventive maintenance per organization: plans that fall due by time or by a
-- meter, meter readings, calibration records, and the dispatch work orders the
-- plans open.
${tables(ctx)}
${maintenanceExtensionsSql(ctx)}
${maintenanceMeterHelpers(ctx)}${maintenanceFunctions(ctx)}${taskFunctions(ctx)}`;
}

function taskFunctions(ctx: BlockSqlContext): string {
  const tasks = maintenanceTasks(ctx);

  return tasks === undefined
    ? ""
    : maintenanceTaskFunctions(ctx, maintenanceSql(ctx), tasks);
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "create_maintenance_plan",
      args: ["{id}", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "update_maintenance_plan",
      args: ["uuid", "jsonb"],
      returns: "jsonb",
    },
    ...(ctx.has("plans", "archivedAt")
      ? archiveRestoreContract("maintenance_plan")
      : []),
    { name: "purge_maintenance_plan", args: ["uuid"], returns: "jsonb" },
    {
      name: "create_maintenance_meter",
      args: maintenanceSql(ctx).follows
        ? ["{id}", "text", "text", "uuid", "text"]
        : ["{id}", "text", "text", "uuid"],
      returns: "jsonb",
    },
    ...meterHistoryContract(ctx),
    {
      name: "record_meter_reading",
      args: ["uuid", "numeric", "timestamptz"],
      returns: "jsonb",
    },
    { name: "record_calibration", args: ["{id}", "jsonb"], returns: "jsonb" },
    {
      name: "list_maintenance_plans",
      args: ["{id}", "jsonb"],
      returns: "jsonb",
    },
    { name: "get_maintenance_plan", args: ["uuid"], returns: "jsonb" },
    { name: "list_maintenance_meters", args: ["{id}"], returns: "jsonb" },
    {
      name: "page_maintenance_meters",
      args: ["{id}", "jsonb"],
      returns: "jsonb",
    },
    { name: "get_maintenance_meter", args: ["uuid"], returns: "jsonb" },
    { name: "get_calibration", args: ["uuid"], returns: "jsonb" },
    { name: "list_calibrations", args: ["{id}", "jsonb"], returns: "jsonb" },
    {
      name: "generate_maintenance_work_orders",
      args: ["{id}"],
      returns: "jsonb",
    },
    ...(maintenanceTasks(ctx) === undefined
      ? []
      : [
          {
            name: "generate_maintenance_tasks",
            args: ["{id}"],
            returns: "jsonb",
          },
        ]),
  ];
}

export const MAINTENANCE: BlockSqlDefinition = {
  name: "maintenance",
  scopes: ["tenant"],
  title: "Maintenance",
  description:
    "Preventive maintenance plans that fall due by time, by a meter or by an RRULE, meter readings, calibration records, and the dispatch work orders the plans open with their spare parts. Technicians and calibrations can require qualifications.",
  requires: ["memberships", "permissions", "subjects", "recurrence"],
  integrates: [
    "assets",
    "dispatch",
    "inventory",
    "outbox",
    "audit",
    "qualifications",
    "tasks",
  ],
  target: "schema",
  modes: ["managed", "custom"],
  names: NAMES,
  contract,
  build,
};
