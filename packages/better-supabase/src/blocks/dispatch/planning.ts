import { temporal } from "../../core/temporal-required.ts";

/** What happens to an item that depends on one that moves. */
export type DependencyBehavior = "shift" | "hold" | "warn";

/** A resource work can be planned on: a person, a vehicle or a machine. */
export interface PlanResource {
  readonly id: string;
  /** Hours the resource can work on a working day. Default 8. */
  readonly hoursPerDay?: number | undefined;
  /** ISO weekdays the resource works, 1 Monday to 7 Sunday. Default 1 to 5. */
  readonly workDays?: readonly number[] | undefined;
  /** Days the resource is away. */
  readonly offDays?: readonly (Temporal.PlainDate | string)[] | undefined;
  /** Skills the resource has, matched against `requires`. */
  readonly skills?: readonly string[] | undefined;
}

/** A dependency on another item: this item starts after that one ends. */
export interface PlanDependency {
  readonly itemId: string;
  /** What happens to this item when the other one moves. Default `warn`. */
  readonly behavior?: DependencyBehavior | undefined;
}

/**
 * An order, work order, phase or activity to plan, measured in hours. A phase
 * is an item with children in `phaseId`: plan the activities and group them by
 * `phaseId`.
 */
export interface PlanItem {
  readonly id: string;
  readonly hours: number;
  /** The phase the activity belongs to. */
  readonly phaseId?: string | undefined;
  /** The resource it must be planned on; without it any capable one does. */
  readonly resourceId?: string | undefined;
  /** Earliest day it may start. */
  readonly notBefore?: Temporal.PlainDate | string | undefined;
  readonly requires?: readonly string[] | undefined;
  readonly dependsOn?: readonly PlanDependency[] | undefined;
}

/** Hours on one day. */
export interface PlanAllocation {
  /** An ISO date. */
  readonly day: string;
  readonly hours: number;
}

/** An item with its place on the plan. */
export interface Placement {
  readonly itemId: string;
  readonly resourceId: string;
  readonly allocations: readonly PlanAllocation[];
  /** The first and last day of the allocations. */
  readonly start: string;
  readonly end: string;
}

export type UnplannedReason =
  | "no_capable_resource"
  | "no_capacity"
  | "dependency_unplanned"
  | "dependency_cycle";

export interface UnplannedItem {
  readonly itemId: string;
  readonly reason: UnplannedReason;
}

/** A plan is a draft: the planner proposes, a person confirms. */
export interface DraftPlan {
  readonly status: "draft";
  readonly placements: readonly Placement[];
  readonly unplanned: readonly UnplannedItem[];
}

export interface AutoPlanInput {
  readonly items: readonly PlanItem[];
  readonly resources: readonly PlanResource[];
  /** Plan from this day on. */
  readonly from: Temporal.PlainDate | string;
  /** Give up this many days after `from`. Default 366. */
  readonly horizonDays?: number | undefined;
  /** What is already planned; it uses capacity. */
  readonly existing?: readonly Placement[] | undefined;
}

const DEFAULT_HOURS = 8;
const DEFAULT_WEEK = [1, 2, 3, 4, 5];

function day(value: Temporal.PlainDate | string): Temporal.PlainDate {
  return typeof value === "string" ? temporal().PlainDate.from(value) : value;
}

const round = (hours: number): number => Math.round(hours * 100) / 100;

/** Hours already booked per resource and day. */
type Load = Map<string, Map<string, number>>;

function loadOf(placements: readonly Placement[]): Load {
  const load: Load = new Map();

  for (const placement of placements) {
    add(load, placement.resourceId, placement.allocations);
  }

  return load;
}

function add(
  load: Load,
  resourceId: string,
  allocations: readonly PlanAllocation[],
): void {
  const days = load.get(resourceId) ?? new Map<string, number>();

  for (const allocation of allocations) {
    days.set(
      allocation.day,
      round((days.get(allocation.day) ?? 0) + allocation.hours),
    );
  }

  load.set(resourceId, days);
}

function isWorkDay(resource: PlanResource, date: Temporal.PlainDate): boolean {
  const week = resource.workDays ?? DEFAULT_WEEK;

  return (
    week.includes(date.dayOfWeek) &&
    !(resource.offDays ?? []).some((off) => day(off).equals(date))
  );
}

/**
 * Fills the working days of `resource` from `earliest` with the item's hours,
 * up to the capacity each day has left. Returns nothing when the horizon runs
 * out first.
 */
function allocate(input: {
  readonly hours: number;
  readonly resource: PlanResource;
  readonly earliest: Temporal.PlainDate;
  readonly load: Load;
  readonly horizonEnd: Temporal.PlainDate;
}): readonly PlanAllocation[] | undefined {
  const capacity = input.resource.hoursPerDay ?? DEFAULT_HOURS;
  const booked = input.load.get(input.resource.id);
  const out: PlanAllocation[] = [];
  let left = input.hours;
  let cursor = input.earliest;

  while (left > 0.0001) {
    if (temporal().PlainDate.compare(cursor, input.horizonEnd) > 0) {
      return undefined;
    }

    if (isWorkDay(input.resource, cursor)) {
      const free = round(capacity - (booked?.get(cursor.toString()) ?? 0));

      if (free > 0) {
        const take = round(Math.min(free, left));

        out.push({ day: cursor.toString(), hours: take });
        left = round(left - take);
      }
    }

    cursor = cursor.add({ days: 1 });
  }

  return out;
}

const endOf = (allocations: readonly PlanAllocation[]): string =>
  allocations.at(-1)?.day ?? "";

function placement(
  itemId: string,
  resourceId: string,
  allocations: readonly PlanAllocation[],
): Placement {
  return {
    itemId,
    resourceId,
    allocations,
    start: allocations[0]?.day ?? "",
    end: endOf(allocations),
  };
}

/**
 * Plans items onto resources, in hours. Items are taken in dependency order and
 * then by id. Each goes to the capable resource that finishes it first, ties to
 * the lower resource id, and starts after every item it depends on ends and not
 * before its own `notBefore`. It reads and writes nothing, so the result is
 * repeatable; a person confirms the draft.
 */
export function autoPlan(input: AutoPlanInput): DraftPlan {
  const from = day(input.from);
  const horizonEnd = from.add({ days: input.horizonDays ?? 366 });
  const load = loadOf(input.existing ?? []);

  const placed = new Map<string, Placement>(
    (input.existing ?? []).map((each) => [each.itemId, each]),
  );

  const byId = new Map(input.items.map((item) => [item.id, item]));
  const placements: Placement[] = [];
  const unplanned: UnplannedItem[] = [];
  const state = new Map<string, "visiting" | "done">();

  const resources = [...input.resources].toSorted((a, b) =>
    a.id.localeCompare(b.id),
  );

  const visit = (item: PlanItem): void => {
    if (state.get(item.id) === "done" || placed.has(item.id)) {
      return;
    }

    if (state.get(item.id) === "visiting") {
      unplanned.push({ itemId: item.id, reason: "dependency_cycle" });
      state.set(item.id, "done");

      return;
    }

    state.set(item.id, "visiting");

    let earliest = item.notBefore === undefined ? from : day(item.notBefore);

    if (temporal().PlainDate.compare(earliest, from) < 0) {
      earliest = from;
    }

    let blocked = false;

    for (const dependency of item.dependsOn ?? []) {
      const other = byId.get(dependency.itemId);

      if (other !== undefined) {
        visit(other);
      }

      const done = placed.get(dependency.itemId);

      if (done === undefined) {
        blocked = true;
      } else {
        const after = day(done.end).add({ days: 1 });

        if (temporal().PlainDate.compare(after, earliest) > 0) {
          earliest = after;
        }
      }
    }

    state.set(item.id, "done");

    if (placed.has(item.id) || unplanned.some((u) => u.itemId === item.id)) {
      return;
    }

    if (blocked) {
      unplanned.push({ itemId: item.id, reason: "dependency_unplanned" });

      return;
    }

    const capable = resources.filter(
      (resource) =>
        (item.resourceId === undefined || item.resourceId === resource.id) &&
        (item.requires ?? []).every((skill) =>
          (resource.skills ?? []).includes(skill),
        ),
    );

    if (capable.length === 0) {
      unplanned.push({ itemId: item.id, reason: "no_capable_resource" });

      return;
    }

    let best: Placement | undefined;

    for (const resource of capable) {
      const allocations = allocate({
        hours: item.hours,
        resource,
        earliest,
        load,
        horizonEnd,
      });

      if (
        allocations !== undefined &&
        (best === undefined || endOf(allocations) < best.end)
      ) {
        best = placement(item.id, resource.id, allocations);
      }
    }

    if (best === undefined) {
      unplanned.push({ itemId: item.id, reason: "no_capacity" });

      return;
    }

    add(load, best.resourceId, best.allocations);
    placed.set(item.id, best);
    placements.push(best);
  };

  for (const item of input.items.toSorted((a, b) => a.id.localeCompare(b.id))) {
    visit(item);
  }

  return { status: "draft", placements, unplanned };
}

/** A note on a move. */
export interface MoveWarning {
  readonly itemId: string;
  readonly code: "DISPATCH_DEPENDENCY_VIOLATED" | "DISPATCH_NO_CAPACITY";
  /** The item it depends on or that moved. */
  readonly otherItemId?: string;
}

/** What `moveItem` returns. Nothing is written. */
export interface MoveResult {
  /** The new places of the item and of every item that shifted along. */
  readonly placements: readonly Placement[];
  /** Items that shifted along, in the order they moved. */
  readonly shifted: readonly string[];
  /** Items left in place on purpose. */
  readonly held: readonly string[];
  readonly warnings: readonly MoveWarning[];
}

export interface MoveItemInput {
  readonly items: readonly PlanItem[];
  readonly resources: readonly PlanResource[];
  readonly plan: readonly Placement[];
  readonly itemId: string;
  /** The day the item should start. */
  readonly start: Temporal.PlainDate | string;
  /** Move it to another resource. */
  readonly resourceId?: string | undefined;
  readonly horizonDays?: number | undefined;
}

/**
 * Moves one planned item. Each item that depends on it follows its own
 * behavior: `shift` keeps its gap and moves too (and so do its dependents),
 * `hold` stays where it is, `warn` stays and is reported when it now starts
 * before the moved item ends. The other placements keep their capacity, so a
 * move that finds no room is a warning and leaves the item where it was.
 */
export function moveItem(input: MoveItemInput): MoveResult {
  const byId = new Map(input.items.map((item) => [item.id, item]));
  const resources = new Map(input.resources.map((each) => [each.id, each]));
  const plan = new Map(input.plan.map((each) => [each.itemId, each]));
  const moved = new Map<string, Placement>();
  const shifted: string[] = [];
  const held: string[] = [];
  const warnings: MoveWarning[] = [];

  const replan = (
    itemId: string,
    earliest: Temporal.PlainDate,
    resourceId: string | undefined,
  ): Placement | undefined => {
    const item = byId.get(itemId);
    const current = moved.get(itemId) ?? plan.get(itemId);
    const resource = resources.get(resourceId ?? current?.resourceId ?? "");

    if (item === undefined || resource === undefined) {
      return undefined;
    }

    // Everything but this item holds its capacity.
    const others = [...plan.values(), ...moved.values()].filter(
      (each) => each.itemId !== itemId,
    );

    const latest = new Map<string, Placement>();

    for (const each of others) {
      latest.set(each.itemId, moved.get(each.itemId) ?? each);
    }

    const allocations = allocate({
      hours: item.hours,
      resource,
      earliest,
      load: loadOf([...latest.values()]),
      horizonEnd: earliest.add({ days: input.horizonDays ?? 366 }),
    });

    return allocations === undefined
      ? undefined
      : placement(itemId, resource.id, allocations);
  };

  const first = replan(input.itemId, day(input.start), input.resourceId);

  if (first === undefined) {
    return {
      placements: [],
      shifted,
      held,
      warnings: [{ itemId: input.itemId, code: "DISPATCH_NO_CAPACITY" }],
    };
  }

  const before = new Map(plan);

  moved.set(input.itemId, first);

  const follow = (predecessorId: string): void => {
    const predecessor = moved.get(predecessorId);
    const old = before.get(predecessorId);

    if (predecessor === undefined || old === undefined) {
      return;
    }

    for (const item of input.items) {
      const link = (item.dependsOn ?? []).find(
        (each) => each.itemId === predecessorId,
      );

      const current = before.get(item.id);

      if (link === undefined || current === undefined || moved.has(item.id)) {
        continue;
      }

      const behavior = link.behavior ?? "warn";

      if (behavior === "shift") {
        // Keep the gap between the predecessor's end and this item's start.
        const gap = day(old.end).until(day(current.start), {
          largestUnit: "days",
        }).days;

        const next = replan(
          item.id,
          day(predecessor.end).add({ days: Math.max(gap, 1) }),
          undefined,
        );

        if (next === undefined) {
          warnings.push({
            itemId: item.id,
            code: "DISPATCH_NO_CAPACITY",
            otherItemId: predecessorId,
          });
        } else {
          moved.set(item.id, next);
          shifted.push(item.id);
          follow(item.id);
        }
      } else if (behavior === "hold") {
        held.push(item.id);
      } else if (
        temporal().PlainDate.compare(
          day(current.start),
          day(predecessor.end),
        ) <= 0
      ) {
        warnings.push({
          itemId: item.id,
          code: "DISPATCH_DEPENDENCY_VIOLATED",
          otherItemId: predecessorId,
        });
      }
    }
  };

  follow(input.itemId);

  return { placements: [...moved.values()], shifted, held, warnings };
}

/** Hours against capacity for one resource over one period. */
export interface WorkloadEntry {
  readonly resourceId: string;
  /** The first day of the period, an ISO date. */
  readonly periodStart: string;
  readonly hours: number;
  /** The hours the resource can work in the period. */
  readonly capacityHours: number;
  /** Hours over capacity times threshold, in hours; 0 when within it. */
  readonly shortageHours: number;
  /** Hours as a share of capacity, in basis points. */
  readonly loadBps: number;
  readonly overThreshold: boolean;
}

export interface WorkloadInput {
  readonly resources: readonly PlanResource[];
  readonly plan: readonly Placement[];
  readonly from: Temporal.PlainDate | string;
  /** The last day of the range, inclusive. */
  readonly to: Temporal.PlainDate | string;
  /** `day` or `week` (weeks start on Monday). Default `week`. */
  readonly period?: "day" | "week" | undefined;
  /**
   * The share of capacity above which a period is flagged, in basis points.
   * Default 10000.
   */
  readonly thresholdBps?: number | undefined;
}

/**
 * Hours per resource and period against the capacity of the same period. A
 * period over `thresholdBps` of its capacity is flagged and reports how many
 * hours it is over. A period with no capacity (a week off) and any hours is
 * flagged with the hours as the shortage.
 */
export function workload(input: WorkloadInput): readonly WorkloadEntry[] {
  const from = day(input.from);
  const to = day(input.to);
  const weekly = (input.period ?? "week") === "week";
  const threshold = input.thresholdBps ?? 10_000;

  const keyOf = (date: Temporal.PlainDate): string =>
    (weekly ? date.subtract({ days: date.dayOfWeek - 1 }) : date).toString();

  const out: WorkloadEntry[] = [];
  const periods: string[] = [];

  for (
    let cursor = from;
    temporal().PlainDate.compare(cursor, to) <= 0;
    cursor = cursor.add({ days: 1 })
  ) {
    const key = keyOf(cursor);

    if (!periods.includes(key)) {
      periods.push(key);
    }
  }

  for (const resource of [...input.resources].toSorted((a, b) =>
    a.id.localeCompare(b.id),
  )) {
    const capacity = new Map<string, number>();

    for (
      let cursor = from;
      temporal().PlainDate.compare(cursor, to) <= 0;
      cursor = cursor.add({ days: 1 })
    ) {
      if (isWorkDay(resource, cursor)) {
        const key = keyOf(cursor);

        capacity.set(
          key,
          (capacity.get(key) ?? 0) + (resource.hoursPerDay ?? DEFAULT_HOURS),
        );
      }
    }

    const hours = new Map<string, number>();

    for (const each of input.plan) {
      if (each.resourceId !== resource.id) {
        continue;
      }

      for (const allocation of each.allocations) {
        const date = day(allocation.day);

        if (
          temporal().PlainDate.compare(date, from) >= 0 &&
          temporal().PlainDate.compare(date, to) <= 0
        ) {
          const key = keyOf(date);

          hours.set(key, (hours.get(key) ?? 0) + allocation.hours);
        }
      }
    }

    for (const key of periods) {
      const used = round(hours.get(key) ?? 0);
      const cap = capacity.get(key) ?? 0;
      const allowed = (cap * threshold) / 10_000;
      const over = used > allowed + 0.0001;

      out.push({
        resourceId: resource.id,
        periodStart: key,
        hours: used,
        capacityHours: cap,
        shortageHours: over ? round(used - allowed) : 0,
        loadBps:
          cap === 0
            ? used > 0
              ? Number.POSITIVE_INFINITY
              : 0
            : Math.round((used * 10_000) / cap),
        overThreshold: over,
      });
    }
  }

  return out;
}
