import { describe, expect, it } from "vitest";

import type {
  AutoPostingRule,
  ImportedTransaction,
} from "../../../src/blocks/accounting/auto-posting.ts";

import {
  planAutoPosting,
  summarizeImportReports,
} from "../../../src/blocks/accounting/auto-posting.ts";

const date = (text: string) => Temporal.PlainDate.from(text);

const transaction = (
  overrides: Partial<ImportedTransaction> = {},
): ImportedTransaction => ({
  id: "t1",
  bookedOn: date("2026-11-03"),
  amount: -4500n,
  currency: "EUR",
  counterpartyName: "Coolblue BV",
  counterpartyIban: "NL91ABNA0417164300",
  description: "Office chairs invoice 1234",
  ...overrides,
});

const rule = (overrides: Partial<AutoPostingRule> = {}): AutoPostingRule => ({
  id: "r1",
  name: "Office supplies",
  match: { counterpartyName: "coolblue" },
  accountId: "acc-office",
  ...overrides,
});

const SETUP = {
  journalId: "j-bank",
  bankAccountId: "acc-bank",
  currency: "EUR",
  accountIds: ["acc-bank", "acc-office", "acc-income"],
};

describe("planAutoPosting", () => {
  it("posts a payment out as credit bank and debit the rule's account", () => {
    const plan = planAutoPosting({
      ...SETUP,
      transactions: [transaction()],
      rules: [rule()],
    });

    expect(plan.skipped).toEqual([]);
    expect(plan.posted).toHaveLength(1);

    const posting = plan.posted[0];

    expect(posting?.ruleId).toBe("r1");
    expect(posting?.entry).toMatchObject({
      journalId: "j-bank",
      entryDate: date("2026-11-03"),
      sourceType: "bank_import",
      sourceId: "t1",
      reference: "t1",
    });
    expect(posting?.entry.lines).toEqual([
      {
        accountId: "acc-office",
        debit: 4500n,
        description: "Office chairs invoice 1234",
      },
      {
        accountId: "acc-bank",
        credit: 4500n,
        description: "Office chairs invoice 1234",
      },
    ]);
  });

  it("posts a receipt as debit bank and credit the rule's account", () => {
    const plan = planAutoPosting({
      ...SETUP,
      transactions: [transaction({ amount: 9000n })],
      rules: [rule({ accountId: "acc-income" })],
    });

    expect(plan.posted[0]?.entry.lines).toEqual([
      {
        accountId: "acc-bank",
        debit: 9000n,
        description: "Office chairs invoice 1234",
      },
      {
        accountId: "acc-income",
        credit: 9000n,
        description: "Office chairs invoice 1234",
      },
    ]);
  });

  describe("rule matching", () => {
    const plan = (match: AutoPostingRule["match"], tx = transaction()) =>
      planAutoPosting({
        ...SETUP,
        transactions: [tx],
        rules: [rule({ match })],
      });

    it("matches the description, the IBAN, the direction and an amount range", () => {
      expect(plan({ descriptionContains: ["chairs"] }).posted).toHaveLength(1);
      expect(
        plan({ descriptionContains: ["desks", "CHAIRS"] }).posted,
      ).toHaveLength(1);
      expect(
        plan({ counterpartyIban: "nl91 abna 0417 1643 00" }).posted,
      ).toHaveLength(1);
      expect(plan({ direction: "out" }).posted).toHaveLength(1);
      expect(plan({ direction: "in" }).posted).toHaveLength(0);
      expect(plan({ minAmount: 4000n, maxAmount: 5000n }).posted).toHaveLength(
        1,
      );
      expect(plan({ minAmount: 5000n }).posted).toHaveLength(0);
      expect(plan({ maxAmount: 4000n }).posted).toHaveLength(0);
    });

    it("needs every condition of the rule", () => {
      expect(
        plan({ counterpartyName: "coolblue", direction: "in" }).posted,
      ).toHaveLength(0);
    });

    it("never matches a rule without conditions", () => {
      const result = plan({});

      expect(result.posted).toEqual([]);
      expect(result.skipped[0]?.reason).toBe("NO_RULE_MATCHED");
    });
  });

  it("takes the rule with the higher priority", () => {
    const plan = planAutoPosting({
      ...SETUP,
      transactions: [transaction()],
      rules: [
        rule({ id: "low", accountId: "acc-income", priority: 1 }),
        rule({ id: "high", priority: 5 }),
      ],
    });

    expect(plan.posted[0]?.ruleId).toBe("high");
  });

  it("skips when two rules of the same priority name different accounts", () => {
    const plan = planAutoPosting({
      ...SETUP,
      transactions: [transaction()],
      rules: [rule({ id: "a" }), rule({ id: "b", accountId: "acc-income" })],
    });

    expect(plan.posted).toEqual([]);
    expect(plan.skipped[0]).toMatchObject({
      transactionId: "t1",
      reason: "AMBIGUOUS_RULES",
    });
    expect(plan.skipped[0]?.detail).toContain("a, b");
  });

  it("is not ambiguous when the rules agree on the account", () => {
    const plan = planAutoPosting({
      ...SETUP,
      transactions: [transaction()],
      rules: [rule({ id: "a" }), rule({ id: "b" })],
    });

    expect(plan.posted).toHaveLength(1);
  });

  describe("skip reasons", () => {
    const skip = (
      tx: Partial<ImportedTransaction>,
      extra: Record<string, unknown> = {},
      rules = [rule()],
    ) =>
      planAutoPosting({
        ...SETUP,
        transactions: [transaction(tx)],
        rules,
        ...extra,
      }).skipped[0]?.reason;

    it("skips what has no matching rule", () => {
      expect(skip({ counterpartyName: "Other" })).toBe("NO_RULE_MATCHED");
    });

    it("skips what is already booked", () => {
      expect(skip({}, { alreadyPosted: ["t1"] })).toBe("ALREADY_POSTED");
    });

    it("skips a zero amount before looking at rules", () => {
      expect(skip({ amount: 0n })).toBe("ZERO_AMOUNT");
    });

    it("skips another currency than the journal's", () => {
      expect(skip({ currency: "USD" })).toBe("CURRENCY_MISMATCH");
    });

    it("skips a date on or before the lock date", () => {
      expect(skip({}, { lockDate: date("2026-11-03") })).toBe("PERIOD_LOCKED");
      expect(skip({}, { lockDate: date("2026-11-02") })).toBeUndefined();
    });

    it("skips a date inside a closed period", () => {
      expect(
        skip(
          {},
          {
            closedPeriods: [
              { startsOn: date("2026-11-01"), endsOn: date("2026-11-30") },
            ],
          },
        ),
      ).toBe("PERIOD_CLOSED");
    });

    it("skips a rule whose account is missing from the chart", () => {
      expect(skip({}, {}, [rule({ accountId: "gone" })])).toBe(
        "RULE_ACCOUNT_MISSING",
      );
    });

    it("skips a rule that posts to the bank account itself", () => {
      expect(skip({}, {}, [rule({ accountId: "acc-bank" })])).toBe(
        "RULE_ACCOUNT_MISSING",
      );
    });

    it("skips an amount above the rule's limit for a person to look at", () => {
      expect(skip({}, {}, [rule({ maxAutoAmount: 4000n })])).toBe(
        "AMOUNT_ABOVE_RULE_LIMIT",
      );
      expect(skip({}, {}, [rule({ maxAutoAmount: 4500n })])).toBeUndefined();
    });
  });

  it("books the same transaction id once even when listed twice", () => {
    const plan = planAutoPosting({
      ...SETUP,
      transactions: [transaction(), transaction()],
      rules: [rule()],
    });

    expect(plan.posted).toHaveLength(1);
    expect(plan.skipped.map((item) => item.reason)).toEqual(["ALREADY_POSTED"]);
  });

  it("counts each reason", () => {
    const plan = planAutoPosting({
      ...SETUP,
      transactions: [
        transaction({ id: "a" }),
        transaction({ id: "b", counterpartyName: "Other" }),
        transaction({ id: "c", counterpartyName: "Other" }),
      ],
      rules: [rule()],
    });

    expect(plan.counts).toEqual({
      posted: 1,
      skipped: 2,
      reasons: { NO_RULE_MATCHED: 2 },
    });
  });
});

describe("summarizeImportReports", () => {
  const report = (
    reportDate: string,
    posted: number,
    reasons: Record<string, number>,
  ) => ({
    id: reportDate,
    reportDate: date(reportDate),
    source: "bank",
    posted: Array.from({ length: posted }, (_, index) => ({
      transactionId: `p${index}`,
      entryId: `e${index}`,
      ruleId: "r1",
    })),
    skipped: Object.entries(reasons).flatMap(([reason, count]) =>
      Array.from({ length: count }, (_, index) => ({
        transactionId: `${reason}-${index}`,
        reason,
      })),
    ),
  });

  it("adds the runs of a day into one report with counts per reason", () => {
    const summary = summarizeImportReports([
      report("2026-11-03", 2, { NO_RULE_MATCHED: 1 }),
      report("2026-11-03", 1, { NO_RULE_MATCHED: 2, PERIOD_LOCKED: 1 }),
      report("2026-11-04", 5, {}),
    ]);

    expect(summary.map((day) => day.reportDate.toString())).toEqual([
      "2026-11-04",
      "2026-11-03",
    ]);
    expect(summary[1]).toMatchObject({
      runs: 2,
      posted: 3,
      skipped: 4,
      reasons: { NO_RULE_MATCHED: 3, PERIOD_LOCKED: 1 },
    });
  });
});
