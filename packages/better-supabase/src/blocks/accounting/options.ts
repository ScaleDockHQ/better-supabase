import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.accounting.options`. */
export type AccountingSqlOptions = {
  /** Extra columns on `accounting_entries`, written through `fields`. */
  /**
   * The chart `setup_accounting` creates for a new organization: `generic`
   * (default), a small chart with every account role mapped, or `none` for a
   * chart the app imports itself.
   */
  readonly chart?: "generic" | "none";
  /**
   * The functional currency `setup_accounting` uses when the call names none.
   * Default `EUR`.
   */
  readonly functionalCurrency?: string;
  /**
   * The month (1 to 12) a fiscal year starts in, when the call names none.
   * Default 1.
   */
  readonly fiscalYearStartMonth?: number;
  /** The account subtypes `upsert_accounting_account` accepts. */
  readonly subtypes?: readonly string[];
  /**
   * Whether the entries other blocks book (invoices, expenses, stock, rent,
   * gifts) post at once (default `true`), or wait as drafts for an accountant
   * to post.
   */
  readonly autoPost?: boolean;
  /**
   * Where a document another block books goes when its date falls in a closed
   * period or on or before the lock date: `next` (default) books it on the
   * first day after the lock date in the next open period, `draft` keeps its
   * date and leaves the entry a draft. Reversals always book in the next open
   * period.
   */
  readonly closedPeriods?: "next" | "draft";
  /**
   * Whether `schedule_revenue_recognition` spreads an amount over the months it
   * is earned in and the `revenue_recognition` period posts each month when it
   * closes (default `false`).
   */
  readonly recognition?: boolean;
};

export const accountingSqlOptions: BlockOptionsSchema<AccountingSqlOptions> =
  blockOptions<AccountingSqlOptions>({
    chart: option.string<"generic" | "none">({ default: "generic" }),
    functionalCurrency: option.string({ default: "EUR" }),
    fiscalYearStartMonth: option.number({ default: 1 }),
    subtypes: option.strings(),
    autoPost: option.boolean({ default: true }),
    closedPeriods: option.string<"next" | "draft">({ default: "next" }),
    recognition: option.boolean({ default: false }),
  });
