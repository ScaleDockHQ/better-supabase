import { describe, expect, it } from "vitest";

import type { RouteRequest } from "../../src/core/route-optimizer.ts";

import {
  estimateLegs,
  nearestNeighbourOptimizer,
  optimizeStops,
  scheduleRoute,
} from "../../src/core/route-optimizer.ts";
import { FIVE_JOBS } from "../blocks/dispatch/five-jobs.ts";

const at = (time: string): Temporal.Instant =>
  Temporal.Instant.from(`2030-01-07T${time}:00Z`);

describe("route time windows", () => {
  it("orders five jobs so every window is kept, with travel per leg", async () => {
    const result = await optimizeStops(nearestNeighbourOptimizer(), FIVE_JOBS);

    expect(result.source).toBe("optimizer");
    // The nearest job first would miss b's window, so the far end goes first.
    expect(result.order).toEqual(["e", "d", "c", "b", "a"]);
    expect(result.schedule.map((timing) => timing.late)).toEqual([
      false,
      false,
      false,
      false,
      false,
    ]);
    expect(result.legs.map((leg) => leg.stopId)).toEqual([
      "e",
      "d",
      "c",
      "b",
      "a",
    ]);
    // 17 km at 30 km/h to the first job, then 3.4 km hops.
    expect(
      result.legs.map((leg) => Math.round(leg.durationSeconds / 60)),
    ).toEqual([34, 7, 7, 7, 7]);
    expect(result.schedule[0]?.arriveAt.toString()).toBe(
      "2030-01-07T08:34:14Z",
    );
    expect(result.distanceMeters).toBe(
      result.legs.reduce((sum, leg) => sum + leg.distanceMeters, 0),
    );
  });

  it("waits for a window to open and flags a stop it cannot reach in time", () => {
    const request: RouteRequest = {
      start: { latitude: 52, longitude: 5 },
      departAt: at("08:00"),
      stops: [
        {
          id: "early",
          point: { latitude: 52, longitude: 5.05 },
          durationMinutes: 60,
          window: { opensAt: at("09:00"), closesAt: at("10:00") },
        },
        {
          id: "tight",
          point: { latitude: 52, longitude: 5.1 },
          window: { opensAt: at("08:00"), closesAt: at("08:10") },
        },
      ],
    };

    const timing = scheduleRoute(
      request,
      ["early", "tight"],
      estimateLegs(request, ["early", "tight"]),
    );

    expect(timing[0]?.startAt.toString()).toBe("2030-01-07T09:00:00Z");
    expect(timing[0]?.late).toBe(false);
    expect(timing[1]?.late).toBe(true);
  });

  it("orders a long day greedily by the stop that can start soonest", async () => {
    const stops = Array.from({ length: 10 }, (_, index) => ({
      id: `s${String(index)}`,
      point: { latitude: 52, longitude: 5 + (10 - index) * 0.01 },
      durationMinutes: 10,
      window: {
        opensAt: at(`${String(8 + Math.floor(index / 2)).padStart(2, "0")}:00`),
        closesAt: at(
          `${String(11 + Math.floor(index / 2)).padStart(2, "0")}:30`,
        ),
      },
    }));

    const result = await optimizeStops(nearestNeighbourOptimizer(), {
      start: { latitude: 52, longitude: 5 },
      stops,
    });

    expect(result.order).toHaveLength(10);
    expect(new Set(result.order).size).toBe(10);
    expect(result.schedule.every((timing) => !timing.late)).toBe(true);
    // The stops that open first are visited first.
    expect(result.order.slice(0, 2).toSorted()).toEqual(["s0", "s1"]);
  });

  it("keeps a plain route without windows or a clock unchanged", async () => {
    const result = await optimizeStops(nearestNeighbourOptimizer(), {
      start: { latitude: 52, longitude: 5 },
      stops: [
        { id: "far", point: { latitude: 52.5, longitude: 5.5 } },
        { id: "near", point: { latitude: 52.01, longitude: 5.01 } },
      ],
    });

    expect(result.order).toEqual(["near", "far"]);
    expect(result.schedule).toEqual([]);
    expect(result.legs).toHaveLength(2);
  });
});
