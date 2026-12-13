import "temporal-polyfill/global";
import { money } from "better-supabase/commerce";
import { describe, expect, it } from "vitest";

import { finalReminderClaim } from "../src/dutch-collections.ts";

describe("finalReminderClaim", () => {
  it("claims WIK costs and commercial interest from a business", () => {
    const claim = finalReminderClaim(
      { balance: money(250_000n, "EUR"), dueOn: "2025-06-30", business: true },
      "2025-07-31",
    );

    expect(claim.collectionCosts).toEqual(money(37_500n, "EUR"));
    // 30 days at 10.15% over 2,500.00.
    expect(claim.interest).toEqual(money(2086n, "EUR"));
  });

  it("waits for the consumer's 14-day letter", () => {
    const claim = finalReminderClaim(
      {
        balance: money(250_000n, "EUR"),
        dueOn: "2025-06-30",
        business: false,
        noticeReceivedOn: "2025-07-25",
      },
      "2025-07-31",
    );

    expect(claim.collectionCosts).toBeUndefined();
  });
});
