import type { AiAccess } from "../ai-access.ts";
import type { blockCall } from "../shared.ts";
import type { EvalScore } from "./ai-evals.ts";
import type { EvalScorer, ScorerDescription } from "./scorers.ts";

import { foundOrNotFound } from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { AsyncResult, err } from "../../core/result.ts";
import { accessDenied } from "../ai-access.ts";
import {
  instantOf,
  nullableInstant,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
} from "../shared.ts";
import { scoreAnswer } from "./job.ts";
import { describedOf } from "./rows.ts";
import { described, describeScorer } from "./scorers.ts";

/** What an `llm_judge` scorer has to show before its verdicts count. */
export interface CalibrationRequirement {
  /** The share of labels the judge must agree with, in basis points. */
  readonly minAgreementBps: number;
  /** The fewest labels the calibration rests on. Default 20. */
  readonly minItems?: number;
}

/** An answer with the verdict a person gave it. */
export interface LabelledAnswer {
  readonly input: unknown;
  readonly output: string;
  readonly expected?: unknown;
  /** Whether a person says the answer passes. */
  readonly passed: boolean;
}

/** How often a scorer agreed with people. */
export interface EvalCalibration {
  readonly id: string;
  readonly organizationId: string | undefined;
  readonly scorer: ScorerDescription | undefined;
  /** The labels the scorer gave a verdict on. */
  readonly items: number;
  readonly agreed: number;
  /** Answers the scorer passed and a person failed. */
  readonly falsePasses: number;
  /** Answers the scorer failed and a person passed. */
  readonly falseFails: number;
  readonly agreementBps: number;
  readonly createdAt: Temporal.Instant;
}

/** A label the scorer did not agree with, for reading why. */
export interface EvalDisagreement {
  readonly answer: LabelledAnswer;
  readonly score: number;
  readonly reason: string | undefined;
}

export interface EvalCalibrationReport {
  readonly calibration: EvalCalibration;
  readonly disagreements: readonly EvalDisagreement[];
  /** Labels left out because the scorer gave no verdict. */
  readonly errored: number;
}

export interface EvalCalibrations {
  /**
   * Scores answers people already graded and stores how often the scorer
   * agreed. The labels themselves are not stored. A changed rubric, threshold
   * or judge model is another scorer and needs its own calibration.
   */
  measure(input: {
    readonly scorer: EvalScorer;
    readonly answers: readonly LabelledAnswer[];
    readonly organizationId?: string;
    /** Answers scored at once. Default 4. */
    readonly concurrency?: number;
  }): AsyncResult<EvalCalibrationReport>;
  /**
   * The latest calibration of exactly this scorer, the organization's own or
   * the system's; `undefined` when there is none.
   */
  latest(input: {
    readonly scorer: EvalScorer | ScorerDescription;
    readonly organizationId?: string;
  }): AsyncResult<EvalCalibration | undefined>;
}

export interface EvalMonitorInput {
  /** Unique in the organization; a second `upsert` changes the monitor. */
  readonly name: string;
  readonly organizationId?: string;
  /** Only the runs of this agent (`ai_runs.agent_id`). Default: every run. */
  readonly agentId?: string;
  /** The share of finished runs to score, in basis points: 500 is 5 percent. */
  readonly sampleBps: number;
  readonly scorers: readonly (EvalScorer | ScorerDescription)[];
  /** The pass rate under which the monitor fails. Default: never. */
  readonly alertBelowBps?: number;
  /** How many of the latest scores the pass rate covers. Default 100. */
  readonly windowSize?: number;
  readonly enabled?: boolean;
  readonly requireCalibration?: CalibrationRequirement;
}

/** A status people can be told about. */
export type EvalMonitorStatus = "ok" | "failing";

export interface EvalMonitor {
  readonly id: string;
  readonly organizationId: string | undefined;
  readonly name: string;
  readonly agentId: string | undefined;
  readonly sampleBps: number;
  readonly scorers: readonly ScorerDescription[];
  readonly alertBelowBps: number | undefined;
  readonly windowSize: number;
  readonly enabled: boolean;
  /** The last status `acknowledge` recorded. */
  readonly notifiedStatus: EvalMonitorStatus;
  readonly createdAt: Temporal.Instant;
}

/** One finished run to score, with the question and the answer. */
export interface EvalMonitorSample {
  readonly runId: string;
  readonly model: string;
  /** The provider's id of the generation, when the run stored it. */
  readonly responseId: string | undefined;
  readonly input: string | undefined;
  readonly output: string;
  readonly endedAt: Temporal.Instant | undefined;
}

export interface EvalMonitorHealth {
  /** `pending` until 20 runs have a score. */
  readonly status: EvalMonitorStatus | "pending";
  /** The last status `acknowledge` recorded. */
  readonly notifiedStatus: EvalMonitorStatus;
  /** Runs with a verdict in the window. */
  readonly scored: number;
  readonly passed: number;
  /** Runs no scorer could judge. They don't count toward the pass rate. */
  readonly errored: number;
  readonly passRateBps: number | undefined;
}

export interface EvalMonitors {
  /**
   * Creates a monitor, or changes the one with that name and keeps its scores.
   * `createEvalMonitorJob` calls it for the monitors you declare.
   */
  upsert(input: EvalMonitorInput): AsyncResult<EvalMonitor>;
  /** The monitor, or a `not_found` error. */
  getMonitor(monitorId: string): AsyncResult<EvalMonitor>;
  /** An organization's monitors (the system's without one), by name. */
  list(options?: {
    readonly organizationId?: string;
    readonly limit?: number;
  }): AsyncResult<readonly EvalMonitor[]>;
  /**
   * The finished ai-chat runs in the sample without a score, oldest first
   * (needs the `ai-chat` block). It reads runs that started after the monitor
   * was created and ended in the last 7 days.
   */
  samples(input: {
    readonly monitorId: string;
    readonly limit?: number;
  }): AsyncResult<readonly EvalMonitorSample[]>;
  /**
   * Stores a run's scores; a repeat replaces them. Reasons are left out,
   * because a judge's reason can quote the answer. `error` is stored as it is,
   * so pass a code and not a message.
   */
  record(input: {
    readonly monitorId: string;
    readonly runId: string;
    readonly scores?: Readonly<Record<string, EvalScore>>;
    readonly error?: string;
  }): AsyncResult<void>;
  /** The pass rate over the monitor's latest scores. */
  health(monitorId: string): AsyncResult<EvalMonitorHealth>;
  /** Records that people were told about a status. */
  acknowledge(input: {
    readonly monitorId: string;
    readonly status: EvalMonitorStatus;
  }): AsyncResult<void>;
}

/** The two parts of the client this file holds. */
export interface EvalMonitoring {
  readonly calibrations: EvalCalibrations;
  readonly monitors: EvalMonitors;
}

function calibrationOf(value: unknown): EvalCalibration {
  const row = recordOf(value, "eval_calibrations");

  return {
    id: textOf(row["id"]),
    organizationId: optionalText(row["tenant_id"]),
    scorer: describedOf([row["scorer"]])[0],
    items: Number(row["items"]),
    agreed: Number(row["agreed"]),
    falsePasses: Number(row["false_passes"]),
    falseFails: Number(row["false_fails"]),
    agreementBps: Number(row["agreement_bps"]),
    createdAt: instantOf(row["created_at"]),
  };
}

const statusOf = (value: unknown): EvalMonitorStatus =>
  value === "failing" ? "failing" : "ok";

const optionalNumber = (value: unknown): number | undefined =>
  value === null || value === undefined ? undefined : Number(value);

function monitorOf(value: unknown): EvalMonitor {
  const row = recordOf(value, "eval_monitors");

  return {
    id: textOf(row["id"]),
    organizationId: optionalText(row["tenant_id"]),
    name: textOf(row["name"]),
    agentId: optionalText(row["agent_id"]),
    sampleBps: Number(row["sample_bps"]),
    scorers: describedOf(row["scorers"]),
    alertBelowBps: optionalNumber(row["alert_below_bps"]),
    windowSize: Number(row["window_size"]),
    enabled: row["enabled"] === true,
    notifiedStatus: statusOf(row["notified_status"]),
    createdAt: instantOf(row["created_at"]),
  };
}

function healthOf(value: unknown): EvalMonitorHealth {
  const row = recordOf(value, "get_eval_monitor_health");

  return {
    status: row["status"] === "pending" ? "pending" : statusOf(row["status"]),
    notifiedStatus: statusOf(row["notified_status"]),
    scored: Number(row["scored"]),
    passed: Number(row["passed"]),
    errored: Number(row["errored"]),
    passRateBps: optionalNumber(row["pass_rate_bps"]),
  };
}

const nothing = (): void => undefined;

/** Calibrations and monitors, without a check of the caller. */
export function monitorClient(
  call: ReturnType<typeof blockCall>,
): EvalMonitoring {
  return {
    calibrations: {
      measure: ({ scorer, answers, organizationId, concurrency = 4 }) =>
        AsyncResult.from(async () => {
          const disagreements: EvalDisagreement[] = [];
          const labels: { expected: boolean; actual: boolean }[] = [];
          let errored = 0;
          const step = Math.max(1, concurrency);

          const work = async (answer: LabelledAnswer): Promise<void> => {
            const verdict = (
              await scoreAnswer(
                {
                  input: answer.input,
                  output: answer.output,
                  expected: answer.expected,
                },
                [scorer],
              )
            )[scorer.name];

            if (verdict === undefined || verdict.errored === true) {
              errored += 1;

              return;
            }

            labels.push({ expected: answer.passed, actual: verdict.passed });

            if (verdict.passed !== answer.passed) {
              disagreements.push({
                answer,
                score: verdict.score,
                reason: verdict.reason,
              });
            }
          };

          for (let start = 0; start < answers.length; start += step) {
            await Promise.all(answers.slice(start, start + step).map(work));
          }

          if (labels.length === 0) {
            return err(
              dbError(
                "invalid_input",
                `The scorer "${scorer.name}" gave no verdict on any of the ${answers.length} labelled answers`,
                { hint: "AI_EVAL_INVALID" },
              ),
            );
          }

          return call(
            "record_eval_calibration",
            { scorer: describeScorer(scorer), labels, tenant: organizationId },
            (value) => ({
              calibration: calibrationOf(value),
              disagreements,
              errored,
            }),
          );
        }),
      latest: ({ scorer, organizationId }) =>
        call(
          "get_eval_calibration",
          { scorer: described(scorer), tenant: organizationId },
          (value) =>
            value === null || value === undefined
              ? undefined
              : calibrationOf(value),
        ),
    },
    monitors: {
      upsert: (input) =>
        call(
          "upsert_eval_monitor",
          {
            name: input.name,
            sample_bps: input.sampleBps,
            scorers: input.scorers.map(described),
            tenant: input.organizationId,
            agent: input.agentId,
            alert_below_bps: input.alertBelowBps,
            window_size: input.windowSize,
            enabled: input.enabled,
            calibration: input.requireCalibration,
          },
          monitorOf,
        ),
      getMonitor: (monitorId) =>
        call("get_eval_monitor", { monitor: monitorId }, (value) =>
          value === null || value === undefined ? undefined : monitorOf(value),
        ).andThen((row) => foundOrNotFound("eval_monitor", row, monitorId)),
      list: (options = {}) =>
        call(
          "list_eval_monitors",
          { tenant: options.organizationId, max_rows: options.limit },
          (value) => recordsOf(value, "list_eval_monitors").map(monitorOf),
        ),
      samples: ({ monitorId, limit }) =>
        call(
          "list_eval_monitor_samples",
          { monitor: monitorId, max_rows: limit },
          (value) =>
            recordsOf(value, "list_eval_monitor_samples").map((row) => ({
              runId: textOf(row["run_id"]),
              model: optionalText(row["model"]) ?? "",
              responseId: optionalText(row["response_id"]),
              input: optionalText(row["input"]),
              output: textOf(row["output"]),
              endedAt: nullableInstant(row["ended_at"]) ?? undefined,
            })),
        ),
      record: ({ monitorId, runId, scores = {}, error }) =>
        call(
          "record_eval_monitor_score",
          {
            monitor: monitorId,
            run: runId,
            scores: Object.fromEntries(
              Object.entries(scores).map(([name, { score, passed }]) => [
                name,
                { score, passed },
              ]),
            ),
            error,
          },
          nothing,
        ),
      health: (monitorId) =>
        call("get_eval_monitor_health", { monitor: monitorId }, healthOf),
      acknowledge: ({ monitorId, status }) =>
        call(
          "acknowledge_eval_monitor_status",
          { monitor: monitorId, status },
          nothing,
        ),
    },
  };
}

/** The same client for a caller: only the monitors of their organization. */
export function scopedMonitors(
  client: EvalMonitoring,
  access: AiAccess,
): EvalMonitoring {
  const own = <T>(
    organizationId: string | undefined,
    run: () => AsyncResult<T>,
  ): AsyncResult<T> => {
    const denied = accessDenied(access, [organizationId]);

    return denied ? AsyncResult.err(denied) : run();
  };

  const within = <T>(
    monitorId: string,
    run: () => AsyncResult<T>,
  ): AsyncResult<T> => {
    const denied = accessDenied(access);

    return denied
      ? AsyncResult.err(denied)
      : client.monitors
          .getMonitor(monitorId)
          .andThen((monitor) =>
            accessDenied(access, [monitor.organizationId]) === undefined
              ? run()
              : AsyncResult.err(dbError("not_found", "No such eval monitor")),
          );
  };

  return {
    calibrations: {
      measure: (input) =>
        own(input.organizationId, () => client.calibrations.measure(input)),
      latest: (input) =>
        own(input.organizationId, () => client.calibrations.latest(input)),
    },
    monitors: {
      upsert: (input) =>
        own(input.organizationId, () => client.monitors.upsert(input)),
      getMonitor: (monitorId) =>
        within(monitorId, () => client.monitors.getMonitor(monitorId)),
      list: (options) =>
        own(options?.organizationId, () => client.monitors.list(options)),
      samples: (input) =>
        within(input.monitorId, () => client.monitors.samples(input)),
      record: (input) =>
        within(input.monitorId, () => client.monitors.record(input)),
      health: (monitorId) =>
        within(monitorId, () => client.monitors.health(monitorId)),
      acknowledge: (input) =>
        within(input.monitorId, () => client.monitors.acknowledge(input)),
    },
  };
}
