import type { BlockOf } from "../define-block.ts";
import type { FinancingEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { financingEvents } from "./events.ts";
import { createFinancing } from "./financing.ts";
import { financingAgreementListSurface } from "./lists.ts";
import { financingBinding } from "./record-binding.ts";
import { financingAgreementInputSchema } from "./schemas.ts";

/** The `financing` block's manifest (ADR 0029). */
export const financingBlock: BlockOf<
  "financing",
  typeof createFinancing,
  FinancingEvents,
  Record<never, never>,
  never,
  typeof financingBinding
> = defineBlock({
  name: "financing",
  sql: ["financing"],
  events: financingEvents,
  schemas: { financing_agreement: { input: financingAgreementInputSchema } },
  create: createFinancing,
  record: financingBinding,
  category: "commerce",
  entities: {
    financing_agreement: {
      ...financingAgreementListSurface,
      mutability: "state-machine",
      emits: { create: true },
    },
  },
  concerns: ["lifecycle", "search"],
  description:
    "Loans, hire purchase, and finance and operating leases of assets to parties: monthly annuity schedules with down payment, financed fees, APR, balloon or residual value, installments posted on the ledger when due and split into principal and interest, payoff quotes and early settlement, purchase or return at the end with excess usage charged, and termination that calls in the outstanding principal.",
});
