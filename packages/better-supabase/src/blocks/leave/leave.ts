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
import type { BlockTenantOptions } from "../../core/block-tenant.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type {
  CountOptions,
  FacetOptions,
  TenantOption,
} from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { RecordRef } from "../sales-shared.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { blockFields } from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList, tenantOrOption } from "../../core/entity-list.ts";
import { temporal } from "../../core/temporal-required.ts";
import {
  applyTemporal,
  blockCall,
  enumOrThrow,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { leaveRequestListSurface } from "./lists.ts";

export interface LeaveOptions<
  S extends StandardSchemaV1 | undefined = undefined,
>
  extends BlockTemporalOptions, BlockTenantOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /**
   * A Standard Schema for the request's extra columns (columns the app's schema
   * files add to the table), keyed by database name. It types and parses them
   * on reads, and validates them on `request`.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Leave<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

export type LeaveUnit = "days" | "hours";

export interface LeaveType {
  readonly id: string;
  readonly organizationId: string;
  readonly key: string;
  readonly name: string;
  readonly unit: LeaveUnit;
  readonly paid: boolean;
  /** Whether requests book against a balance. */
  readonly tracked: boolean;
  /** What `accrue` grants per period when it names no amount. */
  readonly allowance?: number;
  /** How much `closePeriod` carries over; missing carries everything. */
  readonly carryoverMax?: number;
  readonly color?: string;
  /** Requests of this type need no approval. */
  readonly autoApprove?: boolean;
  readonly archivedAt?: Temporal.Instant;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

export interface LeaveTypeInput {
  readonly key: string;
  readonly name: string;
  /** Default `days`. */
  readonly unit?: LeaveUnit;
  /** Default `true`. */
  readonly paid?: boolean;
  /** Default `true`. */
  readonly tracked?: boolean;
  readonly allowance?: number;
  readonly carryoverMax?: number;
  /** `#rrggbb`. */
  readonly color?: string;
  /**
   * Requests of this type are approved when they are made, also by the
   * requester. Needs the block's types table or a mapped
   * `columns.types.autoApprove`.
   */
  readonly autoApprove?: boolean;
}

export type LeavePartial = "full" | "morning" | "afternoon" | "hours";

export type LeaveStatus = "pending" | "approved" | "rejected" | "cancelled";

/** One approved request in a leave feed. */
export interface LeaveFeedEntry {
  readonly id: string;
  readonly userId?: string;
  readonly employeeId?: string;
  /** The employee's name, with `options.feed.names`. */
  readonly name?: string;
  readonly typeId: string;
  /** The leave type's name; missing for a type in `options.feed.hideTypes`. */
  readonly type?: string;
  readonly startsOn: Temporal.PlainDate;
  /** Inclusive. */
  readonly endsOn: Temporal.PlainDate;
  readonly partial: LeavePartial;
  /** The part of the first day. */
  readonly startPart?: LeavePartial;
  /** The part of the last day. */
  readonly endPart?: LeavePartial;
  readonly amount: number;
  readonly updatedAt: Temporal.Instant;
  /** The request's extra columns, with `options.feed.fields`. */
  readonly fields?: Readonly<Record<string, unknown>>;
}

/**
 * Confidential leave in a feed with `options.feed.confidential: "busy"`: who
 * and when, without the type, amount or fields.
 */
export interface LeaveFeedBusy {
  readonly id: string;
  readonly userId?: string;
  readonly employeeId?: string;
  /** The employee's name, with `options.feed.names`. */
  readonly name?: string;
  readonly startsOn: Temporal.PlainDate;
  /** Inclusive. */
  readonly endsOn: Temporal.PlainDate;
  readonly partial: LeavePartial;
  readonly startPart?: LeavePartial;
  readonly endPart?: LeavePartial;
  readonly updatedAt: Temporal.Instant;
}

/**
 * One approved absence on the team calendar: who is away and when. `typeId`,
 * `type` and `color` are missing for a type in `options.feed.hideTypes` and for
 * another member's confidential type.
 */
export interface LeaveCalendarEntry {
  readonly id: string;
  readonly userId?: string;
  readonly employeeId?: string;
  readonly typeId?: string;
  readonly type?: string;
  readonly color?: string;
  readonly startsOn: Temporal.PlainDate;
  /** Inclusive. */
  readonly endsOn: Temporal.PlainDate;
  readonly partial: LeavePartial;
  readonly startPart?: LeavePartial;
  readonly endPart?: LeavePartial;
}

export interface LeaveCalendar {
  readonly entries: readonly LeaveCalendarEntry[];
  /** More than 2,000 requests overlap the range: ask for a shorter one. */
  readonly truncated: boolean;
}

/** What a leave feed share link reads. */
export interface LeaveFeed {
  readonly organizationId: string;
  /** With `options.feed.organizationName`. */
  readonly organizationName?: string;
  /** The team of a `leave_team_feed` link. */
  readonly teamId?: string;
  /** The team's name, with `options.feed.teamName`. */
  readonly teamName?: string;
  readonly requests: readonly LeaveFeedEntry[];
  /** With `options.feed.confidential: "busy"`. */
  readonly busy?: readonly LeaveFeedBusy[];
}

/** A leave request. `F` types the extra columns the `fields` schema describes. */
export interface LeaveRequest<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly userId?: string;
  readonly employeeId?: string;
  readonly typeId: string;
  readonly startsOn: Temporal.PlainDate;
  /** Inclusive. */
  readonly endsOn: Temporal.PlainDate;
  readonly partial: LeavePartial;
  readonly startPart?: LeavePartial;
  readonly endPart?: LeavePartial;
  /** Working days, or hours for an hours type. */
  readonly amount: number;
  readonly note?: string;
  readonly status: LeaveStatus;
  readonly approvalId?: string;
  readonly approvedAt?: Temporal.Instant;
  readonly cancelledAt?: Temporal.Instant;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  /** The extra columns, keyed by database name. */
  readonly fields: ExtraFields<F>;
}

export interface LeaveRequestInput<F extends object = Record<never, never>> {
  readonly typeId: string;
  readonly startsOn: Temporal.PlainDate;
  /** Inclusive; default `startsOn`. */
  readonly endsOn?: Temporal.PlainDate;
  /** A half day (`morning`, `afternoon`) for a day type. Default `full`. */
  readonly partial?: Exclude<LeavePartial, "hours">;
  readonly startPart?: LeavePartial;
  readonly endPart?: LeavePartial;
  /** Required for an hours type. */
  readonly hours?: number;
  readonly note?: string;
  readonly employeeId?: string;
  /** The extra columns to set. */
  readonly fields?: Partial<F>;
}

/**
 * A change to a pending or approved request. What it leaves out keeps its
 * value; an empty `note` clears it.
 */
export interface LeaveRequestUpdate<F extends object = Record<never, never>> {
  readonly startsOn?: Temporal.PlainDate;
  /** Inclusive. */
  readonly endsOn?: Temporal.PlainDate;
  readonly partial?: Exclude<LeavePartial, "hours">;
  readonly startPart?: LeavePartial;
  readonly endPart?: LeavePartial;
  readonly hours?: number;
  readonly note?: string;
  readonly fields?: Partial<F>;
}

export interface LeaveRequestListOptions {
  /** Another member's requests; needs `leave.read`. Default: the caller. */
  readonly userId?: string;
  readonly employeeId?: string;
  /** Every member's requests; needs `leave.read`. */
  readonly everyone?: boolean;
  readonly status?: LeaveStatus;
  /** Requests that end on or after this date. */
  readonly from?: Temporal.PlainDate;
  /** Requests that start on or before this date. */
  readonly to?: Temporal.PlainDate;
  readonly pageSize?: number;
}

export interface LeaveBalance {
  readonly typeId: string;
  readonly key: string;
  readonly name: string;
  readonly unit: LeaveUnit;
  readonly userId?: string;
  readonly employeeId?: string;
  readonly period: number;
  /** Grants, accruals, adjustments and carryover, less expiry. */
  readonly granted: number;
  /** Approved leave, net of cancellations. */
  readonly taken: number;
  /** Requests waiting for approval. */
  readonly pending: number;
  /** Everything in the ledger, less pending requests. */
  readonly available: number;
}

export type LeaveLedgerKind =
  | "grant"
  | "accrual"
  | "taken"
  | "adjustment"
  | "carryover"
  | "expiry";

export interface LeaveLedgerEntry {
  readonly id: string;
  readonly organizationId: string;
  readonly userId?: string;
  readonly employeeId?: string;
  readonly typeId: string;
  readonly kind: LeaveLedgerKind;
  /** Signed. */
  readonly amount: number;
  readonly period: number;
  readonly expiresOn?: Temporal.PlainDate;
  readonly requestId?: string;
  readonly note?: string;
  readonly createdAt: Temporal.Instant;
}

export interface LeaveAdjustment {
  readonly userId?: string;
  readonly employeeId?: string;
  readonly typeId: string;
  /** Signed. */
  readonly amount: number;
  /** Default: this year. */
  readonly period?: number;
  /** Default `adjustment`. */
  readonly kind?: "grant" | "adjustment";
  readonly note?: string;
  readonly expiresOn?: Temporal.PlainDate;
  /**
   * The day the entry counts from, such as a backdated correction. Default: the
   * first day of the period. Needs `columns.balances.effectiveOn`.
   */
  readonly effectiveOn?: Temporal.PlainDate;
}

export interface LeaveAccrual {
  readonly typeId: string;
  /** Default: the type's allowance. */
  readonly amount?: number;
  /** Default: this year. */
  readonly period?: number;
  /** Default: every member. */
  readonly userIds?: readonly string[];
  readonly employeeIds?: readonly string[];
  /** A member gets an accrual with the same key once. */
  readonly idempotencyKey?: string;
  readonly note?: string;
  /**
   * The day the accrual counts from, such as the first of the month. Default:
   * the first day of the period. Needs `columns.balances.effectiveOn`.
   */
  readonly effectiveOn?: Temporal.PlainDate;
}

/** One step of an accrual plan, from `startAfterMonths` of service on. */
export interface LeaveAccrualLevel {
  /** Months of service before this level applies; the first level has 0. */
  readonly startAfterMonths: number;
  /** Granted each time the level accrues, in the leave type's unit. */
  readonly amount: number;
  /** `monthly` accrues each month of service, `yearly` each year. */
  readonly frequency: "monthly" | "yearly";
  /** An accrual stops at this balance of the period (it is cut short to it). */
  readonly balanceCap?: number;
  /**
   * Days of carried-over leave that stay valid after `carryoverExpires`; the
   * carried days above it expire. Without it nothing expires.
   */
  readonly carryoverCap?: number;
}

export interface LeaveAccrualPlan {
  /** Sorted by `startAfterMonths`; one must start at 0. */
  readonly levels: readonly LeaveAccrualLevel[];
  /** The day, `"MM-DD"`, when carried-over days above the cap expire. */
  readonly carryoverExpires?: string;
}

export interface LeaveAccrualPlanRun {
  readonly typeId: string;
  readonly plan: LeaveAccrualPlan;
  /**
   * The members on the plan and when their service started. `id` is the id the
   * ledger keys on: the user, or the employee with `owner: "employee"`.
   */
  readonly members: readonly {
    readonly id: string;
    readonly startDate: Temporal.PlainDate;
  }[];
  /** Accrues what fell due up to this day. Default: today. */
  readonly asOf?: Temporal.PlainDate;
}

export interface Leave<F extends object = Record<never, never>> {
  /**
   * The working days from `from` to `to`, inclusive, by the module's
   * `options.workingDays`: the number `request` charges a full-day request.
   * Half days are not counted.
   */
  workingDays(input: {
    from: Temporal.PlainDate;
    to: Temporal.PlainDate;
  }): AsyncResult<number>;
  /** Needs `leave.manage`; updates the type with the same key. */
  saveType(input: {
    organizationId: string;
    input: LeaveTypeInput;
  }): AsyncResult<LeaveType>;
  /** Needs `leave.manage`. */
  archiveType(typeId: string): AsyncResult<LeaveType>;
  /** Makes an archived type available to new requests again. */
  restoreType(typeId: string): AsyncResult<LeaveType>;
  types(
    input: { organizationId: string } & { readonly archived?: boolean },
  ): AsyncResult<readonly LeaveType[]>;
  /** Asks for leave and opens its approval. */
  request(input: {
    organizationId: string;
    input: LeaveRequestInput<F>;
  }): AsyncResult<LeaveRequest<F>>;
  /**
   * The requester while it's pending or before approved leave starts, or
   * `leave.manage` any time.
   */
  cancel(requestId: string): AsyncResult<LeaveRequest<F>>;
  /**
   * Changes a request's dates, parts of the day, hours, note or fields. The
   * requester changes a pending request, which goes back to approval;
   * `leave.manage` also changes approved leave, which is booked again.
   */
  update(input: {
    requestId: string;
    update: LeaveRequestUpdate<F>;
  }): AsyncResult<LeaveRequest<F>>;
  /**
   * Takes a gap out of approved leave: the request ends before `gapStarts`, and
   * a new approved request (`split`) takes the days after `gapEnds`. Needs
   * `leave.manage`.
   */
  split(input: {
    requestId: string;
    gap: {
      readonly gapStarts: Temporal.PlainDate;
      readonly gapEnds: Temporal.PlainDate;
    };
  }): AsyncResult<{
    readonly request: LeaveRequest<F>;
    readonly split: LeaveRequest<F>;
  }>;
  /**
   * Approves or rejects a pending request when leave runs without the approvals
   * block (`options.approvals: false`). Needs `leave.approve`, and the
   * requester can't decide their own.
   */
  decide(input: {
    requestId: string;
    decision: {
      readonly approved: boolean;
      readonly note?: string;
      /** The user the service role decides for, kept as `decidedBy`. */
      readonly decidedBy?: string;
    };
  }): AsyncResult<LeaveRequest<F>>;
  /**
   * Whether the caller decides their own leave in the organization: they hold
   * `leave.approve`, and nobody else can decide it or they have no active
   * manager up their reporting chain. Needs
   * `options.selfDecideWhenTopOfChain`.
   */
  selfDecides(organizationId: string): AsyncResult<boolean>;
  /**
   * Whether the caller decides this request as its requester, the rule `decide`
   * applies: they hold `leave.approve`, and nobody else can decide it or they
   * have no active manager up their reporting chain. Needs
   * `options.selfDecideWhenTopOfChain`.
   */
  requestSelfDecides(requestId: string): AsyncResult<boolean>;
  /**
   * The approved leave behind a `leave_feed` share link (subject id: the
   * organization's id), a year back and everything ahead, for an iCal feed.
   * `null` for an unknown or revoked token, or when the link's creator can no
   * longer read everyone's leave.
   */
  feed(token: string): AsyncResult<LeaveFeed | null>;
  /**
   * The approved leave that overlaps `from` to `to` (at most 400 days),
   * earliest first, for a team calendar: at most 2,000 requests, with
   * `truncated` set when more overlap the range. Needs the read permission or
   * the key `permissions.calendar` names, and leaves out pending and rejected
   * requests, notes, amounts and balances.
   */
  calendar(input: {
    organizationId: string;
    from: Temporal.PlainDate;
    to: Temporal.PlainDate;
  }): AsyncResult<LeaveCalendar>;
  /**
   * The leave requests of one owner, earliest first, at most `limit` (default
   * 100, up to 500): the requests of the employee when the subject's `type` is
   * `employee` (a table with `owner: "employee"` or the employees block), else
   * of the member whose user id is the subject's `id`. As with `list`, only a
   * reader, the owner or the owner's manager sees them. The organization comes
   * from `options.tenant` (without it the call fails with `TENANT_REQUIRED`).
   */
  forOwner(input: {
    subject: RecordRef;
    limit?: number | undefined;
  }): AsyncResult<readonly LeaveRequest<F>[]>;
  /**
   * Earliest first.
   *
   * A capped convenience; `requestPage` pages by keyset (ADR 1077).
   */
  list(
    input: { organizationId: string } & LeaveRequestListOptions,
  ): AsyncResult<readonly LeaveRequest<F>[]>;
  /**
   * One keyset page of requests, soonest start first. `filters` takes `status`
   * and `typeId` (lists), `userId`, `employeeId`, `from` and `to` (a value),
   * and `everyone: ["true"]` for every member's requests (needs `leave.read`);
   * `q` searches the note and the type name. The organization comes from
   * `organizationId` or `options.tenant`.
   */
  requestPage(
    options?: PageOptions & TenantOption,
  ): AsyncResult<ListPage<LeaveRequest<F>>>;
  /** The values of each facet (`status`, `typeId`) under the page's filters. */
  requestFacets(
    options?: FacetOptions & TenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many requests match the page's filters. */
  requestCount(options?: CountOptions & TenantOption): AsyncResult<Count>;
  /** One request by id, or a `not_found` error. */
  getRequest(requestId: string): AsyncResult<LeaveRequest<F>>;
  /**
   * A member's balance of each tracked type (the caller's, this year by
   * default).
   */
  balances(
    input: { organizationId: string } & {
      readonly userId?: string;
      readonly employeeId?: string;
      readonly period?: number;
    },
  ): AsyncResult<readonly LeaveBalance[]>;
  /** A member's ledger entries, newest first. */
  ledger(
    input: { organizationId: string } & {
      readonly userId?: string;
      readonly employeeId?: string;
      readonly period?: number;
      readonly typeId?: string;
    },
  ): AsyncResult<readonly LeaveLedgerEntry[]>;
  /** Needs `leave.manage`. */
  adjust(input: {
    organizationId: string;
    adjustment: LeaveAdjustment;
  }): AsyncResult<LeaveLedgerEntry>;
  /**
   * Grants an accrual to every member, or `userIds`; returns the entries
   * written. Needs `leave.manage`.
   */
  accrue(input: {
    organizationId: string;
    accrual: LeaveAccrual;
  }): AsyncResult<number>;
  /**
   * Accrues by a plan with levels, through ledger entries with keys: each due
   * month or year of service is written once, so a scheduled job can run it
   * again or late. A level's `balanceCap` cuts an accrual short at the cap, and
   * carried days above `carryoverCap` expire on `carryoverExpires`. Returns the
   * entries written. Needs `leave.manage` and the ledger-backed balances.
   */
  accruePlan(input: {
    organizationId: string;
    run: LeaveAccrualPlanRun;
  }): AsyncResult<number>;
  /**
   * Carries balances into the next period and expires the rest; returns the
   * entries written. Needs `leave.manage`.
   */
  closePeriod(input: {
    organizationId: string;
    period: number;
  }): AsyncResult<number>;
  /** `decide` with `approved: true`. */
  approve(input: {
    requestId: string;
    note?: string | undefined;
    decidedBy?: string | undefined;
  }): AsyncResult<LeaveRequest<F>>;
  /** `decide` with `approved: false`. */
  reject(input: {
    requestId: string;
    note?: string | undefined;
    decidedBy?: string | undefined;
  }): AsyncResult<LeaveRequest<F>>;
  /** The requests waiting for a decision, from every member when `everyone`. */
  pending(
    input: { organizationId: string } & Omit<LeaveRequestListOptions, "status">,
  ): AsyncResult<readonly LeaveRequest<F>[]>;
}

const UNITS: readonly LeaveUnit[] = ["days", "hours"];

const PARTIALS: readonly LeavePartial[] = [
  "full",
  "morning",
  "afternoon",
  "hours",
];

const STATUSES: readonly LeaveStatus[] = [
  "pending",
  "approved",
  "rejected",
  "cancelled",
];

const KINDS: readonly LeaveLedgerKind[] = [
  "grant",
  "accrual",
  "taken",
  "adjustment",
  "carryover",
  "expiry",
];

function optional<K extends string, V>(
  key: K,
  value: V | undefined,
): { readonly [P in K]?: V } {
  // SAFETY: a one-key object literal for the key the caller names.
  return (value === undefined ? {} : { [key]: value }) as {
    readonly [P in K]?: V;
  };
}

const decimal = (value: unknown): number => Number(value ?? 0);

const optionalDecimal = (value: unknown): number | undefined =>
  value === null || value === undefined ? undefined : Number(value);

const dateOf = (value: unknown): Temporal.PlainDate =>
  temporal().PlainDate.from(textOf(value));

const numberOf = (value: unknown): number =>
  typeof value === "number" ? value : Number(value);

const optionalPart = (value: unknown): LeavePartial | undefined =>
  value === null || value === undefined
    ? undefined
    : enumOrThrow(value, PARTIALS, "leave part");

const owners = (
  row: Readonly<Record<string, unknown>>,
): { readonly userId?: string; readonly employeeId?: string } => ({
  ...optional("userId", optionalText(row["userId"])),
  ...optional("employeeId", optionalText(row["employeeId"])),
});

function typeOf(value: unknown, fn: string): LeaveType {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    key: textOf(row["key"]),
    name: textOf(row["name"]),
    unit: enumOrThrow(row["unit"], UNITS, "leave unit"),
    paid: row["paid"] === true,
    tracked: row["tracked"] === true,
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional("allowance", optionalDecimal(row["allowance"])),
    ...optional("carryoverMax", optionalDecimal(row["carryoverMax"])),
    ...optional("color", optionalText(row["color"])),
    ...optional(
      "autoApprove",
      typeof row["autoApprove"] === "boolean" ? row["autoApprove"] : undefined,
    ),
    ...optional("archivedAt", optionalInstant(row["archivedAt"])),
  };
}

function requestOf(value: unknown, fn: string): LeaveRequest {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    ...owners(row),
    typeId: textOf(row["typeId"]),
    startsOn: dateOf(row["startsOn"]),
    endsOn: dateOf(row["endsOn"]),
    partial: enumOrThrow(row["partial"], PARTIALS, "leave partial"),
    amount: decimal(row["amount"]),
    status: enumOrThrow(row["status"], STATUSES, "leave status"),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional("note", optionalText(row["note"])),
    ...optional("startPart", optionalPart(row["startPart"])),
    ...optional("endPart", optionalPart(row["endPart"])),
    ...optional("approvalId", optionalText(row["approvalId"])),
    ...optional("approvedAt", optionalInstant(row["approvedAt"])),
    ...optional("cancelledAt", optionalInstant(row["cancelledAt"])),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
  };
}

function balanceOf(value: unknown, fn: string): LeaveBalance {
  const row = recordOf(value, fn);

  return {
    typeId: textOf(row["typeId"]),
    key: textOf(row["key"]),
    name: textOf(row["name"]),
    unit: enumOrThrow(row["unit"], UNITS, "leave unit"),
    ...owners(row),
    period: numberOf(row["period"]),
    granted: decimal(row["granted"]),
    taken: decimal(row["taken"]),
    pending: decimal(row["pending"]),
    available: decimal(row["available"]),
  };
}

function entryOf(value: unknown, fn: string): LeaveLedgerEntry {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    ...owners(row),
    typeId: textOf(row["typeId"]),
    kind: enumOrThrow(row["kind"], KINDS, "leave ledger kind"),
    amount: decimal(row["amount"]),
    period: numberOf(row["period"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional(
      "expiresOn",
      row["expiresOn"] === null || row["expiresOn"] === undefined
        ? undefined
        : dateOf(row["expiresOn"]),
    ),
    ...optional("requestId", optionalText(row["requestId"])),
    ...optional("note", optionalText(row["note"])),
  };
}

/** The `leave` SQL module as typed calls. */
export function createLeave<S extends StandardSchemaV1 | undefined = undefined>(
  options: LeaveOptions<S>,
): Leave<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "leave request fields",
  );

  // SAFETY: `requestOf` reads the extra columns as a record; `fields.rows` types them next.
  const requestRowOf = (row: Record<string, unknown>, fn: string) =>
    requestOf(row, fn) as LeaveRequest<F>;

  const requests = entityList<LeaveRequest<F>, TenantOption>({
    entity: "leave_request",
    surface: leaveRequestListSurface,
    call,
    tenant: tenantOrOption(options.tenant),
    fn: "page_leave_requests",
    rowOf: requestRowOf,
  });

  const client: Leave<F> = {
    workingDays: ({ from, to }) =>
      call(
        "leave_working_days",
        { starts_on: from.toString(), ends_on: to.toString() },
        (value) => {
          if (typeof value !== "number") {
            throw new TypeError("leave_working_days returned no number");
          }

          return value;
        },
      ),
    saveType: ({ organizationId, input }) =>
      call(
        "upsert_leave_type",
        {
          tenant: organizationId,
          key: input.key,
          name: input.name,
          unit: input.unit ?? "days",
          paid: input.paid ?? true,
          tracked: input.tracked ?? true,
          allowance: input.allowance ?? null,
          carryover_max: input.carryoverMax ?? null,
          color: input.color ?? null,
          ...optional("auto_approve", input.autoApprove),
        },
        (value) => typeOf(value, "upsert_leave_type"),
      ),
    archiveType: (typeId) =>
      call("archive_leave_type", { type_id: typeId }, (value) =>
        typeOf(value, "archive_leave_type"),
      ),
    restoreType: (typeId) =>
      call("restore_leave_type", { type_id: typeId }, (value) =>
        typeOf(value, "restore_leave_type"),
      ),
    types: ({ organizationId, ...list }) =>
      call(
        "list_leave_types",
        { tenant: organizationId, archived: list.archived ?? false },
        (value) =>
          recordsOf(value, "list_leave_types").map((row) =>
            typeOf(row, "list_leave_types"),
          ),
      ),
    request: ({ organizationId, input }) =>
      fields
        .args(input.fields)
        .andThen((checked) =>
          call(
            "request_leave",
            {
              tenant: organizationId,
              type_id: input.typeId,
              starts_on: input.startsOn.toString(),
              ends_on: (input.endsOn ?? input.startsOn).toString(),
              partial: input.partial ?? "full",
              hours: input.hours ?? null,
              note: input.note ?? null,
              ...optional("start_part", input.startPart),
              ...optional("end_part", input.endPart),
              ...optional("employee_id", input.employeeId),
              ...(checked === undefined ? {} : { fields: checked }),
            },
            (value) => requestOf(value, "request_leave"),
          ).andThen(fields.row),
        ),
    cancel: (requestId) =>
      call("cancel_leave_request", { request_id: requestId }, (value) =>
        requestOf(value, "cancel_leave_request"),
      ).andThen(fields.row),
    update: ({ requestId, update }) =>
      fields
        .args(update.fields)
        .andThen((checked) =>
          call(
            "update_leave_request",
            {
              request_id: requestId,
              starts_on: update.startsOn?.toString() ?? null,
              ends_on: update.endsOn?.toString() ?? null,
              partial: update.partial ?? null,
              hours: update.hours ?? null,
              note: update.note ?? null,
              ...optional("start_part", update.startPart),
              ...optional("end_part", update.endPart),
              ...(checked === undefined ? {} : { fields: checked }),
            },
            (value) => requestOf(value, "update_leave_request"),
          ).andThen(fields.row),
        ),
    split: ({ requestId, gap }) =>
      call(
        "split_leave_request",
        {
          request_id: requestId,
          gap_starts: gap.gapStarts.toString(),
          gap_ends: gap.gapEnds.toString(),
        },
        (value) => {
          const row = recordOf(value, "split_leave_request");

          return {
            request: requestOf(row["request"], "split_leave_request"),
            split: requestOf(row["split"], "split_leave_request"),
          };
        },
      ).andThen(({ request, split }) =>
        fields
          .row(request)
          .andThen((first) =>
            fields
              .row(split)
              .map((second) => ({ request: first, split: second })),
          ),
      ),
    decide: ({ requestId, decision }) =>
      call(
        "decide_leave_request",
        {
          request_id: requestId,
          approved: decision.approved,
          note: decision.note ?? null,
          ...(decision.decidedBy === undefined
            ? {}
            : { decided_by: decision.decidedBy }),
        },
        (value) => requestOf(value, "decide_leave_request"),
      ).andThen(fields.row),
    selfDecides: (organizationId) =>
      call(
        "leave_self_decides",
        { tenant: organizationId },
        (value) => value === true,
      ),
    requestSelfDecides: (requestId) =>
      call(
        "leave_request_self_decides",
        { request_id: requestId },
        (value) => value === true,
      ),
    feed: (token) =>
      call("leave_feed", { token }, (value) => {
        if (value === null || value === undefined) {
          return null;
        }

        const row = recordOf(value, "leave_feed");

        return {
          organizationId: textOf(row["organizationId"]),
          ...optional(
            "organizationName",
            optionalText(row["organizationName"]),
          ),
          ...optional("teamId", optionalText(row["teamId"])),
          ...optional("teamName", optionalText(row["teamName"])),
          ...(row["busy"] === undefined
            ? {}
            : {
                busy: recordsOf(row["busy"], "leave_feed").map((entry) => ({
                  id: textOf(entry["id"]),
                  ...owners(entry),
                  ...optional("name", optionalText(entry["name"])),
                  startsOn: dateOf(entry["startsOn"]),
                  endsOn: dateOf(entry["endsOn"]),
                  partial: enumOrThrow(
                    entry["partial"],
                    PARTIALS,
                    "leave partial",
                  ),
                  ...optional("startPart", optionalPart(entry["startPart"])),
                  ...optional("endPart", optionalPart(entry["endPart"])),
                  updatedAt: requiredInstant(entry["updatedAt"], "updatedAt"),
                })),
              }),
          requests: recordsOf(row["requests"], "leave_feed").map((entry) => ({
            id: textOf(entry["id"]),
            ...owners(entry),
            ...optional("name", optionalText(entry["name"])),
            typeId: textOf(entry["typeId"]),
            ...optional("type", optionalText(entry["type"])),
            startsOn: dateOf(entry["startsOn"]),
            endsOn: dateOf(entry["endsOn"]),
            partial: enumOrThrow(entry["partial"], PARTIALS, "leave partial"),
            ...optional("startPart", optionalPart(entry["startPart"])),
            ...optional("endPart", optionalPart(entry["endPart"])),
            amount: decimal(entry["amount"]),
            updatedAt: requiredInstant(entry["updatedAt"], "updatedAt"),
            ...optional(
              "fields",
              isRecord(entry["fields"]) ? entry["fields"] : undefined,
            ),
          })),
        };
      }),
    calendar: ({ organizationId, from, to }) =>
      call(
        "leave_calendar",
        {
          tenant: organizationId,
          starts: from.toString(),
          ends: to.toString(),
        },
        (value) => {
          const row = recordOf(value, "leave_calendar");

          return {
            entries: recordsOf(row["entries"], "leave_calendar").map(
              (entry) => ({
                id: textOf(entry["id"]),
                ...owners(entry),
                ...optional("typeId", optionalText(entry["typeId"])),
                ...optional("type", optionalText(entry["type"])),
                ...optional("color", optionalText(entry["color"])),
                startsOn: dateOf(entry["startsOn"]),
                endsOn: dateOf(entry["endsOn"]),
                partial: enumOrThrow(
                  entry["partial"],
                  PARTIALS,
                  "leave partial",
                ),
                ...optional("startPart", optionalPart(entry["startPart"])),
                ...optional("endPart", optionalPart(entry["endPart"])),
              }),
            ),
            truncated: row["truncated"] === true,
          };
        },
      ),
    list: ({ organizationId, ...list }) =>
      call(
        "list_leave_requests",
        {
          tenant: organizationId,
          user_id: list.userId ?? null,
          status: list.status ?? null,
          starts: list.from?.toString() ?? null,
          ends: list.to?.toString() ?? null,
          everyone: list.everyone ?? false,
          page_size: list.pageSize ?? null,
          ...optional("employee_id", list.employeeId),
        },
        (value) =>
          recordsOf(value, "list_leave_requests").map((row) =>
            requestOf(row, "list_leave_requests"),
          ),
      ).andThen(fields.rows),
    requestPage: (page = {}) =>
      requests
        .page(page)
        .andThen((read) =>
          fields.rows(read.items).map((items) => ({ ...read, items })),
        ),
    requestFacets: requests.facets,
    requestCount: requests.count,
    getRequest: (requestId) =>
      call("get_leave_request", { request_id: requestId }, (value) =>
        requestOf(value, "get_leave_request"),
      ).andThen((row) =>
        // SAFETY: `fields.rows` maps one row to one row.
        fields.rows([row]).map(([first]) => first as LeaveRequest<F>),
      ),
    forOwner: ({ subject, limit }) =>
      requireTenant(options.tenant).andThen((organizationId) =>
        client.list({
          organizationId,
          ...(subject.type === "employee"
            ? { employeeId: subject.id }
            : { userId: subject.id }),
          ...(limit === undefined ? {} : { pageSize: limit }),
        }),
      ),
    balances: ({ organizationId, ...list }) =>
      call(
        "leave_balances",
        {
          tenant: organizationId,
          user_id: list.userId ?? null,
          period: list.period ?? null,
          ...optional("employee_id", list.employeeId),
        },
        (value) =>
          recordsOf(value, "leave_balances").map((row) =>
            balanceOf(row, "leave_balances"),
          ),
      ),
    ledger: ({ organizationId, ...list }) =>
      call(
        "leave_ledger_entries",
        {
          tenant: organizationId,
          user_id: list.userId ?? null,
          period: list.period ?? null,
          type_id: list.typeId ?? null,
          ...optional("employee_id", list.employeeId),
        },
        (value) =>
          recordsOf(value, "leave_ledger_entries").map((row) =>
            entryOf(row, "leave_ledger_entries"),
          ),
      ),
    adjust: ({ organizationId, adjustment }) =>
      call(
        "adjust_leave_balance",
        {
          tenant: organizationId,
          user_id: adjustment.userId ?? null,
          type_id: adjustment.typeId,
          amount: adjustment.amount,
          period: adjustment.period ?? null,
          kind: adjustment.kind ?? "adjustment",
          note: adjustment.note ?? null,
          ...optional("employee_id", adjustment.employeeId),
          ...optional("expires_on", adjustment.expiresOn?.toString()),
          ...optional("effective_on", adjustment.effectiveOn?.toString()),
        },
        (value) => entryOf(value, "adjust_leave_balance"),
      ),
    accrue: ({ organizationId, accrual }) =>
      call(
        "accrue_leave",
        {
          tenant: organizationId,
          type_id: accrual.typeId,
          amount: accrual.amount ?? null,
          period: accrual.period ?? null,
          user_ids: accrual.userIds ?? null,
          idempotency_key: accrual.idempotencyKey ?? null,
          note: accrual.note ?? null,
          ...optional("employee_ids", accrual.employeeIds),
          ...optional("effective_on", accrual.effectiveOn?.toString()),
        },
        numberOf,
      ),
    accruePlan: ({ organizationId, run }) =>
      call(
        "accrue_leave_plan",
        {
          tenant: organizationId,
          type_id: run.typeId,
          plan: run.plan,
          members: run.members.map((member) => ({
            id: member.id,
            startDate: member.startDate.toString(),
          })),
          ...optional("as_of", run.asOf?.toString()),
        },
        numberOf,
      ),
    closePeriod: ({ organizationId, period }) =>
      call("close_leave_year", { tenant: organizationId, period }, numberOf),
    approve: ({ requestId, note, decidedBy }) =>
      hooked.decide({
        requestId,
        decision: {
          approved: true,
          ...(note === undefined ? {} : { note }),
          ...(decidedBy === undefined ? {} : { decidedBy }),
        },
      }),
    reject: ({ requestId, note, decidedBy }) =>
      hooked.decide({
        requestId,
        decision: {
          approved: false,
          ...(note === undefined ? {} : { note }),
          ...(decidedBy === undefined ? {} : { decidedBy }),
        },
      }),
    pending: (input) => hooked.list({ ...input, status: "pending" }),
  };

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: Leave<F> = withBlockHooks(client, options.hooks, {
    block: "leave",
    ...(options.logger ? { logger: options.logger } : {}),
  });

  return hooked;
}
