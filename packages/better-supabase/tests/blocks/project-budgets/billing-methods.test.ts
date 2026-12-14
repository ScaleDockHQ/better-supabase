import { describe, expect, it } from "vitest";

import { planBilling } from "../../../src/blocks/project-budgets/billing-methods.ts";

describe("planBilling", () => {
  it("bills the rest of a fixed price, or the share complete", () => {
    expect(
      planBilling({ method: "fixed_price", amount: 100_000n, billed: 30_000n })
        .total,
    ).toBe(70_000n);
    expect(
      planBilling({
        method: "fixed_price",
        amount: 100_000n,
        billed: 30_000n,
        completeBps: 5000,
      }).total,
    ).toBe(20_000n);
    expect(
      planBilling({ method: "fixed_price", amount: 100n, billed: 100n }).lines,
    ).toEqual([]);
    expect(
      planBilling({ method: "fixed_price", amount: 100n, billed: 150n })
        .warnings,
    ).toHaveLength(1);
  });

  it("passes time and materials lines through", () => {
    const plan = planBilling({
      method: "time_and_materials",
      lines: [
        { description: "Work", amount: 500n, entryIds: ["a"] },
        { description: "More", amount: 250n },
      ],
    });

    expect(plan.total).toBe(750n);
    expect(plan.lines[0]?.entryIds).toEqual(["a"]);
  });

  it("debits whole entries from an hours card and stops at the first that does not fit", () => {
    const plan = planBilling({
      method: "hours_card",
      balanceSeconds: 10_800,
      entries: [
        { id: "a", seconds: 7200 },
        { id: "b", seconds: 7200 },
        { id: "c", seconds: 60 },
      ],
    });

    expect(plan.debitEntryIds).toEqual(["a"]);
    expect(plan.overageEntryIds).toEqual(["b", "c"]);
    expect(plan.balanceSeconds).toBe(3600);
    expect(plan.total).toBe(0n);
    expect(plan.warnings[0]).toContain("short");
  });

  it("bills the overage of an hours card at a rate when asked", () => {
    const plan = planBilling({
      method: "hours_card",
      balanceSeconds: 0,
      entries: [{ id: "a", seconds: 5400 }],
      overage: { ratePerHour: 10_000n },
    });

    expect(plan.total).toBe(15_000n);
    expect(plan.debitEntryIds).toEqual([]);
  });

  it("flags a used up hours card", () => {
    const plan = planBilling({
      method: "hours_card",
      balanceSeconds: 3600,
      entries: [{ id: "a", seconds: 3600 }],
    });

    expect(plan.warnings).toContain("The hours card is used up.");
  });

  it("bills the subscription periods that are due and not yet billed", () => {
    const plan = planBilling({
      method: "subscription",
      fee: 5000n,
      interval: "monthly",
      startsOn: "2027-01-31",
      lastBilledPeriod: "2027-01-31",
      asOf: "2027-04-30",
    });

    expect(plan.lines.map((line) => line.periodStart)).toEqual([
      "2027-02-28",
      "2027-03-31",
      "2027-04-30",
    ]);
    expect(plan.total).toBe(15_000n);
  });

  it("stops a subscription at its end date", () => {
    const plan = planBilling({
      method: "subscription",
      fee: 1n,
      interval: "quarterly",
      startsOn: "2027-01-01",
      asOf: "2028-01-01",
      endsOn: "2027-06-30",
    });

    expect(plan.lines).toHaveLength(2);
  });

  it("bills complete, unbilled phases and warns about the rest", () => {
    const plan = planBilling({
      method: "per_phase",
      phases: [
        {
          id: "1",
          label: "Design",
          amount: 100n,
          complete: true,
          billed: true,
        },
        { id: "2", label: "Build", amount: 200n, complete: true },
        { id: "3", label: "Launch", amount: 300n, complete: false },
      ],
    });

    expect(plan.lines.map((line) => line.phaseId)).toEqual(["2"]);
    expect(plan.total).toBe(200n);
    expect(plan.warnings).toHaveLength(1);
  });
});
