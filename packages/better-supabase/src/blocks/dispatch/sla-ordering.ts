import type {
  RouteLeg,
  RouteOptimizer,
  RoutePoint,
  RouteRequest,
} from "../../core/route-optimizer.ts";

import { estimateLegs } from "../../core/route-optimizer.ts";
import { temporal } from "../../core/temporal-required.ts";

/** How `slaWeightedOptimizer` ranks stops. */
export interface SlaOrderingOptions {
  /** The moment a stop's SLA runs out; `undefined` for a stop without one. */
  readonly deadlineOf: (stopId: string) => Temporal.Instant | undefined;
  /** The clock the time left is measured on. Default: the current instant. */
  readonly now?: () => Temporal.Instant;
  /**
   * A stop is urgent when its SLA has this many minutes or fewer left (or has
   * run out). Default 240.
   */
  readonly urgentWithinMinutes?: number;
}

const DEFAULT_URGENT_MINUTES = 240;

/** Minutes left on an SLA at `now`, negative once the deadline has passed. */
export function slaMinutesLeft(
  deadline: Temporal.Instant,
  now: Temporal.Instant,
): number {
  return (deadline.epochMilliseconds - now.epochMilliseconds) / 60_000;
}

/**
 * Wraps a `RouteOptimizer` so that stops whose SLA is about to run out are
 * driven to first, the one with the least time left first, and the optimizer
 * orders the rest from the last urgent stop. Without an urgent stop the
 * optimizer's own order stands, so routes with no SLA behave as before.
 *
 * The urgent stops keep straight-line travel estimates; the rest keeps the legs
 * the wrapped optimizer answers.
 */
export function slaWeightedOptimizer(
  optimizer: RouteOptimizer,
  options: SlaOrderingOptions,
): RouteOptimizer {
  const urgentMinutes = options.urgentWithinMinutes ?? DEFAULT_URGENT_MINUTES;

  return {
    apiVersion: 1,
    name: `sla-weighted(${optimizer.name})`,
    async optimize(request) {
      const now = options.now?.() ?? temporal().Now.instant();

      const ranked = request.stops
        .flatMap((stop, index) => {
          const deadline = options.deadlineOf(stop.id);

          return deadline === undefined
            ? []
            : [{ stop, index, left: slaMinutesLeft(deadline, now) }];
        })
        .filter((entry) => entry.left <= urgentMinutes)
        .toSorted((a, b) => a.left - b.left || a.index - b.index);

      if (ranked.length === 0) {
        return optimizer.optimize(request);
      }

      const urgentIds = new Set(ranked.map((entry) => entry.stop.id));
      const urgentOrder = ranked.map((entry) => entry.stop.id);
      const rest = request.stops.filter((stop) => !urgentIds.has(stop.id));

      const urgentRequest: RouteRequest = {
        ...request,
        stops: ranked.map((entry) => entry.stop),
      };

      // The urgent part is an open route: the leg to the end belongs to the
      // last part, whichever that is.
      const urgentLegs = estimateLegs(
        {
          stops: urgentRequest.stops,
          ...(request.start === undefined ? {} : { start: request.start }),
          ...(request.averageSpeedKmh === undefined
            ? {}
            : { averageSpeedKmh: request.averageSpeedKmh }),
        },
        urgentOrder,
      );

      const lastUrgent = ranked.at(-1)?.stop;

      if (rest.length === 0 || lastUrgent === undefined) {
        return {
          order: urgentOrder,
          legs: [
            ...urgentLegs,
            ...estimateLegs(
              tailRequest(urgentRequest, lastUrgent?.point ?? request.start),
              [],
            ),
          ],
        };
      }

      const restRequest: RouteRequest = {
        ...request,
        start: lastUrgent.point,
        stops: rest,
      };

      const answer = await optimizer.optimize(restRequest);

      const restLegs: readonly RouteLeg[] =
        answer.legs !== undefined && answer.legs.length >= rest.length
          ? answer.legs
          : estimateLegs(restRequest, answer.order);

      return {
        order: [...urgentOrder, ...answer.order],
        legs: [...urgentLegs, ...restLegs],
      };
    },
  };
}

/**
 * The request for the leg after the last urgent stop, leaving `start` out when
 * there is none.
 */
function tailRequest(
  request: RouteRequest,
  start: RoutePoint | undefined,
): RouteRequest {
  const { start: _previous, ...rest } = request;

  return start === undefined
    ? { ...rest, stops: [] }
    : { ...rest, start, stops: [] };
}
