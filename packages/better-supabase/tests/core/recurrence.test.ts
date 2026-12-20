import { describe, expect, it } from "vitest";

import {
  expandRule,
  formatRrule,
  parseRrule,
  normalizeRrule,
  rruleOccurrences,
  validateRrule,
  weekdayName,
} from "../../src/core/recurrence.ts";

const utc = (text: string): Temporal.ZonedDateTime =>
  Temporal.Instant.from(text).toZonedDateTimeISO("UTC");

const days = (when: readonly Temporal.ZonedDateTime[]): string[] =>
  when.map((item) => item.toPlainDate().toString());

describe("expandRule", () => {
  it("expands a daily count from the RFC examples", () => {
    const found = expandRule({
      dtstart: utc("1997-09-02T09:00:00Z"),
      rrule: "FREQ=DAILY;COUNT=10",
    });

    expect(found).toHaveLength(10);
    expect(days(found)[0]).toBe("1997-09-02");
    expect(days(found)[9]).toBe("1997-09-11");
    expect(found[0]?.hour).toBe(9);
  });

  it("stops at an inclusive UNTIL", () => {
    const found = expandRule({
      dtstart: utc("1997-09-02T09:00:00Z"),
      rrule: "FREQ=DAILY;UNTIL=19970904T090000Z",
    });

    expect(days(found)).toEqual(["1997-09-02", "1997-09-03", "1997-09-04"]);
  });

  it("expands weekly Tuesday and Thursday", () => {
    const found = expandRule({
      dtstart: utc("1997-09-02T09:00:00Z"),
      rrule: "FREQ=WEEKLY;BYDAY=TU,TH;COUNT=4",
    });

    expect(days(found)).toEqual([
      "1997-09-02",
      "1997-09-04",
      "1997-09-09",
      "1997-09-11",
    ]);
  });

  it("expands the first Friday of each month", () => {
    const found = expandRule({
      dtstart: utc("1997-09-05T09:00:00Z"),
      rrule: "FREQ=MONTHLY;BYDAY=1FR;COUNT=3",
    });

    expect(days(found)).toEqual(["1997-09-05", "1997-10-03", "1997-11-07"]);
  });

  it("takes the last weekday of the month with BYSETPOS", () => {
    const found = expandRule({
      dtstart: utc("1997-09-30T09:00:00Z"),
      rrule: "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1;COUNT=2",
    });

    expect(days(found)).toEqual(["1997-09-30", "1997-10-31"]);
  });

  it("keeps the local time across a daylight-saving change", () => {
    const found = expandRule({
      dtstart: Temporal.ZonedDateTime.from(
        "2026-03-01T09:00:00[America/New_York]",
      ),
      rrule: "FREQ=WEEKLY;COUNT=3",
    });

    expect(found.map((item) => item.hour)).toEqual([9, 9, 9]);
    expect(days(found)).toEqual(["2026-03-01", "2026-03-08", "2026-03-15"]);
  });

  it("names weekdays and rejects a number outside Monday to Sunday", () => {
    expect(weekdayName(1)).toBe("MO");
    expect(() => weekdayName(0)).toThrow(TypeError);
    expect(() => weekdayName(8)).toThrow(TypeError);
  });

  it("skips daily occurrences that are not the requested weekday", () => {
    const found = expandRule({
      dtstart: utc("1997-09-02T09:00:00Z"),
      rrule: "FREQ=DAILY;BYDAY=MO;COUNT=2",
    });

    expect(days(found)).toEqual(["1997-09-08", "1997-09-15"]);
  });

  it("expands a yearly last day of January", () => {
    const found = expandRule({
      dtstart: utc("1997-01-31T09:00:00Z"),
      rrule: "FREQ=YEARLY;BYMONTH=1;BYMONTHDAY=-1;COUNT=2",
    });

    expect(days(found)).toEqual(["1997-01-31", "1998-01-31"]);
  });

  it("expands weekly columns and a monthly weekday column", () => {
    const weekly = expandRule({
      dtstart: utc("1997-09-02T09:00:00Z"),
      columns: { frequency: "weekly", weekDays: [2], count: 2 },
    });

    expect(days(weekly)).toEqual(["1997-09-02", "1997-09-09"]);

    const monthly = expandRule({
      dtstart: utc("1997-09-05T09:00:00Z"),
      columns: {
        frequency: "monthly",
        monthWeekday: 5,
        monthOrdinal: 1,
        count: 1,
      },
    });

    expect(days(monthly)).toEqual(["1997-09-05"]);
  });

  it("rejects a rule with no source, a bad frequency, or a bad interval", () => {
    expect(() => expandRule({ dtstart: utc("1997-09-02T09:00:00Z") })).toThrow(
      TypeError,
    );
    expect(() =>
      expandRule({
        dtstart: utc("1997-09-02T09:00:00Z"),
        rrule: "FREQ=HOURLY",
      }),
    ).toThrow(TypeError);
    expect(() =>
      expandRule({
        dtstart: utc("1997-09-02T09:00:00Z"),
        rrule: "FREQ=DAILY;INTERVAL=0",
      }),
    ).toThrow(TypeError);
  });

  it("expands a column-format monthly rule", () => {
    const found = expandRule({
      dtstart: utc("1997-09-15T09:00:00Z"),
      columns: { frequency: "monthly", monthDay: 15, interval: 1, count: 2 },
    });

    expect(days(found)).toEqual(["1997-09-15", "1997-10-15"]);
  });
});

describe("expandRule with a window", () => {
  const amsterdam = (text: string): Temporal.ZonedDateTime =>
    Temporal.ZonedDateTime.from(`${text}[Europe/Amsterdam]`);

  it.each([
    "FREQ=DAILY;INTERVAL=3",
    "FREQ=WEEKLY;BYDAY=MO,TH",
    "FREQ=WEEKLY;INTERVAL=2;BYDAY=FR;WKST=SU",
    "FREQ=MONTHLY;BYMONTHDAY=31",
    "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1",
    "FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU",
  ])("matches the full expansion inside the window for %s", (rrule) => {
    const dtstart = amsterdam("2024-01-05T09:00:00+01:00");
    const from = Temporal.Instant.from("2026-02-10T00:00:00Z");
    const until = Temporal.Instant.from("2026-06-01T00:00:00Z");

    const all = expandRule({ dtstart, rrule, limit: 366 * 4 }).filter(
      (when) =>
        Temporal.Instant.compare(when.toInstant(), from) >= 0 &&
        Temporal.Instant.compare(when.toInstant(), until) < 0,
    );

    const windowed = expandRule({ dtstart, rrule, window: { from, until } });

    expect(windowed.map(String)).toEqual(all.map(String));
  });

  it("keeps the wall-clock time across DST", () => {
    const found = expandRule({
      dtstart: amsterdam("2026-03-23T09:00:00+01:00"),
      rrule: "FREQ=WEEKLY",
      window: {
        from: Temporal.Instant.from("2026-03-20T00:00:00Z"),
        until: Temporal.Instant.from("2026-04-10T00:00:00Z"),
      },
    });

    expect(found.map((when) => when.hour)).toEqual([9, 9, 9]);
    expect(found[1]?.offset).toBe("+02:00");
  });

  it("counts COUNT from dtstart, not from the window", () => {
    const found = expandRule({
      dtstart: utc("2026-01-01T09:00:00Z"),
      rrule: "FREQ=DAILY;COUNT=10",
      window: {
        from: Temporal.Instant.from("2026-01-08T00:00:00Z"),
        until: Temporal.Instant.from("2026-02-01T00:00:00Z"),
      },
    });

    expect(days(found)).toEqual(["2026-01-08", "2026-01-09", "2026-01-10"]);
  });

  it("skips ahead for a long-running daily series", () => {
    const found = expandRule({
      dtstart: utc("2000-01-01T09:00:00Z"),
      rrule: "FREQ=DAILY",
      window: {
        from: Temporal.Instant.from("2030-01-01T00:00:00Z"),
        until: Temporal.Instant.from("2030-01-03T00:00:00Z"),
      },
    });

    expect(days(found)).toEqual(["2030-01-01", "2030-01-02"]);
  });
});

describe("rruleOccurrences", () => {
  const dtstart = Temporal.Instant.from("2026-03-02T08:00:00Z");

  it("keeps the local time across a daylight-saving change", () => {
    const found = rruleOccurrences({
      rule: "FREQ=WEEKLY;BYDAY=MO",
      dtstart,
      tz: "Europe/Amsterdam",
      from: Temporal.Instant.from("2026-03-23T00:00:00Z"),
      until: Temporal.Instant.from("2026-04-07T00:00:00Z"),
    }).map((when) => when.toString());

    expect(found).toEqual([
      "2026-03-23T08:00:00Z",
      "2026-03-30T07:00:00Z",
      "2026-04-06T07:00:00Z",
    ]);
  });

  it("counts an unreadable rule as one occurrence at dtstart", () => {
    const window = {
      from: Temporal.Instant.from("2026-03-01T00:00:00Z"),
      until: Temporal.Instant.from("2026-04-01T00:00:00Z"),
    };

    expect(
      rruleOccurrences({ rule: "nonsense", dtstart, tz: "UTC", ...window }),
    ).toEqual([dtstart]);

    expect(
      rruleOccurrences({
        rule: "nonsense",
        dtstart,
        tz: "UTC",
        from: Temporal.Instant.from("2026-05-01T00:00:00Z"),
        until: Temporal.Instant.from("2026-06-01T00:00:00Z"),
      }),
    ).toEqual([]);
  });

  it("returns nothing for an empty window and honors limit", () => {
    const from = Temporal.Instant.from("2026-03-02T00:00:00Z");

    expect(
      rruleOccurrences({
        rule: "FREQ=DAILY",
        dtstart,
        tz: "UTC",
        from,
        until: from,
      }),
    ).toEqual([]);

    expect(
      rruleOccurrences({
        rule: "FREQ=DAILY",
        dtstart,
        tz: "UTC",
        from,
        until: Temporal.Instant.from("2026-06-01T00:00:00Z"),
        limit: 3,
      }),
    ).toHaveLength(3);
  });
});

describe("parseRrule and formatRrule", () => {
  it("reads every part of a rule", () => {
    expect(
      parseRrule(
        "RRULE:FREQ=MONTHLY;INTERVAL=2;BYDAY=1MO,-1FR;BYMONTH=3,9;COUNT=4;WKST=SU",
      ),
    ).toEqual({
      frequency: "monthly",
      interval: 2,
      count: 4,
      byDay: [
        { day: 1, ordinal: 1 },
        { day: 5, ordinal: -1 },
      ],
      byMonthDay: [],
      byMonth: [3, 9],
      bySetPos: [],
      weekStart: 7,
    });
  });

  it("refuses a part that has no value", () => {
    expect(() => parseRrule("FREQ=WEEKLY;COUNT")).toThrow(
      /part "COUNT" is not NAME=VALUE/,
    );
    expect(() => parseRrule("INTERVAL=2")).toThrow(/FREQ/);
  });

  it("writes the rule back without its defaults", () => {
    const text = "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE;UNTIL=20300601T000000Z";

    expect(formatRrule(parseRrule(text))).toBe(text);
    expect(formatRrule(parseRrule("FREQ=DAILY;UNTIL=20301231"))).toBe(
      "FREQ=DAILY;UNTIL=20301231",
    );
    expect(formatRrule({ frequency: "daily", interval: 1 })).toBe("FREQ=DAILY");
    expect(
      formatRrule({ frequency: "monthly", byMonthDay: [1, 15], weekStart: 7 }),
    ).toBe("FREQ=MONTHLY;BYMONTHDAY=1,15;WKST=SU");
  });
});

describe("validateRrule", () => {
  it("accepts the rules the expander follows", () => {
    for (const rule of [
      "FREQ=DAILY",
      "RRULE:freq=weekly;byday=mo,we;wkst=su",
      "FREQ=MONTHLY;BYDAY=-1FR;COUNT=12",
      "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1",
      "FREQ=YEARLY;BYMONTH=11;BYDAY=4TH",
      "FREQ=DAILY;BYMONTH=6,7;BYMONTHDAY=1,-1",
      "FREQ=WEEKLY;UNTIL=20301231",
    ]) {
      expect({ rule, problems: validateRrule(rule) }).toEqual({
        rule,
        problems: [],
      });
    }
  });

  it("names every problem, in the order SQL checks them", () => {
    expect(validateRrule("")).toEqual(["FREQ is required"]);
    expect(validateRrule("FREQ=DAILY;FREQ=WEEKLY")).toEqual([
      "FREQ appears more than once",
    ]);
    expect(validateRrule("FREQ=HOURLY;BYHOUR=9;X-NAME=1")).toEqual([
      "BYHOUR is not supported",
      "X-NAME is not an RRULE part",
      "FREQ=HOURLY is not supported",
    ]);
    expect(
      validateRrule("FREQ=DAILY;COUNT=2;UNTIL=20300101T000000Z;INTERVAL=0"),
    ).toEqual([
      "INTERVAL must be a whole number from 1 to 999999",
      "COUNT and UNTIL can't be used together",
    ]);
  });

  it("refuses BY values out of their range", () => {
    expect(validateRrule("FREQ=MONTHLY;BYMONTHDAY=32")).toEqual([
      "BYMONTHDAY value 32 must be from 1 to 31 or -31 to -1",
    ]);
    expect(validateRrule("FREQ=YEARLY;BYMONTH=13")).toEqual([
      "BYMONTH value 13 must be from 1 to 12",
    ]);
    expect(validateRrule("FREQ=MONTHLY;BYDAY=MO;BYSETPOS=0")).toEqual([
      "BYSETPOS value 0 must be from 1 to 366 or -366 to -1",
    ]);
    expect(validateRrule("FREQ=MONTHLY;BYDAY=6MO")).toEqual([
      "BYDAY ordinal in 6MO must be from 1 to 5 or -5 to -1",
    ]);
    expect(validateRrule("FREQ=WEEKLY;BYDAY=1MO")).toEqual([
      "BYDAY ordinals need FREQ=MONTHLY or YEARLY",
    ]);
    expect(validateRrule("FREQ=WEEKLY;BYMONTHDAY=1")).toEqual([
      "BYMONTHDAY can't be used with FREQ=WEEKLY",
    ]);
    expect(validateRrule("FREQ=MONTHLY;BYSETPOS=1")).toEqual([
      "BYSETPOS needs BYDAY, BYMONTHDAY or BYMONTH",
    ]);
    expect(validateRrule("FREQ=YEARLY;BYDAY=1MO")).toEqual([
      "FREQ=YEARLY needs BYMONTH with BYDAY or BYMONTHDAY",
    ]);
    expect(validateRrule("FREQ=DAILY;UNTIL=20300230")).toEqual([
      "UNTIL must be a date (YYYYMMDD) or a UTC date-time (YYYYMMDDTHHMMSSZ)",
    ]);
  });
});

describe("normalizeRrule", () => {
  it("writes FREQ first, in upper case, without defaults", () => {
    expect(
      normalizeRrule("rrule:count=3;byday=+1mo,-1fr;freq=monthly;interval=1"),
    ).toBe("FREQ=MONTHLY;BYDAY=1MO,-1FR;COUNT=3");
    expect(normalizeRrule("WKST=MO;BYMONTHDAY=+05;FREQ=MONTHLY")).toBe(
      "FREQ=MONTHLY;BYMONTHDAY=5",
    );
  });

  it("turns UNTIL into a date for an all-day series and back", () => {
    expect(
      normalizeRrule("FREQ=DAILY;UNTIL=20301231T230000Z", {
        allDay: true,
        tz: "Europe/Amsterdam",
      }),
    ).toBe("FREQ=DAILY;UNTIL=20310101");
    expect(
      normalizeRrule("FREQ=DAILY;UNTIL=20301231", {
        allDay: false,
        tz: "Europe/Amsterdam",
      }),
    ).toBe("FREQ=DAILY;UNTIL=20301231T225959Z");
  });

  it("throws the first problem", () => {
    expect(() => normalizeRrule("FREQ=DAILY;BYHOUR=9")).toThrow(
      /BYHOUR is not supported/,
    );
  });
});

describe("expandRule limits and dates", () => {
  it("ends a date UNTIL on the series' local day", () => {
    const found = expandRule({
      dtstart: Temporal.ZonedDateTime.from("2026-01-01T23:30:00[Asia/Tokyo]"),
      rrule: "FREQ=DAILY;UNTIL=20260103",
    });

    expect(days(found)).toEqual(["2026-01-01", "2026-01-02", "2026-01-03"]);
  });

  it("limits a MONTHLY rule to BYMONTH", () => {
    const found = expandRule({
      dtstart: utc("2026-01-10T09:00:00Z"),
      rrule: "FREQ=MONTHLY;BYMONTH=1,7;COUNT=3",
    });

    expect(days(found)).toEqual(["2026-01-10", "2026-07-10", "2027-01-10"]);
  });

  it("skips a month without the start's day", () => {
    const found = expandRule({
      dtstart: utc("2026-01-31T09:00:00Z"),
      rrule: "FREQ=MONTHLY;COUNT=3",
    });

    expect(days(found)).toEqual(["2026-01-31", "2026-03-31", "2026-05-31"]);
  });

  it("limits a DAILY rule to BYMONTHDAY and BYMONTH", () => {
    const found = expandRule({
      dtstart: utc("2026-05-30T09:00:00Z"),
      rrule: "FREQ=DAILY;BYMONTH=6;BYMONTHDAY=1,-1;COUNT=3",
    });

    expect(days(found)).toEqual(["2026-06-01", "2026-06-30", "2027-06-01"]);
  });
});
