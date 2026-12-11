import { describe, expect, it } from "vitest";

import {
  normalizeRrule,
  rruleOccurrences,
  validateRrule,
} from "../../../src/core/recurrence.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

interface Case {
  readonly label: string;
  readonly rule: string;
  readonly dtstart: string;
  readonly tz: string;
  readonly from: string;
  readonly until: string;
}

const CASES: readonly Case[] = [
  {
    label: "weekly across the spring DST change",
    rule: "FREQ=WEEKLY;BYDAY=MO,WE;COUNT=12",
    dtstart: "2026-03-02T08:30:00Z",
    tz: "Europe/Amsterdam",
    from: "2026-03-01T00:00:00Z",
    until: "2026-05-01T00:00:00Z",
  },
  {
    label: "monthly on the last Friday",
    rule: "FREQ=MONTHLY;BYDAY=-1FR",
    dtstart: "2026-01-30T17:00:00Z",
    tz: "America/New_York",
    from: "2026-01-01T00:00:00Z",
    until: "2026-12-31T00:00:00Z",
  },
  {
    label: "daily with an interval and UNTIL",
    rule: "FREQ=DAILY;INTERVAL=3;UNTIL=20260320T000000Z",
    dtstart: "2026-03-01T12:00:00Z",
    tz: "UTC",
    from: "2026-03-05T00:00:00Z",
    until: "2026-04-01T00:00:00Z",
  },
  {
    label: "monthly limited to BYMONTH",
    rule: "FREQ=MONTHLY;BYMONTH=1,7",
    dtstart: "2026-01-10T09:00:00Z",
    tz: "UTC",
    from: "2026-01-01T00:00:00Z",
    until: "2028-01-01T00:00:00Z",
  },
  {
    label: "monthly on the 31st skips short months",
    rule: "FREQ=MONTHLY;COUNT=4",
    dtstart: "2026-01-31T09:00:00Z",
    tz: "Europe/Amsterdam",
    from: "2026-01-01T00:00:00Z",
    until: "2027-01-01T00:00:00Z",
  },
  {
    label: "daily limited to month days",
    rule: "FREQ=DAILY;BYMONTH=6;BYMONTHDAY=1,-1",
    dtstart: "2026-05-30T09:00:00Z",
    tz: "UTC",
    from: "2026-01-01T00:00:00Z",
    until: "2028-01-01T00:00:00Z",
  },
  {
    label: "a date UNTIL in a local zone",
    rule: "FREQ=DAILY;UNTIL=20260103",
    dtstart: "2026-01-01T14:30:00Z",
    tz: "Asia/Tokyo",
    from: "2026-01-01T00:00:00Z",
    until: "2026-02-01T00:00:00Z",
  },
  {
    label: "an invalid rule is one occurrence",
    rule: "FREQ=DAILY;BYHOUR=9",
    dtstart: "2026-01-01T09:00:00Z",
    tz: "UTC",
    from: "2026-01-01T00:00:00Z",
    until: "2026-02-01T00:00:00Z",
  },
];

/** Rules whose first problem and normal form SQL must agree on. */
const RULES: readonly string[] = [
  "rrule:count=3;byday=+1mo,-1fr;freq=monthly;interval=1",
  "WKST=MO;BYMONTHDAY=+05;FREQ=MONTHLY",
  "FREQ=WEEKLY;INTERVAL=002;BYDAY=MO,WE;WKST=SU;UNTIL=20300601t000000z",
  "FREQ=DAILY;UNTIL=20301231",
  "FREQ=YEARLY;BYMONTH=11;BYDAY=4TH",
  "",
  "FREQ=DAILY;",
  "FREQ=DAILY;FREQ=WEEKLY",
  "FREQ=HOURLY;BYHOUR=9",
  "FREQ=DAILY;X-NAME=1",
  "FREQ=DAILY;COUNT=",
  "FREQ=SOMETIMES",
  "FREQ=DAILY;INTERVAL=0",
  "FREQ=DAILY;COUNT=1000000",
  "FREQ=DAILY;UNTIL=20300230",
  "FREQ=DAILY;UNTIL=20300101T240000Z",
  "FREQ=DAILY;COUNT=2;UNTIL=20300101",
  "FREQ=MONTHLY;BYDAY=XX",
  "FREQ=MONTHLY;BYDAY=6MO",
  "FREQ=WEEKLY;BYDAY=1MO",
  "FREQ=MONTHLY;BYDAY=1MO,FR",
  "FREQ=MONTHLY;BYMONTHDAY=0",
  "FREQ=WEEKLY;BYMONTHDAY=1",
  "FREQ=YEARLY;BYMONTH=13",
  "FREQ=MONTHLY;BYDAY=MO;BYSETPOS=400",
  "FREQ=MONTHLY;BYSETPOS=1",
  "FREQ=DAILY;WKST=XX",
  "FREQ=MONTHLY;BYDAY=MO;BYMONTHDAY=1",
  "FREQ=YEARLY;BYMONTHDAY=1",
];

const quote = (text: string): string => `'${text.replaceAll("'", "''")}'`;

function ruleCheck(rule: string): string {
  const problem = validateRrule(rule)[0];

  const expected =
    problem === undefined ? normalizeRrule(rule) : `problem: ${problem}`;

  return `
  if (select case when better_supabase.rrule_problem(${quote(rule)}) is null then better_supabase.rrule_normalize(${quote(rule)}) else 'problem: ' || better_supabase.rrule_problem(${quote(rule)}) end) is distinct from ${quote(expected)} then
    raise exception 'rule %: %', ${quote(rule)}, (select coalesce(better_supabase.rrule_problem(${quote(rule)}), better_supabase.rrule_normalize(${quote(rule)})));
  end if;`;
}

const RANGE_START = (item: Case): string => item.from;

function checkFor(item: Case, expected: readonly string[]): string {
  const list = expected.map((value) => `'${value}'::timestamptz`).join(", ");

  return `
  if coalesce((select array_agg(o order by o) from better_supabase.rrule_occurrences('${item.rule}', '${item.dtstart}'::timestamptz, '${item.tz}', tstzrange('${RANGE_START(item)}'::timestamptz, '${item.until}'::timestamptz, '[)')) o), array[]::timestamptz[]) is distinct from array[${list}]::timestamptz[] then
    raise exception '${item.label}: %', (select array_agg(o order by o) from better_supabase.rrule_occurrences('${item.rule}', '${item.dtstart}'::timestamptz, '${item.tz}', tstzrange('${RANGE_START(item)}'::timestamptz, '${item.until}'::timestamptz, '[)')) o);
  end if;`;
}

describe("rrule_occurrences", () => {
  it("returns the instants the TypeScript expander returns", () => {
    for (const item of CASES) {
      const found = rruleOccurrences({
        rule: item.rule,
        dtstart: Temporal.Instant.from(item.dtstart),
        tz: item.tz,
        from: Temporal.Instant.from(item.from),
        until: Temporal.Instant.from(item.until),
      });

      expect(found.length).toBeGreaterThan(0);
    }
  });

  it(
    "matches the TypeScript expander in Postgres",
    { timeout: 60_000 },
    async () => {
      const checks = CASES.map((item) =>
        checkFor(
          item,
          rruleOccurrences({
            rule: item.rule,
            dtstart: Temporal.Instant.from(item.dtstart),
            tz: item.tz,
            from: Temporal.Instant.from(item.from),
            until: Temporal.Instant.from(item.until),
          }).map((instant) => instant.toString()),
        ),
      ).join("\n");

      const rules = RULES.map(ruleCheck).join("\n");

      const files = renderBlocks(["recurrence"], {});

      await using stack = await liteStack({
        driver: "pglite",
        migrations: [
          "create schema if not exists better_supabase;",
          ...files
            .filter((file) => file.kind === "schema")
            .map((file) => file.contents),
        ],
        seed: [`do $$\nbegin${checks}${rules}\nend;\n$$;`],
      });

      expect(stack.url).not.toBe("");
    },
  );
});
