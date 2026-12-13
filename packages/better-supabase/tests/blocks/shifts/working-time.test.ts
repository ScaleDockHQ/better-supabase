import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import {
  checkWorkingTime,
  DUTCH_WORKING_TIME_RULES,
} from "../../../src/blocks/shifts/working-time.ts";

const shift = (id: string, start: string, end: string, employeeId = "e1") => ({
  id,
  employeeId,
  start,
  end,
});

const kinds = (result: ReturnType<typeof checkWorkingTime>) =>
  result.violations.map((violation) => violation.ruleId);

describe("checkWorkingTime", () => {
  it("passes a normal week", () => {
    const roster = ["06", "07", "08", "09", "10"].map((d) =>
      shift(d, `2026-04-${d}T09:00`, `2026-04-${d}T17:00`),
    );

    const result = checkWorkingTime(roster, DUTCH_WORKING_TIME_RULES);

    expect(result.count).toBe(0);
    expect(result.byEmployee).toEqual({});
  });

  it("allows one 8-hour rest in 7 days and flags the second", () => {
    const result = checkWorkingTime(
      [
        shift("a", "2026-04-06T14:00", "2026-04-06T23:00"),
        shift("b", "2026-04-07T07:00", "2026-04-07T15:00"),
        shift("c", "2026-04-07T23:30", "2026-04-08T05:30"),
        shift("d", "2026-04-08T17:00", "2026-04-08T22:00"),
      ],
      DUTCH_WORKING_TIME_RULES,
    );

    expect(kinds(result)).toEqual(["atw.rest"]);
    expect(result.violations[0]).toMatchObject({
      employeeId: "e1",
      shiftIds: ["b", "c"],
      actual: 510,
      limit: 660,
    });
    expect(result.byShift).toEqual({ b: 1, c: 1 });
    expect(result.byEmployee).toEqual({ e1: 1 });
  });

  it("flags a rest under 8 hours even once", () => {
    const result = checkWorkingTime(
      [
        shift("a", "2026-04-06T14:00", "2026-04-06T23:00"),
        shift("b", "2026-04-07T06:00", "2026-04-07T14:00"),
      ],
      DUTCH_WORKING_TIME_RULES,
    );

    expect(kinds(result)).toEqual(["atw.rest"]);
  });

  it("flags a shift over 12 hours and a night shift over 10", () => {
    const result = checkWorkingTime(
      [
        shift("long", "2026-04-06T06:00", "2026-04-06T19:00"),
        shift("night", "2026-04-08T20:00", "2026-04-09T07:00", "e2"),
      ],
      DUTCH_WORKING_TIME_RULES,
    );

    expect(kinds(result).toSorted()).toEqual([
      "atw.night_shift_length",
      "atw.shift_length",
    ]);
  });

  it("flags a week over 60 hours", () => {
    const roster = ["06", "07", "08", "09", "10", "11"].map((d) =>
      shift(d, `2026-04-${d}T07:00`, `2026-04-${d}T18:00`),
    );

    expect(kinds(checkWorkingTime(roster, DUTCH_WORKING_TIME_RULES))).toEqual([
      "atw.week_hours",
    ]);
  });

  it("flags an average over 48 hours in 16 weeks", () => {
    const roster = Array.from({ length: 16 * 5 }, (_, index) => {
      const day = Temporal.PlainDate.from("2026-01-05").add({
        weeks: Math.floor(index / 5),
        days: index % 5,
      });

      return shift(
        `s${index}`,
        `${day.toString()}T07:00`,
        `${day.toString()}T17:00`,
      );
    });

    const result = checkWorkingTime(roster, DUTCH_WORKING_TIME_RULES);

    expect(kinds(result)).toEqual(["atw.average_week_hours"]);
    expect(result.violations[0]).toMatchObject({ actual: 3000, limit: 2880 });
  });

  it("flags more than 36 night shifts in 16 weeks", () => {
    const roster = Array.from({ length: 37 }, (_, index) => {
      const day = Temporal.PlainDate.from("2026-01-05").add({
        days: index * 2,
      });

      return shift(
        `n${index}`,
        `${day.toString()}T22:00`,
        `${day.add({ days: 1 }).toString()}T06:00`,
      );
    });

    const result = checkWorkingTime(roster, DUTCH_WORKING_TIME_RULES);

    expect(kinds(result)).toEqual(["atw.night_shifts"]);
    expect(result.violations[0]).toMatchObject({ actual: 37, limit: 36 });
  });

  it("does not count a shift with one hour after midnight as a night shift", () => {
    const roster = Array.from({ length: 40 }, (_, index) => {
      const day = Temporal.PlainDate.from("2026-01-05").add({
        days: index * 2,
      });

      return shift(
        `l${index}`,
        `${day.toString()}T17:00`,
        `${day.add({ days: 1 }).toString()}T01:00`,
      );
    });

    expect(checkWorkingTime(roster, DUTCH_WORKING_TIME_RULES).count).toBe(0);
  });

  it("takes extra rules as data", () => {
    const result = checkWorkingTime(
      [shift("a", "2026-04-06T09:00", "2026-04-06T19:00")],
      {
        ...DUTCH_WORKING_TIME_RULES,
        rules: [
          ...DUTCH_WORKING_TIME_RULES.rules,
          { id: "cao.shift_length", kind: "max_shift_length", minutes: 9 * 60 },
        ],
      },
    );

    expect(kinds(result)).toEqual(["cao.shift_length"]);
  });

  it("refuses a shift that ends before it starts", () => {
    expect(() =>
      checkWorkingTime(
        [shift("a", "2026-04-06T09:00", "2026-04-06T08:00")],
        DUTCH_WORKING_TIME_RULES,
      ),
    ).toThrow(RangeError);
  });
});
