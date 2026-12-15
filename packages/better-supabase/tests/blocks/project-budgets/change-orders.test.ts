import { describe, expect, it } from "vitest";

import type { ChangeOrder } from "../../../src/blocks/project-budgets/change-orders.ts";
import type { ProjectProfitability } from "../../../src/blocks/project-budgets/project-budgets.ts";

import {
  importBudget,
  importedBudgetTotals,
} from "../../../src/blocks/project-budgets/budget-import.ts";
import { budgetVsActual } from "../../../src/blocks/project-budgets/change-orders.ts";
import { createProjectBudgets } from "../../../src/blocks/project-budgets/index.ts";
import { money } from "../../../src/commerce/money.ts";
import { fakeBudgetParser } from "../../../src/testing/budget-parser.ts";

const order = (
  kind: ChangeOrder["kind"],
  status: ChangeOrder["status"],
  hours: number,
  amount: bigint,
): ChangeOrder => ({
  id: "c",
  organizationId: "o",
  budgetId: "b",
  number: 1,
  title: "t",
  kind,
  hours,
  amount,
  status,
  createdAt: Temporal.Instant.from("2027-01-01T00:00:00Z"),
});

const figures = (hours: number, cost: bigint): ProjectProfitability => ({
  projectId: "p",
  organizationId: "o",
  hours,
  uncostedHours: 0,
  unratedHours: 0,
  otherCurrencyHours: 0,
  totals: [],
  budget: {
    id: "b",
    name: "B",
    currency: "EUR",
    hours: 100,
    amount: { amount: 1_000_000n, currency: "EUR" },
    warnBps: 8000,
    stopBps: 10_000,
    mode: "warn",
  },
  costUsed: { amount: cost, currency: "EUR" },
  status: "ok",
  lines: [
    {
      id: "l",
      kind: "task",
      label: "Build",
      hoursBudget: 40,
      hours: 50,
      cost: { amount: 300_000n, currency: "EUR" },
      amountBudget: { amount: 200_000n, currency: "EUR" },
    },
  ],
});

describe("budgetVsActual", () => {
  it("moves the budget only for approved change orders", () => {
    const view = budgetVsActual({
      profitability: figures(90, 500_000n),
      changeOrders: [
        order("addition", "approved", 20, 300_000n),
        order("reduction", "approved", 5, 50_000n),
        order("addition", "submitted", 10, 100_000n),
        order("addition", "rejected", 99, 9n),
        order("addition", "draft", 99, 9n),
      ],
    });

    expect(view.effective).toEqual({ hours: 115, amount: 1_250_000n });
    expect(view.pending).toEqual({ hours: 10, amount: 100_000n });
    expect(view.variance).toEqual({ hours: 25, amount: 750_000n });
    expect(view.status).toBe("ok");
  });

  it("warns and stops against the effective budget", () => {
    expect(
      budgetVsActual({ profitability: figures(85, 0n), changeOrders: [] })
        .status,
    ).toBe("warn");
    expect(
      budgetVsActual({
        profitability: figures(85, 0n),
        changeOrders: [
          order("reduction", "approved", 0, 1n),
          order("reduction", "approved", 0.5, 0n),
        ],
      }).usedBps,
    ).toBeGreaterThan(8000);
    expect(
      budgetVsActual({ profitability: figures(100, 0n), changeOrders: [] })
        .status,
    ).toBe("stop");
  });

  it("reports the variance of each line", () => {
    const view = budgetVsActual({
      profitability: figures(0, 0n),
      changeOrders: [],
    });

    expect(view.lines[0]).toMatchObject({
      hoursVariance: -10,
      amountVariance: -100_000n,
    });
  });
});

describe("budget import port", () => {
  const file = (name: string, text: string) => ({
    name,
    content: new TextEncoder().encode(text),
  });

  it("parses with the first parser that accepts the file", async () => {
    const result = await importBudget({
      parsers: [fakeBudgetParser("ibis")],
      file: file("a.fake", "Roof;EUR\nBeams;10;50000\nbad row\nTiles;4;"),
    });

    if (!result.ok) {
      throw new Error("expected a parsed budget");
    }

    const budget = result.data;

    expect(budget.format).toBe("ibis");
    expect(budget.currency).toBe("EUR");
    expect(budget.lines).toHaveLength(2);
    expect(budget.warnings).toHaveLength(1);
    expect(importedBudgetTotals(budget)).toEqual({
      hours: 14,
      amount: 50_000n,
    });
  });

  it("returns an error for a file no parser knows", async () => {
    const result = await importBudget({
      parsers: [fakeBudgetParser()],
      file: file("a.xml", "<x/>"),
    });

    expect(result.ok).toBe(false);
  });
});

const AT = "2027-02-01T09:00:00Z";

const CHANGE = {
  id: "co-1",
  organizationId: "org-1",
  budgetId: "b1",
  number: 1,
  title: "Extra wall",
  kind: "addition",
  hours: "4.5",
  amount: "45000",
  reason: "client asked",
  status: "approved",
  submittedAt: AT,
  decidedBy: "u2",
  decidedAt: AT,
  decisionNote: "ok",
  createdBy: "u1",
  createdAt: AT,
};

const DRAFT = {
  ...CHANGE,
  id: "co-2",
  number: 2,
  kind: "reduction",
  hours: 0,
  amount: "0",
  reason: null,
  status: "draft",
  submittedAt: null,
  decidedBy: null,
  decidedAt: null,
  decisionNote: null,
  createdBy: null,
};

const PHASE = {
  id: "ph-1",
  label: "Design",
  amount: "100000",
  completedAt: AT,
  billedAt: AT,
};

const METHOD = {
  budgetId: "b1",
  projectId: "p1",
  organizationId: "org-1",
  method: "subscription",
  hoursCardId: "card-1",
  fee: "50000",
  interval: "monthly",
  startsOn: "2027-01-01",
  endsOn: "2027-12-31",
  phases: [PHASE, { id: "ph-2", label: "Build", amount: "200000" }],
  updatedAt: AT,
};

function fakeTransport(results: Record<string, unknown>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    transport: {
      call(
        _schema: string,
        fn: string,
        args: Readonly<Record<string, unknown>>,
      ) {
        calls.push([fn, { ...args }]);

        return Promise.resolve(results[fn]);
      },
    },
  };
}

describe("project billing methods", () => {
  it("sets a subscription with its phases and reads it back", async () => {
    const fake = fakeTransport({
      save_project_billing_method: METHOD,
      get_project_billing_method: METHOD,
    });

    const budgets = createProjectBudgets({
      transport: fake.transport,
      tenant: "org-1",
    });

    const saved = await budgets
      .setBillingMethod({
        projectId: "p1",
        method: "subscription",
        hoursCardId: "card-1",
        fee: 50_000n,
        interval: "monthly",
        startsOn: Temporal.PlainDate.from("2027-01-01"),
        endsOn: Temporal.PlainDate.from("2027-12-31"),
        phases: [{ label: "Design", amount: 100_000n }],
      })
      .orThrow();

    const read = await budgets.billingMethod("p1").orThrow();

    expect(saved).toMatchObject({
      method: "subscription",
      hoursCardId: "card-1",
      fee: 50_000n,
      interval: "monthly",
    });
    expect(saved.startsOn?.toString()).toBe("2027-01-01");
    expect(saved.endsOn?.toString()).toBe("2027-12-31");
    expect(saved.phases[0]?.completedAt?.toString()).toBe(AT);
    expect(saved.phases[1]).toEqual({
      id: "ph-2",
      label: "Build",
      amount: 200_000n,
    });
    expect(read?.budgetId).toBe("b1");
    expect(fake.calls).toEqual([
      [
        "save_project_billing_method",
        {
          tenant: "org-1",
          project_id: "p1",
          attrs: {
            method: "subscription",
            hoursCardId: "card-1",
            fee: "50000",
            interval: "monthly",
            startsOn: "2027-01-01",
            endsOn: "2027-12-31",
          },
          phases: [{ label: "Design", amount: "100000" }],
        },
      ],
      ["get_project_billing_method", { project_id: "p1" }],
    ]);
  });

  it("sends only the method, reads none, and marks a phase", async () => {
    const bare = {
      ...METHOD,
      method: "fixed_price",
      hoursCardId: null,
      fee: null,
      interval: null,
      startsOn: null,
      endsOn: null,
      phases: [],
    };

    const fake = fakeTransport({
      save_project_billing_method: bare,
      get_project_billing_method: null,
      update_project_phase: PHASE,
    });

    const budgets = createProjectBudgets({
      transport: fake.transport,
      tenant: "org-1",
    });

    const saved = await budgets
      .setBillingMethod({ projectId: "p1", method: "fixed_price" })
      .orThrow();

    const none = await budgets.billingMethod("p2").orThrow();

    const phase = await budgets
      .updatePhase({ phaseId: "ph-1", complete: true, billed: true })
      .orThrow();

    await budgets.updatePhase({ phaseId: "ph-1" }).orThrow();

    expect(saved).toEqual({
      budgetId: "b1",
      projectId: "p1",
      organizationId: "org-1",
      method: "fixed_price",
      phases: [],
      updatedAt: Temporal.Instant.from(AT),
    });
    expect(none).toBeNull();
    expect(phase.amount).toBe(100_000n);
    expect(fake.calls).toEqual([
      [
        "save_project_billing_method",
        {
          tenant: "org-1",
          project_id: "p1",
          attrs: { method: "fixed_price" },
          phases: null,
        },
      ],
      ["get_project_billing_method", { project_id: "p2" }],
      [
        "update_project_phase",
        { phase_id: "ph-1", attrs: { complete: true, billed: true } },
      ],
      ["update_project_phase", { phase_id: "ph-1", attrs: {} }],
    ]);
  });
});

describe("change orders", () => {
  it("creates a change order with its amount and reads a decided one", async () => {
    const fake = fakeTransport({
      create_change_order: CHANGE,
      decide_change_order: CHANGE,
    });

    const budgets = createProjectBudgets({
      transport: fake.transport,
      tenant: "org-1",
    });

    const created = await budgets
      .createChangeOrder({
        projectId: "p1",
        title: "Extra wall",
        kind: "addition",
        hours: 4.5,
        amount: money(45_000n, "EUR"),
        reason: "client asked",
      })
      .orThrow();

    await budgets
      .decideChangeOrder({
        changeOrderId: "co-1",
        action: "approve",
        note: "ok",
      })
      .orThrow();

    expect(created).toMatchObject({
      number: 1,
      hours: 4.5,
      amount: 45_000n,
      reason: "client asked",
      status: "approved",
      decidedBy: "u2",
      decisionNote: "ok",
      createdBy: "u1",
    });
    expect(created.submittedAt?.toString()).toBe(AT);
    expect(fake.calls).toEqual([
      [
        "create_change_order",
        {
          tenant: "org-1",
          project_id: "p1",
          attrs: {
            title: "Extra wall",
            kind: "addition",
            hours: 4.5,
            amount: "45000",
            reason: "client asked",
          },
        },
      ],
      [
        "decide_change_order",
        { change_id: "co-1", action: "approve", note: "ok" },
      ],
    ]);
  });

  it("creates a bare draft and lists change orders", async () => {
    const fake = fakeTransport({
      create_change_order: DRAFT,
      decide_change_order: { ...DRAFT, status: "submitted" },
      list_change_orders: [CHANGE, DRAFT],
    });

    const budgets = createProjectBudgets({
      transport: fake.transport,
      tenant: "org-1",
    });

    const draft = await budgets
      .createChangeOrder({
        projectId: "p1",
        title: "Less paint",
        kind: "reduction",
      })
      .orThrow();

    const submitted = await budgets
      .decideChangeOrder({ changeOrderId: "co-2", action: "submit" })
      .orThrow();

    const all = await budgets.changeOrders({ projectId: "p1" }).orThrow();
    await budgets
      .changeOrders({ projectId: "p1", status: "approved" })
      .orThrow();

    expect(draft).toEqual({
      id: "co-2",
      organizationId: "org-1",
      budgetId: "b1",
      number: 2,
      title: "Extra wall",
      kind: "reduction",
      hours: 0,
      amount: 0n,
      status: "draft",
      createdAt: Temporal.Instant.from(AT),
    });
    expect(submitted.status).toBe("submitted");
    expect(all.map((c) => c.id)).toEqual(["co-1", "co-2"]);
    expect(fake.calls).toEqual([
      [
        "create_change_order",
        {
          tenant: "org-1",
          project_id: "p1",
          attrs: { title: "Less paint", kind: "reduction" },
        },
      ],
      [
        "decide_change_order",
        { change_id: "co-2", action: "submit", note: null },
      ],
      ["list_change_orders", { project_id: "p1", status: null }],
      ["list_change_orders", { project_id: "p1", status: "approved" }],
    ]);
  });

  it("fails on hours or an amount that are not numbers", async () => {
    const fake = fakeTransport({
      decide_change_order: { ...CHANGE, hours: "many" },
      list_change_orders: [{ ...CHANGE, amount: "1.5" }],
    });

    const budgets = createProjectBudgets({
      transport: fake.transport,
      tenant: "org-1",
    });

    const hours = await budgets.decideChangeOrder({
      changeOrderId: "co-1",
      action: "approve",
    });

    const amount = await budgets.changeOrders({ projectId: "p1" });

    expect(hours.ok).toBe(false);
    expect(amount.ok).toBe(false);
  });
});
