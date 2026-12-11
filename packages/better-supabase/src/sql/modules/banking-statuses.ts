// The banking statuses, formats and match targets, apart from the SQL
// builders: the block's runtime reads them, and importing them from
// `banking-sql.ts` or `banking-batches.ts` would ship those builders in every
// server route that loads the block.

/** What a bank statement was read from. */
export const STATEMENT_FORMATS = [
  "camt053",
  "mt940",
  "coda",
  "csv",
  "feed",
] as const;

/** Where a bank transaction stands. */
export const TRANSACTION_STATUSES = [
  "unmatched",
  "matched",
  "ignored",
] as const;

/** What a bank transaction can be matched to. */
export const MATCH_TARGETS = [
  "invoice",
  "accounting_entry",
  "expense_report",
  "payment_batch",
] as const;

/** Where a payment batch stands. */
export const BATCH_STATUSES = [
  "draft",
  "posted",
  "reconciled",
  "cancelled",
] as const;

/** Where one payment of a batch stands. */
export const BATCH_ITEM_STATUSES = [
  "open",
  "posted",
  "paid",
  "cancelled",
] as const;
