import { describe, expect, it } from "vitest";

import { planDunningBundles } from "../../../src/blocks/invoices/dunning-bundle.ts";
import { defineDunningTrack } from "../../../src/blocks/invoices/dunning-track.ts";
import { money } from "../../../src/commerce/money.ts";

const track = defineDunningTrack({
  minIntervalDays: 7,
  steps: [
    { daysAfterDue: 3, templateKey: "r1", fee: 500n },
    {
      daysAfterDue: 14,
      templateKey: "r2",
      tone: "firm",
      fee: 1000n,
      notice: true,
    },
    { daysAfterDue: 30, templateKey: "r3", tone: "final", final: true },
  ],
});

const inv = (id: string, dueOn: string, cents: bigint, extra = {}) => ({
  id,
  customerId: "c1",
  dueOn,
  level: 0,
  balance: money(cents, "EUR"),
  ...extra,
});

describe("planDunningBundles", () => {
  it("folds one customer's overdue invoices into one reminder", () => {
    const plan = planDunningBundles(
      track,
      [inv("a", "2026-03-01", 10_000n), inv("b", "2026-03-20", 5000n)],
      "2026-03-25",
    );

    expect(plan.bundles).toHaveLength(1);

    const [bundle] = plan.bundles;

    expect(bundle?.lines.map((line) => line.invoiceId)).toEqual(["a", "b"]);
    expect(bundle?.totals).toEqual([money(15_000n, "EUR")]);
    expect(bundle?.step.level).toBe(2);
    expect(bundle?.fee).toBe(1000n);
  });

  it("charges the lead step's fee once and leads with a notice step", () => {
    const plan = planDunningBundles(
      track,
      [inv("a", "2026-03-01", 100n), inv("b", "2026-03-10", 100n)],
      "2026-03-20",
    );

    expect(plan.bundles[0]?.step.notice).toBe(true);
    expect(plan.bundles[0]?.fee).toBe(1000n);
  });

  it("keeps customers apart and sends per invoice when asked", () => {
    const invoices = [
      inv("a", "2026-03-01", 100n),
      inv("b", "2026-03-01", 100n, { customerId: "c2" }),
      inv("c", "2026-03-01", 100n),
    ];

    expect(
      planDunningBundles(track, invoices, "2026-03-05").bundles,
    ).toHaveLength(2);
    expect(
      planDunningBundles(track, invoices, "2026-03-05", { bundle: false })
        .bundles,
    ).toHaveLength(3);
  });

  it("waits for excluded customers, pauses and the minimum interval", () => {
    const plan = planDunningBundles(
      track,
      [
        inv("a", "2026-03-01", 100n),
        inv("b", "2026-03-01", 100n, { customerId: "c2" }),
        inv("c", "2026-03-01", 100n, { customerId: "c3" }),
        inv("d", "2026-03-01", 100n, { customerId: "c4" }),
      ],
      "2026-03-05",
      {
        customers: {
          c1: { excluded: true },
          c2: { pause: { reason: "dispute" } },
          c3: { lastReminderOn: "2026-03-03" },
        },
      },
    );

    expect(plan.waiting).toEqual([
      { invoiceId: "a", reason: "excluded" },
      { invoiceId: "b", reason: "paused", pauseReason: "dispute" },
      expect.objectContaining({ invoiceId: "c", reason: "min_interval" }),
    ]);
    expect(plan.bundles.map((bundle) => bundle.customerId)).toEqual(["c4"]);
  });
});
