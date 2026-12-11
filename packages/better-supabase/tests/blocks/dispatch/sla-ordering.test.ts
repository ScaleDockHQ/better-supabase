import { describe, expect, it } from "vitest";

import {
  slaMinutesLeft,
  slaWeightedOptimizer,
} from "../../../src/blocks/dispatch/index.ts";
import {
  nearestNeighbourOptimizer,
  optimizeStops,
} from "../../../src/core/route-optimizer.ts";

const NOW = Temporal.Instant.from("2030-01-07T08:00:00Z");

const minutes = (count: number): Temporal.Instant =>
  NOW.add({ minutes: count });

// Five stops on a line east of the depot; nearest neighbour drives a, b, c, d, e.
const stops = ["a", "b", "c", "d", "e"].map((id, index) => ({
  id,
  point: { latitude: 52, longitude: 5.05 + index * 0.05 },
}));

const start = { latitude: 52, longitude: 5 };

function ranked(
  deadlines: Record<string, number>,
  extra: { urgentWithinMinutes?: number } = {},
) {
  return optimizeStops(
    slaWeightedOptimizer(nearestNeighbourOptimizer(), {
      deadlineOf: (id) =>
        deadlines[id] === undefined ? undefined : minutes(deadlines[id]),
      now: () => NOW,
      ...extra,
    }),
    { start, stops },
  );
}

describe("slaMinutesLeft", () => {
  it("is negative once the deadline has passed", () => {
    expect(slaMinutesLeft(minutes(-15), NOW)).toBe(-15);
    expect(slaMinutesLeft(minutes(90), NOW)).toBe(90);
  });
});

describe("slaWeightedOptimizer", () => {
  it("keeps the optimizer's order when no stop is urgent", async () => {
    const result = await ranked({ e: 600 });

    expect(result.order).toEqual(["a", "b", "c", "d", "e"]);
    expect(result.source).toBe("optimizer");
  });

  it("drives to the stop with the least SLA time left first", async () => {
    const result = await ranked({ e: 30, c: 60 });

    expect(result.order.slice(0, 2)).toEqual(["e", "c"]);
    // The rest is ordered from the last urgent stop, c: b first (the
    // earlier of two equally close stops), then a, then d.
    expect(result.order.slice(2)).toEqual(["b", "a", "d"]);
  });

  it("puts a stop past its deadline before one that is merely close", async () => {
    const result = await ranked({ a: 10, d: -20 });

    expect(result.order.slice(0, 2)).toEqual(["d", "a"]);
  });

  it("leaves stops with a distant SLA to the optimizer", async () => {
    const result = await ranked({ c: 20, a: 500 }, { urgentWithinMinutes: 60 });

    expect(result.order[0]).toBe("c");
    expect(result.order).toHaveLength(5);
  });

  it("reports a leg per stop", async () => {
    const result = await ranked({ e: 30 });

    expect(result.legs).toHaveLength(5);
    expect(result.legs[0]?.stopId).toBe("e");
    expect(result.legs[1]?.stopId).toBeDefined();
  });

  it("names itself after the wrapped optimizer", () => {
    const wrapped = slaWeightedOptimizer(nearestNeighbourOptimizer(), {
      deadlineOf: () => undefined,
    });

    expect(wrapped.name).toBe("sla-weighted(nearest-neighbour)");
    expect(wrapped.apiVersion).toBe(1);
  });
});
