import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import {
  COMMERCIAL_INTEREST_RATES,
  lateInterest,
  STATUTORY_INTEREST_RATES,
} from "../../../src/blocks/invoices/interest.ts";
import { money } from "../../../src/commerce/money.ts";

const eur = (amount: bigint) => money(amount, "EUR");
const day = (iso: string) => Temporal.PlainDate.from(iso);
const flat = [{ from: "2000-01-01", bps: 400 }] as const;

describe("lateInterest", () => {
  it("charges a day as 1/365 of the yearly rate", () => {
    const result = lateInterest({
      principal: eur(100_000n),
      from: day("2026-01-01"),
      until: day("2027-01-01"),
      rates: flat,
    });

    expect(result.interest).toEqual(eur(4000n));
    expect(result.days).toBe(365);
  });

  it("adds each year's interest to the principal", () => {
    const result = lateInterest({
      principal: eur(100_000n),
      from: "2026-01-01",
      until: "2028-01-01",
      rates: flat,
    });

    expect(result.interest).toEqual(eur(8160n));
    expect(result.years).toEqual([
      {
        from: day("2026-01-01"),
        until: day("2027-01-01"),
        base: eur(100_000n),
        interest: eur(4000n),
      },
      {
        from: day("2027-01-01"),
        until: day("2028-01-01"),
        base: eur(104_000n),
        interest: eur(4160n),
      },
    ]);
  });

  it("counts years from the first day of default, not the calendar", () => {
    const result = lateInterest({
      principal: eur(100_000n),
      from: "2026-03-15",
      until: "2027-06-15",
      rates: flat,
    });

    expect(result.years.map((year) => year.until.toString())).toEqual([
      "2027-03-15",
      "2027-06-15",
    ]);
    // 4000 for the first year, then 92 days over 104000 at 4%: 1048.55.
    expect(result.interest).toEqual(eur(5049n));
  });

  it("follows a rate change inside a year", () => {
    const result = lateInterest({
      principal: eur(100_000n),
      from: "2025-01-01",
      until: "2026-01-01",
      rates: [
        { from: "2025-01-01", bps: 600 },
        { from: "2025-07-01", bps: 400 },
      ],
    });

    expect(result.interest).toEqual(eur(4992n));
    expect(result.periods.map((period) => [period.days, period.bps])).toEqual([
      [181, 600],
      [184, 400],
    ]);
  });

  it("returns nothing for no days and refuses bad input", () => {
    expect(
      lateInterest({
        principal: eur(100_000n),
        from: "2026-01-01",
        until: "2026-01-01",
        rates: flat,
      }).interest,
    ).toEqual(eur(0n));
    expect(() =>
      lateInterest({
        principal: eur(100_000n),
        from: "2026-01-02",
        until: "2026-01-01",
        rates: flat,
      }),
    ).toThrow(RangeError);
    expect(() =>
      lateInterest({
        principal: eur(100_000n),
        from: "1999-01-01",
        until: "2026-01-01",
        rates: flat,
      }),
    ).toThrow(RangeError);
    expect(() =>
      lateInterest({
        principal: eur(100_000n),
        from: "2026-01-01",
        until: "2026-02-01",
        rates: [
          { from: "2026-01-01", bps: 400 },
          { from: "2025-01-01", bps: 400 },
        ],
      }),
    ).toThrow(RangeError);
  });

  it("ships dated tables in date order", () => {
    for (const table of [STATUTORY_INTEREST_RATES, COMMERCIAL_INTEREST_RATES]) {
      const dates = table.map((rate) => rate.from);

      expect(dates).toEqual(dates.toSorted());
      expect(table.every((rate) => Number.isInteger(rate.bps))).toBe(true);
    }
  });
});
