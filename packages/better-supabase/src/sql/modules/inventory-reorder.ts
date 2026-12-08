import type { BlockSqlContext, BlockSqlTableSpec } from "../context.ts";

import { fail, lockTable } from "../shared.ts";

/** Column accessors for one logical table. */
const columns =
  (ctx: BlockSqlContext, table: string) =>
  (column: string): string =>
    ctx.col(table, column);

/**
 * The variant-wide reorder settings: one row per variant, compared with the
 * variant's available stock summed over all its locations. The table exists
 * only with `options.reorder: "variant"`.
 */
export const VARIANT_REORDER_TABLE: BlockSqlTableSpec = {
  name: "stock_reorder_settings",
  app: {},
  optionalTable: true,
  omitUnless: { option: "reorder", value: "variant" },
  lifecycle: { tenant: "tenant", export: true },
  columns: {
    tenant: "tenant_id",
    variant: "variant_id",
    reorderPoint: "reorder_point",
    reorderQuantity: "reorder_quantity",
    maxLevel: "max_level",
    reorderSupplierType: "reorder_supplier_type",
    reorderSupplierId: "reorder_supplier_id",
    updatedAt: "updated_at",
  },
  optional: [
    "reorderQuantity",
    "maxLevel",
    "reorderSupplierType",
    "reorderSupplierId",
  ],
};

/** Whether the block keeps variant-wide reorder settings. */
export const variantReorder = (ctx: BlockSqlContext): boolean =>
  ctx.hasTable("variantReorder");

/**
 * The variant-wide settings table, in `tables()` of inventory. `quantity` is
 * the quantity type of every stock column.
 */
export function variantReorderTable(
  ctx: BlockSqlContext,
  read: (table: string) => string,
  variants: string,
  quantity: string,
): string {
  if (!variantReorder(ctx)) {
    return "";
  }

  const t = ctx.table("variantReorder");
  const r = columns(ctx, "variantReorder");
  const name = ctx.tableName("variantReorder").name;
  const has = (column: string): boolean => ctx.has("variantReorder", column);

  const optional = [
    has("reorderQuantity")
      ? `\n  ${r("reorderQuantity")} ${quantity} check (${r("reorderQuantity")} > 0),`
      : "",
    has("maxLevel")
      ? `\n  ${r("maxLevel")} ${quantity} check (${r("maxLevel")} > 0),`
      : "",
    has("reorderSupplierType") && has("reorderSupplierId")
      ? `\n  ${r("reorderSupplierType")} text,\n  ${r("reorderSupplierId")} text,\n  check ((${r("reorderSupplierType")} is null) = (${r("reorderSupplierId")} is null)),`
      : "",
  ].join("");

  return `
-- A reorder setting per variant across all its locations: the variant is low
-- when its available stock summed over the locations drops to the point.
create table if not exists ${t} (
  ${r("tenant")} ${ctx.idType} not null,
  ${r("variant")} uuid primary key references ${variants},
  ${r("reorderPoint")} ${quantity} check (${r("reorderPoint")} >= 0),${optional}
  ${r("updatedAt")} timestamptz not null default now()
);
create index if not exists ${name}_tenant_idx on ${t} (${r("tenant")}, ${r("variant")});
${lockTable(t, { read: true })}
${read("variantReorder")}
`;
}

/**
 * The branch of a `set_reorder_*` function that writes the variant-wide setting
 * when `location` is null. `guard` checks the manage permission. Empty without
 * the table, or when the app's table lacks one of the columns, so a null
 * location then fails as before.
 */
export function variantReorderBranch(
  ctx: BlockSqlContext,
  guard: (tenant: string) => string,
  name: string,
  check: string,
  set: readonly (readonly [string, string])[],
): string {
  if (
    !variantReorder(ctx) ||
    !set.every(([column]) => ctx.has("variantReorder", column))
  ) {
    return "";
  }

  const catalog = ctx.of("catalog");
  const v = columns(catalog, "variants");
  const r = columns(ctx, "variantReorder");
  const cols = set.map(([column]) => r(column));

  return `if ${name}.location is null then
    select cv.${v("tenant")} into v_tenant from ${catalog.table("variants")} cv where cv.${v("id")} = ${name}.variant;
    if v_tenant is null then
      ${fail("INVENTORY_VARIANT_NOT_FOUND", "variant not found", "P0002")}
    end if;
    ${guard("v_tenant")}
    ${check}
    insert into ${ctx.table("variantReorder")} as x (${r("tenant")}, ${r("variant")}, ${cols.join(", ")})
    values (v_tenant, ${name}.variant, ${set.map(([, value]) => value).join(", ")})
    on conflict (${r("variant")}) do update
      set ${cols.map((column) => `${column} = excluded.${column}`).join(", ")}, ${r("updatedAt")} = now();
    return true;
  end if;
  `;
}

/** A variant's available stock summed over its locations, as a subquery. */
function variantTotal(
  ctx: BlockSqlContext,
  tenant: string,
  variant: string,
): string {
  const lv = columns(ctx, "levels");

  return `(select coalesce(sum(y.${lv("available")}), 0) from ${ctx.table("levels")} y where y.${lv("tenant")} = ${tenant} and y.${lv("variant")} = ${variant})`;
}

/**
 * Records `stock.reorder_point_reached` without a location when a change at one
 * level takes the variant's summed available stock to its variant-wide point.
 * `before` and `after` are the changed level's available stock.
 */
export function variantThreshold(
  ctx: BlockSqlContext,
  values: {
    readonly tenant: string;
    readonly variant: string;
    readonly before: string;
    readonly after: string;
  },
): string {
  if (!variantReorder(ctx)) {
    return "";
  }

  const r = columns(ctx, "variantReorder");
  const total = variantTotal(ctx, values.tenant, values.variant);
  const point = `(select z.${r("reorderPoint")} from ${ctx.table("variantReorder")} z where z.${r("variant")} = ${values.variant})`;

  const record = ctx.record({
    type: "stock.reorder_point_reached",
    payload: `jsonb_strip_nulls(jsonb_build_object('organizationId', ${values.tenant}, 'subjectType', 'product_variant', 'subjectId', ${values.variant}::text, 'variantId', ${values.variant}, 'locationId', null::uuid, 'available', ${total}::text, 'reorderPoint', ${point}::text))`,
    subject: `'stock-levels/' || ${values.variant}::text`,
    tenant: values.tenant,
    audit: false,
  });

  if (record.trim() === "") {
    return "";
  }

  return `
  if exists (select 1 from ${ctx.table("variantReorder")} z where z.${r("variant")} = ${values.variant}
    and z.${r("reorderPoint")} is not null and ${total} <= z.${r("reorderPoint")}
    and ${total} - (${values.after}) + (${values.before}) > z.${r("reorderPoint")}) then
    ${record}
  end if;`;
}

/**
 * The reorder fields of a variant row from the variant-wide setting `r` and the
 * summed stock `t` (`available`, `incoming`): the setting, what to order while
 * the variant is low and its status. Without the table every setting is null
 * and the status follows the stock alone.
 */
export function variantReorderJson(ctx: BlockSqlContext): string {
  const on = variantReorder(ctx);

  if (!on) {
    return `'reorderPoint', null, 'reorderQuantity', null, 'maxLevel', null,
    'supplierType', null, 'supplierId', null, 'suggestedQuantity', null,
    'status', case when t.available <= 0 then 'out' else 'in_stock' end`;
  }

  const r = columns(ctx, "variantReorder");

  const col = (column: string, type: string): string =>
    ctx.has("variantReorder", column) ? `r.${r(column)}` : `null::${type}`;

  const point = col("reorderPoint", "numeric");
  const max = col("maxLevel", "numeric");
  const quantity = col("reorderQuantity", "numeric");
  const low = `${point} is not null and t.available <= ${point}`;

  return `'reorderPoint', ${point}::text, 'reorderQuantity', ${quantity}::text, 'maxLevel', ${max}::text,
    'supplierType', ${col("reorderSupplierType", "text")}, 'supplierId', ${col("reorderSupplierId", "text")},
    'suggestedQuantity', (case when ${low} then case when ${max} is not null then greatest(${max} - t.available - t.incoming, 0) else ${quantity} end end)::text,
    'status', case when t.available <= 0 then 'out' when ${low} then 'low' else 'in_stock' end`;
}

/**
 * The join that gives `variantReorderJson` its `r` for the catalog variant
 * `id`; empty without the table.
 */
export function variantReorderJoin(ctx: BlockSqlContext, id: string): string {
  return variantReorder(ctx)
    ? ` left join ${ctx.table("variantReorder")} r on r.${columns(ctx, "variantReorder")("variant")} = ${id}`
    : "";
}

/**
 * PL/pgSQL for `inventory_overview` that fills `v_low_variant_count` and
 * `v_low_variants`: the variants whose summed available stock is at or below
 * their variant-wide point, the emptiest first. Zero and empty without the
 * table.
 */
export function lowVariantsSql(ctx: BlockSqlContext, fn: string): string {
  if (!variantReorder(ctx)) {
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
