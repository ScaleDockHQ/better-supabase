import { describe, expect, it } from "vitest";

import type { InstanceOn } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";

const BASE = ["memberships", "permissions", "document-lifecycle"];

const schemaOf = (
  modules: readonly string[],
  on: unknown,
  module = "document-lifecycle",
): string => {
  const files = renderBlocks(modules, {
    modules: {
      // SAFETY: the tests pass invalid settings on purpose to reach the module's own checks.
      "document-lifecycle": on === undefined ? {} : { on: on as InstanceOn },
    },
  });

  return files
    .filter((file) => file.kind === "schema" && file.module === module)
    .map((file) => file.contents)
    .join("\n");
};

describe("document-lifecycle module", () => {
  it("renders the state table and functions without any type", () => {
    const sql = schemaOf(BASE, undefined);

    expect(sql).toContain("create table");
    expect(sql).toContain("submit_document");
    expect(sql).toContain("amend_document");
    expect(sql).not.toContain("create trigger bsb_lifecycle_");
  });

  it("reads a registered record type when the setting gives no table", () => {
    const files = renderBlocks(BASE, {
      subjects: { order: { table: "shop.orders", id: "oid", tenant: "org" } },
      modules: { "document-lifecycle": { on: ["order"] } },
    });

    const sql = files.map((file) => file.contents).join("\n");

    expect(sql).toContain('"shop"."orders"');
    expect(sql).toContain("bsb_lifecycle_order");
  });

  it("turns a list of types into settings that need a table", () => {
    expect(() => schemaOf(BASE, ["order"])).toThrow(/table is needed/);
  });

  it("renders a guard for a configured type, with allow, skip and reset", () => {
    const sql = schemaOf(BASE, {
      order: {
        table: "shop.orders",
        id: "oid",
        tenant: "org_id",
        name: "number",
        allow: ["note"],
        skip: ["pdf_path"],
        reset: { status: "draft", sent_at: null },
        children: [{ table: "shop.order_lines", key: "order_id" }],
      },
    });

    expect(sql).toContain('"shop"."orders"');
    expect(sql).toContain('"shop"."order_lines"');
    expect(sql).toContain("bsb_lifecycle_order");
  });

  it("fills in the invoice, quote, timesheet and payroll presets", () => {
    const invoice = schemaOf([...BASE, "invoices"], { invoice: {} });

    expect(invoice).toContain("bsb_lifecycle_invoice");

    const quote = schemaOf([...BASE, "quotes"], { quote: {} });

    expect(quote).toContain("bsb_lifecycle_quote");

    const timesheet = schemaOf([...BASE, "time-entries"], { timesheet: {} });

    expect(timesheet).toContain("bsb_lifecycle_timesheet");

    const payroll = schemaOf([...BASE, "payroll-export"], { payroll_run: {} });

    expect(payroll).toContain("bsb_lifecycle_payroll_run");
  });

  const failures: readonly [string, unknown, RegExp][] = [
    ["a type with capitals", { Order: { table: "orders" } }, /lowercase/],
    ["a type that is not an object", { order: 1 }, /must be an object/],
    [
      "an unknown option",
      { order: { table: "orders", colour: 1 } },
      /is not an option/,
    ],
    ["no table", { order: {} }, /table is needed/],
    [
      "no installed preset block",
      { invoice: {} },
      /install the invoices block/,
    ],
    ["a bad table", { order: { table: 4 } }, /"table" or "schema.table"/],
    [
      "a bad table name",
      { order: { table: "a b" } },
      /"table" or "schema.table"/,
    ],
    [
      "allow and freeze together",
      { order: { table: "orders", allow: ["a"], freeze: ["b"] } },
      /not both/,
    ],
    [
      "a column list that is not a list",
      { order: { table: "orders", allow: "a" } },
      /list of column names/,
    ],
    [
      "a bad column",
      { order: { table: "orders", allow: ["A b"] } },
      /column name/,
    ],
    [
      "children that are not a list",
      { order: { table: "orders", children: 1 } },
      /list of \{ table, key \}/,
    ],
    [
      "a child that is not an object",
      { order: { table: "orders", children: [1] } },
      /must be \{ table, key \}/,
    ],
    [
      "a reset that is not an object",
      { order: { table: "orders", reset: 1 } },
      /object of column to text or null/,
    ],
    [
      "a reset value that is not text",
      { order: { table: "orders", reset: { status: 1 } } },
      /must be text or null/,
    ],
    ["a bad id", { order: { table: "orders", id: "A" } }, /column name/],
  ];

  it.each(failures)("rejects %s", (_name, on, message) => {
    expect(() => schemaOf(BASE, on)).toThrow(message);
  });

  it("rejects settings that are neither a list nor an object", () => {
    expect(() => schemaOf(BASE, "order")).toThrow(/list of record types/);
  });
});
