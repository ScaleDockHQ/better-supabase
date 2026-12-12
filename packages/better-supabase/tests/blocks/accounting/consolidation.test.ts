import { describe, expect, it } from "vitest";

import { createAccounting } from "../../../src/blocks/accounting/index.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-10-22T10:00:00Z";

const SETTINGS = {
  organizationId: "org-1",
  presentationCurrency: "EUR",
  translationAccountId: "a9",
  rateTypes: { income: "average", asset: "closing" },
  updatedAt: AT,
};

const ENTITY = {
  id: "e1",
  organizationId: "org-1",
  code: "B",
  name: "Beta Ltd",
  currency: "GBP",
  legalEntityId: "le1",
  createdAt: AT,
};

const ACCOUNTS = {
  organizationId: "org-1",
  entity: "A",
  counterparty: null,
  dueFromAccountId: "a1",
  dueToAccountId: "a2",
};

const LINK = {
  linkId: "l1",
  fromEntity: "A",
  toEntity: "B",
  fromEntryId: "n1",
  toEntryId: "n2",
  amount: "10000",
  currency: "GBP",
};

const RATE = {
  base: "GBP",
  quote: "EUR",
  asOf: "2026-03-31",
  rateType: "average",
  rate: "1.2",
};

const REPORT = {
  groupCode: "group",
  presentationCurrency: "EUR",
  since: "2026-01-01",
  until: "2026-03-31",
  skippedLines: 1,
  lines: [
    {
      entity: "B",
      currency: "GBP",
      accountId: "a5",
      code: "5910",
      name: "Expense",
      type: "expense",
      affiliate: "A",
      rateType: "average",
      rate: "1.2",
      local: "10000",
      translated: "12000",
    },
  ],
  eliminated: [
    {
      entity: "B",
      affiliate: "A",
      accountId: "a5",
      code: "5910",
      name: "Expense",
      type: "expense",
      translated: "12000",
    },
  ],
  pairs: [{ entities: ["A", "B"], residual: "-500" }],
  consolidated: [
    {
      accountId: "a6",
      code: "6000",
      name: "Rent",
      type: "expense",
      amount: "3000",
    },
  ],
  translationDifference: {
    accountId: "a9",
    amount: "500",
    entities: [{ entity: "B", amount: "500" }],
  },
  eliminationResidual: "-500",
  translationAccountAmount: "0",
};

describe("accounting consolidation", () => {
  it("sets up consolidation and reads the settings back", async () => {
    const transport = fieldsTransport({
      setup_accounting_consolidation: () => SETTINGS,
      get_accounting_consolidation: () => null,
    });

    const accounting = createAccounting({ transport });

    const set = await accounting.setupConsolidation({
      organizationId: "org-1",
      presentationCurrency: "EUR",
      translationAccountId: "a9",
    });

    const none = await accounting.consolidationSettings("org-1");

    expect(set.ok && set.data.rateTypes["income"]).toBe("average");
    expect(set.ok && set.data.translationAccountId).toBe("a9");
    expect(none.ok && none.data).toBeUndefined();
    expect(transport.calls[0]?.[1]).toMatchObject({
      tenant: "org-1",
      presentation_currency: "EUR",
      rate_types: null,
    });
  });

  it("saves entities and their inter-entity accounts", async () => {
    const transport = fieldsTransport({
      upsert_accounting_entity: () => ENTITY,
      list_accounting_entities: () => [ENTITY],
      set_accounting_interentity_accounts: () => ACCOUNTS,
      list_accounting_interentity_accounts: () => [ACCOUNTS],
    });

    const accounting = createAccounting({ transport });

    const entity = await accounting.saveEntity({
      organizationId: "org-1",
      code: "B",
      name: "Beta Ltd",
      currency: "GBP",
    });

    const entities = await accounting.entities("org-1");

    const accounts = await accounting.setInterentityAccounts({
      organizationId: "org-1",
      entity: "A",
      dueFromAccountId: "a1",
      dueToAccountId: "a2",
    });

    const listed = await accounting.interentityAccounts("org-1");

    expect(entity.ok && entity.data.legalEntityId).toBe("le1");
    expect(entities.ok && entities.data).toHaveLength(1);
    expect(accounts.ok && accounts.data.counterparty).toBeUndefined();
    expect(listed.ok && listed.data[0]?.dueToAccountId).toBe("a2");
    expect(transport.calls[0]?.[1]).toMatchObject({ legal_entity_id: null });
  });

  it("posts an intercompany charge and lists the links", async () => {
    const transport = fieldsTransport({
      post_interentity: () => LINK,
      list_accounting_interentity_links: () => [LINK],
    });

    const accounting = createAccounting({ transport });

    const posted = await accounting.postInterentity({
      organizationId: "org-1",
      journalId: "j1",
      entryDate: Temporal.PlainDate.from("2026-03-15"),
      fromEntity: "A",
      toEntity: "B",
      amount: 10_000n,
      currency: "GBP",
      fromAccountId: "a4",
      toAccountId: "a5",
    });

    const links = await accounting.interentityLinks({
      organizationId: "org-1",
      entity: "B",
    });

    expect(posted.ok && posted.data.amount).toBe(10_000n);
    expect(links.ok && links.data[0]?.id).toBe("l1");
    expect(transport.calls[0]?.[1]).toMatchObject({
      amount: "10000",
      entry_date: "2026-03-15",
      memo: null,
    });
  });

  it("stores rates and groups", async () => {
    const transport = fieldsTransport({
      set_accounting_consolidation_rate: () => RATE,
      list_accounting_consolidation_rates: () => [RATE],
      upsert_accounting_consolidation_group: () => ({
        id: "g1",
        code: "group",
        name: "Group",
        members: ["A", "B"],
      }),
      list_accounting_consolidation_groups: () => [],
    });

    const accounting = createAccounting({ transport });

    const rate = await accounting.setConsolidationRate({
      organizationId: "org-1",
      base: "GBP",
      quote: "EUR",
      asOf: Temporal.PlainDate.from("2026-03-31"),
      rateType: "average",
      rate: "1.2",
    });

    const rates = await accounting.consolidationRates({
      organizationId: "org-1",
      since: Temporal.PlainDate.from("2026-01-01"),
    });

    const group = await accounting.saveConsolidationGroup({
      organizationId: "org-1",
      code: "group",
      name: "Group",
      members: ["A", "B"],
    });

    const groups = await accounting.consolidationGroups("org-1");

    expect(rate.ok && rate.data.rateType).toBe("average");
    expect(rates.ok && rates.data).toHaveLength(1);
    expect(group.ok && group.data.members).toEqual(["A", "B"]);
    expect(groups.ok && groups.data).toEqual([]);
  });

  it("decodes the consolidated report", async () => {
    const transport = fieldsTransport({ consolidate_accounting: () => REPORT });

    const result = await createAccounting({ transport }).consolidate({
      organizationId: "org-1",
      groupCode: "group",
      until: Temporal.PlainDate.from("2026-03-31"),
    });

    expect(result.ok).toBe(true);

    const report = result.ok ? result.data : undefined;

    expect(report?.translationDifference.amount).toBe(500n);
    expect(report?.translationDifference.accountId).toBe("a9");
    expect(report?.eliminated[0]?.affiliate).toBe("A");
    expect(report?.pairs[0]).toEqual({ entities: ["A", "B"], residual: -500n });
    expect(report?.lines[0]?.local).toBe(10_000n);
    expect(report?.consolidated[0]?.amount).toBe(3000n);
    expect(report?.eliminationResidual).toBe(-500n);
    expect(report?.skippedLines).toBe(1);
    expect(report?.since?.toString()).toBe("2026-01-01");
    expect(transport.calls[0]?.[1]).toMatchObject({ group_code: "group" });
  });
});
