import type { ReadType } from "../../core/read-type.ts";
import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlRead } from "../reads.ts";

import { declareRead } from "../reads.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import { fail, userGrant } from "../shared.ts";

/** The raise for an invalid argument of a movement list. */
const invalid = (message: string): string =>
  fail("INVENTORY_INVALID", message, "22023");

// A local accessor, not inventory-stock's: the block client imports this file
// for its read shapes and would carry the stock functions along.
const columns =
  (ctx: BlockSqlContext, table: string) =>
  (column: string): string =>
    ctx.col(table, column);

/** What `inventory_overview` returns. */
export const INVENTORY_OVERVIEW_RESULT: ReadType = {
  levelCount: "number",
  lowStockCount: "number",
  lowStock: [
    {
      variantId: "text",
      locationId: "text",
      onHand: "text",
      available: "text",
      reorderPoint: "text",
      reorderQuantity: "text?",
      maxLevel: "text?",
      supplierType: "text?",
      supplierId: "text?",
      suggestedQuantity: "text?",
    },
  ],
  lowVariantCount: "number",
  lowVariants: [
    {
      variantId: "text",
      onHand: "text",
      available: "text",
      incoming: "text",
      reorderPoint: "text",
      reorderQuantity: "text?",
      maxLevel: "text?",
      supplierType: "text?",
      supplierId: "text?",
      suggestedQuantity: "text?",
    },
  ],
  expiring: [
    {
      lotId: "text",
      code: "text",
      variantId: "text",
      locationId: "text",
      expiresOn: "text",
      onHand: "text",
    },
  ],
};

export interface InventoryLowStock {
  readonly variantId: string;
  readonly locationId: string;
  /** Quantities are text, in the variant's unit. */
  readonly onHand: string;
  readonly available: string;
  readonly reorderPoint: string;
  /** How much to order: up to the maximum, else the reorder quantity. */
  readonly suggestedQuantity: string | null;
  readonly reorderQuantity: string | null;
  /** The level stock is ordered up to. */
  readonly maxLevel: string | null;
  /** The supplier the level is reordered from, a type and id of the app's. */
  readonly supplierType: string | null;
  readonly supplierId: string | null;
}

/**
 * A variant at or below its variant-wide reorder point (`options.reorder:
 * "variant"`). Quantities are summed over the variant's locations.
 */
export interface InventoryLowVariant {
  readonly variantId: string;
  readonly onHand: string;
  readonly available: string;
  readonly incoming: string;
  readonly reorderPoint: string;
  /** What to order: up to the maximum, else the reorder quantity. */
  readonly suggestedQuantity: string | null;
  readonly reorderQuantity: string | null;
  readonly maxLevel: string | null;
  readonly supplierType: string | null;
  readonly supplierId: string | null;
}

export interface InventoryExpiringLot {
  readonly lotId: string;
  readonly code: string;
  readonly variantId: string;
  readonly locationId: string;
  readonly expiresOn: string;
  readonly onHand: string;
}

/** What `inventory.overview` returns. */
export interface InventoryOverview {
  /** How many variant and location pairs hold a stock level. */
  readonly levelCount: number;
  /** All levels at or below their reorder point, not just the listed ones. */
  readonly lowStockCount: number;
  /** The emptiest levels first, up to `limit`. */
  readonly lowStock: readonly InventoryLowStock[];
  /**
   * All variants at or below their variant-wide reorder point; 0 without
   * `options.reorder: "variant"`.
   */
  readonly lowVariantCount: number;
  /** The emptiest of those variants first, up to `limit`. */
  readonly lowVariants: readonly InventoryLowVariant[];
  /** Lots with stock that expire within `expiryDays`, soonest first. */
  readonly expiring: readonly InventoryExpiringLot[];
}

export const INVENTORY_READS: readonly BlockSqlRead[] = [
  declareRead(
    "overview",
    "inventory_overview",
    {
      organizationId: { param: "tenant", type: "id" },
      limit: { param: "row_limit", type: "int", optional: true },
      expiryDays: { param: "expiry_days", type: "int", optional: true },
    },
    INVENTORY_OVERVIEW_RESULT,
    "The stock page in one call: how many levels exist, the levels and variants at or below their reorder point and the lots that expire soon.",
    ["levels", "lots", "buckets", "variantReorder"],
  ),
];

/**
 * The reorder fields of a level row: the quantity, maximum and supplier, and
 * what to order while the level is at or below its reorder point. The maximum
 * orders up to it, less what is available and incoming; without one the reorder
 * quantity is the suggestion (`greatest` skips a null, so the maximum is
 * checked first).
 */
export function reorderJson(ctx: BlockSqlContext, alias: string): string {
  const lv = columns(ctx, "levels");

  const col = (column: string): string =>
    ctx.has("levels", column) ? `${alias}.${lv(column)}` : "null::text";

  const max = ctx.has("levels", "maxLevel")
    ? `${alias}.${lv("maxLevel")}`
    : "null::numeric";

  const suggested = `case when ${alias}.${lv("reorderPoint")} is not null and ${alias}.${lv("available")} <= ${alias}.${lv("reorderPoint")}
      then case when ${max} is not null then greatest(${max} - ${alias}.${lv("available")} - ${alias}.${lv("incoming")}, 0) else ${alias}.${lv("reorderQuantity")} end end`;

  return `'reorderQuantity', ${alias}.${lv("reorderQuantity")}::text, 'maxLevel', ${max}::text,
    'supplierType', ${col("reorderSupplierType")}, 'supplierId', ${col("reorderSupplierId")},
    'suggestedQuantity', (${suggested})::text`;
}

/**
 * `inventory_overview`: a plpgsql function that runs as the caller, so row
 * security decides which levels the caller sees. Lots come from
 * `expiring_lots`, which checks the read permission itself.
 */
export function inventoryReads(ctx: BlockSqlContext): string {
  const fn = ctx.fn("inventory_overview");
  const lv = columns(ctx, "levels");
  const ledger = ctx.of("ledger");
  const transactions = ledger.table("transactions");
  const tx = (column: string): string => ledger.col("transactions", column);

  return `
-- The stock page in one call: the level count, the levels at or below their
-- reorder point (the emptiest first), the variants at or below their
-- variant-wide point (stock summed over the locations) and the lots that
-- expire soon.
create or replace function ${fn}(tenant ${ctx.idType}, row_limit integer default 20, expiry_days integer default 30)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_low jsonb;
  v_low_count integer;
  v_level_count integer;
  v_low_variants jsonb;
  v_low_variant_count integer;
  v_expiring jsonb;
begin
  select count(*)::integer into v_level_count
  from ${ctx.table("levels")} y where y.${lv("tenant")} = inventory_overview.tenant;

  select count(*)::integer into v_low_count
  from ${ctx.table("levels")} y
  where y.${lv("tenant")} = inventory_overview.tenant
    and y.${lv("reorderPoint")} is not null and y.${lv("available")} <= y.${lv("reorderPoint")};

  select coalesce(jsonb_agg(jsonb_build_object(
      'variantId', x.${lv("variant")}, 'locationId', x.${lv("location")},
      'onHand', x.${lv("onHand")}::text, 'available', x.${lv("available")}::text,
      'reorderPoint', x.${lv("reorderPoint")}::text, ${reorderJson(ctx, "x")})
    order by x.${lv("available")} - x.${lv("reorderPoint")}, x.${lv("variant")}, x.${lv("location")}), '[]'::jsonb)
  into v_low
  from (
    select * from ${ctx.table("levels")} y
    where y.${lv("tenant")} = inventory_overview.tenant
      and y.${lv("reorderPoint")} is not null and y.${lv("available")} <= y.${lv("reorderPoint")}
    order by y.${lv("available")} - y.${lv("reorderPoint")}, y.${lv("variant")}, y.${lv("location")}
    limit greatest(coalesce(inventory_overview.row_limit, 20), 0)
  ) x;

  ${lowVariantsSql(ctx, "inventory_overview")}

  ${
    ctx.hasTable("lots") && ctx.hasTable("buckets")
      ? `select coalesce(jsonb_agg(jsonb_build_object(
      'lotId', e ->> 'lotId', 'code', e ->> 'code', 'variantId', e ->> 'variantId',
      'locationId', e ->> 'locationId', 'expiresOn', e ->> 'expiresOn', 'onHand', e ->> 'onHand')), '[]'::jsonb)
  into v_expiring
  from jsonb_array_elements(${ctx.fn("expiring_lots")}(inventory_overview.tenant,
    current_date + greatest(coalesce(inventory_overview.expiry_days, 30), 0))) e;`
      : "v_expiring := '[]'::jsonb;"
  }

  return jsonb_build_object('levelCount', v_level_count, 'lowStockCount', v_low_count,
    'lowStock', v_low, 'lowVariantCount', v_low_variant_count, 'lowVariants', v_low_variants,
    'expiring', v_expiring);
end;
$$;
${userGrant(`${fn}(${ctx.idType}, integer, integer)`)}

-- Levels for the requested variants. A null variant list reads every level of
-- the organization; a list uses the level primary key and does not scan the rest.
create or replace function ${ctx.fn("inventory_levels")}(tenant ${ctx.idType}, variant_ids uuid[] default null, location_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'variantId', y.${lv("variant")},
    'locationId', y.${lv("location")},
    'onHand', y.${lv("onHand")}::text,
    'allocated', y.${lv("reserved")}::text,
    'available', y.${lv("available")}::text,
    'incoming', y.${lv("incoming")}::text,
    'reorderPoint', y.${lv("reorderPoint")}::text,
    ${reorderJson(ctx, "y")},
    'status', case
      when y.${lv("available")} <= 0 then 'out'
      when y.${lv("reorderPoint")} is not null and y.${lv("available")} <= y.${lv("reorderPoint")} then 'low'
      else 'in_stock'
    end
  )), '[]'::jsonb)
  from ${ctx.table("levels")} y
  where y.${lv("tenant")} = inventory_levels.tenant
    and (inventory_levels.variant_ids is null or y.${lv("variant")} = any (inventory_levels.variant_ids))
    and (inventory_levels.location_id is null or y.${lv("location")} = inventory_levels.location_id)
$$;
${userGrant(`${ctx.fn("inventory_levels")}(${ctx.idType}, uuid[], uuid)`)}

create or replace function ${ctx.fn("inventory_status_counts")}(tenant ${ctx.idType})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'inStock', count(*) filter (where y.${lv("available")} > 0 and (y.${lv("reorderPoint")} is null or y.${lv("available")} > y.${lv("reorderPoint")})),
    'low', count(*) filter (where y.${lv("reorderPoint")} is not null and y.${lv("available")} <= y.${lv("reorderPoint")} and y.${lv("available")} > 0),
    'out', count(*) filter (where y.${lv("available")} <= 0)
  )
  from ${ctx.table("levels")} y
  where y.${lv("tenant")} = inventory_status_counts.tenant
$$;
${userGrant(`${ctx.fn("inventory_status_counts")}(${ctx.idType})`)}

-- The stock movements, newest first. after is the id of the last movement of
-- the previous page, and the page continues strictly after it (keyset, no
-- offset).
drop function if exists ${ctx.fn("list_inventory_movements")}(${ctx.idType}, uuid, uuid, uuid, uuid, text, text, integer, integer);
create or replace function ${ctx.fn("list_inventory_movements")}(tenant ${ctx.idType}, variant uuid default null, location uuid default null, bin uuid default null, lot uuid default null, document_type text default null, document_id text default null, row_limit integer default 50, after uuid default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_at timestamptz;
begin
  if list_inventory_movements.after is not null then
    ${loadRecordUnguarded(
      `select y.${tx("effectiveAt")} into v_at from ${transactions} y
    where y.${tx("tenant")} = list_inventory_movements.tenant and y.${tx("id")} = list_inventory_movements.after
      and y.${tx("kind")} like 'stock.%';`,
      invalid("after is the id of the last movement of the previous page"),
      "row security",
      4,
    )}
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object(
    'id', x.${tx("id")},
    'kind', x.${tx("kind")},
    'variantId', x.${tx("metadata")} ->> 'variantId',
    'locationId', x.${tx("metadata")} ->> 'locationId',
    'binId', x.${tx("metadata")} ->> 'binId',
    'lotId', x.${tx("metadata")} ->> 'lotId',
    'quantity', x.${tx("metadata")} ->> 'quantity',
    'documentType', x.${tx("referenceType")},
    'documentId', x.${tx("referenceId")},
    'effectiveAt', x.${tx("effectiveAt")}
  ) order by x.${tx("effectiveAt")} desc, x.${tx("id")}), '[]'::jsonb)
  from (
    select *
    from ${transactions} y
    where y.${tx("tenant")} = list_inventory_movements.tenant
      and y.${tx("kind")} like 'stock.%'
      and (list_inventory_movements.variant is null or y.${tx("metadata")} ->> 'variantId' = list_inventory_movements.variant::text)
      and (list_inventory_movements.location is null or y.${tx("metadata")} ->> 'locationId' = list_inventory_movements.location::text)
      and (list_inventory_movements.bin is null or y.${tx("metadata")} ->> 'binId' = list_inventory_movements.bin::text)
      and (list_inventory_movements.lot is null or y.${tx("metadata")} ->> 'lotId' = list_inventory_movements.lot::text)
      and (list_inventory_movements.document_type is null or y.${tx("referenceType")} = list_inventory_movements.document_type)
      and (list_inventory_movements.document_id is null or y.${tx("referenceId")} = list_inventory_movements.document_id)
      and (list_inventory_movements.after is null or (y.${tx("effectiveAt")} <= v_at and (
        y.${tx("effectiveAt")} < v_at or y.${tx("id")} > list_inventory_movements.after)))
    order by y.${tx("effectiveAt")} desc, y.${tx("id")}
    limit least(greatest(coalesce(list_inventory_movements.row_limit, 50), 0), 200)
  ) x);
end;
$$;
${userGrant(`${ctx.fn("list_inventory_movements")}(${ctx.idType}, uuid, uuid, uuid, uuid, text, text, integer, uuid)`)}
`;
}

/**
 * PL/pgSQL for `inventory_overview` that fills `v_low_variant_count` and
 * `v_low_variants`: the variants whose summed available stock is at or below
 * their variant-wide point, the emptiest first. Zero and empty without the
 * table.
 */
function lowVariantsSql(ctx: BlockSqlContext, fn: string): string {
  if (!ctx.hasTable("variantReorder")) {
    return `v_low_variant_count := 0;
  v_low_variants := '[]'::jsonb;`;
  }

  const lv = columns(ctx, "levels");
  const r = columns(ctx, "variantReorder");
  const has = (column: string): boolean => ctx.has("variantReorder", column);

  const pick = (column: string, type: string): string =>
    has(column) ? `r.${r(column)}` : `null::${type}`;

  const totals = `(
    select ${pick("reorderPoint", "numeric")} as reorder_point, ${pick("reorderQuantity", "numeric")} as reorder_quantity,
      ${pick("maxLevel", "numeric")} as max_level, ${pick("reorderSupplierType", "text")} as supplier_type,
      ${pick("reorderSupplierId", "text")} as supplier_id,
      r.${r("variant")} as variant, coalesce(sum(y.${lv("onHand")}), 0) as on_hand,
      coalesce(sum(y.${lv("available")}), 0) as available, coalesce(sum(y.${lv("incoming")}), 0) as incoming
    from ${ctx.table("variantReorder")} r
    left join ${ctx.table("levels")} y on y.${lv("tenant")} = r.${r("tenant")} and y.${lv("variant")} = r.${r("variant")}
    where r.${r("tenant")} = ${fn}.tenant and r.${r("reorderPoint")} is not null
    group by 1, 2, 3, 4, 5, 6
  )`;

  return `select count(*)::integer into v_low_variant_count
  from ${totals} t where t.available <= t.reorder_point;

  select coalesce(jsonb_agg(jsonb_build_object(
      'variantId', t.variant, 'onHand', t.on_hand::text, 'available', t.available::text,
      'incoming', t.incoming::text, 'reorderPoint', t.reorder_point::text,
      'reorderQuantity', t.reorder_quantity::text, 'maxLevel', t.max_level::text,
      'supplierType', t.supplier_type, 'supplierId', t.supplier_id,
      'suggestedQuantity', (case when t.max_level is not null then greatest(t.max_level - t.available - t.incoming, 0) else t.reorder_quantity end)::text)
    order by t.available - t.reorder_point, t.variant), '[]'::jsonb)
  into v_low_variants
  from (
    select * from ${totals} t
    where t.available <= t.reorder_point
    order by t.available - t.reorder_point, t.variant
    limit greatest(coalesce(${fn}.row_limit, 20), 0)
  ) t;`;
}
