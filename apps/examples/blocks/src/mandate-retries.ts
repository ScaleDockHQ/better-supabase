import type { BlockTransport } from "better-supabase/blocks/payments";
import type { Money } from "better-supabase/commerce";

import { createPayments } from "better-supabase/blocks/payments";

/** A payments client whose mandates retry after 3 days, 3 times by default. */
export function paymentsWithMandates(
  transport: BlockTransport,
  tenant: string,
) {
  return createPayments({
    transport,
    tenant,
    mandateRetry: { afterDays: 3, maxAttempts: 3 },
  });
}

/** Handles a storno: retry later, or ask the payer to pay online. */
export function onStorno(
  payments: ReturnType<typeof paymentsWithMandates>,
  mandateId: string,
  invoiceId: string,
  balance: Money,
) {
  return payments.reverseMandateCollection({
    mandateId,
    reason: "insufficient_funds",
    request: { payable: { type: "invoice", id: invoiceId }, amount: balance },
  });
}
