import type { DirectDebitMandate } from "better-supabase/blocks/banking";
import type { Money } from "better-supabase/commerce";

import { directDebitBatch } from "better-supabase/blocks/banking";

/** One open invoice to collect under the customer's mandate. */
export interface Collectible {
  readonly invoiceNumber: string;
  readonly balance: Money;
  readonly mandate: DirectDebitMandate;
}

/**
 * The monthly direct debit file of Acme B.V. and the mandates to store after
 * it.
 */
export function monthlyDirectDebits(
  invoices: readonly Collectible[],
  collectionOn: string,
) {
  return directDebitBatch({
    file: {
      messageId: `DD-${collectionOn}`,
      createdAt: `${collectionOn}T06:00:00Z`,
      collectionOn,
      creditorName: "Acme B.V.",
      creditorIban: "NL91ABNA0417164300",
      creditorId: "NL98ZZZ123456780000",
    },
    collections: invoices.map((invoice) => ({
      mandate: invoice.mandate,
      endToEndId: invoice.invoiceNumber,
      amount: invoice.balance,
      remittance: `Invoice ${invoice.invoiceNumber}`,
    })),
  });
}
