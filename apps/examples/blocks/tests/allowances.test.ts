import { describe, expect, it } from "vitest";

import { allowanceRules, settleMonth } from "../src/allowances.ts";

describe("allowances", () => {
  it("keeps the holiday rule first", () => {
    expect(allowanceRules.map((rule) => rule.multiplierBps)).toEqual([
      20_000, 15_000, 12_500,
    ]);
  });

  it("credits Sundays and pays evenings", () => {
    const result = settleMonth(
      [
        {
          userId: "u",
          hourType: "sunday",
          multiplierBps: 15_000,
          minutes: 480,
        },
        {
          userId: "u",
          hourType: "evening",
          multiplierBps: 12_500,
          minutes: 240,
        },
      ],
      { u: 2400 },
    );

    expect(result.creditMinutesByUser).toEqual({ u: 240 });
    expect(result.amountByUser).toEqual({ u: 2400 });
  });
});
