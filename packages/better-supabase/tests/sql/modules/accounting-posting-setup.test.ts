import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const render = (): string =>
  renderBlocks(
    [
      "memberships",
      "permissions",
      "subjects",
      "ledger",
      "numbering",
      "catalog",
      "assets",
      "approvals",
      "accounting",
      "invoices",
    ],
    {},
  )
    .map((file) => file.contents)
    .join("\n");

const body = (sql: string, fn: string): string => {
  const start = sql.indexOf(`function "better_supabase"."${fn}"`);

  return start === -1 ? "" : sql.slice(start, sql.indexOf("$$;", start));
};

describe("accounting posting setup", () => {
  const sql = render();

  it("creates the setup and gap tables with a key on the groups", () => {
    expect(sql).toContain("accounting_posting_setup");
    expect(sql).toContain("accounting_posting_gaps");
    expect(sql).toMatch(
      /primary key \("tenant_id", "customer_group", "product_group"\)/,
    );
  });

  it("resolves the most specific row, the product group first", () => {
    const resolve = body(sql, "accounting_posting_account");

    expect(resolve).toContain("order by");
    expect(resolve.indexOf("product_group")).toBeGreaterThan(-1);
    expect(resolve).toMatch(
      /"product_group" <> ''\) desc, \(y\."customer_group" <> ''\) desc/,
    );
  });

  it("guards the writes with accounting.manage", () => {
    expect(body(sql, "upsert_accounting_posting_setup")).toContain(
      "ACCOUNTING_POSTING_SETUP_FORBIDDEN",
    );
    expect(body(sql, "delete_accounting_posting_setup")).toContain(
      "ACCOUNTING_POSTING_SETUP_FORBIDDEN",
    );
  });

  it("looks up the matrix before the role and records a gap on a fallback", () => {
    const post = body(sql, "accounting_post_source");

    expect(post).toContain("accounting_posting_account");
    expect(post).toContain("accounting_posting_gap");
    expect(post).toContain("ACCOUNTING_POSTING_SETUP_MISSING");
    expect(post.indexOf("accounting_posting_account")).toBeLessThan(
      post.indexOf("'suspense'"),
    );
  });

  it("books an early payment discount as a sales discount line", () => {
    expect(body(sql, "accounting_invoice_discount_lines")).toContain(
      "'postingAccount', 'sales_discount'",
    );
  });
});
