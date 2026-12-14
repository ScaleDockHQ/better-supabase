import type { BlockOf } from "../define-block.ts";
import type { PaymentsEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { paymentsEvents } from "./events.ts";
import { paymentListSurface } from "./lists.ts";
import { createPayments } from "./payments.ts";

/** The `payments` block's manifest (ADR 0029). */
export const paymentsBlock: BlockOf<
  "payments",
  typeof createPayments,
  PaymentsEvents
> = defineBlock({
  name: "payments",
  sql: ["payments"],
  events: paymentsEvents,
  schemas: {},
  create: createPayments,
  category: "commerce",
  entities: {
    payment: {
      ...paymentListSurface,
      mutability: "state-machine",
      emits: { create: true },
      // `pay` takes an `idempotencyKey` and returns the payment it opened first.
      idempotent: ["create"],
      permissions: {
        read: "payments.read",
        create: "payments.write",
        update: "payments.write",
        manage: "payments.manage",
      },
    },
    payment_refund: {
      mutability: "state-machine",
      emits: { create: true },
      idempotent: ["create"],
    },
    payment_dispute: { mutability: "read-only" },
    // Accounts and methods are saved by the provider's id, so saving one again
    // returns the same row; the provider moves their status.
    payment_account: {
      mutability: "state-machine",
      emits: { create: true, update: true },
      idempotent: ["create"],
    },
    payment_method: {
      mutability: "state-machine",
      emits: { create: true, delete: true },
      idempotent: ["create"],
    },
    // A SEPA mandate moves pending, active, then revoked or completed; each
    // step records its event.
    payment_mandate: {
      mutability: "state-machine",
      emits: { create: true, update: true },
      // The mandate reference is the key: saving it again for the same payer
      // and account returns the mandate saved first.
      idempotent: ["create"],
    },
  },
  concerns: ["lifecycle"],
  description:
    "Provider payments over any payable record (an invoice, an order, a booking): each tenant's provider accounts such as Stripe Connect, payments with an idempotency key in bigint minor units mirroring the provider's status, refunds, disputes, saved methods and provider mandates as references only, SEPA mandates kept per payer with their sequence, revocation and a retry policy after a reversal, and provider webhooks applied once per event id. A payment that succeeds on an invoice or an order is recorded by that block.",
});
