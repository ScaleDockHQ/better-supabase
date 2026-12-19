import type { ExtraColumn, BlockSqlContext } from "../context.ts";
import type { BlockSqlScope } from "../scope.ts";

import {
  AUTH_ROLE_SERVICE,
  loadRecord,
  permissionGuard,
  recordGuard,
  requireTouched,
} from "../record-guard.ts";
import {
  fail,
  serviceGrant,
  userGrant,
  withExtraFields,
  writeExtraColumns,
} from "../shared.ts";
import { variantTracked } from "./catalog-tracking.ts";
import {
  reorderSettingCheck,
  reorderUpsert,
  supplierCheck,
  variantReorderBranch,
  variantThreshold,
} from "./inventory-reorder.ts";
import {
  stockPeriodCheckSql,
  stockRequestGuardSql,
  stockRequestSaveSql,
} from "./inventory-request-guards.ts";

/** A function, so a client bundle that never renders SQL drops the call. */
const forbidden = (): string =>
  fail("INVENTORY_FORBIDDEN", "not allowed to change this inventory");

export interface InventoryNames {
  /** The block's scope checks. */
  readonly scope: BlockSqlScope;
  readonly fn: (name: string) => string;
  readonly manage: string;
  readonly read: string;
  readonly reserve: string;
  readonly purchase: string;
  /**
   * The columns your schema files add on the locations table, which
   * `upsert_location` writes from `fields`.
   */
  readonly extras: readonly ExtraColumn[];
}

/** The reasons `adjust_stock` accepts; the other functions write their own. */
const ADJUST_REASONS = [
  "adjustment",
  "damage",
  "loss",
  "return",
  "receipt",
  "scrap",
] as const;

/**
 * Refuses with `INVENTORY_FORBIDDEN` unless the caller holds `permission` in
 * `tenant`.
 */
export function guard(
  scope: BlockSqlScope,
  permission: string,
  tenant: string,
): string {
  return permissionGuard({
    scope,
    tenant,
    permission,
    refused: forbidden(),
    service: AUTH_ROLE_SERVICE,
  });
}

/**
 * The guard of an inventory function after it loads a record's organization
 * into `tenant`: a caller who can't read it gets `missing`, a reader without
 * `permission` gets `INVENTORY_FORBIDDEN`.
 */
export function recordAccess(
  names: InventoryNames,
  permission: string,
  tenant: string,
  missing: string,
): string {
  return recordGuard({
    scope: names.scope,
    tenant,
    read: names.read,
    write: permission,
    missing,
    forbidden: forbidden(),
    service: AUTH_ROLE_SERVICE,
  });
}

/**
 * A call of `move_stock`, which posts a stock movement to the ledger and
 * applies it to the level. Returns the ledger transaction id (`uuid`).
 */
export function moveStock(
  inventory: BlockSqlContext,
  values: {
    readonly tenant: string;
    readonly variant: string;
    readonly location: string;
    readonly quantity: string;
    readonly reason: string;
    readonly referenceType?: string;
    readonly referenceId?: string;
    readonly note?: string;
    /**
     * A `jsonb` expression with the bin, lot, serial numbers and unit cost of
     * the movement (ADR 0127).
     */
    readonly detail?: string;
  },
): string {
  return `${inventory.fn("move_stock")}(${values.tenant}, ${values.variant}, ${values.location}, ${values.quantity}, ${values.reason}, ${values.referenceType ?? "null"}, ${values.referenceId ?? "null"}, ${values.note ?? "null"}, ${values.detail ?? "null"})`;
}

/**
 * Whether the ledger has a stock account for a variant `match` accepts; `match`
 * gets the account's variant id as a `uuid` expression.
 */
export function stockHistory(
  inventory: BlockSqlContext,
  match: (variant: string) => string,
): string {
  const ledger = inventory.of("ledger");
  const a = columns(ledger, "accounts");

  return `exists (select 1 from ${ledger.table("accounts")} sa where sa.${a("managedBy")} = 'inventory' and sa.${a("kind")} = 'stock' and ${match(`(case when sa.${a("kind")} = 'stock' then (sa.${a("metadata")} ->> 'variantId')::uuid end)`)})`;
}

/** Column accessors for one logical table. */
export const columns =
  (ctx: BlockSqlContext, table: string) =>
  (column: string): string =>
    ctx.col(table, column);

/** Where stock locations live: inventory's own table, or the assets block's. */
export interface InventoryLocations {
  /** The quoted table. */
  readonly table: string;
  /** A quoted column: `id`, `tenant`, `code`, `name`, `kind` or `updatedAt`. */
  readonly col: (column: string) => string;
  /** Whether the location of `alias` (or the bare row) takes stock. */
  readonly active: (alias?: string) => string;
  /** The `set` clause that turns a location on or off. */
  readonly setActive: (value: string) => string;
  /** Whether the locations are the assets block's. */
  readonly shared: boolean;
}

/**
 * The stock locations. With `tables: { locations: null }` and `assets`
 * installed, stock lives at the assets block's locations, and an archived
 * location is an inactive one.
 */
export function locationsOf(ctx: BlockSqlContext): InventoryLocations {
  if (ctx.hasTable("locations")) {
    const l = columns(ctx, "locations");

    return {
      table: ctx.table("locations"),
      col: l,
      active: (alias) =>
        `${alias === undefined ? "" : `${alias}.`}${l("active")}`,
      setActive: (value) => `${l("active")} = ${value}`,
      shared: false,
    };
  }

  if (!ctx.installed("assets")) {
    throw new TypeError(
      "blocks.inventory.tables.locations is null, so stock lives at the assets block's locations; install assets",
    );
  }

  const assets = ctx.of("assets");

  if (assets.mode === "custom") {
    throw new TypeError(
      "blocks.inventory needs the assets locations table; assets can't be in custom mode",
    );
  }

  const l = columns(assets, "locations");

  return {
    table: assets.table("locations"),
    col: l,
    active: (alias) =>
      `(${alias === undefined ? "" : `${alias}.`}${l("archivedAt")} is null)`,
    setActive: (value) =>
      `${l("archivedAt")} = case when ${value} then null else coalesce(${l("archivedAt")}, now()) end`,
    shared: true,
  };
}

/**
 * Whether a variant's stock can't go below zero: catalog's `track_inventory` is
 * on and `allow_backorder` off.
 */
export function strict(ctx: BlockSqlContext, variant: string): string {
  const catalog = ctx.of("catalog");
  const v = columns(catalog, "variants");

  return `exists (select 1 from ${catalog.table("variants")} cv where cv.${v("id")} = ${variant} and ${variantTracked(catalog, "cv")} and not cv.${v("allowBackorder")})`;
}

/**
 * Raises unless the variant is in the tenant, so a level never joins a variant
 * and a location from two organizations.
 */
export function variantCheck(
  ctx: BlockSqlContext,
  variant: string,
  tenant: string,
): string {
  const catalog = ctx.of("catalog");
  const v = columns(catalog, "variants");

  return `if not exists (select 1 from ${catalog.table("variants")} cv where cv.${v("id")} = ${variant} and cv.${v("tenant")} = ${tenant}) then
    ${fail("INVENTORY_VARIANT_NOT_FOUND", "variant not found in this organization", "P0002")}
  end if;`;
}

/**
 * Records `stock.reorder_point_reached` when available drops to the reorder
 * point, and once more without a location when the variant's stock summed over
 * its locations drops to its variant-wide point.
 */
export function threshold(
  ctx: BlockSqlContext,
  values: {
    readonly tenant: string;
    readonly variant: string;
    readonly location: string;
    readonly before: string;
    readonly after: string;
    readonly point: string;
  },
): string {
  const record = ctx.record({
    type: "stock.reorder_point_reached",
    payload: `jsonb_build_object(
      'organizationId', ${values.tenant},
      'subjectType', 'product_variant',
      'subjectId', ${values.variant}::text,
      'variantId', ${values.variant},
      'locationId', ${values.location},
      'available', ${values.after}::text,
      'reorderPoint', ${values.point}::text
    )`,
    subject: `'stock-levels/' || ${values.variant}::text || '/' || ${values.location}::text`,
    tenant: values.tenant,
    audit: false,
  });

  if (record.trim() === "") {
    return "";
  }

  return `if ${values.point} is not null and ${values.before} > ${values.point} and ${values.after} <= ${values.point} then
    ${record}
  end if;${variantThreshold(ctx, values)}`;
}

/** Loads a location's tenant into `v_tenant`, raising when it doesn't exist. */
export function getLocation(ctx: BlockSqlContext, location: string): string {
  const loc = locationsOf(ctx);
  const l = loc.col;

  return `select x.${l("tenant")}, ${loc.active("x")} into v_tenant, v_active from ${loc.table} x where x.${l("id")} = ${location};
  if v_tenant is null then
    ${fail("INVENTORY_LOCATION_NOT_FOUND", "location not found", "P0002")}
  end if;`;
}

/** Creates the level row when missing and locks it. */
function lockLevel(
  ctx: BlockSqlContext,
  variant: string,
  location: string,
): string {
  const lv = columns(ctx, "levels");
  const levels = ctx.table("levels");

  return `insert into ${levels} (${lv("tenant")}, ${lv("variant")}, ${lv("location")})
  values (v_tenant, ${variant}, ${location})
  on conflict (${lv("variant")}, ${lv("location")}) do nothing;
  perform 1 from ${levels} x where x.${lv("variant")} = ${variant} and x.${lv("location")} = ${location} for update;`;
}

export function locationFunctions(
  ctx: BlockSqlContext,
  names: InventoryNames,
): string {
  const { fn } = names;
  const loc = locationsOf(ctx);
  const locations = loc.table;
  const l = loc.col;
  const r = columns(ctx, "reservations");
  const ledger = ctx.of("ledger");
  const la = columns(ledger, "accounts");
  const le = columns(ledger, "entries");

  return `
-- Creates a location (location null) or updates one, with the extra columns
-- in fields by name. Returns its id, code and active flag.
drop function if exists ${fn("upsert_location")}(${ctx.idType}, uuid, text, text, text);
create or replace function ${fn("upsert_location")}(tenant ${ctx.idType}, location uuid, code text, name text, kind text, fields jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := upsert_location.location;
  v_active boolean;
begin
  ${guard(names.scope, names.manage, "upsert_location.tenant")}
  if upsert_location.code is null or upsert_location.code !~ '^[A-Za-z0-9][A-Za-z0-9_.-]{0,39}$' then
    ${fail("INVENTORY_LOCATION_CODE_INVALID", "the code must be 1 to 40 letters, digits, dots, dashes or underscores", "22023")}
  end if;
  if coalesce(upsert_location.kind, 'warehouse') not in ('warehouse', 'store', 'virtual') then
    ${fail("INVENTORY_LOCATION_KIND_INVALID", "the kind must be warehouse, store or virtual", "22023")}
  end if;
  begin
    if v_id is null then
      insert into ${locations} (${l("tenant")}, ${l("code")}, ${l("name")}, ${l("kind")})
      values (upsert_location.tenant, upsert_location.code, upsert_location.name, coalesce(upsert_location.kind, 'warehouse'))
      returning ${l("id")}, ${loc.active()} into v_id, v_active;
    else
      ${requireTouched(
        `update ${locations} x set ${l("code")} = upsert_location.code, ${l("name")} = upsert_location.name,
        ${l("kind")} = coalesce(upsert_location.kind, x.${l("kind")}), ${l("updatedAt")} = now()
      where x.${l("id")} = upsert_location.location and x.${l("tenant")} = upsert_location.tenant
      returning ${loc.active("x")} into v_active;`,
        fail("INVENTORY_LOCATION_NOT_FOUND", "location not found", "P0002"),
        6,
      )}
    end if;
  exception when unique_violation then
    ${fail("INVENTORY_LOCATION_CODE_TAKEN", "another location has this code", "23505")}
  end;${writeExtraColumns(locations, names.extras, "upsert_location.fields", `x.${l("id")} = v_id`)}
  return ${
    names.extras.length === 0
      ? "jsonb_build_object('id', v_id, 'code', upsert_location.code, 'active', v_active)"
      : `(select ${withExtraFields("jsonb_build_object('id', v_id, 'code', upsert_location.code, 'active', v_active)", "x", names.extras)} from ${locations} x where x.${l("id")} = v_id)`
  };
end;
$$;
${userGrant(`${fn("upsert_location")}(${ctx.idType}, uuid, text, text, text, jsonb)`)}

-- Turns a location on or off. Reservations need an active location.
create or replace function ${fn("set_location_active")}(location uuid, active boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_active boolean;
begin
  ${getLocation(ctx, "set_location_active.location")}
  ${recordAccess(names, names.manage, "v_tenant", fail("INVENTORY_LOCATION_NOT_FOUND", "location not found", "P0002"))}
  update ${locations} x set ${loc.setActive("coalesce(set_location_active.active, true)")}, ${l("updatedAt")} = now()
  where x.${l("id")} = set_location_active.location;
  return true;
end;
$$;
${userGrant(`${fn("set_location_active")}(uuid, boolean)`)}

-- Deletes a location without stock history. Deactivate one that has some.
create or replace function ${fn("delete_location")}(location uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_active boolean;
begin
  select x.${l("tenant")} into v_tenant from ${locations} x where x.${l("id")} = delete_location.location;
  if v_tenant is null then
    return false;
  end if;
  ${recordAccess(names, names.manage, "v_tenant", "return false;")}
  if exists (select 1 from ${ledger.table("accounts")} x join ${ledger.table("entries")} y on y.${le("account")} = x.${la("id")}
      where x.${la("tenant")} = v_tenant and x.${la("managedBy")} = 'inventory' and x.${la("kind")} = 'stock'
        and x.${la("metadata")} ->> 'locationId' = delete_location.location::text)
    or exists (select 1 from ${ctx.table("reservations")} x where x.${r("location")} = delete_location.location and ${ctx.is("reservations", "status", `x.${r("status")}`, ["active"])}) then
    ${fail("INVENTORY_LOCATION_IN_USE", "the location has stock history; deactivate it instead", "23503")}
  end if;
  delete from ${locations} x where x.${l("id")} = delete_location.location;
  return true;
end;
$$;
${userGrant(`${fn("delete_location")}(uuid)`)}
`;
}

export function stockFunctions(
  ctx: BlockSqlContext,
  names: InventoryNames,
): string {
  const { fn } = names;
  const levels = ctx.table("levels");
  const buckets = ctx.table("buckets");
  const lv = columns(ctx, "levels");
  const k = columns(ctx, "buckets");
  const reasons = ADJUST_REASONS.map((reason) => `'${reason}'`).join(", ");

  // A null location writes the variant-wide setting (options.reorder "variant").
  const variant = (
    name: string,
    check: string,
    set: readonly (readonly [string, string])[],
  ): string =>
    variantReorderBranch(
      ctx,
      (tenant) =>
        recordAccess(
          names,
          names.manage,
          tenant,
          fail("INVENTORY_VARIANT_NOT_FOUND", "variant not found", "P0002"),
        ),
      name,
      check,
      set,
    );

  const levelUpsert = (
    name: string,
    set: readonly (readonly [string, string])[],
    upsert: string,
  ): string =>
    reorderUpsert(
      ctx,
      "levels",
      `x.${lv("variant")} = ${name}.variant and x.${lv("location")} = ${name}.location`,
      set,
      upsert,
    );

  const levelSettingCheck = (
    name: string,
    set: readonly (readonly [string, string])[],
  ): string =>
    reorderSettingCheck(
      ctx,
      "levels",
      `x.${lv("variant")} = ${name}.variant and x.${lv("location")} = ${name}.location`,
      set,
    );

  const pointCheck = `if set_reorder_point.reorder_point < 0 then
    ${fail("INVENTORY_QUANTITY_INVALID", "the reorder point must be zero or more", "22023")}
  end if;`;

  const quantityCheck = `if set_reorder_quantity.reorder_quantity is not null and set_reorder_quantity.reorder_quantity <= 0 then
    ${fail("INVENTORY_QUANTITY_INVALID", "the quantity must be greater than zero", "22023")}
  end if;`;

  return `
-- Adds or removes stock at a location through the ledger. detail names the
-- bin, lot, serial numbers or unit cost, as for move_stock. Returns the
-- movement id and the level's on-hand and available quantities.
drop function if exists ${fn("adjust_stock")}(uuid, uuid, integer, text, text);
drop function if exists ${fn("adjust_stock")}(uuid, uuid, numeric, text, text, jsonb);
create or replace function ${fn("adjust_stock")}(variant uuid, location uuid, quantity numeric, reason text, note text, detail jsonb default null, idempotency_key text default null, effective_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_active boolean;
  v_movement uuid;
  v_on_hand numeric;
  v_available numeric;
  v_fp text;
  v_result jsonb;
begin
  ${getLocation(ctx, "adjust_stock.location")}
  ${recordAccess(names, names.manage, "v_tenant", fail("INVENTORY_LOCATION_NOT_FOUND", "location not found", "P0002"))}
  ${variantCheck(ctx, "adjust_stock.variant", "v_tenant")}
  if adjust_stock.quantity is null or adjust_stock.quantity = 0 then
    ${fail("INVENTORY_QUANTITY_INVALID", "the quantity must not be zero", "22023")}
  end if;
  if adjust_stock.reason is null or adjust_stock.reason not in (${reasons}) then
    ${fail("INVENTORY_REASON_INVALID", `the reason must be one of ${ADJUST_REASONS.join(", ")}`, "22023")}
  end if;
  v_fp := md5(adjust_stock.variant::text || '|' || adjust_stock.location::text || '|' || adjust_stock.quantity::text || '|' || adjust_stock.reason || '|' || coalesce(adjust_stock.detail::text, ''));
  ${stockRequestGuardSql(ctx, {
    tenant: "v_tenant",
    key: "adjust_stock.idempotency_key",
    fnName: "adjust_stock",
    fingerprint: "v_fp",
    returnExpr: "v_req.result",
  })}
  ${stockPeriodCheckSql(ctx, "v_tenant", "coalesce(adjust_stock.effective_at, now())")}
  ${ctx.hook("before_stock_adjust", [
    ["uuid", "adjust_stock.variant"],
    ["uuid", "adjust_stock.location"],
    ["numeric", "adjust_stock.quantity"],
    ["text", "adjust_stock.reason"],
  ])}
  v_movement := ${moveStock(ctx, { tenant: "v_tenant", variant: "adjust_stock.variant", location: "adjust_stock.location", quantity: "adjust_stock.quantity", reason: "adjust_stock.reason", note: "adjust_stock.note", detail: "adjust_stock.detail" })};
  select x.${lv("onHand")}, x.${lv("available")} into v_on_hand, v_available from ${levels} x
  where x.${lv("variant")} = adjust_stock.variant and x.${lv("location")} = adjust_stock.location;
  ${ctx.record({
    type: "stock.adjusted",
    payload: `jsonb_build_object('organizationId', v_tenant, 'id', v_movement, 'variantId', adjust_stock.variant, 'locationId', adjust_stock.location, 'quantity', adjust_stock.quantity::text, 'reason', adjust_stock.reason, 'available', v_available::text)`,
    subject: `'stock-movements/' || v_movement::text`,
    tenant: "v_tenant",
    audit: false,
  })}
  ${ctx.hook("after_stock_adjust", [["uuid", "v_movement"]])}
  v_result := jsonb_build_object('movementId', v_movement, 'onHand', v_on_hand, 'available', v_available);
  ${stockRequestSaveSql(ctx, {
    tenant: "v_tenant",
    key: "adjust_stock.idempotency_key",
    fnName: "adjust_stock",
    fingerprint: "v_fp",
    resultJson: "v_result",
  })}
  return v_result;
end;
$$;
${userGrant(`${fn("adjust_stock")}(uuid, uuid, numeric, text, text, jsonb, text, timestamptz)`)}

-- Sets on-hand to a counted quantity, writing the difference to the ledger.
-- With a binId or lotId in detail it counts that bin or lot only; without,
-- the stock outside any bin or lot.
drop function if exists ${fn("count_stock")}(uuid, uuid, integer, text);
create or replace function ${fn("count_stock")}(variant uuid, location uuid, counted numeric, note text, detail jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_active boolean;
  v_movement uuid;
  v_delta numeric;
  v_available numeric;
  v_bin uuid := nullif(count_stock.detail ->> 'binId', '')::uuid;
  v_lot uuid := nullif(count_stock.detail ->> 'lotId', '')::uuid;
begin
  ${getLocation(ctx, "count_stock.location")}
  ${recordAccess(names, names.manage, "v_tenant", fail("INVENTORY_LOCATION_NOT_FOUND", "location not found", "P0002"))}
  ${variantCheck(ctx, "count_stock.variant", "v_tenant")}
  if count_stock.counted is null or count_stock.counted < 0 then
    ${fail("INVENTORY_QUANTITY_INVALID", "the counted quantity must be zero or more", "22023")}
  end if;
  ${lockLevel(ctx, "count_stock.variant", "count_stock.location")}
  if v_bin is null and v_lot is null then
    select count_stock.counted - x.${lv("onHand")} + coalesce((select sum(y.${k("onHand")}) from ${buckets} y
      where y.${k("variant")} = count_stock.variant and y.${k("location")} = count_stock.location), 0)
    into v_delta from ${levels} x
    where x.${lv("variant")} = count_stock.variant and x.${lv("location")} = count_stock.location;
  else
    v_delta := count_stock.counted - coalesce((select y.${k("onHand")} from ${buckets} y
      where y.${k("variant")} = count_stock.variant and y.${k("location")} = count_stock.location
        and y.${k("bin")} is not distinct from v_bin and y.${k("lot")} is not distinct from v_lot), 0);
  end if;
  if v_delta <> 0 then
    v_movement := ${moveStock(ctx, { tenant: "v_tenant", variant: "count_stock.variant", location: "count_stock.location", quantity: "v_delta", reason: "'count'", note: "count_stock.note", detail: "jsonb_strip_nulls(jsonb_build_object('binId', v_bin, 'lotId', v_lot, 'serials', count_stock.detail -> 'serials'))" })};
    select x.${lv("available")} into v_available from ${levels} x
    where x.${lv("variant")} = count_stock.variant and x.${lv("location")} = count_stock.location;
    ${ctx.record({
      type: "stock.adjusted",
      payload: `jsonb_build_object('organizationId', v_tenant, 'id', v_movement, 'variantId', count_stock.variant, 'locationId', count_stock.location, 'quantity', v_delta::text, 'reason', 'count', 'available', v_available::text)`,
      subject: `'stock-movements/' || v_movement::text`,
      tenant: "v_tenant",
      audit: false,
    })}
  end if;
  return jsonb_build_object('movementId', v_movement, 'delta', v_delta, 'onHand', count_stock.counted);
end;
$$;
${userGrant(`${fn("count_stock")}(uuid, uuid, numeric, text, jsonb)`)}

-- Sets the available quantity at or below which stock.reorder_point_reached fires.
drop function if exists ${fn("set_reorder_point")}(uuid, uuid, integer);
create or replace function ${fn("set_reorder_point")}(variant uuid, location uuid, reorder_point numeric)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_active boolean;
begin
  ${variant("set_reorder_point", pointCheck, [["reorderPoint", "set_reorder_point.reorder_point"]])}${getLocation(ctx, "set_reorder_point.location")}
  ${recordAccess(names, names.manage, "v_tenant", fail("INVENTORY_LOCATION_NOT_FOUND", "location not found", "P0002"))}
  ${variantCheck(ctx, "set_reorder_point.variant", "v_tenant")}
  ${pointCheck}${levelSettingCheck("set_reorder_point", [["reorderPoint", "set_reorder_point.reorder_point"]])}
  ${levelUpsert(
    "set_reorder_point",
    [["reorderPoint", "set_reorder_point.reorder_point"]],
    `insert into ${levels} as x (${lv("tenant")}, ${lv("variant")}, ${lv("location")}, ${lv("reorderPoint")})
  values (v_tenant, set_reorder_point.variant, set_reorder_point.location, set_reorder_point.reorder_point)
  on conflict (${lv("variant")}, ${lv("location")}) do update
    set ${lv("reorderPoint")} = excluded.${lv("reorderPoint")}, ${lv("updatedAt")} = now();`,
  )}
  return true;
end;
$$;
${userGrant(`${fn("set_reorder_point")}(uuid, uuid, numeric)`)}

create or replace function ${fn("set_reorder_quantity")}(variant uuid, location uuid, reorder_quantity numeric)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_active boolean;
begin
  ${variant("set_reorder_quantity", quantityCheck, [["reorderQuantity", "set_reorder_quantity.reorder_quantity"]])}${getLocation(ctx, "set_reorder_quantity.location")}
  ${recordAccess(names, names.manage, "v_tenant", fail("INVENTORY_LOCATION_NOT_FOUND", "location not found", "P0002"))}
  ${variantCheck(ctx, "set_reorder_quantity.variant", "v_tenant")}
  ${quantityCheck}${levelSettingCheck("set_reorder_quantity", [["reorderQuantity", "set_reorder_quantity.reorder_quantity"]])}
  ${levelUpsert(
    "set_reorder_quantity",
    [["reorderQuantity", "set_reorder_quantity.reorder_quantity"]],
    `insert into ${levels} as x (${lv("tenant")}, ${lv("variant")}, ${lv("location")}, ${lv("reorderQuantity")})
  values (v_tenant, set_reorder_quantity.variant, set_reorder_quantity.location, set_reorder_quantity.reorder_quantity)
  on conflict (${lv("variant")}, ${lv("location")}) do update
    set ${lv("reorderQuantity")} = excluded.${lv("reorderQuantity")}, ${lv("updatedAt")} = now();`,
  )}
  return true;
end;
$$;
${userGrant(`${fn("set_reorder_quantity")}(uuid, uuid, numeric)`)}
${reorderSetters(ctx, names)}`;
}

/**
 * `set_reorder_maximum` and `set_reorder_supplier`, for the levels whose
 * columns the app keeps.
 */
function reorderSetters(ctx: BlockSqlContext, names: InventoryNames): string {
  const { fn } = names;
  const levels = ctx.table("levels");
  const lv = columns(ctx, "levels");

  const setter = (
    name: string,
    params: string,
    types: string,
    check: string,
    set: readonly (readonly [string, string])[],
  ): string => `
create or replace function ${fn(name)}(variant uuid, location uuid, ${params})
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_active boolean;
begin
  ${variantReorderBranch(ctx, (tenant) => recordAccess(names, names.manage, tenant, fail("INVENTORY_VARIANT_NOT_FOUND", "variant not found", "P0002")), name, check, set)}${getLocation(ctx, `${name}.location`)}
  ${recordAccess(names, names.manage, "v_tenant", fail("INVENTORY_LOCATION_NOT_FOUND", "location not found", "P0002"))}
  ${variantCheck(ctx, `${name}.variant`, "v_tenant")}
  ${check}${reorderSettingCheck(ctx, "levels", `x.${lv("variant")} = ${name}.variant and x.${lv("location")} = ${name}.location`, set)}
  ${reorderUpsert(
    ctx,
    "levels",
    `x.${lv("variant")} = ${name}.variant and x.${lv("location")} = ${name}.location`,
    set,
    `insert into ${levels} as x (${lv("tenant")}, ${lv("variant")}, ${lv("location")}, ${set.map(([column]) => lv(column)).join(", ")})
  values (v_tenant, ${name}.variant, ${name}.location, ${set.map(([, value]) => value).join(", ")})
  on conflict (${lv("variant")}, ${lv("location")}) do update
    set ${set.map(([column]) => `${lv(column)} = excluded.${lv(column)}`).join(", ")}, ${lv("updatedAt")} = now();`,
  )}
  return true;
end;
$$;
${userGrant(`${fn(name)}(uuid, uuid, ${types})`)}
`;

  const maximum = ctx.has("levels", "maxLevel")
    ? `
-- Sets the level stock is ordered up to: the suggested quantity of a low level
-- is the maximum less what is available and incoming. Null clears it.${setter(
        "set_reorder_maximum",
        "max_level numeric",
        "numeric",
        `if set_reorder_maximum.max_level is not null and set_reorder_maximum.max_level <= 0 then
    ${fail("INVENTORY_QUANTITY_INVALID", "the maximum must be greater than zero", "22023")}
  end if;`,
        [["maxLevel", "set_reorder_maximum.max_level"]],
      )}`
    : "";

  const supplier =
    ctx.has("levels", "reorderSupplierType") &&
    ctx.has("levels", "reorderSupplierId")
      ? `
-- Sets the supplier a level is reordered from, as a type and id of the app's.
-- A type in config.recordTypes must name a record of the level's organization.
-- Both null clear it.${setter(
          "set_reorder_supplier",
          "supplier_type text, supplier_id text",
          "text, text",
          `if (set_reorder_supplier.supplier_type is null) <> (set_reorder_supplier.supplier_id is null) then
    ${fail("INVENTORY_SUPPLIER_INVALID", "supplier_type and supplier_id go together", "22023")}
  end if;${supplierCheck(ctx, "set_reorder_supplier.supplier_type", "set_reorder_supplier.supplier_id", "v_tenant")}`,
          [
            ["reorderSupplierType", "set_reorder_supplier.supplier_type"],
            ["reorderSupplierId", "set_reorder_supplier.supplier_id"],
          ],
        )}`
      : "";

  return `${maximum}${supplier}`;
}

export function reservationFunctions(
  ctx: BlockSqlContext,
  names: InventoryNames,
): string {
  const { fn } = names;
  const levels = ctx.table("levels");
  const reservations = ctx.table("reservations");
  const lv = columns(ctx, "levels");
  const r = columns(ctx, "reservations");

  const releaseLevel = (
    variant: string,
    location: string,
    quantity: string,
  ): string =>
    `update ${levels} x set ${lv("reserved")} = greatest(x.${lv("reserved")} - ${quantity}, 0), ${lv("updatedAt")} = now()
  where x.${lv("variant")} = ${variant} and x.${lv("location")} = ${location};`;

  const released = (row: string, reason: string): string =>
    ctx.record({
      type: "reservation.released",
      payload: `jsonb_build_object('organizationId', ${row}tenant, 'id', ${row}id, 'variantId', ${row}variant, 'locationId', ${row}location, 'quantity', ${row}quantity::text, 'reason', '${reason}')`,
      subject: `'stock-reservations/' || ${row}id::text`,
      tenant: `${row}tenant`,
      audit: false,
    });

  return `
-- Holds stock for a cart or an order until expires_at (15 minutes by default).
-- Releases the level's expired reservations first. Returns the reservation id,
-- its expiry and the level's available quantity.
drop function if exists ${fn("reserve_stock")}(uuid, uuid, integer, text, text, timestamptz);
create or replace function ${fn("reserve_stock")}(variant uuid, location uuid, quantity numeric, reference_type text, reference_id text, expires_at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_active boolean;
  v_id uuid;
  v_before numeric;
  v_after numeric;
  v_point numeric;
  v_expires timestamptz := coalesce(reserve_stock.expires_at, now() + interval '15 minutes');
begin
  ${getLocation(ctx, "reserve_stock.location")}
  ${recordAccess(names, names.reserve, "v_tenant", fail("INVENTORY_LOCATION_NOT_FOUND", "location not found", "P0002"))}
  if not v_active then
    ${fail("INVENTORY_LOCATION_INACTIVE", "the location is inactive", "55000")}
  end if;
  ${variantCheck(ctx, "reserve_stock.variant", "v_tenant")}
  if reserve_stock.quantity is null or reserve_stock.quantity <= 0 then
    ${fail("INVENTORY_QUANTITY_INVALID", "the quantity must be greater than zero", "22023")}
  end if;
  if v_expires <= now() then
    ${fail("INVENTORY_EXPIRY_INVALID", "the reservation must expire in the future", "22023")}
  end if;
  ${ctx.hook("before_stock_reserve", [
    ["uuid", "reserve_stock.variant"],
    ["uuid", "reserve_stock.location"],
    ["numeric", "reserve_stock.quantity"],
    ["text", "reserve_stock.reference_type"],
    ["text", "reserve_stock.reference_id"],
  ])}
  ${lockLevel(ctx, "reserve_stock.variant", "reserve_stock.location")}
  with expired as (
    update ${reservations} x set ${r("status")} = ${ctx.value("reservations", "status", "expired")}, ${r("updatedAt")} = now()
    where x.${r("variant")} = reserve_stock.variant and x.${r("location")} = reserve_stock.location
      and ${ctx.is("reservations", "status", `x.${r("status")}`, ["active"])} and x.${r("expiresAt")} <= now()
    returning x.${r("quantity")} as quantity
  )
  update ${levels} x set ${lv("reserved")} = greatest(x.${lv("reserved")} - (select coalesce(sum(e.quantity), 0) from expired e), 0)
  where x.${lv("variant")} = reserve_stock.variant and x.${lv("location")} = reserve_stock.location;
  select x.${lv("available")}, x.${lv("reorderPoint")} into v_before, v_point from ${levels} x
  where x.${lv("variant")} = reserve_stock.variant and x.${lv("location")} = reserve_stock.location;
  if v_before < reserve_stock.quantity and ${strict(ctx, "reserve_stock.variant")} then
    ${fail("INVENTORY_INSUFFICIENT", "not enough stock available", "23514")}
  end if;
  insert into ${reservations} (${r("tenant")}, ${r("variant")}, ${r("location")}, ${r("quantity")}, ${r("referenceType")}, ${r("referenceId")}, ${r("expiresAt")})
  values (v_tenant, reserve_stock.variant, reserve_stock.location, reserve_stock.quantity, reserve_stock.reference_type, reserve_stock.reference_id, v_expires)
  returning ${r("id")} into v_id;
  update ${levels} x set ${lv("reserved")} = x.${lv("reserved")} + reserve_stock.quantity, ${lv("updatedAt")} = now()
  where x.${lv("variant")} = reserve_stock.variant and x.${lv("location")} = reserve_stock.location
  returning x.${lv("available")} into v_after;
  ${threshold(ctx, {
    tenant: "v_tenant",
    variant: "reserve_stock.variant",
    location: "reserve_stock.location",
    before: "v_before",
    after: "v_after",
    point: "v_point",
  })}
  ${ctx.record({
    type: "reservation.created",
    payload: `jsonb_build_object('organizationId', v_tenant, 'id', v_id, 'variantId', reserve_stock.variant, 'locationId', reserve_stock.location, 'quantity', reserve_stock.quantity::text)`,
    subject: `'stock-reservations/' || v_id::text`,
    tenant: "v_tenant",
    audit: false,
  })}
  ${ctx.hook("after_stock_reserve", [["uuid", "v_id"]])}
  return jsonb_build_object('id', v_id, 'expiresAt', v_expires, 'available', v_after);
end;
$$;
${userGrant(`${fn("reserve_stock")}(uuid, uuid, numeric, text, text, timestamptz)`)}

-- Turns an active reservation into a sale: the ledger takes the stock out.
create or replace function ${fn("commit_reservation")}(reservation uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_movement uuid;
begin
  ${loadRecord(
    `select x.${r("tenant")} as tenant, x.${r("variant")} as variant, x.${r("location")} as location,
    x.${r("quantity")} as quantity, ${ctx.label("reservations", "status", `x.${r("status")}`)} as status, x.${r("expiresAt")} as expires_at,
    x.${r("referenceType")} as reference_type, x.${r("referenceId")} as reference_id
  into v_row from ${reservations} x where x.${r("id")} = commit_reservation.reservation for update;`,
    fail("INVENTORY_RESERVATION_NOT_FOUND", "reservation not found", "P0002"),
    recordAccess(
      names,
      names.reserve,
      "v_row.tenant",
      fail("INVENTORY_RESERVATION_NOT_FOUND", "reservation not found", "P0002"),
    ),
  )}
  if v_row.status <> 'active' then
    ${fail("INVENTORY_RESERVATION_CLOSED", "the reservation is no longer active", "55000")}
  end if;
  if v_row.expires_at <= now() then
    ${fail("INVENTORY_RESERVATION_EXPIRED", "the reservation has expired", "55000")}
  end if;
  ${releaseLevel("v_row.variant", "v_row.location", "v_row.quantity")}
  update ${reservations} x set ${r("status")} = ${ctx.value("reservations", "status", "committed")}, ${r("updatedAt")} = now()
  where x.${r("id")} = commit_reservation.reservation;
  v_movement := ${moveStock(ctx, { tenant: "v_row.tenant", variant: "v_row.variant", location: "v_row.location", quantity: "-v_row.quantity", reason: "'sale'", referenceType: "v_row.reference_type", referenceId: "v_row.reference_id" })};
  ${ctx.record({
    type: "reservation.committed",
    payload: `jsonb_build_object('organizationId', v_row.tenant, 'id', commit_reservation.reservation, 'variantId', v_row.variant, 'locationId', v_row.location, 'quantity', v_row.quantity::text)`,
    subject: `'stock-reservations/' || commit_reservation.reservation::text`,
    tenant: "v_row.tenant",
    audit: false,
  })}
  return jsonb_build_object('id', commit_reservation.reservation, 'movementId', v_movement);
end;
$$;
${userGrant(`${fn("commit_reservation")}(uuid)`)}

-- Gives an active reservation's stock back. False when it isn't active.
create or replace function ${fn("release_reservation")}(reservation uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
begin
  ${loadRecord(
    `select x.${r("id")} as id, x.${r("tenant")} as tenant, x.${r("variant")} as variant, x.${r("location")} as location,
    x.${r("quantity")} as quantity, ${ctx.label("reservations", "status", `x.${r("status")}`)} as status
  into v_row from ${reservations} x where x.${r("id")} = release_reservation.reservation for update;`,
    "return false;",
    recordAccess(names, names.reserve, "v_row.tenant", "return false;"),
  )}
  if v_row.status <> 'active' then
    return false;
  end if;
  ${releaseLevel("v_row.variant", "v_row.location", "v_row.quantity")}
  update ${reservations} x set ${r("status")} = ${ctx.value("reservations", "status", "released")}, ${r("updatedAt")} = now()
  where x.${r("id")} = release_reservation.reservation;
  ${released("v_row.", "released")}
  return true;
end;
$$;
${userGrant(`${fn("release_reservation")}(uuid)`)}

-- Releases active reservations past their expiry, oldest first, up to
-- max_rows. Service only; run it on a schedule. Returns how many it released.
create or replace function ${fn("expire_reservations")}(max_rows integer)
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
    select x.${r("id")} as id, x.${r("tenant")} as tenant, x.${r("variant")} as variant,
      x.${r("location")} as location, x.${r("quantity")} as quantity
    from ${reservations} x
    where ${ctx.is("reservations", "status", `x.${r("status")}`, ["active"])} and x.${r("expiresAt")} <= now()
    order by x.${r("expiresAt")}
    limit greatest(coalesce(expire_reservations.max_rows, 500), 1)
    for update skip locked
  loop
    update ${reservations} x set ${r("status")} = ${ctx.value("reservations", "status", "expired")}, ${r("updatedAt")} = now() where x.${r("id")} = v_row.id;
    ${releaseLevel("v_row.variant", "v_row.location", "v_row.quantity")}
    ${released("v_row.", "expired")}
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
${serviceGrant(`${fn("expire_reservations")}(integer)`)}
`;
}
