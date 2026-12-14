import type { TimeRuleConditions, TimeRuleInput } from "./time-rules.ts";

/** How an allowance is given: as money on the payslip or as time off. */
export type AllowanceSettlement = "payout" | "time_for_time";

/** What `allowanceRule` needs: a percentage on top of the pay for a window. */
export interface AllowanceRuleInput {
  readonly name: string;
  /** The hour type, such as `evening` or `sunday`. */
  readonly hourType: string;
  /** The wage component the allowance is paid as. */
  readonly component?: string | undefined;
  /** The allowance on top of the normal pay: 50 means 150% of the hour. */
  readonly percent: number;
  /** ISO weekdays, 1 is Monday. Leave out for every day. */
  readonly weekdays?: readonly number[] | undefined;
  /** `HH:MM`; a `from` after `to` wraps midnight. */
  readonly from?: string | undefined;
  readonly to?: string | undefined;
  /** `true` for public holidays only. */
  readonly publicHoliday?: boolean | undefined;
}

/**
 * A time rule for an allowance (toeslag) of a percentage in a time window, on
 * some weekdays or on public holidays. Save it in a profile's `rules`; the
 * first matching rule claims a minute, so list holidays before weekdays.
 */
export function allowanceRule(input: AllowanceRuleInput): TimeRuleInput {
  if (!Number.isFinite(input.percent) || input.percent < 0) {
    throw new RangeError("An allowance percentage is zero or more");
  }

  const conditions: TimeRuleConditions = {
    ...(input.weekdays ? { weekdays: input.weekdays } : {}),
    ...(input.from === undefined ? {} : { from: input.from }),
    ...(input.to === undefined ? {} : { to: input.to }),
    ...(input.publicHoliday === undefined
      ? {}
      : { publicHoliday: input.publicHoliday }),
  };

  return {
    name: input.name,
    hourType: input.hourType,
    ...(input.component === undefined ? {} : { component: input.component }),
    multiplierBps: Math.round((100 + input.percent) * 100),
    conditions,
  };
}

/** The fields `settleAllowances` reads from a `TimeRuleTotal`. */
export interface AllowanceTotal {
  readonly userId: string;
  readonly hourType: string;
  readonly component?: string | undefined;
  readonly multiplierBps: number;
  readonly minutes: number;
}

/** What `settleAllowances` needs. */
export interface SettleAllowancesInput {
  readonly totals: readonly AllowanceTotal[];
  /** How each hour type settles; a type left out uses `defaultSettlement`. */
  readonly settlement?: Readonly<Record<string, AllowanceSettlement>>;
  /** Default `payout`. */
  readonly defaultSettlement?: AllowanceSettlement | undefined;
  /** The gross hourly rate per user, in minor units. A payout needs one. */
  readonly hourlyRates?: Readonly<Record<string, number>>;
}

/** An allowance paid out, in minor units. */
export interface AllowancePayout {
  readonly userId: string;
  readonly hourType: string;
  readonly component?: string | undefined;
  /** The minutes worked in the hour type. */
  readonly minutes: number;
  /** The minutes the allowance adds: the minutes times the percentage. */
  readonly allowanceMinutes: number;
  readonly amount: number;
}

/** An allowance credited as time for time. */
export interface AllowanceCredit {
  readonly userId: string;
  readonly hourType: string;
  readonly minutes: number;
  /** The minutes of time off the allowance earns. */
  readonly creditMinutes: number;
}

/** What `settleAllowances` returns. */
export interface AllowanceSettlementResult {
  readonly payouts: readonly AllowancePayout[];
  readonly credits: readonly AllowanceCredit[];
  /** Money per user, and time off per user in minutes. */
  readonly amountByUser: Readonly<Record<string, number>>;
  readonly creditMinutesByUser: Readonly<Record<string, number>>;
}

/**
 * Turns the totals of a time-rules run into allowances. A total at 150% earns
 * half its minutes as an allowance. An allowance either pays out, at the user's
 * hourly rate, or is credited as the same number of minutes of time off. Totals
 * at 100% or less earn nothing. Throws a `RangeError` when a payout has no rate
 * for its user.
 */
export function settleAllowances(
  input: SettleAllowancesInput,
): AllowanceSettlementResult {
  const payouts: AllowancePayout[] = [];
  const credits: AllowanceCredit[] = [];
  const amountByUser: Record<string, number> = {};
  const creditMinutesByUser: Record<string, number> = {};

  for (const total of input.totals) {
    if (!Number.isSafeInteger(total.minutes) || total.minutes < 0) {
      throw new RangeError("Total minutes are whole and not negative");
    }

    const allowanceMinutes = Math.round(
      (total.minutes * Math.max(0, total.multiplierBps - 10_000)) / 10_000,
    );

    if (allowanceMinutes === 0) {
      continue;
    }

    const mode =
      (input.settlement && Object.hasOwn(input.settlement, total.hourType)
        ? input.settlement[total.hourType]
        : undefined) ??
      input.defaultSettlement ??
      "payout";

    if (mode === "time_for_time") {
      credits.push({
        userId: total.userId,
        hourType: total.hourType,
        minutes: total.minutes,
        creditMinutes: allowanceMinutes,
      });
      creditMinutesByUser[total.userId] =
        (creditMinutesByUser[total.userId] ?? 0) + allowanceMinutes;

      continue;
    }

    const rate =
      input.hourlyRates && Object.hasOwn(input.hourlyRates, total.userId)
        ? input.hourlyRates[total.userId]
        : undefined;

    if (rate === undefined || !Number.isSafeInteger(rate) || rate < 0) {
      throw new RangeError(`No hourly rate for ${total.userId}`);
    }

    const amount = Math.round((allowanceMinutes * rate) / 60);

    payouts.push({
      userId: total.userId,
      hourType: total.hourType,
      component: total.component,
      minutes: total.minutes,
      allowanceMinutes,
      amount,
    });
    amountByUser[total.userId] = (amountByUser[total.userId] ?? 0) + amount;
  }

  return { payouts, credits, amountByUser, creditMinutesByUser };
}
