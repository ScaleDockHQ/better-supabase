import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import { openRouteServiceOptimizer } from "../../../src/blocks/dispatch/index.ts";
import { optimizeStops } from "../../../src/core/route-optimizer.ts";
import { FIVE_JOBS } from "./five-jobs.ts";

const recorded = (name: string): unknown =>
  JSON.parse(
    readFileSync(new URL(`recorded/${name}`, import.meta.url), "utf-8"),
  );

/** Replays one recorded exchange and keeps what the adapter sent. */
function replay(answer: Response) {
  const sent: { url: string; init: RequestInit }[] = [];

  return {
    sent,
    fetch: ((url: string, init: RequestInit) => {
      sent.push({ url, init });

      return Promise.resolve(answer);
    }) as typeof fetch,
  };
}

describe("openRouteServiceOptimizer", () => {
  it("sends jobs with service times and windows and reads the legs back", async () => {
    const http = replay(
      Response.json(recorded("ors-optimization-response.json")),
    );

    const optimizer = openRouteServiceOptimizer({
      apiKey: "key-1",
      fetch: http.fetch,
    });

    const result = await optimizeStops(optimizer, FIVE_JOBS);

    expect(http.sent[0]?.url).toBe(
      "https://api.openrouteservice.org/optimization",
    );
    expect(http.sent[0]?.init.headers).toMatchObject({
      authorization: "key-1",
    });
    expect(JSON.parse(String(http.sent[0]?.init.body))).toEqual(
      recorded("ors-optimization-request.json"),
    );

    expect(result.source).toBe("optimizer");
    expect(result.order).toEqual(["e", "d", "c", "b", "a"]);
    expect(
      result.legs.map((leg) => Math.round(leg.durationSeconds / 60)),
    ).toEqual([44, 7, 4, 5, 5]);
    expect(result.legs.map((leg) => leg.stopId)).toEqual([
      "e",
      "d",
      "c",
      "b",
      "a",
    ]);
    expect(result.distanceMeters).toBe(33_000);
    expect(result.durationSeconds).toBe(3900);
    expect(result.schedule.some((timing) => timing.late)).toBe(false);
  });

  it("falls back to nearest neighbour when the service fails or leaves stops out", async () => {
    const failing = await optimizeStops(
      openRouteServiceOptimizer({
        fetch: replay(new Response("no", { status: 429 })).fetch,
      }),
      FIVE_JOBS,
    );

    const unassigned = await optimizeStops(
      openRouteServiceOptimizer({
        fetch: replay(
          Response.json({ routes: [{ steps: [] }], unassigned: [{ id: 2 }] }),
        ).fetch,
      }),
      FIVE_JOBS,
    );

    const open = await optimizeStops(openRouteServiceOptimizer(), {
      stops: FIVE_JOBS.stops,
    });

    expect(failing).toMatchObject({
      source: "fallback",
      fallbackReason: "OpenRouteService answered 429",
    });
    expect(unassigned.fallbackReason).toBe(
      "OpenRouteService left 1 stops unassigned",
    );
    expect(open.fallbackReason).toBe(
      "OpenRouteService needs a start or an end location",
    );
    // The fallback still respects the windows.
    expect(failing.order).toEqual(["e", "d", "c", "b", "a"]);
    expect(failing.schedule.some((timing) => timing.late)).toBe(false);
  });
});
