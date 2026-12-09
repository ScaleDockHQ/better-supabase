import { describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";

import { INVOICE_TAX_CODE_RULES } from "../../../src/cli/doctor/invoice-tax-codes.ts";
import { RULES } from "../../../src/cli/doctor/rules.ts";
import { resolveConfig } from "../../../src/config/index.ts";

type Blocks = NonNullable<Parameters<typeof resolveConfig>[0]["blocks"]>;

const findings = (blocks: Blocks): { message: string; target: string }[] => {
  const resolved = resolveConfig({ blocks }, "/project");

  // SAFETY: the rule reads only `config`.
  const context = { config: resolved } as unknown as DoctorContext;

  return INVOICE_TAX_CODE_RULES[0]!.check(context) as {
    message: string;
    target: string;
  }[];
};

const UNMAPPED = { columns: { lines: { taxCode: null } } };

describe("BS739", () => {
  it("reports invoices that post by VAT rate next to the tax and accounting blocks", () => {
    const found = findings([
      "tax",
      "accounting",
      { block: "invoices", ...UNMAPPED },
    ]);

    expect(found.map((finding) => finding.target)).toEqual([
      "blocks.invoices.columns.lines.taxCode",
    ]);
    expect(found[0]?.message).toContain("lines.taxCode");
    expect(found[0]?.message).toContain("tax code");
  });

  it("names an invoices instance by its key", () => {
    expect(
      findings([
        "tax",
        "accounting",
        { block: "invoices", name: "bills", ...UNMAPPED },
      ]).map((finding) => finding.target),
    ).toEqual(["blocks.bills.columns.lines.taxCode"]);
  });

  it("says nothing with a tax code column, or without tax or accounting", () => {
    expect(findings(["tax", "accounting", "invoices"])).toEqual([]);
    expect(
      findings([
        "tax",
        "accounting",
        { block: "invoices", columns: { lines: { taxCode: "vat_code" } } },
      ]),
    ).toEqual([]);
    expect(
      findings(["accounting", { block: "invoices", ...UNMAPPED }]),
    ).toEqual([]);
    expect(findings(["tax", { block: "invoices", ...UNMAPPED }])).toEqual([]);
  });

  it("is one of the doctor's rules", () => {
    expect(RULES.map((rule) => rule.code)).toContain("BS739");
  });
});
