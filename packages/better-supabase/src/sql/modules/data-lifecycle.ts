import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  SERVICE_CALLER,
  schemaPreamble,
  revokeTable,
  lockTable,
  fail,
  raise,
} from "../shared.ts";
import { anonymizeSql } from "./data-lifecycle-anonymize.ts";
import { asText, lifecycleJson } from "./data-lifecycle-app.ts";
import { autoTablesOf, autoTablesSql } from "./data-lifecycle-auto-tables.ts";
import {
  COLUMNS_CONTRACT,
  exportColumnsSql,
} from "./data-lifecycle-columns.ts";
import {
  CREDENTIALS_CONTRACT,
  credentialsSql,
  refuseHeldTenant,
} from "./data-lifecycle-credentials.ts";
import { DSAR_CONTRACT, DSAR_TABLES, dsarSql } from "./data-lifecycle-dsar.ts";
import {
  entries,
  bucketOf,
  tenantRowOf,
  disabling,
} from "./data-lifecycle-entries.ts";
import { DATA_LIFECYCLE_EVENTS } from "./data-lifecycle-events.ts";
import {
  FISCAL_CONTRACT,
  FISCAL_TABLES,
  fiscalSql,
} from "./data-lifecycle-fiscal.ts";
import { LIMITS_CONTRACT, limitsSql } from "./data-lifecycle-limits.ts";
import {
  RECORD_RETENTION_CONTRACT,
  RECORD_RETENTION_TABLES,
  recordRetentionSql,
} from "./data-lifecycle-records.ts";
import { exportRequiresSql } from "./data-lifecycle-requires.ts";
import {
  RESTORE_CONTRACT,
  restoreSql,
  restoreTargets,
} from "./data-lifecycle-restore.ts";
import {
  RETENTION_CONTRACT,
  RETENTION_TABLES,
  retentionSql,
} from "./data-lifecycle-retention.ts";
import { omitPatternOf, withOmitPattern } from "./data-lifecycle-secrets.ts";
import {
  recordColumnsSql,
  subjectExportRows,
  subjectExportSql,
  subjectExportTables,
  subjectExportsOn,
} from "./data-lifecycle-subject.ts";
import { moduleOperations } from "./permissions-model.ts";

const NAMES: BlockSqlNames = {
  events: DATA_LIFECYCLE_EVENTS,
  options: [
    "bucket",
    "grace",
    "exportTtl",
    "tables",
    "autoTables",
    "tenantRow",
    "anonymize",
    "omitPattern",
    "restoreExclude",
    "fiscalYearEnd",
    "exportRequires",
    "recordRetention",
  ],
  hooks: ["on_organization_purge"],
  tables: {
    exports: {
      name: "data_exports",
      columns: {
        id: "id",
        subject: "subject",
        user: "user_id",
        tenant: "tenant_id",
        status: "status",
        bucket: "bucket",
        files: "files",
        error: "error",
        requestedBy: "requested_by",
        requestedAt: "requested_at",
        completedAt: "completed_at",
        expiresAt: "expires_at",
        subjectType: "subject_type",
        subjectId: "subject_id",
        format: "format",
      },
      app: {},
      optional: ["error", "subjectType", "subjectId", "format"],
      typed: ["status", "subject"],
    },
    contents: {
      name: "data_export_contents",
      columns: { export: "export_id", parts: "parts" },
      app: {},
    },
    deletions: {
      name: "organization_deletions",
      columns: {
        tenant: "tenant_id",
        requestedBy: "requested_by",
        requestedAt: "requested_at",
        purgeAfter: "purge_at",
        cancelledAt: "cancelled_at",
        purgedAt: "purged_at",
        previouslyDisabled: "previously_disabled",
        disabledAt: "disabled_at",
      },
      app: {},
      optional: ["requestedBy", "requestedAt", "disabledAt"],
    },
    ...RETENTION_TABLES,
    ...RECORD_RETENTION_TABLES,
    ...DSAR_TABLES,
    ...FISCAL_TABLES,
  },
};

function build(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const id = ctx.idType;
  const e = ctx.table("exports");
  const d = ctx.table("deletions");
  const ce = (logical: string): string => ctx.col("exports", logical);
  const cd = (logical: string): string => ctx.col("deletions", logical);
  const fn = (name: string): string => ctx.fn(name);
  const permissions = moduleOperations("data-lifecycle");

  const exportJson = (row: string, whole?: string): string =>
    lifecycleJson(ctx, "exports", row, whole);

  const deletionJson = (row: string, whole?: string): string =>
    lifecycleJson(ctx, "deletions", row, whole);

  const errored = ctx.has("exports", "error");

  const requested = (logical: string): boolean => ctx.has("deletions", logical);

  const subjectOf = (row: string): string =>
    asText(ctx, "exports", `${row}.${ce("subject")}`);

  const can = (tenant: string, action: keyof typeof permissions): string =>
    ctx.can("tenant", tenant, ctx.permission(action, permissions[action]));

  const bucket = sqlString(bucketOf(ctx));
  const grace = ctx.text("grace", "30 days");
  const exportTtl = ctx.text("exportTtl", "7 days");
  const tenant = ctx.of("memberships");
  const m = tenant.table("memberships");
  const mTenant = tenant.col("memberships", "tenant");
  const mUser = tenant.col("memberships", "user");

  const ownerRole = sqlString(
    ctx.installed("organizations")
      ? ctx.of("organizations").text("ownerRole", "owner")
      : "owner",
  );

  const disable = disabling(ctx);
  const list = entries(ctx);

  const values = list
    .map(
      (entry) =>
        `(${sqlString(entry.subject)}, ${sqlString(entry.name)}, ${sqlString(entry.table)}, ${sqlString(entry.column)}, ${String(entry.purge)}, ${entry.omit.length === 0 ? "'{}'::text[]" : `array[${entry.omit.map(sqlString).join(", ")}]::text[]`}, ${String(entry.export)})`,
    )
    .join(",\n    ");

  const auto = autoTablesOf(ctx);

  const explicitBody =
    list.length === 0
      ? "select null::text, null::text, null::text, null::text, null::boolean, null::text[], null::boolean where false"
      : `select * from (values\n    ${values}\n  ) as t(subject, name, tbl, col, purge, omit, exported)`;

  const autoBody = auto ? autoTablesSql(auto, list) : "";

  const listedBody = autoBody
    ? `${explicitBody}\n  union all${autoBody}`
    : explicitBody;

  const omitPattern = omitPatternOf(ctx);

  const tablesBody =
    omitPattern === undefined
      ? listedBody
      : withOmitPattern(listedBody, omitPattern);

  const records = subjectExportsOn(ctx);

  const recordKeys = records
    ? `, 'subjectType', v_row.${ce("subjectType")}, 'subjectId', v_row.${ce("subjectId")}`
    : ", 'subjectType', null::text, 'subjectId', null::text";

  const exportEvent = (type: string, extra = "", retried = false): string =>
    ctx.record({
      type,
      ...(retried
        ? {
            key: `${sqlString(`${type}:`)} || v_row.${ce("id")}::text || ':' || v_row.${ce("completedAt")}::text`,
          }
        : {}),
      payload: `jsonb_build_object('exportId', v_row.${ce("id")}, 'subject', v_row.${ce("subject")}, 'organizationId', v_row.${ce("tenant")}::text, 'userId', v_row.${ce("user")}, 'requestedBy', v_row.${ce("requestedBy")}${recordKeys}${extra})`,
      subject: `'data-exports/' || v_row.${ce("id")}::text`,
      tenant: `v_row.${ce("tenant")}`,
      audit: {
        category: "data",
        targetType: "data_export",
        recordId: `v_row.${ce("id")}::text`,
      },
    });

  // The tenant is gone once the purge ends, so the event carries no tenant
  // partition; organizationId stays in the payload.
  const purgedEvent = ctx.record({
    type: "organization.purged",
    payload: `jsonb_build_object('organizationId', v_row.${cd("tenant")}::text, 'userId', null::uuid, 'purgeAfter', v_row.${cd("purgeAfter")})`,
    subject: `'organizations/' || v_row.${cd("tenant")}::text`,
    tenant: "null",
    key: `'organization.purged:' || v_row.${cd("tenant")}::text`,
    audit: {
      category: "data",
      targetType: "organization",
      recordId: `v_row.${cd("tenant")}::text`,
    },
  });

  const deletionEvent = (type: string, actor: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', v_row.${cd("tenant")}::text, 'userId', ${actor}, 'purgeAfter', v_row.${cd("purgeAfter")})`,
      subject: `'organizations/' || v_row.${cd("tenant")}::text`,
      tenant: `v_row.${cd("tenant")}`,
      audit: {
        category: "data",
        targetType: "organization",
        recordId: `v_row.${cd("tenant")}::text`,
      },
    });

  // With the disabledAt column the request keeps the value it wrote, and a
  // cancel clears the tenant only while it still holds that value, so a
  // suspension written during the grace period stays.
  const stamped = disable !== undefined && requested("disabledAt");

  const disableSql = disable
    ? `select ${disable.column} is not null into v_disabled from ${disable.table} where ${disable.key} = request_organization_deletion.tenant;
  update ${disable.table} set ${disable.column} = coalesce(${disable.column}, now()) where ${disable.key} = request_organization_deletion.tenant${
    stamped
      ? `
  returning ${disable.column} into v_disabled_at`
      : ""
  };`
    : "v_disabled := false;";

  const enableSql = disable
    ? `if not v_row.${cd("previouslyDisabled")} then
    update ${disable.table} set ${disable.column} = null where ${disable.key} = cancel_organization_deletion.tenant${
      stamped
        ? `
      and (v_row.${cd("disabledAt")} is null or ${disable.column} = v_row.${cd("disabledAt")})`
        : ""
    };
  end if;`
    : "";

  const tenantRow = tenantRowOf(ctx);

  const recordColumns = recordColumnsSql(ctx);

  const contents = records ? ctx.table("contents") : "";

  const requires = exportRequiresSql(
    ctx,
    {
      subject: subjectOf,
      tenant: ce("tenant"),
      requestedBy: ce("requestedBy"),
    },
    layout.declaredTables,
  );

  const readable = (row: string): string =>
    requires === undefined ? "" : ` and not ${requires.blocked(row, "t.name")}`;

  const claimedTables = records
    ? `case when v_row.${ce("subject")}::text = 'record' then ${subjectExportTables(ctx, "v_row")} else (
    select coalesce(jsonb_agg(t.name order by t.name), '[]'::jsonb)
    from ${fn("data_lifecycle_tables")}() t
    where t.subject = ${subjectOf("v_row")} and t.exported and to_regclass(t.tbl) is not null${readable("v_row")}
  ) end`
    : `(
    select coalesce(jsonb_agg(t.name order by t.name), '[]'::jsonb)
    from ${fn("data_lifecycle_tables")}() t
    where t.subject = ${subjectOf("v_row")} and t.exported and to_regclass(t.tbl) is not null${readable("v_row")}
  )`;

  const forgetContents = records
    ? `delete from ${contents} c where c.${ctx.col("contents", "export")} = v_row.${ce("id")};\n  `
    : "";

  // The tenant row goes last, after every table that references it.
  const organizationRow = tenantRow
    ? `begin
    delete from ${tenantRow.table} where ${tenantRow.key} = purge_organization.tenant;
  exception when foreign_key_violation or restrict_violation then
    raise exception 'Rows still reference the organization: %', sqlerrm
      using errcode = '23503', hint = 'ORGANIZATION_PURGE_BLOCKED';
  end;`
    : "";

  const skipTables = [
    `to_regclass(t.tbl) <> to_regclass(${sqlString(d)})`,
    ...(tenantRow
      ? [
          `to_regclass(t.tbl) is distinct from to_regclass(${sqlString(tenantRow.table)})`,
        ]
      : []),
  ].join(" and ");

  const platformKey = ctx.permissionKey("deletePlatform", "");

  const platform =
    platformKey === ""
      ? ""
      : `\n    and not ${ctx.scope.platform(sqlString(platformKey))}`;

  // An access module in custom mode may lack member_can_while_deleting; the
  // tenant module then resolves the owner's role name instead.
  const cancelKey = ctx.permission("cancelDelete", permissions.cancelDelete);

  const allowed =
    ctx.of("permissions").mode === "custom"
      ? `coalesce(${ctx.of("memberships").fn("organization_member_role")}(cancel_organization_deletion.tenant, auth.uid()) = ${ownerRole}, false)`
      : `coalesce(better_supabase.member_can_while_deleting(auth.uid(), cancel_organization_deletion.tenant, ${cancelKey}), false)`;

  return `${schemaPreamble(ctx)}
-- Exports of a user's or an organization's data, written by the app's
-- export job as one NDJSON file per table under {id}/ in the ${bucketOf(ctx)} bucket.
create table if not exists ${e} (
  ${ce("id")} uuid primary key default gen_random_uuid(),
  ${ce("subject")} text not null,
  ${ce("user")} uuid references auth.users (id) on delete cascade,
  ${ce("tenant")} ${id},
  ${ce("status")} text not null default 'pending' check (${ce("status")} in ('pending', 'running', 'ready', 'failed')),
  ${ce("bucket")} text not null default ${bucket},
  ${ce("files")} text[] not null default '{}',
${errored ? `  ${ce("error")} text,\n` : ""}  ${ce("requestedBy")} uuid references auth.users (id) on delete set null default auth.uid(),
  ${ce("requestedAt")} timestamptz not null default now(),
  ${ce("completedAt")} timestamptz,
  ${ce("expiresAt")} timestamptz
);
${recordColumns}create unique index if not exists data_exports_open_user_idx on ${e} (${ce("user")}) where ${ce("status")} in ('pending', 'running') and ${ce("subject")} = 'user';
create unique index if not exists data_exports_open_tenant_idx on ${e} (${ce("tenant")}) where ${ce("status")} in ('pending', 'running') and ${ce("subject")} = 'organization';
create index if not exists data_exports_requested_by_idx on ${e} (${ce("requestedBy")});
create index if not exists data_exports_user_idx on ${e} (${ce("user")}) where ${ce("user")} is not null;
alter table ${e} enable row level security;
${revokeTable(e)}
grant select on ${e} to authenticated;
grant all on ${e} to service_role;
${renderPolicy(makePolicy({ table: e, name: "data_exports_read", command: "select", roles: ["authenticated"], using: `${ce("requestedBy")} = (select auth.uid()) or ${ctx.scope.check(ce("tenant"), ctx.permission("export", permissions.export))}` }), { target: e })}

-- Organizations waiting for their purge. Requesting disables the tenant
-- through the access contract; cancelling enables it again unless it was
-- disabled before.
create table if not exists ${d} (
  ${cd("tenant")} ${id} primary key,
${requested("requestedBy") ? `  ${cd("requestedBy")} uuid references auth.users (id) on delete set null default auth.uid(),\n` : ""}${requested("requestedAt") ? `  ${cd("requestedAt")} timestamptz not null default now(),\n` : ""}  ${cd("purgeAfter")} timestamptz not null,
  ${cd("cancelledAt")} timestamptz,
  ${cd("purgedAt")} timestamptz,
  ${cd("previouslyDisabled")} boolean not null default false${
    requested("disabledAt")
      ? `,
  ${cd("disabledAt")} timestamptz`
      : ""
  }
);${
    ctx.owns("deletions") && requested("disabledAt")
      ? `
alter table ${d} add column if not exists ${cd("disabledAt")} timestamptz;`
      : ""
  }
create index if not exists ${ctx.naming.rename("organization_deletions_due_idx")} on ${d} (${cd("purgeAfter")}) where ${cd("cancelledAt")} is null and ${cd("purgedAt")} is null;
${requested("requestedBy") ? `create index if not exists ${ctx.naming.rename("organization_deletions_requested_by_idx")} on ${d} (${cd("requestedBy")}) where ${cd("requestedBy")} is not null;\n` : ""}${ctx.owns("deletions") ? "" : `create unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("deletions").name}_tenant_key`)} on ${d} (${cd("tenant")});\n`}${lockTable(d)}

${retentionSql(ctx)}
${limitsSql(ctx)}
${fiscalSql(ctx)}
${dsarSql(ctx)}

${restoreSql(ctx)}

-- What an export reads and the purge clears: subject, display name,
-- quoted table, column and whether the purge deletes it.
drop function if exists ${fn("data_lifecycle_tables")}();
create or replace function ${fn("data_lifecycle_tables")}()
returns table (subject text, name text, tbl text, col text, purge boolean, omit text[], exported boolean)
language sql
${auto || omitPattern !== undefined ? "stable" : "immutable"}
set search_path = ''
as $$
  ${tablesBody}
$$;

${credentialsSql(ctx)}

create or replace function ${fn("data_export_object_allowed")}(path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  -- Files sit under <export id>/, so the primary key finds the one export.
  select exists (
    select 1 from ${e} x
    where x.${ce("id")} = case when split_part(path, '/', 1) ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then split_part(path, '/', 1)::uuid end
      and x.${ce("bucket")} = ${bucket}
      and x.${ce("status")} = 'ready'
      and (x.${ce("expiresAt")} is null or x.${ce("expiresAt")} > now())
      and path = any (x.${ce("files")})
      and (x.${ce("requestedBy")} = auth.uid() or (x.${ce("tenant")} is not null and ${can(`x.${ce("tenant")}`, "export")}))
  )
$$;
revoke execute on function ${fn("data_export_object_allowed")}(text) from public, anon;
grant execute on function ${fn("data_export_object_allowed")}(text) to authenticated, service_role;

${renderPolicy(makePolicy({ table: "storage.objects", name: sqlIdent("bsb_data_exports_select"), command: "select", roles: ["authenticated"], using: `bucket_id = ${bucket} and ${fn("data_export_object_allowed")}(name)` }), { target: "storage.objects" })}

-- The caller's own data (subject 'user') or a tenant's (needs the export
-- permission). An open export for the same subject is returned instead
-- of a second one.
create or replace function ${fn("request_data_export")}(subject text default 'user', tenant ${id} default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${e};
begin
  if auth.uid() is null then
    ${fail("DATA_EXPORT_FORBIDDEN", "Sign in to export data")}
  end if;
  if request_data_export.subject = 'organization' then
    if request_data_export.tenant is null or not ${can("request_data_export.tenant", "export")} then
      ${fail("DATA_EXPORT_FORBIDDEN", "You may not export this organization's data")}
    end if;
    select * into v_row from ${e} x where x.${ce("tenant")} = request_data_export.tenant and x.${ce("subject")} = 'organization' and x.${ce("status")} in ('pending', 'running');
    if v_row.${ce("id")} is null then
      insert into ${e} (${ce("subject")}, ${ce("tenant")}) values ('organization', request_data_export.tenant) returning * into v_row;
      ${exportEvent("data_export.requested")}
    end if;
  elsif request_data_export.subject = 'user' then
    select * into v_row from ${e} x where x.${ce("user")} = auth.uid() and x.${ce("subject")} = 'user' and x.${ce("status")} in ('pending', 'running');
    if v_row.${ce("id")} is null then
      insert into ${e} (${ce("subject")}, ${ce("user")}) values ('user', auth.uid()) returning * into v_row;
      ${exportEvent("data_export.requested")}
    end if;
  else
    ${fail("DATA_EXPORT_SUBJECT", "subject must be user or organization", "22023")}
  end if;
  return ${exportJson("v_row")};
end;
$$;
${subjectExportSql(ctx, { exportJson, requestedEvent: exportEvent("data_export.requested"), can: (tenant) => can(tenant, "export") })}
create or replace function ${fn("list_data_exports")}(tenant ${id} default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${exportJson("x", "x.*")} order by x.${ce("requestedAt")} desc, x.${ce("id")}), '[]'::jsonb)
  from ${e} x
  where case when list_data_exports.tenant is null
    then (x.${ce("subject")} = 'user' and x.${ce("user")} = auth.uid())${records ? ` or (x.${ce("subject")} = 'record' and x.${ce("tenant")} is null and x.${ce("requestedBy")} = auth.uid())` : ""}
    else x.${ce("tenant")} = list_data_exports.tenant
  end
$$;

create or replace function ${fn("get_data_export")}(id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${exportJson("x", "x.*")} from ${e} x where x.${ce("id")} = get_data_export.id
$$;

-- Starts a pending (or failed) export and returns it with the tables to
-- read (service role).
create or replace function ${fn("claim_data_export")}(id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row ${e};
begin
  if not (${SERVICE_CALLER}) then
    ${fail("DATA_EXPORT_FORBIDDEN", "Only the service role runs exports")}
  end if;
  update ${e} x set ${ce("status")} = 'running'${errored ? `, ${ce("error")} = null` : ""}
  where x.${ce("id")} = claim_data_export.id and x.${ce("status")} in ('pending', 'failed')
  returning * into v_row;
  if v_row.${ce("id")} is null then
    return null;
  end if;
  return ${exportJson("v_row")} || jsonb_build_object('tables', ${claimedTables}${requires === undefined ? "" : `, 'skipped', ${requires.skipped("v_row", `${fn("data_lifecycle_tables")}()`)}`});
end;
$$;

-- A page of the subject's rows in one table, after the ctid \`after\`
-- (service role): { rows, after }, with after null on the last page.
create or replace function ${fn("data_export_rows")}(id uuid, table_name text, after text default null, page_size integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row ${e};
  v_table record;
  v_type text;
  v_rows jsonb;
  v_after text;${records ? "\n  v_offset integer;" : ""}
begin
  if not (${SERVICE_CALLER}) then
    ${fail("DATA_EXPORT_FORBIDDEN", "Only the service role runs exports")}
  end if;
  select * into v_row from ${e} x where x.${ce("id")} = data_export_rows.id and x.${ce("status")} = 'running';
  if v_row.${ce("id")} is null then
    ${fail("DATA_EXPORT_NOT_FOUND", "No running export has this id", "P0002")}
  end if;
  ${subjectExportRows(ctx)}select * into v_table from ${fn("data_lifecycle_tables")}() t
  where t.subject = ${subjectOf("v_row")} and t.name = data_export_rows.table_name and t.exported;
  if v_table.tbl is null or to_regclass(v_table.tbl) is null then
    ${raise("The export has no table %", "22023", "DATA_EXPORT_TABLE", "data_export_rows.table_name")}
  end if;${requires === undefined ? "" : requires.refuse("v_row", "v_table.name")}
  select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
  from pg_catalog.pg_attribute a
  where a.attrelid = to_regclass(v_table.tbl) and a.attname = v_table.col and not a.attisdropped;
  execute format(
    'select coalesce(jsonb_agg((to_jsonb(p.*) - ''_ctid'') - $4::text[] order by p._ctid), ''[]''::jsonb), max(p._ctid)::text, count(*)
     from (select t.ctid as _ctid, t.* from %s t where t.%I = $1::%s and ($2::tid is null or t.ctid > $2::tid) order by t.ctid limit $3) p',
    v_table.tbl, v_table.col, v_type
  ) into v_rows, v_after
  using case when v_row.${ce("subject")} = 'user' then v_row.${ce("user")}::text else v_row.${ce("tenant")}::text end,
    data_export_rows.after, greatest(1, least(data_export_rows.page_size, 10000)), coalesce(v_table.omit, '{}');
  return jsonb_build_object(
    'rows', v_rows,
    'after', case when jsonb_array_length(v_rows) < greatest(1, least(data_export_rows.page_size, 10000)) then null else v_after end
  );
end;
$$;

${exportColumnsSql(ctx, subjectOf)}

create or replace function ${fn("complete_data_export")}(id uuid, files text[])
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row ${e};
begin
  if not (${SERVICE_CALLER}) then
    ${fail("DATA_EXPORT_FORBIDDEN", "Only the service role runs exports")}
  end if;
  update ${e} x set ${ce("status")} = 'ready', ${ce("files")} = complete_data_export.files,
    ${ce("completedAt")} = now(), ${ce("expiresAt")} = now() + ${sqlString(exportTtl)}::interval
  where x.${ce("id")} = complete_data_export.id and x.${ce("status")} = 'running'
  returning * into v_row;
  if v_row.${ce("id")} is null then
    ${fail("DATA_EXPORT_NOT_FOUND", "No running export has this id", "P0002")}
  end if;
  ${forgetContents}${exportEvent("data_export.completed", `, 'files', to_jsonb(v_row.${ce("files")}), 'expiresAt', v_row.${ce("expiresAt")}`, true)}
  return ${exportJson("v_row")};
end;
$$;

create or replace function ${fn("fail_data_export")}(id uuid, error text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row ${e};
begin
  if not (${SERVICE_CALLER}) then
    ${fail("DATA_EXPORT_FORBIDDEN", "Only the service role runs exports")}
  end if;
  update ${e} x set ${ce("status")} = 'failed', ${errored ? `${ce("error")} = fail_data_export.error, ` : ""}${ce("completedAt")} = now()
  where x.${ce("id")} = fail_data_export.id and x.${ce("status")} = 'running'
  returning * into v_row;
  if v_row.${ce("id")} is null then
    return null;
  end if;
  ${exportEvent("data_export.failed", `, 'error', ${errored ? `v_row.${ce("error")}` : "fail_data_export.error"}`, true)}
  return ${exportJson("v_row")};
end;
$$;

-- Schedules the purge after the grace period and disables the tenant.
-- Needs the delete permission; requesting again moves the purge date.
create or replace function ${fn("request_organization_deletion")}(tenant ${id}, grace interval default ${sqlString(grace)}::interval)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${d};
  v_disabled boolean;${stamped ? "\n  v_disabled_at timestamptz;" : ""}
begin
  if not (${SERVICE_CALLER}) and not ${can("request_organization_deletion.tenant", "delete")}${platform} then
    ${fail("ORGANIZATION_DELETION_FORBIDDEN", "You may not delete this organization")}
  end if;
  if request_organization_deletion.grace < interval '0' then
    ${fail("ORGANIZATION_DELETION_GRACE", "grace must not be negative", "22023")}
  end if;
  if exists (select 1 from ${d} x where x.${cd("tenant")} = request_organization_deletion.tenant and x.${cd("purgedAt")} is not null) then
    ${fail("ORGANIZATION_PURGED", "The organization was already purged", "P0002")}
  end if;
  ${disableSql}
  insert into ${d} as x (${cd("tenant")}, ${requested("requestedBy") ? `${cd("requestedBy")}, ` : ""}${cd("purgeAfter")}, ${cd("previouslyDisabled")}${stamped ? `, ${cd("disabledAt")}` : ""})
  values (request_organization_deletion.tenant, ${requested("requestedBy") ? "auth.uid(), " : ""}now() + request_organization_deletion.grace, coalesce(v_disabled, false)${stamped ? ", v_disabled_at" : ""})
  on conflict (${cd("tenant")}) do update set
${requested("requestedBy") ? `    ${cd("requestedBy")} = excluded.${cd("requestedBy")},\n` : ""}${requested("requestedAt") ? `    ${cd("requestedAt")} = now(),\n` : ""}    ${cd("purgeAfter")} = excluded.${cd("purgeAfter")},
    ${cd("previouslyDisabled")} = case when x.${cd("cancelledAt")} is null then x.${cd("previouslyDisabled")} else excluded.${cd("previouslyDisabled")} end,${
      stamped
        ? `
    ${cd("disabledAt")} = case when x.${cd("cancelledAt")} is null then x.${cd("disabledAt")} else excluded.${cd("disabledAt")} end,`
        : ""
    }
    ${cd("cancelledAt")} = null
  returning * into v_row;
  ${deletionEvent("organization.deletion_requested", "auth.uid()")}
  return ${deletionJson("v_row")};
end;
$$;

-- The requester, a member holding the cancelDelete permission or the service
-- role cancels a pending purge. The tenant is disabled meanwhile, so this
-- asks member_can_while_deleting, which skips the disabled-tenant check.
create or replace function ${fn("cancel_organization_deletion")}(tenant ${id})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${d};
begin
  select * into v_row from ${d} x
  where x.${cd("tenant")} = cancel_organization_deletion.tenant and x.${cd("cancelledAt")} is null and x.${cd("purgedAt")} is null
  for update;
  if v_row.${cd("tenant")} is null then
    return null;
  end if;
  if not (${SERVICE_CALLER} or ${requested("requestedBy") ? `coalesce(v_row.${cd("requestedBy")} = auth.uid(), false) or ` : ""}${allowed})${platform} then
    ${fail("ORGANIZATION_DELETION_FORBIDDEN", "You may not cancel this deletion")}
  end if;
  update ${d} x set ${cd("cancelledAt")} = now()
  where x.${cd("tenant")} = v_row.${cd("tenant")}
  returning * into v_row;
  ${enableSql}
  ${deletionEvent("organization.deletion_cancelled", "auth.uid()")}
  return ${deletionJson("v_row")};
end;
$$;

-- The pending deletion, for the organization's members.
create or replace function ${fn("organization_deletion")}(tenant ${id})
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select ${deletionJson("x", "x.*")} from ${d} x
  where x.${cd("tenant")} = organization_deletion.tenant
    and x.${cd("cancelledAt")} is null
    and (${SERVICE_CALLER} or exists (select 1 from ${m} mm where mm.${mTenant} = organization_deletion.tenant and mm.${mUser} = auth.uid()))
$$;

-- The pending deletions of several organizations in one call, for their
-- members. A list page reads every organization the caller belongs to without
-- one round trip per organization. At most 1000 organizations per call. It runs
-- as the caller and asks organization_deletion for each one, which keeps that
-- function's membership check.
create or replace function ${fn("organization_deletions_of")}(tenants ${id}[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(x.deletion), '[]'::jsonb)
  from unnest(organization_deletions_of.tenants[1:1000]) as t(tenant)
  cross join lateral (select ${fn("organization_deletion")}(t.tenant) as deletion) x
  where x.deletion is not null
$$;

create or replace function ${fn("due_organization_deletions")}(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${deletionJson("x", "x.*")} order by x.${cd("purgeAfter")}), '[]'::jsonb)
  from (
    select * from ${d} y
    where y.${cd("purgeAfter")} <= now() and y.${cd("cancelledAt")} is null and y.${cd("purgedAt")} is null
    order by y.${cd("purgeAfter")}
    limit greatest(1, least(due_organization_deletions.max_rows, 1000))
  ) x
$$;

-- Deletes a due organization's rows (service role): the app's
-- on_organization_purge(tenant) hook first, then each purged table, then
-- the organization. Returns { organizationId, deleted: { table: rows } }.
create or replace function ${fn("purge_organization")}(tenant ${id})
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row ${d};
  v_table record;
  v_type text;
  v_count bigint;
  v_deleted jsonb := '{}'::jsonb;
  v_pending text[];
  v_left text[];
  v_name text;
  v_pass integer;
begin
  if not (${SERVICE_CALLER}) then
    ${fail("ORGANIZATION_DELETION_FORBIDDEN", "Only the service role purges organizations")}
  end if;
  select * into v_row from ${d} x
  where x.${cd("tenant")} = purge_organization.tenant and x.${cd("cancelledAt")} is null and x.${cd("purgedAt")} is null
  for update;
  if v_row.${cd("tenant")} is null or v_row.${cd("purgeAfter")} > now() then
    ${fail("ORGANIZATION_DELETION_NOT_DUE", "No due deletion for this organization", "P0002")}
  end if;
  ${refuseHeldTenant(ctx, "purge_organization.tenant")}
  -- Held fiscal rows move to the archive before anything is deleted.
  perform ${fn("archive_fiscal_rows")}(purge_organization.tenant::text);
  ${ctx.hook("on_organization_purge", [[id, "purge_organization.tenant"]])}
  -- Tables go in reverse order; a table whose rows another table still
  -- references (a restricting foreign key) waits for a later pass.
  v_pending := array(
    select t.name from ${fn("data_lifecycle_tables")}() t
    where t.subject = 'organization' and t.purge and to_regclass(t.tbl) is not null
      and ${skipTables}
    order by (row_number() over ()) desc
  );
  perform set_config('better_supabase.purge_tenant', purge_organization.tenant::text, true);
  for v_pass in 1..10 loop
    exit when cardinality(v_pending) = 0;
    v_left := '{}';
    foreach v_name in array v_pending loop
      select * into v_table from ${fn("data_lifecycle_tables")}() t
      where t.subject = 'organization' and t.name = v_name;
      select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
      from pg_catalog.pg_attribute a
      where a.attrelid = to_regclass(v_table.tbl) and a.attname = v_table.col and not a.attisdropped;
      begin
        execute format('delete from %s t where t.%I = $1::%s', v_table.tbl, v_table.col, v_type)
          using purge_organization.tenant::text;
        get diagnostics v_count = row_count;
        v_deleted := v_deleted || jsonb_build_object(v_name, coalesce((v_deleted ->> v_name)::bigint, 0) + v_count);
      exception when foreign_key_violation or restrict_violation or check_violation then
        -- Another table's rows still point here (or a set null action breaks
        -- a check on them): try again after the other tables.
        v_left := v_left || v_name;
      end;
    end loop;
    if v_left = v_pending then
      raise exception 'Rows in % still have references the purge does not delete', array_to_string(v_left, ', ')
        using errcode = '23503', hint = 'ORGANIZATION_PURGE_BLOCKED';
    end if;
    v_pending := v_left;
  end loop;
  perform set_config('better_supabase.purge_tenant', '', true);
  update ${d} x set ${cd("purgedAt")} = now() where x.${cd("tenant")} = v_row.${cd("tenant")} returning * into v_row;
  ${organizationRow}
  ${purgedEvent}
  return jsonb_build_object('organizationId', v_row.${cd("tenant")}::text, 'deleted', v_deleted);
end;
$$;

-- Exports past expires_at, oldest first, with their files, for the purger to
-- remove from Storage before forget_data_exports drops the rows.
create or replace function ${fn("expired_data_exports")}(max_rows integer default 100)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x.${ce("id")}, 'bucket', x.${ce("bucket")}, 'files', to_jsonb(x.${ce("files")})) order by x.${ce("expiresAt")}), '[]'::jsonb)
  from (
    select * from ${e} y
    where y.${ce("expiresAt")} < now()
    order by y.${ce("expiresAt")}
    limit greatest(1, least(coalesce(max_rows, 100), 1000))
  ) x
$$;

-- Deletes the export rows (their files are already gone); returns how many.
create or replace function ${fn("forget_data_exports")}(ids uuid[])
returns integer
language sql
security definer
set search_path = ''
as $$
  with removed as (
    delete from ${e} x where x.${ce("id")} = any (forget_data_exports.ids) and x.${ce("expiresAt")} < now() returning 1
  )
  select count(*)::integer from removed
$$;

revoke execute on function ${fn("expired_data_exports")}(integer) from public, anon, authenticated;
revoke execute on function ${fn("forget_data_exports")}(uuid[]) from public, anon, authenticated;
grant execute on function ${fn("expired_data_exports")}(integer) to service_role;
${anonymizeSql(ctx)}
grant execute on function ${fn("forget_data_exports")}(uuid[]) to service_role;
revoke execute on function ${fn("data_lifecycle_tables")}() from public, anon, authenticated;
revoke execute on function ${fn("request_data_export")}(text, ${id}) from public, anon;
revoke execute on function ${fn("list_data_exports")}(${id}) from public, anon;
revoke execute on function ${fn("get_data_export")}(uuid) from public, anon;
revoke execute on function ${fn("claim_data_export")}(uuid) from public, anon, authenticated;
revoke execute on function ${fn("data_export_rows")}(uuid, text, text, integer) from public, anon, authenticated;
revoke execute on function ${fn("complete_data_export")}(uuid, text[]) from public, anon, authenticated;
revoke execute on function ${fn("fail_data_export")}(uuid, text) from public, anon, authenticated;
revoke execute on function ${fn("request_organization_deletion")}(${id}, interval) from public, anon;
revoke execute on function ${fn("cancel_organization_deletion")}(${id}) from public, anon;
revoke execute on function ${fn("organization_deletion")}(${id}) from public, anon;
revoke execute on function ${fn("organization_deletions_of")}(${id}[]) from public, anon;
revoke execute on function ${fn("due_organization_deletions")}(integer) from public, anon, authenticated;
revoke execute on function ${fn("purge_organization")}(${id}) from public, anon, authenticated;
grant execute on function ${fn("data_lifecycle_tables")}() to service_role;
grant execute on function ${fn("request_data_export")}(text, ${id}) to authenticated, service_role;
grant execute on function ${fn("list_data_exports")}(${id}) to authenticated, service_role;
grant execute on function ${fn("get_data_export")}(uuid) to authenticated, service_role;
grant execute on function ${fn("claim_data_export")}(uuid) to service_role;
grant execute on function ${fn("data_export_rows")}(uuid, text, text, integer) to service_role;
grant execute on function ${fn("complete_data_export")}(uuid, text[]) to service_role;
grant execute on function ${fn("fail_data_export")}(uuid, text) to service_role;
grant execute on function ${fn("request_organization_deletion")}(${id}, interval) to authenticated, service_role;
grant execute on function ${fn("cancel_organization_deletion")}(${id}) to authenticated, service_role;
grant execute on function ${fn("organization_deletion")}(${id}) to authenticated, service_role;
grant execute on function ${fn("organization_deletions_of")}(${id}[]) to authenticated, service_role;
grant execute on function ${fn("due_organization_deletions")}(integer) to service_role;
grant execute on function ${fn("purge_organization")}(${id}) to service_role;
${recordRetentionSql(ctx)}`;
}

function data(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const bucket = sqlString(bucketOf(ctx));

  return `insert into storage.buckets (id, name, public)
values (${bucket}, ${bucket}, false)
on conflict (id) do nothing;`;
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    { name: "data_lifecycle_tables", args: [], returns: "record" },
    ...CREDENTIALS_CONTRACT,
    { name: "data_export_object_allowed", args: ["text"], returns: "boolean" },
    { name: "request_data_export", args: ["text", "{id}"], returns: "jsonb" },
    {
      name: "request_subject_export",
      args: ["text", "text", "text"],
      returns: "jsonb",
    },
    { name: "list_data_exports", args: ["{id}"], returns: "jsonb" },
    { name: "get_data_export", args: ["uuid"], returns: "jsonb" },
    { name: "claim_data_export", args: ["uuid"], returns: "jsonb" },
    {
      name: "data_export_rows",
      args: ["uuid", "text", "text", "integer"],
      returns: "jsonb",
    },
    ...COLUMNS_CONTRACT,
    {
      name: "complete_data_export",
      args: ["uuid", "text[]"],
      returns: "jsonb",
    },
    { name: "fail_data_export", args: ["uuid", "text"], returns: "jsonb" },
    {
      name: "request_organization_deletion",
      args: ["{id}", "interval"],
      returns: "jsonb",
    },
    { name: "cancel_organization_deletion", args: ["{id}"], returns: "jsonb" },
    { name: "expired_data_exports", args: ["integer"], returns: "jsonb" },
    { name: "forget_data_exports", args: ["uuid[]"], returns: "integer" },
    { name: "organization_deletion", args: ["{id}"], returns: "jsonb" },
    { name: "due_organization_deletions", args: ["integer"], returns: "jsonb" },
    { name: "purge_organization", args: ["{id}"], returns: "jsonb" },
    { name: "anonymize_due", args: ["integer"], returns: "jsonb" },
    ...RESTORE_CONTRACT,
    ...RETENTION_CONTRACT,
    ...LIMITS_CONTRACT,
    ...FISCAL_CONTRACT,
    ...DSAR_CONTRACT,
    ...RECORD_RETENTION_CONTRACT,
  ];
}

export const DATA_LIFECYCLE: BlockSqlDefinition = {
  internal: ["data_export_object_allowed", "fiscal_stamp"],
  name: "data-lifecycle",
  scopes: ["tenant"],
  title: "Data lifecycle",
  description:
    "Data exports per user or organization from every installed module's tables and the app's, written to a private bucket by the app's export job, and organization deletion with a grace period that disables the tenant before a purge job deletes its rows.",
  requires: ["memberships", "permissions"],
  integrates: ["*"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 11,
  upgrades: [
    {
      from: 9,
      description:
        "Adds retention bound to a record type: options.recordRetention, the retention_log evidence table and apply_record_retention",
      sql: () => "",
    },
    {
      from: 10,
      description:
        "Adds data_export_columns, which describes the columns and keys of an export's tables for its metadata files",
      sql: () => "",
    },
  ],
  names: NAMES,
  contract,
  contributes: { imports: (own) => restoreTargets(own) },
  build,
  data,
};
