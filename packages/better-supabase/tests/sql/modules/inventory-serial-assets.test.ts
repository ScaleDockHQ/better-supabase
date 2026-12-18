import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const render = (serialAssets: unknown): string =>
  renderBlocks(["organizations", "catalog", "assets", "inventory", "outbox"], {
    modules: { inventory: { options: { serialAssets } } },
  })
    .filter((file) => file.module === "inventory")
    .map((file) => file.contents)
    .join("\n");

describe("inventory serialAssets", () => {
  it("calls the configured hook and moves the stock once", () => {
    const sql = render({ upsertAsset: "public.upsert_unit_asset" });

    const fn = sql.slice(
      sql.indexOf('function "better_supabase"."receive_asset_unit"'),
    );

    expect(fn).toContain(
      `v_asset := "public"."upsert_unit_asset"(receive_asset_unit.tenant, receive_asset_unit.variant, receive_asset_unit.serial, receive_asset_unit.asset);`,
    );
    expect(fn).toContain("INVENTORY_ASSET_HOOK_INVALID");
    expect(sql).toContain("bsb_stock_serials_one_per_asset_idx");
  });

  it("creates the asset itself without a hook", () => {
    for (const option of [true, {}]) {
      const sql = render(option);

      expect(sql).toContain("receive_asset_unit");
      expect(sql).not.toContain("INVENTORY_ASSET_HOOK_INVALID");
    }

    expect(render(false)).not.toContain("receive_asset_unit");
  });

  it("rejects an unknown key and an unqualified hook name", () => {
    expect(() => render({ hook: "public.x" })).toThrow(
      'blocks.inventory.options.serialAssets has no key "hook"',
    );

    for (const upsertAsset of ["upsert_unit_asset", 42]) {
      expect(() => render({ upsertAsset })).toThrow(
        "must be a schema-qualified function name",
      );
    }
  });
});
