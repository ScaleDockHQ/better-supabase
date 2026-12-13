import { temporal } from "../../core/temporal-required.ts";

/** One rule of a working-time rule set. Every rule has an `id` it reports. */
export type WorkingTimeRule =
  | {
      readonly id: string;
      /** The least rest between two shifts of one employee. */
      readonly kind: "min_rest";
      readonly minutes: number;
      /** A shorter rest allowed once in every `perDays` days. */
      readonly reduced?:
        | { readonly minutes: number; readonly perDays: number }
        | undefined;
    }
  | {
      readonly id: string;
      /** The longest shift; `night: true` checks night shifts only. */
      readonly kind: "max_shift_length";
      readonly minutes: number;
      readonly night?: boolean | undefined;
    }
  | {
      readonly id: string;
      /** The most work in one week, Monday to Sunday, by shift start. */
      readonly kind: "max_week";
      readonly minutes: number;
    }
  | {
      readonly id: string;
      /** The most work a week on average over any run of `weeks` weeks. */
      readonly kind: "max_average_week";
      readonly minutes: number;
      readonly weeks: number;
    }
  | {
      readonly id: string;
      /** The most night shifts in any run of `weeks` weeks. */
      readonly kind: "max_night_shifts";
      readonly count: number;
      readonly weeks: number;
    };

/** A rule set: what counts as night, and the rules. Rule sets are data. */
export interface WorkingTimeRuleSet {
  readonly name: string;
  /**
   * A shift is a night shift when more than `moreThanMinutes` of it fall
   * between `fromHour` and `toHour` (local wall-clock hours).
   */
  readonly night: {
    readonly fromHour: number;
    readonly toHour: number;
    readonly moreThanMinutes: number;
  };
  readonly rules: readonly WorkingTimeRule[];
}

/**
 * The Dutch Working Hours Act (Arbeidstijdenwet) for adults: 11 hours rest
 * between shifts, once in 7 days 8; at most 12 hours a shift and 10 a night
 * shift; at most 60 hours a week and 48 on average over 16 weeks; at most 36
 * night shifts in 16 weeks. A night shift has more than an hour of work between
 * 00:00 and 06:00. Add a collective agreement's (CAO) rules as more entries.
 */
export const DUTCH_WORKING_TIME_RULES: WorkingTimeRuleSet = Object.freeze({
  name: "Arbeidstijdenwet",
  night: Object.freeze({ fromHour: 0, toHour: 6, moreThanMinutes: 60 }),
  rules: Object.freeze([
    {
      id: "atw.rest",
      kind: "min_rest",
      minutes: 11 * 60,
      reduced: { minutes: 8 * 60, perDays: 7 },
    },
    { id: "atw.shift_length", kind: "max_shift_length", minutes: 12 * 60 },
    {
      id: "atw.night_shift_length",
      kind: "max_shift_length",
      minutes: 10 * 60,
      night: true,
    },
    { id: "atw.week_hours", kind: "max_week", minutes: 60 * 60 },
    {
      id: "atw.average_week_hours",
      kind: "max_average_week",
      minutes: 48 * 60,
      weeks: 16,
    },
    { id: "atw.night_shifts", kind: "max_night_shifts", count: 36, weeks: 16 },
  ] satisfies WorkingTimeRule[]),
});

/** One shift of a roster, in local wall-clock time. */
export interface WorkingTimeShift {
  readonly id: string;
  readonly employeeId: string;
  readonly start: Temporal.PlainDateTime | string;
  readonly end: Temporal.PlainDateTime | string;
}

/** A broken rule, with the shifts that break it. */
export interface WorkingTimeViolation {
  readonly ruleId: string;
  readonly kind: WorkingTimeRule["kind"];
  readonly employeeId: string;
  readonly shiftIds: readonly string[];
  /** Minutes, or night shifts for `max_night_shifts`. */
  readonly actual: number;
  readonly limit: number;
  /** The Monday of the week, or of the last week of the run, it concerns. */
  readonly week?: Temporal.PlainDate;
}

/** What `checkWorkingTime` found. */
export interface WorkingTimeReport {
  readonly violations: readonly WorkingTimeViolation[];
  /** The violations, for a live count next to the roster. */
  readonly count: number;
  /** Violations per shift id, for shifts that have any. */
  readonly byShift: Readonly<Record<string, number>>;
  /** Violations per employee id, for employees that have any. */
  readonly byEmployee: Readonly<Record<string, number>>;
}

interface Placed {
  readonly id: string;
  readonly start: Temporal.PlainDateTime;
  readonly end: Temporal.PlainDateTime;
  readonly minutes: number;
  readonly night: boolean;
  readonly week: Temporal.PlainDate;
}

const minutesBetween = (
  a: Temporal.PlainDateTime,
  b: Temporal.PlainDateTime,
): number => a.until(b, { largestUnit: "hours" }).total({ unit: "minutes" });

/**
 * Checks a roster against a rule set and returns every violation per employee,
 * with counts per shift and per employee. Times are local wall-clock times.
 * Throws a `RangeError` for a shift that does not end after it starts.
 */
export function checkWorkingTime(
  roster: readonly WorkingTimeShift[],
  ruleSet: WorkingTimeRuleSet,
): WorkingTimeReport {
  const { PlainDateTime } = temporal();
  const { night } = ruleSet;

  const nightMinutes = (
    start: Temporal.PlainDateTime,
    end: Temporal.PlainDateTime,
  ): number => {
    let total = 0;

    for (
      let date = start.toPlainDate().subtract({ days: 1 });
      PlainDateTime.compare(date.toPlainDateTime(), end) < 0;
      date = date.add({ days: 1 })
    ) {
      const from = date.toPlainDateTime({ hour: night.fromHour });

      const to =
        night.toHour > night.fromHour
          ? date.toPlainDateTime({ hour: night.toHour })
          : date.add({ days: 1 }).toPlainDateTime({ hour: night.toHour });

      const a = PlainDateTime.compare(from, start) > 0 ? from : start;
      const b = PlainDateTime.compare(to, end) < 0 ? to : end;

      if (PlainDateTime.compare(a, b) < 0) {
        total += minutesBetween(a, b);
      }
    }

    return total;
  };

  const employees = new Map<string, Placed[]>();

  for (const shift of roster) {
    const start = PlainDateTime.from(shift.start);
    const end = PlainDateTime.from(shift.end);

    if (PlainDateTime.compare(end, start) <= 0) {
      throw new RangeError(`Shift ${shift.id} must end after it starts`);
    }

    const date = start.toPlainDate();

    const placed: Placed = {
      id: shift.id,
      start,
      end,
      minutes: minutesBetween(start, end),
      night: nightMinutes(start, end) > night.moreThanMinutes,
      week: date.subtract({ days: date.dayOfWeek - 1 }),
    };

    const list = employees.get(shift.employeeId) ?? [];

    list.push(placed);
    employees.set(shift.employeeId, list);
  }

  const violations: WorkingTimeViolation[] = [];

  for (const rule of ruleSet.rules) {
    for (const [employeeId, unsorted] of employees) {
      const shifts = unsorted.toSorted((a, b) =>
        PlainDateTime.compare(a.start, b.start),
      );

      violations.push(...checkRule(rule, employeeId, shifts));
    }
  }

  const byShift: Record<string, number> = {};
  const byEmployee: Record<string, number> = {};

  for (const violation of violations) {
    byEmployee[violation.employeeId] =
      (byEmployee[violation.employeeId] ?? 0) + 1;

    for (const id of violation.shiftIds) {
      byShift[id] = (byShift[id] ?? 0) + 1;
    }
  }

  return { violations, count: violations.length, byShift, byEmployee };
}

/** The runs of `weeks` weeks that end on a week with shifts. */
function windows(
  shifts: readonly Placed[],
  weeks: number,
): readonly { readonly end: Temporal.PlainDate; readonly shifts: Placed[] }[] {
  const ends = [...new Set(shifts.map((shift) => shift.week.toString()))];

  return ends.map((iso) => {
    const end = temporal().PlainDate.from(iso);
    const first = end.subtract({ weeks: weeks - 1 });

    return {
      end,
      shifts: shifts.filter(
        (shift) =>
          temporal().PlainDate.compare(shift.week, first) >= 0 &&
          temporal().PlainDate.compare(shift.week, end) <= 0,
      ),
    };
  });
}

function checkRule(
  rule: WorkingTimeRule,
  employeeId: string,
  shifts: readonly Placed[],
): readonly WorkingTimeViolation[] {
  const base = { ruleId: rule.id, kind: rule.kind, employeeId };
  const found: WorkingTimeViolation[] = [];

  switch (rule.kind) {
    case "min_rest": {
      let lastReduced: Temporal.PlainDateTime | undefined;

      for (const [index, shift] of shifts.entries()) {
        const before = shifts[index - 1];

        if (!before) {
          continue;
        }

        const rest = minutesBetween(before.end, shift.start);

        if (rest >= rule.minutes) {
          continue;
        }

        const { reduced } = rule;

        const reducedAllowed =
          reduced !== undefined &&
          rest >= reduced.minutes &&
          (lastReduced === undefined ||
            minutesBetween(lastReduced, shift.start) >=
              reduced.perDays * 24 * 60);

        if (reducedAllowed) {
          lastReduced = shift.start;
          continue;
        }

        found.push({
          ...base,
          shiftIds: [before.id, shift.id],
          actual: rest,
          limit: rule.minutes,
        });
      }

      return found;
    }

    case "max_shift_length": {
      for (const shift of shifts) {
        if ((!rule.night || shift.night) && shift.minutes > rule.minutes) {
          found.push({
            ...base,
            shiftIds: [shift.id],
            actual: shift.minutes,
            limit: rule.minutes,
          });
        }
      }

      return found;
    }

    case "max_week": {
      for (const window of windows(shifts, 1)) {
        const minutes = window.shifts.reduce((sum, s) => sum + s.minutes, 0);

        if (minutes > rule.minutes) {
          found.push({
            ...base,
            shiftIds: window.shifts.map((s) => s.id),
            actual: minutes,
            limit: rule.minutes,
            week: window.end,
          });
        }
      }

      return found;
    }

    case "max_average_week": {
      for (const window of windows(shifts, rule.weeks)) {
        const total = window.shifts.reduce((sum, s) => sum + s.minutes, 0);
        const average = Math.round(total / rule.weeks);

        if (total > rule.minutes * rule.weeks) {
          found.push({
            ...base,
            shiftIds: window.shifts.map((s) => s.id),
            actual: average,
            limit: rule.minutes,
            week: window.end,
          });
        }
      }

      return found;
    }

    case "max_night_shifts": {
      for (const window of windows(shifts, rule.weeks)) {
        const nights = window.shifts.filter((s) => s.night);

        if (nights.length > rule.count) {
          found.push({
            ...base,
            shiftIds: nights.map((s) => s.id),
            actual: nights.length,
            limit: rule.count,
            week: window.end,
          });
        }
      }

      return found;
    }

    default: {
      const never: never = rule;

      throw new TypeError(`Unknown rule ${JSON.stringify(never)}`);
    }
  }
}
