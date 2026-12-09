import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlTableSpec,
} from "../context.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { SERVICE_CALLER, fail, lockTable, revokeTable } from "../shared.ts";
import { lifecycleJson } from "./data-lifecycle-app.ts";

/**
 * The retention kind a legal hold names to freeze fiscal rows too: an active
 * hold on `fiscal` (or on every kind) leaves them untouched in an erasure.
 */
export const FISCAL_KIND = "fiscal";

/** Years a fiscal row is kept after the end of its fiscal year. */
const FISCAL_YEARS = 7;

/** Years for an organization flagged `extended` (real estate, OSS supplies). */
const FISCAL_YEARS_EXTENDED = 10;

export const FISCAL_TABLES: Readonly<Record<string, BlockSqlTableSpec>> = {
  fiscalSettings: {
    name: "fiscal_retention_settings",
    columns: {
      tenant: "tenant_id",
      extended: "extended",
      updatedAt: "updated_at",
    },
    lifecycle: { tenant: "tenant", export: false },
    app: {},
  },
  fiscalRetained: {
    name: "fiscal_retained",
    columns: {
      tenant: "tenant_id",
      table: "table_name",
      rowKey: "row_key",
      retainUntil: "retain_until",
      stampedAt: "stamped_at",
    },
    lifecycle: { tenant: "tenant", export: false },
    app: {},
  },
  // Not purged and not exported: the archive outlives its organization.
  fiscalArchive: {
    name: "fiscal_archive",
    lifecycle: { tenant: "tenant", purge: false, export: false },
    columns: {
      id: "id",
      tenant: "tenant_id",
      table: "table_name",
      rowKey: "row_key",
      row: "row_data",
      retainUntil: "retain_until",
      archivedAt: "archived_at",
    },
    app: {},
  },
};

export const FISCAL_CONTRACT: readonly BlockSqlContractFunction[] = [
  { name: "fiscal_retain_until", args: ["text", "date"], returns: "date" },
  { name: "set_fiscal_retention", args: ["{id}", "boolean"], returns: "jsonb" },
  { name: "get_fiscal_retention", args: ["{id}"], returns: "jsonb" },
  { name: "fiscal_stamp", args: ["text"], returns: "jsonb" },
  { name: "stamp_fiscal_retention", args: ["text"], returns: "jsonb" },
  { name: "archive_fiscal_rows", args: ["text"], returns: "jsonb" },
  {
    name: "list_fiscal_archive",
    args: ["text", "text", "uuid", "integer"],
    returns: "jsonb",
  },
  { name: "purge_fiscal_archive", args: ["integer"], returns: "jsonb" },
];

/** One table whose rows a fiscal rule keeps. */
export interface FiscalEntry {
  /** `schema.table`, unquoted, for keys and the archive. */
  readonly name: string;
  readonly table: string;
  readonly tenant: string;
  readonly key: string;
  /** The date the fiscal year counts from, as a `date` expression on `x`. */
  readonly date: string;
  /** The condition that holds a row, on `x`. */
  readonly held: string;
  /** The `from` join: empty for a root table, else a parent join for stamps. */
  readonly parent: string;
  /** The conditions that match a person, on `x`; empty when none. */
  readonly subjects: readonly { readonly type: string; readonly id: string }[];
  /** Quoted columns an erasure sets to null. */
  readonly personal: readonly string[];
}

/**
 * The tables the installed modules declare under `lifecycle.fiscal`, with the
 * SQL that finds a held row and its date. A table the module does not create,
 * or one without its tenant or date column, is left out.
 */
export function fiscalEntries(ctx: BlockSqlContext): readonly FiscalEntry[] {
  const list: FiscalEntry[] = [];

  for (const module of ctx.installedModules) {
    const of = ctx.of(module);

    for (const [logical, spec] of Object.entries(of.names.tables)) {
      const fiscal = spec.lifecycle?.fiscal;
      const tenant = spec.lifecycle?.tenant;

      if (
        fiscal === undefined ||
        tenant === undefined ||
        !of.hasTable(logical) ||
        !of.has(logical, tenant)
      ) {
        continue;
      }

      const { schema, name } = of.tableName(logical);
      const key = of.col(logical, "id");
      let date: string;
      let held: string;
      let parent = "";

      if (fiscal.parent === undefined) {
        const from = fiscal.from;
        const when = fiscal.when ?? from;

        if (
          from === undefined ||
          when === undefined ||
          !of.has(logical, from) ||
          !of.has(logical, when)
        ) {
          continue;
        }

        const only = fiscal.only;

        if (only !== undefined && !of.has(logical, only.column)) {
          continue;
        }

        date = `x.${of.col(logical, from)}::date`;

        held = `x.${of.col(logical, when)} is not null${
          only === undefined
            ? ""
            : ` and x.${of.col(logical, only.column)}::text like ${sqlString(only.like)}`
        }`;
      } else {
        const up = fiscal.parent;
        const upFiscal = of.names.tables[up.table]?.lifecycle?.fiscal;

        if (
          upFiscal?.from === undefined ||
          !of.hasTable(up.table) ||
          !of.has(logical, up.column)
        ) {
          continue;
        }

        const when = upFiscal.when ?? upFiscal.from;

        const upOnly = upFiscal.only;

        if (
          !of.has(up.table, upFiscal.from) ||
          !of.has(up.table, when) ||
          (upOnly !== undefined && !of.has(up.table, upOnly.column))
        ) {
          continue;
        }

        parent = `join ${of.table(up.table)} p on p.${of.col(up.table, "id")} = x.${of.col(logical, up.column)}`;
        date = `p.${of.col(up.table, upFiscal.from)}::date`;

        held = `p.${of.col(up.table, when)} is not null${
          upOnly === undefined
            ? ""
            : ` and p.${of.col(up.table, upOnly.column)}::text like ${sqlString(upOnly.like)}`
        }`;
      }

      list.push({
        name: `${schema}.${name}`,
        table: of.table(logical),
        tenant: of.col(logical, tenant),
        key,
        date,
        held,
        parent,
        subjects: (fiscal.subjects ?? [])
          .filter(
            (pair) => of.has(logical, pair.type) && of.has(logical, pair.id),
          )
          .map((pair) => ({
            type: of.col(logical, pair.type),
            id: of.col(logical, pair.id),
          })),
        personal: (fiscal.personal ?? [])
          .filter((column) => of.has(logical, column))
          .map((column) => of.col(logical, column)),
      });
    }
  }

  return list;
}

/**
 * Fiscal retention (ADR 1327): which rows the installed modules must keep, for
 * how long, and the archive an organization purge leaves behind.
 */
export function fiscalSql(ctx: BlockSqlContext): string {
  const id = ctx.idType;
  const s = ctx.table("fiscalSettings");
  const r = ctx.table("fiscalRetained");
  const a = ctx.table("fiscalArchive");
  const cs = (logical: string): string => ctx.col("fiscalSettings", logical);
  const cr = (logical: string): string => ctx.col("fiscalRetained", logical);
  const ca = (logical: string): string => ctx.col("fiscalArchive", logical);
  const fn = (name: string): string => ctx.fn(name);
  const entries = fiscalEntries(ctx);
  const month = Math.trunc(ctx.number("fiscalYearEnd", 12));

  if (month < 1 || month > 12) {
    throw new TypeError(
      "blocks.data-lifecycle.options.fiscalYearEnd must be a month from 1 to 12",
    );
  }

  const platformKey = ctx.permissionKey("deletePlatform", "");

  const staffRead =
    platformKey === ""
      ? ""
      : `\n${renderPolicy(makePolicy({ table: a, name: "fiscal_archive_read", command: "select", roles: ["authenticated"], using: ctx.scope.platform(sqlString(platformKey)) }), { target: a })}`;

  const stamps = entries.map(
    (entry) => `
  insert into ${r} as r (${cr("tenant")}, ${cr("table")}, ${cr("rowKey")}, ${cr("retainUntil")})
  select x.${entry.tenant}::text::${id}, ${sqlString(entry.name)}, x.${entry.key}::text, ${fn("fiscal_retain_until")}(x.${entry.tenant}::text, ${entry.date})
  from ${entry.table} x ${entry.parent}
  where (fiscal_stamp.tenant is null or x.${entry.tenant}::text = fiscal_stamp.tenant)
    and ${entry.held}
  on conflict (${cr("table")}, ${cr("rowKey")}) do update set
    ${cr("retainUntil")} = greatest(r.${cr("retainUntil")}, excluded.${cr("retainUntil")}),
    ${cr("stampedAt")} = now()
  where r.${cr("retainUntil")} is distinct from greatest(r.${cr("retainUntil")}, excluded.${cr("retainUntil")});
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object(${sqlString(entry.name)}, v_count);`,
  );

  const archives = entries.map(
    (entry) => `
  insert into ${a} (${ca("tenant")}, ${ca("table")}, ${ca("rowKey")}, ${ca("row")}, ${ca("retainUntil")})
  select x.${entry.tenant}::text::${id}, ${sqlString(entry.name)}, x.${entry.key}::text, to_jsonb(x.*), k.${cr("retainUntil")}
  from ${entry.table} x ${entry.parent}
  join ${r} k on k.${cr("table")} = ${sqlString(entry.name)} and k.${cr("rowKey")} = x.${entry.key}::text
  where x.${entry.tenant}::text = archive_fiscal_rows.tenant and ${entry.held}
  on conflict (${ca("table")}, ${ca("rowKey")}) do nothing;
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object(${sqlString(entry.name)}, v_count);`,
  );

  return `-- Fiscal retention: how long each organization keeps its invoices, entries
-- and payments, counted from the end of their fiscal year. extended is the
-- 10-year flag (real estate, OSS supplies); the default is ${String(FISCAL_YEARS)} years.
create table if not exists ${s} (
  ${cs("tenant")} ${id} primary key,
  ${cs("extended")} boolean not null default false,
  ${cs("updatedAt")} timestamptz not null default now()
);
${ctx.owns("fiscalSettings") ? "" : `create unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("fiscalSettings").name}_tenant_key`)} on ${s} (${cs("tenant")});\n`}${lockTable(s)}

-- The date until which each held row must stay, by table and row key. An
-- authorization layer compares retain_until with the clock before it lets a
-- caller delete the row. stamp_fiscal_retention keeps it current and only ever
-- extends it.
create table if not exists ${r} (
  ${cr("tenant")} ${id} not null,
  ${cr("table")} text not null,
  ${cr("rowKey")} text not null,
  ${cr("retainUntil")} date not null,
  ${cr("stampedAt")} timestamptz not null default now(),
  primary key (${cr("table")}, ${cr("rowKey")})
);
create index if not exists ${ctx.naming.rename("fiscal_retained_tenant_idx")} on ${r} (${cr("tenant")});
${ctx.owns("fiscalRetained") ? "" : `create unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("fiscalRetained").name}_row_key`)} on ${r} (${cr("table")}, ${cr("rowKey")});\n`}${lockTable(r)}

-- The held rows of a purged organization, kept as JSON until retain_until.
-- Only the service role and platform staff read it.
create table if not exists ${a} (
  ${ca("id")} uuid primary key default gen_random_uuid(),
  ${ca("tenant")} ${id} not null,
  ${ca("table")} text not null,
  ${ca("rowKey")} text not null,
  ${ca("row")} jsonb not null,
  ${ca("retainUntil")} date not null,
  ${ca("archivedAt")} timestamptz not null default now(),
  unique (${ca("table")}, ${ca("rowKey")})
);
create index if not exists ${ctx.naming.rename("fiscal_archive_tenant_idx")} on ${a} (${ca("tenant")}, ${ca("id")});
create index if not exists ${ctx.naming.rename("fiscal_archive_retain_idx")} on ${a} (${ca("retainUntil")});
${ctx.owns("fiscalArchive") ? "" : `create unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("fiscalArchive").name}_row_key`)} on ${a} (${ca("table")}, ${ca("rowKey")});\n`}alter table ${a} enable row level security;
${revokeTable(a)}
grant select on ${a} to authenticated;
grant all on ${a} to service_role;${staffRead}

-- The last day a row dated on_date must be kept: the end of its fiscal year
-- (the month fiscalYearEnd closes it) plus the organization's retention years.
create or replace function ${fn("fiscal_retain_until")}(tenant text, on_date date)
returns date
language sql
stable
security invoker
set search_path = ''
as $$
  select (
    make_date(
      extract(year from fiscal_retain_until.on_date)::integer
        + case when extract(month from fiscal_retain_until.on_date) > ${String(month)} then 1 else 0 end,
      ${String(month)}, 1
    ) + interval '1 month - 1 day'
    + make_interval(years => case when exists (
      select 1 from ${s} x where x.${cs("tenant")}::text = fiscal_retain_until.tenant and x.${cs("extended")}
    ) then ${String(FISCAL_YEARS_EXTENDED)} else ${String(FISCAL_YEARS)} end)
  )::date
$$;

-- Sets the 10-year flag for an organization (service role). Restamping extends
-- the rows already held; it never shortens a period.
create or replace function ${fn("set_fiscal_retention")}(tenant ${id}, extended boolean)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row ${s};
begin
  if not (${SERVICE_CALLER}) then
    ${fail("LIFECYCLE_FISCAL_FORBIDDEN", "Only the service role sets fiscal retention")}
  end if;
  insert into ${s} as x (${cs("tenant")}, ${cs("extended")})
  values (set_fiscal_retention.tenant, set_fiscal_retention.extended)
  on conflict (${cs("tenant")}) do update set ${cs("extended")} = excluded.${cs("extended")}, ${cs("updatedAt")} = now()
  returning * into v_row;
  perform ${fn("fiscal_stamp")}(set_fiscal_retention.tenant::text);
  return ${lifecycleJson(ctx, "fiscalSettings", "v_row")};
end;
$$;

-- An organization's fiscal retention: the flag, the years, the rows held and
-- archived, and the last day any of them must be kept.
create or replace function ${fn("get_fiscal_retention")}(tenant ${id})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'extended', coalesce((select x.${cs("extended")} from ${s} x where x.${cs("tenant")} = get_fiscal_retention.tenant), false),
    'years', case when coalesce((select x.${cs("extended")} from ${s} x where x.${cs("tenant")} = get_fiscal_retention.tenant), false) then ${String(FISCAL_YEARS_EXTENDED)} else ${String(FISCAL_YEARS)} end,
    'held', (select count(*) from ${r} k where k.${cr("tenant")} = get_fiscal_retention.tenant),
    'archived', (select count(*) from ${a} k where k.${ca("tenant")} = get_fiscal_retention.tenant),
    'retainUntil', (select max(m) from (
      select max(k.${cr("retainUntil")}) as m from ${r} k where k.${cr("tenant")} = get_fiscal_retention.tenant
      union all
      select max(k.${ca("retainUntil")}) from ${a} k where k.${ca("tenant")} = get_fiscal_retention.tenant
    ) u)
  )
$$;

-- Stamps retain_until on every held row of the tenant (every tenant when null),
-- in every table the modules declare. No caller check: only erase_data_subject
-- and the service-role functions below run it.
create or replace function ${fn("fiscal_stamp")}(tenant text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare${
    entries.length === 0
      ? ""
      : `
  v_count bigint;`
  }
  v_done jsonb := '{}'::jsonb;
begin${stamps.join("")}
  return v_done;
end;
$$;

-- Stamps retain_until on every held row of the tenant (every tenant when null),
-- in every table the modules declare (service role). Run it after rows are
-- issued or posted; deleting an organization and erasing a person stamp first.
-- Returns { table: rows stamped }.
create or replace function ${fn("stamp_fiscal_retention")}(tenant text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER}) then
    ${fail("LIFECYCLE_FISCAL_FORBIDDEN", "Only the service role stamps fiscal retention")}
  end if;
  return ${fn("fiscal_stamp")}(stamp_fiscal_retention.tenant);
end;
$$;

-- Copies the held rows of a tenant to the archive, stamping them first
-- (service role). purge_organization calls it before it deletes anything, and
-- the purger calls it before the archive export. Returns { table: rows copied }.
create or replace function ${fn("archive_fiscal_rows")}(tenant text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare${
    entries.length === 0
      ? ""
      : `
  v_count bigint;`
  }
  v_done jsonb := '{}'::jsonb;
begin
  if not (${SERVICE_CALLER}) then
    ${fail("LIFECYCLE_FISCAL_FORBIDDEN", "Only the service role archives fiscal rows")}
  end if;
  perform ${fn("fiscal_stamp")}(archive_fiscal_rows.tenant);${archives.join("")}
  return v_done;
end;
$$;

-- A page of the archived rows of a tenant, after the row id \`after\` (service
-- role): { rows: [{ id, table, key, data, retainUntil, archivedAt }], after }.
create or replace function ${fn("list_fiscal_archive")}(tenant text, table_name text default null, after uuid default null, page_size integer default 1000)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_size integer := greatest(1, least(coalesce(page_size, 1000), 10000));
  v_rows jsonb;
  v_last uuid;
begin
  if not (${SERVICE_CALLER}) then
    ${fail("LIFECYCLE_FISCAL_FORBIDDEN", "Only the service role reads the fiscal archive")}
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', p.${ca("id")}, 'table', p.${ca("table")}, 'key', p.${ca("rowKey")}, 'data', p.${ca("row")}, 'retainUntil', p.${ca("retainUntil")}, 'archivedAt', p.${ca("archivedAt")}) order by p.${ca("id")}), '[]'::jsonb), (array_agg(p.${ca("id")} order by p.${ca("id")} desc))[1]
  into v_rows, v_last
  from (
    select * from ${a} x
    where x.${ca("tenant")}::text = list_fiscal_archive.tenant
      and (list_fiscal_archive.table_name is null or x.${ca("table")} = list_fiscal_archive.table_name)
      and (list_fiscal_archive.after is null or x.${ca("id")} > list_fiscal_archive.after)
    order by x.${ca("id")}
    limit v_size
  ) p;
  return jsonb_build_object('rows', v_rows, 'after', case when jsonb_array_length(v_rows) < v_size then null else v_last end);
end;
$$;

-- Deletes archived rows whose period is over (service role); returns how many.
create or replace function ${fn("purge_fiscal_archive")}(max_rows integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_count bigint;
begin
  if not (${SERVICE_CALLER}) then
    ${fail("LIFECYCLE_FISCAL_FORBIDDEN", "Only the service role purges the fiscal archive")}
  end if;
  with due as (
    select x.${ca("id")} from ${a} x
    where x.${ca("retainUntil")} < current_date
    order by x.${ca("retainUntil")}
    limit greatest(1, least(coalesce(max_rows, 1000), 10000))
    for update skip locked
  ), gone as (
    delete from ${a} x using due where x.${ca("id")} = due.${ca("id")} returning 1
  )
  select count(*) into v_count from gone;
  return jsonb_build_object('deleted', v_count);
end;
$$;

revoke execute on function ${fn("fiscal_retain_until")}(text, date) from public, anon, authenticated;
revoke execute on function ${fn("set_fiscal_retention")}(${id}, boolean) from public, anon, authenticated;
revoke execute on function ${fn("get_fiscal_retention")}(${id}) from public, anon, authenticated;
revoke execute on function ${fn("fiscal_stamp")}(text) from public, anon, authenticated;
revoke execute on function ${fn("stamp_fiscal_retention")}(text) from public, anon, authenticated;
revoke execute on function ${fn("archive_fiscal_rows")}(text) from public, anon, authenticated;
revoke execute on function ${fn("list_fiscal_archive")}(text, text, uuid, integer) from public, anon, authenticated;
revoke execute on function ${fn("purge_fiscal_archive")}(integer) from public, anon, authenticated;
grant execute on function ${fn("fiscal_retain_until")}(text, date) to service_role;
grant execute on function ${fn("set_fiscal_retention")}(${id}, boolean) to service_role;
grant execute on function ${fn("get_fiscal_retention")}(${id}) to service_role;
grant execute on function ${fn("fiscal_stamp")}(text) to service_role;
grant execute on function ${fn("stamp_fiscal_retention")}(text) to service_role;
grant execute on function ${fn("archive_fiscal_rows")}(text) to service_role;
grant execute on function ${fn("list_fiscal_archive")}(text, text, uuid, integer) to service_role;
grant execute on function ${fn("purge_fiscal_archive")}(integer) to service_role;
`;
}
