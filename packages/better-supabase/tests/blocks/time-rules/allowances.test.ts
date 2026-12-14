import { describe, expect, it } from "vitest";

import {
  allowanceRule,
  settleAllowances,
} from "../../../src/blocks/time-rules/allowances.ts";

describe("allowanceRule", () => {
  it("turns a percentage and a window into a time rule", () => {
    expect(
      allowanceRule({
        name: "Evening",
        hourType: "evening",
        component: "evening-allowance",
        percent: 25,
        weekdays: [1, 2, 3, 4, 5],
        from: "20:00",
        to: "24:00",
      }),
    ).toEqual({
      name: "Evening",
      hourType: "evening",
      component: "evening-allowance",
      multiplierBps: 12_500,
      conditions: { weekdays: [1, 2, 3, 4, 5], from: "20:00", to: "24:00" },
    });
  });

  it("keeps a public holiday condition and refuses a negative percentage", () => {
    expect(
      allowanceRule({
        name: "Holiday",
        hourType: "holiday",
        percent: 100,
        publicHoliday: true,
      }),
    ).toMatchObject({
      multiplierBps: 20_000,
      conditions: { publicHoliday: true },
    });
    expect(() =>
      allowanceRule({ name: "x", hourType: "x", percent: -1 }),
    ).toThrow(RangeError);
  });
});

describe("settleAllowances", () => {
  const totals = [
    { userId: "u1", hourType: "regular", multiplierBps: 10_000, minutes: 2400 },
    {
      userId: "u1",
      hourType: "sunday",
      component: "sunday-allowance",
      multiplierBps: 15_000,
      minutes: 480,
    },
    { userId: "u1", hourType: "evening", multiplierBps: 12_500, minutes: 240 },
  ];

  it("pays out the allowance at the hourly rate", () => {
    const result = settleAllowances({ totals, hourlyRates: { u1: 2400 } });

    // 480 * 50% = 240 minutes at 24.00 an hour; 240 * 25% = 60 minutes.
    expect(result.payouts.map((p) => [p.hourType, p.allowanceMinutes])).toEqual(
      [
        ["sunday", 240],
        ["evening", 60],
      ],
    );
    expect(result.amountByUser).toEqual({ u1: 9600 + 2400 });
    expect(result.payouts[0]?.component).toBe("sunday-allowance");
  });

  it("credits an hour type as time for time", () => {
    const result = settleAllowances({
      totals,
      settlement: { sunday: "time_for_time" },
      hourlyRates: { u1: 2400 },
    });

    expect(result.credits).toEqual([
      { userId: "u1", hourType: "sunday", minutes: 480, creditMinutes: 240 },
    ]);
    expect(result.creditMinutesByUser).toEqual({ u1: 240 });
    expect(result.amountByUser).toEqual({ u1: 2400 });
  });

  it("needs a rate for a payout but not for time for time", () => {
    expect(() => settleAllowances({ totals })).toThrow(RangeError);
    expect(
      settleAllowances({ totals, defaultSettlement: "time_for_time" })
        .creditMinutesByUser,
    ).toEqual({ u1: 300 });
  });

  it("gives nothing for 100 percent or less", () => {
    const result = settleAllowances({
      totals: [
        { userId: "u1", hourType: "short", multiplierBps: 8000, minutes: 60 },
        {
          userId: "u1",
          hourType: "regular",
          multiplierBps: 10_000,
          minutes: 60,
        },
      ],
    });

    expect(result.payouts).toEqual([]);
  });
});
