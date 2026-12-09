/** A place on the map, in decimal degrees (WGS 84). */
import { portOf } from "./block-helpers.ts";
import { temporal } from "./temporal-required.ts";

export interface RoutePoint {
  readonly latitude: number;
  readonly longitude: number;
}

/** When a stop can be served: service starts no earlier than `opensAt`. */
export interface RouteWindow {
  readonly opensAt: Temporal.Instant;
  /** Service has to start by this time. */
  readonly closesAt: Temporal.Instant;
}

export interface RouteStop {
  /** A work order id or a booking id; the optimizer returns these back. */
  readonly id: string;
  readonly point: RoutePoint;
  /** Time spent at the stop, used to fit visits into a shift. */
  readonly durationMinutes?: number;
  /** When the stop can be served. Left out: any time. */
  readonly window?: RouteWindow;
}

export interface RouteRequest {
  /** Where the day starts, such as the depot or the first client's home. */
  readonly start?: RoutePoint;
  /** Where the day ends; the route is open-ended when it is left out. */
  readonly end?: RoutePoint;
  readonly stops: readonly RouteStop[];
  /**
   * When the technician leaves the start. Left out: the earliest window
   * opening, and without windows no clock runs.
   */
  readonly departAt?: Temporal.Instant;
  /** Straight-line travel speed for estimates. Default 30 km/h. */
  readonly averageSpeedKmh?: number;
}

/** The travel into one stop, or (without `stopId`) from the last stop to `end`. */
export interface RouteLeg {
  /** The stop the leg arrives at; left out for the leg to the route's end. */
  readonly stopId?: string;
  readonly distanceMeters: number;
  readonly durationSeconds: number;
}

export interface RouteOptimization {
  /** Every stop id of the request exactly once, in driving order. */
  readonly order: readonly string[];
  readonly distanceMeters?: number;
  readonly durationSeconds?: number;
  /**
   * The travel per leg, in driving order: one leg per stop, plus a last one to
   * `end` when the request has one. Left out, `optimizeStops` estimates it.
   */
  readonly legs?: readonly RouteLeg[];
}

/** Where the clock stands at one stop of a planned route. */
export interface RouteStopTiming {
  readonly stopId: string;
  readonly arriveAt: Temporal.Instant;
  /** Service starts: `arriveAt`, or the window's opening when that is later. */
  readonly startAt: Temporal.Instant;
  readonly leaveAt: Temporal.Instant;
  /** `true` when service starts after the window closes. */
  readonly late: boolean;
}

/**
 * Orders the stops of a route. Versioned: a breaking change ships a new
 * `apiVersion`. `better-supabase` bundles `nearestNeighbourOptimizer` and
 * `fetchRouteOptimizer`; a package for a routing service implements the port or
 * points `fetchRouteOptimizer` at it.
 */
export interface RouteOptimizer {
  readonly apiVersion: 1;
  /** The optimizer's name, such as `nearest-neighbour`. */
  readonly name: string;
  optimize(request: RouteRequest): Promise<RouteOptimization>;
}

/** Checks the optimizer's `apiVersion` before using it. */
export function routeOptimizerOf(optimizer: RouteOptimizer): RouteOptimizer {
  portOf(`route optimizer "${optimizer.name}"`, "route optimizer", optimizer);

  return optimizer;
}

const EARTH_RADIUS_METERS = 6_371_008.8;

const radians = (degrees: number): number => (degrees * Math.PI) / 180;

/** The great-circle distance between two points, in meters. */
export function distanceMeters(from: RoutePoint, to: RoutePoint): number {
  const dLat = radians(to.latitude - from.latitude);
  const dLon = radians(to.longitude - from.longitude);

  const a =
    Math.sin(dLat / 2) ** 2 +
    Math.cos(radians(from.latitude)) *
      Math.cos(radians(to.latitude)) *
      Math.sin(dLon / 2) ** 2;

  return 2 * EARTH_RADIUS_METERS * Math.asin(Math.min(1, Math.sqrt(a)));
}

/** The straight-line length of a route in the order given, in meters. */
export function routeLengthMeters(
  request: RouteRequest,
  order: readonly string[],
): number {
  const byId = new Map(request.stops.map((stop) => [stop.id, stop.point]));
  let previous = request.start;
  let total = 0;

  for (const id of order) {
    const point = byId.get(id);

    if (point === undefined) {
      continue;
    }

    if (previous !== undefined) {
      total += distanceMeters(previous, point);
    }

    previous = point;
  }

  if (request.end !== undefined && previous !== undefined) {
    total += distanceMeters(previous, request.end);
  }

  return total;
}

/**
 * The fallback optimizer: from the start (or the first stop) it always drives
 * to the closest stop left. Ties go to the earlier stop in the request, so the
 * order is stable. It needs no network and no service.
 */
export function nearestNeighbourOptimizer(): RouteOptimizer {
  return {
    apiVersion: 1,
    name: "nearest-neighbour",
    optimize: (request) => Promise.resolve(nearestNeighbour(request)),
  };
}

const DEFAULT_SPEED_KMH = 30;

const metersPerSecondOf = (request: RouteRequest): number =>
  ((request.averageSpeedKmh ?? DEFAULT_SPEED_KMH) * 1000) / 3600;

/** The straight-line legs of `order`, travel at the request's speed. */
export function estimateLegs(
  request: RouteRequest,
  order: readonly string[],
): RouteLeg[] {
  const byId = new Map(request.stops.map((stop) => [stop.id, stop.point]));
  const speed = metersPerSecondOf(request);
  const legs: RouteLeg[] = [];
  let previous = request.start;

  const leg = (to: RoutePoint, stopId?: string): RouteLeg => {
    const meters =
      previous === undefined ? 0 : Math.round(distanceMeters(previous, to));

    return {
      ...(stopId === undefined ? {} : { stopId }),
      distanceMeters: meters,
      durationSeconds: Math.round(meters / speed),
    };
  };

  for (const id of order) {
    const point = byId.get(id);

    if (point === undefined) {
      continue;
    }

    legs.push(leg(point, id));
    previous = point;
  }

  if (request.end !== undefined && previous !== undefined) {
    legs.push(leg(request.end));
  }

  return legs;
}

const hasWindows = (request: RouteRequest): boolean =>
  request.stops.some((stop) => stop.window !== undefined);

/** The clock a route starts on, in epoch seconds, or `undefined` for none. */
function clockStartOf(request: RouteRequest): number | undefined {
  if (request.departAt !== undefined) {
    return request.departAt.epochMilliseconds / 1000;
  }

  const opens = request.stops.flatMap((stop) =>
    stop.window === undefined ? [] : [stop.window.opensAt.epochMilliseconds],
  );

  return opens.length === 0 ? undefined : Math.min(...opens) / 1000;
}

/**
 * Walks the clock along `order` with the legs given: travel, a wait until the
 * window opens, then the stop's length. Empty when the request has neither a
 * departure time nor a window.
 */
export function scheduleRoute(
  request: RouteRequest,
  order: readonly string[],
  legs: readonly RouteLeg[],
): RouteStopTiming[] {
  const begin = clockStartOf(request);

  if (begin === undefined) {
    return [];
  }

  const byId = new Map(request.stops.map((stop) => [stop.id, stop]));
  const travel = new Map(legs.map((leg) => [leg.stopId, leg.durationSeconds]));
  const timings: RouteStopTiming[] = [];
  let clock = begin;

  for (const id of order) {
    const stop = byId.get(id);

    if (stop === undefined) {
      continue;
    }

    const arrive = clock + (travel.get(id) ?? 0);

    const opens = stop.window
      ? stop.window.opensAt.epochMilliseconds / 1000
      : 0;

    const start = Math.max(arrive, opens);

    const late =
      stop.window !== undefined &&
      start > stop.window.closesAt.epochMilliseconds / 1000;

    const leave = start + (stop.durationMinutes ?? 0) * 60;

    const instant = (seconds: number): Temporal.Instant =>
      temporal().Instant.fromEpochMilliseconds(Math.round(seconds * 1000));

    timings.push({
      stopId: id,
      arriveAt: instant(arrive),
      startAt: instant(start),
      leaveAt: instant(leave),
      late,
    });
    clock = leave;
  }

  return timings;
}

const WINDOW_SEARCH_LIMIT = 8;

/**
 * Orders stops with time windows. Up to eight stops it tries every order and
 * keeps the one with the fewest late stops, then the shortest travel; beyond
 * that it drives to the stop that can start soonest.
 */
function windowedOrder(request: RouteRequest): string[] {
  const begin = clockStartOf(request) ?? 0;
  const speed = metersPerSecondOf(request);
  const stops = request.stops;

  const open = (index: number): number => {
    const window = stops[index]?.window;

    return window ? window.opensAt.epochMilliseconds / 1000 : -Infinity;
  };

  const close = (index: number): number => {
    const window = stops[index]?.window;

    return window ? window.closesAt.epochMilliseconds / 1000 : Infinity;
  };

  const travelTo = (from: RoutePoint | undefined, index: number): number => {
    const point = stops[index]?.point;

    return from === undefined || point === undefined
      ? 0
      : distanceMeters(from, point) / speed;
  };

  const serviceOf = (index: number): number =>
    (stops[index]?.durationMinutes ?? 0) * 60;

  const pointOf = (index: number): RoutePoint | undefined =>
    stops[index]?.point;

  if (stops.length > WINDOW_SEARCH_LIMIT) {
    const left = stops.map((_, index) => index);
    const order: number[] = [];
    let clock = begin;
    let at = request.start;

    while (left.length > 0) {
      let best = 0;
      let bestStart = Infinity;
      let bestLate = true;

      for (const [slot, index] of left.entries()) {
        const start = Math.max(clock + travelTo(at, index), open(index));
        const late = start > close(index);

        if ((bestLate && !late) || (late === bestLate && start < bestStart)) {
          best = slot;
          bestStart = start;
          bestLate = late;
        }
      }

      const [index] = left.splice(best, 1);

      // SAFETY: `best` indexes a non-empty `left`.
      const next = index!;

      order.push(next);
      clock = bestStart + serviceOf(next);
      at = pointOf(next);
    }

    return order.map((index) => stops[index]!.id);
  }

  let bestOrder: number[] = [];
  let bestLate = Infinity;
  let bestTravel = Infinity;
  const used = Array.from({ length: stops.length }, () => false);
  const path: number[] = [];

  const walk = (
    clock: number,
    at: RoutePoint | undefined,
    late: number,
    travel: number,
  ): void => {
    if (late > bestLate || (late === bestLate && travel >= bestTravel)) {
      return;
    }

    if (path.length === stops.length) {
      bestOrder = [...path];
      bestLate = late;
      bestTravel = travel;

      return;
    }

    for (let index = 0; index < stops.length; index += 1) {
      if (used[index]) {
        continue;
      }

      const drive = travelTo(at, index);
      const start = Math.max(clock + drive, open(index));

      used[index] = true;
      path.push(index);
      walk(
        start + serviceOf(index),
        pointOf(index),
        late + (start > close(index) ? 1 : 0),
        travel + drive,
      );
      path.pop();
      used[index] = false;
    }
  };

  walk(begin, request.start, 0, 0);

  return bestOrder.map((index) => stops[index]!.id);
}

function nearestNeighbour(request: RouteRequest): RouteOptimization {
  if (hasWindows(request)) {
    const order = windowedOrder(request);

    return withTotals(order, estimateLegs(request, order));
  }

  const left = [...request.stops];
  const order: string[] = [];
  let current: RoutePoint | undefined = request.start;

  while (left.length > 0) {
    let best = 0;

    if (current !== undefined) {
      let bestDistance = Number.POSITIVE_INFINITY;

      for (const [index, stop] of left.entries()) {
        const distance = distanceMeters(current, stop.point);

        if (distance < bestDistance) {
          best = index;
          bestDistance = distance;
        }
      }
    }

    const [next] = left.splice(best, 1);

    // SAFETY: `best` indexes a non-empty `left`.
    const stop = next!;

    order.push(stop.id);
    current = stop.point;
  }

  return withTotals(order, estimateLegs(request, order));
}

function withTotals(
  order: readonly string[],
  legs: readonly RouteLeg[],
): RouteOptimization {
  return {
    order,
    legs,
    distanceMeters: legs.reduce((sum, leg) => sum + leg.distanceMeters, 0),
    durationSeconds: legs.reduce((sum, leg) => sum + leg.durationSeconds, 0),
  };
}

export interface FetchRouteOptimizerOptions {
  /** The service endpoint; it receives a POST with the request as JSON. */
  readonly url: string;
  readonly headers?: Readonly<Record<string, string>>;
  /** Default: the global `fetch`. */
  readonly fetch?: typeof fetch;
  /** The name kept in results. Default `http`. */
  readonly name?: string;
}

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null;

const optionalNumber = (value: unknown): number | undefined =>
  typeof value === "number" && Number.isFinite(value) ? value : undefined;

/**
 * An optimizer that posts the request as JSON to a routing service and reads `{
 * order, distanceMeters?, durationSeconds? }` back. The order has to list every
 * stop once; anything else throws, and `optimizeStops` then falls back.
 */
export function fetchRouteOptimizer(
  options: FetchRouteOptimizerOptions,
): RouteOptimizer {
  return {
    apiVersion: 1,
    name: options.name ?? "http",
    async optimize(request) {
      const response = await (options.fetch ?? fetch)(options.url, {
        method: "POST",
        headers: { "content-type": "application/json", ...options.headers },
        body: JSON.stringify(request),
      });

      if (!response.ok) {
        throw new Error(`route optimizer answered ${response.status}`);
      }

      const body: unknown = await response.json();

      if (!isRecord(body) || !Array.isArray(body["order"])) {
        throw new TypeError("route optimizer answered without an order");
      }

      const order = body["order"].map(String);
      const distance = optionalNumber(body["distanceMeters"]);
      const duration = optionalNumber(body["durationSeconds"]);

      return {
        order,
        ...(distance === undefined ? {} : { distanceMeters: distance }),
        ...(duration === undefined ? {} : { durationSeconds: duration }),
      };
    },
  };
}

export interface OptimizedStops extends RouteOptimization {
  /** The travel per leg: the optimizer's, or a straight-line estimate. */
  readonly legs: readonly RouteLeg[];
  /** The clock along the order; empty without a departure time or window. */
  readonly schedule: readonly RouteStopTiming[];
  /** `fallback` when the optimizer failed or answered an invalid order. */
  readonly source: "optimizer" | "fallback";
  /** Why the fallback ran. */
  readonly fallbackReason?: string;
}

function isPermutation(
  request: RouteRequest,
  order: readonly string[],
): boolean {
  const ids = new Set(request.stops.map((stop) => stop.id));

  return (
    order.length === request.stops.length &&
    new Set(order).size === order.length &&
    order.every((id) => ids.has(id))
  );
}

/**
 * Orders the stops with `optimizer` and never throws: a failing optimizer, or
 * one whose order drops, repeats or invents a stop, gives the nearest-neighbour
 * order with `source: "fallback"` and the reason.
 */
export async function optimizeStops(
  optimizer: RouteOptimizer,
  request: RouteRequest,
): Promise<OptimizedStops> {
  let reason: string;

  try {
    const answer = await routeOptimizerOf(optimizer).optimize(request);

    if (isPermutation(request, answer.order)) {
      return completed(request, answer, "optimizer");
    }

    reason = `optimizer "${optimizer.name}" returned an order that is not the request's stops`;
  } catch (error) {
    reason = error instanceof Error ? error.message : String(error);
  }

  return {
    ...completed(request, nearestNeighbour(request), "fallback"),
    fallbackReason: reason,
  };
}

const sound = (request: RouteRequest, legs: readonly RouteLeg[]): boolean =>
  legs.length >= request.stops.length;

/** Fills in the legs, totals and clock an optimizer left out. */
function completed(
  request: RouteRequest,
  answer: RouteOptimization,
  source: OptimizedStops["source"],
): OptimizedStops {
  const legs =
    answer.legs !== undefined && sound(request, answer.legs)
      ? answer.legs
      : estimateLegs(request, answer.order);

  return {
    ...answer,
    legs,
    distanceMeters:
      answer.distanceMeters ??
      legs.reduce((sum, l) => sum + l.distanceMeters, 0),
    durationSeconds:
      answer.durationSeconds ??
      legs.reduce((sum, l) => sum + l.durationSeconds, 0),
    schedule: scheduleRoute(request, answer.order, legs),
    source,
  };
}

/** A home-care visit: a booking with a place and a length. */
export interface VisitStop extends RouteStop {
  readonly durationMinutes: number;
}

export interface VisitShift {
  readonly startsAt: Temporal.Instant;
  readonly endsAt: Temporal.Instant;
}

export interface PlanVisitsOptions {
  /** Default: `nearestNeighbourOptimizer()`. */
  readonly optimizer?: RouteOptimizer;
  readonly start?: RoutePoint;
  readonly end?: RoutePoint;
  /** Straight-line travel speed. Default 30 km/h. */
  readonly averageSpeedKmh?: number;
}

export interface PlannedVisit {
  readonly id: string;
  readonly arriveAt: Temporal.Instant;
  readonly leaveAt: Temporal.Instant;
  /** `false` when the visit ends after the shift does. */
  readonly withinShift: boolean;
}

export interface PlannedVisits {
  readonly optimization: OptimizedStops;
  readonly visits: readonly PlannedVisit[];
}

/**
 * Orders the visits of one caregiver's shift and walks the shift clock along
 * the order: travel at `averageSpeedKmh`, then the visit's length. Visits that
 * end after the shift stay in the list with `withinShift: false`, so a planner
 * can move them to another shift.
 */
export async function planVisits(
  shift: VisitShift,
  stops: readonly VisitStop[],
  options: PlanVisitsOptions = {},
): Promise<PlannedVisits> {
  const request: RouteRequest = {
    stops,
    ...(options.start === undefined ? {} : { start: options.start }),
    ...(options.end === undefined ? {} : { end: options.end }),
  };

  const optimization = await optimizeStops(
    options.optimizer ?? nearestNeighbourOptimizer(),
    request,
  );

  const metersPerSecond = ((options.averageSpeedKmh ?? 30) * 1000) / 3600;
  const byId = new Map(stops.map((stop) => [stop.id, stop]));
  const visits: PlannedVisit[] = [];
  let clock = shift.startsAt;
  let previous = options.start;

  for (const id of optimization.order) {
    // SAFETY: the order is a permutation of the request's stops.
    const stop = byId.get(id)!;

    const travel =
      previous === undefined
        ? 0
        : Math.round(distanceMeters(previous, stop.point) / metersPerSecond);

    const arriveAt = clock.add({ seconds: travel });
    const leaveAt = arriveAt.add({ minutes: stop.durationMinutes });

    visits.push({
      id,
      arriveAt,
      leaveAt,
      withinShift: leaveAt.epochNanoseconds <= shift.endsAt.epochNanoseconds,
    });
    clock = leaveAt;
    previous = stop.point;
  }

  return { optimization, visits };
}

/** What `optimizeLocated` takes besides the stops. */
export interface LocatedRouteOptions {
  /** Defaults to `nearestNeighbourOptimizer()`. */
  readonly optimizer?: RouteOptimizer;
  readonly start?: RoutePoint;
  readonly end?: RoutePoint;
  readonly departAt?: Temporal.Instant;
  readonly averageSpeedKmh?: number;
}

export interface LocatedRoute {
  readonly optimization: OptimizedStops;
  /** The optimized order, then the ids that have no location, in input order. */
  readonly order: readonly string[];
}

/**
 * Orders the stops that have a location and appends the ids in `allIds` that
 * don't, so a caller can save one complete order.
 */
export async function optimizeLocated(
  located: readonly RouteStop[],
  allIds: readonly string[],
  options: LocatedRouteOptions,
): Promise<LocatedRoute> {
  const placed = new Set(located.map((stop) => stop.id));
  const unplaced = allIds.filter((id) => !placed.has(id));

  const optimization = await optimizeStops(
    options.optimizer ?? nearestNeighbourOptimizer(),
    {
      stops: located,
      ...(options.start ? { start: options.start } : {}),
      ...(options.end ? { end: options.end } : {}),
      ...(options.departAt ? { departAt: options.departAt } : {}),
      ...(options.averageSpeedKmh
        ? { averageSpeedKmh: options.averageSpeedKmh }
        : {}),
    },
  );

  return { optimization, order: [...optimization.order, ...unplaced] };
}
