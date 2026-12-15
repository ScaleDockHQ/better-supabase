import "temporal-polyfill/global";
import { money } from "better-supabase/commerce";
import { describe, expect, it } from "vitest";

import { booksItself, vatPot } from "../src/bank-matching.ts";

const transaction = {
  id: "t1",
  amount: money(12_100n, "EUR"),
  bookedOn: Temporal.PlainDate.from("2026-12-10"),
};

describe("bank matching", () => {
  it("books on the invoice number and the amount, not on the amount alone", () => {
    const suggestion = {
      targetType: "invoice" as const,
      targetId: "i1",
      label: "INV-1",
      balance: money(12_100n, "EUR"),
      score: 110,
    };

    expect(
      booksItself(transaction as never, [
        { ...suggestion, reasons: ["remittance", "amount"] },
      ]),
    ).toBe(true);
    expect(
      booksItself(transaction as never, [
        { ...suggestion, reasons: ["amount"] },
      ]),
    ).toBe(false);
  });

  it("holds 21% of a receipt", () => {
    expect(vatPot([transaction as never], "acc").total).toEqual(
      money(2541n, "EUR"),
    );
  });
});
