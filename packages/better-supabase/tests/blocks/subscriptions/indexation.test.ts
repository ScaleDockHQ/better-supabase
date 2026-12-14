import { describe, expect, it } from "vitest";

import { previewIndexation } from "../../../src/blocks/subscriptions/indexation.ts";
import { money } from "../../../src/commerce/money.ts";

const item = (
  id: string,
  cents: bigint,
  validFrom = "2025-01-01",
  extra = {},
) => ({
  kind: "rate" as const,
  id,
  amount: money(cents, "EUR"),
  validFrom,
  ...extra,
});

describe("previewIndexation", () => {
  it("raises prices from the effective day and totals the difference", () => {
    const preview = previewIndexation({
      effectiveOn: "2027-01-01",
      today: "2026-12-13",
      rate: "0.035",
      roundTo: 50n,
      items: [item("a", 9500n), item("b", 12_000n)],
    });

    expect(preview.changes.map((change) => change.to.amount)).toEqual([
      9850n,
      12_400n,
    ]);
    expect(preview.changes[0]?.effectiveOn.toString()).toBe("2027-01-01");
    expect(preview.difference).toEqual([money(750n, "EUR")]);
  });

  it("skips excluded, already indexed, unpriced and unchanged items", () => {
    const preview = previewIndexation({
      effectiveOn: "2027-01-01",
      today: "2026-12-13",
      rate: "0.01",
      items: [
        item("a", 100n, "2025-01-01", { excluded: true }),
        item("b", 100n, "2027-01-01"),
        item("c", 0n),
        item("d", 10n),
      ],
    });

    expect(preview.changes).toEqual([]);
    expect(preview.skipped.map((s) => s.reason)).toEqual([
      "excluded",
      "already_effective",
      "no_price",
      "unchanged",
    ]);
  });

  it("never reaches back into recorded time", () => {
    expect(() =>
      previewIndexation({
        effectiveOn: "2026-12-01",
        today: "2026-12-13",
        rate: "0.03",
        items: [],
      }),
    ).toThrow(/never change/);
    expect(() =>
      previewIndexation({
        effectiveOn: "2027-01-01",
        today: "2026-12-13",
        rate: "x",
        items: [],
      }),
    ).toThrow(RangeError);
  });
});
