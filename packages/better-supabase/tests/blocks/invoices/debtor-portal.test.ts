import { describe, expect, it } from "vitest";

import {
  arrangementProgress,
  debtorDunningPause,
  decideArrangement,
  openDispute,
  payNowInput,
  proposePaymentArrangement,
  resolveDispute,
} from "../../../src/blocks/invoices/debtor-portal.ts";
import { money } from "../../../src/commerce/money.ts";

const propose = () =>
  proposePaymentArrangement({
    invoiceIds: ["a"],
    balance: money(10_000n, "EUR"),
    instalments: 3,
    firstDueOn: "2026-04-01",
    today: "2026-03-20",
  });

describe("payment arrangements", () => {
  it("splits the balance and starts proposed", () => {
    const plan = propose();

    expect(plan.status).toBe("proposed");
    expect(plan.instalments.map((i) => i.amount.amount)).toEqual([
      3334n,
      3333n,
      3333n,
    ]);
    expect(plan.instalments.map((i) => i.dueOn.toString())).toEqual([
      "2026-04-01",
      "2026-05-01",
      "2026-06-01",
    ]);
  });

  it("refuses bad proposals", () => {
    const input = {
      invoiceIds: ["a"],
      balance: money(10_000n, "EUR"),
      instalments: 3,
      firstDueOn: "2026-04-01",
      today: "2026-03-20",
    };

    expect(() =>
      proposePaymentArrangement({ ...input, instalments: 1 }),
    ).toThrow(RangeError);
    expect(() =>
      proposePaymentArrangement({ ...input, instalments: 13 }),
    ).toThrow(RangeError);
    expect(() =>
      proposePaymentArrangement({ ...input, firstDueOn: "2026-03-01" }),
    ).toThrow(RangeError);
    expect(() =>
      proposePaymentArrangement({ ...input, firstDueOn: "2026-09-01" }),
    ).toThrow(RangeError);
    expect(() =>
      proposePaymentArrangement({ ...input, invoiceIds: [] }),
    ).toThrow(RangeError);
  });

  it("decides once and tracks progress", () => {
    const accepted = decideArrangement(
      propose(),
      "accept",
      "staff-1",
      "2026-03-21",
    );

    expect(accepted.status).toBe("accepted");
    expect(() =>
      decideArrangement(accepted, "reject", "s", "2026-03-22"),
    ).toThrow(RangeError);
    expect(arrangementProgress(accepted, money(0n, "EUR"), "2026-04-03")).toBe(
      "accepted",
    );
    expect(arrangementProgress(accepted, money(0n, "EUR"), "2026-04-07")).toBe(
      "defaulted",
    );
    expect(
      arrangementProgress(accepted, money(3334n, "EUR"), "2026-04-07"),
    ).toBe("accepted");
    expect(
      arrangementProgress(accepted, money(10_000n, "EUR"), "2026-04-07"),
    ).toBe("completed");
  });
});

describe("disputes and the dunning pause", () => {
  it("blocks reminders until staff decide", () => {
    const arrangement = propose();

    const dispute = openDispute({
      invoiceId: "b",
      reason: "not_received",
      openedOn: "2026-03-20",
    });

    expect(debtorDunningPause("a", { arrangements: [arrangement] })).toEqual({
      reason: "payment_plan",
    });
    expect(debtorDunningPause("b", { disputes: [dispute] })).toEqual({
      reason: "dispute",
    });
    expect(
      debtorDunningPause("c", {
        arrangements: [arrangement],
        disputes: [dispute],
      }),
    ).toBeUndefined();

    const rejected = decideArrangement(
      arrangement,
      "reject",
      "s",
      "2026-03-21",
    );

    expect(
      debtorDunningPause("a", { arrangements: [rejected] }),
    ).toBeUndefined();
    expect(
      debtorDunningPause("b", {
        disputes: [resolveDispute(dispute, "rejected", "2026-03-22")],
      }),
    ).toBeUndefined();
  });

  it("needs a text for another reason and closes only once", () => {
    expect(() =>
      openDispute({ invoiceId: "a", reason: "other", openedOn: "2026-03-20" }),
    ).toThrow(RangeError);

    const dispute = resolveDispute(
      openDispute({
        invoiceId: "a",
        reason: "already_paid",
        openedOn: "2026-03-20",
      }),
      "upheld",
      "2026-03-21",
    );

    expect(() => resolveDispute(dispute, "rejected", "2026-03-22")).toThrow(
      RangeError,
    );
  });
});

describe("payNowInput", () => {
  it("pays the open balance by default with a stable key", () => {
    const item = { invoiceId: "a", balance: money(5000n, "EUR") };
    const first = payNowInput(item, { returnUrl: "https://x.test/done" });

    expect(first.payable).toEqual({ type: "invoice", id: "a" });
    expect(first.amount).toEqual(money(5000n, "EUR"));
    expect(payNowInput(item).idempotencyKey).toBe(first.idempotencyKey);
    expect(
      payNowInput({ ...item, balance: money(4000n, "EUR") }).idempotencyKey,
    ).not.toBe(first.idempotencyKey);
  });

  it("refuses nothing open, too much and another currency", () => {
    const item = { invoiceId: "a", balance: money(5000n, "EUR") };

    expect(() => payNowInput({ ...item, balance: money(0n, "EUR") })).toThrow(
      RangeError,
    );
    expect(() => payNowInput(item, { amount: money(5001n, "EUR") })).toThrow(
      RangeError,
    );
    expect(() => payNowInput(item, { amount: money(100n, "USD") })).toThrow(
      RangeError,
    );
    expect(
      payNowInput(item, { amount: money(100n, "EUR") }).amount.amount,
    ).toBe(100n);
  });
});
