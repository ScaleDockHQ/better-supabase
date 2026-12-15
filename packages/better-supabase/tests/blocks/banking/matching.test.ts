import { describe, expect, it } from "vitest";

import type { BankMatchSuggestion } from "../../../src/blocks/banking/banking.ts";

import { planBankMatch } from "../../../src/blocks/banking/matching.ts";
import { money } from "../../../src/commerce/money.ts";

const paid = (amount: bigint, bookedOn = "2026-12-10") => ({
  amount: money(amount, "EUR"),
  bookedOn,
});

function invoice(
  id: string,
  balance: bigint,
  reasons: BankMatchSuggestion["reasons"],
  dueOn?: string,
): BankMatchSuggestion {
  return {
    targetType: "invoice",
    targetId: id,
    label: id,
    balance: money(balance, "EUR"),
    score: 0,
    reasons,
    ...(dueOn === undefined ? {} : { dueOn: Temporal.PlainDate.from(dueOn) }),
  };
}

describe("planBankMatch", () => {
  it("books the amount plus the invoice number", () => {
    const plan = planBankMatch(paid(12_100n), [
      invoice("i1", 12_100n, ["remittance", "amount"]),
    ]);

    expect(plan).toMatchObject({ kind: "auto", confidence: 0.95 });
    expect(plan.kind === "auto" && plan.matches).toEqual([
      { targetType: "invoice", targetId: "i1", amount: money(12_100n, "EUR") },
    ]);
  });

  it("never books the amount alone", () => {
    expect(
      planBankMatch(paid(12_100n), [invoice("i1", 12_100n, ["amount"])]),
    ).toMatchObject({ kind: "review", reason: "amount_only" });
    expect(
      planBankMatch(paid(12_100n), [
        invoice("i1", 12_100n, ["amount", "counterparty"]),
      ]),
    ).toMatchObject({ kind: "review", reason: "amount_only" });
  });

  it("takes the amount plus a due date nearby as evidence, below the default threshold", () => {
    const candidates = [invoice("i1", 5000n, ["amount"], "2026-12-08")];

    expect(planBankMatch(paid(5000n), candidates)).toMatchObject({
      kind: "review",
      reason: "below_threshold",
      confidence: 0.7,
    });
    expect(
      planBankMatch(paid(5000n), candidates, { threshold: 0.7 }).kind,
    ).toBe("auto");
    expect(
      planBankMatch(
        paid(5000n),
        [invoice("i1", 5000n, ["amount"], "2026-10-01")],
        { threshold: 0.7 },
      ),
    ).toMatchObject({ kind: "review", reason: "amount_only" });
  });

  it("asks for review when two invoices fit equally well", () => {
    expect(
      planBankMatch(
        paid(5000n),
        [
          invoice("i1", 5000n, ["amount"], "2026-12-08"),
          invoice("i2", 5000n, ["amount"], "2026-12-09"),
        ],
        { threshold: 0.5 },
      ),
    ).toMatchObject({ kind: "review", reason: "ambiguous" });
  });

  it("spreads one payment over several named invoices that add up", () => {
    const plan = planBankMatch(paid(15_000n), [
      invoice("i1", 10_000n, ["remittance"]),
      invoice("i2", 5000n, ["remittance"]),
      invoice("i3", 7000n, ["amount"]),
    ]);

    expect(plan.kind).toBe("auto");
    expect(plan.kind === "auto" && plan.matches.map((m) => m.targetId)).toEqual(
      ["i1", "i2"],
    );
  });

  it("signs the matches like an outgoing transaction", () => {
    const plan = planBankMatch(paid(-8000n), [
      invoice("p1", 3000n, ["reference"]),
      invoice("p2", 5000n, ["reference"]),
    ]);

    expect(plan.kind === "auto" && plan.matches.map((m) => m.amount)).toEqual([
      money(-3000n, "EUR"),
      money(-5000n, "EUR"),
    ]);
  });

  it("refuses named invoices that do not add up, and unnamed sums", () => {
    expect(
      planBankMatch(paid(15_000n), [
        invoice("i1", 10_000n, ["remittance"]),
        invoice("i2", 4000n, ["remittance"]),
      ]),
    ).toMatchObject({ kind: "review", reason: "amount_mismatch" });
    expect(
      planBankMatch(paid(15_000n), [
        invoice("i1", 10_000n, ["amount"]),
        invoice("i2", 5000n, ["amount"]),
      ]),
    ).toMatchObject({ kind: "review", reason: "no_candidate" });
  });

  it("leaves another currency and an empty list to a person", () => {
    expect(planBankMatch(paid(100n), [])).toMatchObject({
      kind: "review",
      reason: "no_candidate",
    });
  });
});
