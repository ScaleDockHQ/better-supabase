import type { DunningState } from "better-supabase/blocks/invoices";
import type { Money } from "better-supabase/commerce";

import {
  COMMERCIAL_INTEREST_RATES,
  defineDunningTrack,
  lateInterest,
  nextDunningStep,
  wikCollectionCostCharge,
} from "better-supabase/blocks/invoices";

/** An overdue invoice as the final reminder step sees it. */
export interface OverdueInvoice {
  readonly balance: Money;
  readonly dueOn: string;
  readonly business: boolean;
  /** When the consumer received the 14-day letter, if one was sent. */
  readonly noticeReceivedOn?: string;
}

/**
 * What a Dutch creditor may claim on top of an overdue invoice on `asOf`: the
 * WIK collection costs, when the 14-day rule allows them, and commercial
 * interest from the day after the due date.
 */
export function finalReminderClaim(invoice: OverdueInvoice, asOf: string) {
  const charge = wikCollectionCostCharge({
    balance: invoice.balance,
    debtor: invoice.business ? "business" : "consumer",
    noticeReceivedOn: invoice.noticeReceivedOn,
    asOf,
  });

  const interest = lateInterest({
    principal: invoice.balance,
    from: Temporal.PlainDate.from(invoice.dueOn).add({ days: 1 }),
    until: asOf,
    rates: COMMERCIAL_INTEREST_RATES,
  });

  return { collectionCosts: charge?.amount, interest: interest.interest };
}

/**
 * A Dutch track: a friendly email, the 14-day letter, then a final letter with
 * costs.
 */
export const dutchTrack = defineDunningTrack({
  minIntervalDays: 7,
  locale: "nl-NL",
  steps: [
    { daysAfterDue: 3, tone: "friendly", templateKey: "reminder" },
    {
      daysAfterDue: 14,
      channel: "registered_email",
      tone: "firm",
      templateKey: "notice",
      notice: true,
    },
    {
      daysAfterDue: 30,
      channel: "letter",
      tone: "final",
      templateKey: "final-notice",
      collectionCosts: true,
      final: true,
    },
  ],
});

/** What the track sends one invoice today. */
export function todaysReminder(state: DunningState, asOf: string) {
  return nextDunningStep(dutchTrack, state, asOf);
}
