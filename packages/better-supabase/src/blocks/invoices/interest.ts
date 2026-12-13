import type { Money } from "../../commerce/money.ts";

import { money } from "../../commerce/money.ts";
import { temporal } from "../../core/temporal-required.ts";

/**
 * A yearly interest rate in basis points, valid from a date until the next
 * entry.
 */
export interface InterestRate {
  /** The first day the rate applies, as `YYYY-MM-DD`. */
  readonly from: string;
  readonly bps: number;
}

/**
 * The Dutch statutory interest for consumer debts (wettelijke rente, article
 * 6:119 of the Dutch Civil Code), as changed on each date. The government sets
 * it by decree, usually on 1 January and 1 July.
 *
 * Source: rijksoverheid.nl, "Wettelijke rente", read 2026-12. This table is a
 * snapshot: the app must add each new rate when it is published, or pass its
 * own table. A day after the last entry uses the last rate.
 */
export const STATUTORY_INTEREST_RATES: readonly InterestRate[] = Object.freeze([
  { from: "2015-01-01", bps: 200 },
  { from: "2023-01-01", bps: 400 },
  { from: "2023-07-01", bps: 600 },
  { from: "2024-01-01", bps: 700 },
  { from: "2025-01-01", bps: 600 },
  { from: "2026-01-01", bps: 400 },
]);

/**
 * The Dutch statutory commercial interest for debts between businesses and with
 * a public body (wettelijke handelsrente, article 6:119a): the ECB main
 * refinancing rate on the first day of the half year plus eight percentage
 * points, set on 1 January and 1 July.
 *
 * Source: rijksoverheid.nl, "Wettelijke rente", read 2026-12. This table is a
 * snapshot: the app must add each new rate when it is published, or pass its
 * own table. A day after the last entry uses the last rate.
 */
export const COMMERCIAL_INTEREST_RATES: readonly InterestRate[] = Object.freeze(
  [
    { from: "2016-01-01", bps: 805 },
    { from: "2016-07-01", bps: 800 },
    { from: "2023-01-01", bps: 1050 },
    { from: "2023-07-01", bps: 1200 },
    { from: "2024-01-01", bps: 1250 },
    { from: "2024-07-01", bps: 1225 },
    { from: "2025-01-01", bps: 1115 },
    { from: "2025-07-01", bps: 1015 },
    { from: "2026-07-01", bps: 1040 },
  ],
);

/** What `lateInterest` computes over. */
export interface LateInterestInput {
  /** The unpaid amount, in any currency. */
  readonly principal: Money;
  /** The first day the debtor is in default, usually the day after the due date. */
  readonly from: Temporal.PlainDate | string;
  /** The day the debt is paid; interest runs up to, not including, this day. */
  readonly until: Temporal.PlainDate | string;
  /** `STATUTORY_INTEREST_RATES`, `COMMERCIAL_INTEREST_RATES` or the app's own. */
  readonly rates: readonly InterestRate[];
}

/** A run of days with one rate and one base inside an interest year. */
export interface LateInterestPeriod {
  readonly from: Temporal.PlainDate;
  readonly until: Temporal.PlainDate;
  readonly days: number;
  readonly bps: number;
  readonly base: Money;
}

/** One interest year: its base and the interest added to the principal after it. */
export interface LateInterestYear {
  readonly from: Temporal.PlainDate;
  readonly until: Temporal.PlainDate;
  readonly base: Money;
  readonly interest: Money;
}

/** The interest owed, with the years and rate periods it came from. */
export interface LateInterest {
  readonly interest: Money;
  readonly days: number;
  readonly years: readonly LateInterestYear[];
  readonly periods: readonly LateInterestPeriod[];
}

const DAYS_PER_YEAR = 365n;
const BPS = 10_000n;

const halfUp = (numerator: bigint, denominator: bigint): bigint =>
  (numerator * 2n + denominator) / (denominator * 2n);

/**
 * Statutory or commercial interest per day over `principal`, in whole minor
 * units. A day is 1/365 of the yearly rate. The rate changes on the dates of
 * `rates`, and after each full year counted from `from` the year's interest is
 * rounded half a unit up and added to the principal, as article 6:119 paragraph
 * 2 requires. Throws a `RangeError` when `until` is before `from`, when `rates`
 * are out of date order, or when no rate covers `from`.
 */
export function lateInterest(input: LateInterestInput): LateInterest {
  const { PlainDate } = temporal();
  const from = PlainDate.from(input.from);
  const until = PlainDate.from(input.until);
  const { currency } = input.principal;

  if (PlainDate.compare(until, from) < 0) {
    throw new RangeError("until comes before from");
  }

  const rates = input.rates.map((rate) => ({
    from: PlainDate.from(rate.from),
    bps: rate.bps,
  }));

  for (const [index, rate] of rates.entries()) {
    if (!Number.isInteger(rate.bps) || rate.bps < 0) {
      throw new RangeError(
        "A rate is a whole, non-negative number of basis points",
      );
    }

    const before = rates[index - 1];

    if (before && PlainDate.compare(before.from, rate.from) >= 0) {
      throw new RangeError("rates must be in date order");
    }
  }

  const first = rates[0];

  if (
    PlainDate.compare(until, from) > 0 &&
    (!first || PlainDate.compare(first.from, from) > 0)
  ) {
    throw new RangeError(`No rate covers ${from.toString()}`);
  }

  const rateOn = (date: Temporal.PlainDate): number => {
    let bps = 0;

    for (const rate of rates) {
      if (PlainDate.compare(rate.from, date) > 0) {
        break;
      }

      bps = rate.bps;
    }

    return bps;
  };

  const nextChange = (
    date: Temporal.PlainDate,
  ): Temporal.PlainDate | undefined =>
    rates.find((rate) => PlainDate.compare(rate.from, date) > 0)?.from;

  const years: LateInterestYear[] = [];
  const periods: LateInterestPeriod[] = [];
  let base = input.principal.amount;
  let total = 0n;
  let yearStart = from;
  let anniversary = 1;

  while (PlainDate.compare(yearStart, until) < 0) {
    const fullYear = from.add({ years: anniversary });
    const yearEnd = PlainDate.compare(fullYear, until) < 0 ? fullYear : until;
    let scaled = 0n;
    let cursor = yearStart;

    while (PlainDate.compare(cursor, yearEnd) < 0) {
      const change = nextChange(cursor);

      const end =
        change && PlainDate.compare(change, yearEnd) < 0 ? change : yearEnd;

      const days = cursor.until(end, { largestUnit: "days" }).days;
      const bps = rateOn(cursor);

      scaled += base * BigInt(bps) * BigInt(days);
      periods.push({
        from: cursor,
        until: end,
        days,
        bps,
        base: money(base, currency),
      });
      cursor = end;
    }

    const interest = halfUp(scaled, BPS * DAYS_PER_YEAR);

    years.push({
      from: yearStart,
      until: yearEnd,
      base: money(base, currency),
      interest: money(interest, currency),
    });
    total += interest;
    base += interest;
    yearStart = yearEnd;
    anniversary += 1;
  }

  return {
    interest: money(total, currency),
    days: from.until(until, { largestUnit: "days" }).days,
    years,
    periods,
  };
}
