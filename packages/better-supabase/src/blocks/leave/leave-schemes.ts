import type { LeaveTaken } from "./leave-balances.ts";

import { temporal } from "../../core/temporal-required.ts";

const whole = (value: number, name: string): number => {
  if (!Number.isSafeInteger(value) || value < 0) {
    throw new RangeError(`${name} is a whole, non-negative amount`);
  }

  return value;
};

/** One step of an age scheme: from `fromAge` years, `amount` a year. */
export interface AgeLeaveTier {
  readonly fromAge: number;
  /** Whole units a year, such as minutes. */
  readonly amount: number;
}

/** What `ageLeaveEntitlement` needs. */
export interface AgeLeaveInput {
  readonly tiers: readonly AgeLeaveTier[];
  readonly birthDate: Temporal.PlainDate | string;
  readonly year: number;
  /**
   * The day the age is read on. A collective agreement usually counts the age
   * on 1 January of the year (the default), some on 31 December.
   */
  readonly ageOn?: "start_of_year" | "end_of_year" | undefined;
}

/** The age in whole years on a day. */
export function ageOn(
  birthDate: Temporal.PlainDate | string,
  on: Temporal.PlainDate | string,
): number {
  const { PlainDate } = temporal();
  const born = PlainDate.from(birthDate);
  const day = PlainDate.from(on);

  if (PlainDate.compare(day, born) < 0) {
    return 0;
  }

  return born.until(day, { largestUnit: "years" }).years;
}

/**
 * The days a year an age scheme gives (leeftijdsdagen): the amount of the
 * highest tier whose `fromAge` the employee has reached. Pass the result to
 * `proRataEntitlement` for a start or end during the year.
 */
export function ageLeaveEntitlement(input: AgeLeaveInput): number {
  const { PlainDate } = temporal();

  const on =
    input.ageOn === "end_of_year"
      ? PlainDate.from({ year: input.year, month: 12, day: 31 })
      : PlainDate.from({ year: input.year, month: 1, day: 1 });

  const age = ageOn(input.birthDate, on);
  let best: AgeLeaveTier | undefined;

  for (const tier of input.tiers) {
    whole(tier.amount, "amount");

    if (tier.fromAge <= age && (!best || tier.fromAge > best.fromAge)) {
      best = tier;
    }
  }

  return best?.amount ?? 0;
}

/** What `advEntitlement` needs. */
export interface AdvInput {
  /** Minutes a week the employee works on this contract. */
  readonly contractMinutesPerWeek: number;
  /** Minutes in a full-time week that employees work, such as 40 hours. */
  readonly fullTimeMinutesPerWeek: number;
  /**
   * Minutes in the full-time week the collective agreement pays for, such as 36
   * hours. The difference with the full-time week is built as ADV leave.
   */
  readonly paidMinutesPerWeek: number;
  /** Weeks the scheme counts in a year; 52 by default. */
  readonly weeks?: number | undefined;
}

/**
 * The ADV minutes a year (arbeidsduurverkorting). A full-time employee who
 * works 40 hours and is paid for 36 builds 4 hours a week, 208 hours over 52
 * weeks. A part-time contract builds the same share of it as its share of the
 * full-time week. Use `proRataEntitlement` for a start or end during the year.
 */
export function advEntitlement(input: AdvInput): number {
  const weeks = input.weeks ?? 52;

  const contract = whole(
    input.contractMinutesPerWeek,
    "contractMinutesPerWeek",
  );

  const fullTime = whole(
    input.fullTimeMinutesPerWeek,
    "fullTimeMinutesPerWeek",
  );

  const paid = whole(input.paidMinutesPerWeek, "paidMinutesPerWeek");

  if (fullTime === 0) {
    throw new RangeError("fullTimeMinutesPerWeek must be above zero");
  }

  if (!Number.isInteger(weeks) || weeks <= 0) {
    throw new RangeError("weeks is a whole number above zero");
  }

  const reduction = Math.max(0, fullTime - paid);

  return Math.round(
    (reduction * weeks * Math.min(contract, fullTime)) / fullTime,
  );
}

/** A period the whole organization is closed, both days included. */
export interface CollectiveClosure {
  readonly from: Temporal.PlainDate | string;
  readonly to: Temporal.PlainDate | string;
  readonly label?: string | undefined;
}

/** What `closureLeave` needs. */
export interface ClosureLeaveInput {
  readonly closures: readonly CollectiveClosure[];
  /** The minutes the employee works on each ISO weekday (1 is Monday). */
  readonly schedule: Readonly<Partial<Record<number, number>>>;
  /** Days that are no workday, such as public holidays, `YYYY-MM-DD`. */
  readonly holidays?: readonly (Temporal.PlainDate | string)[] | undefined;
  /** The first day of employment; closure days before it are not charged. */
  readonly startOn?: Temporal.PlainDate | string | undefined;
  /** The last day of employment. */
  readonly endOn?: Temporal.PlainDate | string | undefined;
}

/**
 * The leave a collective closure takes from one employee, one entry per
 * scheduled workday inside a closure: the minutes the employee would have
 * worked that day. Weekends not in the schedule, public holidays and days
 * outside the employment give none. Overlapping closures count a day once. Pass
 * the result as `taken` to `leaveBalances`.
 */
export function closureLeave(input: ClosureLeaveInput): readonly LeaveTaken[] {
  const { PlainDate } = temporal();
  const holidays = new Set((input.holidays ?? []).map(String));
  const start = input.startOn ? PlainDate.from(input.startOn) : undefined;
  const end = input.endOn ? PlainDate.from(input.endOn) : undefined;
  const days = new Map<string, number>();

  for (const closure of input.closures) {
    const to = PlainDate.from(closure.to);

    for (
      let day = PlainDate.from(closure.from);
      PlainDate.compare(day, to) <= 0;
      day = day.add({ days: 1 })
    ) {
      const key = day.toString();
      const minutes = input.schedule[day.dayOfWeek] ?? 0;

      if (
        minutes > 0 &&
        !holidays.has(key) &&
        !(start && PlainDate.compare(day, start) < 0) &&
        !(end && PlainDate.compare(day, end) > 0)
      ) {
        days.set(key, whole(minutes, "schedule minutes"));
      }
    }
  }

  return [...days]
    .toSorted(([a], [b]) => a.localeCompare(b))
    .map(([on, amount]) => ({ on, amount }));
}
