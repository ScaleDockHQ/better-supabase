import { describe, expect, it } from "vitest";

import { tradingLifecycle } from "../../../src/blocks/assets/trading-lifecycle.ts";

describe("tradingLifecycle", () => {
  it("returns default statuses and actions", () => {
    const preset = tradingLifecycle();

    expect(preset.initial).toBe("intake");
    expect(preset.actions["reserve"]?.permission).toBe("assets.assign");
    expect(preset.transitions["sold"]).toEqual([]);
  });

  it("supports custom status names and permission", () => {
    const preset = tradingLifecycle({
      statuses: {
        intake: "new",
        preparing: "prep",
        listed: "live",
        reserved: "hold",
        sold: "closed",
      },
      permission: "fleet.sell",
    });

    expect(preset.initial).toBe("new");
    expect(preset.actions["sell"]?.to).toBe("closed");
    expect(preset.actions["sell"]?.permission).toBe("fleet.sell");
  });
});
