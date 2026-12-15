import type { AsyncResult } from "../../core/result.ts";
import type { BlockCall } from "../shared.ts";

import {
  enumOrThrow,
  isRecord,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
} from "../shared.ts";

/** How a quote line is billed once the quote continues. */
export type QuoteBillingMethod =
  | "fixed"
  | "time_and_materials"
  | "subscription";

const BILLING_METHODS: readonly QuoteBillingMethod[] = [
  "fixed",
  "time_and_materials",
  "subscription",
];

/** One tier of a tiered price. The last tier has no `upTo`. */
export interface PriceTier {
  /** The quantity this tier runs up to, inclusive. `null` for the last tier. */
  readonly upTo: number | null;
  /** The unit amount in minor units, as text. */
  readonly unitAmount: string;
}

/**
 * A price that sets a line's unit amount from its quantity: tiers (staffel) or
 * cost plus a markup. `volume` prices every unit at the unit amount of the tier
 * the quantity falls in; `graduated` prices each slice at its own tier and the
 * line's unit amount is the average.
 */
export type QuoteLinePricing =
  | {
      readonly kind: "tiered";
      readonly mode: "volume" | "graduated";
      readonly tiers: readonly PriceTier[];
    }
  | {
      readonly kind: "cost_plus";
      /** What the line costs per unit, in minor units, as text. */
      readonly cost: string;
      /** The markup in basis points: 2500 is 25%. */
      readonly markupBps: number;
    };

const MAX_TIERS = 50;

const fail = (message: string): never => {
  throw new RangeError(message);
};

const minor = (value: string, what: string): bigint =>
  /^\d{1,18}$/u.test(value) ? BigInt(value) : fail(`${what} is minor units`);

/** `numerator / denominator` rounded half up, for non-negative bigints. */
const divRound = (numerator: bigint, denominator: bigint): bigint =>
  (numerator * 2n + denominator) / (denominator * 2n);

/**
 * The unit amount (minor units) a pricing gives for `quantity`, with the same
 * rounding as `quote_line_price` in the database: half up. Throws a
 * `RangeError` for a pricing the database would refuse.
 */
export function priceLine(input: {
  readonly pricing: QuoteLinePricing;
  readonly quantity: number;
}): bigint {
  const { pricing, quantity } = input;

  if (!(quantity > 0) || !Number.isFinite(quantity)) {
    return fail("quantity is positive");
  }

  if (pricing.kind === "cost_plus") {
    if (!Number.isInteger(pricing.markupBps) || pricing.markupBps < 0) {
      return fail("markupBps is a non-negative integer");
    }

    return divRound(
      minor(pricing.cost, "cost") * (10_000n + BigInt(pricing.markupBps)),
      10_000n,
    );
  }

  const { tiers } = pricing;

  if (tiers.length < 1 || tiers.length > MAX_TIERS) {
    return fail(`a tiered price has 1 to ${String(MAX_TIERS)} tiers`);
  }

  let lower = 0;
  // Graduated sums in thousandths of a unit so a fractional quantity is exact.
  let sum = 0n;

  for (const [index, tier] of tiers.entries()) {
    const unit = minor(tier.unitAmount, "unitAmount");
    const last = index === tiers.length - 1;

    if (tier.upTo === null) {
      if (!last) {
        return fail("only the last tier has no upTo");
      }
    } else if (tier.upTo <= lower) {
      return fail("tiers go up: each upTo is above the one before");
    }

    const upper = tier.upTo;

    if (pricing.mode === "volume") {
      if (upper === null || quantity <= upper) {
        return unit;
      }
    } else {
      const slice =
        Math.min(quantity, upper ?? quantity) - Math.min(quantity, lower);

      sum += unit * BigInt(Math.round(slice * 10_000));

      if (upper === null || quantity <= upper) {
        return divRound(sum, BigInt(Math.round(quantity * 10_000)));
      }
    }

    lower = upper;
  }

  return fail("the last tier has no upTo");
}

/** A group of lines. With `hideDetail` the customer sees only its total. */
export interface QuoteLineGroup {
  readonly key: string;
  readonly title: string;
  readonly hideDetail: boolean;
}

/** What to set on one line, by position; a field left out keeps its value. */
export interface QuoteLineTermsInput {
  readonly position: number;
  /** A group key from `setLineGroups`, or `null` to leave the group. */
  readonly group?: string | null;
  readonly billingMethod?: QuoteBillingMethod;
  /** Sets the unit amount from the quantity; `null` clears the description. */
  readonly pricing?: QuoteLinePricing | null;
  /** Whether the line continues to an order or invoice. Default true. */
  readonly continue?: boolean;
}

export interface QuoteLineTerms {
  readonly position: number;
  readonly group?: string;
  readonly billingMethod: QuoteBillingMethod;
  readonly pricing?: QuoteLinePricing;
  readonly continue: boolean;
  /** The line's net amount in minor units, as text. */
  readonly net: string;
}

/** A line that continues to an order or invoice. */
export interface ContinuingLine {
  readonly position: number;
  readonly description: string;
  readonly quantity: number;
  /** In minor units, as text. */
  readonly unitAmount: string;
  readonly billingMethod: QuoteBillingMethod;
}

/** A set of alternative quotes of one deal. */
export interface QuoteAlternatives {
  readonly id: string;
  readonly dealId: string;
  /** The quote the customer accepted, once one was. */
  readonly acceptedQuoteId?: string;
  readonly quotes: readonly {
    readonly quoteId: string;
    readonly label?: string;
    readonly status: string;
    /** In minor units, as text. */
    readonly total: string;
  }[];
}

/** Line groups, billing methods, tiered prices and alternative quotes. */
export interface QuoteTerms {
  /**
   * Replaces the groups of a draft quote. Lines of a group with `hideDetail`
   * show the customer one line with the group's net total.
   */
  setLineGroups(input: {
    quoteId: string;
    groups: readonly QuoteLineGroup[];
  }): AsyncResult<readonly QuoteLineGroup[]>;
  /**
   * Sets groups, billing methods and prices of lines by position. Call it after
   * `create` or the line setter, which replace the lines and their terms.
   */
  setLineTerms(input: {
    quoteId: string;
    terms: readonly QuoteLineTermsInput[];
  }): AsyncResult<{ readonly updated: number }>;
  /** The groups and the terms of every line, for staff. */
  getLineTerms(
    quoteId: string,
  ): AsyncResult<{
    readonly groups: readonly QuoteLineGroup[];
    readonly lines: readonly QuoteLineTerms[];
  }>;
  /**
   * After acceptance: the lines at `positions` continue to the order or invoice
   * and every other line stops. Returns the lines that continue.
   */
  chooseContinuation(input: {
    quoteId: string;
    positions: readonly number[];
  }): AsyncResult<readonly ContinuingLine[]>;
  /** The lines that continue (all of them before a choice). */
  continuingLines(quoteId: string): AsyncResult<readonly ContinuingLine[]>;
  /**
   * Offers two to ten quotes of a deal as alternatives. When the customer
   * accepts one, the others are withdrawn and the deal is won.
   */
  createAlternatives(input: {
    organizationId: string;
    dealId: string;
    quotes: readonly { readonly quoteId: string; readonly label?: string }[];
  }): AsyncResult<QuoteAlternatives>;
  /** The alternatives of a deal, or `null` when it has none. */
  getAlternatives(input: {
    organizationId: string;
    dealId: string;
  }): AsyncResult<QuoteAlternatives | null>;
}

function groupOf(value: unknown): QuoteLineGroup {
  const row = recordOf(value, "quote line group");

  return {
    key: textOf(row["key"]),
    title: textOf(row["title"]),
    hideDetail: row["hideDetail"] === true,
  };
}

function pricingOf(value: unknown): QuoteLinePricing | undefined {
  if (!isRecord(value)) {
    return undefined;
  }

  if (value["kind"] === "cost_plus") {
    return {
      kind: "cost_plus",
      cost: textOf(value["cost"]),
      markupBps: Number(value["markupBps"]),
    };
  }

  return {
    kind: "tiered",
    mode: value["mode"] === "graduated" ? "graduated" : "volume",
    tiers: recordsOf(value["tiers"], "tiers").map((tier) => ({
      upTo: typeof tier["upTo"] === "number" ? tier["upTo"] : null,
      unitAmount: textOf(tier["unitAmount"]),
    })),
  };
}

function continuingOf(value: unknown, fn: string): readonly ContinuingLine[] {
  return recordsOf(value, fn).map((row) => ({
    position: Number(row["position"]),
    description: textOf(row["description"]),
    quantity: Number(row["quantity"]),
    unitAmount: textOf(row["unitAmount"]),
    billingMethod: enumOrThrow(
      row["billingMethod"],
      BILLING_METHODS,
      "billing method",
    ),
  }));
}

function alternativesOf(value: unknown): QuoteAlternatives {
  const row = recordOf(value, "quote alternatives");
  const accepted = optionalText(row["acceptedQuote"]);

  return {
    id: textOf(row["id"]),
    dealId: textOf(row["deal"]),
    ...(accepted === undefined ? {} : { acceptedQuoteId: accepted }),
    quotes: recordsOf(row["quotes"], "quote alternatives").map((item) => {
      const label = optionalText(item["label"]);

      return {
        quoteId: textOf(item["quote"]),
        status: textOf(item["status"]),
        total: textOf(item["total"]),
        ...(label === undefined ? {} : { label }),
      };
    }),
  };
}

/** The `QuoteTerms` methods over a block call. */
export function quoteTerms(call: BlockCall): QuoteTerms {
  return {
    setLineGroups: ({ quoteId, groups }) =>
      call("set_quote_line_groups", { quote: quoteId, groups }, (value) =>
        recordsOf(value, "set_quote_line_groups").map(groupOf),
      ),
    setLineTerms: ({ quoteId, terms }) =>
      call(
        "set_quote_line_terms",
        { quote: quoteId, terms: terms.map((term) => ({ ...term })) },
        (value) => ({
          updated: Number(recordOf(value, "set_quote_line_terms")["updated"]),
        }),
      ),
    getLineTerms: (quoteId) =>
      call("get_quote_line_terms", { quote: quoteId }, (value) => {
        const row = recordOf(value, "get_quote_line_terms");

        return {
          groups: recordsOf(row["groups"], "get_quote_line_terms").map(groupOf),
          lines: recordsOf(row["lines"], "get_quote_line_terms").map((line) => {
            const group = optionalText(line["group"]);
            const pricing = pricingOf(line["pricing"]);

            return {
              position: Number(line["position"]),
              billingMethod: enumOrThrow(
                line["billingMethod"],
                BILLING_METHODS,
                "billing method",
              ),
              continue: line["continue"] !== false,
              net: textOf(line["net"]),
              ...(group === undefined ? {} : { group }),
              ...(pricing === undefined ? {} : { pricing }),
            };
          }),
        };
      }),
    chooseContinuation: ({ quoteId, positions }) =>
      call(
        "choose_quote_continuation",
        { quote: quoteId, positions: [...positions] },
        (value) => continuingOf(value, "choose_quote_continuation"),
      ),
    continuingLines: (quoteId) =>
      call("quote_continuing_lines", { quote: quoteId }, (value) =>
        continuingOf(value, "quote_continuing_lines"),
      ),
    createAlternatives: ({ organizationId, dealId, quotes }) =>
      call(
        "create_quote_alternatives",
        {
          tenant: organizationId,
          deal: dealId,
          quotes: quotes.map((item) => ({
            quote: item.quoteId,
            label: item.label ?? null,
          })),
        },
        alternativesOf,
      ),
    getAlternatives: ({ organizationId, dealId }) =>
      call(
        "get_quote_alternatives",
        { tenant: organizationId, deal: dealId },
        (value) => (value === null ? null : alternativesOf(value)),
      ),
  };
}
