import { describe, expect, it } from "vitest";

import {
  backfillLine,
  backfillSeededMetrics,
} from "../../../src/cli/seeds/metrics.ts";
import { fakeSql } from "../fixtures/fake-sql.ts";

const FN = '"better_supabase"."metrics_backfill"';

describe("backfillSeededMetrics", () => {
  it("backfills each organization and carries on with the unfinished metrics", async () => {
    let orders = 0;

    const fake = fakeSql([
      [
        (call) => call.values[0] === null,
        [
          {
            result: {
              metrics: [
                {
                  metric: "orders",
                  complete: false,
                  before: "2025-01-01T00:00:00Z",
                },
                { metric: "revenue", complete: true, before: null },
              ],
            },
          },
        ],
      ],
      [
        (call) => call.values[0] === "orders",
        () => {
          orders += 1;

          return [
            {
              result: {
                metrics: [
                  {
                    metric: "orders",
                    complete: orders > 1,
                    before: orders > 1 ? null : "2024-01-01T00:00:00Z",
                  },
                ],
              },
            },
          ];
        },
      ],
    ]);

    const unfinished = await backfillSeededMetrics(fake.pg, FN, ["t1"]);

    expect(unfinished).toEqual([]);
    expect(fake.calls.map((call) => call.values.slice(0, 2))).toEqual([
      [null, "t1"],
      ["orders", "t1"],
      ["orders", "t1"],
    ]);
    expect(fake.calls[1]?.values[2]).toBe("2025-01-01T00:00:00Z");
    expect(fake.calls[2]?.values[2]).toBe("2024-01-01T00:00:00Z");
    expect(fake.texts()[0]).toBe(`select ${FN}($1, $2, $3, null) as result`);
  });

  it("stops after its call budget and names what is left", async () => {
    const fake = fakeSql([
      [
        () => true,
        [
          {
            result: {
              metrics: [
                {
                  metric: "orders",
                  complete: false,
                  before: "2020-01-01T00:00:00Z",
                },
              ],
            },
          },
        ],
      ],
    ]);

    const unfinished = await backfillSeededMetrics(fake.pg, FN, [null]);

    expect(unfinished).toEqual(["orders"]);
    expect(fake.calls).toHaveLength(50);
    expect(backfillLine(unfinished)).toContain("orders");
    expect(backfillLine([])).toBe("Rolled up the metrics for the seeded rows.");
  });
});
