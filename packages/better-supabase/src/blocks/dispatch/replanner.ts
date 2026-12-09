import type { EventHub } from "../../core/events.ts";
import type { Logger } from "../../core/logger.ts";
import type { Dispatch, OptimizeRouteOptions } from "./dispatch.ts";

import { onBlockEvent } from "../../core/block-event-listener.ts";
import { DbException } from "../../core/errors.ts";
import { temporal } from "../../core/temporal-required.ts";
import { dispatchEvents } from "./events.ts";

export interface DispatchReplannerOptions {
  /** Whatever carries the event hub: the `better-supabase` instance. */
  readonly betterSupabase: { readonly events: EventHub };
  /**
   * The dispatch client of an organization, with the right to plan routes. The
   * re-plan runs after the change committed, not as the user who made it, so
   * give it a server client.
   */
  readonly dispatch: (organizationId: string) => Dispatch;
  /** How to locate, time and start the day's work orders. */
  readonly route: (organizationId: string) => OptimizeRouteOptions;
  /** The zone a work order's day is in: the block's `timeZone`. Default UTC. */
  readonly timeZone?: string;
  /** Receives a re-plan that failed. Default: the hub's logger. */
  readonly onError?: (error: unknown) => void;
  readonly logger?: Logger;
}

/** What a replanner exposes besides stopping. */
export interface DispatchReplanner {
  /** Stops listening. Re-plans already running finish. */
  readonly stop: () => void;
  /** Resolves when the re-plans started so far have finished. Never rejects. */
  readonly idle: () => Promise<void>;
}

/**
 * Re-plans a technician's day when work orders change: a work order is
 * scheduled onto it (a job is added), cancelled, or sent back to the backlog.
 * It runs from block events, after the change committed, never inside the
 * user's transaction, and one day at a time per technician. A day whose route a
 * person ordered by hand (`source: "manual"`), or that was never planned by an
 * optimizer, is left alone; `optimizeRoute` is the explicit re-run.
 *
 * Needs `outbox`, so the block events exist, and the app's own subscription to
 * them (`onBlockEvent`) is how this one works.
 */
export function dispatchReplanner(
  options: DispatchReplannerOptions,
): DispatchReplanner {
  const zone = options.timeZone ?? "UTC";
  const { events } = options.betterSupabase;
  const logger = options.logger ?? events.logger;
  const chains = new Map<string, Promise<void>>();
  const running = new Set<Promise<void>>();

  const dayOf = (startsAt: string): Temporal.PlainDate =>
    temporal().Instant.from(startsAt).toZonedDateTimeISO(zone).toPlainDate();

  const replan = (
    organizationId: string,
    technicianId: string | null,
    startsAt: string | null,
  ): void => {
    if (technicianId === null || startsAt === null) {
      return;
    }

    const day = dayOf(startsAt);
    const key = `${organizationId}/${technicianId}/${day.toString()}`;

    // One re-plan per technician and day at a time, in the order of the events.
    const work = (chains.get(key) ?? Promise.resolve())
      .then(async () => {
        const result = await options
          .dispatch(organizationId)
          .replanRoute({
            technicianId,
            day,
            options: options.route(organizationId),
          });

        if (!result.ok) {
          throw new DbException(result.error);
        }
      })
      .catch((error: unknown) => {
        if (options.onError) {
          options.onError(error);
        } else {
          logger.error("dispatch re-plan failed", { cause: error });
        }
      });

    chains.set(key, work);
    running.add(work);
    events.track(work);
    void work.then(() => {
      running.delete(work);

      if (chains.get(key) === work) {
        chains.delete(key);
      }
    });
  };

  const stops = [
    onBlockEvent(
      options.betterSupabase,
      dispatchEvents,
      "work_order.scheduled",
      ({ data }) => {
        replan(data.organizationId, data.technicianId, data.startsAt);
      },
    ),
    onBlockEvent(
      options.betterSupabase,
      dispatchEvents,
      "work_order.unscheduled",
      ({ data }) => {
        replan(data.organizationId, data.technicianId, data.startsAt);
      },
    ),
    onBlockEvent(
      options.betterSupabase,
      dispatchEvents,
      "work_order.status_changed",
      ({ data }) => {
        if (data.to === "cancelled") {
          replan(data.organizationId, data.technicianId, data.startsAt);
        }
      },
    ),
  ];

  return {
    stop: () => {
      for (const stop of stops) {
        stop();
      }
    },
    idle: async () => {
      while (running.size > 0) {
        await Promise.all(running);
      }
    },
  };
}
