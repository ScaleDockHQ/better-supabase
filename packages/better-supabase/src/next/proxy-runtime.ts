import { after } from "next/server.js";

import type { EventHub } from "../core/events.ts";
import type { DbStats } from "../core/stats.ts";
import type { CollectorView, RequestLogOptions } from "./collector.ts";
import type { NextDebugOptions, NextOptions } from "./types.ts";

import { coldPending, recordCold } from "../core/cold-start.ts";
import { flushEvents } from "../server/adapter.ts";
import { logColdStart, takeColdStart } from "./cold-start.ts";
import {
  DEFAULT_ROUND_TRIPS,
  devBudget,
  formatStats,
  sharedCollector,
} from "./collector.ts";

/** The request bookkeeping `createNext` and `createProxy` share. */
export interface ProxyRuntime {
  readonly collector: CollectorView | undefined;
  readonly statsHeader: string;
  /** The stats header's value, with `debug.coldStart`'s `cold=` field. */
  readonly statsValue: (stats: DbStats) => string;
  /**
   * Where the `x-bsb-stats` header points: the proxy's own `debug.route`, else
   * the route a `createNext` in this process serves, else `/api/bsb-stats`.
   */
  readonly statsRoute: () => string;
  readonly development: boolean;
  readonly waitUntil: (work: Promise<unknown>) => void;
  /** Keeps the function alive for event sink sends the handler started. */
  readonly flushAfter: () => void;
}

const DEFAULT_STATS_ROUTE = "/api/bsb-stats";

const SERVED_ROUTE = Symbol.for("better-supabase.next.stats-route");

// SAFETY: SERVED_ROUTE is a registered symbol only this module writes.
const servedSlot = globalThis as { [SERVED_ROUTE]?: string };

/**
 * Records the `debug.route` a `createNext` serves `bsb.debugRoute()` at, so a
 * `createProxy` in the same process without its own `debug.route` links there.
 */
export function serveStatsRoute(route: string | undefined): void {
  if (route !== undefined) {
    servedSlot[SERVED_ROUTE] = route;
  }
}

/** Runs the work after the response, or answers `false` outside a request. */
const afterResponse = (work: () => void): boolean => {
  try {
    after(work);

    return true;
  } catch {
    return false;
  }
};

/** `debug.log` as the collector's options, or `undefined` when it is off. */
export function requestLog(
  option: NextDebugOptions["log"],
): RequestLogOptions | undefined {
  if (option === undefined || option === false) {
    return undefined;
  }

  return option === true
    ? { defer: afterResponse }
    : {
        defer: afterResponse,
        ...(option.slowMs === undefined ? {} : { slowMs: option.slowMs }),
        ...(option.slowest === undefined ? {} : { slowest: option.slowest }),
      };
}

export function proxyRuntime(
  betterSupabase: { readonly events: EventHub },
  options: Pick<NextOptions, "debug" | "devRoundTripBudget">,
  /** `createNext` serves `bsb.debugRoute()` at its `debug.route`. */
  side: { readonly serves?: boolean } = {},
): ProxyRuntime {
  const debug = options.debug;

  if (side.serves) {
    serveStatsRoute(debug?.route);
  }

  const statsHeader = debug?.header ?? "x-bsb-db-calls";
  const development = process.env["NODE_ENV"] === "development";
  let warnedRoute = false;

  // Read per request: `createNext` may load after the proxy's first request.
  const statsRoute = (): string => {
    const served = servedSlot[SERVED_ROUTE];
    const own = debug?.route;

    if (
      development &&
      !warnedRoute &&
      own !== undefined &&
      served !== undefined &&
      own !== served
    ) {
      warnedRoute = true;
      betterSupabase.events.logger.warn(
        `The proxy links request stats to ${own}, but createNext serves bsb.debugRoute() at ${served}. Pass the same debug.route to createProxy and createNext, or leave it out of createProxy.`,
      );
    }

    return own ?? served ?? DEFAULT_STATS_ROUTE;
  };

  const roundTrips = options.devRoundTripBudget ?? DEFAULT_ROUND_TRIPS;
  const watching = development && roundTrips !== false;

  const budget = debug?.budget ?? devBudget(watching && roundTrips);

  const log = requestLog(debug?.log);

  const collector =
    debug?.enabled || debug?.coldStart || watching || log
      ? sharedCollector({
          logger: betterSupabase.events.logger,
          warn: development,
          ...(budget ? { budget } : {}),
          ...(log ? { log } : {}),
        })
      : undefined;

  const coldStart = debug?.coldStart === true;

  if (coldStart) {
    const { events } = betterSupabase;

    logColdStart((line) => {
      events.logger.info(line);
    });

    if (coldPending("query")) {
      const off = events.on("query", (event) => {
        off();
        recordCold("query", event.durationMs);
      });
    }
  }

  const statsValue = (stats: DbStats): string => {
    const value = formatStats(stats);
    const cold = coldStart ? takeColdStart() : undefined;

    return cold === undefined ? value : `${value};cold=${cold}`;
  };

  const waitUntil = (work: Promise<unknown>): void => {
    try {
      after(() => work);
    } catch (cause) {
      // after() only works inside a request scope; the sends still run.
      betterSupabase.events.logger.warn(
        "after() is unavailable; event sends may be cut off",
        { cause },
      );
    }
  };

  /** Keeps the function alive for event sink sends the handler started. */
  const flushAfter = (): void => {
    flushEvents(betterSupabase, waitUntil);
  };

  return {
    collector,
    statsHeader,
    statsValue,
    statsRoute,
    development,
    waitUntil,
    flushAfter,
  };
}
