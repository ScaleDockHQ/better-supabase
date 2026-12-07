import { describe, expect, it } from "vitest";

import {
  contractSchedule,
  planBaseAmount,
} from "../../src/blocks/billing/contracts.ts";

describe("billing contracts", () => {
  it("builds one yearly phase and releases the schedule at the end", () => {
    const schedule = contractSchedule({
      contractId: "contract",
      customer: "cus_1",
      product: "prod_1",
      currency: "eur",
      unitAmount: 9000,
      termYears: 3,
      startDate: 1_700_000_000,
    });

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
});
