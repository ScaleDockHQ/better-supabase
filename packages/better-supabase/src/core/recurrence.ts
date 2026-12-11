import { temporal } from "./temporal-required.ts";

/**
 * Expands an RFC 5545 recurrence rule on `Temporal.ZonedDateTime`, so a local
 * time stays on the same clock time across a daylight-saving change. Covered
 * parts: FREQ (DAILY, WEEKLY, MONTHLY, YEARLY), INTERVAL, COUNT, UNTIL (a date
 * or a UTC date-time), BYDAY (with ordinals), BYMONTHDAY, BYMONTH, BYSETPOS and
 * WKST. `validateRrule` lists what a rule breaks, and the SQL function
 * `better_supabase.rrule_problem` finds the same first problem.
 */

const DAYS: Readonly<Record<string, number>> = {
  MO: 1,
  TU: 2,
  WE: 3,
  TH: 4,
  FR: 5,
  SA: 6,
  SU: 7,
};

const FREQS = ["DAILY", "WEEKLY", "MONTHLY", "YEARLY"] as const;

type Frequency = (typeof FREQS)[number];

/** The parts the expander reads, in the order `formatRrule` writes them. */
const PARTS = [
  "FREQ",
  "INTERVAL",
  "COUNT",
  "UNTIL",
  "BYDAY",
  "BYMONTHDAY",
  "BYMONTH",
  "BYSETPOS",
  "WKST",
] as const;

/** RFC 5545 parts the expander can't expand, refused instead of ignored. */
const UNSUPPORTED_PARTS = [
  "BYSECOND",
  "BYMINUTE",
  "BYHOUR",
  "BYWEEKNO",
  "BYYEARDAY",
] as const;

const UNSUPPORTED_FREQS = ["SECONDLY", "MINUTELY", "HOURLY"] as const;

interface DayRule {
  readonly ordinal: number | undefined;
  readonly day: number;
}

/** UNTIL: an instant, or a date that ends on the series' local calendar. */
type Until =
  | { readonly kind: "instant"; readonly value: Temporal.Instant }
  | { readonly kind: "date"; readonly value: Temporal.PlainDate };

interface Rule {
  readonly frequency: Frequency;
  readonly interval: number;
  readonly count: number | undefined;
  readonly until: Until | undefined;
  readonly byDay: readonly DayRule[];
  readonly byMonthDay: readonly number[];
  readonly byMonth: readonly number[];
  readonly bySetPos: readonly number[];
  readonly weekStart: number;
}

export interface ExpandInput {
  readonly dtstart: Temporal.ZonedDateTime;
  /** An `RRULE` value, with or without the `RRULE:` prefix. */
  readonly rrule?: string;
  /** The column shape used when `ruleFormat` is `columns`. */
  readonly columns?: {
    readonly frequency: "daily" | "weekly" | "monthly" | "yearly";
    readonly interval?: number;
    readonly weekDays?: readonly number[];
    readonly monthDay?: number;
    readonly monthWeekday?: number;
    readonly monthOrdinal?: number;
    readonly count?: number;
    readonly until?: Temporal.Instant;
  };
  /** Stops after this many occurrences. COUNT still wins when it is smaller. */
  readonly limit?: number;
  /**
   * Returns only the occurrences that start in `[from, until)`. COUNT still
   * counts from `dtstart`; without COUNT the expansion skips ahead to the
   * window, so a long-running series stays cheap. `limit` then caps the
   * occurrences in the window (default 1000).
   */
  readonly window?: {
    readonly from: Temporal.Instant;
    readonly until: Temporal.Instant;
  };
}

const DAY_NAME = ["", "MO", "TU", "WE", "TH", "FR", "SA", "SU"] as const;

const COLUMN_FREQUENCY = {
  daily: "DAILY",
  weekly: "WEEKLY",
  monthly: "MONTHLY",
  yearly: "YEARLY",
} as const;

const DAY_PATTERN = /^([+-]?\d{1,2})?(MO|TU|WE|TH|FR|SA|SU)$/;
const UNTIL_PATTERN = /^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})Z)?$/;

const isPart = (name: string): name is (typeof PARTS)[number] =>
  PARTS.some((part) => part === name);

const isFrequency = (value: string): value is Frequency =>
  FREQS.some((freq) => freq === value);

/** A whole number from `low` to `high`, or from `-high` to `-low` when signed. */
function bounded(
  text: string,
  pattern: RegExp,
  high: number,
  signed: boolean,
): number | undefined {
  if (!pattern.test(text)) {
    return undefined;
  }

  const value = Number(text);
  const size = Math.abs(value);

  if (size < 1 || size > high || (!signed && value < 0)) {
    return undefined;
  }

  return value;
}

/** The value of UNTIL, or undefined when it is not a real date or UTC time. */
function untilOf(text: string): Until | undefined {
  const match = UNTIL_PATTERN.exec(text);

  if (!match) {
    return undefined;
  }

  const [, year, month, day, hour, minute, second] = match.map(Number);

  if (year === undefined || month === undefined || day === undefined) {
    return undefined;
  }

  const time = temporal();
  let date: Temporal.PlainDate;

  try {
    if (year < 1) {
      return undefined;
    }

    date = time.PlainDate.from({ year, month, day }, { overflow: "reject" });
  } catch {
    return undefined;
  }

  if (match[4] === undefined) {
    return { kind: "date", value: date };
  }

  if (
    hour === undefined ||
    minute === undefined ||
    second === undefined ||
    hour > 23 ||
    minute > 59 ||
    second > 59
  ) {
    return undefined;
  }

  return {
    kind: "instant",
    value: date
      .toZonedDateTime({
        timeZone: "UTC",
        plainTime: time.PlainTime.from({ hour, minute, second }),
      })
      .toInstant(),
  };
}

const range = (name: string, text: string, scope: string): string =>
  `${name} value ${text} must be ${scope}`;

/**
 * Reads a rule and lists every RFC 5545 rule it breaks or the expander can't
 * follow, in the order the SQL function `rrule_problem` checks them, so its one
 * problem is the first of these.
 */
function read(text: string): {
  readonly rule: Rule | undefined;
  readonly problems: readonly string[];
} {
  const body = text.replace(/^RRULE:/i, "").trim();
  const problems: string[] = [];
  const fields = new Map<string, string>();

  for (const item of body === "" ? [] : body.split(";")) {
    const eq = item.indexOf("=");
    const name = eq === -1 ? "" : item.slice(0, eq).trim().toUpperCase();

    if (name === "") {
      problems.push(`part "${item}" is not NAME=VALUE`);
      continue;
    }

    if (fields.has(name)) {
      problems.push(`${name} appears more than once`);
      continue;
    }

    if (UNSUPPORTED_PARTS.some((part) => part === name)) {
      problems.push(`${name} is not supported`);
      continue;
    }

    if (!isPart(name)) {
      problems.push(`${name} is not an RRULE part`);
      continue;
    }

    const value = item
      .slice(eq + 1)
      .trim()
      .toUpperCase();

    if (value === "") {
      problems.push(`${name} needs a value`);
      continue;
    }

    fields.set(name, value);
  }

  const freq = fields.get("FREQ");

  if (freq === undefined) {
    problems.push("FREQ is required");
  } else if (UNSUPPORTED_FREQS.some((unsupported) => unsupported === freq)) {
    problems.push(`FREQ=${freq} is not supported`);
  } else if (!isFrequency(freq)) {
    problems.push("FREQ must be DAILY, WEEKLY, MONTHLY or YEARLY");
  }

  const count = (name: "INTERVAL" | "COUNT"): number | undefined => {
    const value = fields.get(name);

    if (value === undefined) {
      return undefined;
    }

    const parsed = bounded(value, /^\d{1,6}$/, 999_999, false);

    if (parsed === undefined) {
      problems.push(`${name} must be a whole number from 1 to 999999`);
    }

    return parsed;
  };

  const interval = count("INTERVAL");
  const total = count("COUNT");
  const untilText = fields.get("UNTIL");
  const until = untilText === undefined ? undefined : untilOf(untilText);

  if (untilText !== undefined && until === undefined) {
    problems.push(
      "UNTIL must be a date (YYYYMMDD) or a UTC date-time (YYYYMMDDTHHMMSSZ)",
    );
  }

  if (fields.has("COUNT") && fields.has("UNTIL")) {
    problems.push("COUNT and UNTIL can't be used together");
  }

  const byDay: DayRule[] = [];
  let ordinals = false;
  let plain = false;

  for (const item of fields.get("BYDAY")?.split(",") ?? []) {
    const match = DAY_PATTERN.exec(item);
    const day = DAYS[match?.[2] ?? ""];

    if (!match || day === undefined) {
      problems.push(`BYDAY value ${item} is not a weekday`);
      continue;
    }

    if (match[1] === undefined) {
      plain = true;
      byDay.push({ ordinal: undefined, day });
      continue;
    }

    const ordinal = Number(match[1]);

    if (ordinal === 0 || Math.abs(ordinal) > 5) {
      problems.push(`BYDAY ordinal in ${item} must be from 1 to 5 or -5 to -1`);
      continue;
    }

    ordinals = true;
    byDay.push({ ordinal, day });
  }

  if (ordinals && freq !== "MONTHLY" && freq !== "YEARLY") {
    problems.push("BYDAY ordinals need FREQ=MONTHLY or YEARLY");
  }

  if (ordinals && plain) {
    problems.push("BYDAY can't mix days with and without an ordinal");
  }

  const list = (
    name: "BYMONTHDAY" | "BYMONTH" | "BYSETPOS",
    pattern: RegExp,
    high: number,
    signed: boolean,
    scope: string,
  ): number[] => {
    const values: number[] = [];

    for (const item of fields.get(name)?.split(",") ?? []) {
      const value = bounded(item, pattern, high, signed);

      if (value === undefined) {
        problems.push(range(name, item, scope));
      } else {
        values.push(value);
      }
    }

    return values;
  };

  const byMonthDay = list(
    "BYMONTHDAY",
    /^[+-]?\d{1,2}$/,
    31,
    true,
    "from 1 to 31 or -31 to -1",
  );

  if (fields.has("BYMONTHDAY") && freq === "WEEKLY") {
    problems.push("BYMONTHDAY can't be used with FREQ=WEEKLY");
  }

  const byMonth = list("BYMONTH", /^\d{1,2}$/, 12, false, "from 1 to 12");

  const bySetPos = list(
    "BYSETPOS",
    /^[+-]?\d{1,3}$/,
    366,
    true,
    "from 1 to 366 or -366 to -1",
  );

  if (
    fields.has("BYSETPOS") &&
    !fields.has("BYDAY") &&
    !fields.has("BYMONTHDAY") &&
    !fields.has("BYMONTH")
  ) {
    problems.push("BYSETPOS needs BYDAY, BYMONTHDAY or BYMONTH");
  }

  const wkst = fields.get("WKST");
  const weekStart = wkst === undefined ? 1 : DAYS[wkst];

  if (weekStart === undefined) {
    problems.push("WKST must be a weekday (MO to SU)");
  }

  if (
    (freq === "MONTHLY" || freq === "YEARLY") &&
    fields.has("BYDAY") &&
    fields.has("BYMONTHDAY")
  ) {
    problems.push("BYDAY and BYMONTHDAY together are not supported");
  }

  if (
    freq === "YEARLY" &&
    (fields.has("BYDAY") || fields.has("BYMONTHDAY")) &&
    !fields.has("BYMONTH")
  ) {
    problems.push("FREQ=YEARLY needs BYMONTH with BYDAY or BYMONTHDAY");
  }

  if (problems.length > 0 || freq === undefined || !isFrequency(freq)) {
    return { rule: undefined, problems };
  }

  return {
    rule: {
      frequency: freq,
      interval: interval ?? 1,
      count: total,
      until,
      byDay,
      byMonthDay,
      byMonth,
      bySetPos,
      weekStart: weekStart ?? 1,
    },
    problems,
  };
}

function part(text: string): Rule {
  const { rule, problems } = read(text);

  if (rule === undefined) {
    throw new TypeError(
      `Invalid RRULE: ${problems[0] ?? "the rule can't be read"}`,
    );
  }

  return rule;
}

function fromColumns(columns: NonNullable<ExpandInput["columns"]>): Rule {
  const frequency = COLUMN_FREQUENCY[columns.frequency];

  const byDay: DayRule[] =
    columns.monthWeekday === undefined
      ? (columns.weekDays ?? []).map((day) => ({ ordinal: undefined, day }))
      : [{ ordinal: columns.monthOrdinal, day: columns.monthWeekday }];

  return {
    frequency,
    interval: columns.interval ?? 1,
    count: columns.count,
    until:
      columns.until === undefined
        ? undefined
        : { kind: "instant", value: columns.until },
    byDay,
    byMonthDay: columns.monthDay === undefined ? [] : [columns.monthDay],
    byMonth: [],
    bySetPos: [],
    weekStart: 1,
  };
}

function at(
  date: Temporal.PlainDate,
  start: Temporal.ZonedDateTime,
): Temporal.ZonedDateTime {
  return date.toZonedDateTime({
    timeZone: start.timeZoneId,
    plainTime: start.toPlainTime(),
  });
}

function monthDay(
  year: number,
  month: number,
  which: number,
): Temporal.PlainDate | undefined {
  const dates = temporal().PlainDate;
  const length = dates.from({ year, month, day: 1 }).daysInMonth;
  const day = which > 0 ? which : length + which + 1;

  if (day < 1 || day > length) {
    return undefined;
  }

  return dates.from({ year, month, day });
}

function nthWeekday(
  year: number,
  month: number,
  ordinal: number,
  weekday: number,
): Temporal.PlainDate | undefined {
  const dates = temporal().PlainDate;
  const first = dates.from({ year, month, day: 1 });
  const length = first.daysInMonth;

  if (ordinal > 0) {
    const delta = (weekday - first.dayOfWeek + 7) % 7;
    const day = 1 + delta + (ordinal - 1) * 7;

    if (day > length) {
      return undefined;
    }

    return dates.from({ year, month, day });
  }

  const last = dates.from({ year, month, day: length });
  const delta = (last.dayOfWeek - weekday + 7) % 7;
  const day = length - delta + (ordinal + 1) * 7;

  if (day < 1) {
    return undefined;
  }

  return dates.from({ year, month, day });
}

function weekOf(
  date: Temporal.PlainDate,
  weekStart: number,
): Temporal.PlainDate {
  const delta = (date.dayOfWeek - weekStart + 7) % 7;

  return date.subtract({ days: delta });
}

/** `dates` limited to the months of BYMONTH, for DAILY and WEEKLY rules. */
function inMonths(
  rule: Rule,
  dates: readonly Temporal.PlainDate[],
): Temporal.PlainDate[] {
  return rule.byMonth.length === 0
    ? [...dates]
    : dates.filter((date) => rule.byMonth.includes(date.month));
}

function periodDates(
  start: Temporal.ZonedDateTime,
  rule: Rule,
  index: number,
): Temporal.PlainDate[] {
  const anchor = start.toPlainDate();

  if (rule.frequency === "DAILY") {
    const date = anchor.add({ days: index * rule.interval });

    if (
      rule.byDay.length > 0 &&
      !rule.byDay.some((item) => item.day === date.dayOfWeek)
    ) {
      return [];
    }

    if (
      rule.byMonthDay.length > 0 &&
      !rule.byMonthDay.some(
        (which) =>
          monthDay(date.year, date.month, which)?.equals(date) === true,
      )
    ) {
      return [];
    }

    return inMonths(rule, [date]);
  }

  if (rule.frequency === "WEEKLY") {
    const week = weekOf(anchor, rule.weekStart).add({
      weeks: index * rule.interval,
    });

    const days =
      rule.byDay.length === 0
        ? [{ ordinal: undefined, day: anchor.dayOfWeek }]
        : rule.byDay;

    return inMonths(
      rule,
      days.map((item) =>
        week.add({ days: (item.day - rule.weekStart + 7) % 7 }),
      ),
    );
  }

  const moved =
    rule.frequency === "MONTHLY"
      ? anchor.add({ months: index * rule.interval })
      : anchor.add({ years: index * rule.interval });

  // BYMONTH expands a YEARLY rule and limits a MONTHLY one.
  const months =
    rule.byMonth.length === 0
      ? [moved.month]
      : rule.frequency === "YEARLY"
        ? rule.byMonth
        : rule.byMonth.filter((month) => month === moved.month);

  const dates: Temporal.PlainDate[] = [];
  const year = moved.year;

  for (const month of months) {
    if (rule.byDay.some((item) => item.ordinal !== undefined)) {
      for (const item of rule.byDay) {
        if (item.ordinal === undefined) {
          continue;
        }

        const date = nthWeekday(year, month, item.ordinal, item.day);

        if (date) {
          dates.push(date);
        }
      }

      continue;
    }

    if (rule.byDay.length > 0) {
      const datesOf = temporal().PlainDate;
      const length = datesOf.from({ year, month, day: 1 }).daysInMonth;

      for (let day = 1; day <= length; day += 1) {
        const date = datesOf.from({ year, month, day });

        if (rule.byDay.some((item) => item.day === date.dayOfWeek)) {
          dates.push(date);
        }
      }
    } else if (rule.byMonthDay.length > 0) {
      for (const which of rule.byMonthDay) {
        const date = monthDay(year, month, which);

        if (date) {
          dates.push(date);
        }
      }
    } else {
      // The day of dtstart, skipped in a month that lacks it (RFC 5545 3.3.10).
      const date = monthDay(year, month, anchor.day);

      if (date) {
        dates.push(date);
      }
    }
  }

  return dates;
}

function applySetPos(
  dates: readonly Temporal.PlainDate[],
  positions: readonly number[],
): Temporal.PlainDate[] {
  const sorted = dates.toSorted((a, b) => temporal().PlainDate.compare(a, b));
  const picked = new Set<string>();

  for (const position of positions) {
    const index = position > 0 ? position - 1 : sorted.length + position;
    const date = sorted[index];

    if (date) {
      picked.add(date.toString());
    }
  }

  return sorted.filter((date) => picked.has(date.toString()));
}

/** The occurrences of a rule, in order, starting at `dtstart` when it matches. */
export function expandRule(input: ExpandInput): Temporal.ZonedDateTime[] {
  if (input.rrule === undefined && input.columns === undefined) {
    throw new TypeError("expandRule needs an rrule or columns");
  }

  const rule =
    input.columns === undefined
      ? part(input.rrule ?? "")
      : fromColumns(input.columns);

  const start = input.dtstart;
  const span = input.window;

  const cap =
    span === undefined
      ? Math.min(rule.count ?? input.limit ?? 366, input.limit ?? 366)
      : (input.limit ?? 1000);

  const first =
    span === undefined || rule.count !== undefined
      ? 0
      : skipTo(start, rule, span.from);

  const found: Temporal.ZonedDateTime[] = [];
  let generated = 0;

  for (
    let index = first;
    found.length < cap && index < first + 4000;
    index += 1
  ) {
    let dates = periodDates(start, rule, index);

    if (rule.bySetPos.length > 0) {
      dates = applySetPos(dates, rule.bySetPos);
    }

    const time = temporal();
    const ordered = dates.toSorted((a, b) => time.PlainDate.compare(a, b));

    for (const date of ordered) {
      const when = at(date, start);

      if (time.ZonedDateTime.compare(when, start) < 0) {
        continue;
      }

      const instant = when.toInstant();

      if (rule.until !== undefined && past(rule.until, when)) {
        return found;
      }

      generated += 1;

      if (rule.count !== undefined && generated > rule.count) {
        return found;
      }

      if (span !== undefined) {
        if (time.Instant.compare(instant, span.until) >= 0) {
          return found;
        }

        if (time.Instant.compare(instant, span.from) < 0) {
          continue;
        }
      }

      found.push(when);

      if (found.length >= cap) {
        return found;
      }
    }
  }

  return found;
}

/** Whether `when` comes after UNTIL; a date UNTIL ends on its local day. */
function past(until: Until, when: Temporal.ZonedDateTime): boolean {
  const time = temporal();

  return until.kind === "instant"
    ? time.Instant.compare(when.toInstant(), until.value) > 0
    : time.PlainDate.compare(when.toPlainDate(), until.value) > 0;
}

/** The first period index that can reach `from`, for a rule without COUNT. */
function skipTo(
  start: Temporal.ZonedDateTime,
  rule: Rule,
  from: Temporal.Instant,
): number {
  const anchor = start.toPlainDate();
  const target = from.toZonedDateTimeISO(start.timeZoneId).toPlainDate();

  if (temporal().PlainDate.compare(target, anchor) <= 0) {
    return 0;
  }

  let periods: number;

  switch (rule.frequency) {
    case "DAILY": {
      periods = target.since(anchor, { largestUnit: "days" }).days;
      break;
    }

    case "WEEKLY": {
      periods = Math.floor(
        target.since(weekOf(anchor, rule.weekStart), { largestUnit: "days" })
          .days / 7,
      );
      break;
    }

    case "MONTHLY": {
      periods = (target.year - anchor.year) * 12 + target.month - anchor.month;
      break;
    }

    case "YEARLY": {
      periods = target.year - anchor.year;
      break;
    }

    default: {
      const never: never = rule.frequency;
      throw new TypeError(`unknown frequency ${String(never)}`);
    }
  }

  return Math.max(0, Math.floor(periods / rule.interval) - 1);
}

/** The parts of an RRULE `parseRrule` reads and `formatRrule` writes. */
export interface RecurrenceRule {
  readonly frequency: "daily" | "weekly" | "monthly" | "yearly";
  /** Default 1. */
  readonly interval: number;
  readonly count?: number;
  /**
   * `UNTIL` as a UTC date-time. A rule has at most one of `until` and
   * `untilDate`.
   */
  readonly until?: Temporal.Instant;
  /**
   * `UNTIL` as a date (`UNTIL=20261231`), the form an all-day series uses: the
   * series ends on that day in its own time zone.
   */
  readonly untilDate?: Temporal.PlainDate;
  /** `BYDAY`; `ordinal` is the `1` of `1MO` and `-1` of `-1FR`. */
  readonly byDay: readonly {
    readonly day: number;
    readonly ordinal?: number;
  }[];
  readonly byMonthDay: readonly number[];
  readonly byMonth: readonly number[];
  readonly bySetPos: readonly number[];
  /** 1 (Monday) through 7 (Sunday). Default 1. */
  readonly weekStart: number;
}

const FREQUENCY_NAME = {
  DAILY: "daily",
  WEEKLY: "weekly",
  MONTHLY: "monthly",
  YEARLY: "yearly",
} as const;

/**
 * Reads an `RRULE` value, with or without the `RRULE:` prefix, into its parts.
 * Throws a `TypeError` for a rule `validateRrule` finds a problem in, as
 * `expandRule` does.
 */
export function parseRrule(text: string): RecurrenceRule {
  const rule = part(text);

  return {
    frequency: FREQUENCY_NAME[rule.frequency],
    interval: rule.interval,
    ...(rule.count === undefined ? {} : { count: rule.count }),
    ...(rule.until === undefined
      ? {}
      : rule.until.kind === "instant"
        ? { until: rule.until.value }
        : { untilDate: rule.until.value }),
    byDay: rule.byDay.map((item) => ({
      day: item.day,
      ...(item.ordinal === undefined ? {} : { ordinal: item.ordinal }),
    })),
    byMonthDay: rule.byMonthDay,
    byMonth: rule.byMonth,
    bySetPos: rule.bySetPos,
    weekStart: rule.weekStart,
  };
}

/**
 * Writes the parts as an `RRULE` value, the inverse of `parseRrule`. Parts at
 * their default (`INTERVAL=1`, `WKST=MO`) are left out.
 */
export function formatRrule(
  rule: Partial<RecurrenceRule> & Pick<RecurrenceRule, "frequency">,
): string {
  const until =
    rule.until === undefined
      ? rule.untilDate?.toString().replaceAll("-", "")
      : rule.until
          .toString({ smallestUnit: "second" })
          .replaceAll(/[-:]/gu, "");

  const list = (name: string, values: readonly number[] | undefined) =>
    values === undefined || values.length === 0
      ? []
      : [`${name}=${values.join(",")}`];

  const byDay = (rule.byDay ?? []).map(
    (item) => `${item.ordinal ?? ""}${weekdayName(item.day)}`,
  );

  return [
    `FREQ=${COLUMN_FREQUENCY[rule.frequency]}`,
    ...(rule.interval === undefined || rule.interval === 1
      ? []
      : [`INTERVAL=${rule.interval}`]),
    ...(byDay.length === 0 ? [] : [`BYDAY=${byDay.join(",")}`]),
    ...list("BYMONTHDAY", rule.byMonthDay),
    ...list("BYMONTH", rule.byMonth),
    ...list("BYSETPOS", rule.bySetPos),
    ...(rule.weekStart === undefined || rule.weekStart === 1
      ? []
      : [`WKST=${weekdayName(rule.weekStart)}`]),
    ...(rule.count === undefined ? [] : [`COUNT=${rule.count}`]),
    ...(until === undefined ? [] : [`UNTIL=${until}`]),
  ].join(";");
}

/** What `normalizeRrule` knows about the series a rule belongs to. */
export interface NormalizeRruleOptions {
  /**
   * The series starts on a date (an all-day series). RFC 5545 then wants a date
   * UNTIL, so a UTC one becomes the day it falls on in `tz`; for a timed series
   * a date UNTIL becomes the last second of that day in `tz`. Leave it out to
   * keep UNTIL as written.
   */
  readonly allDay?: boolean;
  /**
   * The series' IANA time zone, for turning UNTIL into the other form. Default
   * UTC.
   */
  readonly tz?: string;
}

/**
 * The problems of an `RRULE` value, empty when `expandRule` and the SQL
 * function `better_supabase.rrule_occurrences` can expand it. It refuses an
 * unknown or repeated part, a part the expander can't follow (BYHOUR, BYWEEKNO
 * and the other time and week parts, FREQ below DAILY), COUNT together with
 * UNTIL and a BY value out of its RFC 5545 range. The SQL function
 * `better_supabase.rrule_problem` returns the first of these.
 */
export function validateRrule(text: string): readonly string[] {
  return read(text).problems;
}

/**
 * The rule in one written form: upper case, FREQ first and the other parts in a
 * fixed order, defaults (`INTERVAL=1`, `WKST=MO`) and the `RRULE:` prefix left
 * out. The SQL function `better_supabase.rrule_normalize` writes the same text
 * when no options are passed. Throws a `TypeError` naming the first problem
 * `validateRrule` finds.
 */
export function normalizeRrule(
  text: string,
  options: NormalizeRruleOptions = {},
): string {
  const rule = parseRrule(text);
  const tz = options.tz ?? "UTC";

  if (options.allDay === true && rule.until !== undefined) {
    const { until, ...rest } = rule;

    return formatRrule({
      ...rest,
      untilDate: until.toZonedDateTimeISO(tz).toPlainDate(),
    });
  }

  if (options.allDay === false && rule.untilDate !== undefined) {
    const { untilDate, ...rest } = rule;

    return formatRrule({
      ...rest,
      until: untilDate
        .add({ days: 1 })
        .toZonedDateTime({ timeZone: tz })
        .toInstant()
        .subtract({ seconds: 1 }),
    });
  }

  return formatRrule(rule);
}

/** A weekday name for a column-format rule, 1 (Monday) through 7 (Sunday). */
export function weekdayName(day: number): string {
  const name = DAY_NAME[day];

  if (name === undefined || name === "") {
    throw new TypeError("weekday must be 1 (Monday) through 7 (Sunday)");
  }

  return name;
}

/**
 * What `rruleOccurrences` expands: the same arguments `rrule_occurrences` takes
 * in SQL.
 */
export interface OccurrencesInput {
  /** An `RRULE` value, with or without the `RRULE:` prefix. */
  readonly rule: string;
  readonly dtstart: Temporal.Instant;
  /** An IANA time zone; local times stay put across daylight-saving changes. */
  readonly tz: string;
  /** The window `[from, until)`. */
  readonly from: Temporal.Instant;
  readonly until: Temporal.Instant;
  /** The most occurrences to return. Default 1000, as in SQL. */
  readonly limit?: number;
}

/**
 * The instants a rule starts in `[from, until)`, the same ones the SQL function
 * `better_supabase.rrule_occurrences` returns. A rule it can't read counts as
 * one occurrence at `dtstart`, so a bad rule never loses the event itself.
 */
export function rruleOccurrences(input: OccurrencesInput): Temporal.Instant[] {
  const time = temporal();
  const { dtstart, from, until } = input;

  if (time.Instant.compare(from, until) >= 0) {
    return [];
  }

  try {
    return expandRule({
      dtstart: dtstart.toZonedDateTimeISO(input.tz),
      rrule: input.rule,
      window: { from, until },
      ...(input.limit === undefined ? {} : { limit: input.limit }),
    }).map((when) => when.toInstant());
  } catch (error) {
    if (!(error instanceof TypeError)) {
      throw error;
    }

    return time.Instant.compare(dtstart, from) >= 0 &&
      time.Instant.compare(dtstart, until) < 0
      ? [dtstart]
      : [];
  }
}
