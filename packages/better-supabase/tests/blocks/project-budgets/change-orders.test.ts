import { describe, expect, it } from "vitest";

import type { ChangeOrder } from "../../../src/blocks/project-budgets/change-orders.ts";
import type { ProjectProfitability } from "../../../src/blocks/project-budgets/project-budgets.ts";

import {
  importBudget,
  importedBudgetTotals,
} from "../../../src/blocks/project-budgets/budget-import.ts";
import { budgetVsActual } from "../../../src/blocks/project-budgets/change-orders.ts";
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
