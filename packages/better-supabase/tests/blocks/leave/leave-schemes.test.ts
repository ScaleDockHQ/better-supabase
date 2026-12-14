import { describe, expect, it } from "vitest";

import { leaveBalances } from "../../../src/blocks/leave/leave-balances.ts";
import {
  advEntitlement,
  ageLeaveEntitlement,
  ageOn,
  closureLeave,
} from "../../../src/blocks/leave/leave-schemes.ts";

const H = 60;

describe("ageLeaveEntitlement", () => {
  const tiers = [
    { fromAge: 50, amount: 8 * H },
    { fromAge: 55, amount: 16 * H },
    { fromAge: 60, amount: 24 * H },
  ];

  it("counts the age on 1 January by default", () => {
    expect(ageOn("1976-06-15", "2026-01-01")).toBe(49);
    expect(
      ageLeaveEntitlement({ tiers, birthDate: "1976-06-15", year: 2026 }),
    ).toBe(0);
    expect(
      ageLeaveEntitlement({
        tiers,
        birthDate: "1976-06-15",
        year: 2026,
        ageOn: "end_of_year",
      }),
    ).toBe(8 * H);
  });

  it("takes the highest tier reached", () => {
    expect(
      ageLeaveEntitlement({ tiers, birthDate: "1969-01-01", year: 2026 }),
    ).toBe(16 * H);
    expect(
      ageLeaveEntitlement({ tiers, birthDate: "1950-01-01", year: 2026 }),
    ).toBe(24 * H);
  });

  it("gives nothing before the first tier and refuses a fraction", () => {
    expect(ageOn("2030-01-01", "2026-01-01")).toBe(0);
    expect(() =>
      ageLeaveEntitlement({
        tiers: [{ fromAge: 1, amount: 1.5 }],
        birthDate: "2000-01-01",
        year: 2026,
      }),
    ).toThrow(RangeError);
  });
});

describe("advEntitlement", () => {
  const base = { fullTimeMinutesPerWeek: 40 * H, paidMinutesPerWeek: 36 * H };

  it("builds the shortened hours over the year", () => {
    expect(advEntitlement({ ...base, contractMinutesPerWeek: 40 * H })).toBe(
      208 * H,
    );
  });

  it("scales a part-time contract", () => {
    expect(advEntitlement({ ...base, contractMinutesPerWeek: 20 * H })).toBe(
      104 * H,
    );
  });

  it("gives nothing without a reduction and refuses a zero week", () => {
    expect(
      advEntitlement({
        contractMinutesPerWeek: 40 * H,
        fullTimeMinutesPerWeek: 40 * H,
        paidMinutesPerWeek: 40 * H,
      }),
    ).toBe(0);
    expect(() =>
      advEntitlement({
        contractMinutesPerWeek: 0,
        fullTimeMinutesPerWeek: 0,
        paidMinutesPerWeek: 0,
      }),
    ).toThrow(RangeError);
  });
});

describe("closureLeave", () => {
  const schedule = { 1: 8 * H, 2: 8 * H, 3: 8 * H, 4: 8 * H, 5: 8 * H };

  it("charges scheduled workdays only, skipping holidays and weekends", () => {
    expect(
      closureLeave({
        closures: [{ from: "2026-12-24", to: "2027-01-03", label: "Winter" }],
        schedule,
        holidays: ["2026-12-25", "2026-12-26", "2027-01-01"],
      }),
    ).toEqual([
      { on: "2026-12-24", amount: 480 },
      { on: "2026-12-28", amount: 480 },
      { on: "2026-12-29", amount: 480 },
      { on: "2026-12-30", amount: 480 },
      { on: "2026-12-31", amount: 480 },
    ]);
  });

  it("counts overlapping closures once and clips to the employment", () => {
    const result = closureLeave({
      closures: [
        { from: "2026-12-28", to: "2026-12-30" },
        { from: "2026-12-29", to: "2026-12-31" },
      ],
      schedule: { 1: 4 * H, 2: 8 * H, 3: 8 * H },
      startOn: "2026-12-29",
      endOn: "2026-12-30",
    });

    expect(result).toEqual([
      { on: "2026-12-29", amount: 480 },
      { on: "2026-12-30", amount: 480 },
    ]);
  });

  it("feeds leaveBalances with age and ADV grants", () => {
    const balances = leaveBalances({
      grants: [
        { kind: "statutory", year: 2026, amount: 160 * H },
        { kind: "age", year: 2026, amount: 16 * H },
        { kind: "adv", year: 2026, amount: 208 * H },
      ],
      taken: closureLeave({
        closures: [{ from: "2026-12-28", to: "2026-12-31" }],
        schedule,
      }),
      asOf: "2026-12-31",
    });

    expect(balances.statutory.remaining).toBe(160 * H - 4 * 8 * H);
    expect(balances.byKind.age).toEqual({ remaining: 16 * H, expired: 0 });
    expect(balances.byKind.adv.remaining).toBe(208 * H);
  });
});
