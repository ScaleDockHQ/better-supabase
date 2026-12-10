import type { EntitySchema } from "../entity-schema.ts";
import type { FinancingAgreementInput } from "./financing.ts";

import { entitySchema, moneyField } from "../entity-schema.ts";

/** What `create` takes, with the bounds the SQL checks. */
export const financingAgreementInputSchema: EntitySchema<FinancingAgreementInput> =
  entitySchema<FinancingAgreementInput>({
    title: "FinancingAgreementInput",
    fields: {
      party: {
        kind: "json",
        description: "The borrower or lessee: `{ type, id }`.",
      },
      kind: {
        kind: "enum",
        values: ["loan", "hire_purchase", "finance_lease", "operating_lease"],
      },
      assetId: { kind: "uuid", optional: true },
      price: moneyField,
      downPayment: { ...moneyField, optional: true },
      fees: { ...moneyField, optional: true },
      annualRateBps: { kind: "integer", minimum: 0, maximum: 100_000 },
      termMonths: { kind: "integer", minimum: 1, maximum: 600 },
      balloon: { ...moneyField, optional: true },
      startsOn: { kind: "plainDate", optional: true },
      firstDueOn: { kind: "plainDate", optional: true },
      usageAllowance: { kind: "number", optional: true, minimum: 0 },
      usageUnit: { kind: "string", optional: true, maxLength: 40 },
      excessPrice: { ...moneyField, optional: true },
      title: { kind: "string", optional: true, minLength: 1, maxLength: 200 },
      metadata: { kind: "json", optional: true },
      fields: {
        kind: "json",
        optional: true,
        description: "The extra columns to set.",
      },
    },
  });
