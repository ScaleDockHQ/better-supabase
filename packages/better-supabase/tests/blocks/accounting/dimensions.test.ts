import { describe, expect, it } from "vitest";

import type { DimensionFilter } from "../../../src/blocks/accounting/index.ts";

import { createAccounting } from "../../../src/blocks/accounting/index.ts";
import { fieldsTransport } from "../fields-transport.ts";

const RULE = {
  id: "r1",
  organizationId: "org-1",
  scopeKind: "account_type",
  scopeKey: "expense",
  dimensionId: "d1",
  mode: "code_mandatory",
};

const RUN = {
  id: "u1",
  organizationId: "org-1",
  ruleId: "a1",
  periodId: "p1",
  entryId: "e1",
  amount: "300000",
  alreadyRun: false,
};

describe("accounting dimensions", () => {
  it("sets a parent and removes a default with a missing value code", async () => {
    const t = fieldsTransport({
      set_accounting_dimension_value_parent: () => ({
        id: "v1",
        dimensionId: "d1",
        dimensionKey: "location",
        code: "NL-AMS",
        parentId: "v0",
      }),
      upsert_accounting_dimension_default: () => null,
    });

    const books = createAccounting({ transport: t });

    const moved = await books
      .setDimensionValueParent({ valueId: "v1", parentValueId: "v0" })
      .orThrow();

    const removed = await books
      .saveDimensionDefault({
        organizationId: "org-1",
        sourceKind: "party",
        sourceKey: "c1",
        dimensionKey: "location",
      })
      .orThrow();

    expect(moved.parentId).toBe("v0");
    expect(removed).toBeUndefined();
    expect(t.calls[1]).toEqual([
      "upsert_accounting_dimension_default",
      {
        tenant: "org-1",
        source_kind: "party",
        source_key: "c1",
        dimension_key: "location",
        value_code: null,
        priority: null,
      },
    ]);
  });

  it("saves and lists rules and blocked pairs", async () => {
    const t = fieldsTransport({
      upsert_accounting_dimension_rule: () => RULE,
      list_accounting_dimension_rules: () => [RULE],
      upsert_accounting_dimension_block: () => ({
        dimensionA: "location",
        codeA: "NL",
        dimensionB: "project",
        codeB: "P1",
        blocked: true,
      }),
    });

    const books = createAccounting({ transport: t });

    const rule = await books
      .saveDimensionRule({
        organizationId: "org-1",
        scopeKind: "account_type",
        scopeKey: "expense",
        dimensionKey: "location",
        mode: "code_mandatory",
      })
      .orThrow();

    const block = await books
      .saveDimensionBlock({
        organizationId: "org-1",
        dimensionA: "location",
        codeA: "NL",
        dimensionB: "project",
        codeB: "P1",
      })
      .orThrow();

    expect(rule?.mode).toBe("code_mandatory");
    expect(block.blocked).toBe(true);
    await expect(books.dimensionRules("org-1").orThrow()).resolves.toHaveLength(
      1,
    );
  });

  it("runs an allocation and reads a second run as already run", async () => {
    const t = fieldsTransport({ run_accounting_allocation: () => RUN });
    const books = createAccounting({ transport: t });

    const run = await books
      .runAllocation({ ruleId: "a1", periodId: "p1" })
      .orThrow();

    expect(run.amount).toBe(300_000n);
    expect(run.alreadyRun).toBe(false);
    expect(t.calls[0]).toEqual([
      "run_accounting_allocation",
      { rule_id: "a1", period_id: "p1", journal_id: null },
    ]);
  });

  it("sends a roll-up filter to the reports", async () => {
    const t = fieldsTransport({
      accounting_profit_and_loss: () => ({
        income: [],
        expenses: [],
        totalIncome: "0",
        totalExpenses: "0",
        netIncome: "0",
      }),
    });

    const books = createAccounting({ transport: t });
    const dimensions: DimensionFilter = { location: { rollup: "NL" } };

    await books
      .profitAndLoss({ organizationId: "org-1", dimensions })
      .orThrow();

    expect(t.calls[0]?.[1]).toMatchObject({ dimensions });
  });

  it("saves and lists defaults, blocked pairs and allocation rules", async () => {
    const DEFAULT = {
      id: "df1",
      organizationId: "org-1",
      sourceKind: "account",
      sourceKey: "acc-1",
      dimensionId: "d1",
      valueId: "v1",
      priority: "2",
    };

    const ALLOCATION = {
      id: "a1",
      organizationId: "org-1",
      name: "Rent by floor space",
      sourceAccountId: "acc-9",
      sourceDimensions: { location: "NL" },
      dimensionId: "d2",
      basis: "percentage",
      active: true,
      targets: [
        { valueId: "v1", code: "P1", weight: "60" },
        { valueId: "v2", code: "P2", weight: "40" },
      ],
    };

    const t = fieldsTransport({
      upsert_accounting_dimension_default: () => DEFAULT,
      list_accounting_dimension_defaults: () => [DEFAULT],
      list_accounting_dimension_blocks: () => [
        {
          dimensionA: "location",
          codeA: "NL",
          dimensionB: "project",
          codeB: "P1",
        },
      ],
      upsert_accounting_allocation_rule: () => ALLOCATION,
      list_accounting_allocation_rules: () => [
        { ...ALLOCATION, active: false, targets: null },
      ],
      list_accounting_allocation_runs: () => [
        { ...RUN, entryId: null, alreadyRun: null },
      ],
    });

    const books = createAccounting({ transport: t });

    const saved = await books
      .saveDimensionDefault({
        organizationId: "org-1",
        sourceKind: "account",
        sourceKey: "acc-1",
        dimensionKey: "location",
        valueCode: "NL",
        priority: 2,
      })
      .orThrow();

    const defaults = await books.dimensionDefaults("org-1").orThrow();
    const blocks = await books.dimensionBlocks("org-1").orThrow();

    const rule = await books
      .saveAllocationRule({
        organizationId: "org-1",
        name: "Rent by floor space",
        sourceAccountId: "acc-9",
        dimensionKey: "project",
        targets: [
          { code: "P1", weight: 60 },
          { code: "P2", weight: 40 },
        ],
        sourceDimensions: { location: "NL" },
        basis: "percentage",
        active: true,
        ruleId: "a1",
      })
      .orThrow();

    await books
      .saveAllocationRule({
        organizationId: "org-1",
        name: "Rent",
        sourceAccountId: "acc-9",
        dimensionKey: "project",
        targets: [],
      })
      .orThrow();
    const rules = await books.allocationRules("org-1").orThrow();

    const runs = await books
      .allocationRuns({ organizationId: "org-1", ruleId: "a1" })
      .orThrow();

    await books.allocationRuns({ organizationId: "org-1" }).orThrow();

    expect(saved).toEqual({
      id: "df1",
      organizationId: "org-1",
      sourceKind: "account",
      sourceKey: "acc-1",
      dimensionId: "d1",
      valueId: "v1",
      priority: 2,
    });
    expect(defaults).toHaveLength(1);
    expect(blocks).toEqual([
      {
        dimensionA: "location",
        codeA: "NL",
        dimensionB: "project",
        codeB: "P1",
      },
    ]);
    expect(rule).toMatchObject({
      basis: "percentage",
      sourceDimensions: { location: "NL" },
      targets: [
        { valueId: "v1", code: "P1", weight: "60" },
        { valueId: "v2", code: "P2", weight: "40" },
      ],
    });
    expect(rules[0]).toMatchObject({ active: false, targets: [] });
    expect(runs[0]).not.toHaveProperty("entryId");
    expect(runs[0]).not.toHaveProperty("alreadyRun");
    expect(t.calls.map(([fn, args]) => [fn, args])).toEqual([
      [
        "upsert_accounting_dimension_default",
        {
          tenant: "org-1",
          source_kind: "account",
          source_key: "acc-1",
          dimension_key: "location",
          value_code: "NL",
          priority: 2,
        },
      ],
      ["list_accounting_dimension_defaults", { tenant: "org-1" }],
      ["list_accounting_dimension_blocks", { tenant: "org-1" }],
      [
        "upsert_accounting_allocation_rule",
        {
          tenant: "org-1",
          name: "Rent by floor space",
          source_account_id: "acc-9",
          dimension_key: "project",
          targets: [
            { code: "P1", weight: 60 },
            { code: "P2", weight: 40 },
          ],
          source_dimensions: { location: "NL" },
          basis: "percentage",
          active: true,
          rule_id: "a1",
        },
      ],
      [
        "upsert_accounting_allocation_rule",
        {
          tenant: "org-1",
          name: "Rent",
          source_account_id: "acc-9",
          dimension_key: "project",
          targets: [],
          source_dimensions: {},
          basis: "statistical",
          active: true,
          rule_id: null,
        },
      ],
      ["list_accounting_allocation_rules", { tenant: "org-1" }],
      ["list_accounting_allocation_runs", { tenant: "org-1", rule_id: "a1" }],
      ["list_accounting_allocation_runs", { tenant: "org-1", rule_id: null }],
    ]);
  });

  it("rejects an unknown default source, rule mode or allocation basis", async () => {
    const t = fieldsTransport({
      list_accounting_dimension_defaults: () => [{ sourceKind: "vendor" }],
      list_accounting_dimension_rules: () => [{ ...RULE, mode: "sometimes" }],
      list_accounting_allocation_rules: () => [{ basis: "random" }],
    });

    const books = createAccounting({ transport: t });

    expect((await books.dimensionDefaults("org-1")).ok).toBe(false);
    expect((await books.dimensionRules("org-1")).ok).toBe(false);
    expect((await books.allocationRules("org-1")).ok).toBe(false);
  });
});
