import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

describe("inventory level reads", () => {
  const sql = renderBlocks(["inventory"])
    .map((file) => file.contents)
    .join("\n");

  it("filters levels by the requested variants", () => {
    const body = sql.slice(sql.indexOf('"inventory_levels"'));

    expect(body).toContain("variant_ids");
    expect(body).toContain("= any (inventory_levels.variant_ids)");
    expect(sql).toContain("inventory_status_counts");
    expect(sql).toContain("list_inventory_movements");
    expect(sql).toContain("like 'stock.%'");
  });

  it("keeps a reorder maximum and supplier and suggests what to order", () => {
    expect(sql).toContain('"max_level" numeric');
    expect(sql).toContain('"reorder_supplier_type" text');
    expect(sql).toContain("bsb_stock_levels_reorder_supplier");
    expect(sql).toContain('"better_supabase"."set_reorder_maximum"(');
    expect(sql).toContain('"better_supabase"."set_reorder_supplier"(');

    const levels = sql.slice(sql.indexOf('"inventory_levels"'));

    expect(levels).toContain("'maxLevel'");
    expect(levels).toContain("'reorderQuantity'");
    expect(levels).toContain("'suggestedQuantity'");
    expect(levels).toContain("'supplierType'");
  });

  it("leaves the reorder maximum out when the app maps it away", () => {
    const mapped = renderBlocks(["inventory"], {
      modules: {
        inventory: {
          columns: {
            levels: {
              maxLevel: null,
              reorderSupplierType: null,
              reorderSupplierId: null,
            },
          },
        },
      },
    })
      .map((file) => file.contents)
      .join("\n");

    expect(mapped).not.toContain("max_level");
    expect(mapped).not.toContain("set_reorder_maximum");
    expect(mapped).not.toContain("set_reorder_supplier");
    expect(mapped).toContain("'suggestedQuantity'");
  });

  it("sums each variant's stock on the variant page", () => {
    const page = sql.slice(sql.indexOf('"page_stock_variants"('));

    expect(page).toContain("'onHand'");
    expect(page).toContain("'available'");
    expect(page).toContain("'incoming'");
  });
});
