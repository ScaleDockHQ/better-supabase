import type { BlockSqlContext } from "./context.ts";

import { sqlString } from "../core/template.ts";

// How a line that names a catalog variant is priced: the catalog's discount
// matrix and its variant prices. The line-items setter reads both.

/**
 * The SQL of the discount matrix for a line `x.value` that names a catalog
 * variant: its fixed price and its discount in basis points, null for other
 * lines and when no rule matches. Undefined when the catalog has no matrix.
 */
export function discountMatrixSql(
  ctx: BlockSqlContext,
  matrix: { readonly party: string; readonly on: string } | undefined,
): { readonly fixedPrice: string; readonly discountBps: string } | undefined {
  if (
    matrix === undefined ||
    !ctx.installed("catalog") ||
    !ctx.of("catalog").hasTable("discountRules")
  ) {
    return undefined;
  }

  const catalog = ctx.of("catalog");
  const type = sqlString(catalog.naming.rename("product_variant"));

  const call = `${catalog.fn("resolve_line_discount")}(v_tenant, (${matrix.party})::text, (x.value -> 'product' ->> 'id')::uuid, coalesce((x.value ->> 'quantity')::numeric, 1), ${matrix.on}, v_currency)`;

  const rule = (key: string, cast: string): string =>
    `case when x.value -> 'product' ->> 'type' = ${type} then (${call} ->> '${key}')::${cast} end`;

  return {
    fixedPrice: rule("fixedPrice", "bigint"),
    discountBps: rule("discountBps", "integer"),
  };
}

/**
 * The `fallback` of a line that names a catalog variant (`product: { type:
 * "product_variant", id }`, with the catalog's entity renames): the variant's
 * price in the record's currency and its title, or its product's. A variant of
 * another tenant gives neither. The caller lists `catalog` in `integrates`.
 */
export function catalogLineFallback(ctx: BlockSqlContext): {
  readonly unitAmount: string;
  readonly description: string;
} {
  const catalog = ctx.of("catalog");
  const v = (column: string): string => catalog.col("variants", column);
  const pr = (column: string): string => catalog.col("products", column);
  const type = sqlString(catalog.naming.rename("product_variant"));

  const variant = (select: string): string =>
    `(select ${select} from ${catalog.table("variants")} v where x.value -> 'product' ->> 'type' = ${type} and v.${v("id")} = (x.value -> 'product' ->> 'id')::uuid and v.${v("tenant")} = v_tenant)`;

  const title = catalog.has("variants", "title")
    ? `coalesce(v.${v("title")}, (select p.${pr("title")} from ${catalog.table("products")} p where p.${pr("id")} = v.${v("product")}))`
    : `(select p.${pr("title")} from ${catalog.table("products")} p where p.${pr("id")} = v.${v("product")})`;

  return {
    unitAmount: variant(
      `(${catalog.fn("variant_price")}(v.${v("id")}, v_currency) ->> 'amount')::bigint`,
    ),
    description: variant(title),
  };
}

/**
 * The PL/pgSQL that adds a record's document discounts to `v_record_discount`.
 * `select` is SQL over the record id `parent` that selects `kind` (`percentage`
 * or `fixed`), `bps` and `amount` in the order they apply; each takes its share
 * of what the record's own discount and the ones before it left of `v_net`,
 * never more. Empty without document discounts.
 */
export function documentDiscountLoop(
  select: ((parent: string) => string) | undefined,
  parent: string,
): string {
  if (select === undefined) {
    return "";
  }

  return `  for v_document in ${select(parent)} loop
    exit when v_record_discount >= v_net;
    v_record_discount := v_record_discount + least(v_net - v_record_discount, case v_document.kind
      when 'percentage' then round((v_net - v_record_discount) * v_document.bps / 10000.0)::bigint
      else v_document.amount
    end);
  end loop;
`;
}

/**
 * The discount on a line of `amount`: its percentage, rounded as an amount of
 * its own (a line allowance is a monetary amount, EN 16931 BT-136), then the
 * fixed amount off what is left, never more than that and in its sign, so a
 * credit line (a negative amount) gets less negative. `percent` and `fixed` are
 * SQL, or `null` without them. Every count of a line's net uses this.
 */
export function discountOn(
  amount: string,
  percent: string | null,
  fixed: string | null,
): string {
  const share =
    percent === null ? "0" : `round(${amount} * ${percent} / 10000.0)`;

  return fixed === null
    ? share
    : `(${share} + sign(${amount} - ${share}) * least(abs(${amount} - ${share}), coalesce(${fixed}, 0)))`;
}
