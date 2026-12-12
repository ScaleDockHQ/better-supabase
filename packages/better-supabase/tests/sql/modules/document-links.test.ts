import { describe, expect, it } from "vitest";

import type { InstanceOn } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";

const BASE = ["memberships", "permissions", "document-links"];

const schemaOf = (modules: readonly string[], on: unknown): string => {
  const files = renderBlocks(modules, {
    modules: {
      // SAFETY: the tests pass invalid settings on purpose to reach the module's own checks.
      "document-links": on === undefined ? {} : { on: on as InstanceOn },
    },
  });

  return files
    .filter(
      (file) => file.kind === "schema" && file.module === "document-links",
    )
    .map((file) => file.contents)
    .join("\n");
};

describe("document-links module", () => {
  it("renders the link and closure tables and the public functions", () => {
    const sql = schemaOf(BASE, undefined);

    expect(sql).toContain('"document_links"');
    expect(sql).toContain('"document_closures"');

    for (const fn of [
      "copy_document",
      "link_documents",
      "get_document_lines",
      "release_document_links",
      "close_document",
      "reopen_document",
      "get_document_closure",
      "list_document_links",
    ]) {
      expect(sql).toContain(fn);
    }

    expect(sql).not.toContain("create trigger bsb_document_links_cancel");
  });

  it("renders a cancel guard, a tolerance and a build function for a type", () => {
    const sql = schemaOf(BASE, {
      order: {
        table: "shop.orders",
        id: "oid",
        tenant: "org_id",
        lines: {
          table: "shop.order_lines",
          id: "lid",
          parent: "order_id",
          quantity: "qty",
        },
        tolerance: 0.05,
        cancel: { column: "status", values: ["cancelled", "void"] },
        build: "shop.build_order",
      },
      quote: { table: "shop.quotes" },
    });

    expect(sql).toContain('"shop"."orders"');
    expect(sql).toContain('"shop"."order_lines"');
    expect(sql).toContain("shop.build_order");
    expect(sql).toContain("0.05");
  });

  it("fills in the order and quote presets from installed blocks", () => {
    const sql = schemaOf([...BASE, "orders", "quotes"], {
      order: {},
      quote: {},
    });

    expect(sql).toContain("document_links_cancel_guard");
  });

  it("fills in the invoice preset", () => {
    const sql = schemaOf([...BASE, "invoices"], { invoice: {} });

    expect(sql).toContain("document_links_cancel_guard");
  });

  const failures: readonly [string, unknown, RegExp][] = [
    ["a type with capitals", { Order: { table: "orders" } }, /lowercase/],
    ["a type that is not an object", { order: 1 }, /must be an object/],
    [
      "an unknown option",
      { order: { table: "orders", colour: 1 } },
      /is not an option/,
    ],
    ["no installed preset block", { order: {} }, /install the orders block/],
    ["a bad table", { order: { table: 4 } }, /"table" or "schema.table"/],
    ["a bad table name", { x: { table: "a b" } }, /"table" or "schema.table"/],
    ["a negative tolerance", { x: { tolerance: -1 } }, /fraction from 0 to 1/],
    ["a tolerance past 1", { x: { tolerance: 2 } }, /fraction from 0 to 1/],
    ["a tolerance that is text", { x: { tolerance: "1" } }, /fraction/],
    ["a bad build function", { x: { build: "nope" } }, /schema.function/],
    ["a build that is not text", { x: { build: 1 } }, /schema.function/],
    [
      "lines that are not an object",
      { x: { table: "t", lines: 1 } },
      /\{ table, id\?, parent, quantity \}/,
    ],
    [
      "lines without a table",
      { x: { lines: { table: "l", parent: "p", quantity: "q" } } },
      /table is needed with lines/,
    ],
    [
      "a cancel that is not an object",
      { x: { table: "t", cancel: 1 } },
      /statuses that mean cancelled/,
    ],
    [
      "a cancel without values",
      { x: { table: "t", cancel: { column: "s", values: [] } } },
      /statuses that mean cancelled/,
    ],
    [
      "a cancel with non-text values",
      { x: { table: "t", cancel: { column: "s", values: [1] } } },
      /statuses that mean cancelled/,
    ],
    [
      "a cancel without a table",
      { x: { cancel: { column: "s", values: ["v"] } } },
      /table is needed with cancel/,
    ],
    ["a bad id column", { x: { table: "t", id: "A" } }, /column name/],
    ["a bad tenant column", { x: { table: "t", tenant: "A" } }, /column name/],
  ];

  it.each(failures)("rejects %s", (_name, on, message) => {
    expect(() => schemaOf(BASE, on)).toThrow(message);
  });

  it("rejects settings that are neither a list nor an object", () => {
    expect(() => schemaOf(BASE, "order")).toThrow(/list of record types/);
  });
});
