import type { BlockOf } from "../define-block.ts";
import type { InvoicesEvents } from "./events.ts";

import { blockLink } from "../composition.ts";
import { defineBlock } from "../define-block.ts";
import { invoicesEvents } from "./events.ts";
import { createInvoices } from "./invoices.ts";
import { invoiceListSurface } from "./lists.ts";
import { invoicesSqlOptions } from "./options.ts";
import { invoicesBinding } from "./record-binding.ts";

/** The `invoices` block's manifest (ADR 0029). */
export const invoicesBlock: BlockOf<
  "invoices",
  typeof createInvoices,
  InvoicesEvents,
  Record<never, never>,
  never,
  typeof invoicesBinding
> = defineBlock({
  name: "invoices",
  sql: ["invoices"],
  options: { invoices: invoicesSqlOptions },
  events: invoicesEvents,
  create: createInvoices,
  record: invoicesBinding,
  category: "commerce",
  importTarget: ["invoice", "credit_note", "open_item", "invoice_allocation"],
  entities: {
    invoice: {
      ...invoiceListSurface,
      mutability: "editable",
      emits: { create: true, update: true, delete: true },
      expectedVersion: true,
      idempotent: ["create"],
    },
  },
  links: [
    blockLink(
      "fromQuote",
      "conversion",
      "invoice",
      "quotes",
      "quote",
      "invoice_from_quote",
    ),
    blockLink("fromOrder", "conversion", "invoice", "orders", "order"),
  ],
  concerns: ["lifecycle", "search"],
  description:
    "Invoices an organization sends its own customers and bills from its suppliers: drafts with lines, a gapless number per direction on issue, payments, credit notes, void and write-off, overdue and aging per currency, credit limits, the three-way match of a purchase bill, party payments split over invoices with the rest kept as credit, dunning levels, and invoices from accepted quotes.",
  recipes: ["invoices-table"],
  schedules: [
    {
      name: "dunning",
      cron: "0 6 * * *",
      runs: "runDunning()",
      description:
        "Raises overdue invoices to the reminder level they reached and adds the level's fee.",
    },
  ],
});
