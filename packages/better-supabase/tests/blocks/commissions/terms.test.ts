import { describe, expect, it } from "vitest";

import { createCommissions } from "../../../src/blocks/commissions/index.ts";
import { fieldsTransport } from "../fields-transport.ts";

const CLAWBACK = {
  id: "k1",
  organizationId: "org-1",
  commissionId: "c1",
  sellerId: "u1",
  amount: "8000",
  currency: "EUR",
  cancelledOn: "2026-04-02",
  reason: "cancelled",
  status: "netted",
};

describe("commission terms", () => {
  it("claws back a cancelled record and reads the clawbacks", async () => {
    const t = fieldsTransport({
      clawback_commissions: () => [CLAWBACK],
      list_commission_clawbacks: () => [CLAWBACK],
    });

    const commissions = createCommissions({ transport: t, tenant: "org-1" });

    const taken = await commissions
      .clawback({
        source: { type: "invoices", id: "inv-1" },
        cancelledOn: "2026-04-02",
        reason: "cancelled",
      })
      .orThrow();

    const listed = await commissions.listClawbacks().orThrow();

    expect(taken[0]?.status).toBe("netted");
    expect(listed).toHaveLength(1);
    expect(t.calls[0]).toEqual([
      "clawback_commissions",
      {
        tenant: "org-1",
        source_type: "invoices",
        source_id: "inv-1",
        cancelled_on: "2026-04-02",
        reason: "cancelled",
      },
    ]);
  });

  it("sets a clawback term and lists plan versions and payout plans", async () => {
    const t = fieldsTransport({
      set_commission_plan_clawback: () => ({ version: 2, clawbackDays: 30 }),
      list_commission_plan_versions: () => [
        {
          version: 2,
          name: "Flat",
          kind: "flat",
          rateBps: 1000,
          clawbackDays: 30,
          createdAt: "2026-02-01T00:00:00Z",
        },
      ],
      upsert_commission_payout_plan: () => ({
        id: "pp1",
        name: "Held",
        holdDays: 15,
      }),
    });

    const commissions = createCommissions({ transport: t, tenant: "org-1" });

    const set = await commissions
      .setClawbackDays({ planId: "p1", days: 30 })
      .orThrow();

    const versions = await commissions.planVersions("p1").orThrow();

    const payout = await commissions
      .savePayoutPlan({ name: "Held", holdDays: 15 })
      .orThrow();

    expect(set).toEqual({ version: 2, clawbackDays: 30 });
    expect(versions[0]).toMatchObject({
      planId: "p1",
      version: 2,
      clawbackDays: 30,
    });
    expect(payout.holdDays).toBe(15);
  });
});

describe("commission payout assignments", () => {
  it("assigns a payout plan to a seller, with and without an end", async () => {
    const t = fieldsTransport({
      assign_commission_payout_plan: (args) =>
        // SAFETY: the client sends an object of named arguments.
        args["ends_on"] === undefined
          ? {
              id: "a1",
              planId: "pp1",
              sellerId: "u1",
              startsOn: "2026-01-01",
              endsOn: null,
            }
          : {
              id: "a2",
              planId: "pp1",
              sellerId: "u1",
              startsOn: "2026-01-01",
              endsOn: "2026-12-31",
            },
    });

    const commissions = createCommissions({ transport: t, tenant: "org-1" });

    const open = await commissions
      .assignPayoutPlan({ planId: "pp1", sellerId: "u1" })
      .orThrow();

    const bounded = await commissions
      .assignPayoutPlan({
        planId: "pp1",
        sellerId: "u1",
        startsOn: "2026-01-01",
        endsOn: "2026-12-31",
      })
      .orThrow();

    expect(open).toEqual({
      id: "a1",
      planId: "pp1",
      sellerId: "u1",
      startsOn: "2026-01-01",
    });
    expect(bounded.endsOn).toBe("2026-12-31");
    expect(t.calls).toEqual([
      [
        "assign_commission_payout_plan",
        { tenant: "org-1", plan_id: "pp1", seller_id: "u1" },
      ],
      [
        "assign_commission_payout_plan",
        {
          tenant: "org-1",
          plan_id: "pp1",
          seller_id: "u1",
          starts_on: "2026-01-01",
          ends_on: "2026-12-31",
        },
      ],
    ]);
  });
});
