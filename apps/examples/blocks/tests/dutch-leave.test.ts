import "temporal-polyfill/global";
import { describe, expect, it } from "vitest";

import { newStarterBalances } from "../src/dutch-leave.ts";

describe("newStarterBalances", () => {
  it("uses the statutory hours first and expires the rest in July", () => {
    const balances = newStarterBalances(
      [{ on: "2026-09-01", hours: 8 }],
      "2027-07-01",
    );

    // 160 hours pro rata is 4839 minutes; 480 were taken, the rest expired.
    expect(balances.statutory).toEqual({ remaining: 0, expired: 4359 });
    expect(balances.extraStatutory.remaining).toBe(1210);
  });
});
