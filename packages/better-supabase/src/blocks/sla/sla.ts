import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { Logger } from "../../core/logger.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { FilterQuery } from "../../list/filter-query.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { BlockOptions } from "../shared.ts";

import { blockFields } from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { subjectRefOf } from "../../core/block-subjects.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { AsyncResult } from "../../core/result.ts";
import { compact } from "../sales-shared.ts";
import {
  applyTemporal,
  blockCall,
  enumOrThrow,
  isRecord,
  instantArg,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

export type SlaMetric = "first_response" | "next_response" | "resolution";

export type SlaState = "running" | "paused" | "met" | "breached";

/** What happened on a record, moving its clocks. */
export type SlaEvent =
  | "responded"
  | "resolved"
  | "reopened"
  | "paused"
  | "resumed";

const METRICS: readonly SlaMetric[] = [
  "first_response",
  "next_response",
  "resolution",
];

const STATES: readonly SlaState[] = ["running", "paused", "met", "breached"];

/** One rung of a policy's escalation ladder. */
export interface SlaEscalationStep {
  /**
   * The share of the clock's time after which the step fires, in basis points
   * from 1 to 50000: 10000 is the due time.
   */
  readonly atBps: number;
  /** `notify` the owner, `reassign` to `target`, or `page`. */
  readonly action: "notify" | "reassign" | "page";
  /** The user a `reassign` moves the record to. */
  readonly target?: string;
}

/** Minutes a policy sets for one priority, over its own minutes. */
export interface SlaTarget {
  readonly firstResponseMinutes?: number;
  readonly nextResponseMinutes?: number;
  readonly resolutionMinutes?: number;
}

/**
 * An impact-by-urgency priority matrix: `matrix[impact][urgency]` is the
 * priority name, such as `{ high: { high: "p1", low: "p3" } }`.
 */
export type SlaPriorityMatrix = Readonly<
  Record<string, Readonly<Record<string, string>>>
>;

/** A policy that fits a record, as `matchingPolicies` lists it. */
export interface SlaPolicyMatch {
  readonly id: string;
  readonly name: string;
  readonly priority?: string;
}

/** A holiday: a calendar date that business-hours clocks skip. */
export interface SlaHoliday {
  /** `YYYY-MM-DD`, in the calendar's time zone. */
  readonly on: string;
  readonly name?: string;
}

/** A holiday calendar that policies refer to. */
export interface SlaCalendar {
  readonly id: string;
  readonly name: string;
  readonly holidays: readonly SlaHoliday[];
  /**
   * The IANA zone its policies count business hours and holidays in, such as
   * `America/New_York`. Missing uses `businessHours.timeZone`.
   */
  readonly timeZone?: string;
}

/** A policy. `F` types the extra columns the `fields` schema describes. */
export interface SlaPolicy<F extends object = Record<never, never>> {
  readonly id: string;
  readonly subjectType: string;
  readonly name: string;
  /** The priority it covers; `undefined` covers every priority. */
  readonly priority?: string;
  readonly firstResponseMinutes?: number;
  readonly nextResponseMinutes?: number;
  readonly resolutionMinutes?: number;
  /** The share of the time after which a clock warns, in basis points. */
  readonly warnAtBps: number;
  /** Count only the module's business hours. */
  readonly businessHours: boolean;
  /** The escalation ladder, evaluated by `check()`. */
  readonly escalations: readonly SlaEscalationStep[];
  /**
   * The records the policy covers, a filter tree over the record type's rule
   * fields (the `automations` block's). Undefined covers every record.
   */
  readonly criteria?: FilterQuery;
  /** Minutes per priority, over the policy's own minutes. */
  readonly targets?: Readonly<Record<string, SlaTarget>>;
  /** The impact-by-urgency priority matrix of the policy. */
  readonly priorityMatrix?: SlaPriorityMatrix;
  /** The holiday calendar business-hours clocks skip. */
  readonly calendarId?: string;
  /** The extra columns, keyed by database name. */
  readonly fields: ExtraFields<F>;
}

export interface SlaClock {
  readonly id: string;
  readonly subject: RecordRef;
  readonly metric: SlaMetric;
  readonly state: SlaState;
  readonly startedAt: Temporal.Instant;
  readonly dueAt: Temporal.Instant;
  /** Until the due time; negative once breached, undefined once met. */
  readonly secondsLeft?: number;
  readonly pausedAt?: Temporal.Instant;
  /**
   * The actual seconds from the start until the clock was met, or until now,
   * pauses included.
   */
  readonly elapsedSeconds: number;
  /** The seconds the clock was paused, the open pause included. */
  readonly pausedSeconds: number;
  /**
   * The adjusted duration: `elapsedSeconds` less `pausedSeconds`, the time the
   * clock ran. Business-hours clocks still count wall-clock seconds here.
   */
  readonly activeSeconds: number;
  /**
   * Whether the clock is running and has used up the policy's warning share of
   * its time without breaching yet. False once met, paused or breached.
   */
  readonly atRisk: boolean;
  readonly warnedAt?: Temporal.Instant;
  readonly breachedAt?: Temporal.Instant;
  readonly metAt?: Temporal.Instant;
  /**
   * Whether the clock breached its due time. Once true it stays true, also
   * after the record reaches its target stage.
   */
  readonly failed: boolean;
}

export interface SlaPolicyInput<F extends object = Record<never, never>> {
  readonly id?: string;
  readonly subjectType?: string;
  readonly name?: string;
  readonly priority?: string | null;
  readonly firstResponseMinutes?: number | null;
  readonly nextResponseMinutes?: number | null;
  readonly resolutionMinutes?: number | null;
  readonly warnAtBps?: number;
  readonly businessHours?: boolean;
  /** Replaces the ladder; `null` or `[]` clears it. */
  readonly escalations?: readonly SlaEscalationStep[] | null;
  /** The records the policy covers; `null` covers every record. */
  readonly criteria?: FilterQuery | null;
  /** Minutes per priority; `null` clears them. */
  readonly targets?: Readonly<Record<string, SlaTarget>> | null;
  /** The impact-by-urgency priority matrix; `null` clears it. */
  readonly priorityMatrix?: SlaPriorityMatrix | null;
  /** A holiday calendar of the organization; `null` clears it. */
  readonly calendarId?: string | null;
  readonly archived?: boolean;
  /** The extra columns to set. */
  readonly fields?: Partial<F>;
}

export interface Sla<F extends object = Record<never, never>> {
  /** Creates or updates a policy in the block's `tenant`. */
  savePolicy(policy: SlaPolicyInput<F>): AsyncResult<SlaPolicy<F>>;
  /** Creates or updates a holiday calendar; `holidays` replaces its dates. */
  saveCalendar(calendar: {
    readonly id?: string;
    readonly name?: string;
    readonly holidays?: readonly SlaHoliday[];
    /**
     * An IANA zone, or `null` for `businessHours.timeZone`. Fails with
     * `SLA_CALENDAR_TIME_ZONE_INVALID` for a name Postgres doesn't know.
     */
    readonly timeZone?: string | null;
  }): AsyncResult<SlaCalendar>;
  /** The organization's holiday calendars by name. */
  calendars(): AsyncResult<SlaCalendar[]>;
  /** Removes a calendar; its policies count every working day again. */
  removeCalendar(id: string): AsyncResult<boolean>;
  /**
   * Starts a record's clocks, or recomputes them for a new priority. The tenant
   * comes from the record.
   */
  start(input: {
    subject: RecordRef;
    priority?: string | undefined;
    /**
     * With `priority` left out, the priority the record type's priority matrix
     * gives for `impact` and `urgency`.
     */
    impact?: string;
    urgency?: string;
    /**
     * Links this policy, one of `matchingPolicies`, instead of choosing. Needed
     * when `blocks.sla.options.autoLink` is `unique` and several match.
     */
    policyId?: string;
  }): AsyncResult<SlaClock[]>;
  /**
   * The priority the matrix of the record type's policy gives for an impact and
   * an urgency. `undefined` without exactly one policy that has a matrix, or
   * for a pair it doesn't list.
   */
  priorityFor(input: {
    subjectType: string;
    impact: string;
    urgency: string;
  }): AsyncResult<string | undefined>;
  /**
   * The active policies that fit a record at a priority, best first. With
   * `autoLink` `unique`, `start` links none while more than one is listed.
   */
  matchingPolicies(input: {
    subject: RecordRef;
    priority?: string | undefined;
  }): AsyncResult<readonly SlaPolicyMatch[]>;
  /** Moves a record's clocks: a reply, a resolution, a pause. */
  record(input: {
    subject: RecordRef;
    event: SlaEvent;
  }): AsyncResult<SlaClock[]>;
  clocks(subject: RecordRef): AsyncResult<SlaClock[]>;
  /**
   * Records warnings and breaches and runs the escalation ladders. Service role
   * only; run it from a job.
   */
  check(): AsyncResult<number>;
  /** The time `minutes` of working time after `start`. */
  dueAt(input: {
    start: Temporal.Instant;
    minutes: number;
    businessHours: boolean;
    /** Dates (`YYYY-MM-DD`) business hours skip. */
    holidays?: readonly string[];
    /** The IANA zone to count in, such as a calendar's `timeZone`. */
    timeZone?: string;
  }): AsyncResult<Temporal.Instant>;
}

export interface SlaOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockOptions {
  /**
   * A Standard Schema for the policy's extra columns (columns the app's schema
   * files add to the table), keyed by database name. It types and parses them
   * on `savePolicy`, and validates them before the write.
   */
  readonly fields?: S;
  readonly hooks?: NoInfer<BlockHooks<Sla<FieldsOf<S>>>>;
  readonly logger?: Logger;
}

const minutes = (value: unknown): number | undefined =>
  typeof value === "number" ? value : undefined;

const ACTIONS: readonly SlaEscalationStep["action"][] = [
  "notify",
  "reassign",
  "page",
];

function stepsOf(value: unknown): SlaEscalationStep[] {
  return recordsOf(value ?? [], "sla escalations").map((row) =>
    compact<SlaEscalationStep>({
      atBps: Number(row["atBps"]),
      action: enumOrThrow(row["action"], ACTIONS, "sla escalation action"),
      target: optionalText(row["target"]),
    }),
  );
}

/**
 * The criteria column holds a tree that `upsert_sla_policy` checked with
 * `rule_check`, so a group is enough here. The automations block's full check
 * is left out to keep it out of this bundle.
 */
function isGroup(value: unknown): value is FilterQuery {
  return (
    isRecord(value) &&
    value["type"] === "group" &&
    Array.isArray(value["rules"])
  );
}

function targetsOf(
  value: unknown,
): Readonly<Record<string, SlaTarget>> | undefined {
  if (!isRecord(value)) {
    return undefined;
  }

  return Object.fromEntries(
    Object.entries(value).map(([priority, target]) => {
      const row = recordOf(target, "sla target");

      return [
        priority,
        compact<SlaTarget>({
          firstResponseMinutes: minutes(row["firstResponseMinutes"]),
          nextResponseMinutes: minutes(row["nextResponseMinutes"]),
          resolutionMinutes: minutes(row["resolutionMinutes"]),
        }),
      ];
    }),
  );
}

function matrixOf(value: unknown): SlaPriorityMatrix | undefined {
  if (!isRecord(value)) {
    return undefined;
  }

  return Object.fromEntries(
    Object.entries(value).map(([impact, urgencies]) => [
      impact,
      Object.fromEntries(
        Object.entries(recordOf(urgencies, "sla priority matrix")).map(
          ([urgency, priority]) => [urgency, textOf(priority)],
        ),
      ),
    ]),
  );
}

const matchOf = (value: unknown): SlaPolicyMatch => {
  const row = recordOf(value, "sla policy match");

  return compact<SlaPolicyMatch>({
    id: textOf(row["id"]),
    name: textOf(row["name"]),
    priority: optionalText(row["priority"]),
  });
};

function calendarOf(value: unknown): SlaCalendar {
  const row = recordOf(value, "sla calendar");

  return compact<SlaCalendar>({
    id: textOf(row["id"]),
    name: textOf(row["name"]),
    holidays: recordsOf(row["holidays"] ?? [], "sla holidays").map((item) =>
      compact<SlaHoliday>({
        on: textOf(item["on"]),
        name: optionalText(item["name"]),
      }),
    ),
    timeZone: optionalText(row["time_zone"]),
  });
}

function policyOf(value: unknown): SlaPolicy {
  const row = recordOf(value, "sla policy");

  return compact<SlaPolicy>({
    id: textOf(row["id"]),
    subjectType: textOf(row["subject_type"]),
    name: textOf(row["name"]),
    priority: optionalText(row["priority"]),
    firstResponseMinutes: minutes(row["first_response_minutes"]),
    nextResponseMinutes: minutes(row["next_response_minutes"]),
    resolutionMinutes: minutes(row["resolution_minutes"]),
    warnAtBps: minutes(row["warn_at_bps"]) ?? 8000,
    businessHours: row["business_hours"] === true,
    escalations: stepsOf(row["escalations"]),
    criteria: isGroup(row["criteria"]) ? row["criteria"] : undefined,
    targets: targetsOf(row["targets"]),
    priorityMatrix: matrixOf(row["priority_matrix"]),
    calendarId: optionalText(row["calendar_id"]),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
  });
}

function clockOf(value: unknown): SlaClock {
  const row = recordOf(value, "sla clock");
  const elapsed = minutes(row["elapsedSeconds"]) ?? 0;
  const paused = minutes(row["pausedSeconds"]) ?? 0;

  return compact<SlaClock>({
    id: textOf(row["id"]),
    subject: subjectRefOf(row["subject_type"], row["subject_id"]),
    metric: enumOrThrow(row["metric"], METRICS, "sla metric"),
    state: enumOrThrow(row["state"], STATES, "sla state"),
    startedAt: requiredInstant(row["started_at"], "startedAt"),
    dueAt: requiredInstant(row["due_at"], "dueAt"),
    secondsLeft: minutes(row["secondsLeft"]),
    pausedAt: optionalInstant(row["paused_at"]),
    elapsedSeconds: elapsed,
    pausedSeconds: paused,
    activeSeconds: Math.max(0, elapsed - paused),
    atRisk: row["atRisk"] === true,
    warnedAt: optionalInstant(row["warned_at"]),
    breachedAt: optionalInstant(row["breached_at"]),
    metAt: optionalInstant(row["met_at"]),
    failed: row["failed"] === true,
  });
}

export const clocks = (value: unknown): SlaClock[] =>
  recordsOf(value, "sla clocks").map(clockOf);

/**
 * The sla block: response and resolution clocks on any record, from a policy
 * per record type and priority.
 */
export function createSla<S extends StandardSchemaV1 | undefined = undefined>(
  options: SlaOptions<S>,
): Sla<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "sla policy fields",
  );

  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const client: Sla<F> = {
    savePolicy: (policy) => {
      const { id, fields: extra, ...attrs } = policy;

      return tenant().andThen((organizationId) =>
        fields
          .args(extra)
          .andThen((checked) =>
            call(
              "upsert_sla_policy",
              {
                tenant: organizationId,
                policy: id ?? null,
                attrs:
                  checked === undefined ? attrs : { ...attrs, fields: checked },
              },
              policyOf,
            ).andThen(fields.row),
          ),
      );
    },
    saveCalendar: (calendar) => {
      const { id, ...attrs } = calendar;

      return tenant().andThen((organizationId) =>
        call(
          "upsert_sla_calendar",
          { tenant: organizationId, calendar: id ?? null, attrs },
          calendarOf,
        ),
      );
    },
    calendars: () =>
      tenant().andThen((organizationId) =>
        call("list_sla_calendars", { tenant: organizationId }, (value) =>
          recordsOf(value, "sla calendars").map(calendarOf),
        ),
      ),
    removeCalendar: (id) =>
      call("delete_sla_calendar", { calendar: id }, (value) => value === true),
    start: ({ subject, priority, impact, urgency, policyId }) =>
      (priority === undefined && impact !== undefined && urgency !== undefined
        ? tenant().andThen((organizationId) =>
            call(
              "sla_priority_of",
              {
                tenant: organizationId,
                subject_type: subject.type,
                impact,
                urgency,
              },
              optionalText,
            ),
          )
        : AsyncResult.ok(priority)
      ).andThen((resolved) =>
        call(
          "start_sla_clocks",
          {
            subject_type: subject.type,
            subject_id: subject.id,
            priority: resolved ?? null,
            ...(policyId === undefined ? {} : { policy: policyId }),
          },
          clocks,
        ),
      ),
    priorityFor: ({ subjectType, impact, urgency }) =>
      tenant().andThen((organizationId) =>
        call(
          "sla_priority_of",
          {
            tenant: organizationId,
            subject_type: subjectType,
            impact,
            urgency,
          },
          optionalText,
        ),
      ),
    matchingPolicies: ({ subject, priority }) =>
      call(
        "sla_matching_policies",
        {
          subject_type: subject.type,
          subject_id: subject.id,
          priority: priority ?? null,
        },
        (value) => recordsOf(value, "sla policy matches").map(matchOf),
      ),
    record: ({ subject, event }) =>
      call(
        "record_sla_event",
        { subject_type: subject.type, subject_id: subject.id, event },
        clocks,
      ),
    clocks: (subject) =>
      call(
        "sla_clocks_of",
        { subject_type: subject.type, subject_id: subject.id },
        clocks,
      ),
    check: () => call("check_sla_clocks", {}, (value) => Number(value ?? 0)),
    dueAt: ({ start, minutes: total, businessHours, holidays, timeZone }) =>
      call(
        "sla_due_at",
        {
          start: instantArg(start),
          minutes: total,
          business: businessHours,
          ...(holidays === undefined ? {} : { holidays }),
          ...(timeZone === undefined ? {} : { time_zone: timeZone }),
        },
        (value) => requiredInstant(value, "sla_due_at"),
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "sla",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
