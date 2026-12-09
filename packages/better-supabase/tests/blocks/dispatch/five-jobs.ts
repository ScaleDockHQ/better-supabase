import type { RouteRequest } from "../../../src/core/route-optimizer.ts";

const at = (time: string): Temporal.Instant =>
  Temporal.Instant.from(`2030-01-07T${time}:00Z`);

const stop = (
  id: string,
  longitude: number,
  opens: string,
  closes: string,
): RouteRequest["stops"][number] => ({
  id,
  point: { latitude: 52, longitude },
  durationMinutes: 30,
  window: { opensAt: at(opens), closesAt: at(closes) },
});

/**
 * Five jobs on a line east of the depot. Driving to the nearest one first
 * misses windows; only the reverse order keeps them all.
 */
export const FIVE_JOBS: RouteRequest = {
  start: { latitude: 52, longitude: 5 },
  departAt: at("08:00"),
  stops: [
    stop("a", 5.05, "10:30", "11:30"),
    stop("b", 5.1, "10:00", "11:00"),
    stop("c", 5.15, "09:30", "10:30"),
    stop("d", 5.2, "09:00", "10:00"),
    stop("e", 5.25, "08:00", "09:00"),
  ],
};
