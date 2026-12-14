import { temporal } from "../../core/temporal-required.ts";

/** Minutes worked, or credited as worked (leave, sick days), on a day. */
export interface BalanceMinutes {
  readonly on: Temporal.PlainDate | string;
  readonly minutes: number;
}

/**
 * A contract's expected hours. Give `schedule` (minutes per ISO weekday, 1 is
 * Monday) or `minutesPerWeek`, which is spread evenly over Monday to Friday.
 */
export interface HoursContract {
  readonly id: string;
  readonly schedule?: Readonly<Partial<Record<number, number>>> | undefined;
  readonly minutesPerWeek?: number | undefined;
  /** The first and last day the contract counts. */
  readonly startOn?: Temporal.PlainDate | string | undefined;
  readonly endOn?: Temporal.PlainDate | string | undefined;
  /** The plus or minus minutes the contract had before `from`. */
  readonly openingBalance?: number | undefined;
}

/** Limits on what carries over from one period to the next. */
export interface CarryOverRule {
  /** The most plus minutes that carry over; the rest is `forfeitedPlus`. */
  readonly maxPlus?: number | undefined;
  /** The most minus minutes that carry over; the rest is `forgivenMinus`. */
  readonly maxMinus?: number | undefined;
}

/** What `hoursBalance` needs. */
export interface HoursBalanceInput {
  readonly contract: HoursContract;
  /** A balance per `week` (Monday to Sunday) or per `day`. */
  readonly period: "week" | "day";
  /** The first day to count, and the last (included). */
  readonly from: Temporal.PlainDate | string;
  readonly asOf: Temporal.PlainDate | string;
  readonly worked: readonly BalanceMinutes[];
  /** Days with no expected hours, such as public holidays. */
  readonly holidays?: readonly (Temporal.PlainDate | string)[] | undefined;
  readonly carryOver?: CarryOverRule | undefined;
}

/** One week or day of a balance. */
export interface HoursBalancePeriod {
  readonly start: Temporal.PlainDate;
  readonly end: Temporal.PlainDate;
  readonly expected: number;
  readonly worked: number;
  /** `worked` less `expected`. */
  readonly delta: number;
  /** The balance after the period and the carry-over limits. */
  readonly balance: number;
  readonly forfeitedPlus: number;
  readonly forgivenMinus: number;
}

/** The balance of one contract. */
export interface HoursBalance {
  readonly contractId: string;
  readonly periods: readonly HoursBalancePeriod[];
  /** The balance on `asOf`, in minutes; plus is more worked than expected. */
  readonly balance: number;
  readonly expected: number;
  readonly worked: number;
  readonly forfeitedPlus: number;
  readonly forgivenMinus: number;
}

const minutes = (value: number, name: string): number => {
  if (!Number.isSafeInteger(value) || value < 0) {
    throw new RangeError(`${name} is a whole, non-negative number of minutes`);
  }

  return value;
};

function dailySchedule(contract: HoursContract): Record<number, number> {
  if (contract.schedule) {
    const out: Record<number, number> = {};

    for (const [day, value] of Object.entries(contract.schedule)) {
      out[Number(day)] = minutes(value ?? 0, "schedule minutes");
    }

    return out;
  }

  const week = minutes(contract.minutesPerWeek ?? 0, "minutesPerWeek");
  const base = Math.floor(week / 5);
  const extra = week - base * 5;

  return Object.fromEntries(
    [1, 2, 3, 4, 5].map((day) => [day, base + (day <= extra ? 1 : 0)]),
  );
}

/**
 * The plus-minus hours of one contract per week or per day: the minutes worked
 * less the minutes the schedule expected, summed from the opening balance. Days
 * before the contract starts, after it ends, after `asOf` and public holidays
 * expect nothing. Carry-over limits cap the balance at the end of each period
 * and report what the cap removed.
 */
export function hoursBalance(input: HoursBalanceInput): HoursBalance {
  const { PlainDate } = temporal();
  const { contract } = input;
  const schedule = dailySchedule(contract);
  const from = PlainDate.from(input.from);
  const asOf = PlainDate.from(input.asOf);
  const holidays = new Set((input.holidays ?? []).map(String));
  const start = contract.startOn ? PlainDate.from(contract.startOn) : undefined;
  const end = contract.endOn ? PlainDate.from(contract.endOn) : undefined;
  const workedBy = new Map<string, number>();

  for (const entry of input.worked) {
    const key = PlainDate.from(entry.on).toString();

    workedBy.set(
      key,
      (workedBy.get(key) ?? 0) + minutes(entry.minutes, "minutes"),
    );
  }

  const periodStart = (day: Temporal.PlainDate): Temporal.PlainDate =>
    input.period === "day" ? day : day.subtract({ days: day.dayOfWeek - 1 });

  const periods: HoursBalancePeriod[] = [];
  let balance = contract.openingBalance ?? 0;
  let forfeitedPlus = 0;
  let forgivenMinus = 0;
  let totalExpected = 0;
  let totalWorked = 0;

  const open: {
    current?: { start: Temporal.PlainDate; expected: number; worked: number };
  } = {};

  const close = () => {
    const { current } = open;

    if (!current) {
      return;
    }

    const delta = current.worked - current.expected;
    let next = balance + delta;
    let plus = 0;
    let minus = 0;
    const { maxPlus, maxMinus } = input.carryOver ?? {};

    if (maxPlus !== undefined && next > maxPlus) {
      plus = next - maxPlus;
      next = maxPlus;
    }

    if (maxMinus !== undefined && next < -maxMinus) {
      minus = -maxMinus - next;
      next = -maxMinus;
    }

    balance = next;
    forfeitedPlus += plus;
    forgivenMinus += minus;
    periods.push({
      start: current.start,
      end:
        input.period === "day" ? current.start : current.start.add({ days: 6 }),
      expected: current.expected,
      worked: current.worked,
      delta,
      balance,
      forfeitedPlus: plus,
      forgivenMinus: minus,
    });
  };

  for (
    let day = from;
    PlainDate.compare(day, asOf) <= 0;
    day = day.add({ days: 1 })
  ) {
    const key = day.toString();
    const first = periodStart(day);

    if (!open.current || PlainDate.compare(open.current.start, first) !== 0) {
      close();
      open.current = { start: first, expected: 0, worked: 0 };
    }

    const { current } = open;

    const employed =
      !(start && PlainDate.compare(day, start) < 0) &&
      !(end && PlainDate.compare(day, end) > 0);

    const expected =
      employed && !holidays.has(key) ? (schedule[day.dayOfWeek] ?? 0) : 0;

    const worked = workedBy.get(key) ?? 0;

    current.expected += expected;
    current.worked += worked;
    totalExpected += expected;
    totalWorked += worked;
  }

  close();

  return {
    contractId: contract.id,
    periods,
    balance,
    expected: totalExpected,
    worked: totalWorked,
    forfeitedPlus,
    forgivenMinus,
  };
}

/** One contract's line on the plus-minus dashboard. */
export interface HoursBalanceRow {
  readonly contractId: string;
  readonly balance: number;
  /** The delta of the last period, for the trend arrow. */
  readonly lastDelta: number;
  readonly status: "plus" | "minus" | "even";
  readonly forfeitedPlus: number;
  readonly forgivenMinus: number;
}

/** The read model for a dashboard of plus-minus hours. */
export interface HoursBalanceSummary {
  /** Rows, the biggest plus first. */
  readonly rows: readonly HoursBalanceRow[];
  readonly contracts: number;
  readonly plusContracts: number;
  readonly minusContracts: number;
  /** The sum of the plus balances, and of the minus balances (negative). */
  readonly totalPlus: number;
  readonly totalMinus: number;
  /** The contracts whose balance is beyond `threshold`, either way. */
  readonly outsideThreshold: readonly string[];
}

/**
 * Summarizes balances of many contracts for a dashboard: a row per contract,
 * how many are in plus or minus, the totals, and the contracts beyond a
 * threshold in minutes.
 */
export function summarizeHoursBalances(
  balances: readonly HoursBalance[],
  options: { readonly threshold?: number | undefined } = {},
): HoursBalanceSummary {
  const rows = balances
    .map((b): HoursBalanceRow => ({
      contractId: b.contractId,
      balance: b.balance,
      lastDelta: b.periods.at(-1)?.delta ?? 0,
      status: b.balance > 0 ? "plus" : b.balance < 0 ? "minus" : "even",
      forfeitedPlus: b.forfeitedPlus,
      forgivenMinus: b.forgivenMinus,
    }))
    .toSorted((a, b) => b.balance - a.balance);

  const { threshold } = options;

  return {
    rows,
    contracts: rows.length,
    plusContracts: rows.filter((r) => r.status === "plus").length,
    minusContracts: rows.filter((r) => r.status === "minus").length,
    totalPlus: rows.reduce((sum, r) => sum + Math.max(0, r.balance), 0),
    totalMinus: rows.reduce((sum, r) => sum + Math.min(0, r.balance), 0),
    outsideThreshold:
      threshold === undefined
        ? []
        : rows
            .filter((r) => Math.abs(r.balance) > threshold)
            .map((r) => r.contractId),
  };
}
