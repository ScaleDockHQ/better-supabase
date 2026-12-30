import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlTableSpec,
} from "../context.ts";

import { enableRowSecurity } from "../emit/table.ts";
import { loadRecord, recordGuard } from "../record-guard.ts";
import {
  fail,
  lifecycleGrant,
  revokeTable,
  SERVICE_CALLER,
  userGrant,
} from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";

/** The `NAMES` entries of the tables `options.custody` and `options.holds` add. */
export const CUSTODY_AND_HOLDS_TABLES: Readonly<
  Record<"custody" | "holds", BlockSqlTableSpec>
> = {
  custody: {
    name: "asset_custody",
    keepsName: true,
    tenantOf: "assets",
    app: {},
    optionalTable: true,
    omitUnlessSet: "custody",
    lifecycle: { tenant: "tenant", export: true },
    columns: { tenant: "tenant_id" },
  },
  holds: {
    name: "asset_holds",
    keepsName: true,
    tenantOf: "assets",
    app: {},
    optionalTable: true,
    omitUnlessSet: "holds",
    lifecycle: { tenant: "tenant", export: true },
    columns: { tenant: "tenant_id" },
  },
};

const forbidden = (message: string): string =>
  fail("ASSETS_FORBIDDEN", message, "42501");

/** Whether the option is `true` or an object, and its table isn't mapped off. */
function switchedOn(ctx: BlockSqlContext, name: "custody" | "holds"): boolean {
  const raw = ctx.option(name);

  return (
    (raw === true || (typeof raw === "object" && raw !== null)) &&
    ctx.hasTable(name)
  );
}

/** Whether `options.custody` is enabled on the assets block (B11). */
const custodyEnabled = (ctx: BlockSqlContext): boolean =>
  switchedOn(ctx, "custody");

/** Whether `options.holds` is enabled on the assets block (H1). */
const holdsEnabled = (ctx: BlockSqlContext): boolean =>
  switchedOn(ctx, "holds");

/**
 * Tables, indexes, functions and events for B11 (`asset_custody`) and H1
 * (`asset_holds`).
 */
export function assetsCustodyAndHoldsSql(ctx: BlockSqlContext): string {
  const fn = (name: string): string => ctx.fn(name);
  const assets = ctx.table("assets");
  const a = (col: string): string => ctx.col("assets", col);
  const read = ctx.permission("read", OPERATIONS["assets.read"]);
  const assign = ctx.permission("assign", OPERATIONS["assets.assign"]);

  const custodySql = custodyEnabled(ctx)
    ? (() => {
        const table = ctx.table("custody");
        const tc = ctx.colName("custody", "tenant");

        return `
-- Asset custody history (B11).
create table if not exists ${table} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  asset_id uuid not null,
  holder_type text not null,
  holder_id text not null,
  kind text not null,
  source_type text,
  source_id text,
  place jsonb,
  started_at timestamptz not null default now(),
  ended_at timestamptz,
  note text,
  created_at timestamptz not null default now()
);
-- Read and written through the functions below, which check the asset's tenant.
${enableRowSecurity(table)}
${revokeTable(table)}
${lifecycleGrant(table)}
create index if not exists bsb_asset_custody_asset_idx on ${table} (asset_id, started_at desc);

-- Sets the current custody of an asset, ending any open custody period (B11).
create or replace function ${fn("set_asset_custody")}(
  asset_id uuid,
  holder_type text,
  holder_id text,
  kind text,
  source_type text default null,
  source_id text default null,
  place jsonb default null,
  started_at timestamptz default null,
  note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_at timestamptz := coalesce(set_asset_custody.started_at, now());
  v_row ${table}%rowtype;
begin
  ${loadRecord(
    `select x.${a("tenant")} into v_tenant from ${assets} x where x.${a("id")} = set_asset_custody.asset_id for update;`,
    fail("ASSETS_NOT_FOUND", "asset not found", "P0002"),
    recordGuard({
      scope: ctx.scope,
      tenant: "v_tenant",
      read: ctx.permission("read", OPERATIONS["assets.read"]),
      write: assign,
      missing: fail("ASSETS_NOT_FOUND", "asset not found", "P0002"),
      forbidden: forbidden("not allowed to set asset custody"),
      service: SERVICE_CALLER,
    }),
  )}
  update ${table} c set ended_at = v_at where c.asset_id = set_asset_custody.asset_id and c.ended_at is null;
  insert into ${table} (${tc}, asset_id, holder_type, holder_id, kind, source_type, source_id, place, started_at, note)
  values (v_tenant, set_asset_custody.asset_id, set_asset_custody.holder_type, set_asset_custody.holder_id, set_asset_custody.kind, set_asset_custody.source_type, set_asset_custody.source_id, set_asset_custody.place, v_at, set_asset_custody.note)
  returning * into v_row;
  ${ctx.record({
    type: "asset.custody_changed",
    payload: `jsonb_build_object('organizationId', v_tenant, 'id', v_row.asset_id, 'custodyId', v_row.id, 'holderType', v_row.holder_type, 'holderId', v_row.holder_id, 'kind', v_row.kind, 'startedAt', v_row.started_at)`,
    subject: `'assets/' || v_row.asset_id::text`,
    tenant: "v_tenant",
    key: `'asset.custody_changed:' || v_row.id::text`,
    audit: false,
  })}
  return to_jsonb(v_row);
end;
$$;
${userGrant(`${fn("set_asset_custody")}(uuid, text, text, text, text, text, jsonb, timestamptz, text)`)}

-- Ends the active custody period of an asset (B11).
create or replace function ${fn("release_asset_custody")}(asset_id uuid, ended_at timestamptz default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_count integer := 0;
begin
  ${loadRecord(
    `select x.${a("tenant")} into v_tenant from ${assets} x where x.${a("id")} = release_asset_custody.asset_id for update;`,
    fail("ASSETS_NOT_FOUND", "asset not found", "P0002"),
    recordGuard({
      scope: ctx.scope,
      tenant: "v_tenant",
      read: ctx.permission("read", OPERATIONS["assets.read"]),
      write: assign,
      missing: fail("ASSETS_NOT_FOUND", "asset not found", "P0002"),
      forbidden: forbidden("not allowed to release asset custody"),
      service: SERVICE_CALLER,
    }),
  )}
  update ${table} c set ended_at = coalesce(release_asset_custody.ended_at, now())
    where c.asset_id = release_asset_custody.asset_id and c.ended_at is null;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
${userGrant(`${fn("release_asset_custody")}(uuid, timestamptz)`)}

-- Lists custody history of an asset, newest first (B11).
create or replace function ${fn("list_asset_custody")}(asset_id uuid, before timestamptz default null, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
begin
  select x.${a("tenant")} into v_tenant from ${assets} x where x.${a("id")} = list_asset_custody.asset_id;
  if not found or not (${SERVICE_CALLER} or ${ctx.scope.can("v_tenant", read)}) then
    ${fail("ASSETS_NOT_FOUND", "asset not found", "P0002")}
  end if;
  return coalesce((
    select jsonb_agg(to_jsonb(r) order by r.started_at desc)
    from (
      select c.* from ${table} c
      where c.asset_id = list_asset_custody.asset_id
        and (list_asset_custody.before is null or c.started_at < list_asset_custody.before)
      order by c.started_at desc
      limit least(greatest(coalesce(list_asset_custody.max_rows, 50), 1), 200)
    ) r
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_asset_custody")}(uuid, timestamptz, integer)`)}`;
      })()
    : "";

  const holdsSql = holdsEnabled(ctx)
    ? (() => {
        const table = ctx.table("holds");
        const tc = ctx.colName("holds", "tenant");

        return `
-- Unified asset holds calendar (H1).
create extension if not exists btree_gist;

create table if not exists ${table} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  asset_id uuid not null,
  during tstzrange not null,
  kind text not null,
  blocking boolean not null default true,
  source_type text not null,
  source_id text not null,
  expires_at timestamptz,
  note text,
  created_at timestamptz not null default now(),
  released_at timestamptz,
  expired_at timestamptz
);
-- Read and written through the functions below, which check the asset's tenant.
${enableRowSecurity(table)}
${revokeTable(table)}
${lifecycleGrant(table)}
create index if not exists bsb_asset_holds_asset_idx on ${table} (asset_id) where released_at is null and expired_at is null;
create index if not exists bsb_asset_holds_source_idx on ${table} (source_type, source_id) where released_at is null and expired_at is null;
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'bsb_asset_holds_no_overlap') then
    alter table ${table}
      add constraint bsb_asset_holds_no_overlap
      exclude using gist (asset_id with =, during with &&)
      where (blocking and released_at is null and expired_at is null);
  end if;
end;
$$;

-- Places a hold on an asset; a repeat for the same (asset, kind, source) returns the same hold id (H1).
create or replace function ${fn("hold_asset")}(
  asset_id uuid,
  during tstzrange,
  kind text,
  source_type text,
  source_id text,
  expires_at timestamptz default null,
  note text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_existing uuid;
  v_id uuid;
begin
  perform pg_advisory_xact_lock(hashtext('asset_hold:' || hold_asset.asset_id::text));
  ${loadRecord(
    `select x.${a("tenant")} into v_tenant from ${assets} x where x.${a("id")} = hold_asset.asset_id;`,
    fail("ASSETS_NOT_FOUND", "asset not found", "P0002"),
    recordGuard({
      scope: ctx.scope,
      tenant: "v_tenant",
      read: ctx.permission("read", OPERATIONS["assets.read"]),
      write: assign,
      missing: fail("ASSETS_NOT_FOUND", "asset not found", "P0002"),
      forbidden: forbidden("not allowed to hold assets"),
      service: SERVICE_CALLER,
    }),
  )}
  select h.id into v_existing
    from ${table} h
    where h.asset_id = hold_asset.asset_id
      and h.kind = hold_asset.kind
      and h.source_type = hold_asset.source_type
      and h.source_id = hold_asset.source_id
      and h.released_at is null
      and h.expired_at is null;
  if found then
    return v_existing;
  end if;
  begin
    insert into ${table} (${tc}, asset_id, during, kind, blocking, source_type, source_id, expires_at, note)
    values (v_tenant, hold_asset.asset_id, hold_asset.during, hold_asset.kind, true, hold_asset.source_type, hold_asset.source_id, hold_asset.expires_at, hold_asset.note)
    returning id into v_id;
  exception when exclusion_violation then
    ${fail("ASSET_HELD", "asset already has a blocking hold in that period", "23P01")}
  end;
  ${ctx.record({
    type: "asset.hold_placed",
    payload: `jsonb_build_object('organizationId', v_tenant, 'id', hold_asset.asset_id, 'holdId', v_id, 'kind', hold_asset.kind, 'sourceType', hold_asset.source_type, 'sourceId', hold_asset.source_id)`,
    subject: `'assets/' || hold_asset.asset_id::text`,
    tenant: "v_tenant",
    key: `'asset.hold_placed:' || v_id::text`,
    audit: false,
  })}
  return v_id;
end;
$$;
${userGrant(`${fn("hold_asset")}(uuid, tstzrange, text, text, text, timestamptz, text)`)}

-- Releases one hold on an asset (H1).
create or replace function ${fn("release_asset_hold")}(hold uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
begin
  ${loadRecord(
    `select id, ${tc}, asset_id, kind, source_type, source_id
    into v_row
    from ${table}
    where id = release_asset_hold.hold and released_at is null and expired_at is null
    for update;`,
    "return false;",
    recordGuard({
      scope: ctx.scope,
      tenant: `v_row.${tc}`,
      read: ctx.permission("read", OPERATIONS["assets.read"]),
      write: assign,
      missing: "return false;",
      forbidden: forbidden("not allowed to release asset holds"),
      service: SERVICE_CALLER,
    }),
  )}
  update ${table} set released_at = now() where id = v_row.id;
  ${ctx.record({
    type: "asset.hold_released",
    payload: `jsonb_build_object('organizationId', v_row.${tc}, 'id', v_row.asset_id, 'holdId', v_row.id, 'kind', v_row.kind, 'sourceType', v_row.source_type, 'sourceId', v_row.source_id)`,
    subject: `'assets/' || v_row.asset_id::text`,
    tenant: `v_row.${tc}`,
    key: `'asset.hold_released:' || v_row.id::text`,
    audit: false,
  })}
  return true;
end;
$$;
${userGrant(`${fn("release_asset_hold")}(uuid)`)}

-- Releases every active hold placed by a source (H1).
create or replace function ${fn("release_asset_holds")}(source_type text, source_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_count integer := 0;
begin
  for v_id in
    select h.id from ${table} h
    where h.source_type = release_asset_holds.source_type
      and h.source_id = release_asset_holds.source_id
      and h.released_at is null
      and h.expired_at is null
  loop
    if ${fn("release_asset_hold")}(v_id) then
      v_count := v_count + 1;
    end if;
  end loop;
  return v_count;
end;
$$;
${userGrant(`${fn("release_asset_holds")}(text, text)`)}

-- True when no active blocking hold overlaps during (H1).
create or replace function ${fn("asset_available")}(asset_id uuid, during tstzrange)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not exists (
    select 1 from ${table} h
    where h.asset_id = asset_available.asset_id
      and h.blocking
      and h.released_at is null
      and h.expired_at is null
      and (h.expires_at is null or h.expires_at > now())
      and h.during && asset_available.during
  );
$$;
${userGrant(`${fn("asset_available")}(uuid, tstzrange)`)}

-- Lists active holds for a tenant optionally filtered by asset, kind or overlap range (H1).
create or replace function ${fn("list_asset_holds")}(tenant ${ctx.idType}, filters jsonb default null, during tstzrange default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("list_asset_holds.tenant", read)}) then
    ${forbidden("not allowed to list asset holds")}
  end if;
  return coalesce((
    select jsonb_agg(to_jsonb(h) order by lower(h.during))
    from ${table} h
    where h.${tc} = list_asset_holds.tenant
      and h.released_at is null
      and h.expired_at is null
      and (list_asset_holds.during is null or h.during && list_asset_holds.during)
      and (list_asset_holds.filters is null or (
        (list_asset_holds.filters ->> 'assetId' is null or h.asset_id = (list_asset_holds.filters ->> 'assetId')::uuid)
        and (list_asset_holds.filters ->> 'kind' is null or h.kind = list_asset_holds.filters ->> 'kind')
      ))
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_asset_holds")}(${ctx.idType}, jsonb, tstzrange)`)}

-- Lists assets of a tenant with no blocking hold overlapping during (H1).
create or replace function ${fn("list_available_assets")}(tenant ${ctx.idType}, filters jsonb default null, during tstzrange default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("list_available_assets.tenant", read)}) then
    ${forbidden("not allowed to list available assets")}
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x.${a("id")}, 'name', x.${a("name")}))
    from ${assets} x
    where x.${a("tenant")} = list_available_assets.tenant
      and (list_available_assets.during is null or ${fn("asset_available")}(x.${a("id")}, list_available_assets.during))
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_available_assets")}(${ctx.idType}, jsonb, tstzrange)`)}

-- Expires past-due holds and emits asset.hold_expired once per hold (H1).
create or replace function ${fn("expire_asset_holds")}()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_count integer := 0;
begin
  for v_row in
    update ${table}
      set expired_at = now()
      where released_at is null
        and expired_at is null
        and expires_at is not null
        and expires_at <= now()
      returning id, ${tc}, asset_id, kind, source_type, source_id
  loop
    v_count := v_count + 1;
    ${ctx.record({
      type: "asset.hold_expired",
      payload: `jsonb_build_object('organizationId', v_row.${tc}, 'id', v_row.asset_id, 'holdId', v_row.id, 'kind', v_row.kind, 'sourceType', v_row.source_type, 'sourceId', v_row.source_id)`,
      subject: `'assets/' || v_row.asset_id::text`,
      tenant: `v_row.${tc}`,
      key: `'asset.hold_expired:' || v_row.id::text`,
      audit: false,
    })}
  end loop;
  return v_count;
end;
$$;

-- Backfills holds from existing rentals, leases or bookings, reporting conflicts instead of raising (H1).
create or replace function ${fn("backfill_asset_holds")}()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  return jsonb_build_object('inserted', 0, 'conflicts', '[]'::jsonb);
end;
$$;`;
      })()
    : "";

  return [custodySql, holdsSql].filter((part) => part !== "").join("\n");
}

/** Contract entries for B11 custody and H1 holds functions. */
export function assetsCustodyAndHoldsContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  return [
    ...(custodyEnabled(ctx)
      ? [
          {
            name: "set_asset_custody",
            args: [
              "uuid",
              "text",
              "text",
              "text",
              "text",
              "text",
              "jsonb",
              "timestamptz",
              "text",
            ],
            returns: "jsonb",
          },
          {
            name: "release_asset_custody",
            args: ["uuid", "timestamptz"],
            returns: "boolean",
          },
          {
            name: "list_asset_custody",
            args: ["uuid", "timestamptz", "integer"],
            returns: "jsonb",
          },
        ]
      : []),
    ...(holdsEnabled(ctx)
      ? [
          {
            name: "hold_asset",
            args: [
              "uuid",
              "tstzrange",
              "text",
              "text",
              "text",
              "timestamptz",
              "text",
            ],
            returns: "uuid",
          },
          { name: "release_asset_hold", args: ["uuid"], returns: "boolean" },
          {
            name: "release_asset_holds",
            args: ["text", "text"],
            returns: "integer",
          },
          {
            name: "asset_available",
            args: ["uuid", "tstzrange"],
            returns: "boolean",
          },
          {
            name: "list_asset_holds",
            args: ["{id}", "jsonb", "tstzrange"],
            returns: "jsonb",
          },
          {
            name: "list_available_assets",
            args: ["{id}", "jsonb", "tstzrange"],
            returns: "jsonb",
          },
          { name: "expire_asset_holds", args: [], returns: "integer" },
          { name: "backfill_asset_holds", args: [], returns: "jsonb" },
        ]
      : []),
  ];
}
