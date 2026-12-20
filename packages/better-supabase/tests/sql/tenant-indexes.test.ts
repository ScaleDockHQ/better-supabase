import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../src/sql/render.ts";
import { indexStatements } from "../../src/sql/text-edit.ts";

const invoices = (skip?: readonly string[]): string =>
  renderBlocks(["invoices"], {
    modules: skip === undefined ? {} : { invoices: { indexes: { skip } } },
  })
    .filter((file) => file.module === "invoices" && file.kind === "schema")
    .map((file) => file.contents)
    .join("\n");

const leading = (sql: string, table: string): string[] =>
  indexStatements(sql)
    .filter(
      (index) =>
        index.table === `better_supabase.${table}` &&
        index.columns[0] === "tenant_id",
    )
    .map((index) => index.name ?? "");

describe("tenant indexes", () => {
  it("indexes the tenant column of a table whose keys don't start with it", () => {
    expect(leading(invoices(), "invoice_lines")).toEqual([
      "invoice_lines_tenant_idx",
    ]);
  });

  it("adds nothing to a table that already has a leading tenant index", () => {
    expect(leading(invoices(), "invoice_dunning_runs")).toEqual([
      "invoice_dunning_runs_tenant_idx",
    ]);
  });

  it("names each index once", () => {
    const names = indexStatements(invoices()).flatMap((index) =>
      index.name === undefined ? [] : [index.name],
    );

    expect(names).toEqual([...new Set(names)]);
  });

  it("lets indexes.skip leave one out", () => {
    expect(
      leading(invoices(["invoice_lines_tenant_idx"]), "invoice_lines"),
    ).toEqual([]);
  });

  it("adds an unconditional leading tenant index when only a partial index exists", () => {
    const files = renderBlocks(["inventory"]);

    const sql = files
      .filter((file) => file.module === "inventory" && file.kind === "schema")
      .map((file) => file.contents)
      .join("\n");

    const stockLotIndexes = indexStatements(sql).filter(
      (index) =>
        index.table === "better_supabase.stock_lots" &&
        index.columns[0] === "tenant_id" &&
        !index.partial,
    );

    expect(stockLotIndexes.length).toBeGreaterThanOrEqual(1);
  });
});
