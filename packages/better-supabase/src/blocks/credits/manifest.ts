import type { BlockOf } from "../define-block.ts";
import type { CreditsEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { createCredits } from "./credits.ts";
import { creditsEvents } from "./events.ts";
import { creditsSqlOptions } from "./options.ts";

/** The `credits` block's manifest (ADR 0029). */
export const creditsBlock: BlockOf<
  "credits",
  typeof createCredits,
  CreditsEvents
> = defineBlock({
  name: "credits",
  sql: ["credits"],
  options: { credits: creditsSqlOptions },
  events: creditsEvents,
  create: createCredits,
  category: "commerce",
  entities: {
    // Grants change through domain calls (`grant`, `adjust`, `revoke`) and
    // the debits usage triggers, not through an entity update.
    credit_grant: {
      mutability: "state-machine",
      emits: { create: true },
      idempotent: ["create"],
      permissions: { read: "credits.read", create: "credits.grant" },
    },
    credit_account: {
      mutability: "editable",
      emits: { update: true },
      expectedVersion: true,
      permissions: { read: "credits.read", update: "credits.manage" },
    },
    credit_transaction: {
      mutability: "append-only",
      emits: { create: true },
      idempotent: ["create"],
    },
    credit_rate: {
      mutability: "editable",
      emits: { create: true, update: true, delete: true },
      expectedVersion: true,
      idempotent: ["create"],
      permissions: {
        create: "credits.grant",
        update: "credits.grant",
        delete: "credits.grant",
      },
    },
    credit_allowance: {
      mutability: "editable",
      emits: { create: true, update: true, delete: true },
      expectedVersion: true,
      idempotent: ["create"],
      permissions: {
        create: "credits.grant",
        update: "credits.grant",
        delete: "credits.grant",
      },
    },
  },
  concerns: ["lifecycle"],
  description:
    "A credit balance per tenant: plan allowances that reset each period, top-up packs with or without an expiry and manual adjustments, spent expiring first by usage on metered actions at a rate card's price, with estimates before an action, a balance broken down by grant and meter, a history, low-balance notices and quota_exceeded when the balance is short.",
  schedules: [
    {
      name: "expire",
      cron: "17 * * * *",
      runs: "expireDue()",
      description:
        "Expires grants past their date and writes their expire transactions and events.",
    },
  ],
});
