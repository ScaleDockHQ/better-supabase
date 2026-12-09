import { describe, expect, it } from "vitest";

import type { ValidationIssue } from "../../src/core/errors.ts";
import type {
  FilterFieldInfo,
  FilterLimits,
} from "../../src/list/filter-query.ts";

import {
  checkFilterQuery,
  dateBounds,
  parseDateToken,
} from "../../src/list/filter-query.ts";

// 2026-03-15 23:30 in Amsterdam is already the 16th in UTC+1... it is 22:30Z, 23:30 local.
const NOW = Temporal.Instant.from("2026-03-15T22:30:45Z");
const ZONE = "Europe/Amsterdam";

const field = (columnType: string): { columnMeta: { type: string } } => ({
  columnMeta: { type: columnType },
});

describe("parseDateToken", () => {
  it.each([
    ["today", { relative: { unit: "day", offset: 0 } }],
    ["today-3d", { relative: { unit: "day", offset: -3 } }],
    ["today+2w", { relative: { unit: "week", offset: 2 } }],
    ["today+1mo", { relative: { unit: "month", offset: 1 } }],
    ["today-1y", { relative: { unit: "year", offset: -1 } }],
    ["now", { relative: { unit: "minute", offset: 0 } }],
    ["now+2h", { relative: { unit: "hour", offset: 2 } }],
    [" now-30min ", { relative: { unit: "minute", offset: -30 } }],
  ])("reads %s", (token, expected) => {
    expect(parseDateToken(token)).toEqual(expected);
  });

  it.each([
    "",
    "tomorrow",
    "today+",
    "today+3h",
    "now+3d",
    "now+1w",
    "today 3d",
  ])("rejects %j", (token) => {
    expect(parseDateToken(token)).toBeUndefined();
  });
});

describe("dateBounds with tokens and instants", () => {
  it("resolves today in the time zone", () => {
    expect(
      dateBounds(field("date"), "today", { now: NOW, timeZone: ZONE }),
    ).toEqual({ start: "2026-03-15", end: "2026-03-16" });
    expect(
      dateBounds(field("date"), "today-3d", { now: NOW, timeZone: ZONE }).start,
    ).toBe("2026-03-12");
  });

  it("resolves now plus hours to a minute, as an instant for timestamptz", () => {
    expect(
      dateBounds(field("timestamptz"), "now+2h", { now: NOW, timeZone: ZONE }),
    ).toEqual({ start: "2026-03-16T00:30:00Z", end: "2026-03-16T00:31:00Z" });
  });

  it("resolves a wall clock for timestamp columns and a day for date columns", () => {
    expect(
      dateBounds(field("timestamp"), "now", { now: NOW, timeZone: ZONE }),
    ).toEqual({ start: "2026-03-15T23:30:00", end: "2026-03-15T23:31:00" });
    expect(
      dateBounds(field("date"), "now+2h", { now: NOW, timeZone: ZONE }),
    ).toEqual({ start: "2026-03-16", end: "2026-03-17" });
  });

  it("takes the object form of the new units", () => {
    expect(
      dateBounds(
        field("timestamptz"),
        { relative: { unit: "minute", offset: -90 } },
        { now: NOW },
      ).start,
    ).toBe("2026-03-15T21:00:00Z");
  });

  it("throws for text that is no token", () => {
    expect(() => dateBounds(field("date"), "soon", {})).toThrow(
      /no date token/,
    );
  });
});

describe("checkFilterQuery with tokens", () => {
  const info: FilterFieldInfo = {
    id: "endDate",
    type: "date",
    column: "endDate",
    columnMeta: { type: "date", nullable: true, db: "end_date" },
    label: "End date",
    operators: [{ value: "is_before", arity: "one" }],
  };

  const tree = (value: unknown): unknown => ({
    id: "root",
    type: "group",
    combinator: "and",
    rules: [
      {
        id: "a",
        type: "rule",
        path: ["endDate"],
        operator: "is_before",
        value,
      },
    ],
  });

  const issuesOf = (value: unknown): ValidationIssue[] => {
    const issues: ValidationIssue[] = [];

    checkFilterQuery(
      tree(value),
      [info],
      {
        maxDepth: 3,
        maxRules: 10,
        maxValueLength: 100,
        maxValues: 10,
      } satisfies FilterLimits,
      issues,
    );

    return issues;
  };

  it("accepts a token and refuses other text", () => {
    expect(issuesOf("today+14d")).toEqual([]);
    expect(issuesOf("next week")).toEqual([
      expect.objectContaining({ message: expect.stringContaining("token") }),
    ]);
  });
});
