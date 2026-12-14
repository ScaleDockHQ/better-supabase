import { temporal } from "../../core/temporal-required.ts";

/**
 * Dutch leave comes in kinds: statutory days (wettelijke vakantiedagen, four
 * times the weekly working hours a year), extra-statutory days (bovenwettelijke
 * vakantiedagen, what a contract or collective agreement adds), age days
 * (leeftijdsdagen, extra days from a certain age) and ADV days
 * (arbeidsduurverkorting, time off for working the full week), each with its
 * own expiry.
 */
export type LeaveEntitlementKind =
  | "statutory"
  | "extra_statutory"
  | "age"
  | "adv";

/**
 * The kinds in the order days are used on a tie of expiry. Statutory days go
 * first because they are the ones that expire first.
 */
export const LEAVE_ENTITLEMENT_KINDS: readonly LeaveEntitlementKind[] =
  Object.freeze(["statutory", "extra_statutory", "age", "adv"]);

/** How long after the end of the year they were accrued days stay usable. */
export interface LeaveExpiryRule {
  readonly months: number;
}

/** An expiry rule per kind; a kind left out keeps the Dutch default. */
export type LeaveExpiryRules = Readonly<
  Partial<Record<LeaveEntitlementKind, LeaveExpiryRule>>
>;

/**
 * The Dutch defaults: statutory days expire 6 months after the year they were
 * accrued, extra-statutory days after 5 years (the limitation period). Age and
 * ADV days are contractual, so they follow the extra-statutory term. A contract
 * or collective agreement may set other terms.
 */
export const DUTCH_LEAVE_EXPIRY: Readonly<
  Record<LeaveEntitlementKind, LeaveExpiryRule>
> = Object.freeze({
  statutory: Object.freeze({ months: 6 }),
  extra_statutory: Object.freeze({ months: 60 }),
  age: Object.freeze({ months: 60 }),
  adv: Object.freeze({ months: 60 }),
});

/** The first day days of `kind` accrued in `year` can no longer be taken. */
export function leaveExpiresOn(
  kind: LeaveEntitlementKind,
  year: number,
  rules: LeaveExpiryRules = {},
): Temporal.PlainDate {
  const { months } = rules[kind] ?? DUTCH_LEAVE_EXPIRY[kind];

  if (!Number.isInteger(months) || months < 0) {
    throw new RangeError("An expiry is a whole number of months");
  }

  return temporal()
    .PlainDate.from({ year: year + 1, month: 1, day: 1 })
    .add({ months });
}

const whole = (value: number, name: string): number => {
  if (!Number.isSafeInteger(value) || value < 0) {
    throw new RangeError(
      `${name} is a whole, non-negative amount, such as minutes or hundredths of a day`,
    );
  }

  return value;
};

/** What `proRataEntitlement` needs. */
export interface ProRataInput {
  /** The full year's entitlement, in whole units such as minutes. */
  readonly yearly: number;
  readonly year: number;
  /** The first day of employment, when it falls in or after `year`. */
  readonly startOn?: Temporal.PlainDate | string | undefined;
  /** The last day of employment, when it falls in or before `year`. */
  readonly endOn?: Temporal.PlainDate | string | undefined;
}

/**
 * The entitlement for the part of `year` someone was employed: the calendar
 * days employed over the days in the year, rounded half up to a whole unit.
 */
export function proRataEntitlement(input: ProRataInput): number {
  const { PlainDate } = temporal();
  const yearly = whole(input.yearly, "yearly");
  const first = PlainDate.from({ year: input.year, month: 1, day: 1 });
  const last = PlainDate.from({ year: input.year, month: 12, day: 31 });

  const start =
    input.startOn === undefined ? first : PlainDate.from(input.startOn);

  const end = input.endOn === undefined ? last : PlainDate.from(input.endOn);
  const from = PlainDate.compare(start, first) > 0 ? start : first;
  const to = PlainDate.compare(end, last) < 0 ? end : last;

  if (PlainDate.compare(from, to) > 0) {
    return 0;
  }

  const employed = from.until(to, { largestUnit: "days" }).days + 1;
  const inYear = first.until(last, { largestUnit: "days" }).days + 1;

  return Math.floor((yearly * employed * 2 + inYear) / (inYear * 2));
}

/** Days granted for one year, of one kind. */
export interface LeaveGrant {
  readonly kind: LeaveEntitlementKind;
  /** The year the days were accrued; they cannot be taken before it. */
  readonly year: number;
  /** Whole units, such as minutes. */
  readonly amount: number;
  /** Overrides the rule, such as when the employee could not take the days. */
  readonly expiresOn?: Temporal.PlainDate | string | undefined;
}

/** Leave taken on a day, in the same units as the grants. */
export interface LeaveTaken {
  readonly on: Temporal.PlainDate | string;
  readonly amount: number;
}

/** What `leaveBalances` needs. */
export interface LeaveBalancesInput {
  readonly grants: readonly LeaveGrant[];
  readonly taken: readonly LeaveTaken[];
  readonly asOf: Temporal.PlainDate | string;
  readonly expiry?: LeaveExpiryRules | undefined;
}

/** One grant after the leave taken and the expiry up to `asOf`. */
export interface LeaveLot {
  readonly kind: LeaveEntitlementKind;
  readonly year: number;
  readonly granted: number;
  readonly used: number;
  readonly expired: number;
  readonly remaining: number;
  readonly expiresOn: Temporal.PlainDate;
}

/** What is left and what expired of one kind. */
export interface LeaveKindBalance {
  readonly remaining: number;
  readonly expired: number;
}

/** Statutory and extra-statutory balances, split by grant. */
export interface LeaveBalances {
  /** Every grant, earliest expiry first. */
  readonly lots: readonly LeaveLot[];
  readonly statutory: LeaveKindBalance;
  readonly extraStatutory: LeaveKindBalance;
  /** The balance of every kind, including `age` and `adv`. */
  readonly byKind: Readonly<Record<LeaveEntitlementKind, LeaveKindBalance>>;
  /** Leave taken that no usable grant covered. */
  readonly overdrawn: number;
}

/**
 * Splits leave into statutory and extra-statutory balances. Each day taken uses
 * the grants of its year or earlier that have not expired on that day, the
 * earliest expiry first and statutory days first on a tie. Whatever is left of
 * a grant on its expiry date expires.
 */
export function leaveBalances(input: LeaveBalancesInput): LeaveBalances {
  const { PlainDate } = temporal();
  const asOf = PlainDate.from(input.asOf);

  const lots = input.grants
    .map((grant) => ({
      kind: grant.kind,
      year: grant.year,
      granted: whole(grant.amount, "amount"),
      used: 0,
      expiresOn:
        grant.expiresOn === undefined
          ? leaveExpiresOn(grant.kind, grant.year, input.expiry)
          : PlainDate.from(grant.expiresOn),
    }))
    .toSorted(
      (a, b) =>
        PlainDate.compare(a.expiresOn, b.expiresOn) ||
        LEAVE_ENTITLEMENT_KINDS.indexOf(a.kind) -
          LEAVE_ENTITLEMENT_KINDS.indexOf(b.kind) ||
        a.year - b.year,
    );

  const taken = input.taken
    .map((entry) => ({
      on: PlainDate.from(entry.on),
      amount: whole(entry.amount, "amount"),
    }))
    .toSorted((a, b) => PlainDate.compare(a.on, b.on));

  let overdrawn = 0;

  for (const entry of taken) {
    let left = entry.amount;

    for (const lot of lots) {
      if (left === 0) {
        break;
      }

      if (
        lot.year > entry.on.year ||
        PlainDate.compare(lot.expiresOn, entry.on) <= 0
      ) {
        continue;
      }

      const use = Math.min(left, lot.granted - lot.used);

      lot.used += use;
      left -= use;
    }

    overdrawn += left;
  }

  const result = lots.map((lot): LeaveLot => {
    const open = lot.granted - lot.used;
    const expired = PlainDate.compare(lot.expiresOn, asOf) <= 0 ? open : 0;

    return { ...lot, expired, remaining: open - expired };
  });

  const sum = (kind: LeaveEntitlementKind): LeaveKindBalance =>
    result
      .filter((lot) => lot.kind === kind)
      .reduce(
        (total, lot) => ({
          remaining: total.remaining + lot.remaining,
          expired: total.expired + lot.expired,
        }),
        { remaining: 0, expired: 0 },
      );

  const byKind = {
    statutory: sum("statutory"),
    extra_statutory: sum("extra_statutory"),
    age: sum("age"),
    adv: sum("adv"),
  };

  return {
    lots: result,
    statutory: byKind.statutory,
    extraStatutory: byKind.extra_statutory,
    byKind,
    overdrawn,
  };
}
