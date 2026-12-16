import { SpanStatusCode } from "@opentelemetry/api";
import { describe, expect, it } from "vitest";

import { traceEvaluations } from "../../src/otel/index.ts";
import { telemetryRecorder } from "../fixtures/otel.ts";

const EVALUATION = {
  monitor: { name: "support", organizationId: "org-1" },
  sample: { runId: "run-1", model: "acme/chat-1", responseId: "resp-1" },
  scores: {
    polite: { score: 0.9, passed: true, reason: "It thanks anna@example.com" },
    correct: { score: 0.2, passed: false },
  },
};

describe("traceEvaluations", () => {
  it("writes one event per scorer and keeps the explanation out", () => {
    const { tracer, spans } = telemetryRecorder();

    traceEvaluations({ tracer })(EVALUATION);

    expect(spans).toHaveLength(1);
    expect(spans[0]).toMatchObject({
      name: "evaluate support",
      ended: 1,
      attributes: {
        "gen_ai.response.id": "resp-1",
        "better_supabase.tenant": "org-1",
        "better_supabase.ai.run_id": "run-1",
      },
      events: [
        {
          name: "gen_ai.evaluation.result",
          attributes: {
            "gen_ai.evaluation.name": "polite",
            "gen_ai.evaluation.score.value": 0.9,
            "gen_ai.evaluation.score.label": "pass",
            "gen_ai.response.id": "resp-1",
          },
        },
        {
          attributes: {
            "gen_ai.evaluation.name": "correct",
            "gen_ai.evaluation.score.label": "fail",
          },
        },
      ],
    });
    expect(JSON.stringify(spans)).not.toContain("It thanks");
  });

  it("redacts the explanation when content is redacted", () => {
    const { tracer, spans } = telemetryRecorder();

    traceEvaluations({ tracer, captureContent: "redacted" })(EVALUATION);

    const explanation =
      spans[0]?.events[0]?.attributes["gen_ai.evaluation.explanation"];

    expect(explanation).toContain("It thanks");
    expect(explanation).not.toContain("anna@example.com");
  });

  it("reports an answer without a verdict as an error and not a score", () => {
    const { tracer, spans } = telemetryRecorder();

    traceEvaluations({ tracer })({
      sample: { runId: "run-2" },
      scores: {
        polite: { score: 0, passed: false, errored: true, reason: "down" },
      },
      error: "polite: down",
    });

    expect(spans[0]).toMatchObject({
      name: "evaluate",
      status: SpanStatusCode.ERROR,
      attributes: { "error.type": "_OTHER" },
      events: [
        {
          attributes: {
            "gen_ai.evaluation.name": "polite",
            "error.type": "_OTHER",
          },
        },
      ],
    });
    expect(spans[0]?.events[0]?.attributes).not.toHaveProperty(
      "gen_ai.evaluation.score.value",
    );
  });
});
