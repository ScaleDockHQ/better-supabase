import { describe, expect, it } from "vitest";

import type {
  ControlAccount,
  ControlSnapshot,
} from "../../../src/blocks/accounting/controls.ts";

import { runControls } from "../../../src/blocks/accounting/controls.ts";

const date = (text: string) => Temporal.PlainDate.from(text);

const account = (overrides: Partial<ControlAccount> = {}): ControlAccount => ({
  id: "a1",
  code: "1100",
  name: "Bank",
  type: "asset",
  normalSide: "debit",
  roles: [],
  active: true,
  used: true,
  balance: 0n,
  ...overrides,
});

const snapshot = (
  overrides: Partial<ControlSnapshot> = {},
): ControlSnapshot => ({
  since: date("2026-10-01"),
  until: date("2026-12-31"),
  accounts: [],
  unbalancedEntries: [],
  lateEntries: [],
  draftEntries: 0,
  ...overrides,
});

const codes = (result: ReturnType<typeof runControls>) =>
  result.findings.map((finding) => finding.code);

describe("runControls", () => {
  it("passes a clean snapshot", () => {
    const result = runControls({
      scope: "vat_return",
      snapshot: snapshot({
        accounts: [account({ rgsCode: "BLimBan", balance: 5000n })],
      }),
    });

    expect(result.findings).toEqual([]);
    expect(result.passed).toBe(true);
    expect(result.errors).toBe(0);
  });

  describe("unmapped accounts", () => {
    const accounts = [
      account({ id: "a1", code: "1100", roles: ["bank"] }),
      account({
        id: "a2",
        code: "4000",
        type: "expense",
        name: "Costs",
        roles: ["expense"],
        normalSide: "debit",
      }),
      account({ id: "a3", code: "9999", name: "Unused", used: false }),
      account({ id: "a4", code: "9998", name: "Archived", active: false }),
      account({ id: "a5", code: "1000", name: "Mapped", rgsCode: "BLimKas" }),
    ];

    it("warns for a VAT return and offers the suggested code as the fix", () => {
      const result = runControls({
        scope: "vat_return",
        snapshot: snapshot({ accounts }),
      });

      const unmapped = result.findings.filter(
        (item) => item.code === "ACCOUNTING_ACCOUNT_UNMAPPED",
      );

      expect(unmapped.map((item) => item.subject?.id)).toEqual(["a1", "a2"]);
      expect(unmapped.every((item) => item.severity === "warning")).toBe(true);
      expect(unmapped[0]?.fix).toEqual({
        action: "map_account_to_rgs",
        accountId: "a1",
        suggestedCode: "BLimBan",
      });
      expect(result.passed).toBe(true);
    });

    it("is an error at year end", () => {
      const result = runControls({
        scope: "year_end",
        snapshot: snapshot({ accounts }),
      });

      expect(
        result.findings
          .filter((item) => item.code === "ACCOUNTING_ACCOUNT_UNMAPPED")
          .every((item) => item.severity === "error"),
      ).toBe(true);
      expect(result.passed).toBe(false);
    });
  });

  it("flags a code on the wrong side of the statements", () => {
    const result = runControls({
      scope: "year_end",
      snapshot: snapshot({
        accounts: [
          account({ id: "a1", rgsCode: "WOmz" }),
          account({
            id: "a2",
            type: "income",
            normalSide: "credit",
            rgsCode: "BLimBan",
          }),
          account({ id: "a3", rgsCode: "BLimBan" }),
        ],
      }),
    });

    expect(
      result.findings
        .filter((item) => item.code === "ACCOUNTING_RGS_SIDE_MISMATCH")
        .map((item) => item.subject?.id),
    ).toEqual(["a1", "a2"]);
  });

  it("is an error when a suspense account is not zero", () => {
    const result = runControls({
      scope: "vat_return",
      snapshot: snapshot({
        accounts: [
          account({
            id: "s1",
            code: "1900",
            name: "Suspense",
            roles: ["suspense"],
            balance: -2500n,
            rgsCode: "BLim",
          }),
          account({
            id: "s2",
            code: "1901",
            name: "Empty",
            roles: ["suspense"],
            balance: 0n,
            rgsCode: "BLim",
          }),
        ],
      }),
    });

    expect(codes(result)).toEqual(["ACCOUNTING_SUSPENSE_NOT_ZERO"]);
    expect(result.findings[0]).toMatchObject({
      severity: "error",
      amount: -2500n,
      subject: { type: "account", id: "s1" },
      fix: { action: "clear_suspense", accountId: "s1" },
    });
  });

  describe("VAT reconciliation", () => {
    const vat = (reportNetTax: bigint, ledgerNetTax: bigint) =>
      runControls({
        scope: "vat_return",
        snapshot: snapshot({ vat: { reportNetTax, ledgerNetTax } }),
      });

    it("passes when the VAT accounts move as the return says", () => {
      expect(vat(21_000n, 21_000n).findings).toEqual([]);
    });

    it("is an error with the difference when they do not", () => {
      const result = vat(21_000n, 20_000n);

      expect(result.findings[0]).toMatchObject({
        code: "ACCOUNTING_VAT_NOT_RECONCILED",
        severity: "error",
        amount: -1000n,
        fix: { action: "review_vat_postings", difference: -1000n },
      });
    });

    it("tolerates a difference up to the tolerance", () => {
      const result = runControls({
        scope: "vat_return",
        tolerance: 100n,
        snapshot: snapshot({
          vat: { reportNetTax: 21_000n, ledgerNetTax: 20_950n },
        }),
      });

      expect(result.findings).toEqual([]);
    });
  });

  it("warns about a negative bank balance and leaves other negative assets alone", () => {
    const result = runControls({
      scope: "vat_return",
      snapshot: snapshot({
        accounts: [
          account({
            id: "b1",
            roles: ["bank"],
            balance: -100n,
            rgsCode: "BLimBan",
          }),
          account({
            id: "b2",
            subtype: "bank",
            balance: -1n,
            rgsCode: "BLimBan",
          }),
          account({
            id: "b3",
            subtype: "cash",
            balance: -5n,
            rgsCode: "BLimKas",
          }),
          account({
            id: "r1",
            roles: ["receivable"],
            balance: -9n,
            rgsCode: "BVorDeb",
          }),
          account({
            id: "b4",
            roles: ["bank"],
            balance: 100n,
            rgsCode: "BLimBan",
          }),
        ],
      }),
    });

    expect(
      result.findings.map((item) => [
        item.code,
        item.severity,
        item.subject?.id,
      ]),
    ).toEqual([
      ["ACCOUNTING_BANK_NEGATIVE", "warning", "b1"],
      ["ACCOUNTING_BANK_NEGATIVE", "warning", "b2"],
      ["ACCOUNTING_BANK_NEGATIVE", "warning", "b3"],
    ]);
    expect(result.passed).toBe(true);
  });

  it("is an error for an unbalanced entry and names it in the fix", () => {
    const result = runControls({
      scope: "year_end",
      snapshot: snapshot({
        unbalancedEntries: [
          {
            id: "e1",
            number: "MEM-2026-00001",
            entryDate: date("2026-11-02"),
            status: "draft",
            debit: 1000n,
            credit: 900n,
          },
        ],
      }),
    });

    expect(result.findings[0]).toMatchObject({
      code: "ACCOUNTING_JOURNAL_UNBALANCED",
      severity: "error",
      amount: 100n,
      fix: { action: "correct_entry", entryId: "e1" },
    });
  });

  it("is an error for a posting that came after its period closed", () => {
    const result = runControls({
      scope: "vat_return",
      snapshot: snapshot({
        lateEntries: [
          {
            id: "e2",
            number: "IK-2026-00004",
            entryDate: date("2026-09-30"),
            postedAt: Temporal.Instant.from("2026-10-20T09:00:00Z"),
            periodId: "p9",
            closedAt: Temporal.Instant.from("2026-10-10T09:00:00Z"),
          },
        ],
      }),
    });

    expect(result.findings[0]).toMatchObject({
      code: "ACCOUNTING_POSTING_IN_CLOSED_PERIOD",
      severity: "error",
      subject: { type: "entry", id: "e2" },
      fix: { action: "reopen_period", periodId: "p9" },
    });
  });

  it("counts draft entries as a warning for a VAT return and an error at year end", () => {
    const drafts = snapshot({ draftEntries: 3 });

    expect(
      runControls({ scope: "vat_return", snapshot: drafts }).findings[0],
    ).toMatchObject({
      code: "ACCOUNTING_DRAFT_ENTRIES",
      severity: "warning",
      amount: 3n,
      fix: { action: "post_or_delete_drafts", count: 3 },
    });
    expect(
      runControls({ scope: "year_end", snapshot: drafts }).findings[0]
        ?.severity,
    ).toBe("error");
  });

  it("lists errors before warnings and counts both", () => {
    const result = runControls({
      scope: "vat_return",
      snapshot: snapshot({
        accounts: [account({ id: "a1", roles: ["bank"], balance: -1n })],
        draftEntries: 1,
        unbalancedEntries: [
          {
            id: "e1",
            entryDate: date("2026-11-02"),
            status: "draft",
            debit: 2n,
            credit: 1n,
          },
        ],
      }),
    });

    expect(result.findings.map((item) => item.severity)).toEqual([
      "error",
      "warning",
      "warning",
      "warning",
    ]);
    expect(result.errors).toBe(1);
    expect(result.warnings).toBe(3);
    expect(result.passed).toBe(false);
  });
});
