import { describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";

import { renderBlocks } from "../../../src/sql/render.ts";

const sqlOf = (
  options: Record<string, unknown> = {},
  extra: BlockSqlLayout = {},
  blocks: readonly string[] = ["reports"],
): string =>
  renderBlocks(blocks, {
    ...extra,
    modules: {
      ...extra.modules,
      reports: { ...extra.modules?.["reports"], options },
    },
  })
    .filter((file) => file.module === "reports")
    .map((file) => file.contents)
    .join("\n");

const invoices = {
  key: "invoice",
  table: "shop.invoices",
  tz: "Europe/Amsterdam",
  permission: "invoices.read",
  tenant: "org_id",
  label: "Invoices",
  columns: { status: "text", amount: { type: "number" }, issued_on: "date" },
  where: { kind: "sale", voided: false, note: null, n: 1 },
};

describe("reports module", () => {
  it("renders the functions, tables and policies without entities", () => {
    const sql = sqlOf();

    for (const name of [
      "run_report",
      "compile_report",
      "check_report_definition",
      "save_report",
      "save_report_dashboard",
      "run_report_dashboard",
      "request_report_export",
      "run_report_export",
      "complete_report_export",
      "fail_report_export",
      "report_entities",
    ]) {
      expect(sql).toContain(`"better_supabase"."${name}"`);
    }

    for (const table of [
      "reports",
      "report_dashboards",
      "report_panels",
      "report_exports",
    ]) {
      expect(sql).toContain(`create table "better_supabase"."${table}"`);
      expect(sql).toContain(
        `alter table "better_supabase"."${table}" enable row level security`,
      );
    }

    expect(sql).toContain("security invoker");
  });

  it("freezes each declared entity into the compile step", () => {
    const sql = sqlOf({ entities: [invoices] });

    expect(sql).toContain(String.raw`\"shop\".\"invoices\"`);
    expect(sql).toContain("org_id");
    expect(sql).toContain("Europe/Amsterdam");
    expect(sql).toContain("invoices.read");
    expect(sql).toContain(String.raw`t.\"kind\" = ''sale''`);
    expect(sql).toContain(String.raw`t.\"voided\" = false`);
    expect(sql).toContain(String.raw`t.\"note\" is null`);
    expect(sql).toContain(String.raw`t.\"n\" = 1`);
  });

  it("skips soft-deleted subject rows unless asked not to", () => {
    const layout: BlockSqlLayout = {
      subjects: {
        invoice: { table: "shop.invoices", deletedAt: "archived_at" },
      },
    };

    expect(sqlOf({ entities: [invoices] }, layout)).toContain(
      String.raw`t.\"archived_at\" is null`,
    );
    expect(
      sqlOf({ entities: [{ ...invoices, includeDeleted: true }] }, layout),
    ).not.toContain(String.raw`t.\"archived_at\" is null`);
    expect(
      sqlOf(
        { entities: [{ ...invoices, where: { archived_at: "x" } }] },
        layout,
      ),
    ).not.toContain(String.raw`t.\"archived_at\" is null`);
  });

  it("takes the row limit as an option", () => {
    expect(sqlOf({ maxRows: 200 })).toContain("200");
    expect(() => sqlOf({ maxRows: 0 })).toThrow("maxRows");
    expect(() => sqlOf({ maxRows: 1.5 })).toThrow("maxRows");
    expect(() => sqlOf({ maxRows: 100_000 })).toThrow("maxRows");
  });

  it("refuses an invalid entity", () => {
    expect(() => sqlOf({ entities: [{ key: "x" }] })).toThrow("table");
  });

  it("queues exports only with the queue module", () => {
    const without = sqlOf();

    const withQueue = sqlOf(
      {},
      { modules: { queue: { options: { backend: "table" } } } },
      ["queue", "reports"],
    );

    expect(without).not.toContain("enqueue_job");
    expect(withQueue).toContain("enqueue_job");
    expect(withQueue).toContain("reports_export");
  });
});
