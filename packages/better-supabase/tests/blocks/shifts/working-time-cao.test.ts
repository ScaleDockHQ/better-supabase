import { describe, expect, it } from "vitest";

import {
  checkWorkingTimeByContract,
  defineWorkingTimeRuleSet,
  diffWorkingTimeReports,
  ruleSetForContract,
  warnPlannedShift,
} from "../../../src/blocks/shifts/working-time-cao.ts";
import { DUTCH_WORKING_TIME_RULES } from "../../../src/blocks/shifts/working-time.ts";

const shift = (id: string, start: string, end: string, employeeId = "e1") => ({
  id,
  employeeId,
  start,
  end,
});

const care = defineWorkingTimeRuleSet(DUTCH_WORKING_TIME_RULES, {
  name: "Care CAO",
  rules: [
    { id: "atw.shift_length", kind: "max_shift_length", minutes: 9 * 60 },
    { id: "cao.week", kind: "max_week", minutes: 40 * 60 },
  ],
  remove: ["atw.night_shifts"],
});

const sets = { default: DUTCH_WORKING_TIME_RULES, byContractType: { care } };

describe("defineWorkingTimeRuleSet", () => {
  it("replaces by id in place, appends new rules and drops removed ones", () => {
    const ids = care.rules.map((rule) => rule.id);

    expect(ids).toEqual([
      "atw.rest",
      "atw.shift_length",
      "atw.night_shift_length",
      "atw.week_hours",
      "atw.average_week_hours",
      "cao.week",
    ]);
    expect(care.rules[1]).toMatchObject({ minutes: 540 });
    expect(DUTCH_WORKING_TIME_RULES.rules).toHaveLength(6);
    expect(care.name).toBe("Care CAO");
  });

  it("refuses duplicate ids", () => {
    expect(() =>
      defineWorkingTimeRuleSet(DUTCH_WORKING_TIME_RULES, {
        name: "x",
        rules: [
          { id: "a", kind: "max_week", minutes: 1 },
          { id: "a", kind: "max_week", minutes: 2 },
        ],
      }),
    ).toThrow(RangeError);
  });
});

describe("ruleSetForContract", () => {
  it("falls back to the default, also for inherited names", () => {
    expect(ruleSetForContract(sets, "care")).toBe(care);
    expect(ruleSetForContract(sets, "other")).toBe(DUTCH_WORKING_TIME_RULES);
    expect(ruleSetForContract(sets, "constructor")).toBe(
      DUTCH_WORKING_TIME_RULES,
    );
    expect(ruleSetForContract(sets, undefined)).toBe(DUTCH_WORKING_TIME_RULES);
  });
});

describe("checkWorkingTimeByContract", () => {
  it("applies the rule set of each employee's contract type", () => {
    const roster = [
      shift("a", "2026-04-06T08:00", "2026-04-06T18:00", "nurse"),
      shift("b", "2026-04-06T08:00", "2026-04-06T18:00", "clerk"),
    ];

    const report = checkWorkingTimeByContract(roster, sets, { nurse: "care" });

    expect(report.byEmployee).toEqual({ nurse: 1 });
    expect(report.violations[0]?.ruleId).toBe("atw.shift_length");
    expect(report.ruleSetByEmployee).toEqual({
      nurse: "Care CAO",
      clerk: "Arbeidstijdenwet",
    });
    expect(report.count).toBe(1);
  });
});

describe("warnPlannedShift", () => {
  const roster = ["06", "07", "08", "09"].map((d) =>
    shift(d, `2026-04-${d}T09:00`, `2026-04-${d}T17:00`),
  );

  it("warns about the rules the planned shift breaks", () => {
    const result = warnPlannedShift(
      roster,
      shift("10", "2026-04-10T09:00", "2026-04-10T18:00"),
      sets,
      { e1: "care" },
    );

    expect(result.warnings.map((w) => w.ruleId)).toEqual(["cao.week"]);
    expect(result.warnings[0]?.shiftIds).toContain("10");
  });

  it("has no warning when the shift fits, and treats a moved shift as a replacement", () => {
    expect(
      warnPlannedShift(
        roster,
        shift("09", "2026-04-11T09:00", "2026-04-11T17:00"),
        sets,
        { e1: "care" },
      ).warnings,
    ).toEqual([]);
  });
});

describe("diffWorkingTimeReports", () => {
  it("lists what an edit caused and fixed", () => {
    const ok = [shift("a", "2026-04-06T08:00", "2026-04-06T18:00")];
    const bad = [shift("a", "2026-04-06T08:00", "2026-04-06T22:00")];
    const rules = { default: DUTCH_WORKING_TIME_RULES, byContractType: {} };
    const good = checkWorkingTimeByContract(ok, rules);
    const broken = checkWorkingTimeByContract(bad, rules);

    expect(diffWorkingTimeReports(good, broken)).toMatchObject({
      delta: 1,
      count: 1,
      resolved: [],
    });
    expect(diffWorkingTimeReports(broken, good)).toMatchObject({
      delta: -1,
      count: 0,
      added: [],
    });
  });
});
