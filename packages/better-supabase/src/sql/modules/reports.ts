import type { ReportsEvents } from "../../blocks/reports/events.ts";
import type { ReportEntity } from "../../core/report-definition.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import {
  reportEntitiesOf,
  REPORT_MAX_LIMIT,
} from "../../core/report-definition.ts";
import { STALE_WRITE, STALE_WRITE_SQLSTATE } from "../../core/stale-write.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import { createdOrUpdated } from "../event-verbs.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  loadRecord,
  loadRecordUnguarded,
  requireTouched,
} from "../record-guard.ts";
import {
  extraFieldsArg,
  extraFieldsJson,
  fail,
  insertExtraColumns,
  lockTable,
  schemaPreamble,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import { templateRowsOf } from "../template-rows-sql.ts";
import { moduleOperations } from "./permissions-model.ts";
import { entityConfig, reportRunFunctions } from "./reports-run.ts";

const EXPORT_FORMATS = ["csv", "json"] as const;

const PANEL_KINDS = [
  "number",
  "table",
  "pivot",
  "bar",
  "line",
  "area",
  "pie",
] as const;

const REPORT_PAYLOAD = [
  "organizationId",
  "id",
  "name",
  "entity",
  "visibility",
] as const;

const DASHBOARD_PAYLOAD = [
  "organizationId",
  "id",
  "name",
  "visibility",
] as const;

const EVENTS: BlockSqlEvents<ReportsEvents> = {
  "report.created": { subject: "reports", payload: REPORT_PAYLOAD },
  "report.updated": { subject: "reports", payload: REPORT_PAYLOAD },
  "report.deleted": { subject: "reports", payload: ["organizationId", "id"] },
  "report_dashboard.created": {
    subject: "report-dashboards",
    payload: DASHBOARD_PAYLOAD,
  },
  "report_dashboard.updated": {
    subject: "report-dashboards",
    payload: DASHBOARD_PAYLOAD,
  },
  "report_dashboard.deleted": {
    subject: "report-dashboards",
    payload: ["organizationId", "id"],
  },
  "report_export.requested": {
    subject: "report-exports",
    payload: ["organizationId", "id", "reportId", "format"],
  },
  "report_export.completed": {
    subject: "report-exports",
    payload: ["organizationId", "id", "reportId", "format", "rowCount"],
  },
  "report_export.failed": {
    subject: "report-exports",
    payload: ["organizationId", "id", "reportId", "format", "error"],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    report: { table: "reports", singular: "report", primary: true },
    report_dashboard: { table: "dashboards", singular: "report_dashboard" },
    report_panel: { table: "panels", singular: "report_panel" },
    report_export: { table: "exports", singular: "report_export" },
  },
  events: EVENTS,
  options: ["entities", "maxRows"],
  tables: {
    reports: {
      name: "reports",
      app: {},
      lifecycle: { tenant: "tenant", user: "owner", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        name: "name",
        description: "description",
        entity: "entity",
        definition: "definition",
        visibility: "visibility",
        owner: "owner_id",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    dashboards: {
      name: "report_dashboards",
      app: {},
      lifecycle: { tenant: "tenant", user: "owner", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        name: "name",
        description: "description",
        visibility: "visibility",
        owner: "owner_id",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    panels: {
      name: "report_panels",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        dashboard: "dashboard_id",
        position: "position",
        kind: "kind",
        title: "title",
        report: "report_id",
        definition: "definition",
        options: "options",
        width: "width",
      },
    },
    exports: {
      name: "report_exports",
      app: {},
      lifecycle: { tenant: "tenant", user: "requestedBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        report: "report_id",
        definition: "definition",
        extraFilter: "extra_filter",
        format: "format",
        status: "status",
        requestedBy: "requested_by",
        rowCount: "row_count",
        filePath: "file_path",
        error: "error",
        createdAt: "created_at",
        finishedAt: "finished_at",
      },
    },
  },
};

const textList = (values: readonly string[]): string =>
  values.map((value) => `'${value}'`).join(", ");

const qualified = (table: string): string =>
  table.includes(".") ? table : `public.${table}`;

/**
 * The entities declared in `options.entities`. An entity over a subject table
 * with `deletedAt` skips soft-deleted rows unless `where` names that column or
 * the entity sets `includeDeleted`.
 */
function declaredEntities(
  ctx: BlockSqlContext,
): readonly (readonly [ReportEntity, Record<string, unknown>])[] {
  return reportEntitiesOf(ctx.option("entities")).map((entity) => {
    const subject = Object.values(ctx.subjects).find(
      (entry) => qualified(entry.table) === qualified(entity.table),
    );

    const deleted = subject?.deletedAt;

    const template =
      subject === undefined ? undefined : templateRowsOf(subject)?.column;

    const where: Record<string, string | number | boolean | null> = {
      ...entity.where,
    };

    if (
      entity.includeDeleted !== true &&
      deleted !== undefined &&
      !Object.hasOwn(where, deleted)
    ) {
      where[deleted] = null;
    }

    if (template !== undefined && !Object.hasOwn(where, template)) {
      where[template] = null;
    }

    return [entity, entityConfig(entity, where)] as const;
  });
}

function maxRowsOf(ctx: BlockSqlContext): number {
  const value = ctx.number("maxRows", 5000);

  if (!Number.isInteger(value) || value < 1 || value > REPORT_MAX_LIMIT) {
    throw new TypeError(
      `blocks.reports.options.maxRows must be a whole number from 1 to ${String(REPORT_MAX_LIMIT)}`,
    );
  }

  return value;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const ops = moduleOperations("reports");
  const read = ctx.permission("read", ops.read);
  const write = ctx.permission("write", ops.write);
  const manage = ctx.permission("manage", ops.manage);
  const exportKey = ctx.permission("export", ops.export);
  const fn = (name: string): string => ctx.fn(name);
  const id = ctx.idType;
  const maxRows = maxRowsOf(ctx);
  const entities = declaredEntities(ctx);

  const reports = ctx.table("reports");
  const dashboards = ctx.table("dashboards");
  const panels = ctx.table("panels");
  const exports = ctx.table("exports");
  const r = (column: string): string => ctx.col("reports", column);
  const d = (column: string): string => ctx.col("dashboards", column);
  const p = (column: string): string => ctx.col("panels", column);
  const x = (column: string): string => ctx.col("exports", column);
  const reportId = sqlString(ctx.resolved.entityNaming.rename("reportId"));
  const extras = ctx.extraColumns("reports", ["fields"]);
  const extra = extraFieldsArg(extras);
  const required = insertExtraColumns(reports, extras, "save_report.fields");

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const mayEdit = (
    alias: string,
    tenant: string,
    ownerColumn: string,
  ): string =>
    `(${SERVICE_CALLER} or coalesce(${alias}.${ownerColumn} = auth.uid(), false) or ${ctx.scope.can(`${alias}.${tenant}`, manage)})`;

  const reportJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${r("id")}, 'organizationId', ${row}.${r("tenant")}, 'name', ${row}.${r("name")}, 'description', ${row}.${r("description")}, 'entity', ${row}.${r("entity")}, 'definition', ${row}.${r("definition")}, 'visibility', ${row}.${r("visibility")}, 'ownerId', ${row}.${r("owner")}, 'createdAt', ${row}.${r("createdAt")}, 'updatedAt', ${row}.${r("updatedAt")}${extraFieldsJson(row, extras)})`;

  const panelJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${p("id")}, 'position', ${row}.${p("position")}, 'kind', ${row}.${p("kind")}, 'title', ${row}.${p("title")}, ${reportId}, ${row}.${p("report")}, 'definition', ${row}.${p("definition")}, 'options', ${row}.${p("options")}, 'width', ${row}.${p("width")})`;

  const dashboardJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${d("id")}, 'organizationId', ${row}.${d("tenant")}, 'name', ${row}.${d("name")}, 'description', ${row}.${d("description")}, 'visibility', ${row}.${d("visibility")}, 'ownerId', ${row}.${d("owner")}, 'createdAt', ${row}.${d("createdAt")}, 'updatedAt', ${row}.${d("updatedAt")}, 'panels', coalesce((select jsonb_agg(${panelJson("y")} order by y.${p("position")}) from ${panels} y where y.${p("dashboard")} = ${row}.${d("id")}), '[]'::jsonb))`;

  const exportJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${x("id")}, 'organizationId', ${row}.${x("tenant")}, ${reportId}, ${row}.${x("report")}, 'format', ${row}.${x("format")}, 'status', ${row}.${x("status")}, 'requestedBy', ${row}.${x("requestedBy")}, 'rowCount', ${row}.${x("rowCount")}, 'filePath', ${row}.${x("filePath")}, 'error', ${row}.${x("error")}, 'createdAt', ${row}.${x("createdAt")}, 'finishedAt', ${row}.${x("finishedAt")})`;

  const readPolicy = (
    logical: string,
    table: string,
    tenant: string,
    visible: string,
  ): string =>
    renderPolicy(
      makePolicy({
        table,
        name: index(logical, "read"),
        command: "select",
        roles: ["authenticated"],
        using: `${ctx.scope.check(tenant, read)} and ${visible}`,
      }),
      { target: table },
    );

  const invalid = (message: string): string =>
    fail("REPORT_INVALID", message, "22023");

  const tables = `
-- Saved report definitions: plain JSON over an entity the app declared, shown
-- to their owner or, when shared, to the whole tenant.
create table if not exists ${reports} (
  ${r("id")} uuid primary key default gen_random_uuid(),
  ${r("tenant")} ${id} not null,
  ${r("name")} text not null check (length(${r("name")}) between 1 and 200),
  ${r("description")} text check (${r("description")} is null or length(${r("description")}) <= 2000),
  ${r("entity")} text not null,
  ${r("definition")} jsonb not null check (jsonb_typeof(${r("definition")}) = 'object' and pg_column_size(${r("definition")}) <= 65536),
  ${r("visibility")} text not null default 'private' check (${r("visibility")} in ('private', 'tenant')),
  ${r("owner")} uuid references auth.users (id) on delete set null,
  ${r("createdAt")} timestamptz not null default now(),
  ${r("updatedAt")} timestamptz not null default now()
);
create index if not exists ${index("reports", "tenant_idx")} on ${reports} (${r("tenant")}, ${r("visibility")}, ${r("name")});
create index if not exists ${index("reports", "owner_idx")} on ${reports} (${r("owner")}) where ${r("owner")} is not null;
${lockTable(reports, { read: true })}
${readPolicy("reports", reports, r("tenant"), `(${r("visibility")} = 'tenant' or ${r("owner")} = (select auth.uid()))`)}

-- A dashboard: a set of panels, each over a saved report or an inline
-- definition.
create table if not exists ${dashboards} (
  ${d("id")} uuid primary key default gen_random_uuid(),
  ${d("tenant")} ${id} not null,
  ${d("name")} text not null check (length(${d("name")}) between 1 and 200),
  ${d("description")} text check (${d("description")} is null or length(${d("description")}) <= 2000),
  ${d("visibility")} text not null default 'private' check (${d("visibility")} in ('private', 'tenant')),
  ${d("owner")} uuid references auth.users (id) on delete set null,
  ${d("createdAt")} timestamptz not null default now(),
  ${d("updatedAt")} timestamptz not null default now()
);
create index if not exists ${index("dashboards", "tenant_idx")} on ${dashboards} (${d("tenant")}, ${d("visibility")}, ${d("name")});
create index if not exists ${index("dashboards", "owner_idx")} on ${dashboards} (${d("owner")}) where ${d("owner")} is not null;
${lockTable(dashboards, { read: true })}
${readPolicy("dashboards", dashboards, d("tenant"), `(${d("visibility")} = 'tenant' or ${d("owner")} = (select auth.uid()))`)}

create table if not exists ${panels} (
  ${p("id")} uuid primary key default gen_random_uuid(),
  ${p("tenant")} ${id} not null,
  ${p("dashboard")} uuid not null references ${dashboards} (${d("id")}) on delete cascade,
  ${p("position")} integer not null check (${p("position")} >= 0),
  ${p("kind")} text not null check (${p("kind")} in (${textList(PANEL_KINDS)})),
  ${p("title")} text not null default '' check (length(${p("title")}) <= 200),
  ${p("report")} uuid references ${reports} (${r("id")}) on delete cascade,
  ${p("definition")} jsonb check (${p("definition")} is null or jsonb_typeof(${p("definition")}) = 'object'),
  ${p("options")} jsonb not null default '{}'::jsonb check (jsonb_typeof(${p("options")}) = 'object'),
  ${p("width")} integer not null default 6 check (${p("width")} between 1 and 12),
  check ((${p("report")} is not null) <> (${p("definition")} is not null)),
  unique (${p("dashboard")}, ${p("position")})
);
create index if not exists ${index("panels", ctx.naming.rename("report_idx"))} on ${panels} (${p("report")}) where ${p("report")} is not null;
${lockTable(panels, { read: true })}
${readPolicy("panels", panels, p("tenant"), `exists (select 1 from ${dashboards} z where z.${d("id")} = ${p("dashboard")})`)}

-- A requested export. A job on the reports_export queue runs the report as
-- the requester and stores the file; file_path is an object path.
create table if not exists ${exports} (
  ${x("id")} uuid primary key default gen_random_uuid(),
  ${x("tenant")} ${id} not null,
  ${x("report")} uuid references ${reports} (${r("id")}) on delete set null,
  ${x("definition")} jsonb not null check (jsonb_typeof(${x("definition")}) = 'object'),
  ${x("extraFilter")} jsonb,
  ${x("format")} text not null check (${x("format")} in (${textList(EXPORT_FORMATS)})),
  ${x("status")} text not null default 'queued' check (${x("status")} in ('queued', 'running', 'done', 'failed')),
  ${x("requestedBy")} uuid references auth.users (id) on delete set null,
  ${x("rowCount")} integer,
  ${x("filePath")} text,
  ${x("error")} text check (${x("error")} is null or length(${x("error")}) <= 2000),
  ${x("createdAt")} timestamptz not null default now(),
  ${x("finishedAt")} timestamptz
);
create index if not exists ${index("exports", "tenant_idx")} on ${exports} (${x("tenant")}, ${x("createdAt")} desc);
create index if not exists ${index("exports", "requester_idx")} on ${exports} (${x("requestedBy")}) where ${x("requestedBy")} is not null;
create index if not exists ${index("exports", ctx.naming.rename("report_idx"))} on ${exports} (${x("report")}) where ${x("report")} is not null;
${lockTable(exports, { read: true })}
${readPolicy("exports", exports, x("tenant"), `${x("requestedBy")} = (select auth.uid())`)}
`;

  const check = (tenant: string, key: string, message: string): string =>
    `if not (${SERVICE_CALLER} or ${ctx.scope.can(tenant, key)}) then
    ${fail("REPORT_FORBIDDEN", message)}
  end if;`;

  // A definition compiles for the tenant, or the save is refused.
  const compiles = (tenant: string, definition: string): string =>
    `perform ${fn("compile_report")}(${definition}, ${tenant}::text, null);`;

  const functions = `
${extra.drop(fn("save_report"), `${id}, text, jsonb, text, text, uuid, timestamptz`)}
create or replace function ${fn("save_report")}(tenant ${id}, name text, definition jsonb, visibility text default 'private', description text default null, report_id uuid default null, expected_version timestamptz default null${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid := save_report.report_id;
  v_inserted boolean := save_report.report_id is null;
  v_row ${reports};
begin
  ${check("save_report.tenant", write, "saving a report needs the reports.write permission")}
  if save_report.visibility is null or save_report.visibility not in ('private', 'tenant') then
    ${invalid("visibility must be private or tenant")}
  end if;
  if save_report.visibility = 'tenant' then
    ${check("save_report.tenant", manage, "sharing a report with the organization needs the reports.manage permission")}
  end if;
  if save_report.name is null or length(save_report.name) not between 1 and 200 then
    ${invalid("a report needs a name of 1 to 200 characters")}
  end if;
  ${compiles("save_report.tenant", "save_report.definition")}
  if v_id is not null then
    ${loadRecord(
      `select * into v_row from ${reports} where ${r("id")} = v_id and ${r("tenant")} = save_report.tenant for update;`,
      fail("REPORT_NOT_FOUND", "no such report", "P0002"),
      `if not ${mayEdit("v_row", r("tenant"), r("owner"))} then
      ${fail("REPORT_FORBIDDEN", "you cannot change this report")}
    end if;`,
      4,
    )}
    -- expected_version is the updatedAt the caller read.
    if save_report.expected_version is not null and v_row.${r("updatedAt")} is distinct from save_report.expected_version then
      ${fail(STALE_WRITE, "the report changed since it was read", STALE_WRITE_SQLSTATE)}
    end if;
    update ${reports} set ${r("name")} = save_report.name, ${r("description")} = save_report.description,
      ${r("entity")} = save_report.definition ->> 'entity', ${r("definition")} = save_report.definition,
      ${r("visibility")} = save_report.visibility, ${r("updatedAt")} = now()
    where ${r("id")} = v_id;
  else
    insert into ${reports} (${r("tenant")}, ${r("name")}, ${r("description")}, ${r("entity")}, ${r("definition")}, ${r("visibility")}, ${r("owner")}${required.columns})
    values (save_report.tenant, save_report.name, save_report.description, save_report.definition ->> 'entity', save_report.definition, save_report.visibility, auth.uid()${required.values})
    returning ${r("id")} into v_id;
  end if;${writeExtraColumns(reports, extras, "save_report.fields", `x.${r("id")} = v_id`)}
  ${createdOrUpdated("v_inserted", (verb) =>
    ctx.record({
      type: `report.${verb}`,
      payload: `jsonb_build_object('organizationId', save_report.tenant, 'id', v_id, 'name', save_report.name, 'entity', save_report.definition ->> 'entity', 'visibility', save_report.visibility)`,
      subject: `'reports/' || v_id::text`,
      tenant: "save_report.tenant",
      audit: false,
    }),
  )}
  select * into v_row from ${reports} where ${r("id")} = v_id;
  return ${reportJson("v_row")};
end;
$$;
${userGrant(`${fn("save_report")}(${id}, text, jsonb, text, text, uuid, timestamptz${extra.type})`)}

create or replace function ${fn("delete_report")}(report_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${reports};
begin
  select * into v_row from ${reports} where ${r("id")} = delete_report.report_id for update;
  if not found or not (${SERVICE_CALLER} or ${ctx.scope.can(`v_row.${r("tenant")}`, read)}) then
    ${fail("REPORT_NOT_FOUND", "no such report", "P0002")}
  end if;
  if not ${mayEdit("v_row", r("tenant"), r("owner"))} then
    ${fail("REPORT_FORBIDDEN", "you cannot delete this report")}
  end if;
  delete from ${reports} where ${r("id")} = v_row.${r("id")};
  ${ctx.record({
    type: "report.deleted",
    payload: `jsonb_build_object('organizationId', v_row.${r("tenant")}, 'id', v_row.${r("id")})`,
    subject: `'reports/' || v_row.${r("id")}::text`,
    tenant: `v_row.${r("tenant")}`,
    audit: false,
  })}
  return true;
end;
$$;
${userGrant(`${fn("delete_report")}(uuid)`)}

-- One report the caller sees, or null. It runs as invoker, so the read policy
-- decides which reports are visible.
create or replace function ${fn("get_report")}(report_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${reportJson("x")} from ${reports} x where x.${r("id")} = get_report.report_id
$$;
${userGrant(`${fn("get_report")}(uuid)`)}

create or replace function ${fn("list_reports")}(tenant ${id}, entity text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${reportJson("x")} order by lower(x.${r("name")}), x.${r("id")}), '[]'::jsonb)
  from ${reports} x
  where x.${r("tenant")} = list_reports.tenant and (list_reports.entity is null or x.${r("entity")} = list_reports.entity)
$$;
${userGrant(`${fn("list_reports")}(${id}, text)`)}

-- Runs a saved report as the caller, with an optional extra filter tree.
create or replace function ${fn("run_saved_report")}(report_id uuid, extra_filter jsonb default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${reports};
begin
  ${loadRecordUnguarded(`select * into v_row from ${reports} x where x.${r("id")} = run_saved_report.report_id;`, fail("REPORT_NOT_FOUND", "no such report", "P0002"), "row security")}
  return ${fn("run_report")}(v_row.${r("tenant")}, v_row.${r("definition")}, run_saved_report.extra_filter);
end;
$$;
${userGrant(`${fn("run_saved_report")}(uuid, jsonb)`)}

-- Saves a dashboard and replaces its panels. panels is a list of { kind,
-- title, reportId or definition, options, width }.
create or replace function ${fn("save_report_dashboard")}(tenant ${id}, name text, panels jsonb default '[]', visibility text default 'private', description text default null, dashboard_id uuid default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid := save_report_dashboard.dashboard_id;
  v_inserted boolean := save_report_dashboard.dashboard_id is null;
  v_row ${dashboards};
  v_panel jsonb;
  v_position integer := 0;
begin
  ${check("save_report_dashboard.tenant", write, "saving a dashboard needs the reports.write permission")}
  if save_report_dashboard.visibility is null or save_report_dashboard.visibility not in ('private', 'tenant') then
    ${invalid("visibility must be private or tenant")}
  end if;
  if save_report_dashboard.visibility = 'tenant' then
    ${check("save_report_dashboard.tenant", manage, "sharing a dashboard with the organization needs the reports.manage permission")}
  end if;
  if save_report_dashboard.name is null or length(save_report_dashboard.name) not between 1 and 200 then
    ${invalid("a dashboard needs a name of 1 to 200 characters")}
  end if;
  if jsonb_typeof(save_report_dashboard.panels) is distinct from 'array' or jsonb_array_length(save_report_dashboard.panels) > 50 then
    ${invalid("panels must be a list of at most 50 panels")}
  end if;
  for v_panel in select e.value from jsonb_array_elements(save_report_dashboard.panels) e loop
    if jsonb_typeof(v_panel) is distinct from 'object' or coalesce(v_panel ->> 'kind', '') not in (${textList(PANEL_KINDS)}) then
      ${invalid(`a panel needs a kind of ${PANEL_KINDS.join(", ")}`)}
    end if;
    if (v_panel ->> ${reportId} is not null) = (v_panel -> 'definition' is not null and jsonb_typeof(v_panel -> 'definition') = 'object') then
      ${invalid("a panel names a saved report or holds a definition, not both and not neither")}
    end if;
    if v_panel ->> ${reportId} is not null and not exists (
      select 1 from ${reports} z where z.${r("id")} = (v_panel ->> ${reportId})::uuid and z.${r("tenant")} = save_report_dashboard.tenant
        and (z.${r("visibility")} = 'tenant' or z.${r("owner")} = auth.uid() or ${SERVICE_CALLER})
    ) then
      ${fail("REPORT_NOT_FOUND", "a panel names a report you cannot see", "P0002")}
    end if;
    if v_panel -> 'definition' is not null and jsonb_typeof(v_panel -> 'definition') = 'object' then
      ${compiles("save_report_dashboard.tenant", "v_panel -> 'definition'")}
    end if;
    if coalesce((v_panel ->> 'width')::integer, 6) not between 1 and 12 then
      ${invalid("a panel's width is 1 to 12")}
    end if;
  end loop;
  if v_id is not null then
    ${loadRecord(
      `select * into v_row from ${dashboards} where ${d("id")} = v_id and ${d("tenant")} = save_report_dashboard.tenant for update;`,
      fail("REPORT_NOT_FOUND", "no such dashboard", "P0002"),
      `if not ${mayEdit("v_row", d("tenant"), d("owner"))} then
      ${fail("REPORT_FORBIDDEN", "you cannot change this dashboard")}
    end if;`,
      4,
    )}
    -- expected_version is the updatedAt the caller read.
    if save_report_dashboard.expected_version is not null and v_row.${d("updatedAt")} is distinct from save_report_dashboard.expected_version then
      ${fail(STALE_WRITE, "the dashboard changed since it was read", STALE_WRITE_SQLSTATE)}
    end if;
    update ${dashboards} set ${d("name")} = save_report_dashboard.name, ${d("description")} = save_report_dashboard.description,
      ${d("visibility")} = save_report_dashboard.visibility, ${d("updatedAt")} = now()
    where ${d("id")} = v_id;
    delete from ${panels} where ${p("dashboard")} = v_id;
  else
    insert into ${dashboards} (${d("tenant")}, ${d("name")}, ${d("description")}, ${d("visibility")}, ${d("owner")})
    values (save_report_dashboard.tenant, save_report_dashboard.name, save_report_dashboard.description, save_report_dashboard.visibility, auth.uid())
    returning ${d("id")} into v_id;
  end if;
  for v_panel in select e.value from jsonb_array_elements(save_report_dashboard.panels) e loop
    insert into ${panels} (${p("tenant")}, ${p("dashboard")}, ${p("position")}, ${p("kind")}, ${p("title")}, ${p("report")}, ${p("definition")}, ${p("options")}, ${p("width")})
    values (save_report_dashboard.tenant, v_id, v_position, v_panel ->> 'kind', coalesce(v_panel ->> 'title', ''), (v_panel ->> ${reportId})::uuid,
      case when jsonb_typeof(v_panel -> 'definition') = 'object' then v_panel -> 'definition' end,
      case when jsonb_typeof(v_panel -> 'options') = 'object' then v_panel -> 'options' else '{}'::jsonb end,
      coalesce((v_panel ->> 'width')::integer, 6));
    v_position := v_position + 1;
  end loop;
  ${createdOrUpdated("v_inserted", (verb) =>
    ctx.record({
      type: `report_dashboard.${verb}`,
      payload: `jsonb_build_object('organizationId', save_report_dashboard.tenant, 'id', v_id, 'name', save_report_dashboard.name, 'visibility', save_report_dashboard.visibility)`,
      subject: `'report-dashboards/' || v_id::text`,
      tenant: "save_report_dashboard.tenant",
      audit: false,
    }),
  )}
  select * into v_row from ${dashboards} where ${d("id")} = v_id;
  return ${dashboardJson("v_row")};
end;
$$;
${userGrant(`${fn("save_report_dashboard")}(${id}, text, jsonb, text, text, uuid, timestamptz)`)}

create or replace function ${fn("delete_report_dashboard")}(dashboard_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${dashboards};
begin
  select * into v_row from ${dashboards} where ${d("id")} = delete_report_dashboard.dashboard_id for update;
  if not found or not (${SERVICE_CALLER} or ${ctx.scope.can(`v_row.${d("tenant")}`, read)}) then
    ${fail("REPORT_NOT_FOUND", "no such dashboard", "P0002")}
  end if;
  if not ${mayEdit("v_row", d("tenant"), d("owner"))} then
    ${fail("REPORT_FORBIDDEN", "you cannot delete this dashboard")}
  end if;
  delete from ${dashboards} where ${d("id")} = v_row.${d("id")};
  ${ctx.record({
    type: "report_dashboard.deleted",
    payload: `jsonb_build_object('organizationId', v_row.${d("tenant")}, 'id', v_row.${d("id")})`,
    subject: `'report-dashboards/' || v_row.${d("id")}::text`,
    tenant: `v_row.${d("tenant")}`,
    audit: false,
  })}
  return true;
end;
$$;
${userGrant(`${fn("delete_report_dashboard")}(uuid)`)}

create or replace function ${fn("get_report_dashboard")}(dashboard_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${dashboardJson("x")} from ${dashboards} x where x.${d("id")} = get_report_dashboard.dashboard_id
$$;
${userGrant(`${fn("get_report_dashboard")}(uuid)`)}

create or replace function ${fn("list_report_dashboards")}(tenant ${id})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${dashboardJson("x")} order by lower(x.${d("name")}), x.${d("id")}), '[]'::jsonb)
  from ${dashboards} x where x.${d("tenant")} = list_report_dashboards.tenant
$$;
${userGrant(`${fn("list_report_dashboards")}(${id})`)}

-- Runs every panel of a dashboard as the caller. extra_filters is an object of
-- entity key to filter tree, applied to the panels over that entity. A panel
-- the caller may not run (a denied entity, a report they cannot see) answers
-- { error } and the others still run.
create or replace function ${fn("run_report_dashboard")}(dashboard_id uuid, extra_filters jsonb default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dash ${dashboards};
  v_panel ${panels};
  v_def jsonb;
  v_out jsonb := '[]'::jsonb;
  v_result jsonb;
  v_hint text;
  v_message text;
begin
  ${loadRecordUnguarded(`select * into v_dash from ${dashboards} x where x.${d("id")} = run_report_dashboard.dashboard_id;`, fail("REPORT_NOT_FOUND", "no such dashboard", "P0002"), "row security")}
  for v_panel in select * from ${panels} y where y.${p("dashboard")} = v_dash.${d("id")} order by y.${p("position")} loop
    v_result := null;
    v_hint := null;
    begin
      v_def := coalesce(v_panel.${p("definition")}, (select z.${r("definition")} from ${reports} z where z.${r("id")} = v_panel.${p("report")}));
      if v_def is null then
        ${fail("REPORT_NOT_FOUND", "the panel's report is gone or hidden from you", "P0002")}
      end if;
      v_result := ${fn("run_report")}(v_dash.${d("tenant")}, v_def, case when jsonb_typeof(run_report_dashboard.extra_filters) = 'object' then run_report_dashboard.extra_filters -> (v_def ->> 'entity') end);
    exception when others then
      get stacked diagnostics v_hint = pg_exception_hint;
      v_message := sqlerrm;
    end;
    v_out := v_out || jsonb_build_array(${panelJson("v_panel")} || case when v_result is not null then jsonb_build_object('result', v_result)
      else jsonb_build_object('error', jsonb_build_object('code', coalesce(v_hint, 'REPORT_ERROR'), 'message', v_message)) end);
  end loop;
  return jsonb_build_object('dashboard', ${dashboardJson("v_dash")} - 'panels', 'panels', v_out);
end;
$$;
${userGrant(`${fn("run_report_dashboard")}(uuid, jsonb)`)}

-- Queues an export of a saved report or of a definition. Needs
-- reports_export. A job on the reports_export queue runs it as the requester.
create or replace function ${fn("request_report_export")}(tenant ${id}, format text default 'csv', report_id uuid default null, definition jsonb default null, extra_filter jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_def jsonb := request_report_export.definition;
  v_row ${exports};
  v_report ${reports};
begin
  ${check("request_report_export.tenant", exportKey, "exporting a report needs the reports.export permission")}
  if request_report_export.format is null or request_report_export.format not in (${textList(EXPORT_FORMATS)}) then
    ${invalid("format must be csv or json")}
  end if;
  if (request_report_export.report_id is null) = (v_def is null) then
    ${invalid("export a saved report or a definition, not both and not neither")}
  end if;
  if request_report_export.report_id is not null then
    ${loadRecordUnguarded(
      `select * into v_report from ${reports} z where z.${r("id")} = request_report_export.report_id and z.${r("tenant")} = request_report_export.tenant
      and (z.${r("visibility")} = 'tenant' or z.${r("owner")} = auth.uid() or ${SERVICE_CALLER});`,
      fail("REPORT_NOT_FOUND", "no such report", "P0002"),
      "own row",
      4,
    )}
    v_def := v_report.${r("definition")};
  end if;
  ${compiles("request_report_export.tenant", "v_def")}
  insert into ${exports} (${x("tenant")}, ${x("report")}, ${x("definition")}, ${x("extraFilter")}, ${x("format")}, ${x("requestedBy")})
  values (request_report_export.tenant, request_report_export.report_id, v_def, request_report_export.extra_filter, request_report_export.format, auth.uid())
  returning * into v_row;
  ${ctx.record({
    type: "report_export.requested",
    payload: `jsonb_build_object('organizationId', v_row.${x("tenant")}, 'id', v_row.${x("id")}, 'reportId', v_row.${x("report")}, 'format', v_row.${x("format")})`,
    subject: `'report-exports/' || v_row.${x("id")}::text`,
    tenant: `v_row.${x("tenant")}`,
    audit: false,
  })}
  ${ctx.enqueue("reports_export", `jsonb_build_object('exportId', v_row.${x("id")})`, `'reports_export:' || v_row.${x("id")}::text`)}
  return ${exportJson("v_row")};
end;
$$;
${userGrant(`${fn("request_report_export")}(${id}, text, uuid, jsonb, jsonb)`)}

create or replace function ${fn("get_report_export")}(export_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${exportJson("x")} from ${exports} x where x.${x("id")} = get_report_export.export_id
$$;
${userGrant(`${fn("get_report_export")}(uuid)`)}

-- Service role: runs a queued export as the user who requested it, with their
-- claims and the authenticated role, so their permissions and policies apply.
-- Answers { id, format, name, result } or marks the export failed.
create or replace function ${fn("run_report_export")}(export_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${exports};
  v_role text := current_user;
  v_claims text := current_setting('request.jwt.claims', true);
  v_result jsonb;
  v_message text;
  v_hint text;
  v_name text;
begin
  ${loadRecordUnguarded(`select * into v_row from ${exports} x where x.${x("id")} = run_report_export.export_id for update;`, fail("REPORT_NOT_FOUND", "no such export", "P0002"), "service caller")}
  if v_row.${x("status")} not in ('queued', 'running') then
    return jsonb_build_object('id', v_row.${x("id")}, 'status', v_row.${x("status")});
  end if;
  update ${exports} set ${x("status")} = 'running' where ${x("id")} = v_row.${x("id")};
  begin
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_row.${x("requestedBy")}, 'role', 'authenticated', 'aud', 'authenticated')::text, true);
    set local role authenticated;
    v_result := ${fn("run_report")}(v_row.${x("tenant")}, v_row.${x("definition")} || jsonb_build_object('limit', ${String(maxRows)}), v_row.${x("extraFilter")});
    execute format('set local role %I', v_role);
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    v_message := sqlerrm;
    execute format('set local role %I', v_role);
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  end;
  if v_result is null then
    return ${fn("fail_report_export")}(v_row.${x("id")}, coalesce(v_hint || ': ', '') || coalesce(v_message, 'the report returned nothing'));
  end if;
  select z.${r("name")} into v_name from ${reports} z where z.${r("id")} = v_row.${x("report")};
  return jsonb_build_object('id', v_row.${x("id")}, 'format', v_row.${x("format")}, 'name', coalesce(v_name, 'report'), 'result', v_result);
end;
$$;
${serviceGrant(`${fn("run_report_export")}(uuid)`)}

create or replace function ${fn("complete_report_export")}(export_id uuid, file_path text, row_count integer)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${exports};
begin
  ${requireTouched(
    `update ${exports} x set ${x("status")} = 'done', ${x("filePath")} = complete_report_export.file_path,
    ${x("rowCount")} = complete_report_export.row_count, ${x("finishedAt")} = now(), ${x("error")} = null
  where x.${x("id")} = complete_report_export.export_id and x.${x("status")} = 'running'
  returning * into v_row;`,
    fail("REPORT_NOT_FOUND", "no running export has this id", "P0002"),
  )}
  ${ctx.record({
    type: "report_export.completed",
    payload: `jsonb_build_object('organizationId', v_row.${x("tenant")}, 'id', v_row.${x("id")}, 'reportId', v_row.${x("report")}, 'format', v_row.${x("format")}, 'rowCount', v_row.${x("rowCount")})`,
    subject: `'report-exports/' || v_row.${x("id")}::text`,
    tenant: `v_row.${x("tenant")}`,
    audit: false,
  })}
  return ${exportJson("v_row")};
end;
$$;
${serviceGrant(`${fn("complete_report_export")}(uuid, text, integer)`)}

create or replace function ${fn("fail_report_export")}(export_id uuid, message text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${exports};
begin
  ${requireTouched(
    `update ${exports} x set ${x("status")} = 'failed', ${x("error")} = left(coalesce(fail_report_export.message, 'failed'), 2000), ${x("finishedAt")} = now()
  where x.${x("id")} = fail_report_export.export_id and x.${x("status")} in ('queued', 'running')
  returning * into v_row;`,
    fail("REPORT_NOT_FOUND", "no open export has this id", "P0002"),
  )}
  ${ctx.record({
    type: "report_export.failed",
    payload: `jsonb_build_object('organizationId', v_row.${x("tenant")}, 'id', v_row.${x("id")}, 'reportId', v_row.${x("report")}, 'format', v_row.${x("format")}, 'error', v_row.${x("error")})`,
    subject: `'report-exports/' || v_row.${x("id")}::text`,
    tenant: `v_row.${x("tenant")}`,
    audit: false,
  })}
  return ${exportJson("v_row")};
end;
$$;
${serviceGrant(`${fn("fail_report_export")}(uuid, text)`)}

-- The declared entities and their columns, for pickers.
create or replace function ${fn("report_entities")}()
returns jsonb
language sql
immutable
set search_path = ''
as $$ select ${reportEntitiesJson(entities)} $$;
${userGrant(`${fn("report_entities")}()`)}
`;

  return `${schemaPreamble(ctx)}
${tables}
${reportRunFunctions(ctx, entities, maxRows)}${functions}`;
}

function reportEntitiesJson(
  entities: readonly (readonly [ReportEntity, Record<string, unknown>])[],
): string {
  const json = entities.map(([entity, cfg]) => ({
    key: entity.key,
    label: entity.label ?? null,
    permission: entity.permission ?? null,
    columns: cfg["columns"],
  }));

  return `'${JSON.stringify(json).replaceAll("'", "''")}'::jsonb`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(
    ctx.extraColumns("reports", ["fields"]),
  ).contract;

  return [
    { name: "run_report", args: ["{id}", "jsonb", "jsonb"], returns: "jsonb" },
    {
      name: "compile_report",
      args: ["jsonb", "text", "jsonb"],
      returns: "jsonb",
    },
    { name: "check_report_definition", args: ["jsonb"], returns: "jsonb" },
    {
      name: "save_report",
      args: [
        "{id}",
        "text",
        "jsonb",
        "text",
        "text",
        "uuid",
        "timestamptz",
        ...extra,
      ],
      returns: "jsonb",
    },
    { name: "delete_report", args: ["uuid"], returns: "boolean" },
    { name: "get_report", args: ["uuid"], returns: "jsonb" },
    { name: "list_reports", args: ["{id}", "text"], returns: "jsonb" },
    { name: "run_saved_report", args: ["uuid", "jsonb"], returns: "jsonb" },
    {
      name: "save_report_dashboard",
      args: ["{id}", "text", "jsonb", "text", "text", "uuid", "timestamptz"],
      returns: "jsonb",
    },
    { name: "delete_report_dashboard", args: ["uuid"], returns: "boolean" },
    { name: "get_report_dashboard", args: ["uuid"], returns: "jsonb" },
    { name: "list_report_dashboards", args: ["{id}"], returns: "jsonb" },
    { name: "run_report_dashboard", args: ["uuid", "jsonb"], returns: "jsonb" },
    {
      name: "request_report_export",
      args: ["{id}", "text", "uuid", "jsonb", "jsonb"],
      returns: "jsonb",
    },
    { name: "get_report_export", args: ["uuid"], returns: "jsonb" },
    { name: "run_report_export", args: ["uuid"], returns: "jsonb" },
    {
      name: "complete_report_export",
      args: ["uuid", "text", "integer"],
      returns: "jsonb",
    },
    { name: "fail_report_export", args: ["uuid", "text"], returns: "jsonb" },
    { name: "report_entities", args: [], returns: "jsonb" },
  ];
}

export const REPORTS: BlockSqlDefinition = {
  name: "reports",
  scopes: ["tenant"],
  title: "Reports",
  description:
    "Report definitions as plain JSON over declared entities (filter tree, row and column groupings with date buckets, measures, sort, limit), compiled to SQL that runs with the caller's row level security, pivots, dashboards of number cards and charts, and exports through the queue that run as the requester.",
  requires: ["memberships", "permissions"],
  integrates: ["queue", "outbox", "audit"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  build,
};
