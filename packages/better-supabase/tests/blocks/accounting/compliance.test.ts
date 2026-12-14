import { describe, expect, it } from "vitest";

import { createAccounting } from "../../../src/blocks/accounting/index.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-11-03T10:00:00Z";
const DAY = Temporal.PlainDate.from("2026-11-03");

const SETTINGS = {
  organizationId: "org-1",
  functionalCurrency: "EUR",
  fiscalYearStartMonth: 1,
  lockDate: "2026-09-30",
  createdAt: AT,
  updatedAt: AT,
};

const account = (id: string) => ({
  id,
  organizationId: "org-1",
  code: id,
  name: id,
  type: "expense",
  reconcilable: false,
  normalSide: "debit",
  level: 1,
  active: true,
  roles: [],
  createdAt: AT,
  updatedAt: AT,
});

const JOURNAL = {
  id: "j-bank",
  organizationId: "org-1",
  code: "BNK",
  name: "Bank",
  type: "bank",
  currency: "EUR",
  createdAt: AT,
  updatedAt: AT,
};

const ENTRY = (id: string) => ({
  id,
  organizationId: "org-1",
  journalId: "j-bank",
  entryDate: "2026-11-03",
  status: "draft",
  total: "4500",
  createdAt: AT,
  updatedAt: AT,
});

const TX = (id: string, name: string) => ({
  id,
  bookedOn: DAY,
  amount: -4500n,
  currency: "EUR",
  counterpartyName: name,
});

const RULE = {
  id: "r1",
  name: "Office",
  match: { counterpartyName: "coolblue" },
  accountId: "acc-office",
};

describe("accounting RGS mapping", () => {
  const MAPPING = {
    organizationId: "org-1",
    accountId: "a1",
    accountCode: "1000",
    accountName: "Bank",
    rgsCode: "BLimBan",
    createdAt: AT,
    updatedAt: AT,
  };

  it("saves mappings in one call and decodes the result", async () => {
    const transport = fieldsTransport({
      set_accounting_rgs_mappings: () => [MAPPING],
      list_accounting_rgs_mappings: () => [MAPPING],
    });

    const books = createAccounting({ transport });

    const saved = await books
      .saveRgsMappings({
        organizationId: "org-1",
        mappings: [
          { accountCode: "1000", rgsCode: "BLimBan" },
          { accountId: "a9", rgsCode: null },
        ],
      })
      .orThrow();

    const listed = await books.rgsMappings("org-1").orThrow();

    expect(saved[0]?.rgsCode).toBe("BLimBan");
    expect(listed).toHaveLength(1);
    expect(transport.calls[0]?.[1]).toEqual({
      tenant: "org-1",
      mappings: [
        { accountCode: "1000", rgsCode: "BLimBan" },
        { accountId: "a9", rgsCode: null },
      ],
    });
  });
});

describe("accounting controls", () => {
  it("reads the snapshot and runs the rules over it", async () => {
    const transport = fieldsTransport({
      accounting_control_snapshot: () => ({
        organizationId: "org-1",
        since: "2026-10-01",
        until: "2026-12-31",
        accounts: [
          {
            id: "s1",
            code: "1900",
            name: "Suspense",
            type: "asset",
            subtype: "current_asset",
            normalSide: "debit",
            roles: ["suspense"],
            rgsCode: null,
            active: true,
            used: true,
            balance: "-250",
          },
        ],
        unbalancedEntries: [
          {
            id: "e1",
            number: null,
            entryDate: "2026-11-02",
            status: "draft",
            debit: "10",
            credit: "5",
          },
        ],
        lateEntries: [
          {
            id: "e2",
            number: "GEN-1",
            entryDate: "2026-09-30",
            postedAt: "2026-10-20T09:00:00+00:00",
            periodId: "p1",
            closedAt: "2026-10-10T09:00:00+00:00",
          },
        ],
        draftEntries: 2,
        vat: { reportNetTax: "2100", ledgerNetTax: "2000" },
      }),
    });

    const result = await createAccounting({ transport })
      .controls({
        organizationId: "org-1",
        scope: "vat_return",
        since: Temporal.PlainDate.from("2026-10-01"),
        until: Temporal.PlainDate.from("2026-12-31"),
      })
      .orThrow();

    expect(result.findings.map((item) => item.code)).toEqual([
      "ACCOUNTING_SUSPENSE_NOT_ZERO",
      "ACCOUNTING_VAT_NOT_RECONCILED",
      "ACCOUNTING_JOURNAL_UNBALANCED",
      "ACCOUNTING_POSTING_IN_CLOSED_PERIOD",
      "ACCOUNTING_ACCOUNT_UNMAPPED",
      "ACCOUNTING_DRAFT_ENTRIES",
    ]);
    expect(result.passed).toBe(false);
    expect(transport.calls[0]).toEqual([
      "accounting_control_snapshot",
      { tenant: "org-1", since: "2026-10-01", until: "2026-12-31" },
    ]);
  });
});

describe("accounting auto-posting", () => {
  const base = {
    settings: () => SETTINGS,
    list_accounting_journals: () => [JOURNAL],
    list_accounting_periods: () => [],
    page_accounting_accounts: () => ({
      items: [account("acc-bank"), account("acc-office")],
      hasMore: false,
    }),
    accounting_imported_sources: () => [],
    save_accounting_import_report: (args: Record<string, unknown>) => ({
      id: "rep-1",
      organizationId: "org-1",
      reportDate: args["report_date"],
      source: args["source"],
      posted: args["posted"],
      skipped: args["skipped"],
      createdAt: AT,
    }),
  };

  const input = {
    organizationId: "org-1",
    journalId: "j-bank",
    bankAccountId: "acc-bank",
    reportDate: DAY,
    rules: [RULE],
  };

  it("posts matching transactions, skips the rest and saves the report", async () => {
    const transport = fieldsTransport({
      ...base,
      get_accounting_settings: () => SETTINGS,
      upsert_accounting_entry: () => ENTRY("e1"),
      post_accounting_entry: () => ({ ...ENTRY("e1"), status: "posted" }),
    });

    const run = await createAccounting({ transport })
      .runAutoPosting({
        ...input,
        transactions: [
          TX("t1", "Coolblue"),
          TX("t2", "Unknown"),
          TX("t3", "Coolblue"),
        ],
      })
      .orThrow();

    expect(run.counts).toMatchObject({
      posted: 2,
      skipped: 1,
      reasons: { NO_RULE_MATCHED: 1 },
    });
    expect(run.posted.map((item) => item.transactionId)).toEqual(["t1", "t3"]);
    expect(run.report?.id).toBe("rep-1");

    const saved = transport.calls.find(
      ([fn]) => fn === "save_accounting_import_report",
    );

    expect(saved?.[1]).toMatchObject({
      tenant: "org-1",
      report_date: "2026-11-03",
      source: "bank",
    });
    expect(
      transport.calls.filter(([fn]) => fn === "post_accounting_entry"),
    ).toHaveLength(2);
  });

  it("skips what already has an entry and what falls on or before the lock date", async () => {
    const transport = fieldsTransport({
      ...base,
      get_accounting_settings: () => SETTINGS,
      accounting_imported_sources: () => ["t1"],
      upsert_accounting_entry: () => ENTRY("e9"),
      post_accounting_entry: () => ENTRY("e9"),
    });

    const run = await createAccounting({ transport })
      .runAutoPosting({
        ...input,
        transactions: [
          TX("t1", "Coolblue"),
          {
            ...TX("t2", "Coolblue"),
            bookedOn: Temporal.PlainDate.from("2026-09-30"),
          },
        ],
      })
      .orThrow();

    expect(run.posted).toEqual([]);
    expect(run.skipped.map((item) => item.reason)).toEqual([
      "ALREADY_POSTED",
      "PERIOD_LOCKED",
    ]);
  });

  it("skips an entry that fails to post and carries on", async () => {
    let posts = 0;

    const transport = fieldsTransport({
      ...base,
      get_accounting_settings: () => SETTINGS,
      upsert_accounting_entry: () => {
        posts += 1;

        return ENTRY(`e${posts}`);
      },
      post_accounting_entry: () => {
        if (posts === 1) {
          throw new Error("period is closed");
        }

        return ENTRY("e2");
      },
    });

    const run = await createAccounting({ transport })
      .runAutoPosting({
        ...input,
        transactions: [TX("t1", "Coolblue"), TX("t2", "Coolblue")],
      })
      .orThrow();

    expect(run.posted.map((item) => item.transactionId)).toEqual(["t2"]);
    expect(run.skipped[0]).toMatchObject({
      transactionId: "t1",
      reason: "POSTING_FAILED",
    });
    expect(run.skipped[0]?.detail).toContain("period is closed");
  });

  it("saves no report for a run without transactions", async () => {
    const transport = fieldsTransport({
      ...base,
      get_accounting_settings: () => SETTINGS,
    });

    const run = await createAccounting({ transport })
      .runAutoPosting({ ...input, transactions: [] })
      .orThrow();

    expect(run.report).toBeUndefined();
    expect(
      transport.calls.some(([fn]) => fn === "save_accounting_import_report"),
    ).toBe(false);
  });

  it("lists reports and adds them up per day", async () => {
    const report = (id: string, reportDate: string) => ({
      id,
      organizationId: "org-1",
      reportDate,
      source: "bank",
      posted: [{ transactionId: "t1", entryId: "e1", ruleId: "r1" }],
      skipped: [
        { transactionId: "t2", reason: "NO_RULE_MATCHED", detail: null },
      ],
      createdAt: AT,
    });

    const transport = fieldsTransport({
      list_accounting_import_reports: () => [
        report("a", "2026-11-03"),
        report("b", "2026-11-03"),
      ],
    });

    const books = createAccounting({ transport });

    const daily = await books
      .dailyImportReports({ organizationId: "org-1" })
      .orThrow();

    const rows = await books
      .importReports({ organizationId: "org-1", since: DAY })
      .orThrow();

    expect(daily).toHaveLength(1);
    expect(daily[0]).toMatchObject({
      runs: 2,
      posted: 2,
      skipped: 2,
      reasons: { NO_RULE_MATCHED: 2 },
    });
    expect(rows[0]?.skipped[0]).toEqual({
      transactionId: "t2",
      reason: "NO_RULE_MATCHED",
    });
    expect(transport.calls.at(-1)?.[1]).toMatchObject({
      since: "2026-11-03",
      until: null,
    });
  });
});
