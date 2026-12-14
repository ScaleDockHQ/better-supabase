import { describe, expect, it } from "vitest";

import { autoSchedule } from "../../../src/blocks/shifts/auto-schedule.ts";
import { DUTCH_WORKING_TIME_RULES } from "../../../src/blocks/shifts/working-time.ts";

const shift = (id: string, day: string, from = "09:00", to = "17:00") => ({
  id,
  start: `2026-04-${day}T${from}`,
  end: `2026-04-${day}T${to}`,
});

const people = [
  { id: "a", hourlyCost: 3000 },
  { id: "b", hourlyCost: 2000 },
  { id: "c", hourlyCost: 2500 },
];

describe("autoSchedule", () => {
  it("is always a draft", () => {
    const result = autoSchedule({
      shifts: [shift("s1", "06")],
      employees: people,
      strategy: "cost",
    });

    expect(result.status).toBe("draft");
    expect(result.unassigned).toEqual([]);
  });

  it("takes the cheapest employee with the cost strategy", () => {
    const result = autoSchedule({
      shifts: [shift("s1", "06"), shift("s2", "07")],
      employees: people,
      strategy: "cost",
    });

    expect(result.assignments.map((a) => a.employeeId)).toEqual(["b", "b"]);
    expect(result.kpis).toMatchObject({
      totalCost: 32_000,
      totalMinutes: 960,
      spreadMinutes: 960,
      fillRate: 1,
    });
  });

  it("spreads the minutes with the balanced strategy", () => {
    const result = autoSchedule({
      shifts: [shift("s1", "06"), shift("s2", "07"), shift("s3", "08")],
      employees: people,
      strategy: "balanced",
    });

    expect(result.assignments.map((a) => a.employeeId)).toEqual([
      "a",
      "b",
      "c",
    ]);
    expect(result.kpis.spreadMinutes).toBe(0);
  });

  it("prefers a window the employee asked for", () => {
    const result = autoSchedule({
      shifts: [shift("s1", "06")],
      employees: [
        ...people,
        {
          id: "d",
          hourlyCost: 9000,
          preferred: [{ from: "2026-04-06T08:00", to: "2026-04-06T18:00" }],
        },
      ],
      strategy: "preference",
    });

    expect(result.assignments[0]).toMatchObject({
      employeeId: "d",
      preferred: true,
    });
    expect(result.kpis.preferenceHits).toBe(1);
  });

  it("fills headcount slots with different people and lists what it cannot fill", () => {
    const result = autoSchedule({
      shifts: [{ ...shift("s1", "06"), headcount: 4 }],
      employees: people,
      strategy: "cost",
    });

    expect(result.assignments.map((a) => a.employeeId)).toEqual([
      "b",
      "c",
      "a",
    ]);
    expect(result.unassigned).toEqual([
      { shiftId: "s1", slot: 4, reason: "overlap", ruledOut: { overlap: 3 } },
    ]);
    expect(result.kpis.fillRate).toBe(0.75);
  });

  it("skips unqualified and unavailable employees and says why", () => {
    const result = autoSchedule({
      shifts: [
        { ...shift("s1", "06"), requires: ["forklift"] },
        shift("s2", "07"),
      ],
      employees: [
        {
          id: "a",
          qualifications: ["forklift"],
          unavailable: [{ from: "2026-04-06T00:00", to: "2026-04-07T00:00" }],
        },
        { id: "b" },
      ],
      strategy: "cost",
    });

    expect(result.unassigned).toEqual([
      {
        shiftId: "s1",
        slot: 1,
        reason: "no_qualified_employee",
        ruledOut: { unavailable: 1, no_qualified_employee: 1 },
      },
    ]);
    expect(result.assignments).toEqual([
      expect.objectContaining({ shiftId: "s2", employeeId: "a" }),
    ]);
  });

  it("respects the weekly hours limit and shifts already on the roster", () => {
    const result = autoSchedule({
      shifts: [shift("s1", "07"), shift("s2", "08")],
      employees: [{ id: "a", maxMinutesPerWeek: 16 * 60 }],
      existing: [
        {
          id: "x",
          employeeId: "a",
          start: "2026-04-06T09:00",
          end: "2026-04-06T17:00",
        },
      ],
      strategy: "cost",
    });

    expect(result.assignments.map((a) => a.shiftId)).toEqual(["s1"]);
    expect(result.unassigned[0]).toMatchObject({
      shiftId: "s2",
      reason: "hours_limit",
    });
  });

  it("never plans a shift that breaks the working-time rules", () => {
    const result = autoSchedule({
      shifts: [shift("late", "07", "06:00", "14:00")],
      employees: [{ id: "a" }, { id: "b" }],
      existing: [
        {
          id: "x",
          employeeId: "a",
          start: "2026-04-06T14:00",
          end: "2026-04-06T23:00",
        },
      ],
      ruleSets: { default: DUTCH_WORKING_TIME_RULES, byContractType: {} },
      strategy: "cost",
    });

    expect(result.assignments[0]?.employeeId).toBe("b");
  });
});
