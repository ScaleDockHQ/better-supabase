import type { Attributes } from "@opentelemetry/api";

import { SpanKind, SpanStatusCode, trace } from "@opentelemetry/api";

import type { GenAiOptions } from "./gen-ai.ts";

import { BLOCK_ATTRIBUTES } from "../core/block-events.ts";
import { VERSION } from "../core/version.ts";
import { contentWriter } from "./gen-ai-content.ts";
import { GEN_AI_SCHEMA_URL, INSTRUMENTATION_NAME } from "./instrumentation.ts";

/** A scored answer, in the shape `onScore` of `createEvalMonitorJob` passes. */
export interface RecordedEvaluation {
  readonly monitor?: {
    readonly name: string;
    readonly organizationId?: string | undefined;
  };
  readonly sample: {
    readonly runId: string;
    readonly model?: string | undefined;
    readonly responseId?: string | undefined;
  };
  readonly scores: Readonly<
    Record<
      string,
      {
        readonly score: number;
        readonly passed: boolean;
        readonly reason?: string;
        readonly errored?: boolean;
      }
    >
  >;
  /** Why the answer has no verdict. */
  readonly error?: string | undefined;
}

/**
 * A function that writes each scored answer as an `evaluate` span with one
 * `gen_ai.evaluation.result` event per scorer: its name, its score, the label
 * `pass` or `fail`, and the id of the response it judged. The judge's
 * explanation can quote the answer, so it stays out unless `captureContent` is
 * set. The answer was given in an earlier trace, so the response id is what
 * links the two.
 *
 * ```ts
 * createEvalMonitorJob({ evals, monitors, onScore: traceEvaluations() });
 * ```
 */
export function traceEvaluations(
  options: Pick<
    GenAiOptions,
    "attributes" | "captureContent" | "redactKinds" | "tracer"
  > = {},
): (evaluation: RecordedEvaluation) => void {
  const tracer =
    options.tracer ??
    trace
      .getTracerProvider()
      .getTracer(INSTRUMENTATION_NAME, VERSION, {
        schemaUrl: GEN_AI_SCHEMA_URL,
      });

  const clean = contentWriter(
    options.captureContent ?? "off",
    options.redactKinds,
  );

  return ({ monitor, sample, scores, error }) => {
    const response: Attributes =
      sample.responseId === undefined
        ? {}
        : { "gen_ai.response.id": sample.responseId };

    const span = tracer.startSpan(
      monitor === undefined ? "evaluate" : `evaluate ${monitor.name}`,
      {
        kind: SpanKind.INTERNAL,
        attributes: {
          ...options.attributes,
          ...response,
          "better_supabase.ai.run_id": sample.runId,
          ...(sample.model === undefined
            ? {}
            : { "gen_ai.request.model": sample.model }),
          ...(monitor?.organizationId === undefined
            ? {}
            : { [BLOCK_ATTRIBUTES.tenant]: monitor.organizationId }),
        },
      },
    );

    for (const [name, verdict] of Object.entries(scores)) {
      span.addEvent("gen_ai.evaluation.result", {
        "gen_ai.evaluation.name": name,
        ...response,
        ...(verdict.errored === true
          ? { "error.type": "_OTHER" }
          : {
              "gen_ai.evaluation.score.value": verdict.score,
              "gen_ai.evaluation.score.label": verdict.passed ? "pass" : "fail",
            }),
        ...(clean === undefined || verdict.reason === undefined
          ? {}
          : { "gen_ai.evaluation.explanation": String(clean(verdict.reason)) }),
      });
    }

    if (error !== undefined) {
      span.setAttribute("error.type", "_OTHER");
      span.setStatus({ code: SpanStatusCode.ERROR });
    }

    span.end();
  };
}
