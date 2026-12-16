import type { AiEvals } from "./ai-evals.ts";
import type {
  EvalMonitor,
  EvalMonitorHealth,
  EvalMonitorInput,
  EvalMonitorSample,
} from "./monitors.ts";
import type { EvalScorer, ScoreResult } from "./scorers.ts";

import { scoreAnswer } from "./job.ts";
import { judgeProblem } from "./scorers.ts";

/** One scored run, as `onScore` receives it. */
export interface EvalMonitorScore {
  readonly monitor: EvalMonitor;
  readonly sample: EvalMonitorSample;
  readonly scores: Readonly<Record<string, ScoreResult>>;
  /**
   * Why the run has no verdict; `undefined` when every scorer gave one. A judge
   * that failed can quote the answer here. The database keeps only `<scorer>:
   * scorer_failed`.
   */
  readonly error: string | undefined;
}

export interface EvalMonitorJobOptions {
  readonly evals: Pick<AiEvals, "monitors">;
  /**
   * The monitors to work through. Each invocation stores them first, so a
   * changed rubric or sample rate in code applies on the next run.
   */
  readonly monitors: readonly (Omit<EvalMonitorInput, "scorers"> & {
    readonly scorers: readonly EvalScorer[];
  })[];
  /**
   * Called for each scored run with the judges' reasons, which the database
   * does not keep. `traceEvaluations()` from `better-supabase/otel` fits here.
   */
  readonly onScore?: (score: EvalMonitorScore) => void | Promise<void>;
  /**
   * Called when a monitor starts to fail, and when it recovers. The status is
   * recorded after it returns, so a crash in between calls it again.
   */
  readonly onStatusChange?: (change: {
    readonly monitor: EvalMonitor;
    readonly health: EvalMonitorHealth;
  }) => void | Promise<void>;
  /** The most runs one invocation scores per monitor. Default 50. */
  readonly maxRuns?: number;
  /** Runs scored at once. Default 4. */
  readonly concurrency?: number;
}

/** What one invocation did for one monitor. */
export interface EvalMonitorJobResult {
  readonly monitor: EvalMonitor;
  readonly processed: number;
  readonly health: EvalMonitorHealth;
}

/**
 * Why a run has no verdict: the stored code, and the text for `onScore`. A
 * failed judge's message can quote the answer, so the text is not stored.
 */
function errorOf(
  scores: Readonly<Record<string, ScoreResult>>,
): { readonly code: string; readonly text: string } | undefined {
  for (const [name, score] of Object.entries(scores)) {
    if (score.errored === true) {
      return {
        code: `${name}: scorer_failed`,
        text: `${name}: ${score.reason ?? "no verdict"}`,
      };
    }
  }

  return undefined;
}

/**
 * A handler for a schedule that scores a sample of the finished ai-chat runs
 * and reports a pass rate that fell. A run that a judge can't grade, because
 * its provider failed or because the judge wrote the answer itself, counts as
 * errored and not as failed. Database errors throw, so the schedule retries;
 * stored scores are skipped.
 */
export function createEvalMonitorJob(
  options: EvalMonitorJobOptions,
): () => Promise<readonly EvalMonitorJobResult[]> {
  const { monitors } = options.evals;
  const concurrency = Math.max(1, options.concurrency ?? 4);

  return async () => {
    const results: EvalMonitorJobResult[] = [];

    for (const declared of options.monitors) {
      const monitor = await monitors.upsert(declared).orThrow();

      const samples = await monitors
        .samples({ monitorId: monitor.id, limit: options.maxRuns ?? 50 })
        .orThrow();

      const work = async (sample: EvalMonitorSample): Promise<void> => {
        const problem = judgeProblem(sample.model, declared.scorers);

        const scores =
          problem === undefined
            ? await scoreAnswer(
                {
                  input: sample.input,
                  output: sample.output,
                  expected: undefined,
                },
                declared.scorers,
              )
            : {};

        const error =
          problem === undefined
            ? errorOf(scores)
            : { code: problem, text: problem };

        await monitors
          .record({
            monitorId: monitor.id,
            runId: sample.runId,
            scores,
            ...(error === undefined ? {} : { error: error.code }),
          })
          .orThrow();

        await options.onScore?.({
          monitor,
          sample,
          scores,
          error: error?.text,
        });
      };

      for (let start = 0; start < samples.length; start += concurrency) {
        await Promise.all(samples.slice(start, start + concurrency).map(work));
      }

      const health = await monitors.health(monitor.id).orThrow();

      if (
        health.status !== "pending" &&
        health.status !== health.notifiedStatus
      ) {
        await options.onStatusChange?.({ monitor, health });

        await monitors
          .acknowledge({ monitorId: monitor.id, status: health.status })
          .orThrow();
      }

      results.push({ monitor, processed: samples.length, health });
    }

    return results;
  };
}
