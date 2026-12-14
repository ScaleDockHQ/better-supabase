import { describe, expect, it } from "vitest";

import {
  hoursBalance,
  summarizeHoursBalances,
} from "../../../src/blocks/time-entries/hours-balance.ts";

const H = 60;
const contract = { id: "c1", minutesPerWeek: 40 * H };

// 2026-04-06 is a Monday.
const week = (minutesPerDay: number[]) =>
  minutesPerDay.map((minutes, index) => ({
    on: `2026-04-${String(6 + index).padStart(2, "0")}`,
    minutes,
  }));

describe("hoursBalance", () => {
  it("sums plus and minus per week with carry-over", () => {
    const result = hoursBalance({
      contract,
      period: "week",
      from: "2026-04-06",
      asOf: "2026-04-19",
      worked: [
        ...week([9 * H, 9 * H, 9 * H, 9 * H, 9 * H]),
        ...[0, 1, 2, 3, 4].map((d) => ({
          on: `2026-04-${13 + d}`,
          minutes: 7 * H,
        })),
      ],
    });

    expect(result.periods.map((p) => p.delta)).toEqual([5 * H, -5 * H]);
    expect(result.balance).toBe(0);
    expect(result.expected).toBe(80 * H);
    expect(result.worked).toBe(80 * H);
  });

  it("starts from the opening balance and handles days", () => {
    const result = hoursBalance({
      contract: { ...contract, openingBalance: 2 * H },
      period: "day",
      from: "2026-04-06",
      asOf: "2026-04-07",
      worked: [{ on: "2026-04-06", minutes: 6 * H }],
    });

    expect(result.periods.map((p) => [p.delta, p.balance])).toEqual([
      [-2 * H, 0],
      [-8 * H, -8 * H],
    ]);
  });

  it("expects nothing on holidays, weekends and outside the contract", () => {
    const result = hoursBalance({
      contract: { ...contract, startOn: "2026-04-08" },
      period: "week",
      from: "2026-04-06",
      asOf: "2026-04-12",
      holidays: ["2026-04-09"],
      worked: [],
    });

    // Wednesday, Friday only: 8 + 8 hours.
    expect(result.expected).toBe(16 * H);
    expect(result.balance).toBe(-16 * H);
  });

  it("uses a schedule per weekday", () => {
    const result = hoursBalance({
      contract: { id: "c", schedule: { 1: 8 * H, 3: 4 * H } },
      period: "week",
      from: "2026-04-06",
      asOf: "2026-04-12",
      worked: [],
    });

    expect(result.expected).toBe(12 * H);
  });

  it("caps the carry-over and reports what the cap removed", () => {
    const result = hoursBalance({
      contract,
      period: "week",
      from: "2026-04-06",
      asOf: "2026-04-19",
      carryOver: { maxPlus: 4 * H, maxMinus: 2 * H },
      worked: week([10 * H, 10 * H, 10 * H, 10 * H, 10 * H]),
    });

    expect(result.periods[0]).toMatchObject({
      delta: 10 * H,
      balance: 4 * H,
      forfeitedPlus: 6 * H,
    });
    expect(result.periods[1]).toMatchObject({
      delta: -40 * H,
      balance: -2 * H,
      forgivenMinus: 34 * H,
    });
    expect(result.forfeitedPlus).toBe(6 * H);
  });

  it("refuses a fraction of a minute", () => {
    expect(() =>
      hoursBalance({
        contract,
        period: "day",
        from: "2026-04-06",
        asOf: "2026-04-06",
        worked: [{ on: "2026-04-06", minutes: 1.5 }],
      }),
    ).toThrow(RangeError);
  });
});

describe("summarizeHoursBalances", () => {
  it("builds the dashboard read model", () => {
    const base = {
      period: "week",
      from: "2026-04-06",
      asOf: "2026-04-12",
    } as const;

    const summary = summarizeHoursBalances(
      [
        hoursBalance({
          ...base,
          contract: { id: "a", minutesPerWeek: 40 * H },
          worked: week([10 * H, 10 * H, 10 * H, 10 * H, 10 * H]),
        }),
        hoursBalance({
          ...base,
          contract: { id: "b", minutesPerWeek: 40 * H },
          worked: week([4 * H, 4 * H, 4 * H, 4 * H, 4 * H]),
        }),
        hoursBalance({
          ...base,
          contract: { id: "c", minutesPerWeek: 40 * H },
          worked: week([8 * H, 8 * H, 8 * H, 8 * H, 8 * H]),
        }),
      ],
      { threshold: 15 * H },
    );

    expect(summary.rows.map((r) => [r.contractId, r.status])).toEqual([
      ["a", "plus"],
      ["c", "even"],
      ["b", "minus"],
    ]);
    expect(summary).toMatchObject({
      contracts: 3,
      plusContracts: 1,
      minusContracts: 1,
      totalPlus: 10 * H,
      totalMinus: -20 * H,
      outsideThreshold: ["b"],
    });
  });
});
