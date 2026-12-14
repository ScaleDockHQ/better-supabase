import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import {
  constructionReverseCharge,
  manDayStatement,
  splitForGAccount,
} from "../../../src/blocks/invoices/construction.ts";
import { money } from "../../../src/commerce/money.ts";

const eur = (amount: bigint) => money(amount, "EUR");
const day = (iso: string) => Temporal.PlainDate.from(iso);

describe("splitForGAccount", () => {
  const base = { net: eur(100_000n), vat: eur(21_000n) };

  it("pays the wage share and all the VAT to the G account by default", () => {
    const split = splitForGAccount({ ...base, share: { bps: 4000 } });

    expect(split.gNet).toEqual(eur(40_000n));
    expect(split.gVat).toEqual(eur(21_000n));
    expect(split.gAccount).toEqual(eur(61_000n));
    expect(split.freeNet).toEqual(eur(60_000n));
    expect(split.freeVat).toEqual(eur(0n));
    expect(split.free).toEqual(eur(60_000n));
    expect(split.total).toEqual(eur(121_000n));
  });

  it("takes the VAT in proportion to the share when asked", () => {
    const split = splitForGAccount({
      ...base,
      share: { bps: 4000 },
      vatOn: "proportional",
    });

    expect(split.gVat).toEqual(eur(8400n));
    expect(split.freeVat).toEqual(eur(12_600n));
    expect(split.gAccount).toEqual(eur(48_400n));
    expect(split.free).toEqual(eur(72_600n));
  });

  it("leaves the VAT on the free account when asked", () => {
    const split = splitForGAccount({
      ...base,
      share: { amount: eur(25_000n) },
      vatOn: "free",
    });

    expect(split.gAccount).toEqual(eur(25_000n));
    expect(split.free).toEqual(eur(96_000n));
  });

  it("always adds up to the total, whatever the rounding", () => {
    const split = splitForGAccount({
      net: eur(33_333n),
      vat: eur(7000n),
      share: { bps: 3333 },
      vatOn: "proportional",
    });

    expect(split.gAccount.amount + split.free.amount).toBe(40_333n);
  });

  it.each([
    ["below zero", { bps: -1 }],
    ["above 100 percent", { bps: 10_001 }],
    ["fractional", { bps: 1.5 }],
    ["above the net amount", { amount: eur(100_001n) }],
    ["in another currency", { amount: money(1n, "USD") }],
  ])("refuses a share %s", (_name, share) => {
    expect(() => splitForGAccount({ ...base, share })).toThrow(RangeError);
  });
});

describe("manDayStatement", () => {
  const entries = [
    {
      workerId: "w1",
      workerName: "A. Jansen",
      employer: "Bouw BV",
      date: day("2026-12-07"),
      minutes: 480,
      idVerifiedOn: day("2026-11-01"),
    },
    {
      workerId: "w1",
      workerName: "A. Jansen",
      employer: "Bouw BV",
      date: day("2026-12-08"),
      minutes: 240,
      idVerifiedOn: day("2026-11-01"),
    },
    {
      workerId: "w1",
      workerName: "A. Jansen",
      employer: "Bouw BV",
      date: day("2026-12-08"),
      minutes: 120,
      idVerifiedOn: day("2026-11-01"),
    },
    {
      workerId: "w2",
      workerName: "B. de Vries",
      employer: "Zzp",
      date: day("2026-12-09"),
      minutes: 450,
    },
    {
      workerId: "w1",
      workerName: "A. Jansen",
      employer: "Bouw BV",
      date: day("2026-12-14"),
      minutes: 480,
      idVerifiedOn: day("2026-11-01"),
    },
  ];

  it("groups per ISO week and worker and counts man-days of eight hours", () => {
    const statement = manDayStatement({ project: "P-1", entries });

    expect(statement.weeks.map((week) => week.weekOf.toString())).toEqual([
      "2026-12-07",
      "2026-12-14",
    ]);

    const first = statement.weeks[0];

    expect(first?.workers).toHaveLength(2);
    expect(first?.workers[0]).toMatchObject({
      workerId: "w1",
      days: 2,
      minutes: 840,
      manDays: 1.75,
    });
    expect(first?.workers[1]).toMatchObject({ workerId: "w2", manDays: 0.94 });
    expect(statement.totalMinutes).toBe(1770);
    expect(statement.totalManDays).toBe(3.69);
  });

  it("flags a worker whose identity was not checked", () => {
    const statement = manDayStatement({ project: "P-1", entries });

    expect(statement.warnings).toEqual([
      {
        code: "id_not_verified",
        workerId: "w2",
        message: "B. de Vries has no identity check on record",
      },
    ]);
  });

  it("refuses a day with no time or more than a day", () => {
    const bad = (minutes: number) =>
      manDayStatement({
        project: "P-1",
        entries: [{ ...entries[0]!, minutes }],
      });

    expect(() => bad(0)).toThrow(RangeError);
    expect(() => bad(1441)).toThrow(RangeError);
    expect(() => bad(1.5)).toThrow(RangeError);
  });

  it("is empty without entries", () => {
    expect(manDayStatement({ project: "P-1", entries: [] })).toEqual({
      project: "P-1",
      weeks: [],
      totalMinutes: 0,
      totalManDays: 0,
      warnings: [],
    });
  });
});

describe("constructionReverseCharge", () => {
  const input = {
    supplierCountry: "NL",
    buyerCountry: "NL",
    buyerVatId: "NL123456789B01",
    buyerIsContractor: true,
    subcontracted: true,
  } as const;

  it("applies to a subcontractor billing a main contractor", () => {
    expect(constructionReverseCharge(input)).toEqual({
      applies: true,
      category: "AE",
      rateBps: 0,
      text: "BTW verlegd naar NL123456789B01",
      textEn: "VAT reverse charged to NL123456789B01",
      exemption: { code: "VATEX-EU-AE", reason: "Reverse charge" },
    });
  });

  it.each([
    [{ subcontracted: false }, "NOT_SUBCONTRACTED"],
    [{ buyerIsContractor: false }, "BUYER_NOT_CONTRACTOR"],
    [{ buyerCountry: "BE" }, "NOT_DOMESTIC"],
    [{ supplierCountry: "DE" }, "NOT_DOMESTIC"],
    [{ buyerVatId: undefined }, "BUYER_VAT_ID_MISSING"],
    [{ buyerVatId: "NL12345" }, "BUYER_VAT_ID_MISSING"],
  ] as const)("does not apply for %j", (over, reason) => {
    expect(constructionReverseCharge({ ...input, ...over })).toEqual({
      applies: false,
      reason,
    });
  });
});
