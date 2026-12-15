import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { userGrant } from "../shared.ts";
import { accountingSql } from "./accounting-shared.ts";
import { lockModuleTable } from "./over-app.ts";

/**
 * The import report table: one row per automatic posting run, with what was
 * posted and what was skipped (each skip with its reason code).
 */
export function importReportTables(ctx: BlockSqlContext): string {
  const reports = ctx.table("importReports");
  const n = (column: string): string => ctx.col("importReports", column);
  const tableName = ctx.tableName("importReports").name;

  return `
-- One automatic posting run of imported transactions. posted holds
-- { transactionId, entryId, ruleId } and skipped holds
-- { transactionId, reason, detail }. A report is never changed.
create table if not exists ${reports} (
  ${n("id")} uuid primary key default gen_random_uuid(),
  ${n("tenant")} ${ctx.idType} not null,
  ${n("reportDate")} date not null,
  ${n("source")} text not null check (length(${n("source")}) between 1 and 50),
  ${n("posted")} jsonb not null default '[]'::jsonb check (jsonb_typeof(${n("posted")}) = 'array'),
  ${n("skipped")} jsonb not null default '[]'::jsonb check (jsonb_typeof(${n("skipped")}) = 'array'),
  ${n("createdBy")} uuid,
  ${n("createdAt")} timestamptz not null default now()
);
create index if not exists ${sqlIdent(`${tableName}_tenant_date_idx`)} on ${reports} (${n("tenant")}, ${n("reportDate")} desc);
${lockModuleTable(ctx, "importReports", { read: true })}
${renderPolicy(
  makePolicy({
    table: reports,
    name: sqlIdent(`${tableName}_read`),
    command: "select",
    roles: ["authenticated"],
    using: ctx.scope.check(n("tenant"), accountingSql(ctx).read),
  }),
  { target: reports },
)}
`;
}

/**
 * Saves and lists import reports, and tells which source ids already have an
 * entry so a second run books nothing twice.
 */
export function importReportFunctions(ctx: BlockSqlContext): string {
  const reports = ctx.table("importReports");
  const entries = ctx.table("entries");
  const n = (column: string): string => ctx.col("importReports", column);
  const e = (column: string): string => ctx.col("entries", column);
  const fn = (value: string): string => ctx.fn(value);
  const idType = ctx.idType;
  const sql = accountingSql(ctx);

  const json = (row: string): string =>
    `jsonb_build_object('id', ${row}.${n("id")}, 'organizationId', ${row}.${n("tenant")}, 'reportDate', ${row}.${n("reportDate")}, 'source', ${row}.${n("source")}, 'posted', ${row}.${n("posted")}, 'skipped', ${row}.${n("skipped")}, 'createdBy', ${row}.${n("createdBy")}, 'createdAt', ${row}.${n("createdAt")})`;

  return `
-- Saves the report of one run. posted and skipped are arrays; a report with
-- neither is refused, since a run that saw no transactions has nothing to
-- report.
create or replace function ${fn("save_accounting_import_report")}(tenant ${idType}, report_date date, source text, posted jsonb default '[]'::jsonb, skipped jsonb default '[]'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${reports}%rowtype;
begin
  if not ${sql.allowed("save_accounting_import_report.tenant", sql.post)} then
    ${sql.forbidden("ACCOUNTING_IMPORT_REPORT", "not allowed to post accounting entries")}
  end if;
  if save_accounting_import_report.report_date is null or nullif(trim(save_accounting_import_report.source), '') is null or length(trim(save_accounting_import_report.source)) > 50 then
    ${sql.invalid("ACCOUNTING_IMPORT_REPORT", "a report needs a date and a source of at most 50 characters")}
  end if;
  if jsonb_typeof(coalesce(save_accounting_import_report.posted, 'null'::jsonb)) <> 'array' or jsonb_typeof(coalesce(save_accounting_import_report.skipped, 'null'::jsonb)) <> 'array' then
    ${sql.invalid("ACCOUNTING_IMPORT_REPORT", "posted and skipped are arrays")}
  end if;
  if jsonb_array_length(save_accounting_import_report.posted) + jsonb_array_length(save_accounting_import_report.skipped) = 0 then
    ${sql.invalid("ACCOUNTING_IMPORT_REPORT", "a report lists at least one transaction")}
  end if;
  insert into ${reports} (${n("tenant")}, ${n("reportDate")}, ${n("source")}, ${n("posted")}, ${n("skipped")}, ${n("createdBy")})
  values (save_accounting_import_report.tenant, save_accounting_import_report.report_date, trim(save_accounting_import_report.source),
    save_accounting_import_report.posted, save_accounting_import_report.skipped, (select auth.uid()))
  returning * into v_row;
  return ${json("v_row")};
end;
$$;
${userGrant(`${fn("save_accounting_import_report")}(${idType}, date, text, jsonb, jsonb)`)}

-- The reports of a date range (default every report), the latest first.
create or replace function ${fn("list_accounting_import_reports")}(tenant ${idType}, since date default null, until date default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not ${sql.allowed("list_accounting_import_reports.tenant", sql.read)} then
    ${sql.forbidden("ACCOUNTING_IMPORT_REPORT", "not allowed to read accounting")}
  end if;
  return (
    select coalesce(jsonb_agg(${json("x")} order by x.${n("reportDate")} desc, x.${n("createdAt")} desc), '[]'::jsonb)
    from ${reports} x
    where x.${n("tenant")} = list_accounting_import_reports.tenant
      and (list_accounting_import_reports.since is null or x.${n("reportDate")} >= list_accounting_import_reports.since)
      and (list_accounting_import_reports.until is null or x.${n("reportDate")} <= list_accounting_import_reports.until)
  );
end;
$$;
${userGrant(`${fn("list_accounting_import_reports")}(${idType}, date, date)`)}

-- Which of the source ids already have an entry of this source type, whatever
-- its status. A reversed entry counts: undoing a booking is a decision a rule
-- run must not take back.
create or replace function ${fn("accounting_imported_sources")}(tenant ${idType}, source_type text, source_ids jsonb)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not ${sql.allowed("accounting_imported_sources.tenant", sql.read)} then
    ${sql.forbidden("ACCOUNTING_IMPORT_REPORT", "not allowed to read accounting")}
  end if;
  if accounting_imported_sources.source_ids is null or jsonb_typeof(accounting_imported_sources.source_ids) <> 'array' then
    ${sql.invalid("ACCOUNTING_IMPORT_REPORT", "source_ids is an array of ids")}
  end if;
  return (
    select coalesce(jsonb_agg(distinct y.${e("sourceId")}), '[]'::jsonb)
    from ${entries} y
    where y.${e("tenant")} = accounting_imported_sources.tenant
      and y.${e("sourceType")} = accounting_imported_sources.source_type
      and y.${e("sourceId")} in (select value from jsonb_array_elements_text(accounting_imported_sources.source_ids))
  );
end;
$$;
${userGrant(`${fn("accounting_imported_sources")}(${idType}, text, jsonb)`)}
`;
}
