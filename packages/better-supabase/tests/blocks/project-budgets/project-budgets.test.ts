import { describe, expect, it } from "vitest";

import { createProjectBudgets } from "../../../src/blocks/project-budgets/index.ts";
import { money } from "../../../src/commerce/money.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-10-22T10:00:00Z";

const BUDGET = {
  id: "b1",
  organizationId: "org-1",
  projectId: "p1",
  name: "Alpha",
  currency: "EUR",
  hoursBudget: 40,
  amountBudget: "200000",
  warnBps: 8000,
  stopBps: 10_000,
  mode: "stop",
  createdBy: "u1",
  createdAt: AT,
  updatedAt: AT,
  lines: [
    {
      id: "l1",
      kind: "task",
      label: "Build",
      taskId: "t1",
      userId: null,
      hours: 30,
      amount: "150000",
    },
    { id: "l2", kind: "role", label: "Alice", userId: "u1" },
  ],
};

const BARE = {
  ...BUDGET,
  hoursBudget: null,
  amountBudget: null,
  createdBy: null,
  lines: [],
  fields: { note: "x" },
};

const FIGURES = {
  projectId: "p1",
  organizationId: "org-1",
  hours: "32.5",
  uncostedHours: 0,
  unratedHours: 1,
  otherCurrencyHours: 0,
  totals: [
    {
      currency: "EUR",
      cost: "100",
      billed: "300",
      unbilled: "50",
      margin: "200",
      forecastMargin: "250",
    },
  ],
  budget: {
    id: "b1",
    name: "Alpha",
    currency: "EUR",
    hoursBudget: 40,
    amountBudget: "200000",
    warnBps: 8000,
    stopBps: 10_000,
    mode: "stop",
  },
  hoursUsedBps: 8125,
  amountUsedBps: 5,
  costUsed: "100",
  status: "warn",
  lines: [
    {
      id: "l1",
      kind: "task",
      label: "Build",
      taskId: "t1",
      hoursBudget: 30,
      amountBudget: "150000",
      hours: 10,
      cost: "100",
    },
    {
      id: "l2",
      kind: "role",
      label: "Alice",
      userId: "u1",
      hours: 1,
      cost: "0",
    },
  ],
};

const NO_BUDGET = {
  ...FIGURES,
  budget: null,
  hoursUsedBps: null,
  amountUsedBps: null,
  costUsed: null,
  status: "none",
  lines: [],
};

const AGEING = {
  projectId: "p1",
  asOf: "2026-10-22",
  unratedHours: 0,
  buckets: [
    {
      bucket: "0-30",
      hours: 2,
      totals: [{ currency: "EUR", amount: "20000" }],
    },
  ],
};

const PREVIEW = {
  projectId: "p1",
  hours: 3,
  unratedHours: 1,
  lines: [
    { userId: "u1", hours: 2, rate: "10000", currency: "EUR", amount: "20000" },
    { hours: 1 },
  ],
  totals: [{ currency: "EUR", amount: "20000" }],
};

function client(results: Record<string, unknown> = {}) {
  const transport = fieldsTransport({
    save_project_budget: () => results["save"] ?? BUDGET,
    get_project_budget: () => results["get"] ?? BARE,
    list_project_budgets: () => [BUDGET, BARE],
    delete_project_budget: () => BUDGET,
    project_profitability: () => results["figures"] ?? FIGURES,
    check_project_budget: () => FIGURES,
    project_unbilled_ageing: () => AGEING,
    project_billing_preview: () => PREVIEW,
  });

  return {
    transport,
    budgets: createProjectBudgets({ transport, tenant: "org-1" }),
  };
}

describe("project budgets", () => {
  it("saves a budget with its lines and reads it back", async () => {
    const { transport, budgets } = client();

    const saved = await budgets.upsert({
      projectId: "p1",
      name: "Alpha",
      hours: 40,
      amount: money(200_000n, "EUR"),
      warnBps: 8000,
      stopBps: 10_000,
      mode: "stop",
      lines: [
        {
          kind: "task",
          label: "Build",
          taskId: "t1",
          hours: 30,
          amount: money(150_000n, "EUR"),
        },
        { kind: "role", label: "Alice", userId: "u1" },
      ],
    });

    expect(saved.ok && saved.data.amount).toEqual(money(200_000n, "EUR"));
    expect(saved.ok && saved.data.lines[0]?.taskId).toBe("t1");
    expect(saved.ok && saved.data.lines[1]?.hours).toBeUndefined();
    expect(transport.calls[0]?.[1]).toMatchObject({
      tenant: "org-1",
      project_id: "p1",
      budget: {
        currency: "EUR",
        amountBudget: "200000",
        hoursBudget: 40,
        mode: "stop",
      },
    });
  });

  it("saves with only a currency and leaves the lines alone", async () => {
    const { transport, budgets } = client();

    await budgets.upsert({ projectId: "p1", currency: "EUR" });

    expect(transport.calls[0]?.[1]).toMatchObject({
      budget: { currency: "EUR" },
      lines: null,
    });
  });

  it("refuses a budget without a currency or in two", async () => {
    const { transport, budgets } = client();

    const none = await budgets.upsert({ projectId: "p1" });

    const mixed = await budgets.upsert({
      projectId: "p1",
      currency: "USD",
      amount: money(1n, "EUR"),
    });

    const line = await budgets.upsert({
      projectId: "p1",
      currency: "EUR",
      lines: [{ kind: "task", label: "x", amount: money(1n, "USD") }],
    });

    expect(none.ok).toBe(false);
    expect(mixed.ok).toBe(false);
    expect(line.ok).toBe(false);
    expect(!none.ok && none.error.hint).toBe("PROJECT_BUDGET_INVALID");
    expect(transport.calls).toHaveLength(0);
  });

  it("gets, lists and deletes", async () => {
    const { budgets } = client();

    const got = await budgets.get("p1");
    const listed = await budgets.list();
    const removed = await budgets.delete("p1");

    expect(got.ok && got.data.amount).toBeUndefined();
    expect(got.ok && got.data.createdBy).toBeUndefined();
    expect(got.ok && got.data.fields).toEqual({ note: "x" });
    expect(listed.ok && listed.data).toHaveLength(2);
    expect(removed.ok && removed.data.id).toBe("b1");
  });

  it("needs a tenant for the calls that take one", async () => {
    const transport = fieldsTransport({});
    const budgets = createProjectBudgets({ transport });

    const listed = await budgets.list();
    const saved = await budgets.upsert({ projectId: "p1", currency: "EUR" });

    expect(!listed.ok && listed.error.hint).toBe("TENANT_REQUIRED");
    expect(!saved.ok && saved.error.hint).toBe("TENANT_REQUIRED");
  });

  it("reports profitability with and without a budget", async () => {
    const { budgets } = client();
    const found = await budgets.profitability("p1");

    expect(found.ok && found.data.hours).toBe(32.5);
    expect(found.ok && found.data.totals[0]?.margin).toEqual(
      money(200n, "EUR"),
    );
    expect(found.ok && found.data.budget?.mode).toBe("stop");
    expect(found.ok && found.data.budget?.amount).toEqual(
      money(200_000n, "EUR"),
    );
    expect(found.ok && found.data.costUsed).toEqual(money(100n, "EUR"));
    expect(found.ok && found.data.lines[0]?.amountBudget).toEqual(
      money(150_000n, "EUR"),
    );
    expect(found.ok && found.data.lines[1]?.hoursBudget).toBeUndefined();

    const none = client({ figures: NO_BUDGET });
    const bare = await none.budgets.profitability("p1");

    expect(bare.ok && bare.data.budget).toBeUndefined();
    expect(bare.ok && bare.data.costUsed).toBeUndefined();
    expect(bare.ok && bare.data.status).toBe("none");
  });

  it("checks work to come against the budget", async () => {
    const { transport, budgets } = client();

    await budgets.check({
      projectId: "p1",
      extraHours: 5,
      extraCost: money(5000n, "EUR"),
    });

    await budgets.check({ projectId: "p1" });

    expect(transport.calls[0]?.[1]).toMatchObject({
      extra_hours: 5,
      extra_amount: "5000",
    });
    expect(transport.calls[1]?.[1]).toMatchObject({
      extra_hours: 0,
      extra_amount: 0,
    });
  });

  it("reads the unbilled ageing and the billing preview", async () => {
    const { transport, budgets } = client();
    const ageing = await budgets.unbilledAgeing({ projectId: "p1" });
    const preview = await budgets.billingPreview("p1");

    expect(ageing.ok && ageing.data.asOf.toString()).toBe("2026-10-22");
    expect(ageing.ok && ageing.data.buckets[0]?.totals[0]?.amount).toEqual(
      money(20_000n, "EUR"),
    );
    expect(transport.calls[0]?.[1]).toMatchObject({ as_of: null });
    expect(preview.ok && preview.data.lines[0]?.amount).toEqual(
      money(20_000n, "EUR"),
    );
    expect(preview.ok && preview.data.lines[1]?.rate).toBeUndefined();
  });
});
