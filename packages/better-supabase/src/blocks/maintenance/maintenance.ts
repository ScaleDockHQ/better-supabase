import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { CountOptions, FacetOptions } from "../../core/entity-list.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { BlockOptions } from "../shared.ts";

import { foundRow } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList } from "../../core/entity-list.ts";
import {
  MAINTENANCE_CALIBRATION_RESULTS,
  MAINTENANCE_PLAN_KINDS,
  MAINTENANCE_PLAN_STATUSES,
  MAINTENANCE_PRIORITIES,
} from "../../sql/modules/maintenance-values.ts";
import {
  applyTemporal,
  blockCall,
  enumOrThrow,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import {
  maintenanceCalibrationListSurface,
  maintenanceMeterListSurface,
  maintenancePlanListSurface,
} from "./lists.ts";

/** What triggers a plan: elapsed days, a meter or an RRULE. */
export type MaintenancePlanKind = (typeof MAINTENANCE_PLAN_KINDS)[number];

/** Whether a plan generates work orders. */
export type MaintenancePlanStatus = (typeof MAINTENANCE_PLAN_STATUSES)[number];

/** How urgent a plan's work orders are. */
export type MaintenancePriority = (typeof MAINTENANCE_PRIORITIES)[number];

/** How a calibration ended. */
export type MaintenanceCalibrationResult =
  (typeof MAINTENANCE_CALIBRATION_RESULTS)[number];

/** A spare part a plan puts on its work orders. */
export interface MaintenancePart {
  readonly id: string;
  readonly name: string;
  /** A decimal string. */
  readonly quantity: string;
  /** The inventory variant, when the part is stocked. */
  readonly variantId?: string;
}

/** A preventive maintenance plan. */
export interface MaintenancePlan {
  readonly id: string;
  readonly organizationId: string;
  readonly title: string;
  readonly kind: MaintenancePlanKind;
  readonly assetId?: string;
  readonly everyDays?: number;
  /**
   * Days before the plan falls due that its work order opens: the plan counts
   * as `due` from `nextDueAt` less `leadDays`. 0 opens it on the due date.
   */
  readonly leadDays: number;
  readonly meterId?: string;
  /** A decimal string. */
  readonly everyValue?: string;
  /** An `rrule` plan's recurrence rule (RFC 5545), read in `tz` from `dtstart`. */
  readonly rrule?: string;
  readonly dtstart?: Temporal.Instant;
  /** The IANA time zone the rule is read in. Default `UTC`. */
  readonly tz: string;
  /** Qualification type keys the technician of its work order must hold. */
  readonly requiredQualifications: readonly string[];
  readonly priority: MaintenancePriority;
  readonly status: MaintenancePlanStatus;
  readonly lastDoneAt?: Temporal.Instant;
  readonly nextDueAt?: Temporal.Instant;
  /** The open dispatch work order, if one was generated. */
  readonly workOrderId?: string;
  /** The open task, with `workItems: "tasks"`, if one was generated. */
  readonly taskId?: string;
  /** Whether a work order should be generated now. */
  readonly due: boolean;
  /**
   * The meter reading the plan falls due at, for a `meter` or `time_or_meter`
   * plan. Decimal text.
   */
  readonly nextDueValue?: string;
  /** The plan meter's latest reading, decimal text. */
  readonly meterReading?: string;
  /** Set while the plan is archived. */
  readonly archivedAt?: Temporal.Instant;
  readonly parts: readonly MaintenancePart[];
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** A meter, such as hours run. */
export interface MaintenanceMeter {
  readonly id: string;
  readonly organizationId: string;
  readonly name: string;
  readonly unit: string;
  readonly assetId?: string;
  /** The latest reading as the meter shows it, a decimal string. */
  readonly reading: string;
  /**
   * The lifetime total over every replacement, a decimal string. Plans count in
   * it, so a replaced meter never moves them.
   */
  readonly total: string;
  /**
   * The unit of the asset's own readings the meter follows: a reading of either
   * one reaches both.
   */
  readonly assetUnit?: string;
  readonly readAt?: Temporal.Instant;
  readonly createdAt: Temporal.Instant;
}

/** One reading in a meter's history. */
export interface MaintenanceMeterReading {
  readonly id: string;
  readonly meterId: string;
  /** A decimal string. */
  readonly value: string;
  readonly readAt: Temporal.Instant;
  readonly readBy?: string;
  /** Whether it is the first reading of a new or reset meter. */
  readonly replaced: boolean;
  /** Why the meter was replaced or the reading corrected. */
  readonly reason?: string;
  /** The wrong reading this one stands in for. */
  readonly correctsId?: string;
  /** Set when the reading was corrected or taken back. */
  readonly voidedAt?: Temporal.Instant;
  readonly voidedBy?: string;
}

/** A calibration of an instrument. */
export interface MaintenanceCalibration {
  readonly id: string;
  readonly organizationId: string;
  readonly assetId?: string;
  readonly instrument: string;
  readonly performedAt: Temporal.Instant;
  readonly dueAt: Temporal.Instant;
  readonly result: MaintenanceCalibrationResult;
  readonly reference?: string;
  readonly performedBy?: string;
  /** The qualification type keys the person who calibrated held. */
  readonly qualifications: readonly string[];
}

/** A work order the generator opened for a plan. */
export interface MaintenanceGenerated {
  readonly planId: string;
  readonly workOrderId: string;
}

/** A task `generateTasks` opened for a plan. */
export interface MaintenanceGeneratedTask {
  readonly planId: string;
  readonly taskId: string;
}

export interface MaintenancePlanInput {
  readonly title: string;
  readonly kind: MaintenancePlanKind;
  /** Required for a time plan. */
  readonly everyDays?: number;
  /**
   * Opens the work order this many days before the plan falls due, 0 to 365.
   * Default 0. It moves the date of a time, rrule or time_or_meter plan; a
   * meter plan has its own `meterMargin` filter.
   */
  readonly leadDays?: number;
  /** Required for a meter plan. */
  readonly meterId?: string;
  /** Required for a meter plan, a decimal string. */
  readonly everyValue?: string;
  /**
   * Required for an `rrule` plan: `FREQ` of DAILY, WEEKLY, MONTHLY or YEARLY
   * with INTERVAL, COUNT, UNTIL, BYDAY, BYMONTHDAY, BYMONTH, BYSETPOS and WKST,
   * for example `FREQ=MONTHLY;BYDAY=1MO`.
   */
  readonly rrule?: string;
  /** Required for an `rrule` plan: the first occurrence's start. */
  readonly dtstart?: Temporal.Instant;
  /** The IANA time zone of the rule. Default `UTC`. */
  readonly tz?: string;
  /** Qualification type keys the technician must hold; needs `qualifications`. */
  readonly requiredQualifications?: readonly string[];
  readonly assetId?: string | null;
  /** Default `normal`. */
  readonly priority?: MaintenancePriority;
  readonly parts?: readonly {
    readonly name: string;
    /** Default 1. */
    readonly quantity?: string | number;
    readonly variantId?: string | null;
  }[];
}

/** What `updatePlan` changes; the kind and meter stay. */
export type MaintenancePlanChange = Partial<
  Omit<MaintenancePlanInput, "kind" | "meterId"> & {
    readonly status: MaintenancePlanStatus;
  }
>;

export interface MaintenanceCalibrationInput {
  readonly assetId?: string | null;
  readonly instrument: string;
  readonly performedAt: Temporal.Instant;
  /** On or after `performedAt`. */
  readonly dueAt: Temporal.Instant;
  readonly result: MaintenanceCalibrationResult;
  readonly reference?: string | null;
  /**
   * Qualification type keys the signed-in person must hold on `performedAt`;
   * needs the `qualifications` block.
   */
  readonly qualifications?: readonly string[];
}

export interface MaintenancePlanListOptions {
  readonly status?: MaintenancePlanStatus;
  readonly kind?: MaintenancePlanKind;
  readonly assetId?: string;
  /** Only the plans that are due now. */
  readonly due?: boolean;
  /**
   * Only the plans due within this many days, or within `meterMargin` units of
   * their meter, whichever the plan uses. Either one alone also filters.
   */
  readonly dueWithinDays?: number;
  /** Meter units ahead, as decimal text, such as `"20"` hours. */
  readonly meterMargin?: string;
  /** `true` lists only the archived plans; archived plans are hidden otherwise. */
  readonly archived?: boolean;
  /** 1 to 200. Default 50. */
  readonly limit?: number;
}

export interface MaintenanceCalibrationListOptions {
  readonly assetId?: string;
  /** Due on or before. */
  readonly dueBefore?: Temporal.Instant;
  /** 1 to 200. Default 50. */
  readonly limit?: number;
}

export interface Maintenance {
  /** Creates a plan; needs `maintenance.manage`. */
  createPlan(input: MaintenancePlanInput): AsyncResult<MaintenancePlan>;
  updatePlan(input: {
    planId: string;
    change: MaintenancePlanChange;
  }): AsyncResult<MaintenancePlan>;
  /**
   * Needs `maintenance.manage`. Archives a plan: it stops opening work orders
   * and leaves `listPlans`, keeps its parts and its open work order, and
   * `maintenance_plan.archived` is recorded.
   */
  archivePlan(planId: string): AsyncResult<MaintenancePlan>;
  /** Brings an archived plan back; records `maintenance_plan.restored`. */
  restorePlan(planId: string): AsyncResult<MaintenancePlan>;
  /**
   * Removes a plan and its parts for good (hard delete). `permissions.purge`
   * gates this, falling back to `maintenance.manage`; records
   * `maintenance_plan.purged`.
   */
  purgePlan(planId: string): AsyncResult<MaintenancePlan>;
  /** One plan with its parts and whether it is due; needs `maintenance.read`. */
  getPlan(planId: string): AsyncResult<MaintenancePlan>;
  listPlans(
    options?: MaintenancePlanListOptions,
  ): AsyncResult<readonly MaintenancePlan[]>;
  /**
   * One keyset page of maintenance plans, in the order of `sort` (the default
   * order without it), with `hasMore` and a `nextCursor` to pass as `after`.
   */
  planPage(options?: PageOptions): AsyncResult<ListPage<MaintenancePlan>>;
  /**
   * The values of each facet of maintenance plans and their counts, under the
   * page's filters.
   */
  planFacets(options?: FacetOptions): AsyncResult<readonly FacetResult[]>;
  /** How many of maintenance plans match the page's filters. */
  planCount(options?: CountOptions): AsyncResult<Count>;
  /**
   * Opens a dispatch work order, with the plan's parts, for every due plan that
   * has none open. A done work order moves the plan's next due date.
   */
  generateWorkOrders(): AsyncResult<readonly MaintenanceGenerated[]>;
  /**
   * Opens a task for every due plan without an open one, with
   * `options.workItems: "tasks"`. The plan moves on when its task completes.
   */
  generateTasks(): AsyncResult<readonly MaintenanceGeneratedTask[]>;
  /** Adds a meter; needs `maintenance.manage`. */
  createMeter(input: {
    readonly name: string;
    readonly unit: string;
    readonly assetId?: string;
    /**
     * The unit of the asset's own readings to follow, such as `km`. Default:
     * the meter's unit, unless another meter follows it; `null` follows none.
     * Needs the `assets` block.
     */
    readonly assetUnit?: string | null;
  }): AsyncResult<MaintenanceMeter>;
  /**
   * Records a reading; needs `maintenance.record`. It is never below the
   * reading before it, nor above the one after it. After a wrong high reading,
   * use `correctReading`; after a new meter, `replaceMeter`.
   */
  recordReading(input: {
    meterId: string;
    value: string | number;
    readAt?: Temporal.Instant | undefined;
  }): AsyncResult<MaintenanceMeter>;
  /**
   * Corrects a reading, or takes it back with `value: null`. The wrong one
   * stays in `listReadings({ voided: true })`. Needs `maintenance.manage`, or
   * `maintenance.record` for a reading the caller recorded.
   */
  correctReading(input: {
    readingId: string;
    value: string | number | null;
    /** 1 to 500 characters. */
    reason: string;
  }): AsyncResult<MaintenanceMeter>;
  /**
   * Starts a new or reset meter. The lifetime `total` goes on, so plans keep
   * their place. Needs `maintenance.manage`.
   */
  replaceMeter(input: {
    meterId: string;
    /** 1 to 500 characters. */
    reason: string;
    /** What the new meter shows. Default 0. */
    startValue?: string | number | undefined;
    /** What the old meter showed last. Default: its latest reading. */
    finalValue?: string | number | undefined;
    replacedAt?: Temporal.Instant | undefined;
  }): AsyncResult<MaintenanceMeter>;
  /**
   * Makes a meter follow the readings of its asset in `assetUnit`, or stop with
   * `null`. Needs the `assets` block and `maintenance.manage`.
   */
  followAsset(input: {
    meterId: string;
    assetUnit: string | null;
  }): AsyncResult<MaintenanceMeter>;
  /** A meter's readings, newest first; needs `maintenance.read`. */
  listReadings(input: {
    meterId: string;
    /** `true` includes the corrected readings. */
    voided?: boolean | undefined;
    /** 1 to 200. Default 50. */
    limit?: number | undefined;
  }): AsyncResult<readonly MaintenanceMeterReading[]>;
  /**
   * One keyset page of meters, by name unless `sort` says otherwise, with
   * `hasMore` and a `nextCursor` to pass as `after`.
   */
  meterPage(options?: PageOptions): AsyncResult<ListPage<MaintenanceMeter>>;
  /**
   * The values of each facet of meters and their counts, under the page's
   * filters.
   */
  meterFacets(options?: FacetOptions): AsyncResult<readonly FacetResult[]>;
  /** How many meters match the page's filters. */
  meterCount(options?: CountOptions): AsyncResult<Count>;
  /** One meter, or a `not_found` error; needs `maintenance.read`. */
  getMeter(meterId: string): AsyncResult<MaintenanceMeter>;
  recordCalibration(
    input: MaintenanceCalibrationInput,
  ): AsyncResult<MaintenanceCalibration>;
  /** One calibration; needs `maintenance.read`. */
  getCalibration(calibrationId: string): AsyncResult<MaintenanceCalibration>;
  listCalibrations(
    options?: MaintenanceCalibrationListOptions,
  ): AsyncResult<readonly MaintenanceCalibration[]>;
  /**
   * One keyset page of calibrations, in the order of `sort` (the default order
   * without it), with `hasMore` and a `nextCursor` to pass as `after`.
   */
  calibrationPage(
    options?: PageOptions,
  ): AsyncResult<ListPage<MaintenanceCalibration>>;
  /**
   * The values of each facet of calibrations and their counts, under the page's
   * filters.
   */
  calibrationFacets(
    options?: FacetOptions,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many of calibrations match the page's filters. */
  calibrationCount(options?: CountOptions): AsyncResult<Count>;
}

/** Options for {@link createMaintenance}. */
export interface MaintenanceOptions extends BlockOptions {
  /** `before` and `after` hooks per method (ADR 0015). */
  readonly hooks?: NoInfer<BlockHooks<Maintenance>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
}

function optional<K extends string, V>(
  key: K,
  value: V | undefined,
): { readonly [P in K]?: V } {
  // SAFETY: a one-key object literal for the key the caller names.
  return (value === undefined ? {} : { [key]: value }) as {
    readonly [P in K]?: V;
  };
}

const definedOf = (input: object): Record<string, unknown> =>
  Object.fromEntries(
    Object.entries(input).filter(([, value]) => value !== undefined),
  );

function keysOf(value: unknown): readonly string[] {
  return Array.isArray(value)
    ? value.filter((key): key is string => typeof key === "string")
    : [];
}

function partOf(value: unknown, fn: string): MaintenancePart {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    name: textOf(row["name"]),
    quantity: textOf(row["quantity"]),
    ...optional("variantId", optionalText(row["variantId"])),
  };
}

function planOf(value: unknown, fn: string): MaintenancePlan {
  const row = recordOf(value, fn);
  const everyDays = row["everyDays"];

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    title: textOf(row["title"]),
    kind: enumOrThrow(row["kind"], MAINTENANCE_PLAN_KINDS, "plan kind"),
    priority: enumOrThrow(
      row["priority"],
      MAINTENANCE_PRIORITIES,
      "plan priority",
    ),
    status: enumOrThrow(
      row["status"],
      MAINTENANCE_PLAN_STATUSES,
      "plan status",
    ),
    tz: optionalText(row["tz"]) ?? "UTC",
    leadDays: typeof row["leadDays"] === "number" ? row["leadDays"] : 0,
    requiredQualifications: keysOf(row["requiredQualifications"]),
    due: row["due"] === true,
    ...optional("nextDueValue", optionalText(row["nextDueValue"])),
    ...optional("meterReading", optionalText(row["meterReading"])),
    ...optional("archivedAt", optionalInstant(row["archivedAt"])),
    parts: recordsOf(row["parts"] ?? [], fn).map((part) => partOf(part, fn)),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional("assetId", optionalText(row["assetId"])),
    ...optional(
      "everyDays",
      typeof everyDays === "number" ? everyDays : undefined,
    ),
    ...optional("meterId", optionalText(row["meterId"])),
    ...optional("everyValue", optionalText(row["everyValue"])),
    ...optional("rrule", optionalText(row["rrule"])),
    ...optional("dtstart", optionalInstant(row["dtstart"])),
    ...optional("lastDoneAt", optionalInstant(row["lastDoneAt"])),
    ...optional("nextDueAt", optionalInstant(row["nextDueAt"])),
    ...optional("workOrderId", optionalText(row["workOrderId"])),
    ...optional("taskId", optionalText(row["taskId"])),
  };
}

function meterOf(value: unknown, fn: string): MaintenanceMeter {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    name: textOf(row["name"]),
    unit: textOf(row["unit"]),
    reading: textOf(row["reading"]),
    total: optionalText(row["total"]) ?? textOf(row["reading"]),
    ...optional("assetUnit", optionalText(row["assetUnit"])),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional("assetId", optionalText(row["assetId"])),
    ...optional("readAt", optionalInstant(row["readAt"])),
  };
}

function readingOf(value: unknown, fn: string): MaintenanceMeterReading {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    meterId: textOf(row["meterId"]),
    value: textOf(row["value"]),
    readAt: requiredInstant(row["readAt"], "readAt"),
    replaced: row["replaced"] === true,
    ...optional("readBy", optionalText(row["readBy"])),
    ...optional("reason", optionalText(row["reason"])),
    ...optional("correctsId", optionalText(row["correctsId"])),
    ...optional("voidedAt", optionalInstant(row["voidedAt"])),
    ...optional("voidedBy", optionalText(row["voidedBy"])),
  };
}

function calibrationOf(value: unknown, fn: string): MaintenanceCalibration {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    instrument: textOf(row["instrument"]),
    performedAt: requiredInstant(row["performedAt"], "performedAt"),
    dueAt: requiredInstant(row["dueAt"], "dueAt"),
    result: enumOrThrow(
      row["result"],
      MAINTENANCE_CALIBRATION_RESULTS,
      "calibration result",
    ),
    qualifications: keysOf(row["qualifications"]),
    ...optional("assetId", optionalText(row["assetId"])),
    ...optional("reference", optionalText(row["reference"])),
    ...optional("performedBy", optionalText(row["performedBy"])),
  };
}

function planArgs(
  input: Partial<MaintenancePlanInput> & { readonly status?: string },
): Record<string, unknown> {
  const { parts, dtstart, ...rest } = input;

  return definedOf({
    ...rest,
    dtstart: dtstart?.toString(),
    parts: parts?.map((part) =>
      definedOf({
        name: part.name,
        quantity:
          part.quantity === undefined ? undefined : String(part.quantity),
        variantId: part.variantId,
      }),
    ),
  });
}

/**
 * Maintenance: preventive plans by time, meter or RRULE that open dispatch work
 * orders with their spare parts, meter readings and calibrations.
 */
export function createMaintenance(options: MaintenanceOptions): Maintenance {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);
  const plan = (fn: string) => (value: unknown) => planOf(value, fn);
  const meter = (fn: string) => (value: unknown) => meterOf(value, fn);

  const plans = entityList({
    entity: "maintenance_plan",
    surface: maintenancePlanListSurface,
    call,
    tenant,
    fn: "list_maintenance_plans",
    rowOf: planOf,
  });

  const calibrations = entityList({
    entity: "maintenance_calibration",
    surface: maintenanceCalibrationListSurface,
    call,
    tenant,
    fn: "list_calibrations",
    rowOf: calibrationOf,
  });

  const meters = entityList({
    entity: "maintenance_meter",
    surface: maintenanceMeterListSurface,
    call,
    tenant,
    fn: "page_maintenance_meters",
    rowOf: meterOf,
  });

  const client: Maintenance = {
    createPlan: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "create_maintenance_plan",
          { tenant: organizationId, input: planArgs(input) },
          plan("create_maintenance_plan"),
        ),
      ),
    updatePlan: ({ planId, change }) =>
      call(
        "update_maintenance_plan",
        { plan_id: planId, changes: planArgs(change) },
        plan("update_maintenance_plan"),
      ),
    archivePlan: (planId) =>
      call(
        "archive_maintenance_plan",
        { plan_id: planId },
        plan("archive_maintenance_plan"),
      ),
    restorePlan: (planId) =>
      call(
        "restore_maintenance_plan",
        { plan_id: planId },
        plan("restore_maintenance_plan"),
      ),
    purgePlan: (planId) =>
      call(
        "purge_maintenance_plan",
        { plan_id: planId },
        plan("purge_maintenance_plan"),
      ),
    getPlan: (planId) =>
      call(
        "get_maintenance_plan",
        { plan_id: planId },
        plan("get_maintenance_plan"),
      ),
    listPlans: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_maintenance_plans",
          {
            tenant: organizationId,
            filters: definedOf({
              status: list.status,
              kind: list.kind,
              assetId: list.assetId,
              due: list.due,
              dueWithinDays: list.dueWithinDays,
              meterMargin: list.meterMargin,
              archived: list.archived,
              limit: list.limit,
            }),
          },
          (value) =>
            recordsOf(value, "list_maintenance_plans").map((row) =>
              planOf(row, "list_maintenance_plans"),
            ),
        ),
      ),
    planPage: plans.page,
    planFacets: plans.facets,
    planCount: plans.count,
    generateWorkOrders: () =>
      tenant().andThen((organizationId) =>
        call(
          "generate_maintenance_work_orders",
          { tenant: organizationId },
          (value) =>
            recordsOf(value, "generate_maintenance_work_orders").map((row) => ({
              planId: textOf(row["planId"]),
              workOrderId: textOf(row["workOrderId"]),
            })),
        ),
      ),
    generateTasks: () =>
      tenant().andThen((organizationId) =>
        call(
          "generate_maintenance_tasks",
          { tenant: organizationId },
          (value) =>
            recordsOf(value, "generate_maintenance_tasks").map((row) => ({
              planId: textOf(row["planId"]),
              taskId: textOf(row["taskId"]),
            })),
        ),
      ),
    createMeter: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "create_maintenance_meter",
          {
            tenant: organizationId,
            name: input.name,
            unit: input.unit,
            asset_id: input.assetId ?? null,
            // Left out unless given: without the assets block the function has
            // no such argument.
            ...(input.assetUnit === undefined
              ? {}
              : { asset_unit: input.assetUnit ?? "" }),
          },
          meter("create_maintenance_meter"),
        ),
      ),
    correctReading: ({ readingId, value, reason }) =>
      call(
        "correct_meter_reading",
        {
          reading_id: readingId,
          value: value === null ? null : String(value),
          reason,
        },
        meter("correct_meter_reading"),
      ),
    replaceMeter: ({ meterId, reason, startValue, finalValue, replacedAt }) =>
      call(
        "replace_maintenance_meter",
        {
          meter_id: meterId,
          reason,
          start_value: String(startValue ?? 0),
          final_value: finalValue === undefined ? null : String(finalValue),
          replaced_at: replacedAt?.toString() ?? null,
        },
        meter("replace_maintenance_meter"),
      ),
    followAsset: ({ meterId, assetUnit }) =>
      call(
        "follow_asset_readings",
        { meter_id: meterId, asset_unit: assetUnit },
        meter("follow_asset_readings"),
      ),
    listReadings: ({ meterId, voided, limit }) =>
      call(
        "list_meter_readings",
        { meter_id: meterId, filters: definedOf({ voided, limit }) },
        (value) =>
          recordsOf(value, "list_meter_readings").map((row) =>
            readingOf(row, "list_meter_readings"),
          ),
      ),
    recordReading: ({ meterId, value, readAt }) =>
      call(
        "record_meter_reading",
        {
          meter_id: meterId,
          value: String(value),
          read_at: readAt?.toString() ?? null,
        },
        meter("record_meter_reading"),
      ),
    meterPage: meters.page,
    meterFacets: meters.facets,
    meterCount: meters.count,
    getMeter: (meterId) =>
      foundRow(
        call("get_maintenance_meter", { meter_id: meterId }, (value) => value),
        "meter not found",
        (row) => meterOf(row, "get_maintenance_meter"),
      ),
    recordCalibration: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "record_calibration",
          {
            tenant: organizationId,
            input: definedOf({
              ...input,
              performedAt: input.performedAt.toString(),
              dueAt: input.dueAt.toString(),
            }),
          },
          (value) => calibrationOf(value, "record_calibration"),
        ),
      ),
    getCalibration: (calibrationId) =>
      call("get_calibration", { calibration_id: calibrationId }, (value) =>
        calibrationOf(value, "get_calibration"),
      ),
    listCalibrations: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_calibrations",
          {
            tenant: organizationId,
            filters: definedOf({
              assetId: list.assetId,
              dueBefore: list.dueBefore?.toString(),
              limit: list.limit,
            }),
          },
          (value) =>
            recordsOf(value, "list_calibrations").map((row) =>
              calibrationOf(row, "list_calibrations"),
            ),
        ),
      ),
    calibrationPage: calibrations.page,
    calibrationFacets: calibrations.facets,
    calibrationCount: calibrations.count,
  };

  return withBlockHooks(client, options.hooks, {
    block: "maintenance",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
