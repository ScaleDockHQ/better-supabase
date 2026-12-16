/// <reference lib="esnext.temporal" />

import type {
  ActionContext,
  ActionOrigin,
  ActionRef,
  ActionRegistry,
} from "../../core/automation.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { DbError, ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type {
  FilterEvaluation,
  FilterRecordField,
} from "../../list/filter-evaluate.ts";
import type {
  FilterClock,
  FilterFieldType,
  FilterQuery,
  FilterRule,
} from "../../list/filter-query.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type { RuleField, RuleFieldCatalog } from "./fields.ts";

import { actionKey } from "../../core/automation.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { evaluateFilterQuery } from "../../list/filter-evaluate.ts";
import { FILTER_OPERATORS } from "../../list/filter-query.ts";
import {
  applyTemporal,
  blockCall,
  errorText,
  instantArg,
  isRecord,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
  toInstant,
} from "../shared.ts";
import { ruleFilterFieldInfo } from "./fields.ts";

/** What a rule runs when it matches: an action reference (ADR 0046). */
export type RuleAction = ActionRef;

/**
 * A date-relative trigger: the rule fires for a record once its `field` (a date
 * field of the catalog) plus `offset` `unit`s comes due, such as `{ field:
 * "endDate", offset: -14, unit: "day" }` for 14 days before a contract ends.
 */
export interface RuleTiming {
  /** A date field of the subject type's catalog. */
  readonly field: string;
  /** Negative is before the date, positive after. */
  readonly offset: number;
  readonly unit: "minute" | "hour" | "day" | "week" | "month";
  /**
   * How long after it came due a record may still fire, for a job that was
   * down. Default 1440 (one day).
   */
  readonly catchUpMinutes?: number;
}

export interface Rule {
  readonly id: string;
  readonly organizationId: string;
  readonly subjectType: string;
  /** The event type the rule is tested on, such as `expense.submitted`. */
  readonly trigger: string;
  readonly name: string;
  readonly description: string | undefined;
  readonly conditions: FilterQuery;
  /**
   * A transition: the record as it was must match this tree too, so "status
   * from draft to sent" is `fromConditions` status is draft with `conditions`
   * status is sent. `undefined` for a rule that tests only the new record.
   */
  readonly fromConditions: FilterQuery | undefined;
  /**
   * Set for a timed rule, which fires from a schedule (`createTimedRules`) and
   * never from an event.
   */
  readonly timing: RuleTiming | undefined;
  /** When the rule was last turned on; a timed rule ignores dates due before. */
  readonly activatedAt: Temporal.Instant | undefined;
  readonly actions: readonly RuleAction[];
  readonly enabled: boolean;
  /** A match ends the evaluation, so later rules for the trigger don't run. */
  readonly stopProcessing: boolean;
  /** The rank key rules are tested in. */
  readonly rank: string;
  readonly version: number;
  readonly createdBy: string | undefined;
  readonly updatedBy: string | undefined;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  /**
   * The key of the default automation this rule copies (`automation_defaults`),
   * or `undefined` for a rule the organization wrote. A default can't be
   * removed; turn it off or `resetDefault` it.
   */
  readonly defaultKey: string | undefined;
}

/** `upsert`'s input: left-out keys keep their value on an existing rule. */
export interface RuleInput {
  readonly id?: string;
  /**
   * The version the editor read; a newer stored one fails with
   * `AUTOMATION_CONFLICT`.
   */
  readonly version?: number;
  /** Required for a new rule; it can't change later. */
  readonly subjectType?: string;
  readonly trigger?: string;
  readonly name?: string;
  readonly description?: string | null;
  readonly conditions?: FilterQuery;
  /** `null` removes the transition. */
  readonly fromConditions?: FilterQuery | null;
  /**
   * `null` makes the rule event-driven again. A timed rule's trigger defaults
   * to `<subjectType>.due`.
   */
  readonly timing?: RuleTiming | null;
  readonly actions?: readonly RuleAction[];
  /** Turning a rule on takes `automations.publish`. */
  readonly enabled?: boolean;
  readonly stopProcessing?: boolean;
}

export interface RuleVersion {
  readonly ruleId: string;
  readonly version: number;
  readonly name: string;
  readonly conditions: FilterQuery;
  readonly actions: readonly RuleAction[];
  readonly savedBy: string | undefined;
  readonly savedAt: Temporal.Instant;
}

/** A rule that matched, with the truth of every condition and group by node id. */
export interface RuleMatch {
  readonly rule: Rule;
  readonly results: Readonly<Record<string, boolean | null>>;
}

/** One entry of a rule's evaluation log. */
export interface RuleEvaluationEntry {
  readonly id: string;
  readonly organizationId: string;
  readonly ruleId: string;
  readonly version: number;
  readonly subjectType: string;
  readonly subjectId: string | undefined;
  readonly trigger: string;
  readonly matched: boolean;
  readonly results: Readonly<Record<string, boolean | null>>;
  readonly mode: "live" | "test";
  readonly evaluatedBy: string | undefined;
  readonly evaluatedAt: Temporal.Instant;
}

export interface RuleListOptions {
  readonly subjectType?: string;
  readonly trigger?: string;
  readonly enabled?: boolean;
  readonly limit?: number;
}

/** What `matching` and `run` test: one subject, as the trigger event saw it. */
export interface RuleSubject {
  readonly subjectType: string;
  readonly trigger: string;
  /**
   * The record the field catalog's columns read, such as the expense row with
   * its submitter.
   */
  readonly subject: Readonly<Record<string, unknown>>;
  /**
   * The record as it was before the event, which rules with `fromConditions`
   * test. Without it such a rule never matches.
   */
  readonly previous?: Readonly<Record<string, unknown>>;
  /** The IANA zone relative dates ("today") resolve in. Default `UTC`. */
  readonly timeZone?: string;
}

/** One record `preview` and a timed run look at. */
export interface RuleRecord {
  readonly id: string;
  readonly subject: Readonly<Record<string, unknown>>;
  /** The record as it was, for a rule with `fromConditions`. */
  readonly previous?: Readonly<Record<string, unknown>>;
}

/**
 * What a rule would do for a record: `fires` (a run now fires it), `scheduled`
 * (a timed rule comes due later), `expired` (it came due before the rule was
 * turned on or longer ago than the catch-up window, so it never fires), `fired`
 * (it already fired for this due time), `no_match` (the conditions or the
 * transition are false) or `no_date` (the record has no date).
 */
export type RulePreviewStatus =
  | "fires"
  | "scheduled"
  | "expired"
  | "fired"
  | "no_match"
  | "no_date";

export interface RulePreviewEntry {
  readonly subjectId: string;
  readonly status: RulePreviewStatus;
  /** When a timed rule comes due for the record. */
  readonly due: Temporal.Instant | undefined;
  /** The due time as the dedupe key. */
  readonly occurrence: string | undefined;
  readonly results: Readonly<Record<string, boolean | null>>;
}

/** A rule to preview: a stored one, or a draft that is not saved yet. */
export type RulePreviewTarget =
  | { readonly id: string }
  | {
      readonly subjectType: string;
      readonly conditions?: FilterQuery;
      readonly fromConditions?: FilterQuery;
      readonly timing?: RuleTiming;
    };

export interface AutomationsOptions extends BlockTemporalOptions {
  /** The caller's transport (`rpcTransport(supabase)`). */
  readonly transport: BlockTransport;
  /** The module schema, or its API schema. Default `better_supabase`. */
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: BlockHooks<Automations>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
}

export interface Automations {
  /** The field catalog, for one subject type or all of them. */
  fields(subjectType?: string): AsyncResult<readonly RuleField[]>;
  /** The organization's rules in evaluation order (needs `automations.read`). */
  list(
    input: { organizationId: string } & RuleListOptions,
  ): AsyncResult<readonly Rule[]>;
  /** `undefined` when the caller can't read a rule with this id. */
  get(id: string): AsyncResult<Rule | undefined>;
  /**
   * Creates or changes a rule. `automations.write` covers disabled rules;
   * enabling a rule or changing an enabled one takes `automations.publish`.
   */
  upsert(input: {
    organizationId: string;
    input: RuleInput;
  }): AsyncResult<Rule>;
  /** Turns a rule on or off (needs `automations.publish`). */
  setEnabled(input: { id: string; enabled: boolean }): AsyncResult<Rule>;
  /** Moves a rule to a rank key from `rankBetween` over its neighbours. */
  move(input: { id: string; rank: string }): AsyncResult<Rule>;
  /**
   * Removes a rule with its history (needs `automations.manage`); `false` when
   * there is none to remove. A default automation fails with
   * `AUTOMATION_DEFAULT`; turn it off instead.
   */
  remove(id: string): AsyncResult<boolean>;
  /**
   * Restores a default automation to what its block ships (needs
   * `automations.write`, or `automations.publish` when it is or becomes
   * enabled).
   */
  resetDefault(id: string): AsyncResult<Rule>;
  /** Saved versions, newest first. */
  versions(id: string): AsyncResult<readonly RuleVersion[]>;
  /** The evaluation log, newest first. */
  evaluations(
    input: { id: string } & {
      readonly before?: Temporal.Instant;
      /**
       * The previous page's last id, with `before`, so evaluations that share
       * its time are neither skipped nor repeated.
       */
      readonly beforeId?: string;
      readonly pageSize?: number;
    },
  ): AsyncResult<readonly RuleEvaluationEntry[]>;
  /** The enabled rules for the trigger that match, evaluated in the database. */
  matching(input: {
    organizationId: string;
    input: RuleSubject;
  }): AsyncResult<readonly RuleMatch[]>;
  /**
   * Lists what the rule would do for the records, without running anything
   * (needs `automations.read`): which fire now, which a timed rule fires later,
   * and which never fire because they came due before the rule was turned on.
   * Pass the rule's records from your own tables, such as every contract; show
   * the result before enabling a rule. A draft or a disabled rule counts as
   * turned on at `at`.
   */
  preview(input: {
    organizationId: string;
    rule: RulePreviewTarget;
    records: readonly RuleRecord[];
    timeZone?: string;
    at?: Temporal.Instant;
  }): AsyncResult<readonly RulePreviewEntry[]>;
  /**
   * Runs a rule's stored conditions on a sample record and logs it as a test
   * (needs `automations.write`). Nothing runs; the result says what would
   * match.
   */
  test(
    input: { rule: Rule; subject: Readonly<Record<string, unknown>> } & {
      readonly fields?: readonly RuleField[];
      readonly subjectId?: string;
      readonly clock?: FilterClock;
    },
  ): AsyncResult<FilterEvaluation>;
}

const FIELD_TYPES = Object.keys(FILTER_OPERATORS);

function isFieldType(value: unknown): value is FilterFieldType {
  return typeof value === "string" && FIELD_TYPES.includes(value);
}

function isFilterNode(value: unknown): value is FilterQuery | FilterRule {
  if (!isRecord(value) || typeof value["id"] !== "string") {
    return false;
  }

  if (value["type"] === "rule") {
    return Array.isArray(value["path"]);
  }

  const rules = value["rules"];

  return (
    value["type"] === "group" &&
    (value["combinator"] === "and" || value["combinator"] === "or") &&
    Array.isArray(rules) &&
    rules.every(isFilterNode)
  );
}

/** A stored filter tree, checked to be a group. */
export function conditionsOf(value: unknown): FilterQuery {
  if (!isFilterNode(value) || value.type !== "group") {
    throw new TypeError(`filter conditions are ${JSON.stringify(value)}`);
  }

  return value;
}

function actionsOf(value: unknown): readonly RuleAction[] {
  if (!Array.isArray(value)) {
    return [];
  }

  return value
    .filter(isRecord)
    .map((action) => ({
      kind: textOf(action["kind"]),
      ...(isRecord(action["config"]) ? { config: action["config"] } : {}),
    }));
}

function resultsOf(value: unknown): Readonly<Record<string, boolean | null>> {
  if (!isRecord(value)) {
    return {};
  }

  return Object.fromEntries(
    Object.entries(value).map(([key, truth]) => [
      key,
      typeof truth === "boolean" ? truth : null,
    ]),
  );
}

/** A rule row from the module's functions. */
function timingOf(value: unknown): RuleTiming | undefined {
  if (!isRecord(value)) {
    return undefined;
  }

  const unit = textOf(value["unit"]);

  if (
    unit !== "minute" &&
    unit !== "hour" &&
    unit !== "day" &&
    unit !== "week" &&
    unit !== "month"
  ) {
    throw new TypeError(`rule timing has the unit ${JSON.stringify(unit)}`);
  }

  return {
    field: textOf(value["field"]),
    offset: Number(value["offset"]),
    unit,
    ...(value["catchUpMinutes"] === undefined
      ? {}
      : { catchUpMinutes: Number(value["catchUpMinutes"]) }),
  };
}

export function ruleOf(value: unknown): Rule {
  const row = recordOf(value, "rule");

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    subjectType: textOf(row["subjectType"]),
    trigger: textOf(row["trigger"]),
    name: textOf(row["name"]),
    description: optionalText(row["description"]),
    conditions: conditionsOf(row["conditions"]),
    actions: actionsOf(row["actions"]),
    enabled: row["enabled"] === true,
    stopProcessing: row["stopProcessing"] === true,
    rank: textOf(row["rank"]),
    version: Number(row["version"]),
    createdBy: optionalText(row["createdBy"]),
    updatedBy: optionalText(row["updatedBy"]),
    createdAt: toInstant(textOf(row["createdAt"])),
    updatedAt: toInstant(textOf(row["updatedAt"])),
    defaultKey: optionalText(row["defaultKey"]),
    fromConditions: isRecord(row["fromConditions"])
      ? conditionsOf(row["fromConditions"])
      : undefined,
    timing: timingOf(row["timing"]),
    activatedAt:
      row["activatedAt"] === null || row["activatedAt"] === undefined
        ? undefined
        : toInstant(textOf(row["activatedAt"])),
  };
}

function fieldOf(value: Record<string, unknown>): RuleField {
  const type = value["type"];

  if (!isFieldType(type)) {
    throw new TypeError(`rule field type ${JSON.stringify(type)}`);
  }

  const options = value["options"];
  const operators = value["operators"];

  return {
    subjectType: textOf(value["subjectType"]),
    id: textOf(value["id"]),
    label: textOf(value["label"]),
    description: optionalText(value["description"]),
    type,
    column: textOf(value["column"]),
    columnType: textOf(value["columnType"]),
    nullable: value["nullable"] !== false,
    options: Array.isArray(options)
      ? options
          .filter(isRecord)
          .map((option) => ({
            value: textOf(option["value"]),
            label: textOf(option["label"] ?? option["value"]),
          }))
      : undefined,
    operators: Array.isArray(operators) ? operators.map(textOf) : undefined,
  };
}

function versionOf(value: Record<string, unknown>): RuleVersion {
  return {
    ruleId: textOf(value["ruleId"]),
    version: Number(value["version"]),
    name: textOf(value["name"]),
    conditions: conditionsOf(value["conditions"]),
    actions: actionsOf(value["actions"]),
    savedBy: optionalText(value["savedBy"]),
    savedAt: toInstant(textOf(value["savedAt"])),
  };
}

function evaluationOf(value: unknown): RuleEvaluationEntry {
  const row = recordOf(value, "rule evaluation");

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    ruleId: textOf(row["ruleId"]),
    version: Number(row["version"]),
    subjectType: textOf(row["subjectType"]),
    subjectId: optionalText(row["subjectId"]),
    trigger: textOf(row["trigger"]),
    matched: row["matched"] === true,
    results: resultsOf(row["results"]),
    mode: row["mode"] === "test" ? "test" : "live",
    evaluatedBy: optionalText(row["evaluatedBy"]),
    evaluatedAt: toInstant(textOf(row["evaluatedAt"])),
  };
}

function matchesOf(value: unknown): readonly RuleMatch[] {
  return recordsOf(value, "matching_rules").map((entry) => ({
    rule: ruleOf(entry["rule"]),
    results: resultsOf(entry["results"]),
  }));
}

/** Catalog fields in the shape `evaluateFilterQuery` reads. */
export function ruleRecordFields(
  fields: readonly RuleField[],
): readonly FilterRecordField[] {
  return ruleFilterFieldInfo(fields);
}

/**
 * Tests a rule's conditions on one record in memory, the same way the
 * database's `rule_evaluate` does. `fields` is the subject type's catalog.
 */
export function evaluateRule(
  rule: {
    readonly conditions: FilterQuery;
    readonly fromConditions?: FilterQuery | undefined;
  },
  subject: unknown,
  fields: readonly RuleField[],
  clock?: FilterClock,
  previous?: unknown,
): FilterEvaluation {
  const info = ruleRecordFields(fields);
  const now = evaluateFilterQuery(rule.conditions, subject, info, clock);

  if (rule.fromConditions === undefined) {
    return now;
  }

  if (previous === undefined || previous === null) {
    return { matched: false, results: now.results };
  }

  const before = evaluateFilterQuery(
    rule.fromConditions,
    previous,
    info,
    clock,
  );

  return {
    matched: now.matched && before.matched,
    results: {
      ...now.results,
      ...Object.fromEntries(
        Object.entries(before.results).map(([id, truth]) => [
          `from:${id}`,
          truth,
        ]),
      ),
    },
  };
}

function previewOf(entry: Readonly<Record<string, unknown>>): RulePreviewEntry {
  const status = textOf(entry["status"]);

  return {
    subjectId: textOf(entry["subjectId"]),
    // SAFETY: preview_rule returns one of the statuses.
    status: status as RulePreviewStatus,
    due:
      entry["due"] === null || entry["due"] === undefined
        ? undefined
        : toInstant(textOf(entry["due"])),
    occurrence: optionalText(entry["occurrence"]),
    results: resultsOf(entry["results"]),
  };
}

function inputArg(input: RuleInput): Record<string, unknown> {
  const out: Record<string, unknown> = {};

  for (const [key, value] of Object.entries(input)) {
    if (value !== undefined) {
      out[key] = value;
    }
  }

  return out;
}

/** Tenant rules as the caller: the catalog, the rules, their history and tests. */
export function createAutomations(options: AutomationsOptions): Automations {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const fields = (subjectType?: string): AsyncResult<readonly RuleField[]> =>
    call("rule_fields_list", { subject_type: subjectType ?? null }, (value) =>
      recordsOf(value, "rule_fields_list").map(fieldOf),
    );

  const client: Automations = {
    fields,
    list: ({ organizationId, limit, ...filter }) =>
      call(
        "rules_list",
        {
          tenant: organizationId,
          subject_type: filter.subjectType ?? null,
          trigger: filter.trigger ?? null,
          enabled: filter.enabled ?? null,
        },
        (value) => {
          const rows = recordsOf(value, "rules_list").map(ruleOf);

          return limit === undefined ? rows : rows.slice(0, limit);
        },
      ),
    get: (id) =>
      call("rule_get", { id }, (value) =>
        isRecord(value) ? ruleOf(value) : undefined,
      ),
    upsert: ({ organizationId, input }) =>
      call(
        "upsert_rule",
        { tenant: organizationId, rule: inputArg(input) },
        ruleOf,
      ),
    setEnabled: ({ id, enabled }) =>
      call("set_rule_enabled", { id, enabled }, ruleOf),
    move: ({ id, rank }) => call("rank_rule", { id, rank }, ruleOf),
    remove: (id) => call("delete_rule", { id }, (value) => value === true),
    resetDefault: (id) => call("reset_default_rule", { id }, ruleOf),
    versions: (id) =>
      call("rule_versions_list", { id }, (value) =>
        recordsOf(value, "rule_versions_list").map(versionOf),
      ),
    evaluations: ({ id, ...page }) =>
      call(
        "rule_evaluations_list",
        {
          rule: id,
          before: instantArg(page.before) ?? null,
          before_id: page.beforeId ?? null,
          page_size: page.pageSize ?? 50,
        },
        (value) => recordsOf(value, "rule_evaluations_list").map(evaluationOf),
      ),
    matching: ({ organizationId, input }) =>
      call(
        "matching_rules",
        {
          tenant: organizationId,
          subject_type: input.subjectType,
          trigger: input.trigger,
          subject: input.subject,
          time_zone: input.timeZone ?? "UTC",
          old_subject: input.previous ?? null,
        },
        matchesOf,
      ),
    preview: ({ organizationId, rule, records, timeZone, at }) =>
      call(
        "preview_rule",
        {
          tenant: organizationId,
          rule,
          items: records.map((record) => ({
            id: record.id,
            subject: record.subject,
            ...(record.previous === undefined
              ? {}
              : { previous: record.previous }),
          })),
          time_zone: timeZone ?? "UTC",
          at: instantArg(at) ?? new Date().toISOString(),
        },
        (value) => recordsOf(value, "preview_rule").map(previewOf),
      ),
    test: ({ rule, subject, ...test }) => {
      const catalog: AsyncResult<readonly RuleField[]> =
        test.fields === undefined
          ? fields(rule.subjectType)
          : AsyncResult.ok(test.fields);

      return catalog.andThen(async (found) => {
        let evaluation: FilterEvaluation;

        try {
          evaluation = evaluateRule(rule, subject, found, test.clock);
        } catch (cause) {
          return err(dbError("invalid_request", errorText(cause)));
        }

        const logged = await call(
          "record_rule_evaluation",
          {
            rule: rule.id,
            subject_id: test.subjectId ?? null,
            matched: evaluation.matched,
            results: evaluation.results,
            mode: "test",
          },
          evaluationOf,
        );

        return logged.ok ? ok(evaluation) : logged;
      });
    },
  };

  return withBlockHooks(client, options.hooks, {
    block: "automations",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}

/**
 * What `run` tests: like `RuleSubject`, with a null subject type for every rule
 * of the trigger.
 */
export interface RuleRun extends Omit<RuleSubject, "subjectType"> {
  /** `null` tests every rule for the trigger, each on its own fields. */
  readonly subjectType: string | null;
  readonly subjectId?: string;
}

export interface RulesAdminOptions extends BlockTemporalOptions {
  /**
   * A service-role transport: `sync_rule_fields` and `run_rules` are granted to
   * `service_role` only.
   */
  readonly transport: BlockTransport;
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
}

export interface AutomationsAdmin {
  /** Replaces the subject type's field catalog; returns how many fields it has. */
  syncFields(catalog: RuleFieldCatalog): AsyncResult<number>;
  /**
   * Evaluates the enabled rules for the trigger, logs each one live and returns
   * the matches.
   */
  run(input: {
    organizationId: string;
    input: RuleRun;
  }): AsyncResult<readonly RuleMatch[]>;
  /**
   * Copies the default automations the organization doesn't have yet into its
   * rules and returns how many it copied. Listing and running rules do this
   * too; call it at setup, so the defaults exist before the first visit.
   */
  installDefaults(input: { organizationId: string }): AsyncResult<number>;
  /**
   * Fires a timed rule for the records whose date plus the rule's offset came
   * due after the rule was turned on, whose conditions are true now and that no
   * occurrence row says fired already. Returns what fired. A second run with
   * the same records fires nothing.
   */
  runTimed(input: {
    ruleId: string;
    records: readonly RuleRecord[];
    timeZone?: string;
    at?: Temporal.Instant;
  }): AsyncResult<readonly TimedFire[]>;
  /** The enabled timed rules, of one organization or of all of them. */
  timedRules(input?: { organizationId?: string }): AsyncResult<readonly Rule[]>;
}

/** One record a timed rule fired for. */
export interface TimedFire {
  readonly subjectId: string;
  /** The due time, the dedupe key: a changed date fires once more. */
  readonly occurrence: string;
  readonly due: Temporal.Instant;
  readonly results: Readonly<Record<string, boolean | null>>;
}

/** The field sync and live evaluation, with a service-role client. */
export function createAutomationsAdmin(
  options: RulesAdminOptions,
): AutomationsAdmin {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  return {
    installDefaults: ({ organizationId }) =>
      call("install_default_rules", { tenant: organizationId }, Number),
    syncFields: (catalog) =>
      call(
        "sync_rule_fields",
        {
          subject_type: catalog.subjectType,
          fields: catalog.fields.map((field) => ({
            id: field.id,
            label: field.label,
            ...(field.description === undefined
              ? {}
              : { description: field.description }),
            type: field.type,
            column: field.column,
            columnType: field.columnType,
            nullable: field.nullable,
            ...(field.options === undefined ? {} : { options: field.options }),
            ...(field.operators === undefined
              ? {}
              : { operators: field.operators }),
          })),
        },
        Number,
      ),
    run: ({ organizationId, input }) =>
      call(
        "run_rules",
        {
          tenant: organizationId,
          subject_type: input.subjectType,
          trigger: input.trigger,
          subject_id: input.subjectId ?? null,
          subject: input.subject,
          time_zone: input.timeZone ?? "UTC",
          old_subject: input.previous ?? null,
        },
        matchesOf,
      ),
    runTimed: ({ ruleId, records, timeZone, at }) =>
      call(
        "run_timed_rule",
        {
          rule: ruleId,
          items: records.map((record) => ({
            id: record.id,
            subject: record.subject,
          })),
          time_zone: timeZone ?? "UTC",
          at: instantArg(at) ?? new Date().toISOString(),
        },
        (value) =>
          recordsOf(value, "run_timed_rule").map((entry) => ({
            subjectId: textOf(entry["subjectId"]),
            occurrence: textOf(entry["occurrence"]),
            due: toInstant(textOf(entry["due"])),
            results: resultsOf(entry["results"]),
          })),
      ),
    timedRules: (input) =>
      call("timed_rules", { tenant: input?.organizationId ?? null }, (value) =>
        recordsOf(value, "timed_rules").map(ruleOf),
      ),
  };
}

/** The outcome of one action: its value, or the error its action returned. */
export type RuleActionOutcome =
  | {
      readonly ruleId: string;
      readonly kind: string;
      readonly ok: true;
      readonly value: unknown;
    }
  | {
      readonly ruleId: string;
      readonly kind: string;
      readonly ok: false;
      readonly error: DbError;
    };

export interface RuleDispatcherOptions {
  /**
   * The actions of every installed block (`createActionRegistry`), the same
   * registry workflow and sequence steps run.
   */
  readonly actions: ActionRegistry;
}

export interface RuleDispatcher {
  /**
   * Runs the actions of `matches` in order. A failed action doesn't stop the
   * others; each one's outcome comes back. A kind no registered action handles
   * is an `invalid_request` outcome with the hint `ACTION_UNKNOWN`. An empty
   * `subjectType` in `context` takes each rule's.
   */
  dispatch(input: {
    matches: readonly RuleMatch[];
    context: ActionContext;
  }): AsyncResult<readonly RuleActionOutcome[]>;
}

/** Runs matched rules' actions through the action registry. */
export function createRuleDispatcher(
  options: RuleDispatcherOptions,
): RuleDispatcher {
  const runOne = async (
    action: RuleAction,
    rule: Rule,
    shared: ActionContext,
  ): Promise<RuleActionOutcome> => {
    const origin: ActionOrigin = {
      type: "automation",
      id: rule.id,
      name: rule.name,
      trigger: rule.trigger,
    };

    const context =
      shared.subjectType === ""
        ? { ...shared, subjectType: rule.subjectType }
        : shared;

    const result = await options.actions.run({
      action,
      origin,
      context,
      key: actionKey(origin, action.kind, context),
    });

    return result.ok
      ? { ruleId: rule.id, kind: action.kind, ok: true, value: result.data }
      : { ruleId: rule.id, kind: action.kind, ok: false, error: result.error };
  };

  return {
    dispatch: ({ matches, context }) =>
      AsyncResult.from(async () => {
        const outcomes: RuleActionOutcome[] = [];

        for (const match of matches) {
          for (const action of match.rule.actions) {
            // Actions run in rule order, one at a time.
            outcomes.push(await runOne(action, match.rule, context));
          }
        }

        return ok(outcomes);
      }),
  };
}

/** An outbox event as the rule sink reads it; an `OutboxEvent` fits. */
export interface RuleSinkEvent {
  readonly id: string;
  readonly type: string;
  readonly payload?: unknown;
  /** The CloudEvents subject, such as `conversations/<id>`. */
  readonly subject?: string | null;
  readonly tenant?: string | null;
  /** The chain the event belongs to. Default: the event's own id. */
  readonly correlationId?: string;
}

/**
 * What `load` returns for an event the rules should see: the subject and the
 * action context.
 */
export interface RuleSinkTarget {
  readonly organizationId: string;
  /** The subject type whose rules run. Absent: every rule for the trigger. */
  readonly subjectType?: string;
  readonly subjectId?: string;
  /** The record the field catalog's columns read. */
  readonly subject: Readonly<Record<string, unknown>>;
  /** The record as it was, for rules with `fromConditions`. */
  readonly previous?: Readonly<Record<string, unknown>>;
  readonly timeZone?: string;
  /** Default: built from the target and the event. */
  readonly context?: ActionContext;
}

export interface RuleSinkOptions {
  /** `rules.run` from `createAutomationsAdmin`, which logs each evaluation live. */
  readonly rules: Pick<AutomationsAdmin, "run">;
  readonly dispatcher: RuleDispatcher;
  /**
   * Reads the subject an event is about, such as the app table row named by
   * `payload.id`. `undefined`, or no `load`, falls back to the event itself
   * (`eventTarget`), which is what the automations blocks ship test.
   */
  readonly load?: (
    event: RuleSinkEvent,
  ) => RuleSinkTarget | undefined | PromiseLike<RuleSinkTarget | undefined>;
  /** Receives each event's action outcomes, failed ones included. */
  readonly onOutcomes?: (
    event: RuleSinkEvent,
    outcomes: readonly RuleActionOutcome[],
  ) => void;
}

function payloadOf(event: RuleSinkEvent): Readonly<Record<string, unknown>> {
  return isRecord(event.payload) ? event.payload : {};
}

/**
 * The target for an event no `load` reads: the organization from the outbox
 * tenant or `payload.organizationId`, the id from the CloudEvents subject
 * (`conversations/<id>`) or `payload.id`, and the payload as the subject. Every
 * rule for the trigger runs. `undefined` for an event without an organization.
 */
export function eventTarget(event: RuleSinkEvent): RuleSinkTarget | undefined {
  const payload = payloadOf(event);
  const organization = event.tenant ?? payload["organizationId"];

  if (typeof organization !== "string" || organization === "") {
    return undefined;
  }

  const fromSubject =
    typeof event.subject === "string" && event.subject.includes("/")
      ? event.subject.slice(event.subject.lastIndexOf("/") + 1)
      : undefined;

  const id = fromSubject ?? payload["id"];

  return {
    organizationId: organization,
    ...(typeof id === "string" && id !== "" ? { subjectId: id } : {}),
    subject: payload,
  };
}

/**
 * The trigger of an event. A status change whose record names its moves is
 * `<record>.status_changed:<transition>`, which the rules for that move and the
 * rules for every change of the status both answer.
 */
function triggerOf(event: RuleSinkEvent): string {
  const { transition } = payloadOf(event);

  return event.type.endsWith(".status_changed") &&
    typeof transition === "string" &&
    transition !== ""
    ? `${event.type}:${transition}`
    : event.type;
}

/**
 * An outbox consumer handler that tests the rules whose trigger is the event's
 * type, or the name the type had before 0.46 (such as `agent.saved` for
 * `agent.created`) until the next minor, and runs the actions of the ones that
 * match, for `outbox.consume("rules", automationSink(...))`. A rule on
 * `invoice.status_changed:issue` runs for that transition only. It throws when
 * the evaluation fails, so the outbox retries the event; a failed action goes
 * to `onOutcomes` instead, since a retry would run the others again.
 */
export function automationSink(
  options: RuleSinkOptions,
): (events: readonly RuleSinkEvent[]) => Promise<void> {
  return async (events) => {
    for (const event of events) {
      const target = (await options.load?.(event)) ?? eventTarget(event);

      if (target === undefined) {
        continue;
      }

      const matches: readonly RuleMatch[] = await options.rules
        .run({
          organizationId: target.organizationId,
          input: {
            subjectType: target.subjectType ?? null,
            trigger: triggerOf(event),
            subject: target.subject,
            ...(target.previous === undefined
              ? {}
              : { previous: target.previous }),
            ...(target.subjectId === undefined
              ? {}
              : { subjectId: target.subjectId }),
            ...(target.timeZone === undefined
              ? {}
              : { timeZone: target.timeZone }),
          },
        })
        .orThrow();

      if (matches.length === 0) {
        continue;
      }

      const context: ActionContext = {
        cause: {
          causationId: event.id,
          correlationId: event.correlationId ?? event.id,
        },
        ...(target.context ?? {
          organizationId: target.organizationId,
          subjectType: target.subjectType ?? "",
          subjectId: target.subjectId ?? "",
          payload: payloadOf(event),
          eventId: event.id,
        }),
      };

      const outcomes = await options.dispatcher
        .dispatch({ matches, context })
        .orThrow();

      options.onOutcomes?.(event, outcomes);
    }
  };
}
