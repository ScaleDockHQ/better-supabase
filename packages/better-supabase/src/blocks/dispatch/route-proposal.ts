import type { BlockCall } from "../../core/block-helpers.ts";
import type { AsyncResult } from "../../core/result.ts";
import type {
  RouteOptimizer,
  RoutePoint,
  RouteStop,
} from "../../core/route-optimizer.ts";
import type { WorkOrder } from "./dispatch.ts";

import { plainDateOf } from "../../core/block-helpers.ts";
import {
  nearestNeighbourOptimizer,
  optimizeStops,
} from "../../core/route-optimizer.ts";
import {
  enumOrThrow,
  instantArg,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
} from "../shared.ts";

const optionalNumber = (value: unknown): number | undefined =>
  value === null || value === undefined ? undefined : Number(value);

export const ROUTE_PROPOSAL_STATUSES = [
  "proposed",
  "approved",
  "rejected",
  "superseded",
] as const;

export type RouteProposalStatus = (typeof ROUTE_PROPOSAL_STATUSES)[number];

/** Why a work order is not on any proposed route. */
export const UNASSIGNED_REASONS = [
  "no_technician",
  "no_location",
  "over_capacity",
] as const;

export type UnassignedReason = (typeof UNASSIGNED_REASONS)[number];

/** One stop of a proposed route, with the planned travel into it. */
export interface ProposedStop {
  readonly id: string;
  readonly travelSeconds?: number;
  readonly travelMeters?: number;
  readonly arriveAt?: Temporal.Instant;
}

export interface ProposedRoute {
  readonly technicianId: string;
  /** The optimizer that ordered the stops. */
  readonly optimizer?: string;
  /** In driving order. */
  readonly stops: readonly ProposedStop[];
}

/** A work order the proposal left out, and why. */
export interface UnassignedWorkOrder {
  readonly workOrderId: string;
  /** One of `UNASSIGNED_REASONS`, or a reason a planner wrote. */
  readonly reason: string;
}

/** What `proposeRoutes` returns and `saveRouteProposal` takes. */
export interface RouteProposalInput {
  readonly day: Temporal.PlainDate;
  readonly routes: readonly ProposedRoute[];
  readonly unassigned: readonly UnassignedWorkOrder[];
  /** The optimizer's name, for the list of proposals. */
  readonly optimizer?: string;
}

/** A saved proposal. Nothing is planned until `decideRouteProposal` approves it. */
export interface RouteProposal extends RouteProposalInput {
  readonly id: string;
  readonly organizationId: string;
  readonly status: RouteProposalStatus;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly decidedBy?: string;
  readonly decidedAt?: Temporal.Instant;
  readonly decisionNote?: string;
}

export interface ProposeRoutesOptions<F extends object> {
  readonly day: Temporal.PlainDate;
  /**
   * The day's work orders. Only `scheduled` ones are planned: a started or
   * finished one keeps its place, and a cancelled one is ignored.
   */
  readonly workOrders: readonly WorkOrder<F>[];
  /** Where a work order is. Without a place it can't be ordered. */
  readonly locate: (workOrder: WorkOrder<F>) => RoutePoint | undefined;
  /** Time at a stop, in minutes; default 0. */
  readonly durationMinutes?: (workOrder: WorkOrder<F>) => number;
  /**
   * A technician's working hours for the day. With a shift, the stops that end
   * after it are left out as `over_capacity`; left out: no limit.
   */
  readonly shift?: (
    technicianId: string,
  ) =>
    | { readonly startsAt: Temporal.Instant; readonly endsAt: Temporal.Instant }
    | undefined;
  /** Where a technician starts the day, such as the depot or home. */
  readonly start?: (technicianId: string) => RoutePoint | undefined;
  /** Default: `nearestNeighbourOptimizer()`. */
  readonly optimizer?: RouteOptimizer;
  readonly averageSpeedKmh?: number;
}

/**
 * Plans every technician's day from the work orders they hold, and lists what
 * it could not place: work orders without a technician, without a location, or
 * that don't fit the shift. It changes nothing; hand the result to
 * `saveRouteProposal` for a planner to approve. Technicians come out in the
 * order their first work order appears.
 */
export async function proposeRoutes<F extends object>(
  options: ProposeRoutesOptions<F>,
): Promise<RouteProposalInput> {
  const optimizer = options.optimizer ?? nearestNeighbourOptimizer();
  const unassigned: UnassignedWorkOrder[] = [];
  const byTechnician = new Map<string, WorkOrder<F>[]>();

  for (const order of options.workOrders) {
    if (order.status !== "scheduled") {
      continue;
    }

    if (order.technicianId === undefined) {
      unassigned.push({ workOrderId: order.id, reason: "no_technician" });
    } else if (options.locate(order) === undefined) {
      unassigned.push({ workOrderId: order.id, reason: "no_location" });
    } else {
      byTechnician.set(order.technicianId, [
        ...(byTechnician.get(order.technicianId) ?? []),
        order,
      ]);
    }
  }

  const routes: ProposedRoute[] = [];
  let planner: string | undefined;

  for (const [technicianId, orders] of byTechnician) {
    const shift = options.shift?.(technicianId);
    const start = options.start?.(technicianId);

    const stops: RouteStop[] = orders.map((order) => ({
      id: order.id,
      // SAFETY: orders without a location were set aside above.
      point: options.locate(order)!,
      durationMinutes: options.durationMinutes?.(order) ?? 0,
    }));

    const optimization = await optimizeStops(optimizer, {
      stops,
      ...(start === undefined ? {} : { start }),
      ...(shift === undefined ? {} : { departAt: shift.startsAt }),
      ...(options.averageSpeedKmh === undefined
        ? {}
        : { averageSpeedKmh: options.averageSpeedKmh }),
    });

    const name =
      optimization.source === "fallback" ? "nearest-neighbour" : optimizer.name;

    planner ??= name;

    const legs = new Map(
      optimization.legs.flatMap((leg) =>
        leg.stopId === undefined ? [] : [[leg.stopId, leg] as const],
      ),
    );

    const timings = new Map(
      optimization.schedule.map((timing) => [timing.stopId, timing]),
    );

    const planned: ProposedStop[] = [];

    for (const id of optimization.order) {
      const timing = timings.get(id);

      if (
        shift !== undefined &&
        timing !== undefined &&
        timing.leaveAt.epochNanoseconds > shift.endsAt.epochNanoseconds
      ) {
        unassigned.push({ workOrderId: id, reason: "over_capacity" });

        continue;
      }

      const leg = legs.get(id);

      planned.push({
        id,
        ...(leg === undefined
          ? {}
          : {
              travelSeconds: leg.durationSeconds,
              travelMeters: leg.distanceMeters,
            }),
        ...(timing === undefined ? {} : { arriveAt: timing.arriveAt }),
      });
    }

    if (planned.length > 0) {
      routes.push({ technicianId, optimizer: name, stops: planned });
    }
  }

  return {
    day: options.day,
    routes,
    unassigned,
    ...(planner === undefined ? {} : { optimizer: planner }),
  };
}

/** The route proposal part of the dispatch client. */
export interface DispatchProposals {
  /**
   * Keeps a proposal for a day, such as the result of `proposeRoutes`. An open
   * proposal of the same day becomes `superseded`. Plans nothing. Needs
   * `dispatch.manage`.
   */
  saveRouteProposal(input: RouteProposalInput): AsyncResult<RouteProposal>;
  /** The proposal, or `undefined` when there is none the caller can read. */
  routeProposal(id: string): AsyncResult<RouteProposal | undefined>;
  /** The proposals, newest first, at most 100. */
  routeProposals(filters?: {
    readonly status?: RouteProposalStatus;
    readonly day?: Temporal.PlainDate;
  }): AsyncResult<readonly RouteProposal[]>;
  /**
   * The planner's decision on an open proposal. `approve: true` saves each
   * route with its travel and arrival times and marks it ordered by hand, so a
   * re-plan leaves it alone; `routes` replaces the proposed routes when the
   * planner edited them. `approve: false` changes no route. A proposal that was
   * decided or superseded fails with `DISPATCH_PROPOSAL_DECIDED`. Needs
   * `dispatch.manage`.
   */
  decideRouteProposal(input: {
    readonly id: string;
    readonly approve: boolean;
    readonly note?: string;
    readonly routes?: readonly ProposedRoute[];
  }): AsyncResult<RouteProposal>;
}

const routesArg = (routes: readonly ProposedRoute[]): unknown[] =>
  routes.map((route) => ({
    technicianId: route.technicianId,
    ...(route.optimizer === undefined ? {} : { optimizer: route.optimizer }),
    stops: route.stops.map((stop) => ({
      id: stop.id,
      ...(stop.travelSeconds === undefined
        ? {}
        : { travelSeconds: stop.travelSeconds }),
      ...(stop.travelMeters === undefined
        ? {}
        : { travelMeters: stop.travelMeters }),
      ...(stop.arriveAt === undefined
        ? {}
        : { arriveAt: instantArg(stop.arriveAt) }),
    })),
  }));

function proposalOf(value: unknown, fn: string): RouteProposal {
  const row = recordOf(value, fn);
  const day = plainDateOf(row["routeDate"], "routeDate");
  const optimizer = optionalText(row["optimizer"]);
  const createdBy = optionalText(row["createdBy"]);
  const decidedBy = optionalText(row["decidedBy"]);
  const decidedAt = optionalInstant(row["decidedAt"]);
  const decisionNote = optionalText(row["decisionNote"]);
  const createdAt = optionalInstant(row["createdAt"]);

  if (createdAt === undefined) {
    throw new TypeError(`${fn} returned a proposal without createdAt`);
  }

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    status: enumOrThrow(
      row["status"],
      ROUTE_PROPOSAL_STATUSES,
      "route proposal status",
    ),
    day,
    routes: recordsOf(row["routes"], fn).map((route) => ({
      technicianId: textOf(route["technicianId"]),
      ...(optionalText(route["optimizer"]) === undefined
        ? {}
        : { optimizer: textOf(route["optimizer"]) }),
      stops: recordsOf(route["stops"], fn).map((stop) => {
        const travelSeconds = optionalNumber(stop["travelSeconds"]);
        const travelMeters = optionalNumber(stop["travelMeters"]);
        const arriveAt = optionalInstant(stop["arriveAt"]);

        return {
          id: textOf(stop["id"]),
          ...(travelSeconds === undefined ? {} : { travelSeconds }),
          ...(travelMeters === undefined ? {} : { travelMeters }),
          ...(arriveAt === undefined ? {} : { arriveAt }),
        };
      }),
    })),
    unassigned: recordsOf(row["unassigned"], fn).map((entry) => ({
      workOrderId: textOf(entry["workOrderId"]),
      reason: textOf(entry["reason"]),
    })),
    createdAt,
    ...(optimizer === undefined ? {} : { optimizer }),
    ...(createdBy === undefined ? {} : { createdBy }),
    ...(decidedBy === undefined ? {} : { decidedBy }),
    ...(decidedAt === undefined ? {} : { decidedAt }),
    ...(decisionNote === undefined ? {} : { decisionNote }),
  };
}

/** The proposal methods over a block call; `tenant` resolves the organization. */
export function proposalClient(
  call: BlockCall,
  tenant: () => AsyncResult<string>,
): DispatchProposals {
  return {
    saveRouteProposal: ({ day, routes, unassigned, optimizer }) =>
      tenant().andThen((organizationId) =>
        call(
          "save_route_proposal",
          {
            tenant: organizationId,
            route_date: day.toString(),
            routes: routesArg(routes),
            unassigned: [...unassigned],
            optimizer: optimizer ?? null,
          },
          (value) => proposalOf(value, "save_route_proposal"),
        ),
      ),
    routeProposal: (id) =>
      call("get_route_proposal", { proposal_id: id }, (value) =>
        value === null || value === undefined
          ? undefined
          : proposalOf(value, "get_route_proposal"),
      ),
    routeProposals: ({ status, day } = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_route_proposals",
          {
            tenant: organizationId,
            filters: {
              ...(status === undefined ? {} : { status }),
              ...(day === undefined ? {} : { routeDate: day.toString() }),
            },
          },
          (value) =>
            recordsOf(value, "list_route_proposals").map((row) =>
              proposalOf(row, "list_route_proposals"),
            ),
        ),
      ),
    decideRouteProposal: ({ id, approve, note, routes }) =>
      call(
        "decide_route_proposal",
        {
          proposal_id: id,
          approve,
          note: note ?? null,
          routes: routes === undefined ? null : routesArg(routes),
        },
        (value) => proposalOf(value, "decide_route_proposal"),
      ),
  };
}
