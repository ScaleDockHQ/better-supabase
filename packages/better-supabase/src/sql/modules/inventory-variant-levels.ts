import type { BlockSqlContext } from "../context.ts";

import { userGrant } from "../shared.ts";
import { columns, locationsOf } from "./inventory-stock.ts";

/**
 * `inventory_variant_levels`: stock per variant summed over its active
 * locations, for a product list that shows one row per variant. It runs as the
 * caller, so row level security decides which levels and allocations count.
 */
export function inventoryVariantLevels(ctx: BlockSqlContext): string {
  const fn = ctx.fn("inventory_variant_levels");
  const lv = columns(ctx, "levels");
  const loc = locationsOf(ctx);

  const backorders = ctx.hasTable("allocations")
    ? (() => {
        const a = columns(ctx, "allocations");

        return `
  backorders as (
    select x.${a("variant")} as variant, sum(x.${a("backordered")}) as quantity
    from ${ctx.table("allocations")} x
    where x.${a("tenant")} = $1 and x.${a("variant")} = any ($2)
      and x.${a("status")} = 'open'
    group by x.${a("variant")}
  ),`;
      })()
    : `
  backorders as (select null::uuid as variant, 0::numeric as quantity where false),`;

  const reorder = ctx.hasTable("variantReorder")
    ? (() => {
        const r = columns(ctx, "variantReorder");

        return `
  points as (
    select r.${r("variant")} as variant, r.${r("reorderPoint")} as reorder_point
    from ${ctx.table("variantReorder")} r
    where r.${r("tenant")} = $1 and r.${r("variant")} = any ($2)
  ),`;
      })()
    : `
  points as (select null::uuid as variant, null::numeric as reorder_point where false),`;

  return `
-- Stock per variant, summed over the locations that take stock: on hand,
-- allocated (reserved and held), available, backordered (what open
-- allocations still wait for), incoming and the reorder point (the variant-wide
-- one, else the sum of the level points), with a status: backordered, out, low
-- or in_stock. One entry per requested variant, in the order of the ids, zero
-- for a variant without stock. Runs as the caller.
create or replace function ${fn}(tenant ${ctx.idType}, variant_ids uuid[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with wanted as (
    select w.id, min(w.n) as n
    from unnest($2) with ordinality as w(id, n)
    where w.id is not null
    group by w.id
  ),
  stock as (
    select y.${lv("variant")} as variant, sum(y.${lv("onHand")}) as on_hand,
      sum(y.${lv("reserved")} + y.${lv("held")}) as allocated, sum(y.${lv("available")}) as available,
      sum(y.${lv("incoming")}) as incoming, sum(y.${lv("reorderPoint")}) as reorder_point
    from ${ctx.table("levels")} y
    join ${loc.table} l on l.${loc.col("id")} = y.${lv("location")} and ${loc.active("l")}
    where y.${lv("tenant")} = $1 and y.${lv("variant")} = any ($2)
    group by y.${lv("variant")}
  ),${backorders}${reorder}
  levels as (
    select wanted.id as variant, wanted.n,
      coalesce(stock.on_hand, 0) as on_hand, coalesce(stock.allocated, 0) as allocated,
      coalesce(stock.available, 0) as available, coalesce(backorders.quantity, 0) as backordered,
      coalesce(stock.incoming, 0) as incoming, coalesce(points.reorder_point, stock.reorder_point) as reorder_point
    from wanted
    left join stock on stock.variant = wanted.id
    left join backorders on backorders.variant = wanted.id
    left join points on points.variant = wanted.id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'variantId', levels.variant,
    'onHand', levels.on_hand::text,
    'allocated', levels.allocated::text,
    'available', levels.available::text,
    'backordered', levels.backordered::text,
    'incoming', levels.incoming::text,
    'reorderPoint', levels.reorder_point::text,
    'status', case
      when levels.backordered > 0 then 'backordered'
      when levels.available <= 0 then 'out'
      when levels.reorder_point is not null and levels.available <= levels.reorder_point then 'low'
      else 'in_stock'
    end
  ) order by levels.n), '[]'::jsonb)
  from levels
$$;
${userGrant(`${fn}(${ctx.idType}, uuid[])`)}
`;
}
