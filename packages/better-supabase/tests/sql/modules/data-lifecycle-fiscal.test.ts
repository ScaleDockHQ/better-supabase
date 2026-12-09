import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const MODULES = [
  "organizations",
  "invoices",
  "accounting",
  "ledger",
  "data-lifecycle",
];

const sql = (
  names: readonly string[] = MODULES,
  options: Record<string, unknown> = {},
): string =>
  renderBlocks(names, { modules: { "data-lifecycle": { options } } })
    .map((file) => file.contents)
    .join("\n")
    .replaceAll('"', "");

const body = (all: string, name: string): string => {
  const start = all.indexOf(`function better_supabase.${name}(`);

  return all.slice(start, all.indexOf("\n$$;", start));
};

describe("fiscal retention SQL", () => {
  const all = sql();

  it("stamps and archives every table the installed modules declare", () => {
    const stamp = body(all, "fiscal_stamp");
    const archive = body(all, "archive_fiscal_rows");

    for (const table of [
      "better_supabase.invoices",
      "better_supabase.invoice_lines",
      "better_supabase.accounting_entries",
      "better_supabase.accounting_entry_lines",
      "better_supabase.ledger_transactions",
      "better_supabase.ledger_entries",
    ]) {
      expect(stamp).toContain(`'${table}'`);
      expect(archive).toContain(`'${table}'`);
    }

    // A child table takes its date and its held test from the parent.
    expect(stamp).toContain("join better_supabase.invoices p on p.id = x.");
    // The ledger holds invoice payments only.
    expect(stamp).toContain("kind::text like 'invoice.%'");
    // Drafts and unposted entries are not held.
    expect(stamp).toContain("x.issued_on is not null");
    expect(stamp).toContain("x.posted_at is not null");
  });

  it("anonymizes held rows and deletes the unheld ones in an erasure", () => {
    const erase = body(all, "erase_data_subject");

    expect(erase).toContain("better_supabase.fiscal_stamp(");
    expect(erase).toContain("update better_supabase.invoices x set");
    expect(erase).toContain("and not (x.issued_on is not null)");
    expect(erase).toContain("is_held('fiscal'");
  });

  it("counts a fiscal year that ends in the configured month", () => {
    expect(body(all, "fiscal_retain_until")).toContain("> 12");
    expect(
      body(sql(MODULES, { fiscalYearEnd: 3 }), "fiscal_retain_until"),
    ).toContain("> 3");
    expect(() => sql(MODULES, { fiscalYearEnd: 13 })).toThrow(/month/);
  });

  it("copies held rows before the purge deletes anything", () => {
    const purge = body(all, "purge_organization");

    expect(purge.indexOf("archive_fiscal_rows")).toBeGreaterThan(-1);
    expect(purge.indexOf("archive_fiscal_rows")).toBeLessThan(
      purge.indexOf("delete from"),
    );
  });

  it("skips the tables a module set does not install", () => {
    const small = sql(["organizations", "data-lifecycle"]);

    expect(body(small, "fiscal_stamp")).not.toContain(
      "better_supabase.invoices",
    );
    expect(body(small, "archive_fiscal_rows")).toContain("v_done jsonb");
    expect(body(small, "erase_data_subject")).not.toContain("fiscal_stamp");
  });
});
