import type { Money } from "../../commerce/money.ts";
import type { BankMatchInput, BankMatchSuggestion } from "./banking.ts";

import { money } from "../../commerce/money.ts";
import { temporal } from "../../core/temporal-required.ts";

/** What `planBankMatch` reads of the transaction. */
export interface BankMatchSubject {
  /** Negative money left the account. */
  readonly amount: Money;
  /** The day it was booked. */
  readonly bookedOn: Temporal.PlainDate | string;
}

export interface BankMatchPolicy {
  /**
   * The confidence (0 to 1) a match needs to be booked without a person.
   * Default `0.85`: an invoice number plus the amount (0.95) books, the amount
   * plus a date near the due date (0.7) goes to review.
   */
  readonly threshold?: number;
  /**
   * How many days the booking date may lie from an invoice's due date to count
   * as date evidence. Default 7.
   */
  readonly dateToleranceDays?: number;
  /** Open invoices tried together for one payment. Default 12. */
  readonly maxInvoices?: number;
}

/** The confidence of each kind of evidence, before the policy's threshold. */
export const MATCH_CONFIDENCE = {
  /** The structured reference names the invoice, and the amount fits. */
  reference: 0.98,
  /** The invoice number is in the remittance, and the amount fits. */
  remittance: 0.95,
  /** Only the amount and a booking date near the due date fit. */
  date: 0.7,
} as const;

/** Why a payment was left for a person. */
export type BankMatchReviewReason =
  /** Nothing scored, or the currency differs. */
  | "no_candidate"
  /** The amount fits an invoice but nothing names it: never booked alone. */
  | "amount_only"
  /** Evidence exists but is below the threshold. */
  | "below_threshold"
  /** Several matches are equally good. */
  | "ambiguous"
  /** An invoice is named but the amount does not cover it or add up. */
  | "amount_mismatch";

/** What `planBankMatch` decided. */
export type BankMatchPlan =
  | {
      readonly kind: "auto";
      /** The lowest confidence among the matches. */
      readonly confidence: number;
      /** One match, or one per invoice when a payment covers several. */
      readonly matches: readonly BankMatchInput[];
    }
  | {
      readonly kind: "review";
      readonly reason: BankMatchReviewReason;
      /** The best confidence found, 0 when none. */
      readonly confidence: number;
      /** What a person should look at first. */
      readonly suggestions: readonly BankMatchSuggestion[];
    };

interface Scored {
  readonly suggestion: BankMatchSuggestion;
  readonly named: boolean;
  readonly confidence: number;
}

function daysBetween(a: Temporal.PlainDate, b: Temporal.PlainDate): number {
  return Math.abs(a.until(b, { largestUnit: "days" }).days);
}

/**
 * Decides whether a payment can be booked on open invoices without a person.
 * The rule is strict: an amount alone never books. A match needs the amount and
 * either the invoice number (the structured reference or the remittance) or a
 * booking date near the due date. A payment may cover several invoices when
 * each is named and their open balances add up to it exactly; two equally good
 * answers go to review. Pass `suggestMatches` for the transaction.
 */
export function planBankMatch(
  transaction: BankMatchSubject,
  suggestions: readonly BankMatchSuggestion[],
  policy: BankMatchPolicy = {},
): BankMatchPlan {
  const threshold = policy.threshold ?? 0.85;
  const tolerance = policy.dateToleranceDays ?? 7;
  const maxInvoices = policy.maxInvoices ?? 12;
  const { PlainDate } = temporal();
  const booked = PlainDate.from(transaction.bookedOn);
  const paid = transaction.amount.amount;
  const total = paid < 0n ? -paid : paid;
  const sign = paid < 0n ? -1n : 1n;

  const invoices = suggestions.filter(
    (suggestion) =>
      suggestion.targetType === "invoice" &&
      suggestion.balance.currency === transaction.amount.currency,
  );

  const review = (
    reason: BankMatchReviewReason,
    confidence = 0,
  ): BankMatchPlan => ({
    kind: "review",
    reason,
    confidence,
    suggestions: invoices,
  });

  if (invoices.length === 0) {
    return review("no_candidate");
  }

  const scored: Scored[] = invoices.map((suggestion) => {
    const reasons = new Set(suggestion.reasons);
    const named = reasons.has("reference") || reasons.has("remittance");

    const near =
      suggestion.dueOn !== undefined &&
      daysBetween(booked, PlainDate.from(suggestion.dueOn)) <= tolerance;

    const confidence = reasons.has("reference")
      ? MATCH_CONFIDENCE.reference
      : reasons.has("remittance")
        ? MATCH_CONFIDENCE.remittance
        : near
          ? MATCH_CONFIDENCE.date
          : 0;

    return { suggestion, named, confidence };
  });

  const matchOf = (suggestion: BankMatchSuggestion): BankMatchInput => ({
    targetType: "invoice",
    targetId: suggestion.targetId,
    amount: money(
      suggestion.balance.amount * sign,
      suggestion.balance.currency,
    ),
  });

  // One invoice whose open balance is the whole payment.
  const single = scored
    .filter(
      (item) => item.suggestion.balance.amount === total && item.confidence > 0,
    )
    .toSorted((a, b) => b.confidence - a.confidence);

  const [best, second] = single;

  if (best !== undefined) {
    if (second !== undefined && second.confidence === best.confidence) {
      return review("ambiguous", best.confidence);
    }

    return best.confidence >= threshold
      ? {
          kind: "auto",
          confidence: best.confidence,
          matches: [matchOf(best.suggestion)],
        }
      : review("below_threshold", best.confidence);
  }

  // Several invoices that the payment names and that add up to it exactly.
  const named = scored.filter((item) => item.named).slice(0, maxInvoices);

  const found: Scored[][] = [];

  const walk = (start: number, left: bigint, chosen: Scored[]): void => {
    if (found.length > 1) {
      return;
    }

    if (left === 0n && chosen.length > 1) {
      found.push(chosen);

      return;
    }

    for (let index = start; index < named.length; index += 1) {
      const item = named[index];

      if (item !== undefined && item.suggestion.balance.amount <= left) {
        walk(index + 1, left - item.suggestion.balance.amount, [
          ...chosen,
          item,
        ]);
      }
    }
  };

  walk(0, total, []);

  const [group, other] = found;

  if (group !== undefined) {
    if (other !== undefined) {
      return review("ambiguous", MATCH_CONFIDENCE.remittance);
    }

    const confidence = Math.min(...group.map((item) => item.confidence));

    return confidence >= threshold
      ? {
          kind: "auto",
          confidence,
          matches: group.map((item) => matchOf(item.suggestion)),
        }
      : review("below_threshold", confidence);
  }

  if (scored.some((item) => item.named)) {
    return review("amount_mismatch", 0);
  }

  return invoices.some((suggestion) => suggestion.balance.amount === total)
    ? review("amount_only")
    : review("no_candidate");
}
