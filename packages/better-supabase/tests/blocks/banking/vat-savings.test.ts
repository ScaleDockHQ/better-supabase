import { describe, expect, it } from "vitest";

import { sepaCreditTransferXml } from "../../../src/blocks/banking/sepa.ts";
import {
  planVatSavings,
  vatSavingsAmount,
} from "../../../src/blocks/banking/vat-savings.ts";
import { money } from "../../../src/commerce/money.ts";

const receipts = [
  { id: "t1", amount: money(12_100n, "EUR") },
  { id: "t2", amount: money(-5000n, "EUR") },
  { id: "t3", amount: money(1999n, "EUR") },
  { id: "t4", amount: money(10_000n, "USD") },
  { id: "t5", amount: money(2n, "EUR") },
];

describe("the VAT savings pot", () => {
  it("rounds half up to the cent", () => {
    expect(vatSavingsAmount(money(1999n, "EUR"), 21)).toEqual(
      money(420n, "EUR"),
    );
    expect(vatSavingsAmount(money(5n, "EUR"), 10)).toEqual(money(1n, "EUR"));
    expect(() => vatSavingsAmount(money(5n, "EUR"), 0)).toThrow(RangeError);
    expect(() => vatSavingsAmount(money(5n, "EUR"), 101)).toThrow(RangeError);
  });

  it("holds a share of each receipt on a ledger account, once per transaction", () => {
    const plan = planVatSavings(
      receipts,
      { percentage: 21, target: { kind: "hold", ledgerAccountId: "acc-1" } },
      new Set(["t3"]),
    );

    expect(plan.entries.map((entry) => entry.transactionId)).toEqual(["t1"]);
    expect(plan.entries[0]).toMatchObject({
      key: "vat-savings:t1",
      amount: money(2541n, "EUR"),
      action: {
        kind: "hold",
        ledgerAccountId: "acc-1",
        amount: 2541n,
        referenceType: "bank_transaction",
        referenceId: "t1",
      },
    });
    expect(plan.total).toEqual(money(2541n, "EUR"));
    expect(plan.transfers).toEqual([]);
  });

  it("marks transfers to a savings account that the SEPA writer takes", () => {
    const plan = planVatSavings(receipts, {
      percentage: 21,
      target: { kind: "transfer", savingsIban: "NL02ABNA0123456789" },
    });

    expect(plan.transfers).toHaveLength(2);

    const xml = sepaCreditTransferXml({
      messageId: "VAT-1",
      createdAt: "2026-12-13T10:00:00Z",
      executionOn: "2026-12-14",
      debtorName: "Acme B.V.",
      debtorIban: "NL91ABNA0417164300",
      transfers: plan.transfers,
    });

    expect(xml).toContain("NL02ABNA0123456789");
  });

  it("refuses a transfer in another currency", () => {
    expect(() =>
      planVatSavings([], {
        percentage: 21,
        currency: "USD",
        target: { kind: "transfer", savingsIban: "NL02ABNA0123456789" },
      }),
    ).toThrow(RangeError);
  });
});
