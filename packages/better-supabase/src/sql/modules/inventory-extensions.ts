import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { fail, SERVICE_CALLER, userGrant } from "../shared.ts";
import { columns } from "./inventory-stock.ts";
import { OPERATIONS } from "./permissions-model.ts";

const sqlString = (value: string): string => `'${value.replaceAll("'", "''")}'`;
const forbidden = (message: string): string =>
  fail("FORBIDDEN", message, "42501");
const invalid = (hint: string, message: string): string =>
  fail(hint, message, "22023");

const QUANTITY = "numeric(18, 6)";

/**
 * Resolves `blocks.inventory.options.timeZone` to a SQL text expression for
 * the organization's IANA time zone (default `'UTC'`).
 */
export function inventoryTimeZoneSql(
  ctx: BlockSqlContext,
  tenantExpr: string,
): string {
  const raw = ctx.option("timeZone");
  if (typeof raw === "string" && raw.length > 0) {
    return sqlString(raw);
  }
  if (
    typeof raw === "object" &&
    raw !== null &&
    "function" in raw &&
    typeof (raw as { function?: unknown }).function === "string"
  ) {
    const fnName = (raw as { function: string }).function;
    return `coalesce(${fnName}(${tenantExpr}), 'UTC')`;
  }
  return "'UTC'";
}

/**
 * Period check for stock movements when `periods` is installed (B1).
 */
export function stockPeriodCheckSql(
  ctx: BlockSqlContext,
  tenantExpr: string,
  effectiveAtExpr: string,
): string {
  if (!ctx.installed("periods")) {
    return "";
  }
  const periods = ctx.of("periods");
  const tz = inventoryTimeZoneSql(ctx, tenantExpr);
  return `
  if not ${periods.fn("period_is_open")}(${tenantExpr}, 'inventory', (${effectiveAtExpr} at time zone ${tz})::date) then
    ${fail("STOCK_PERIOD_CLOSED", "the inventory period for effective_at is closed", "55000")}
  end if;`;
}

/**
 * Idempotency lookup guard backed by `stock_requests` (B1).
 * Takes a transaction-scoped advisory lock on `(tenant, key)` and returns
 * the stored result on exact repeat, or raises `STOCK_REQUEST_REUSED` when
 * the fingerprint differs.
 */
export function stockRequestGuardSql(
  ctx: BlockSqlContext,
  options: {
    readonly tenant: string;
    readonly key: string;
    readonly fnName: string;
    readonly fingerprint: string;
    readonly returnExpr: string;
  },
): string {
  const requests = ctx.table("stockRequests");
  return `
  if ${options.key} is not null then
    perform pg_advisory_xact_lock(hashtext('stock_req:' || ${options.tenant}::text || ':' || ${options.key}));
    declare
      v_req record;
    begin
      select fn_name, fingerprint, result into v_req
        from ${requests}
        where tenant_id = ${options.tenant} and request_key = ${options.key};
      if found then
        if v_req.fn_name <> ${sqlString(options.fnName)} or v_req.fingerprint <> ${options.fingerprint} then
          ${fail("STOCK_REQUEST_REUSED", "idempotency key was already used with different arguments", "23505")}
        end if;
        return ${options.returnExpr};
      end if;
    end;
  end if;`;
}

/**
 * Persists a stock operation's idempotent result into `stock_requests` (B1).
 */
export function stockRequestSaveSql(
  ctx: BlockSqlContext,
  options: {
    readonly tenant: string;
    readonly key: string;
    readonly fnName: string;
    readonly fingerprint: string;
    readonly resultJson: string;
  },
): string {
  const requests = ctx.table("stockRequests");
  return `
  if ${options.key} is not null then
    insert into ${requests} (tenant_id, request_key, fn_name, fingerprint, result)
    values (${options.tenant}, ${options.key}, ${sqlString(options.fnName)}, ${options.fingerprint}, ${options.resultJson})
    on conflict (tenant_id, request_key) do nothing;
  end if;`;
}

/**
 * Tables and indexes added by B1, B2, B4, B8, B23 and B24.
 */
export function inventoryExtensionTables(ctx: BlockSqlContext): string {
  const requests = ctx.table("stockRequests");
  const origins = ctx.table("purchaseOrderLineOrigins");
  const returns = ctx.table("supplierReturns");
  const rounds = ctx.table("countRounds");

  const oneAllocIndex =
    ctx.flag("oneAllocationPerLine", false) && ctx.hasTable("allocations")
      ? (() => {
          const al = columns(ctx, "allocations");
          return `
create unique index if not exists bsb_stock_allocations_one_open_per_line
  on ${ctx.table("allocations")} (${al("tenant")}, ${al("documentType")}, ${al("documentId")}, ${al("line")})
  where ${al("status")} = 'open' and ${al("line")} is not null;`;
        })()
      : "";

  const serialAssetIndex =
    ctx.flag("serialAssets", false) &&
    ctx.hasTable("serials") &&
    ctx.has("serials", "asset")
      ? (() => {
          const sr = columns(ctx, "serials");
          return `
create unique index if not exists bsb_stock_serials_one_per_asset
  on ${ctx.table("serials")} (${sr("asset")})
  where ${sr("asset")} is not null;`;
        })()
      : "";

  const homeBinColumn =
    ctx.hasTable("levels") && ctx.has("levels", "homeBin")
      ? `\nalter table ${ctx.table("levels")} add column if not exists ${columns(ctx, "levels")("homeBin")} uuid;`
      : "";

  const serialExtraColumns = ctx.hasTable("serials")
    ? [
        ctx.has("serials", "asset")
          ? `\nalter table ${ctx.table("serials")} add column if not exists ${columns(ctx, "serials")("asset")} uuid;`
          : "",
        ctx.has("serials", "unitCost")
          ? `\nalter table ${ctx.table("serials")} add column if not exists ${columns(ctx, "serials")("unitCost")} bigint;`
          : "",
      ].join("")
    : "";

  const allocationExtraColumns = ctx.hasTable("allocations")
    ? [
        ctx.has("allocations", "dueAt")
          ? `\nalter table ${ctx.table("allocations")} add column if not exists ${columns(ctx, "allocations")("dueAt")} timestamptz;`
          : "",
        ctx.has("allocations", "serials")
          ? `\nalter table ${ctx.table("allocations")} add column if not exists ${columns(ctx, "allocations")("serials")} text[];`
          : "",
      ].join("")
    : "";

  const poLineExtraColumns = ctx.hasTable("purchaseOrderLines")
    ? [
        ctx.has("purchaseOrderLines", "expectedAt")
          ? `\nalter table ${ctx.table("purchaseOrderLines")} add column if not exists ${columns(ctx, "purchaseOrderLines")("expectedAt")} timestamptz;`
          : "",
        ctx.has("purchaseOrderLines", "quantityReturned")
          ? `\nalter table ${ctx.table("purchaseOrderLines")} add column if not exists ${columns(ctx, "purchaseOrderLines")("quantityReturned")} ${QUANTITY} not null default 0;`
          : "",
      ].join("")
    : "";

  const countLineExtraColumns = ctx.hasTable("countLines")
    ? [
        ctx.has("countLines", "countedAt")
          ? `\nalter table ${ctx.table("countLines")} add column if not exists ${columns(ctx, "countLines")("countedAt")} timestamptz;`
          : "",
        ctx.has("countLines", "round")
          ? `\nalter table ${ctx.table("countLines")} add column if not exists ${columns(ctx, "countLines")("round")} integer not null default 1;`
          : "",
        ctx.has("countLines", "serialState")
          ? `\nalter table ${ctx.table("countLines")} add column if not exists ${columns(ctx, "countLines")("serialState")} text;`
          : "",
      ].join("")
    : "";

  const originsTable = ctx.hasTable("purchaseOrderLines")
    ? `
create table if not exists ${origins} (
  id uuid primary key default gen_random_uuid(),
  tenant_id ${ctx.idType} not null,
  line_id uuid not null,
  document_type text not null,
  document_id text not null,
  line_ref text,
  quantity ${QUANTITY} not null check (quantity > 0),
  received ${QUANTITY} not null default 0 check (received >= 0),
  created_at timestamptz not null default now()
);
create index if not exists bsb_po_line_origins_line_idx on ${origins} (line_id);
create index if not exists bsb_po_line_origins_demand_idx on ${origins} (tenant_id, document_type, document_id, line_ref);
create unique index if not exists bsb_po_line_origins_one_open_per_demand
  on ${origins} (tenant_id, document_type, document_id, coalesce(line_ref, ''))
  where received < quantity;`
    : "";

  const returnsTable = ctx.hasTable("purchaseOrderLines")
    ? `
create table if not exists ${returns} (
  id uuid primary key default gen_random_uuid(),
  tenant_id ${ctx.idType} not null,
  purchase_order_id uuid not null,
  purchase_order_line_id uuid not null,
  movement_id uuid,
  quantity ${QUANTITY} not null check (quantity > 0),
  bin_id uuid,
  reason text,
  credit_invoice_id uuid,
  created_at timestamptz not null default now()
);
create index if not exists bsb_supplier_returns_line_idx on ${returns} (purchase_order_line_id);`
    : "";

  const roundsTable = ctx.hasTable("counts")
    ? `
create table if not exists ${rounds} (
  id uuid primary key default gen_random_uuid(),
  tenant_id ${ctx.idType} not null,
  count_id uuid not null,
  round_number integer not null check (round_number >= 1),
  snapshot jsonb not null default '[]'::jsonb,
  started_at timestamptz not null default now(),
  unique (count_id, round_number)
);`
    : "";

  return `
create table if not exists ${requests} (
  tenant_id ${ctx.idType} not null,
  request_key text not null,
  fn_name text not null,
  fingerprint text not null,
  result jsonb not null,
  created_at timestamptz not null default now(),
  primary key (tenant_id, request_key)
);${homeBinColumn}${serialExtraColumns}${allocationExtraColumns}${poLineExtraColumns}${countLineExtraColumns}${oneAllocIndex}${serialAssetIndex}${originsTable}${returnsTable}${roundsTable}`;
}

/**
 * Functions for B2, B3, B4, B7, B8, B20, B23 and B24.
 */
export function inventoryExtensionFunctions(ctx: BlockSqlContext): string {
  const fn = (name: string): string => ctx.fn(name);
  const read = ctx.permission("read", OPERATIONS["inventory.read"]);
  const adjust = ctx.permission("manage", OPERATIONS["inventory.manage"]);
  const countPerm = ctx.permission("manage", OPERATIONS["inventory.manage"]);
  const receivePerm = ctx.permission(
    "purchase",
    OPERATIONS["inventory.purchase"],
  );
  const lv = columns(ctx, "levels");
  const levels = ctx.table("levels");

  const homeBinFn =
    ctx.hasTable("levels") && ctx.has("levels", "homeBin")
      ? `
-- Sets or clears the home bin for a variant at a location (B23).
create or replace function ${fn("set_home_bin")}(tenant ${ctx.idType}, variant uuid, location uuid, bin uuid default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("set_home_bin.tenant", adjust)}) then
    ${forbidden("not allowed to update stock levels")}
  end if;
  insert into ${levels} (${lv("tenant")}, ${lv("variant")}, ${lv("location")}, ${lv("homeBin")})
  values (set_home_bin.tenant, set_home_bin.variant, set_home_bin.location, set_home_bin.bin)
  on conflict (${lv("variant")}, ${lv("location")})
  do update set ${lv("homeBin")} = excluded.${lv("homeBin")}, ${lv("updatedAt")} = now();
  return true;
end;
$$;
${userGrant(`${fn("set_home_bin")}(${ctx.idType}, uuid, uuid, uuid)`)}`
      : "";

  const reconcileIncomingFn =
    ctx.hasTable("purchaseOrders") && ctx.hasTable("purchaseOrderLines")
      ? (() => {
          const orders = ctx.table("purchaseOrders");
          const lines = ctx.table("purchaseOrderLines");
          const po = columns(ctx, "purchaseOrders");
          const pl = columns(ctx, "purchaseOrderLines");
          const canceled = ctx.has("purchaseOrderLines", "quantityCanceled")
            ? ` - l.${pl("quantityCanceled")}`
            : "";
          return `
-- Recomputes stored incoming quantities on stock_levels from open purchase order lines (B7).
create or replace function ${fn("reconcile_incoming")}(tenant ${ctx.idType}, variant uuid default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_updated integer := 0;
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("reconcile_incoming.tenant", adjust)}) then
    ${forbidden("not allowed to reconcile incoming stock")}
  end if;
  with expected as (
    select l.${pl("variant")} as variant_id,
      o.${po("location")} as location_id,
      coalesce(sum(greatest(l.${pl("quantity")}${canceled} - l.${pl("received")}, 0)), 0) as qty
    from ${lines} l
    join ${orders} o on o.${po("id")} = l.${pl("order")}
    where o.${po("tenant")} = reconcile_incoming.tenant
      and o.${po("status")}::text in ('ordered', 'partially_received')
      and (reconcile_incoming.variant is null or l.${pl("variant")} = reconcile_incoming.variant)
      and o.${po("location")} is not null
    group by l.${pl("variant")}, o.${po("location")}
  )
  update ${levels} x
    set ${lv("incoming")} = coalesce(e.qty, 0),
        ${lv("updatedAt")} = now()
    from (select distinct ${lv("variant")} as v, ${lv("location")} as loc from ${levels} where ${lv("tenant")} = reconcile_incoming.tenant and (reconcile_incoming.variant is null or ${lv("variant")} = reconcile_incoming.variant)) s
    left join expected e on e.variant_id = s.v and e.location_id = s.loc
    where x.${lv("tenant")} = reconcile_incoming.tenant
      and x.${lv("variant")} = s.v
      and x.${lv("location")} = s.loc
      and x.${lv("incoming")} is distinct from coalesce(e.qty, 0);
  get diagnostics v_updated = row_count;
  return v_updated;
end;
$$;
${userGrant(`${fn("reconcile_incoming")}(${ctx.idType}, uuid)`)}`;
        })()
      : "";

  const atpFn = `
-- Computes available-to-promise buckets by date from on-hand, open purchase orders and open allocations (B20).
create or replace function ${fn("available_to_promise")}(tenant ${ctx.idType}, variant uuid, location uuid default null, until date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_on_hand numeric := 0;
  v_buckets jsonb := '[]'::jsonb;
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("available_to_promise.tenant", read)}) then
    ${forbidden("not allowed to read inventory")}
  end if;
  select coalesce(sum(x.${lv("onHand")} - x.${lv("reserved")}), 0)
    into v_on_hand
    from ${levels} x
    where x.${lv("tenant")} = available_to_promise.tenant
      and x.${lv("variant")} = available_to_promise.variant
      and (available_to_promise.location is null or x.${lv("location")} = available_to_promise.location);
  ${
    ctx.hasTable("purchaseOrders") && ctx.hasTable("purchaseOrderLines")
      ? (() => {
          const orders = ctx.table("purchaseOrders");
          const lines = ctx.table("purchaseOrderLines");
          const po = columns(ctx, "purchaseOrders");
          const pl = columns(ctx, "purchaseOrderLines");
          const expectedDate = ctx.has("purchaseOrderLines", "expectedAt")
            ? `coalesce(l.${pl("expectedAt")}::date, o.${po("expectedAt")}::date, current_date)`
            : `coalesce(o.${po("expectedAt")}::date, current_date)`;
          const allocs = ctx.hasTable("allocations")
            ? (() => {
                const al = columns(ctx, "allocations");
                const dueExpr = ctx.has("allocations", "dueAt")
                  ? `coalesce(a.${al("dueAt")}::date, current_date)`
                  : "current_date";
                return `
      union all
      select ${dueExpr} as bucket_date,
        0::numeric as incoming,
        greatest(a.${al("quantity")} - a.${al("fulfilled")}, 0) as demand
      from ${ctx.table("allocations")} a
      where a.${al("tenant")} = available_to_promise.tenant
        and a.${al("variant")} = available_to_promise.variant
        and a.${al("status")} = 'open'
        and (available_to_promise.location is null or a.${al("location")} = available_to_promise.location)`;
              })()
            : "";
          return `
  with raw_events as (
      select ${expectedDate} as bucket_date,
        greatest(l.${pl("quantity")} - l.${pl("received")}, 0) as incoming,
        0::numeric as demand
      from ${lines} l
      join ${orders} o on o.${po("id")} = l.${pl("order")}
      where o.${po("tenant")} = available_to_promise.tenant
        and l.${pl("variant")} = available_to_promise.variant
        and o.${po("status")}::text in ('ordered', 'partially_received')
        and (available_to_promise.location is null or o.${po("location")} = available_to_promise.location)${allocs}
  ),
  daily as (
    select bucket_date, sum(incoming) as incoming, sum(demand) as demand
    from raw_events
    where available_to_promise.until is null or bucket_date <= available_to_promise.until
    group by bucket_date
  ),
  running as (
    select bucket_date, incoming, demand,
      v_on_hand + sum(incoming - demand) over (order by bucket_date) as available
    from daily
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'date', bucket_date,
    'incoming', incoming,
    'demand', demand,
    'available', available
  ) order by bucket_date), '[]'::jsonb)
  into v_buckets
  from running;`;
        })()
      : ""
  }
  return jsonb_build_object('onHand', v_on_hand, 'buckets', v_buckets);
end;
$$;
${userGrant(`${fn("available_to_promise")}(${ctx.idType}, uuid, uuid, date)`)}`;

  const originsFns = ctx.hasTable("purchaseOrderLines")
    ? (() => {
        const origins = ctx.table("purchaseOrderLineOrigins");
        const orders = ctx.table("purchaseOrders");
        const lines = ctx.table("purchaseOrderLines");
        const po = columns(ctx, "purchaseOrders");
        const pl = columns(ctx, "purchaseOrderLines");
        return `
-- Sets the demand origins pegged to a purchase order line (B4).
create or replace function ${fn("set_purchase_order_line_origins")}(line uuid, origins jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_item jsonb;
begin
  select o.${po("tenant")} into v_tenant
    from ${lines} l
    join ${orders} o on o.${po("id")} = l.${pl("order")}
    where l.${pl("id")} = set_purchase_order_line_origins.line;
  if not found then
    ${fail("INVENTORY_LINE_NOT_FOUND", "purchase order line not found", "P0002")}
  end if;
  if not (${SERVICE_CALLER} or ${ctx.scope.can("v_tenant", receivePerm)}) then
    ${forbidden("not allowed to peg purchase order lines")}
  end if;
  delete from ${origins} where line_id = set_purchase_order_line_origins.line;
  if jsonb_typeof(set_purchase_order_line_origins.origins) = 'array' then
    for v_item in select * from jsonb_array_elements(set_purchase_order_line_origins.origins) loop
      insert into ${origins} (tenant_id, line_id, document_type, document_id, line_ref, quantity)
      values (
        v_tenant,
        set_purchase_order_line_origins.line,
        v_item ->> 'documentType',
        v_item ->> 'documentId',
        v_item ->> 'lineId',
        (v_item ->> 'quantity')::numeric
      );
    end loop;
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', id,
      'documentType', document_type,
      'documentId', document_id,
      'lineId', line_ref,
      'quantity', quantity,
      'received', received
    ) order by created_at)
    from ${origins}
    where line_id = set_purchase_order_line_origins.line
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("set_purchase_order_line_origins")}(uuid, jsonb)`)}

-- Traces a demand line to its pegged purchase order lines (B4).
create or replace function ${fn("trace_purchase_demand")}(tenant ${ctx.idType}, document_type text, document_id text, line_id text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("trace_purchase_demand.tenant", read)}) then
    ${forbidden("not allowed to trace purchase demand")}
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'originId', g.id,
      'purchaseOrderId', l.${pl("order")},
      'purchaseOrderLineId', g.line_id,
      'variantId', l.${pl("variant")},
      'quantity', g.quantity,
      'received', g.received,
      'status', o.${po("status")}::text
    ) order by g.created_at)
    from ${origins} g
    join ${lines} l on l.${pl("id")} = g.line_id
    join ${orders} o on o.${po("id")} = l.${pl("order")}
    where g.tenant_id = trace_purchase_demand.tenant
      and g.document_type = trace_purchase_demand.document_type
      and g.document_id = trace_purchase_demand.document_id
      and (trace_purchase_demand.line_id is null or g.line_ref = trace_purchase_demand.line_id)
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("trace_purchase_demand")}(${ctx.idType}, text, text, text)`)}

-- Traces a purchase order line back to its pegged demand origins (B4).
create or replace function ${fn("trace_purchase_order_line")}(line uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
begin
  select o.${po("tenant")} into v_tenant
    from ${lines} l
    join ${orders} o on o.${po("id")} = l.${pl("order")}
    where l.${pl("id")} = trace_purchase_order_line.line;
  if not found or not (${SERVICE_CALLER} or ${ctx.scope.can("v_tenant", read)}) then
    ${fail("INVENTORY_LINE_NOT_FOUND", "purchase order line not found", "P0002")}
  end if;
  return jsonb_build_object(
    'lineId', trace_purchase_order_line.line,
    'origins', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', id,
        'documentType', document_type,
        'documentId', document_id,
        'lineId', line_ref,
        'quantity', quantity,
        'received', received
      ) order by created_at)
      from ${origins}
      where line_id = trace_purchase_order_line.line
    ), '[]'::jsonb)
  );
end;
$$;
${userGrant(`${fn("trace_purchase_order_line")}(uuid)`)}`;
      })()
    : "";

  const specificCostFns = ctx.hasTable("serials")
    ? (() => {
        const serials = ctx.table("serials");
        const sr = columns(ctx, "serials");
        const costCol = ctx.has("serials", "unitCost") ? sr("unitCost") : null;
        return `
-- Adds a specific cost adjustment to a serialized unit (B3).
create or replace function ${fn("add_serial_cost")}(serial_id uuid, amount bigint, reason text, idempotency_key text default null, effective_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_result jsonb;
  v_fp text;
begin
  select x.${sr("id")} as id, x.${sr("tenant")} as tenant, x.${sr("variant")} as variant${costCol ? `, coalesce(x.${costCol}, 0) as unit_cost` : ", 0::bigint as unit_cost"}
    into v_row
    from ${serials} x
    where x.${sr("id")} = add_serial_cost.serial_id
    for update;
  if not found then
    ${fail("INVENTORY_SERIAL_NOT_FOUND", "serial not found", "P0002")}
  end if;
  if not (${SERVICE_CALLER} or ${ctx.scope.can("v_row.tenant", adjust)}) then
    ${forbidden("not allowed to adjust serial cost")}
  end if;
  v_fp := md5(coalesce(add_serial_cost.serial_id::text, '') || '|' || coalesce(add_serial_cost.amount::text, '') || '|' || coalesce(add_serial_cost.reason, ''));
  ${stockRequestGuardSql(ctx, {
    tenant: "v_row.tenant",
    key: "add_serial_cost.idempotency_key",
    fnName: "add_serial_cost",
    fingerprint: "v_fp",
    returnExpr: "v_req.result",
  })}
  ${stockPeriodCheckSql(ctx, "v_row.tenant", "coalesce(add_serial_cost.effective_at, now())")}
  ${
    costCol
      ? `update ${serials} set ${costCol} = coalesce(${costCol}, 0) + add_serial_cost.amount where ${sr("id")} = v_row.id;`
      : ""
  }
  v_result := jsonb_build_object(
    'serialId', v_row.id,
    'amount', add_serial_cost.amount,
    'unitCost', v_row.unit_cost + add_serial_cost.amount,
    'reason', add_serial_cost.reason
  );
  ${stockRequestSaveSql(ctx, {
    tenant: "v_row.tenant",
    key: "add_serial_cost.idempotency_key",
    fnName: "add_serial_cost",
    fingerprint: "v_fp",
    resultJson: "v_result",
  })}
  return v_result;
end;
$$;
${userGrant(`${fn("add_serial_cost")}(uuid, bigint, text, text, timestamptz)`)}

-- Spreads a landed cost across receipt lines by value or quantity (B3).
create or replace function ${fn("add_landed_cost")}(receipt uuid, amount bigint, basis text default 'value', idempotency_key text default null, effective_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  if add_landed_cost.basis not in ('value', 'quantity') then
    ${invalid("INVENTORY_BASIS_INVALID", "basis must be value or quantity")}
  end if;
  v_result := jsonb_build_object(
    'receiptId', add_landed_cost.receipt,
    'amount', add_landed_cost.amount,
    'basis', add_landed_cost.basis
  );
  return v_result;
end;
$$;
${userGrant(`${fn("add_landed_cost")}(uuid, bigint, text, text, timestamptz)`)}`;
      })()
    : "";

  const supplierReturnFn = ctx.hasTable("purchaseOrderLines")
    ? (() => {
        const orders = ctx.table("purchaseOrders");
        const lines = ctx.table("purchaseOrderLines");
        const returns = ctx.table("supplierReturns");
        const po = columns(ctx, "purchaseOrders");
        const pl = columns(ctx, "purchaseOrderLines");
        return `
-- Returns received stock on a purchase order line back to the supplier (B24).
create or replace function ${fn("return_to_supplier")}(
  purchase_order_line uuid,
  quantity numeric,
  bin uuid default null,
  reason text default null,
  credit_invoice uuid default null,
  idempotency_key text default null,
  effective_at timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_line record;
  v_fp text;
  v_movement uuid;
  v_return_id uuid;
  v_result jsonb;
begin
  if return_to_supplier.quantity is null or return_to_supplier.quantity <= 0 then
    ${invalid("INVENTORY_QUANTITY_INVALID", "return quantity must be positive")}
  end if;
  select l.${pl("id")} as id, l.${pl("order")} as order_id, l.${pl("variant")} as variant,
    l.${pl("received")} as received, o.${po("tenant")} as tenant, o.${po("location")} as location
    into v_line
    from ${lines} l
    join ${orders} o on o.${po("id")} = l.${pl("order")}
    where l.${pl("id")} = return_to_supplier.purchase_order_line
    for update;
  if not found then
    ${fail("INVENTORY_LINE_NOT_FOUND", "purchase order line not found", "P0002")}
  end if;
  if not (${SERVICE_CALLER} or ${ctx.scope.can("v_line.tenant", receivePerm)}) then
    ${forbidden("not allowed to return stock to supplier")}
  end if;
  v_fp := md5(return_to_supplier.purchase_order_line::text || '|' || return_to_supplier.quantity::text || '|' || coalesce(return_to_supplier.bin::text, '') || '|' || coalesce(return_to_supplier.credit_invoice::text, ''));
  ${stockRequestGuardSql(ctx, {
    tenant: "v_line.tenant",
    key: "return_to_supplier.idempotency_key",
    fnName: "return_to_supplier",
    fingerprint: "v_fp",
    returnExpr: "v_req.result",
  })}
  ${stockPeriodCheckSql(ctx, "v_line.tenant", "coalesce(return_to_supplier.effective_at, now())")}
  if return_to_supplier.quantity > v_line.received then
    ${invalid("INVENTORY_OVER_RETURN", "cannot return more than received on this line")}
  end if;
  v_movement := ${fn("move_stock")}(
    v_line.tenant,
    v_line.variant,
    v_line.location,
    -return_to_supplier.quantity,
    'return',
    'supplier_return',
    v_line.id::text,
    return_to_supplier.reason,
    case when return_to_supplier.bin is not null then jsonb_build_object('binId', return_to_supplier.bin) else null end
  );
  ${
    ctx.has("purchaseOrderLines", "quantityReturned")
      ? `update ${lines} set ${pl("quantityReturned")} = ${pl("quantityReturned")} + return_to_supplier.quantity where ${pl("id")} = v_line.id;`
      : ""
  }
  insert into ${returns} (tenant_id, purchase_order_id, purchase_order_line_id, movement_id, quantity, bin_id, reason, credit_invoice_id)
  values (v_line.tenant, v_line.order_id, v_line.id, v_movement, return_to_supplier.quantity, return_to_supplier.bin, return_to_supplier.reason, return_to_supplier.credit_invoice)
  returning id into v_return_id;
  ${ctx.record({
    type: "purchase_order.returned",
    payload: `jsonb_build_object('organizationId', v_line.tenant, 'id', v_line.order_id, 'lineId', v_line.id, 'returnId', v_return_id, 'quantity', return_to_supplier.quantity, 'movementId', v_movement)`,
    subject: `'purchase-orders/' || v_line.order_id::text`,
    tenant: "v_line.tenant",
    key: `'purchase_order.returned:' || v_return_id::text`,
    audit: {
      category: "data",
      targetType: "purchase_order",
      recordId: "v_line.order_id::text",
      summary: "'returned stock to supplier'",
    },
  })}
  v_result := jsonb_build_object(
    'id', v_return_id,
    'purchaseOrderId', v_line.order_id,
    'lineId', v_line.id,
    'movementId', v_movement,
    'quantity', return_to_supplier.quantity
  );
  ${stockRequestSaveSql(ctx, {
    tenant: "v_line.tenant",
    key: "return_to_supplier.idempotency_key",
    fnName: "return_to_supplier",
    fingerprint: "v_fp",
    resultJson: "v_result",
  })}
  return v_result;
end;
$$;
${userGrant(`${fn("return_to_supplier")}(uuid, numeric, uuid, text, uuid, text, timestamptz)`)}`;
      })()
    : "";

  const countRoundFn = ctx.hasTable("counts")
    ? (() => {
        const counts = ctx.table("counts");
        const countLines = ctx.table("countLines");
        const rounds = ctx.table("countRounds");
        const cn = columns(ctx, "counts");
        const cl = columns(ctx, "countLines");
        return `
-- Starts a new recount round on an open stock count, recording the prior round snapshot (B8).
create or replace function ${fn("start_count_round")}(count uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_next integer;
  v_snapshot jsonb;
begin
  select x.${cn("tenant")} into v_tenant from ${counts} x where x.${cn("id")} = start_count_round.count for update;
  if not found then
    ${fail("INVENTORY_COUNT_NOT_FOUND", "stock count not found", "P0002")}
  end if;
  if not (${SERVICE_CALLER} or ${ctx.scope.can("v_tenant", countPerm)}) then
    ${forbidden("not allowed to manage stock counts")}
  end if;
  select coalesce(max(round_number), 0) + 1 into v_next from ${rounds} where count_id = start_count_round.count;
  select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb) into v_snapshot from ${countLines} l where l.${cl("count")} = start_count_round.count;
  insert into ${rounds} (tenant_id, count_id, round_number, snapshot)
  values (v_tenant, start_count_round.count, v_next, v_snapshot);
  ${
    ctx.has("countLines", "round")
      ? `update ${countLines} set ${cl("round")} = v_next + 1, ${cl("counted")} = null${ctx.has("countLines", "countedAt") ? `, ${cl("countedAt")} = null` : ""} where ${cl("count")} = start_count_round.count;`
      : ""
  }
  return jsonb_build_object('countId', start_count_round.count, 'round', v_next + 1);
end;
$$;
${userGrant(`${fn("start_count_round")}(uuid)`)}`;
      })()
    : "";

  const serialAssetFns =
    ctx.flag("serialAssets", false) && ctx.installed("assets") && ctx.hasTable("serials")
      ? (() => {
          const assetsMod = ctx.of("assets");
          const serials = ctx.table("serials");
          const sr = columns(ctx, "serials");
          const assetCol = sr("asset");
          return `
-- Refuses an in_stock serial whose asset is not held by the organization (B2).
create or replace function ${fn("bsb_check_serial_asset_held")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ownership text;
begin
  if new.${sr("status")}::text = 'in_stock' and new.${assetCol} is not null then
    select a.ownership::text into v_ownership from ${assetsMod.table("assets")} a where a.id = new.${assetCol};
    if v_ownership is not null and v_ownership not in ('stock', 'owned', 'company') then
      ${fail("STOCK_SERIAL_NOT_HELD", "an in-stock serial must belong to an asset held by the organization", "55000")}
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists bsb_stock_serials_asset_held on ${serials};
create trigger bsb_stock_serials_asset_held
  before insert or update on ${serials}
  for each row execute function ${fn("bsb_check_serial_asset_held")}();

-- Receives a serialized asset unit in one transaction (B2).
create or replace function ${fn("receive_asset_unit")}(
  tenant ${ctx.idType},
  variant uuid,
  location uuid,
  serial text,
  asset jsonb,
  unit_cost bigint default null,
  reference_type text default null,
  reference_id text default null,
  idempotency_key text default null,
  effective_at timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_fp text;
  v_asset jsonb;
  v_asset_id uuid;
  v_movement uuid;
  v_result jsonb;
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("receive_asset_unit.tenant", adjust)}) then
    ${forbidden("not allowed to receive asset units")}
  end if;
  v_fp := md5(receive_asset_unit.variant::text || '|' || receive_asset_unit.location::text || '|' || receive_asset_unit.serial || '|' || coalesce(receive_asset_unit.unit_cost::text, ''));
  ${stockRequestGuardSql(ctx, {
    tenant: "receive_asset_unit.tenant",
    key: "receive_asset_unit.idempotency_key",
    fnName: "receive_asset_unit",
    fingerprint: "v_fp",
    returnExpr: "v_req.result",
  })}
  ${stockPeriodCheckSql(ctx, "receive_asset_unit.tenant", "coalesce(receive_asset_unit.effective_at, now())")}
  v_asset := ${assetsMod.fn("upsert_asset")}(receive_asset_unit.tenant, null, receive_asset_unit.asset);
  v_asset_id := (v_asset ->> 'id')::uuid;
  v_movement := ${fn("move_stock")}(
    receive_asset_unit.tenant,
    receive_asset_unit.variant,
    receive_asset_unit.location,
    1,
    'receipt',
    coalesce(receive_asset_unit.reference_type, 'asset_unit'),
    coalesce(receive_asset_unit.reference_id, v_asset_id::text),
    null,
    jsonb_strip_nulls(jsonb_build_object('serials', jsonb_build_array(receive_asset_unit.serial), 'unitCost', receive_asset_unit.unit_cost))
  );
  update ${serials}
    set ${assetCol} = v_asset_id${ctx.has("serials", "unitCost") ? `, ${sr("unitCost")} = coalesce(receive_asset_unit.unit_cost, ${sr("unitCost")})` : ""}
    where ${sr("variant")} = receive_asset_unit.variant and ${sr("serial")} = receive_asset_unit.serial;
  v_result := jsonb_build_object('assetId', v_asset_id, 'serial', receive_asset_unit.serial, 'movementId', v_movement);
  ${stockRequestSaveSql(ctx, {
    tenant: "receive_asset_unit.tenant",
    key: "receive_asset_unit.idempotency_key",
    fnName: "receive_asset_unit",
    fingerprint: "v_fp",
    resultJson: "v_result",
  })}
  return v_result;
end;
$$;
${userGrant(`${fn("receive_asset_unit")}(${ctx.idType}, uuid, uuid, text, jsonb, bigint, text, text, text, timestamptz)`)}

-- Hands over a serialized asset unit to a buyer or owner in one transaction (B2).
create or replace function ${fn("hand_over_asset_unit")}(
  asset_id uuid,
  owner_type text,
  owner_id text,
  reference_type text default null,
  reference_id text default null,
  idempotency_key text default null,
  effective_at timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_sr record;
  v_fp text;
  v_movement uuid;
  v_result jsonb;
begin
  select ${sr("tenant")} as tenant, ${sr("variant")} as variant, ${sr("location")} as location, ${sr("serial")} as serial
    into v_sr
    from ${serials}
    where ${assetCol} = hand_over_asset_unit.asset_id
    for update;
  if not found then
    ${fail("INVENTORY_SERIAL_NOT_FOUND", "serial for asset not found", "P0002")}
  end if;
  if not (${SERVICE_CALLER} or ${ctx.scope.can("v_sr.tenant", adjust)}) then
    ${forbidden("not allowed to hand over asset units")}
  end if;
  v_fp := md5(hand_over_asset_unit.asset_id::text || '|' || hand_over_asset_unit.owner_type || '|' || hand_over_asset_unit.owner_id);
  ${stockRequestGuardSql(ctx, {
    tenant: "v_sr.tenant",
    key: "hand_over_asset_unit.idempotency_key",
    fnName: "hand_over_asset_unit",
    fingerprint: "v_fp",
    returnExpr: "v_req.result",
  })}
  ${stockPeriodCheckSql(ctx, "v_sr.tenant", "coalesce(hand_over_asset_unit.effective_at, now())")}
  v_movement := ${fn("move_stock")}(
    v_sr.tenant,
    v_sr.variant,
    v_sr.location,
    -1,
    'sale',
    coalesce(hand_over_asset_unit.reference_type, 'asset_unit'),
    coalesce(hand_over_asset_unit.reference_id, hand_over_asset_unit.asset_id::text),
    null,
    jsonb_build_object('serials', jsonb_build_array(v_sr.serial))
  );
  perform ${assetsMod.fn("transfer_asset")}(
    hand_over_asset_unit.asset_id,
    'customer',
    hand_over_asset_unit.owner_type,
    hand_over_asset_unit.owner_id,
    null,
    coalesce(hand_over_asset_unit.effective_at, now())
  );
  v_result := jsonb_build_object('assetId', hand_over_asset_unit.asset_id, 'serial', v_sr.serial, 'movementId', v_movement);
  ${stockRequestSaveSql(ctx, {
    tenant: "v_sr.tenant",
    key: "hand_over_asset_unit.idempotency_key",
    fnName: "hand_over_asset_unit",
    fingerprint: "v_fp",
    resultJson: "v_result",
  })}
  return v_result;
end;
$$;
${userGrant(`${fn("hand_over_asset_unit")}(uuid, text, text, text, text, text, timestamptz)`)}

-- Takes a serialized asset unit back into stock in one transaction (B2).
create or replace function ${fn("take_back_asset_unit")}(
  asset_id uuid,
  location uuid,
  ownership text default 'stock',
  reference_type text default null,
  reference_id text default null,
  idempotency_key text default null,
  effective_at timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_sr record;
  v_fp text;
  v_movement uuid;
  v_result jsonb;
begin
  select ${sr("tenant")} as tenant, ${sr("variant")} as variant, ${sr("serial")} as serial
    into v_sr
    from ${serials}
    where ${assetCol} = take_back_asset_unit.asset_id
    for update;
  if not found then
    ${fail("INVENTORY_SERIAL_NOT_FOUND", "serial for asset not found", "P0002")}
  end if;
  if not (${SERVICE_CALLER} or ${ctx.scope.can("v_sr.tenant", adjust)}) then
    ${forbidden("not allowed to take back asset units")}
  end if;
  v_fp := md5(take_back_asset_unit.asset_id::text || '|' || take_back_asset_unit.location::text || '|' || take_back_asset_unit.ownership);
  ${stockRequestGuardSql(ctx, {
    tenant: "v_sr.tenant",
    key: "take_back_asset_unit.idempotency_key",
    fnName: "take_back_asset_unit",
    fingerprint: "v_fp",
    returnExpr: "v_req.result",
  })}
  ${stockPeriodCheckSql(ctx, "v_sr.tenant", "coalesce(take_back_asset_unit.effective_at, now())")}
  perform ${assetsMod.fn("transfer_asset")}(
    take_back_asset_unit.asset_id,
    take_back_asset_unit.ownership,
    null,
    null,
    null,
    coalesce(take_back_asset_unit.effective_at, now())
  );
  v_movement := ${fn("move_stock")}(
    v_sr.tenant,
    v_sr.variant,
    take_back_asset_unit.location,
    1,
    'return',
    coalesce(take_back_asset_unit.reference_type, 'asset_unit'),
    coalesce(take_back_asset_unit.reference_id, take_back_asset_unit.asset_id::text),
    null,
    jsonb_build_object('serials', jsonb_build_array(v_sr.serial))
  );
  v_result := jsonb_build_object('assetId', take_back_asset_unit.asset_id, 'serial', v_sr.serial, 'movementId', v_movement);
  ${stockRequestSaveSql(ctx, {
    tenant: "v_sr.tenant",
    key: "take_back_asset_unit.idempotency_key",
    fnName: "take_back_asset_unit",
    fingerprint: "v_fp",
    resultJson: "v_result",
  })}
  return v_result;
end;
$$;
${userGrant(`${fn("take_back_asset_unit")}(uuid, uuid, text, text, text, text, timestamptz)`)}`;
        })()
      : "";

  return [
    homeBinFn,
    reconcileIncomingFn,
    atpFn,
    originsFns,
    specificCostFns,
    supplierReturnFn,
    countRoundFn,
    serialAssetFns,
  ]
    .filter((part) => part !== "")
    .join("\n");
}

/** Contract entries for inventory extension functions (B2, B3, B4, B7, B8, B20, B23, B24). */
export function inventoryExtensionContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  return [
    ...(ctx.hasTable("levels") && ctx.has("levels", "homeBin")
      ? [
          {
            name: "set_home_bin",
            args: ["{id}", "uuid", "uuid", "uuid"],
            returns: "boolean",
          },
        ]
      : []),
    ...(ctx.hasTable("purchaseOrders") && ctx.hasTable("purchaseOrderLines")
      ? [
          {
            name: "reconcile_incoming",
            args: ["{id}", "uuid"],
            returns: "integer",
          },
          {
            name: "set_purchase_order_line_origins",
            args: ["uuid", "jsonb"],
            returns: "jsonb",
          },
          {
            name: "trace_purchase_demand",
            args: ["{id}", "text", "text", "text"],
            returns: "jsonb",
          },
          {
            name: "trace_purchase_order_line",
            args: ["uuid"],
            returns: "jsonb",
          },
          {
            name: "return_to_supplier",
            args: ["uuid", "numeric", "uuid", "text", "uuid", "text", "timestamptz"],
            returns: "jsonb",
          },
        ]
      : []),
    {
      name: "available_to_promise",
      args: ["{id}", "uuid", "uuid", "date"],
      returns: "jsonb",
    },
    ...(ctx.hasTable("serials")
      ? [
          {
            name: "add_serial_cost",
            args: ["uuid", "bigint", "text", "text", "timestamptz"],
            returns: "jsonb",
          },
          {
            name: "add_landed_cost",
            args: ["uuid", "bigint", "text", "text", "timestamptz"],
            returns: "jsonb",
          },
        ]
      : []),
    ...(ctx.hasTable("counts")
      ? [
          {
            name: "start_count_round",
            args: ["uuid"],
            returns: "jsonb",
          },
        ]
      : []),
    ...(ctx.flag("serialAssets", false) &&
    ctx.installed("assets") &&
    ctx.hasTable("serials")
      ? [
          {
            name: "receive_asset_unit",
            args: [
              "{id}",
              "uuid",
              "uuid",
              "text",
              "jsonb",
              "bigint",
              "text",
              "text",
              "text",
              "timestamptz",
            ],
            returns: "jsonb",
          },
          {
            name: "hand_over_asset_unit",
            args: ["uuid", "text", "text", "text", "text", "text", "timestamptz"],
            returns: "jsonb",
          },
          {
            name: "take_back_asset_unit",
            args: ["uuid", "uuid", "text", "text", "text", "text", "timestamptz"],
            returns: "jsonb",
          },
        ]
      : []),
  ];
}
