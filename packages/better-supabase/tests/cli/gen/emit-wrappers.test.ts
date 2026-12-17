import { describe, expect, it } from "vitest";

import { emitFunctionWrappers } from "../../../src/cli/gen/emit-wrappers.ts";

describe("emitFunctionWrappers", () => {
  it("emits typed wrapper functions with raises unions and deduplicates keys", () => {
    const out = emitFunctionWrappers([
      {
        key: "adjust_stock",
        name: "adjust_stock",
        schema: "better_supabase",
        raises: ["STOCK_PERIOD_CLOSED", "STOCK_REQUEST_REUSED"],
      } as never,
      {
        key: "adjust_stock",
        name: "adjust_stock",
        schema: "better_supabase",
      } as never,
      { key: "api.list-items", name: "list-items", schema: "api" } as never,
    ]);

    expect(out).toContain("export async function adjust_stock(");
    expect(out).toContain('"STOCK_PERIOD_CLOSED" | "STOCK_REQUEST_REUSED"');
    expect(out).toContain("export async function api_list_items(");
    expect(out).toContain(
      'Promise<Result<Functions["api.list-items"]["Returns"], DbError>>',
    );
  });
});
