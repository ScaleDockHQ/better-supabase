import { describe, expect, it } from "vitest";

import type { AcceptContractInput } from "../../src/blocks/billing/types.ts";
import type { StripeClient } from "../../src/blocks/stripe.ts";

import {
  acceptContractOnStripe,
  contractSchedule,
  planBaseAmount,
} from "../../src/blocks/billing/contracts.ts";
import { money } from "../../src/commerce/money.ts";
import { dbError } from "../../src/core/errors.ts";
import { err, ok } from "../../src/core/result.ts";
import { moduleBody, renderBlocks } from "../../src/sql/render.ts";

describe("billing contracts", () => {
  it("builds one yearly phase and releases the schedule at the end", () => {
    const schedule = contractSchedule(
      {
        contractId: "contract",
        customer: "cus_1",
        product: "prod_1",
        unitAmount: money(9000n, "EUR"),
        termYears: 3,
        startDate: 1_700_000_000,
      },
      9000,
    );

    expect(schedule).toMatchObject({
      customer: "cus_1",
      start_date: 1_700_000_000,
      end_behavior: "release",
    });
    expect(schedule["phases"]).toEqual([
      {
        items: [
          {
            price_data: {
              product: "prod_1",
              currency: "eur",
              unit_amount: 9000,
              recurring: { interval: "year" },
            },
          },
        ],
        iterations: 3,
      },
    ]);
  });

  it("sums plan lines after tax exclusion and discounts", () => {
    const base = planBaseAmount(
      {
        lines: {
          data: [
            {
              price: { id: "price_plan" },
              amount_excluding_tax: 10_000,
              discount_amounts: [{ amount: 1000 }],
            },
            { price: { id: "price_meter" }, amount_excluding_tax: 500 },
          ],
        },
      },
      "price_plan",
    );

    expect(base).toBe(9000);
  });

  it("defaults the start and ignores lines that are not the plan price", () => {
    const schedule = contractSchedule(contract, 100);

    expect(typeof schedule["start_date"]).toBe("number");
    expect(
      planBaseAmount(
        {
          lines: {
            data: [
              "skip",
              { price: "price_plan", amount: 4000 },
              { price: 12, amount: 50 },
              {
                price: { id: "price_plan" },
                discount_amounts: ["nope", { amount: "x" }, { amount: 250 }],
              },
            ],
          },
        },
        "price_plan",
      ),
    ).toBe(3750);
    expect(planBaseAmount({}, "price_plan")).toBe(0);
    expect(planBaseAmount({ lines: { data: "nope" } }, "price_plan")).toBe(0);
  });

  it("falls back when Stripe refuses a mixed schedule and stores the mode", async () => {
    const activate = async () => ok(undefined);

    const missing = await acceptContractOnStripe(
      {} as unknown as StripeClient,
      contract,
      activate,
    );

    expect(missing.ok).toBe(false);

    const mixed = await acceptContractOnStripe(
      schedules(async () => ({ id: "sched_mixed" })),
      { ...contract, meteredPrice: "price_meter", metered: "auto" },
      activate,
    );

    expect(mixed.ok && mixed.data).toEqual({
      scheduleId: "sched_mixed",
      mode: "mixed",
    });

    const refused = await acceptContractOnStripe(
      schedules(async () => {
        throw new Error("interval");
      }),
      { ...contract, meteredPrice: "price_meter", metered: "mixed" },
      activate,
    );

    expect(refused.ok).toBe(false);

    const separate = await acceptContractOnStripe(
      schedules(
        async (params) => {
          if ("billing_mode" in params) {
            // oxlint-disable-next-line typescript/only-throw-error -- covers a Stripe client that throws a non-Error. 1 finding.
            throw "nope";
          }

          return { id: "sched_year" };
        },
        async () => ({ id: "sub_meter" }),
      ),
      { ...contract, meteredPrice: "price_meter" },
      activate,
    );

    expect(separate.ok && separate.data.mode).toBe("separate");

    const yearlyMetered = await acceptContractOnStripe(
      schedules(async (params) => {
        if ("billing_mode" in params) {
          throw new Error("interval");
        }

        return { id: "sched_year" };
      }),
      { ...contract, meteredPrice: "price_meter", metered: "auto" },
      activate,
    );

    expect(yearlyMetered.ok && yearlyMetered.data.mode).toBe("none");

    const yearlyOnly = await acceptContractOnStripe(
      schedules(async () => ({ id: "sched_year" })),
      contract,
      async () => err(dbError("unexpected", "store")),
    );

    expect(yearlyOnly.ok).toBe(false);

    const noYear = await acceptContractOnStripe(
      schedules(async () => {
        // oxlint-disable-next-line unicorn/error-message -- covers the fallback text for an empty Stripe message. 1 finding.
        throw new Error("");
      }),
      { ...contract, metered: "separate", meteredPrice: "price_meter" },
      activate,
    );

    expect(noYear.ok).toBe(false);
  });

  it("takes the contract keys from blocks.billing.permissions and the provider's action keys", () => {
    const contracts = {
      contracts: { maxDiscountBps: { partner: 0, platform: 0 } },
      partnerCommission: {},
    };

    const render = (layout: Parameters<typeof renderBlocks>[1]) =>
      renderBlocks(["billing", "partners"], layout)
        .map((file) => file.contents)
        .join("\n");

    const set = render({
      modules: {
        billing: {
          options: contracts,
          permissions: {
            offerContract: "app.contracts.offer",
            acceptContract: "app.contracts.accept",
            commissionStatus: "app.commission.status",
          },
        },
        partners: {},
      },
    });

    const provided = render({
      modules: { billing: { options: contracts }, partners: {} },
      providerActionKeys: {
        blocks: {
          billing: {
            offerContract: "app.contracts.offer",
            acceptContract: "app.contracts.accept",
            commissionStatus: "app.commission.status",
          },
        },
      },
    });

    for (const sql of [set, provided]) {
      expect(sql).toContain("'app.contracts.offer'");
      expect(sql).toContain("'app.contracts.accept'");
      expect(sql).toContain("'app.commission.status'");
      expect(sql).not.toContain("'billing.contracts.offer'");
      expect(sql).not.toContain("'billing.contracts.accept'");
      expect(sql).not.toContain("'billing.commission.status'");
    }
  });

  it("renders contract SQL for a partner offer and refuses a bad option", () => {
    const offered = renderBlocks(["billing", "partners"], {
      modules: {
        billing: {
          options: {
            contracts: {
              maxDiscountBps: { partner: null, platform: 1500 },
              metered: "separate",
              offerPermission: "billing.offer",
              acceptPermission: "billing.accept",
            },
            partnerCommission: {
              statusPermission: "billing.commission.custom",
            },
          },
        },
        partners: {},
      },
    })
      .map((file) => file.contents)
      .join("\n");

    expect(offered).toContain("offer_billing_contract");
    expect(offered).toContain("partner_commission_rates");
    expect(offered).toContain("billing.commission.custom");

    const plain = moduleBody("billing", {
      modules: {
        billing: {
          options: {
            contracts: { maxDiscountBps: { partner: 0, platform: 10_000 } },
          },
        },
      },
    });

    expect(plain).toContain("billing_discount_within_cap");
    expect(plain).not.toContain("partner_commission_rates");

    const defaultRate = renderBlocks(["billing", "partners"], {
      modules: {
        billing: {
          options: {
            contracts: { maxDiscountBps: { partner: 100, platform: null } },
            partnerCommission: {},
          },
        },
        partners: {},
      },
    })
      .map((file) => file.contents)
      .join("\n");

    expect(defaultRate).toContain("billing.commission.status");
    expect(() =>
      moduleBody("billing", {
        modules: { billing: { options: { contracts: null } } },
      }),
    ).toThrow(/maxDiscountBps must be/);
    expect(() =>
      moduleBody("billing", {
        modules: {
          billing: {
            options: {
              contracts: { maxDiscountBps: { partner: 1.5, platform: 0 } },
            },
          },
        },
      }),
    ).toThrow(/integer from 0 to 10000/);
    expect(() =>
      moduleBody("billing", {
        modules: {
          billing: {
            options: {
              contracts: { maxDiscountBps: { partner: -1, platform: 0 } },
            },
          },
        },
      }),
    ).toThrow(/integer from 0 to 10000/);
    expect(() =>
      moduleBody("billing", {
        modules: {
          billing: {
            options: {
              contracts: { maxDiscountBps: { partner: 10_001, platform: 0 } },
            },
          },
        },
      }),
    ).toThrow(/integer from 0 to 10000/);
    expect(() =>
      moduleBody("billing", {
        modules: {
          billing: {
            options: {
              contracts: {
                maxDiscountBps: { partner: 0, platform: 0 },
                metered: "weekly",
              },
            },
          },
        },
      }),
    ).toThrow(/metered must be auto, mixed or separate/);
  });
});

const contract: AcceptContractInput = {
  contractId: "c1",
  customer: "cus",
  product: "prod",
  unitAmount: money(100n, "EUR"),
  termYears: 1,
};

function schedules(
  create: (
    params: Readonly<Record<string, unknown>>,
  ) => Promise<{ id: string }>,
  subscription?: () => Promise<{ id: string }>,
): StripeClient {
  return {
    subscriptionSchedules: { create },
    subscriptions: subscription ? { create: subscription } : {},
  } as unknown as StripeClient;
}
