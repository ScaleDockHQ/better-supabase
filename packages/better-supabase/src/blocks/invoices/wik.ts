import type { Money } from "../../commerce/money.ts";

import { money } from "../../commerce/money.ts";
import { temporal } from "../../core/temporal-required.ts";

/**
 * One bracket of the Dutch collection-cost scale (Besluit vergoeding voor
 * buitengerechtelijke incassokosten, the WIK scale): the rate in basis points
 * over the part of the principal up to `upTo` euro cents.
 */
export interface WikBracket {
  /** The top of the bracket in euro cents; unset for the last bracket. */
  readonly upTo?: bigint;
  readonly bps: number;
}

/** The WIK scale: 15%, 10%, 5%, 1% and 0.5% over rising parts of the principal. */
export const WIK_BRACKETS: readonly WikBracket[] = Object.freeze([
  { upTo: 250_000n, bps: 1500 },
  { upTo: 500_000n, bps: 1000 },
  { upTo: 1_000_000n, bps: 500 },
  { upTo: 20_000_000n, bps: 100 },
  { bps: 50 },
]);

/** The least the scale charges: EUR 40.00, in cents. */
export const WIK_MINIMUM = 4000n;

/** The most the scale charges: EUR 6,775.00, in cents. */
export const WIK_MAXIMUM = 677_500n;

/**
 * The days a consumer has to pay after receiving the notice (the
 * veertiendagenbrief) before collection costs may be charged.
 */
export const WIK_CONSUMER_NOTICE_DAYS = 14;

/** Who owes: a consumer needs the 14-day notice first, a business does not. */
export type WikDebtor = "consumer" | "business";

/** How `wikCollectionCosts` treats VAT on the costs. */
export interface WikVatOptions {
  /**
   * `false` when the creditor cannot deduct VAT, so the debtor pays VAT on top
   * of the costs. Default `true`: no VAT is added.
   */
  readonly creditorDeductsVat?: boolean | undefined;
  /**
   * The VAT rate in basis points, required when `creditorDeductsVat` is
   * `false`.
   */
  readonly vatRateBps?: number | undefined;
}

/** The collection costs for one principal, in euro cents. */
export interface WikCosts {
  readonly costs: Money;
  readonly vat: Money;
  /** `costs` plus `vat`. */
  readonly total: Money;
}

const BPS = 10_000n;

const halfUp = (numerator: bigint, denominator: bigint): bigint =>
  (numerator * 2n + denominator) / (denominator * 2n);

/**
 * The collection costs the WIK scale allows over `principal`: the brackets of
 * `WIK_BRACKETS` added up, rounded half a cent up, at least `WIK_MINIMUM` and
 * at most `WIK_MAXIMUM`. Throws a `RangeError` for an amount that is not a
 * positive EUR amount, or for a missing VAT rate when VAT is added.
 */
export function wikCollectionCosts(
  principal: Money,
  options: WikVatOptions = {},
): WikCosts {
  if (principal.currency !== "EUR") {
    throw new RangeError("The WIK scale is in euros: pass an EUR principal");
  }

  if (principal.amount <= 0n) {
    throw new RangeError("The principal must be more than zero");
  }

  let scaled = 0n;
  let floor = 0n;

  for (const bracket of WIK_BRACKETS) {
    const top =
      bracket.upTo === undefined || bracket.upTo > principal.amount
        ? principal.amount
        : bracket.upTo;

    if (top > floor) {
      scaled += (top - floor) * BigInt(bracket.bps);
    }

    if (bracket.upTo === undefined || bracket.upTo >= principal.amount) {
      break;
    }

    floor = bracket.upTo;
  }

  const rounded = halfUp(scaled, BPS);

  const costs =
    rounded < WIK_MINIMUM
      ? WIK_MINIMUM
      : rounded > WIK_MAXIMUM
        ? WIK_MAXIMUM
        : rounded;

  let vat = 0n;

  if (options.creditorDeductsVat === false) {
    const rate = options.vatRateBps;

    if (rate === undefined || !Number.isInteger(rate) || rate < 0) {
      throw new RangeError(
        "Pass vatRateBps, a whole number of basis points, when the creditor cannot deduct VAT",
      );
    }

    vat = halfUp(costs * BigInt(rate), BPS);
  }

  return {
    costs: money(costs, "EUR"),
    vat: money(vat, "EUR"),
    total: money(costs + vat, "EUR"),
  };
}

/** Whether collection costs may be charged on a day, and from when. */
export type WikChargeable =
  | { readonly chargeable: true; readonly from: Temporal.PlainDate }
  | {
      readonly chargeable: false;
      /** `notice_missing`: a consumer never received the 14-day notice. */
      readonly reason: "notice_missing" | "notice_period_running";
      /** The first day the costs may be charged, once the notice runs. */
      readonly from?: Temporal.PlainDate;
    };

/** What `wikChargeableFrom` checks. */
export interface WikChargeableInput {
  readonly debtor: WikDebtor;
  /** The day the consumer received the 14-day notice. */
  readonly noticeReceivedOn?: Temporal.PlainDate | string | undefined;
  readonly asOf: Temporal.PlainDate | string;
}

/**
 * Whether a step may charge collection costs on `asOf`. A business may be
 * charged at once. A consumer may be charged only after a written notice that
 * gives `WIK_CONSUMER_NOTICE_DAYS` days to pay, counted from the day after it
 * was received, so from the 15th day after receipt.
 */
export function wikChargeableFrom(input: WikChargeableInput): WikChargeable {
  const { PlainDate } = temporal();
  const asOf = PlainDate.from(input.asOf);

  switch (input.debtor) {
    case "business": {
      return { chargeable: true, from: asOf };
    }

    case "consumer": {
      if (input.noticeReceivedOn === undefined) {
        return { chargeable: false, reason: "notice_missing" };
      }

      const from = PlainDate.from(input.noticeReceivedOn).add({
        days: WIK_CONSUMER_NOTICE_DAYS + 1,
      });

      return PlainDate.compare(asOf, from) >= 0
        ? { chargeable: true, from }
        : { chargeable: false, reason: "notice_period_running", from };
    }

    default: {
      const never: never = input.debtor;

      throw new TypeError(`Unknown debtor ${String(never)}`);
    }
  }
}

/** What `wikCollectionCostCharge` needs to know about one invoice. */
export interface WikChargeInput extends WikChargeableInput, WikVatOptions {
  /** What is still open on the invoice: the principal of the scale. */
  readonly balance: Money;
}

const euros = (cents: bigint): string =>
  `${cents / 100n}.${(cents % 100n).toString().padStart(2, "0")}`;

/**
 * The collection-cost charge for one overdue invoice, ready for the invoices
 * block's `charge()`, or `undefined` while a consumer's 14-day notice runs or
 * was never sent. The amount includes VAT when the creditor cannot deduct it.
 */
export function wikCollectionCostCharge(
  input: WikChargeInput,
): { readonly amount: Money; readonly description: string } | undefined {
  if (!wikChargeableFrom(input).chargeable) {
    return undefined;
  }

  const { total } = wikCollectionCosts(input.balance, input);

  return {
    amount: total,
    description: `Collection costs (WIK) over EUR ${euros(input.balance.amount)}`,
  };
}
