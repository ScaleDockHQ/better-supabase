import type {
  BankMatchSuggestion,
  BankTransaction,
} from "better-supabase/blocks/banking";

import { planBankMatch, planVatSavings } from "better-supabase/blocks/banking";

/**
 * Whether a payment books itself: the amount plus the invoice number, never the
 * amount alone.
 */
export function booksItself(
  transaction: BankTransaction,
  suggestions: readonly BankMatchSuggestion[],
): boolean {
  return planBankMatch(transaction, suggestions).kind === "auto";
}

/** 21% of what came in is held on a ledger account for the tax office. */
export function vatPot(
  transactions: readonly BankTransaction[],
  ledgerAccountId: string,
) {
  return planVatSavings(
    transactions.map(({ id, amount }) => ({ id, amount })),
    { percentage: 21, target: { kind: "hold", ledgerAccountId } },
  );
}
