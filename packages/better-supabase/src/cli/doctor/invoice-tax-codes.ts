import type { DoctorContext, FindingInput, Rule } from "./rules.ts";

/**
 * Invoices whose lines carry no tax code next to the tax and accounting blocks
 * (BS739): the invoice poster groups lines by rate alone, while the tax return
 * sums by tax code.
 */
function invoicesWithoutTaxCodes(context: DoctorContext): FindingInput[] {
  const { blockNames, instances } = context.config;

  if (!blockNames.includes("tax") || !blockNames.includes("accounting")) {
    return [];
  }

  return Object.values(instances)
    .filter(
      (instance) =>
        instance.block === "invoices" &&
        instance.config.columns?.["lines"]?.["taxCode"] === null,
    )
    .map(({ name }) => ({
      message: `blocks.${name}.columns.lines.taxCode is null, so the accounting entry of an invoice groups its lines by VAT rate alone and its revenue and tax lines carry no tax code, while the tax block's return sums each box by tax code. Tax codes that share a rate (0 percent exempt, reverse charge, intra-EU, export) then post together and land in the wrong return box. Map lines.taxCode to the column that holds each line's tax code.`,
      target: `blocks.${name}.columns.lines.taxCode`,
    }));
}

export const INVOICE_TAX_CODE_RULES: readonly Rule[] = [
  {
    code: "BS739",
    severity: "warning",
    title: "Invoices post tax by rate while the tax return sums by tax code",
    description:
      "The `tax` and `accounting` blocks are installed and an invoices block maps `columns.lines.taxCode` to `null`. The invoice poster then groups each invoice's lines by VAT rate with no tax code, while the tax return sums its boxes by tax code, so codes that share a rate (0 percent exempt, reverse charge, intra-EU supplies, exports) post as one line and the ledger no longer matches the return box by box. Map `lines.taxCode` to the column that holds each line's tax code.",
    check: invoicesWithoutTaxCodes,
  },
];
