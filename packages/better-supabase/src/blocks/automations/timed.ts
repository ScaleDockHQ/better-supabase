/// <reference lib="esnext.temporal" />

import type { ActionContext } from "../../core/automation.ts";
import type { Result } from "../../core/result.ts";
import type {
  AutomationsAdmin,
  Rule,
  RuleActionOutcome,
  RuleDispatcher,
  RuleRecord,
} from "./automations.ts";

import { dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { optionalTemporal, TEMPORAL_MISSING } from "../../core/temporal.ts";
import { errorText } from "../shared.ts";

/**
 * What `records` is asked for: the rule, and the range its date field's value
 * must fall in for a record to fire in this run. A loader may filter its query
 * by the range, or ignore it and return every record; the database decides.
 */
export interface TimedRecordsQuery {
  readonly rule: Rule;
  /** The IANA zone dates resolve in. */
  readonly timeZone: string;
  /** The run's clock. */
  readonly at: Temporal.Instant;
  /** The earliest value of `rule.timing.field` that can fire in this run. */
  readonly valueFrom: Temporal.Instant;
  /** The latest value of `rule.timing.field` that can fire in this run. */
  readonly valueTo: Temporal.Instant;
}

export interface TimedRulesOptions {
  /** `createAutomationsAdmin` over a service-role transport. */
  readonly rules: Pick<AutomationsAdmin, "runTimed" | "timedRules">;
  readonly dispatcher: RuleDispatcher;
  /**
   * The records a timed rule looks at, from your own tables: every contract for
   * a rule on `contract`. Each record's `subject` is what the field catalog's
   * columns read.
   */
  readonly records: (
    query: TimedRecordsQuery,
  ) => readonly RuleRecord[] | PromiseLike<readonly RuleRecord[]>;
  /** The organization's IANA time zone. Default `UTC`. */
  readonly timeZone?: (organizationId: string) => string | PromiseLike<string>;
  /** The clock. Default: the current instant. */
  readonly now?: () => Temporal.Instant;
  /** Receives each fired record's action outcomes, failed ones included. */
  readonly onOutcomes?: (input: {
    readonly rule: Rule;
    readonly subjectId: string;
    readonly outcomes: readonly RuleActionOutcome[];
  }) => void;
}

/** What one run of the timed rules did. */
export interface TimedRunReport {
  /** The timed rules looked at. */
  readonly rules: number;
  /** The records that fired, across rules. */
  readonly fired: number;
  /** The rules that failed to load their records or to run. */
  readonly failed: readonly {
    readonly ruleId: string;
    readonly error: string;
  }[];
}

export interface TimedRules {
  /**
   * Runs every enabled timed rule once: loads its records, fires the ones that
   * came due and runs the rule's actions for each. Call it from a schedule
   * every few minutes; the occurrence rows make a repeated or overlapping run
   * fire nothing twice.
   */
  run(): AsyncResult<TimedRunReport>;
}

/** The queue job name `timedRulesTick` is meant for, `<block>.<name>`. */
export const TIMED_RULES_TICK = "automations.timed";

/**
 * The value range of a rule's date field that can fire at `at`: the instants
 * `at` minus the rule's offset, back to the later of the rule's activation and
 * the catch-up window.
 */
export function timedValueRange(
  rule: Pick<Rule, "timing" | "activatedAt">,
  at: Temporal.Instant,
  timeZone: string,
): {
  readonly valueFrom: Temporal.Instant;
  readonly valueTo: Temporal.Instant;
} {
  const T = optionalTemporal();

  if (T === undefined) {
    throw new TypeError(TEMPORAL_MISSING);
  }

  const { timing } = rule;

  if (timing === undefined) {
    throw new TypeError("The rule has no timing");
  }

  const catchUp = timing.catchUpMinutes ?? 1440;
  const caught = at.subtract({ minutes: catchUp });

  const since =
    rule.activatedAt !== undefined &&
    T.Instant.compare(rule.activatedAt, caught) > 0
      ? rule.activatedAt
      : caught;

  // The date plus the offset is the due time, so the date is the due time minus the offset.
  const back = (instant: Temporal.Instant): Temporal.Instant => {
    const zoned = instant.toZonedDateTimeISO(timeZone);
    const { offset } = timing;

    switch (timing.unit) {
      case "minute": {
        return zoned.subtract({ minutes: offset }).toInstant();
      }

      case "hour": {
        return zoned.subtract({ hours: offset }).toInstant();
      }

      case "day": {
        return zoned.subtract({ days: offset }).toInstant();
      }

      case "week": {
        return zoned.subtract({ weeks: offset }).toInstant();
      }

      case "month": {
        return zoned.subtract({ months: offset }).toInstant();
      }

      default: {
        const never: never = timing.unit;

        return never;
      }
    }
  };

  return { valueFrom: back(since), valueTo: back(at) };
}

/**
 * Runs the timed rules from a schedule. A timed rule fires for a record once
 * its date field plus the rule's offset comes due: "14 days before contract
 * end, email the owner" is `timing: { field: "endDate", offset: -14, unit:
 * "day" }`. The database keeps one occurrence row per rule, record and due
 * time, so a record fires once, a changed date fires once more, and turning a
 * rule on fires nothing for dates that came due before.
 */
export function createTimedRules(options: TimedRulesOptions): TimedRules {
  const clock = (): Temporal.Instant => {
    const T = optionalTemporal();

    if (options.now !== undefined) {
      return options.now();
    }

    if (T === undefined) {
      throw new TypeError(TEMPORAL_MISSING);
    }

    return T.Now.instant();
  };

  const runRule = async (rule: Rule): Promise<number> => {
    const at = clock();
    const timeZone = (await options.timeZone?.(rule.organizationId)) ?? "UTC";
    const range = timedValueRange(rule, at, timeZone);
    const records = await options.records({ rule, timeZone, at, ...range });

    if (records.length === 0) {
      return 0;
    }

    const fired = await options.rules
      .runTimed({ ruleId: rule.id, records, timeZone, at })
      .orThrow();

    const byId = new Map(records.map((record) => [record.id, record]));

    for (const hit of fired) {
      const record = byId.get(hit.subjectId);

      const context: ActionContext = {
        organizationId: rule.organizationId,
        subjectType: rule.subjectType,
        subjectId: hit.subjectId,
        ...(record === undefined ? {} : { payload: record.subject }),
        // One key per record and due time, so a retried action sends once.
        eventId: `${hit.subjectId}@${hit.occurrence}`,
      };

      const outcomes = await options.dispatcher
        .dispatch({ matches: [{ rule, results: hit.results }], context })
        .orThrow();

      options.onOutcomes?.({ rule, subjectId: hit.subjectId, outcomes });
    }

    return fired.length;
  };

  return {
    run: () =>
      AsyncResult.from(async () => {
        const rules = await options.rules.timedRules().orThrow();
        const failed: { ruleId: string; error: string }[] = [];
        let fired = 0;

        for (const rule of rules) {
          try {
            fired += await runRule(rule);
          } catch (cause) {
            failed.push({ ruleId: rule.id, error: errorText(cause) });
          }
        }

        return ok({ rules: rules.length, fired, failed });
      }),
  };
}

/**
 * A `block_ticks` handler for the timed rules (`blockTickHandler({
 * [TIMED_RULES_TICK]: timedRulesTick(timed) })`): a run where any rule failed
 * is a failed `Result`, so the queue retries it. Records that already fired
 * stay fired.
 */
export function timedRulesTick(
  timed: TimedRules,
): () => PromiseLike<Result<TimedRunReport>> {
  return async () => {
    const report = await timed.run();

    if (!report.ok) {
      return report;
    }

    return report.data.failed.length === 0
      ? ok(report.data)
      : err(
          dbError(
            "unexpected",
            `${String(report.data.failed.length)} timed rules failed: ${report.data.failed
              .map((entry) => `${entry.ruleId}: ${entry.error}`)
              .join("; ")}`,
          ),
        );
  };
}
