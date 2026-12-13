import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import {
  WIK_CONSUMER_NOTICE_DAYS,
  wikChargeableFrom,
  wikCollectionCostCharge,
  wikCollectionCosts,
} from "../../../src/blocks/invoices/wik.ts";
import { money } from "../../../src/commerce/money.ts";

const eur = (amount: bigint) => money(amount, "EUR");
const day = (iso: string) => Temporal.PlainDate.from(iso);

describe("wikCollectionCosts", () => {
  it.each([
    [10_000n, 4000n],
    [26_667n, 4000n],
    [26_700n, 4005n],
    [250_000n, 37_500n],
    [500_000n, 62_500n],
    [1_000_000n, 87_500n],
    [20_000_000n, 277_500n],
    [100_000_000n, 677_500n],
    [500_000_000n, 677_500n],
  ])("charges the scale on %s cents: %s", (principal, costs) => {
    const result = wikCollectionCosts(eur(principal));

    expect(result.costs).toEqual(eur(costs));
    expect(result.vat).toEqual(eur(0n));
    expect(result.total).toEqual(eur(costs));
  });

  it("rounds half a cent up", () => {
    // 15% of 2,500.00 plus 10% of 0.05 is 375.005.
    expect(wikCollectionCosts(eur(250_005n)).costs).toEqual(eur(37_501n));
  });

  it("adds VAT only when the creditor cannot deduct it", () => {
    expect(wikCollectionCosts(eur(250_000n), { vatRateBps: 2100 }).vat).toEqual(
      eur(0n),
    );

    const result = wikCollectionCosts(eur(250_000n), {
      creditorDeductsVat: false,
      vatRateBps: 2100,
    });

    expect(result.vat).toEqual(eur(7875n));
    expect(result.total).toEqual(eur(45_375n));
  });

  it("refuses a missing VAT rate, a non-EUR amount and nothing owed", () => {
    expect(() =>
      wikCollectionCosts(eur(250_000n), { creditorDeductsVat: false }),
    ).toThrow(RangeError);
    expect(() => wikCollectionCosts(money(250_000n, "USD"))).toThrow(
      RangeError,
    );
    expect(() => wikCollectionCosts(eur(0n))).toThrow(RangeError);
  });
});

describe("wikChargeableFrom", () => {
  it("lets a business be charged at once", () => {
    expect(
      wikChargeableFrom({ debtor: "business", asOf: day("2026-03-01") }),
    ).toEqual({ chargeable: true, from: day("2026-03-01") });
  });

  it("needs a 14-day notice for a consumer", () => {
    expect(WIK_CONSUMER_NOTICE_DAYS).toBe(14);
    expect(
      wikChargeableFrom({ debtor: "consumer", asOf: day("2026-03-01") }),
    ).toEqual({ chargeable: false, reason: "notice_missing" });
    expect(
      wikChargeableFrom({
        debtor: "consumer",
        noticeReceivedOn: day("2026-03-01"),
        asOf: day("2026-03-15"),
      }),
    ).toEqual({
      chargeable: false,
      reason: "notice_period_running",
      from: day("2026-03-16"),
    });
    expect(
      wikChargeableFrom({
        debtor: "consumer",
        noticeReceivedOn: day("2026-03-01"),
        asOf: "2026-03-16",
      }),
    ).toEqual({ chargeable: true, from: day("2026-03-16") });
  });
});

describe("wikCollectionCostCharge", () => {
  it("returns the charge for the invoice's charge()", () => {
    expect(
      wikCollectionCostCharge({
        balance: eur(250_000n),
        debtor: "business",
        asOf: day("2026-03-01"),
      }),
    ).toEqual({
      amount: eur(37_500n),
      description: "Collection costs (WIK) over EUR 2500.00",
    });
  });

  it("returns undefined while a consumer's notice runs", () => {
    expect(
      wikCollectionCostCharge({
        balance: eur(250_000n),
        debtor: "consumer",
        noticeReceivedOn: day("2026-03-01"),
        asOf: day("2026-03-02"),
      }),
    ).toBeUndefined();
  });

  it("puts the VAT into the charge when the creditor cannot deduct it", () => {
    expect(
      wikCollectionCostCharge({
        balance: eur(250_000n),
        debtor: "business",
        asOf: day("2026-03-01"),
        creditorDeductsVat: false,
        vatRateBps: 2100,
      })?.amount,
    ).toEqual(eur(45_375n));
  });
});
