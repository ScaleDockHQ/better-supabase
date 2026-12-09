import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { perTenant } from "../../fixtures/numbering.ts";

const sqlOf = (modules: AnyBlocksConfig = {}): string =>
  renderBlocks(["numbering"], { modules })
    .filter((file) => file.module === "numbering")
    .map((file) => file.contents)
    .join("\n");

const render = (entity: Record<string, unknown>, extra = {}): string =>
  sqlOf({
    numbering: {
      options: {
        entities: {
          invoice: {
            table: "public.invoices",
            column: "number",
            tenantColumn: "organization_id",
            ...entity,
          },
        },
        ...extra,
      },
    },
  });

const UNSUPPORTED = "NUMBER_SYNC_UNSUPPORTED";

describe("numbering sync sources", () => {
  it.each([
    ["year", "INV-{yyyy}-{n}", `m.parts[1]`],
    ["year", "INV-{yy}-{n}", `'20' || m.parts[1]`],
    ["month", "{yyyy}{mm}-{n}", `m.parts[1] || '-' || m.parts[2]`],
    [
      "fiscal",
      "{yy}{mm}-{n}",
      `case when m.parts[2]::int >= 4 then '20' || m.parts[1]`,
    ],
  ])(
    "reads a %s period of %s from the stored number",
    (period, format, part) => {
      const sql = render({
        period: period === "fiscal" ? { fiscalYearStartMonth: 4 } : period,
        format,
      });

      expect(sql).toContain(part);
      expect(sql).not.toContain(UNSUPPORTED);
    },
  );

  it.each([
    ["month", "INV-{yyyy}-{n}", "holds no period"],
    ["month", "INV-{mm}-{n}", "holds no period"],
    ["year", "INV-{n}", "holds no period"],
    ["year", "INV-{yyyy}", "has no {n} to read a number from"],
    ["none", "INV", "has no {n} to read a number from"],
  ])("refuses to sync a %s period of %s", (period, format, problem) => {
    const sql = render({ period, format });

    expect(sql).toContain(UNSUPPORTED);
    expect(sql).toContain(problem);
  });

  it.each(["INV-{yyyy}-{n}", "INV-{mm}-{n}", "{n}"])(
    "refuses to sync a fiscal period of %s",
    (format) => {
      const sql = render({ period: { fiscalYearStartMonth: 4 }, format });

      expect(sql).toContain(UNSUPPORTED);
      expect(sql).toContain("holds no period");
    },
  );

  it("reads the first of a repeated token and a sequence column over the format", () => {
    const repeated = render({ period: "year", format: "{yyyy}/{yyyy}-{n}" });

    expect(repeated).toContain("m.parts[1]");
    expect(repeated).not.toContain("m.parts[2] ||");

    const sequence = render({
      period: "none",
      format: "{yyyy}",
      sequenceColumn: "seq",
    });

    expect(sequence).toContain(`t."seq"`);
    expect(sequence).not.toContain(UNSUPPORTED);
  });

  it("takes the period of a periodColumn from the row", () => {
    const sql = render({
      period: "month",
      format: "{n}",
      periodColumn: "issued_on",
    });

    expect(sql).toContain(`to_char(better_supabase.number_at(t."issued_on")`);
  });

  it("takes a per-tenant format's period from the row, or none", () => {
    const { periodColumn: _column, ...withoutColumn } = perTenant;
    const rows = render({ ...withoutColumn, period: "year" });

    expect(rows).toContain(UNSUPPORTED);
    expect(rows).toContain("the invoice format is chosen per tenant");

    const none = render({ ...perTenant, period: "none" });

    expect(none).not.toContain(UNSUPPORTED);
    expect(none).toContain("better_supabase.number_format_pattern(");
  });

  it("matches a per-tenant format by its pattern unless a sequence column holds the number", () => {
    const sequence = render({ ...perTenant, sequenceColumn: "seq" });

    expect(sequence).toContain(`t."seq"`);
    expect(sequence).not.toContain("cross join lateral regexp_match(");
    expect(render(perTenant)).toContain("cross join lateral regexp_match(");
  });

  it("explains a per-tenant period that has no periodColumn", () => {
    const sql = render({
      period: "year",
      format: "{n}",
      periodFrom: { column: "public.organizations.invoice_number_reset" },
    });

    expect(sql).toContain("the invoice period is chosen per tenant");
    expect(sql).not.toContain("bsb_sync_number_period_invoice");
  });

  it("falls back to the entity's own period when the tenant's is not set", () => {
    for (const period of ["year", "month", "fiscal"]) {
      const sql = render({
        period: period === "fiscal" ? { fiscalYearStartMonth: 4 } : period,
        format: "{n}",
        periodColumn: "issued_on",
        periodFrom: { column: "public.organizations.invoice_number_reset" },
      });

      expect(sql).toContain(
        `when 'invoice' then case "better_supabase"."number_period"(`,
      );
      expect(sql).toContain("bsb_sync_number_period_invoice");
    }
  });

  it("reads the period kind of a fiscal entity in the tenant trigger", () => {
    const sql = render({
      period: { fiscalYearStartMonth: 4 },
      format: "{n}",
      periodColumn: "issued_on",
      periodFrom: { column: "public.organizations.invoice_number_reset" },
    });

    expect(sql).toContain("number_period_kind(coalesce(");
    expect(sql).toContain("'fiscal:4')");
  });

  it("names the second trigger of a format held in another table", () => {
    const sql = render({
      ...perTenant,
      periodFrom: { column: "public.settings.invoice_number_reset" },
    });

    expect(sql).toContain("bsb_sync_number_period_invoice_format");
  });

  it("keeps the entity's own format and the tenant's period apart in the trigger", () => {
    const sql = render({
      period: "year",
      format: "INV-{yyyy}-{n}",
      periodColumn: "issued_on",
      periodFrom: { column: "public.organizations.invoice_number_reset" },
    });

    expect(sql).toContain("number_period_kind(coalesce(");
    expect(sql).toContain(`'INV-{yyyy}-{n}'`);
  });

  it("lists an entity's own permission in preview_number, and renders nothing in custom mode", () => {
    const sql = render({ period: "none", format: "{n}", permission: "x.use" });

    expect(sql).toContain(`when 'invoice' then 'x.use'`);
    expect(sqlOf({ numbering: { mode: "custom" } })).toBe("");
  });

  it("declares the rule row only for an entity that numbers by rules", () => {
    const sql = render({ period: "none", format: "{n}", rules: true });

    const plain = render({ period: "none", format: "{n}" });
    const count = (text: string): number => text.split("v_rule record;").length;

    expect(count(sql)).toBeGreaterThan(count(plain));
  });

  it("skips the tables and sync of an entity without a table", () => {
    const sql = sqlOf({
      numbering: {
        options: { entities: { quote: { period: "none", format: "Q-{n}" } } },
      },
    });

    expect(sql).not.toContain("bsb_sync_number_period_quote");
    expect(sql).not.toContain("bsb_number_quote");
  });
});
