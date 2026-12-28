// How a UBL document rounds: the VAT groups and the cents they leave.

import type { Line } from "../blocks/invoices/invoices.ts";
import type { Money } from "../commerce/money.ts";
import type { TaxCategoryCode } from "./vat-categories.ts";

import { roundDiv } from "../core/round-div.ts";
import { decimalOf, decimalText, quantityText } from "./ubl-numbers.ts";

/**
 * Totals of an app that sums the unrounded line amounts per VAT category and
 * rate and rounds each sum once, half away from zero. The cents the rounded
 * lines miss go onto the largest line of the group, so the lines add up to the
 * stored totals (BR-CO-10 and BR-S-08).
 */
export interface UblRounding {
  readonly per: "vat-group";
  /**
   * The discount on the whole invoice, for an app that takes it off the
   * unrounded sums before it rounds them. Without it the discount is the
   * invoice's `discountTotal` less the rounded line discounts, spread over the
   * groups in whole cents, which can put a cent in another group than the app
   * did when the invoice has more than one rate.
   */
  readonly documentDiscount?: {
    /** A percentage of the lines, in basis points. */
    readonly bps?: number;
    /** A fixed amount, taken off after the percentage. */
    readonly amount?: Money;
  };
}

/** The part of a counted line the rounding per group reads and changes. */
interface RoundedLine {
  readonly line: Pick<Line, "taxRateBps">;
  readonly category: TaxCategoryCode;
  readonly base: bigint;
  readonly exact: bigint;
  readonly moved: boolean;
  readonly net: bigint;
  readonly tax: bigint;
}

/**
 * The VAT a rate gives on an amount, rounded half away from zero: on top of a
 * net amount, or the part of a gross amount the rate accounts for.
 */
export const taxOn = (
  amount: bigint,
  rateBps: number,
  inclusive: boolean,
): bigint =>
  roundDiv(
    amount * BigInt(rateBps),
    inclusive ? 10_000n + BigInt(rateBps) : 10_000n,
  );

export const groupKey = (category: TaxCategoryCode, rateBps: number): string =>
  `${category}:${rateBps}`;

/** What `exact` amounts are scaled by: ten quantity decimals and a discount. */
export const EXACT: bigint = 10n ** 14n;

/**
 * Brings each group's lines to its unrounded sum, rounded once. The cents go
 * onto the line that is largest in the direction of that sum, so a deduction
 * keeps its amount. A line gives up no more than it has, since past zero its
 * price would be negative (BR-27); the next largest line gives the rest.
 */
export function roundPerGroup<T extends RoundedLine>(
  lines: readonly T[],
  inclusive: boolean,
): T[] {
  const rounded = [...lines];

  const groups = Map.groupBy(lines.entries(), ([, item]) =>
    groupKey(item.category, item.line.taxRateBps),
  );

  for (const members of groups.values()) {
    const target = roundDiv(
      members.reduce((sum, [, item]) => sum + item.exact, 0n),
      EXACT,
    );

    const direction = target < 0n ? -1n : 1n;

    // How many cents the lines miss, positive when the lines have to grow.
    let missing =
      (target - members.reduce((sum, [, item]) => sum + item.base, 0n)) *
      direction;

    const largestFirst = members.toSorted(([, a], [, b]) => {
      const difference = (b.exact - a.exact) * direction;

      if (difference === 0n) {
        return 0;
      }

      return difference > 0n ? 1 : -1;
    });

    for (const [index, item] of largestFirst) {
      if (missing === 0n) {
        break;
      }

      const size = item.base * direction;
      const emptied = missing + size < 0n;
      const base = emptied ? 0n : item.base + missing * direction;
      const tax = taxOn(base, item.line.taxRateBps, inclusive);

      missing = emptied ? missing + size : 0n;
      rounded[index] = {
        ...item,
        base,
        moved: true,
        net: inclusive ? base - tax : base,
        tax,
      };
    }
  }

  return rounded;
}

/**
 * Each group's share of a document discount taken off the unrounded sums: the
 * rounded sum less the rounded sum after the discount.
 */
export function exactAllowances(
  lines: readonly RoundedLine[],
  discount: NonNullable<UblRounding["documentDiscount"]>,
  currency: string,
): ReadonlyMap<string, bigint> {
  const bps = discount.bps ?? 0;
  const fixed = discount.amount?.amount ?? 0n;

  if (!Number.isInteger(bps) || bps < 0 || bps > 10_000 || fixed < 0n) {
    throw new TypeError(
      "toUbl: rounding.documentDiscount needs bps as a whole number from 0 to 10000 and an amount that isn't negative",
    );
  }

  if (discount.amount !== undefined && discount.amount.currency !== currency) {
    throw new TypeError(
      `toUbl: rounding.documentDiscount is in ${discount.amount.currency}, and the invoice in ${currency}`,
    );
  }

  const sums = new Map<string, bigint>();

  for (const item of lines) {
    const key = groupKey(item.category, item.line.taxRateBps);

    sums.set(key, (sums.get(key) ?? 0n) + item.exact);
  }

  const total = [...sums.values()].reduce((sum, value) => sum + value, 0n);
  const size = total < 0n ? -total : total;
  const kept = size * BigInt(10_000 - bps) - fixed * EXACT * 10_000n;

  return new Map(
    [...sums].map(([key, sum]) => [
      key,
      size === 0n
        ? 0n
        : roundDiv(sum, EXACT) -
          roundDiv(sum * (kept < 0n ? 0n : kept), size * 10_000n * EXACT),
    ]),
  );
}

/** The decimals a net price may have beyond the currency's own. */
const PRICE_PLACES = 4;

/**
 * The net price (BT-146) and base quantity (BT-149) of a line whose prices
 * include VAT, or whose amount carries cents of its group's rounding, so that
 * the quantity times the price over the base quantity is `amount`, the line's
 * net amount before its allowance (PEPPOL-EN16931-R120). The price is per unit
 * when `amount` divides by the quantity within four more decimals than the
 * currency has; otherwise it is `amount` itself for the whole quantity as the
 * base quantity, which states it exactly instead of rounding.
 */
export function priceOf(
  item: { readonly line: Pick<Line, "quantity" | "taxRateBps" | "unitAmount"> },
  amount: bigint,
  minor: number,
): { readonly price: string; readonly baseQuantity?: string } {
  const { digits, scale } = decimalOf(item.line.quantity);

  if (digits === 0n) {
    const unit = item.line.unitAmount.amount;

    return {
      price: decimalText(
        unit - taxOn(unit, item.line.taxRateBps, true),
        minor,
        minor,
      ),
    };
  }

  const numerator = amount * scale * 10n ** BigInt(PRICE_PLACES);

  if (numerator % digits === 0n) {
    return {
      price: decimalText(numerator / digits, minor + PRICE_PLACES, minor),
    };
  }

  return {
    price: decimalText(digits < 0n ? -amount : amount, minor, minor),
    baseQuantity: quantityText(Math.abs(item.line.quantity)),
  };
}
