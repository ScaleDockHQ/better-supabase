import { describe, expect, it } from "vitest";

import { byCodePoint, byNaturalOrder } from "../../src/cli/compare.ts";

describe("generator order", () => {
  it("orders by code unit, whatever the locale", () => {
    expect(["b", "ä", "a", "Z", "a_b", "a-b"].toSorted(byCodePoint)).toEqual([
      "Z",
      "a",
      "a-b",
      "a_b",
      "b",
      "ä",
    ]);
  });

  it("orders names as the formatter does", () => {
    expect(
      ["v10", "v9", "Event", "defineEvents", "event", "v9a"].toSorted(
        byNaturalOrder,
      ),
    ).toEqual(["defineEvents", "Event", "event", "v9", "v9a", "v10"]);
    expect(byNaturalOrder("17.6", "17.6")).toBe(0);
    expect(byNaturalOrder("17.6", "17.6.1")).toBeLessThan(0);
  });
});
