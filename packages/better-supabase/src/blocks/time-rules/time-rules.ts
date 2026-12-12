import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTenantOptions } from "../../core/block-tenant.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { blockFields } from "../../core/block-fields.ts";
import { plainDateOf } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { isRecord } from "../../core/guards.ts";
import {
  applyTemporal,
  blockCall,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

export interface TimeRulesOptions<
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
   * A Standard Schema for the profile's extra columns (columns the app's schema
   * files add to the table), keyed by database name.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<TimeRules<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

/** What a rule needs a minute to match; every condition given must hold. */
export interface TimeRuleConditions {
  /** ISO weekday numbers: 1 is Monday, 7 is Sunday. */
  readonly weekdays?: readonly number[];
  /**
   * `HH:MM` in the profile's zone. A `from` after `to` wraps midnight; `to` may
   * be `24:00`.
   */
  readonly from?: string;
  readonly to?: string;
  /**
   * `true`: on a public holiday of the profile's country and region. `false`:
   * on any other day.
   */
  readonly publicHoliday?: boolean;
  /** Minutes past this many hours since Monday, breaks left out. */
  readonly weeklyAfterHours?: number;
}

/** One rule of a profile. */
export interface TimeRuleInput {
  readonly name: string;
  /** The hour type the rule gives a minute, such as `evening` or `sunday`. */
  readonly hourType: string;
  /** The wage component it earns, such as `evening-allowance`. */
  readonly component?: string;
  /** What the minute pays, in basis points: 12500 is 125%. Default 10000. */
  readonly multiplierBps?: number;
  readonly conditions?: TimeRuleConditions;
}

export interface TimeRule extends TimeRuleInput {
  readonly id: string;
  readonly position: number;
  readonly multiplierBps: number;
  readonly conditions: TimeRuleConditions;
}

/** What `saveProfile` takes. It replaces the profile of that name. */
export interface TimeRuleProfileInput<F extends object = Record<never, never>> {
  readonly name: string;
  /** The type of a minute no rule claims. Default `regular`. */
  readonly defaultType?: string;
  /** Entries longer than this many minutes lose `breakMinutes` from their end. */
  readonly breakAfterMinutes?: number;
  readonly breakMinutes?: number;
  /** The zone the clock is read in. Default `UTC`. */
  readonly timeZone?: string;
  /** The country and region whose public holidays the rules read. */
  readonly country?: string;
  readonly region?: string;
  /** When given, replaces the rules the profile had; the first match wins. */
  readonly rules?: readonly TimeRuleInput[];
  readonly fields?: ExtraFields<F>;
}

/** A profile with its rules. `F` types the extra columns. */
export interface TimeRuleProfile<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly name: string;
  readonly defaultType: string;
  readonly breakAfterMinutes?: number;
  readonly breakMinutes?: number;
  readonly timeZone: string;
  readonly country?: string;
  readonly region?: string;
  readonly rules: readonly TimeRule[];
  readonly fields: F;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** One stretch of a time entry and the rule that claimed it. */
export interface TimeRuleLine {
  readonly userId: string;
  readonly entryId: string;
  /** The day it started, in the profile's zone. */
  readonly on: Temporal.PlainDate;
  readonly startsAt: Temporal.Instant;
  readonly endsAt: Temporal.Instant;
  readonly minutes: number;
  /** Absent for the default type and for breaks. */
  readonly ruleId?: string;
  /** `default` for the default type, `break rule` for a break. */
  readonly ruleName: string;
  readonly hourType: string;
  readonly component?: string;
  readonly multiplierBps: number;
}

/** Minutes per person, hour type and wage component. */
export interface TimeRuleTotal {
  readonly userId: string;
  readonly hourType: string;
  readonly component?: string;
  readonly multiplierBps: number;
  readonly minutes: number;
}

/** A day whose minutes differ from the lines an earlier run left. */
export interface TimeRuleDiff {
  readonly userId: string;
  readonly on: Temporal.PlainDate;
  readonly hourType: string;
  readonly before: number;
  readonly after: number;
  readonly delta: number;
}

/** What `unravel` returns. */
export interface UnravelResult {
  readonly dryRun: boolean;
  /** Absent on a dry run. */
  readonly runId?: string;
  readonly profileId: string;
  readonly fromDate: Temporal.PlainDate;
  readonly toDate: Temporal.PlainDate;
  /** The applied run that left lines in the period, if any. */
  readonly previousRunId?: string;
  readonly lines: readonly TimeRuleLine[];
  readonly totals: readonly TimeRuleTotal[];
  /** The minutes each rule claimed, most first. */
  readonly rules: readonly {
    readonly ruleId?: string;
    readonly name: string;
    readonly minutes: number;
  }[];
  /** Where the result differs from the lines already applied. */
  readonly diff: readonly TimeRuleDiff[];
}

/** A run of a profile over a period. */
export interface TimeRuleRun {
  readonly id: string;
  readonly organizationId: string;
  readonly profileId: string;
  readonly userId?: string;
  readonly fromDate: Temporal.PlainDate;
  readonly toDate: Temporal.PlainDate;
  readonly status: "applied" | "reversed";
  /** Paid minutes, breaks not counted. */
  readonly minutes: number;
  readonly createdAt: Temporal.Instant;
  readonly reversedAt?: Temporal.Instant;
  /** Only on `run`. */
  readonly lines?: readonly TimeRuleLine[];
}

/** The `time-rules` SQL module as typed calls. `F` types the extra columns. */
export interface TimeRules<F extends object = Record<never, never>> {
  /**
   * Saves a profile by name. Needs `time_rules.manage`, which is not the right
   * to approve time.
   */
  saveProfile(input: TimeRuleProfileInput<F>): AsyncResult<TimeRuleProfile<F>>;
  profile(profileId: string): AsyncResult<TimeRuleProfile<F>>;
  profiles(): AsyncResult<readonly TimeRuleProfile<F>[]>;
  /** Deletes a profile no run used. */
  deleteProfile(profileId: string): AsyncResult<TimeRuleProfile<F>>;
  /**
   * Unravels the logged hours of a period, for one person or everyone. A dry
   * run (the default) saves nothing and shows which rule claimed each stretch
   * and how the result differs from the applied lines. With `dryRun: false` it
   * saves a run; a period an applied run covers must be reversed first. Needs
   * `time_rules.run`.
   */
  unravel(input: {
    readonly profileId: string;
    readonly from: Temporal.PlainDate;
    readonly to: Temporal.PlainDate;
    readonly userId?: string;
    readonly dryRun?: boolean;
  }): AsyncResult<UnravelResult>;
  /**
   * Takes a run out of use. Time entries are never changed, so they go back to
   * being what is paid.
   */
  reverse(runId: string): AsyncResult<TimeRuleRun>;
  /** A run with its lines. */
  run(runId: string): AsyncResult<TimeRuleRun>;
  runs(): AsyncResult<readonly TimeRuleRun[]>;
  /**
   * What applied runs leave per person, hour type and component. Breaks are
   * left out.
   */
  totals(input: {
    readonly from: Temporal.PlainDate;
    readonly to: Temporal.PlainDate;
    readonly userId?: string;
  }): AsyncResult<readonly TimeRuleTotal[]>;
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

function optionalText(value: unknown): string | undefined {
  return typeof value === "string" ? value : undefined;
}

function optionalNumber(value: unknown): number | undefined {
  return value === null || value === undefined ? undefined : Number(value);
}

function lineOf(row: Record<string, unknown>): TimeRuleLine {
  return {
    userId: textOf(row["userId"]),
    entryId: textOf(row["entryId"]),
    on: plainDateOf(row["on"]),
    startsAt: requiredInstant(row["startsAt"], "startsAt"),
    endsAt: requiredInstant(row["endsAt"], "endsAt"),
    minutes: Number(row["minutes"]),
    ruleName: textOf(row["ruleName"]),
    hourType: textOf(row["hourType"]),
    multiplierBps: Number(row["multiplierBps"]),
    ...optional("ruleId", optionalText(row["ruleId"])),
    ...optional("component", optionalText(row["component"])),
  };
}

function totalOf(row: Record<string, unknown>): TimeRuleTotal {
  return {
    userId: textOf(row["userId"]),
    hourType: textOf(row["hourType"]),
    multiplierBps: Number(row["multiplierBps"]),
    minutes: Number(row["minutes"]),
    ...optional("component", optionalText(row["component"])),
  };
}

function conditionsOf(value: unknown): TimeRuleConditions {
  const row = isRecord(value) ? value : {};
  const weekdays = row["weekdays"];

  return {
    ...(Array.isArray(weekdays) ? { weekdays: weekdays.map(Number) } : {}),
    ...optional("from", optionalText(row["from"])),
    ...optional("to", optionalText(row["to"])),
    ...(typeof row["publicHoliday"] === "boolean"
      ? { publicHoliday: row["publicHoliday"] }
      : {}),
    ...optional("weeklyAfterHours", optionalNumber(row["weeklyAfterHours"])),
  };
}

function profileOf(value: unknown, fn: string): TimeRuleProfile {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    name: textOf(row["name"]),
    defaultType: textOf(row["defaultType"]),
    timeZone: textOf(row["timeZone"]),
    rules: recordsOf(row["rules"], fn).map((rule) => ({
      id: textOf(rule["id"]),
      position: Number(rule["position"]),
      name: textOf(rule["name"]),
      hourType: textOf(rule["hourType"]),
      multiplierBps: Number(rule["multiplierBps"]),
      conditions: conditionsOf(rule["conditions"]),
      ...optional("component", optionalText(rule["component"])),
    })),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional("breakAfterMinutes", optionalNumber(row["breakAfterMinutes"])),
    ...optional("breakMinutes", optionalNumber(row["breakMinutes"])),
    ...optional("country", optionalText(row["country"])),
    ...optional("region", optionalText(row["region"])),
  };
}

function runOf(value: unknown, fn: string): TimeRuleRun {
  const row = recordOf(value, fn);
  const reversedAt = row["reversedAt"];

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    profileId: textOf(row["profileId"]),
    fromDate: plainDateOf(row["fromDate"]),
    toDate: plainDateOf(row["toDate"]),
    // SAFETY: the SQL check constraint limits status to these values.
    status: textOf(row["status"]) as TimeRuleRun["status"],
    minutes: Number(row["minutes"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional("userId", optionalText(row["userId"])),
    ...(reversedAt === null || reversedAt === undefined
      ? {}
      : { reversedAt: requiredInstant(reversedAt, "reversedAt") }),
    ...(Array.isArray(row["lines"])
      ? { lines: recordsOf(row["lines"], fn).map(lineOf) }
      : {}),
  };
}

function ruleArg(rule: TimeRuleInput): Record<string, unknown> {
  return {
    name: rule.name,
    hourType: rule.hourType,
    ...optional("component", rule.component),
    ...optional("multiplierBps", rule.multiplierBps),
    conditions: rule.conditions ?? {},
  };
}

/** The `time-rules` SQL module as typed calls. */
export function createTimeRules<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: TimeRulesOptions<S>): TimeRules<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const profile =
    (fn: string) =>
    (value: unknown): TimeRuleProfile =>
      profileOf(value, fn);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "time rule profile fields",
  );

  const client: TimeRules<F> = {
    saveProfile: (input) =>
      fields
        .args(input.fields)
        .andThen((checked) =>
          tenant().andThen((organizationId) =>
            call(
              "save_time_rule_profile",
              {
                tenant: organizationId,
                profile: {
                  name: input.name,
                  ...optional("defaultType", input.defaultType),
                  ...optional("breakAfterMinutes", input.breakAfterMinutes),
                  ...optional("breakMinutes", input.breakMinutes),
                  ...optional("timeZone", input.timeZone),
                  ...optional("country", input.country),
                  ...optional("region", input.region),
                },
                rules:
                  input.rules === undefined ? null : input.rules.map(ruleArg),
                ...(checked === undefined ? {} : { fields: checked }),
              },
              profile("save_time_rule_profile"),
            ).andThen(fields.row),
          ),
        ),
    profile: (profileId) =>
      call(
        "get_time_rule_profile",
        { profile_id: profileId },
        profile("get_time_rule_profile"),
      ).andThen(fields.row),
    profiles: () =>
      tenant().andThen((organizationId) =>
        call("list_time_rule_profiles", { tenant: organizationId }, (value) =>
          recordsOf(value, "list_time_rule_profiles").map(
            profile("list_time_rule_profiles"),
          ),
        ).andThen(fields.rows),
      ),
    deleteProfile: (profileId) =>
      call(
        "delete_time_rule_profile",
        { profile_id: profileId },
        profile("delete_time_rule_profile"),
      ).andThen(fields.row),
    unravel: ({ profileId, from, to, userId, dryRun }) =>
      tenant().andThen((organizationId) =>
        call(
          "unravel_time",
          {
            tenant: organizationId,
            profile_id: profileId,
            from_date: from.toString(),
            to_date: to.toString(),
            user_id: userId ?? null,
            dry_run: dryRun ?? true,
          },
          (value) => {
            const row = recordOf(value, "unravel_time");

            return {
              dryRun: row["dryRun"] === true,
              profileId: textOf(row["profileId"]),
              fromDate: plainDateOf(row["fromDate"]),
              toDate: plainDateOf(row["toDate"]),
              lines: recordsOf(row["lines"], "unravel_time").map(lineOf),
              totals: recordsOf(row["totals"], "unravel_time").map(totalOf),
              rules: recordsOf(row["rules"], "unravel_time").map((rule) => ({
                name: textOf(rule["name"]),
                minutes: Number(rule["minutes"]),
                ...optional("ruleId", optionalText(rule["ruleId"])),
              })),
              diff: recordsOf(row["diff"], "unravel_time").map((change) => ({
                userId: textOf(change["userId"]),
                on: plainDateOf(change["on"]),
                hourType: textOf(change["hourType"]),
                before: Number(change["before"]),
                after: Number(change["after"]),
                delta: Number(change["delta"]),
              })),
              ...optional("runId", optionalText(row["runId"])),
              ...optional("previousRunId", optionalText(row["previousRunId"])),
            };
          },
        ),
      ),
    reverse: (runId) =>
      call("reverse_time_rule_run", { run_id: runId }, (value) =>
        runOf(value, "reverse_time_rule_run"),
      ),
    run: (runId) =>
      call("get_time_rule_run", { run_id: runId }, (value) =>
        runOf(value, "get_time_rule_run"),
      ),
    runs: () =>
      tenant().andThen((organizationId) =>
        call("list_time_rule_runs", { tenant: organizationId }, (value) =>
          recordsOf(value, "list_time_rule_runs").map((row) =>
            runOf(row, "list_time_rule_runs"),
          ),
        ),
      ),
    totals: ({ from, to, userId }) =>
      tenant().andThen((organizationId) =>
        call(
          "time_rule_totals",
          {
            tenant: organizationId,
            from_date: from.toString(),
            to_date: to.toString(),
            user_id: userId ?? null,
          },
          (value) => recordsOf(value, "time_rule_totals").map(totalOf),
        ),
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "time-rules",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
