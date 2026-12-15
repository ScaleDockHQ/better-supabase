import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { CountOptions, FacetOptions } from "../../core/entity-list.ts";
import type { Logger } from "../../core/logger.ts";
import type {
  OptimizedStops,
  RouteOptimizer,
  RoutePoint,
  RouteWindow,
} from "../../core/route-optimizer.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { BlockOptions } from "../shared.ts";
import type { DispatchBookings } from "./bookings.ts";
import type { DispatchPlanning } from "./planning-client.ts";
import type { DispatchProposals } from "./route-proposal.ts";
import type { WorkOrderPriority, WorkOrderStatus } from "./statuses.ts";

import { blockFields } from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { optionalRecordRefOf } from "../../core/block-subjects.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList } from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import {
  nearestNeighbourOptimizer,
  optimizeLocated,
} from "../../core/route-optimizer.ts";
import { temporal } from "../../core/temporal-required.ts";
import {
  applyTemporal,
  blockCall,
  enumOrThrow,
  instantArg,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  stringsOf,
  textOf,
} from "../shared.ts";
import { bookingClient } from "./bookings.ts";
import { workOrderListSurface } from "./lists.ts";
import { planningMethods } from "./planning-client.ts";
import { proposalClient } from "./route-proposal.ts";
import { slaWeightedOptimizer } from "./sla-ordering.ts";
import { WORK_ORDER_PRIORITIES, WORK_ORDER_STATUSES } from "./statuses.ts";

export interface DispatchOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockOptions {
  /**
   * A Standard Schema for the work orders' extra columns (columns the app's
   * schema files add to the table), keyed by database name. It types and parses
   * them on reads and validates them on writes.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Dispatch<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
}

/** A job at a place, for an asset or a record, in a technician's slot. */
export interface WorkOrder<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly title: string;
  readonly description?: string;
  readonly priority: WorkOrderPriority;
  readonly status: WorkOrderStatus;
  readonly technicianId?: string;
  readonly startsAt?: Temporal.Instant;
  readonly endsAt?: Temporal.Instant;
  /** The day it starts, in the block's `timeZone`. */
  readonly day?: Temporal.PlainDate;
  /** An assets location. */
  readonly locationId?: string;
  readonly assetId?: string;
  /** The booking its slot came from. */
  readonly bookingId?: string;
  readonly subject?: RecordRef;
  /** A free-text address, for a place that isn't an assets location. */
  readonly address?: string;
  readonly enRouteAt?: Temporal.Instant;
  readonly arrivedAt?: Temporal.Instant;
  readonly completedAt?: Temporal.Instant;
  readonly cancelledAt?: Temporal.Instant;
  readonly cancelReason?: string;
  readonly completionNote?: string;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  /** The extra columns, keyed by database name. */
  readonly fields: ExtraFields<F>;
}

export interface WorkOrderInput<F extends object = Record<never, never>> {
  readonly title: string;
  readonly description?: string;
  /** Default `normal`. */
  readonly priority?: WorkOrderPriority;
  readonly locationId?: string;
  readonly assetId?: string;
  /** Takes the slot from the booking when `startsAt` is unset. */
  readonly bookingId?: string;
  /** The record the job is for, registered in `config.recordTypes`. */
  readonly subject?: RecordRef;
  readonly address?: string;
  /** With `startsAt` (or a booking), the work order is scheduled at once. */
  readonly technicianId?: string;
  readonly startsAt?: Temporal.Instant;
  /** Defaults to `startsAt` plus the block's `defaultDuration`. */
  readonly endsAt?: Temporal.Instant;
  /** The extra columns. */
  readonly fields?: Partial<F>;
}

/** What to change; unset keeps a value. */
export interface WorkOrderPatch<F extends object = Record<never, never>> {
  readonly title?: string;
  readonly description?: string;
  readonly priority?: WorkOrderPriority;
  readonly locationId?: string;
  readonly assetId?: string;
  readonly address?: string;
  readonly fields?: Partial<F>;
}

export interface WorkOrderSlot {
  readonly technicianId: string;
  readonly startsAt: Temporal.Instant;
  /** Defaults to `startsAt` plus the block's `defaultDuration`. */
  readonly endsAt?: Temporal.Instant;
}

/** The statuses `setStatus` moves a work order to. */
export type WorkOrderTransition = Extract<
  WorkOrderStatus,
  "en_route" | "on_site" | "done" | "cancelled"
>;

export interface WorkOrderListOptions {
  readonly status?: WorkOrderStatus;
  readonly technicianId?: string;
  readonly subject?: RecordRef;
  /** Work orders whose slot ends after this. */
  readonly from?: Temporal.Instant;
  /** Work orders whose slot starts before this. */
  readonly until?: Temporal.Instant;
  /** Work orders created before this, for the next page. */
  readonly before?: Temporal.Instant;
  /**
   * The previous page's last id, with `before`, so rows that share its time are
   * neither skipped nor repeated.
   */
  readonly beforeId?: string;
  /** Default 50, at most 500. */
  readonly limit?: number;
}

export interface DispatchBoardOptions {
  readonly from: Temporal.PlainDate;
  /** Inclusive; at most 31 days after `from`. */
  readonly to: Temporal.PlainDate;
  /**
   * The board's rows, such as the members holding `dispatch.work`. Unset: the
   * technicians with work orders in the range.
   */
  readonly technicianIds?: readonly string[];
}

/** The schedule board: technicians by day, and the unscheduled backlog. */
export interface DispatchBoard<F extends object = Record<never, never>> {
  readonly from: Temporal.PlainDate;
  readonly to: Temporal.PlainDate;
  /** The zone `day` is computed in. */
  readonly timeZone: string;
  readonly technicianIds: readonly string[];
  /** The scheduled and worked orders in the range, by start. */
  readonly scheduled: readonly WorkOrder<F>[];
  /** Unscheduled work orders, most urgent first. */
  readonly backlog: readonly WorkOrder<F>[];
}

export interface TechnicianStop<F extends object = Record<never, never>> {
  /** From 1. */
  readonly position: number;
  readonly workOrder: WorkOrder<F>;
  /** Planned travel into this stop, in seconds; set by an optimizer. */
  readonly travelSeconds?: number;
  /** Planned travel into this stop, in meters; set by an optimizer. */
  readonly travelMeters?: number;
  /** When the technician is planned to arrive; set by an optimizer. */
  readonly arriveAt?: Temporal.Instant;
}

/** A technician's day: the route's stops in order, then the rest by start. */
export interface TechnicianDay<F extends object = Record<never, never>> {
  readonly technicianId: string;
  readonly date: Temporal.PlainDate;
  /** Set once the day has a planned route. */
  readonly routeId?: string;
  /**
   * Who ordered the route: `manual` (a person, which an automatic re-plan
   * leaves alone) or `optimizer`.
   */
  readonly source?: "manual" | "optimizer";
  /** The optimizer that planned the route. */
  readonly optimizer?: string;
  readonly optimizedAt?: Temporal.Instant;
  readonly stops: readonly TechnicianStop<F>[];
}

export interface OptimizeRouteOptions<F extends object = Record<never, never>> {
  /** Where a work order is; stops without a point go last, in their order. */
  readonly locate: (workOrder: WorkOrder<F>) => RoutePoint | undefined;
  /** Default: `nearestNeighbourOptimizer()`. */
  readonly optimizer?: RouteOptimizer;
  readonly start?: RoutePoint;
  readonly end?: RoutePoint;
  /** Time at a stop, in minutes; default 0. */
  readonly durationMinutes?: (workOrder: WorkOrder<F>) => number;
  /** When a work order can be served; without one, any time. */
  readonly window?: (workOrder: WorkOrder<F>) => RouteWindow | undefined;
  /** When the technician leaves; default the earliest window opening. */
  readonly departAt?: Temporal.Instant;
  /** Straight-line speed for estimates and the fallback. Default 30 km/h. */
  readonly averageSpeedKmh?: number;
  /**
   * Ranks stops by the time left on their SLA: a stop with
   * `urgentWithinMinutes` (default 240) or fewer minutes left, or past its
   * deadline, is driven to first, least time left first, and the optimizer
   * orders the rest from there. Left out: the optimizer's order stands.
   */
  readonly sla?: {
    /** When the work order's SLA runs out; `undefined` for none. */
    readonly deadline: (
      workOrder: WorkOrder<F>,
    ) => Temporal.Instant | undefined;
    readonly urgentWithinMinutes?: number;
    /** The clock for the time left. Default: the current instant. */
    readonly now?: () => Temporal.Instant;
  };
}

export interface OptimizedRoute {
  readonly route: DispatchRoute;
  readonly optimization: OptimizedStops;
}

export interface DispatchRoute {
  readonly id: string;
  readonly organizationId: string;
  readonly technicianId: string;
  readonly routeDate: Temporal.PlainDate;
  /** In driving order. */
  readonly workOrderIds: readonly string[];
}

/** A part a job used. */
export interface WorkOrderPart {
  readonly id: string;
  readonly organizationId: string;
  readonly workOrderId: string;
  readonly name: string;
  /** A decimal string, such as `"2"` or `"1.5"`. */
  readonly quantity: string;
  readonly unit?: string;
  readonly assetId?: string;
  /** A catalog variant. */
  readonly variantId?: string;
  /** The inventory location it was taken from. */
  readonly locationId?: string;
  readonly recordedBy?: string;
  readonly createdAt: Temporal.Instant;
}

export interface WorkOrderPartInput {
  readonly name: string;
  /** A decimal above zero with at most three places. */
  readonly quantity: string | number;
  readonly unit?: string;
  /** Needs the assets block. */
  readonly assetId?: string;
  /** Needs the catalog block. */
  readonly variantId?: string;
  /** Needs the inventory block. */
  readonly locationId?: string;
}

/**
 * Field service dispatch. `F` is the extra fields `options.fields` describes.
 * Methods that take no work order id act in the block's `tenant`.
 */
export interface Dispatch<F extends object = Record<never, never>>
  extends DispatchBookings, DispatchProposals, DispatchPlanning {
  create(input: WorkOrderInput<F>): AsyncResult<WorkOrder<F>>;
  update(input: {
    id: string;
    patch: WorkOrderPatch<F>;
  }): AsyncResult<WorkOrder<F>>;
  /**
   * Puts the work order in a technician's slot: `DISPATCH_SLOT_TAKEN` when the
   * technician already has work then.
   */
  schedule(input: {
    id: string;
    slot: WorkOrderSlot;
  }): AsyncResult<WorkOrder<F>>;
  /** Sends a scheduled work order back to the backlog. */
  unschedule(id: string): AsyncResult<WorkOrder<F>>;
  /**
   * Moves the work order on: `en_route`, `on_site`, `done` (with an optional
   * completion note) or `cancelled` (with an optional reason). The assigned
   * technician moves their own work orders with `dispatch.work`; cancelling
   * needs `dispatch.manage`.
   */
  setStatus(input: {
    id: string;
    status: WorkOrderTransition;
    note?: string | undefined;
  }): AsyncResult<WorkOrder<F>>;
  /**
   * The work order, or a `not_found` error (`DISPATCH_NOT_FOUND`) when it
   * doesn't exist or the caller can't read it (ADR 1077).
   */
  get(id: string): AsyncResult<WorkOrder<F>>;
  list(options?: WorkOrderListOptions): AsyncResult<readonly WorkOrder<F>[]>;
  /**
   * One keyset page of work orders, in the order of `sort` (newest first by
   * default): the rows, `hasMore` and a `nextCursor` to pass as `after`. Needs
   * `dispatch.read`.
   */
  page(options?: PageOptions): AsyncResult<ListPage<WorkOrder<F>>>;
  /** The work orders per status or priority, under the page's filters. */
  facets(options?: FacetOptions): AsyncResult<readonly FacetResult[]>;
  /** How many work orders match the page's filters. */
  count(options?: CountOptions): AsyncResult<Count>;
  board(options: DispatchBoardOptions): AsyncResult<DispatchBoard<F>>;
  /** The technician's day plan; `technicianId` defaults to the caller. */
  technicianDay(input: {
    day: Temporal.PlainDate;
    technicianId?: string | undefined;
  }): AsyncResult<TechnicianDay<F>>;
  /** Replaces the technician's route for the day with these stops, in order. */
  planRoute(input: {
    technicianId: string;
    day: Temporal.PlainDate;
    workOrderIds: readonly string[];
  }): AsyncResult<DispatchRoute>;
  /**
   * Orders the technician's day with a `RouteOptimizer` and plans the result as
   * their route, storing each stop's travel and planned arrival. Stops that
   * have started stay first, in order; the rest are ordered from the last of
   * them. A failing optimizer falls back to nearest neighbour; the result says
   * which one ran. A route planned this way is `optimizer`-owned until
   * `planRoute` orders it by hand.
   */
  optimizeRoute(input: {
    technicianId: string;
    day: Temporal.PlainDate;
    options: OptimizeRouteOptions<F>;
  }): AsyncResult<OptimizedRoute>;
  /**
   * Plans the day again, the way `optimizeRoute` does, but only when the day's
   * route was planned by an optimizer: it resolves `undefined` and changes
   * nothing when a person ordered the route (`source: "manual"`) or the day has
   * no route, so a manual order wins until `optimizeRoute` is run on purpose.
   * The database checks this under a lock, so a manual plan that lands while
   * the optimizer runs is kept. Run it from a `dispatchReplanner`, outside the
   * transaction that changed the work order.
   */
  replanRoute(input: {
    technicianId: string;
    day: Temporal.PlainDate;
    options: OptimizeRouteOptions<F>;
  }): AsyncResult<OptimizedRoute | undefined>;
  recordPart(input: {
    workOrderId: string;
    input: WorkOrderPartInput;
  }): AsyncResult<WorkOrderPart>;
  parts(workOrderId: string): AsyncResult<readonly WorkOrderPart[]>;
  /** `false` when the part was already gone. */
  removePart(partId: string): AsyncResult<boolean>;
}

const optionalNumber = (value: unknown): number | undefined =>
  value === null || value === undefined ? undefined : Number(value);

const dateOf = (value: unknown): Temporal.PlainDate =>
  temporal().PlainDate.from(textOf(value));

type Defined<T> = { [K in keyof T]?: Exclude<T[K], undefined> };

/** Copies the defined values only, so absent fields stay absent. */
function defined<T extends object>(values: T): Defined<T> {
  // SAFETY: the entries come from `values`, minus the undefined ones.
  return Object.fromEntries(
    Object.entries(values).filter(([, value]) => value !== undefined),
  ) as Defined<T>;
}

function workOrderOf(value: unknown, fn: string): WorkOrder {
  const row = recordOf(value, fn);
  const subject = optionalRecordRefOf(row["subjectType"], row["subjectId"]);
  const day = optionalText(row["day"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    title: textOf(row["title"]),
    priority: enumOrThrow(row["priority"], WORK_ORDER_PRIORITIES, "priority"),
    status: enumOrThrow(row["status"], WORK_ORDER_STATUSES, "status"),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
    ...defined({
      description: optionalText(row["description"]),
      technicianId: optionalText(row["technicianId"]),
      startsAt: optionalInstant(row["startsAt"]),
      endsAt: optionalInstant(row["endsAt"]),
      day: day === undefined ? undefined : dateOf(day),
      locationId: optionalText(row["locationId"]),
      assetId: optionalText(row["assetId"]),
      bookingId: optionalText(row["bookingId"]),
      subject,
      address: optionalText(row["address"]),
      enRouteAt: optionalInstant(row["enRouteAt"]),
      arrivedAt: optionalInstant(row["arrivedAt"]),
      completedAt: optionalInstant(row["completedAt"]),
      cancelledAt: optionalInstant(row["cancelledAt"]),
      cancelReason: optionalText(row["cancelReason"]),
      completionNote: optionalText(row["completionNote"]),
      createdBy: optionalText(row["createdBy"]),
    }),
  };
}

function partOf(value: unknown, fn: string): WorkOrderPart {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    workOrderId: textOf(row["workOrderId"]),
    name: textOf(row["name"]),
    quantity: textOf(row["quantity"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...defined({
      unit: optionalText(row["unit"]),
      assetId: optionalText(row["assetId"]),
      variantId: optionalText(row["variantId"]),
      locationId: optionalText(row["locationId"]),
      recordedBy: optionalText(row["recordedBy"]),
    }),
  };
}

const workOrdersOf = (value: unknown, fn: string): WorkOrder[] =>
  recordsOf(value, fn).map((row) => workOrderOf(row, fn));

/** The `dispatch` SQL module as typed calls. */
export function createDispatch<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: DispatchOptions<S>): Dispatch<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "work order fields",
  );

  const orders = entityList({
    entity: "work_order",
    surface: workOrderListSurface,
    call,
    tenant,
    fn: "page_work_orders",
    rowOf: workOrderOf,
  });

  const one =
    (fn: string) =>
    (value: unknown): WorkOrder =>
      workOrderOf(value, fn);

  /** Wraps the optimizer to rank by SLA when `options.sla` is set. */
  function withSla(
    routeOptions: OptimizeRouteOptions<F>,
    stops: readonly TechnicianStop<F>[],
  ): OptimizeRouteOptions<F> {
    const { sla } = routeOptions;

    if (sla === undefined) {
      return routeOptions;
    }

    const deadlines = new Map(
      stops.flatMap((stop) => {
        const deadline = sla.deadline(stop.workOrder);

        return deadline === undefined
          ? []
          : [[stop.workOrder.id, deadline] as const];
      }),
    );

    return {
      ...routeOptions,
      optimizer: slaWeightedOptimizer(
        routeOptions.optimizer ?? nearestNeighbourOptimizer(),
        {
          deadlineOf: (id) => deadlines.get(id),
          ...(sla.now === undefined ? {} : { now: sla.now }),
          ...(sla.urgentWithinMinutes === undefined
            ? {}
            : { urgentWithinMinutes: sla.urgentWithinMinutes }),
        },
      ),
    };
  }

  /**
   * Orders the day's live work orders and saves the route with each stop's
   * travel. Started stops keep their place at the front; the rest are ordered
   * from the last of them.
   */
  function planWithOptimizer(
    technicianId: string,
    day: Temporal.PlainDate,
    plainOptions: OptimizeRouteOptions<F>,
    replan: boolean,
  ): AsyncResult<OptimizedRoute | undefined> {
    return client.technicianDay({ day, technicianId }).andThen((planned) => {
      if (replan && planned.source !== "optimizer") {
        return AsyncResult.from(() => Promise.resolve(ok(undefined)));
      }

      const routeOptions = withSla(plainOptions, planned.stops);

      const live = planned.stops.filter(
        (stop) => stop.workOrder.status !== "cancelled",
      );

      const fixed = live.filter(
        (stop) => stop.workOrder.status !== "scheduled",
      );

      const movable = live.filter(
        (stop) => stop.workOrder.status === "scheduled",
      );

      const pointOf = (stop: TechnicianStop<F>): RoutePoint | undefined =>
        routeOptions.locate(stop.workOrder);

      const lastFixed = fixed.findLast((stop) => pointOf(stop) !== undefined);
      const start = lastFixed ? pointOf(lastFixed) : routeOptions.start;

      const located = movable.flatMap((stop) => {
        const point = pointOf(stop);
        const window = routeOptions.window?.(stop.workOrder);

        return point === undefined
          ? []
          : [
              {
                id: stop.workOrder.id,
                point,
                durationMinutes:
                  routeOptions.durationMinutes?.(stop.workOrder) ?? 0,
                ...(window === undefined ? {} : { window }),
              },
            ];
      });

      return AsyncResult.from(async () =>
        ok(
          await optimizeLocated(
            located,
            movable.map((stop) => stop.workOrder.id),
            { ...routeOptions, ...(start === undefined ? {} : { start }) },
          ),
        ),
      ).andThen(({ optimization, order }) => {
        const legs = new Map(
          optimization.legs.flatMap((leg) =>
            leg.stopId === undefined ? [] : [[leg.stopId, leg] as const],
          ),
        );

        const arrivals = new Map(
          optimization.schedule.map((timing) => [timing.stopId, timing]),
        );

        const stopPlans = [
          ...fixed.map((stop) => ({ id: stop.workOrder.id })),
          ...order.map((id) => ({
            id,
            travelSeconds: legs.get(id)?.durationSeconds ?? null,
            travelMeters: legs.get(id)?.distanceMeters ?? null,
            arriveAt: arrivals.get(id)?.arriveAt.toString() ?? null,
          })),
        ];

        const name =
          optimization.source === "fallback"
            ? "nearest-neighbour"
            : (routeOptions.optimizer?.name ?? "nearest-neighbour");

        return tenant().andThen((organizationId) =>
          call(
            "optimize_dispatch_route",
            {
              tenant: organizationId,
              technician: technicianId,
              route_date: day.toString(),
              stop_plans: stopPlans,
              optimizer: name,
              replan,
            },
            (value): OptimizedRoute | undefined => {
              const row = recordOf(value, "optimize_dispatch_route");

              if (row["skipped"] === true) {
                return undefined;
              }

              return {
                optimization,
                route: {
                  id: textOf(row["id"]),
                  organizationId: textOf(row["organizationId"]),
                  technicianId: textOf(row["technicianId"]),
                  routeDate: dateOf(row["routeDate"]),
                  workOrderIds: stringsOf(row["stops"]),
                },
              };
            },
          ),
        );
      });
    });
  }

  const client: Dispatch<F> = {
    ...planningMethods(call, tenant),
    ...bookingClient(call),
    ...proposalClient(call, tenant),
    create: (input) =>
      tenant().andThen((organizationId) =>
        fields
          .args(input.fields)
          .andThen((checked) =>
            call(
              "create_work_order",
              {
                tenant: organizationId,
                title: input.title,
                description: input.description ?? null,
                priority: input.priority ?? "normal",
                location_id: input.locationId ?? null,
                asset_id: input.assetId ?? null,
                booking_id: input.bookingId ?? null,
                subject_type: input.subject?.type ?? null,
                subject_id: input.subject?.id ?? null,
                address: input.address ?? null,
                technician: input.technicianId ?? null,
                starts_at: instantArg(input.startsAt) ?? null,
                ends_at: instantArg(input.endsAt) ?? null,
                fields: checked,
              },
              one("create_work_order"),
            ).andThen(fields.row),
          ),
      ),
    update: ({ id, patch }) =>
      fields
        .args(patch.fields)
        .andThen((checked) =>
          call(
            "update_work_order",
            {
              work_order_id: id,
              title: patch.title ?? null,
              description: patch.description ?? null,
              priority: patch.priority ?? null,
              location_id: patch.locationId ?? null,
              asset_id: patch.assetId ?? null,
              address: patch.address ?? null,
              fields: checked,
            },
            one("update_work_order"),
          ).andThen(fields.row),
        ),
    schedule: ({ id, slot }) =>
      call(
        "schedule_work_order",
        {
          work_order_id: id,
          technician: slot.technicianId,
          starts_at: instantArg(slot.startsAt),
          ends_at: instantArg(slot.endsAt) ?? null,
        },
        one("schedule_work_order"),
      ).andThen(fields.row),
    unschedule: (id) =>
      call(
        "unschedule_work_order",
        { work_order_id: id },
        one("unschedule_work_order"),
      ).andThen(fields.row),
    setStatus: ({ id, status, note }) =>
      call(
        "set_work_order_status",
        { work_order_id: id, status, note: note ?? null },
        one("set_work_order_status"),
      ).andThen(fields.row),
    get: (id) =>
      call("get_work_order", { work_order_id: id }, (value) =>
        value === null || value === undefined
          ? null
          : workOrderOf(value, "get_work_order"),
      ).andThen((found) =>
        found === null
          ? AsyncResult.err(
              dbError("not_found", "Work order not found", {
                hint: "DISPATCH_NOT_FOUND",
              }),
            )
          : fields.row(found),
      ),
    list: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_work_orders",
          {
            tenant: organizationId,
            status: list.status ?? null,
            technician: list.technicianId ?? null,
            subject_type: list.subject?.type ?? null,
            subject_id: list.subject?.id ?? null,
            from_at: instantArg(list.from) ?? null,
            until_at: instantArg(list.until) ?? null,
            before: instantArg(list.before) ?? null,
            before_id: list.beforeId ?? null,
            page_size: list.limit ?? 50,
          },
          (value) => workOrdersOf(value, "list_work_orders"),
        ).andThen(fields.rows),
      ),
    page: (pageOptions) =>
      orders
        .page(pageOptions)
        .andThen((page) =>
          fields.rows(page.items).map((items) => ({ ...page, items })),
        ),
    facets: orders.facets,
    count: orders.count,
    board: (board) =>
      tenant().andThen((organizationId) =>
        call(
          "dispatch_board",
          {
            tenant: organizationId,
            from_date: board.from.toString(),
            to_date: board.to.toString(),
            technicians:
              board.technicianIds === undefined
                ? null
                : [...board.technicianIds],
          },
          (value) => {
            const row = recordOf(value, "dispatch_board");

            return {
              from: dateOf(row["from"]),
              to: dateOf(row["to"]),
              timeZone: textOf(row["timeZone"]),
              technicianIds: stringsOf(row["technicianIds"]),
              scheduled: workOrdersOf(row["scheduled"], "dispatch_board"),
              backlog: workOrdersOf(row["backlog"], "dispatch_board"),
            };
          },
        ).andThen((found) =>
          fields
            .rows(found.scheduled)
            .andThen((scheduled) =>
              fields
                .rows(found.backlog)
                .map((backlog) => ({ ...found, scheduled, backlog })),
            ),
        ),
      ),
    technicianDay: ({ day, technicianId }) =>
      tenant().andThen((organizationId) =>
        call(
          "technician_day",
          {
            tenant: organizationId,
            day: day.toString(),
            technician: technicianId ?? null,
          },
          (value) => {
            const row = recordOf(value, "technician_day");
            const routeId = optionalText(row["routeId"]);
            const sourceText = optionalText(row["source"]);

            const source: "manual" | "optimizer" | undefined =
              sourceText === "manual" || sourceText === "optimizer"
                ? sourceText
                : undefined;

            const optimizer = optionalText(row["optimizer"]);
            const optimizedAt = optionalInstant(row["optimizedAt"]);

            return {
              technicianId: textOf(row["technicianId"]),
              date: dateOf(row["date"]),
              ...(routeId === undefined ? {} : { routeId }),
              ...(source === undefined ? {} : { source }),
              ...(optimizer === undefined ? {} : { optimizer }),
              ...(optimizedAt === undefined ? {} : { optimizedAt }),
              stops: recordsOf(row["stops"], "technician_day").map((stop) => ({
                position: Number(stop["position"]),
                workOrder: workOrderOf(stop["workOrder"], "technician_day"),
                ...defined({
                  travelSeconds: optionalNumber(stop["travelSeconds"]),
                  travelMeters: optionalNumber(stop["travelMeters"]),
                  arriveAt: optionalInstant(stop["arriveAt"]),
                }),
              })),
            };
          },
        ).andThen((found) =>
          fields
            .rows(found.stops.map((stop) => stop.workOrder))
            .map((orders) => ({
              ...found,
              stops: found.stops.map((stop, index) => ({
                ...stop,
                // SAFETY: `rows` keeps one parsed row per input row, in order.
                workOrder: orders[index] as WorkOrder<F>,
              })),
            })),
        ),
      ),
    planRoute: ({ technicianId, day, workOrderIds }) =>
      tenant().andThen((organizationId) =>
        call(
          "plan_dispatch_route",
          {
            tenant: organizationId,
            technician: technicianId,
            route_date: day.toString(),
            work_orders: [...workOrderIds],
          },
          (value) => {
            const row = recordOf(value, "plan_dispatch_route");

            return {
              id: textOf(row["id"]),
              organizationId: textOf(row["organizationId"]),
              technicianId: textOf(row["technicianId"]),
              routeDate: dateOf(row["routeDate"]),
              workOrderIds: stringsOf(row["stops"]),
            };
          },
        ),
      ),
    optimizeRoute: ({ technicianId, day, options: routeOptions }) =>
      planWithOptimizer(technicianId, day, routeOptions, false).andThen(
        (result) =>
          Promise.resolve(
            result === undefined
              ? err(
                  dbError("unexpected", "The route plan was not saved", {
                    hint: "DISPATCH_ROUTE_INVALID",
                  }),
                )
              : ok(result),
          ),
      ),
    replanRoute: ({ technicianId, day, options: routeOptions }) =>
      planWithOptimizer(technicianId, day, routeOptions, true),
    recordPart: ({ workOrderId, input }) =>
      call(
        "record_work_order_part",
        {
          work_order_id: workOrderId,
          name: input.name,
          quantity: String(input.quantity),
          unit: input.unit ?? null,
          asset_id: input.assetId ?? null,
          variant_id: input.variantId ?? null,
          location_id: input.locationId ?? null,
        },
        (value) => partOf(value, "record_work_order_part"),
      ),
    parts: (workOrderId) =>
      call("list_work_order_parts", { work_order_id: workOrderId }, (value) =>
        recordsOf(value, "list_work_order_parts").map((row) =>
          partOf(row, "list_work_order_parts"),
        ),
      ),
    removePart: (partId) =>
      call(
        "delete_work_order_part",
        { part_id: partId },
        (value) => value === true,
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "dispatch",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
