import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import {
  DUTCH_LEAVE_EXPIRY,
  leaveBalances,
  leaveExpiresOn,
  proRataEntitlement,
} from "../../../src/blocks/leave/leave-balances.ts";

const day = (iso: string) => Temporal.PlainDate.from(iso);

describe("leaveExpiresOn", () => {
  it("expires statutory days 6 months after the year, extra days after 5 years", () => {
    expect(DUTCH_LEAVE_EXPIRY).toEqual({
      statutory: { months: 6 },
      extra_statutory: { months: 60 },
      age: { months: 60 },
      adv: { months: 60 },
    });
    expect(leaveExpiresOn("statutory", 2026)).toEqual(day("2027-07-01"));
    expect(leaveExpiresOn("extra_statutory", 2026)).toEqual(day("2032-01-01"));
    expect(
      leaveExpiresOn("statutory", 2026, { statutory: { months: 12 } }),
    ).toEqual(day("2028-01-01"));
  });
});

describe("proRataEntitlement", () => {
  it("gives the full year without dates", () => {
    expect(proRataEntitlement({ yearly: 9600, year: 2026 })).toBe(9600);
  });

  it("counts the days employed in the year", () => {
    // 2026-07-01 to 2026-12-31 is 184 of 365 days.
    expect(
      proRataEntitlement({ yearly: 9600, year: 2026, startOn: "2026-07-01" }),
    ).toBe(4839);
    expect(
      proRataEntitlement({
        yearly: 9600,
        year: 2026,
        startOn: "2025-01-01",
        endOn: "2026-01-31",
      }),
    ).toBe(815);
    expect(
      proRataEntitlement({ yearly: 9600, year: 2026, endOn: "2025-12-31" }),
    ).toBe(0);
  });

  it("refuses a fraction", () => {
    expect(() => proRataEntitlement({ yearly: 1.5, year: 2026 })).toThrow(
      RangeError,
    );
  });
});

describe("leaveBalances", () => {
  const grants = [
    { kind: "statutory", year: 2025, amount: 160 },
    { kind: "extra_statutory", year: 2025, amount: 40 },
    { kind: "statutory", year: 2026, amount: 160 },
    { kind: "extra_statutory", year: 2026, amount: 40 },
  ] as const;

  it("takes the earliest-expiring days first", () => {
    const result = leaveBalances({
      grants,
      taken: [{ on: "2026-03-02", amount: 170 }],
      asOf: "2026-03-31",
    });

    expect(
      result.lots.map((lot) => [lot.kind, lot.year, lot.used, lot.remaining]),
    ).toEqual([
      ["statutory", 2025, 160, 0],
      ["statutory", 2026, 10, 150],
      ["extra_statutory", 2025, 0, 40],
      ["extra_statutory", 2026, 0, 40],
    ]);
    expect(result.statutory).toEqual({ remaining: 150, expired: 0 });
    expect(result.extraStatutory).toEqual({ remaining: 80, expired: 0 });
    expect(result.overdrawn).toBe(0);
  });

  it("expires what is left after the expiry date", () => {
    const result = leaveBalances({
      grants,
      taken: [
        { on: "2026-03-02", amount: 100 },
        { on: "2026-08-03", amount: 20 },
      ],
      asOf: "2026-09-01",
    });

    expect(result.statutory).toEqual({ remaining: 140, expired: 60 });
    expect(result.extraStatutory).toEqual({ remaining: 80, expired: 0 });
    expect(result.lots[0]).toMatchObject({
      used: 100,
      expired: 60,
      remaining: 0,
      expiresOn: day("2026-07-01"),
    });
  });

  it("does not use days of a later year and reports an overdraft", () => {
    const result = leaveBalances({
      grants: [{ kind: "statutory", year: 2026, amount: 10 }],
      taken: [
        { on: "2025-12-01", amount: 5 },
        { on: "2026-01-05", amount: 15 },
      ],
      asOf: "2026-02-01",
    });

    expect(result.overdrawn).toBe(10);
    expect(result.statutory.remaining).toBe(0);
  });

  it("keeps a grant's own expiry date", () => {
    const result = leaveBalances({
      grants: [
        { kind: "statutory", year: 2025, amount: 10, expiresOn: "2027-01-01" },
      ],
      taken: [],
      asOf: "2026-09-01",
    });

    expect(result.statutory).toEqual({ remaining: 10, expired: 0 });
  });
});
