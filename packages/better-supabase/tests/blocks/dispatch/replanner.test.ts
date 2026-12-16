import { describe, expect, it } from "vitest";

import type { DispatchEvents } from "../../../src/blocks/dispatch/index.ts";
import type { BlockEvent } from "../../../src/core/block-events.ts";

import {
  createDispatch,
  dispatchReplanner,
} from "../../../src/blocks/dispatch/index.ts";
import { EventHub } from "../../../src/core/events.ts";
import { FIVE_JOBS } from "./five-jobs.ts";

const ORG = "org-1";
const TECH = "t1";
const DAY = "2030-01-07";
const NOON = "2030-01-07T12:00:00Z";

interface StoredStop {
  workOrderId: string;
  travelSeconds: number | null;
  travelMeters: number | null;
  arriveAt: string | null;
}

const ids = ["a", "b", "c", "d", "e"];

/** An in-memory stand-in for the SQL functions the re-plan calls. */
function fakeDatabase(statuses: Record<string, string>) {
  const route: {
    source: "manual" | "optimizer" | undefined;
    stops: StoredStop[];
  } = { source: undefined, stops: [] };

  const writes: { replan: boolean; skipped: boolean }[] = [];
  const down = { value: false };

  const order = (id: string) => ({
    id,
    organizationId: ORG,
    title: id,
    priority: "normal",
    status: statuses[id] ?? "scheduled",
    technicianId: TECH,
    startsAt: NOON,
    endsAt: NOON,
    day: DAY,
    createdAt: NOON,
    updatedAt: NOON,
  });

  const transport = {
    call(
      _schema: string,
      fn: string,
      args: Readonly<Record<string, unknown>>,
    ): Promise<unknown> {
      if (down.value) {
        return Promise.reject(new Error("db down"));
      }

      if (fn === "technician_day") {
        return Promise.resolve({
          technicianId: TECH,
          date: DAY,
          routeId: route.source === undefined ? null : "r1",
          source: route.source ?? null,
          // Like the SQL: the route's stops, or the day's work orders by slot.
          stops: (route.source === undefined
            ? ids.map((workOrderId) => ({
                workOrderId,
                travelSeconds: null,
                travelMeters: null,
                arriveAt: null,
              }))
            : route.stops
          ).map((stop, index) => ({
            position: index + 1,
            workOrder: order(stop.workOrderId),
            ...stop,
          })),
        });
      }

      if (fn === "optimize_dispatch_route") {
        const replan = args["replan"] === true;
        const skipped = replan && route.source !== "optimizer";

        writes.push({ replan, skipped });

        if (skipped) {
          return Promise.resolve({ skipped: true, source: route.source });
        }

        route.source = "optimizer";
        route.stops = (
          args["stop_plans"] as (Partial<StoredStop> & { id: string })[]
        ).map((plan) => ({
          workOrderId: plan.id,
          travelSeconds: plan.travelSeconds ?? null,
          travelMeters: plan.travelMeters ?? null,
          arriveAt: plan.arriveAt ?? null,
        }));

        return Promise.resolve({
          id: "r1",
          organizationId: ORG,
          technicianId: TECH,
          routeDate: DAY,
          stops: route.stops.map((stop) => stop.workOrderId),
          skipped: false,
        });
      }

      throw new Error(`unexpected call ${fn}`);
    },
  };

  return { transport, route, writes, down };
}

const event = <T extends keyof DispatchEvents>(
  type: T,
  data: DispatchEvents[T],
): BlockEvent => ({
  id: "evt-1",
  type,
  data,
  time: Temporal.Instant.from(NOON),
});

function setup() {
  const statuses: Record<string, string> = {};
  const database = fakeDatabase(statuses);
  const events = new EventHub();
  const errors: unknown[] = [];

  const dispatch = createDispatch({
    transport: database.transport,
    tenant: ORG,
  });

  const route = {
    locate: (workOrder: { id: string }) =>
      FIVE_JOBS.stops.find((stop) => stop.id === workOrder.id)?.point,
    window: (workOrder: { id: string }) =>
      FIVE_JOBS.stops.find((stop) => stop.id === workOrder.id)?.window,
    durationMinutes: () => 30,
    start: FIVE_JOBS.start!,
    ...(FIVE_JOBS.departAt === undefined
      ? {}
      : { departAt: FIVE_JOBS.departAt }),
  };

  const replanner = dispatchReplanner({
    betterSupabase: { events },
    dispatch: () => dispatch,
    route: () => route,
    onError: (error) => errors.push(error),
  });

  const cancel = (id: string): void => {
    statuses[id] = "cancelled";
    events.emit(
      "block",
      event("work_order.status_changed", {
        organizationId: ORG,
        id,
        from: "scheduled",
        to: "cancelled",
        technicianId: TECH,
        startsAt: NOON,
      }),
    );
  };

  return { dispatch, route, replanner, database, errors, cancel, events };
}

describe("dispatchReplanner", () => {
  it("plans five jobs with windows, then re-plans the rest when the third is cancelled", async () => {
    const t = setup();
    const day = Temporal.PlainDate.from(DAY);

    const first = await t.dispatch
      .optimizeRoute({ technicianId: TECH, day, options: t.route })
      .orThrow();

    // Windows force e, d, c, b, a; the third job of the route is c.
    expect(first.route.workOrderIds).toEqual(["e", "d", "c", "b", "a"]);
    expect(
      t.database.route.stops.map((stop) => stop.travelSeconds),
    ).toHaveLength(5);
    expect(
      t.database.route.stops.every(
        (stop) => (stop.travelSeconds ?? 0) > 0 && stop.arriveAt !== null,
      ),
    ).toBe(true);

    t.cancel("c");
    await t.replanner.idle();

    expect(t.errors).toEqual([]);
    expect(t.database.route.stops.map((stop) => stop.workOrderId)).toEqual([
      "e",
      "d",
      "b",
      "a",
    ]);
    // The hop from d to b is the leg that was re-measured.
    expect(t.database.route.stops[2]?.travelSeconds).toBeGreaterThan(0);
    expect(t.database.writes.at(-1)).toEqual({ replan: true, skipped: false });
  });

  it("leaves a manually ordered day alone until the optimizer is run on purpose", async () => {
    const t = setup();
    const day = Temporal.PlainDate.from(DAY);

    t.database.route.source = "manual";
    t.database.route.stops = ["a", "b", "c"].map((workOrderId) => ({
      workOrderId,
      travelSeconds: null,
      travelMeters: null,
      arriveAt: null,
    }));

    t.cancel("c");
    await t.replanner.idle();

    expect(t.database.writes).toEqual([]);
    expect(t.database.route.stops.map((stop) => stop.workOrderId)).toEqual([
      "a",
      "b",
      "c",
    ]);
    await expect(
      t.dispatch
        .replanRoute({ technicianId: TECH, day, options: t.route })
        .orThrow(),
    ).resolves.toBeUndefined();

    // The explicit run takes the route over.
    await t.dispatch
      .optimizeRoute({ technicianId: TECH, day, options: t.route })
      .orThrow();

    expect(t.database.route.source).toBe("optimizer");
    expect(t.database.route.stops.map((stop) => stop.workOrderId)).toEqual([
      "b",
      "a",
    ]);
  });

  it("re-plans when a job is added or sent back to the backlog, and stops when told", async () => {
    const t = setup();
    const day = Temporal.PlainDate.from(DAY);

    await t.dispatch
      .optimizeRoute({ technicianId: TECH, day, options: t.route })
      .orThrow();
    t.database.writes.length = 0;

    t.events.emit(
      "block",
      event("work_order.scheduled", {
        organizationId: ORG,
        id: "a",
        technicianId: TECH,
        startsAt: NOON,
        endsAt: NOON,
      }),
    );
    t.events.emit(
      "block",
      event("work_order.unscheduled", {
        organizationId: ORG,
        id: "b",
        technicianId: TECH,
        startsAt: NOON,
      }),
    );
    // Not a cancellation: nothing to do.
    t.events.emit(
      "block",
      event("work_order.status_changed", {
        organizationId: ORG,
        id: "a",
        from: "scheduled",
        to: "en_route",
        technicianId: TECH,
        startsAt: NOON,
      }),
    );
    await t.replanner.idle();

    expect(t.database.writes).toHaveLength(2);

    t.replanner.stop();
    t.cancel("a");
    await t.replanner.idle();

    expect(t.database.writes).toHaveLength(2);
  });

  it("reports a failed re-plan instead of throwing into the event", async () => {
    const t = setup();

    t.database.route.source = "optimizer";
    t.database.down.value = true;
    t.cancel("a");
    await t.replanner.idle();

    expect(t.errors).toHaveLength(1);
  });
});
