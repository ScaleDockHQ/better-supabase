import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.quotes.options`. */
export type QuotesSqlOptions = {
  /**
   * The default title of a quote, with `{number}` for its number, such as
   * `Offerte {number}`. A title in the import item or the call still wins.
   * Default `Quote {number}`.
   */
  readonly titleTemplate?: string;
  readonly company?: string;
  readonly contact?: string;
  readonly prefix?: string;
  readonly validDays?: number;
  /**
   * `"percent"` when your own line table keeps discount and tax rates as
   * percentages, such as `vat_rate numeric(5, 2)`: the block converts them from
   * and to basis points. Default `"bps"`.
   */
  readonly lineRates?: "bps" | "percent";
  /**
   * How the discount column of your line table stores its rate, when it differs
   * from `lineRates`: `"bps"` for basis points next to percent tax rates.
   * Default: `lineRates`.
   */
  readonly lineDiscountRates?: "bps" | "percent";
  /**
   * Staff edit a sent quote while the customer keeps seeing its last published
   * version; sending it again publishes the next revision on the same link, and
   * an acceptance restores the version the customer saw.
   */
  readonly workingCopy?: boolean;
  /**
   * Each published version keeps its lines as rows with their own ids in
   * `quote_version_lines`, so other records can point at them.
   */
  readonly versionLines?: boolean;
  /**
   * App columns of the version lines table. On publish, each one takes the
   * value of the line column of the same name (`lineExtraColumns`), so checks
   * and references on the version lines hold.
   */
  /**
   * `"app"` when the app keeps the totals columns itself, such as with fixed
   * line discounts or a VAT regime: the block never recounts or writes them,
   * reads what they hold, and refuses a change to them once a quote is
   * answered, expired or withdrawn.
   */
  readonly totals?: "block" | "app";
  /**
   * `send` and `publish` also take a rejected, withdrawn or expired quote and
   * send it again in one call, without a draft step. With `workingCopy`, such a
   * quote can be edited before it is sent again.
   */
  readonly resend?: boolean;
  /**
   * `false` sends no `quote.decided` notification to the owner when a quote is
   * answered, so the app can send its own from the `quote.*` events. Default
   * `true`.
   */
  readonly notifications?: boolean;
  /**
   * Sending a quote holds stock for its tracked catalog lines through the
   * inventory block, keeping what isn't available on backorder. The holds end
   * when the quote goes back to draft, is withdrawn, expires or is rejected,
   * and when an order is made from it. Needs the inventory block.
   */
  readonly holds?: boolean;
  /**
   * Catalog variant lines without a `discountBps` or `unitAmount` take the
   * discount matrix's rule for the customer and quantity: its discount and its
   * fixed price (catalog `resolve_line_discount`). Needs the catalog block.
   * Default `false`, so lines price as before.
   */
  readonly discountMatrix?: boolean;
  /** Template rows skip numbering, search, state changes and events. ADR 0244. */
  readonly templates?: boolean;
  /** A live quote still needs a customer when template rows are on. */
  readonly requireParty?: boolean;
  readonly decisionFields?: readonly string[];
};

export const quotesSqlOptions: BlockOptionsSchema<QuotesSqlOptions> =
  blockOptions<QuotesSqlOptions>({
    company: option.string({ default: "company" }),
    contact: option.string({ default: "person" }),
    prefix: option.string({ default: "Q-" }),
    titleTemplate: option.string({ default: "Quote {number}" }),
    validDays: option.number({ default: 30 }),
    lineRates: option.string<"bps" | "percent">({ default: "bps" }),
    lineDiscountRates: option.string<"bps" | "percent">(),
    workingCopy: option.boolean({ default: false }),
    versionLines: option.boolean({ default: false }),
    totals: option.string<"block" | "app">({ default: "block" }),
    resend: option.boolean({ default: false }),
    notifications: option.boolean({ default: true }),
    holds: option.boolean({ default: false }),
    discountMatrix: option.boolean({ default: false }),
    templates: option.boolean({ default: false }),
    requireParty: option.boolean({ default: false }),
    decisionFields: option.strings({ default: [] }),
  });
