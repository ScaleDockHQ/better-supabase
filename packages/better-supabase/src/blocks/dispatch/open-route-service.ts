import type {
  RouteLeg,
  RouteOptimization,
  RouteOptimizer,
  RoutePoint,
  RouteRequest,
} from "../../core/route-optimizer.ts";

import { distanceMeters } from "../../core/route-optimizer.ts";

const DEFAULT_URL = "https://api.openrouteservice.org/optimization";

export interface OpenRouteServiceOptions {
  /** Sent as the `Authorization` header. Self-hosted instances need none. */
  readonly apiKey?: string;
  /** The optimization endpoint. Default: the public OpenRouteService API. */
  readonly url?: string;
  /** The routing profile, such as `driving-car` (the default) or `driving-hgv`. */
  readonly profile?: string;
  /** Extra headers on the request. */
  readonly headers?: Readonly<Record<string, string>>;
  /** Default: the global `fetch`. */
  readonly fetch?: typeof fetch;
}

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null;

const finite = (value: unknown): number | undefined =>
  typeof value === "number" && Number.isFinite(value) ? value : undefined;

/** OpenRouteService takes `[longitude, latitude]`. */
const lonLat = (point: RoutePoint): [number, number] => [
  point.longitude,
  point.latitude,
];

/** The request body for OpenRouteService's optimization endpoint (VROOM). */
export function openRouteServiceBody(
  request: RouteRequest,
  profile = "driving-car",
): Record<string, unknown> {
  if (request.start === undefined && request.end === undefined) {
    throw new TypeError("OpenRouteService needs a start or an end location");
  }

  // Times go in as seconds from the departure, the first window's opening when
  // the request has no departure time.
  const opens = request.stops.flatMap((stop) =>
    stop.window === undefined ? [] : [stop.window.opensAt.epochMilliseconds],
  );

  const base =
    request.departAt?.epochMilliseconds ??
    (opens.length === 0 ? 0 : Math.min(...opens));

  const seconds = (instant: Temporal.Instant): number =>
    Math.max(0, Math.round((instant.epochMilliseconds - base) / 1000));

  return {
    jobs: request.stops.map((stop, index) => ({
      id: index + 1,
      location: lonLat(stop.point),
      service: Math.round((stop.durationMinutes ?? 0) * 60),
      ...(stop.window === undefined
        ? {}
        : {
            time_windows: [
              [seconds(stop.window.opensAt), seconds(stop.window.closesAt)],
            ],
          }),
    })),
    vehicles: [
      {
        id: 1,
        profile,
        ...(request.start === undefined
          ? {}
          : { start: lonLat(request.start) }),
        ...(request.end === undefined ? {} : { end: lonLat(request.end) }),
      },
    ],
  };
}

/** Parses a VROOM answer into the port's order and legs. */
export function parseOpenRouteServiceAnswer(
  request: RouteRequest,
  body: unknown,
): RouteOptimization {
  if (!isRecord(body) || !Array.isArray(body["routes"])) {
    throw new TypeError("OpenRouteService answered without routes");
  }

  const unassigned = body["unassigned"];

  if (Array.isArray(unassigned) && unassigned.length > 0) {
    throw new Error(
      `OpenRouteService left ${String(unassigned.length)} stops unassigned`,
    );
  }

  const route: unknown = body["routes"][0];
  const steps: unknown = isRecord(route) ? route["steps"] : undefined;

  if (!Array.isArray(steps)) {
    throw new TypeError("OpenRouteService answered a route without steps");
  }

  const points = new Map(request.stops.map((stop) => [stop.id, stop.point]));
  const ids = request.stops.map((stop) => stop.id);
  const order: string[] = [];
  const legs: RouteLeg[] = [];
  let seconds = 0;
  let meters = 0;
  let previous = request.start;

  // SAFETY: `Array.isArray` checked it; each item is checked below.
  for (const step of steps as unknown[]) {
    if (!isRecord(step)) {
      continue;
    }

    const type = step["type"];
    const duration = finite(step["duration"]);

    if (duration === undefined || (type !== "job" && type !== "end")) {
      continue;
    }

    const distance = finite(step["distance"]);
    const id = type === "job" ? ids[(finite(step["id"]) ?? 0) - 1] : undefined;
    const target = id === undefined ? request.end : points.get(id);

    if (type === "job" && id === undefined) {
      throw new TypeError("OpenRouteService answered an unknown job");
    }

    const legSeconds = Math.max(0, Math.round(duration - seconds));

    const legMeters =
      distance === undefined
        ? previous === undefined || target === undefined
          ? 0
          : Math.round(distanceMeters(previous, target))
        : Math.max(0, Math.round(distance - meters));

    seconds = duration;
    meters = distance ?? meters + legMeters;
    previous = target ?? previous;
    legs.push({
      ...(id === undefined ? {} : { stopId: id }),
      distanceMeters: legMeters,
      durationSeconds: legSeconds,
    });

    if (id !== undefined) {
      order.push(id);
    }
  }

  return {
    order,
    legs,
    distanceMeters: legs.reduce((sum, leg) => sum + leg.distanceMeters, 0),
    durationSeconds: legs.reduce((sum, leg) => sum + leg.durationSeconds, 0),
  };
}

/**
 * A `RouteOptimizer` backed by OpenRouteService's optimization endpoint, which
 * wraps VROOM. It sends the stops with their service times and time windows,
 * one vehicle from `start` to `end`, and reads the order and the travel per leg
 * back. The route needs a `start` or an `end`. Stops the service leaves
 * unassigned, such as ones no window allows, throw, so `optimizeStops` then
 * falls back to nearest neighbour.
 */
export function openRouteServiceOptimizer(
  options: OpenRouteServiceOptions = {},
): RouteOptimizer {
  return {
    apiVersion: 1,
    name: "openrouteservice",
    async optimize(request) {
      if (request.stops.length === 0) {
        return { order: [], legs: [] };
      }

      const response = await (options.fetch ?? fetch)(
        options.url ?? DEFAULT_URL,
        {
          method: "POST",
          headers: {
            "content-type": "application/json",
            ...(options.apiKey === undefined
              ? {}
              : { authorization: options.apiKey }),
            ...options.headers,
          },
          body: JSON.stringify(openRouteServiceBody(request, options.profile)),
        },
      );

      if (!response.ok) {
        throw new Error(`OpenRouteService answered ${String(response.status)}`);
      }

      return parseOpenRouteServiceAnswer(request, await response.json());
    },
  };
}
