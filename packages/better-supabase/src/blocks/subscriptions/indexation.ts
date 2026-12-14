import type { Money } from "../../commerce/money.ts";

import { applyRate, money } from "../../commerce/money.ts";
import { temporal } from "../../core/temporal-required.ts";

/** What an indexation raises. */
export type IndexationKind = "rate" | "subscription" | "price_list";

/**
 * One price an indexation can raise: a rate, a subscription or a price list
 * line.
 */
export interface IndexationItem {
  readonly kind: IndexationKind;
  readonly id: string;
  /** The price now: per hour, per period or per unit. */
  readonly amount: Money;
  /** The day the current price took effect. */
  readonly validFrom: Temporal.PlainDate | string;
  /** Items outside the indexation, such as a fixed-price contract. */
  readonly excluded?: boolean | undefined;
}

export interface IndexationInput {
  /** The day the new prices take effect. */
  readonly effectiveOn: Temporal.PlainDate | string;
  /** The increase as a decimal rate string, such as `"0.035"` for 3.5%. */
  readonly rate: string;
  /** Round each new price to a multiple of this many minor units. Default 1. */
  readonly roundTo?: bigint | undefined;
  /** The day the plan is made; `effectiveOn` may not lie before it. */
  readonly today: Temporal.PlainDate | string;
  readonly items: readonly IndexationItem[];
}

/** Why an item stays as it is. */
export type IndexationSkip =
  | "excluded"
  | "already_effective"
  | "unchanged"
  | "no_price";

/** One new price version the indexation writes. */
export interface IndexationChange {
  readonly kind: IndexationKind;
  readonly id: string;
  readonly from: Money;
  readonly to: Money;
  readonly difference: Money;
  /** The new version starts here; the old one ends the day before. */
  readonly effectiveOn: Temporal.PlainDate;
}

export interface IndexationPreview {
  readonly effectiveOn: Temporal.PlainDate;
  readonly changes: readonly IndexationChange[];
  readonly skipped: readonly {
    readonly kind: IndexationKind;
    readonly id: string;
    readonly reason: IndexationSkip;
  }[];
  /** What the changes add to one period's price, per currency. */
  readonly difference: readonly Money[];
}

/**
 * Previews an indexation: each item's new price from `effectiveOn`, rounded
 * half even to the nearest multiple of `roundTo`. It is a plan, never a write.
 * Each change is a new price version that starts on `effectiveOn`, so time
 * already recorded keeps the price it was written at: nothing before
 * `effectiveOn` changes, and `effectiveOn` may not lie in the past. An item
 * that is excluded, has no price, whose current price already started on or
 * after `effectiveOn` (it was indexed), or whose price would not change is
 * skipped. Throws a `RangeError` for an `effectiveOn` before `today` or a rate
 * that is not a decimal above -1.
 */
export function previewIndexation(input: IndexationInput): IndexationPreview {
  const { PlainDate } = temporal();
  const effectiveOn = PlainDate.from(input.effectiveOn);
  const roundTo = input.roundTo ?? 1n;

  if (PlainDate.compare(effectiveOn, PlainDate.from(input.today)) < 0) {
    throw new RangeError(
      "An indexation takes effect today or later: recorded hours never change",
    );
  }

  if (roundTo < 1n) {
    throw new RangeError("roundTo is 1 minor unit or more");
  }

  if (!/^-?\d+(\.\d+)?$/.test(input.rate) || input.rate.startsWith("-1")) {
    throw new RangeError("rate is a decimal such as 0.035");
  }

  const changes: IndexationChange[] = [];
  const skipped: IndexationPreview["skipped"][number][] = [];
  const totals = new Map<string, bigint>();

  for (const item of input.items) {
    const skip = (reason: IndexationSkip): void => {
      skipped.push({ kind: item.kind, id: item.id, reason });
    };

    if (item.excluded) {
      skip("excluded");
      continue;
    }

    if (item.amount.amount <= 0n) {
      skip("no_price");
      continue;
    }

    if (PlainDate.compare(PlainDate.from(item.validFrom), effectiveOn) >= 0) {
      skip("already_effective");
      continue;
    }

    const raised =
      applyRate(item.amount, input.rate).amount + item.amount.amount;

    const steps = (raised + roundTo / 2n) / roundTo;
    const next = money(steps * roundTo, item.amount.currency);

    if (next.amount === item.amount.amount) {
      skip("unchanged");
      continue;
    }

    const difference = money(
      next.amount - item.amount.amount,
      item.amount.currency,
    );

    totals.set(
      difference.currency,
      (totals.get(difference.currency) ?? 0n) + difference.amount,
    );

    changes.push({
      kind: item.kind,
      id: item.id,
      from: item.amount,
      to: next,
      difference,
      effectiveOn,
    });
  }

  return {
    effectiveOn,
    changes,
    skipped,
    difference: [...totals].map(([currency, amount]) =>
      money(amount, currency),
    ),
  };
}
