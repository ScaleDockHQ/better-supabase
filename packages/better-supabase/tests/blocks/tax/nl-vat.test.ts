import { describe, expect, it } from "vitest";

import {
  icpCorrection,
  icpListing,
  nlVatReturn,
  vatCorrection,
} from "../../../src/blocks/tax/nl-vat.ts";

const box = (name: string, base: bigint, tax: bigint) => ({
  box: name,
  base,
  tax,
});

const rubriek = (
  result: ReturnType<typeof nlVatReturn>,
  name: string,
): { base?: bigint; tax?: bigint } | undefined =>
  result.rubrieken.find((item) => item.rubriek === name);

describe("nlVatReturn", () => {
  const result = nlVatReturn({
    boxes: [
      box("1a", 1_000_099n, 210_020n),
      box("1b", 50_000n, 4500n),
      box("3b", 250_050n, 0n),
      box("4b", 20_000n, 4200n),
      box("5b", 0n, 90_000n),
    ],
  });

  it("keeps the rubrieken in order with base and tax where the form has them", () => {
    expect(result.rubrieken.map((item) => item.rubriek)).toEqual([
      "1a",
      "1b",
      "1c",
      "1d",
      "1e",
      "2a",
      "3a",
      "3b",
      "3c",
      "4a",
      "4b",
    ]);
    expect(rubriek(result, "1a")?.tax).toBe(210_020n);
    expect(rubriek(result, "3b")?.tax).toBeUndefined();
    expect(rubriek(result, "1e")?.tax).toBeUndefined();
  });

  it("rounds the turnover down to whole euros and keeps the tax in cents", () => {
    expect(rubriek(result, "1a")?.base).toBe(1_000_000n);
    expect(rubriek(result, "3b")?.base).toBe(250_000n);
  });

  it("adds the tax of the rubrieken 1 to 4 into 5a and takes 5b as deductible", () => {
    expect(result.owed).toBe(210_020n + 4500n + 4200n);
    expect(result.deductible).toBe(90_000n);
    expect(result.subtotal).toBe(result.owed - result.deductible);
    expect(result.payable).toBe(result.subtotal);
  });

  it("applies the small business reduction and the estimates to 5g", () => {
    const adjusted = nlVatReturn({
      boxes: [box("1a", 100_000n, 21_000n)],
      smallBusinessReduction: 1000n,
      priorEstimate: 500n,
      currentEstimate: 200n,
    });

    expect(adjusted.subtotal).toBe(21_000n);
    expect(adjusted.payable).toBe(21_000n - 1000n - 500n + 200n);
  });

  it("rounds a negative turnover down, away from zero", () => {
    const credit = nlVatReturn({ boxes: [box("1a", -150n, -31n)] });

    expect(rubriek(credit, "1a")?.base).toBe(-200n);
  });

  it("reports a refund as a negative amount", () => {
    const refund = nlVatReturn({ boxes: [box("5b", 0n, 5000n)] });

    expect(refund.payable).toBe(-5000n);
  });

  it("lists boxes the return does not have instead of dropping them", () => {
    const unknown = nlVatReturn({
      boxes: [box("9z", 100n, 21n), box("1A", 1000n, 210n)],
    });

    expect(unknown.unmapped).toEqual(["9z"]);
    expect(rubriek(unknown, "1a")?.base).toBe(1000n);
  });

  it("adds the same box listed twice", () => {
    const twice = nlVatReturn({
      boxes: [box("1a", 1000n, 210n), box("1a", 1000n, 210n)],
    });

    expect(rubriek(twice, "1a")?.tax).toBe(420n);
  });
});

describe("icpListing", () => {
  it("groups per VAT number and kind and rounds to whole euros", () => {
    const listing = icpListing({
      lines: [
        { customerVatNumber: "DE 123456789", kind: "goods", amount: 10_050n },
        { customerVatNumber: "DE123456789", kind: "goods", amount: 5000n },
        { customerVatNumber: "DE123456789", kind: "services", amount: 2000n },
        { customerVatNumber: "BE0123456789", kind: "services", amount: 9999n },
      ],
    });

    expect(listing.lines).toEqual([
      {
        country: "BE",
        customerVatNumber: "BE0123456789",
        kind: "services",
        amount: 9900n,
      },
      {
        country: "DE",
        customerVatNumber: "DE123456789",
        kind: "goods",
        amount: 15_000n,
      },
      {
        country: "DE",
        customerVatNumber: "DE123456789",
        kind: "services",
        amount: 2000n,
      },
    ]);
    expect(listing.total).toBe(26_900n);
    expect(listing.issues).toEqual([]);
  });

  it("flags a Dutch, non EU or malformed VAT number and leaves it out", () => {
    const listing = icpListing({
      lines: [
        { customerVatNumber: "NL123456789B01", kind: "goods", amount: 100n },
        { customerVatNumber: "US123456789", kind: "goods", amount: 100n },
        { customerVatNumber: "DE", kind: "goods", amount: 100n },
        { customerVatNumber: undefined, kind: "goods", amount: 100n },
      ],
    });

    expect(listing.lines).toEqual([]);
    expect(listing.issues.map((issue) => issue.code)).toEqual([
      "TAX_ICP_COUNTRY_NETHERLANDS",
      "TAX_ICP_COUNTRY_NOT_EU",
      "TAX_ICP_VAT_NUMBER_INVALID",
      "TAX_ICP_VAT_NUMBER_MISSING",
    ]);
  });

  it("accepts the Northern Ireland prefix for goods only", () => {
    const listing = icpListing({
      lines: [
        { customerVatNumber: "XI123456789", kind: "goods", amount: 100n },
        { customerVatNumber: "XI123456789", kind: "services", amount: 100n },
      ],
    });

    expect(listing.lines).toHaveLength(1);
    expect(listing.issues.map((issue) => issue.code)).toEqual([
      "TAX_ICP_COUNTRY_NOT_EU",
    ]);
  });

  it("compares the total with rubriek 3b of the return", () => {
    const vat = nlVatReturn({ boxes: [box("3b", 26_900n, 0n)] });

    const same = icpListing({
      lines: [
        { customerVatNumber: "DE123456789", kind: "goods", amount: 26_900n },
      ],
      vatReturn: vat,
    });

    const off = icpListing({
      lines: [
        { customerVatNumber: "DE123456789", kind: "goods", amount: 10_000n },
      ],
      vatReturn: vat,
    });

    expect(same.issues).toEqual([]);
    expect(off.issues.map((issue) => issue.code)).toEqual([
      "TAX_ICP_TOTAL_DIFFERS_FROM_3B",
    ]);
  });
});

describe("vatCorrection", () => {
  const filed = nlVatReturn({
    boxes: [box("1a", 100_000n, 21_000n), box("5b", 0n, 5000n)],
  });

  it("reports nothing when the figures are the same", () => {
    const result = vatCorrection({ filed, current: filed });

    expect(result.differences).toEqual([]);
    expect(result.changed).toBe(false);
    expect(result.supplementRequired).toBe(false);
  });

  it("reports each box that moved with its difference", () => {
    const current = nlVatReturn({
      boxes: [box("1a", 100_000n, 21_000n), box("5b", 0n, 7000n)],
    });

    const result = vatCorrection({ filed, current });

    expect(result.differences).toEqual([
      {
        rubriek: "5b",
        field: "tax",
        filed: 5000n,
        current: 7000n,
        difference: 2000n,
      },
      {
        rubriek: "5c",
        field: "tax",
        filed: 16_000n,
        current: 14_000n,
        difference: -2000n,
      },
      {
        rubriek: "5g",
        field: "tax",
        filed: 16_000n,
        current: 14_000n,
        difference: -2000n,
      },
    ]);
    expect(result.netDifference).toBe(-2000n);
    expect(result.changed).toBe(true);
    expect(result.supplementRequired).toBe(false);
  });

  it("requires a supplement above the 1000 euro threshold either way", () => {
    const more = nlVatReturn({
      boxes: [box("1a", 100_000n, 21_000n), box("1b", 2_000_000n, 180_000n)],
    });

    expect(vatCorrection({ filed, current: more }).supplementRequired).toBe(
      true,
    );
    expect(
      vatCorrection({ filed: more, current: filed }).supplementRequired,
    ).toBe(true);
    expect(
      vatCorrection({ filed, current: more, threshold: 1_000_000n })
        .supplementRequired,
    ).toBe(false);
  });

  it("treats no earlier filing as nothing to correct", () => {
    const result = vatCorrection({ current: filed });

    expect(result.changed).toBe(false);
    expect(result.differences).toEqual([]);
  });
});

describe("icpCorrection", () => {
  const line = (amount: bigint, kind: "goods" | "services" = "goods") => ({
    country: "DE",
    customerVatNumber: "DE123456789",
    kind,
    amount,
  });

  it("reports changed, added and removed lines", () => {
    const result = icpCorrection({
      filed: { lines: [line(10_000n), line(500n, "services")] },
      current: {
        lines: [
          line(12_000n),
          { ...line(300n), customerVatNumber: "DE987654321" },
        ],
      },
    });

    expect(result.differences).toEqual([
      {
        customerVatNumber: "DE123456789",
        kind: "goods",
        filed: 10_000n,
        current: 12_000n,
        difference: 2000n,
      },
      {
        customerVatNumber: "DE123456789",
        kind: "services",
        filed: 500n,
        current: 0n,
        difference: -500n,
      },
      {
        customerVatNumber: "DE987654321",
        kind: "goods",
        filed: 0n,
        current: 300n,
        difference: 300n,
      },
    ]);
    expect(result.changed).toBe(true);
  });
});
