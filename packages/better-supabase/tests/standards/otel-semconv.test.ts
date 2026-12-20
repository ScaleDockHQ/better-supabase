import type {
  Attributes,
  Meter,
  MetricOptions,
  Span,
  SpanOptions,
  Tracer,
} from "@opentelemetry/api";

import { SpanKind, SpanStatusCode } from "@opentelemetry/api";
import { describe, expect, it } from "vitest";

import { TOKEN_USAGE_ATTRIBUTES } from "../../src/core/contracts/token-usage.ts";
import { createSupabase } from "../../src/core/define.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";
import { otel, SEMCONV_VERSION, traceToolCalls } from "../../src/otel/index.ts";
import { capturingClient } from "../fixtures/client.ts";
import { schema } from "../fixtures/generated-camel.ts";

interface Recorded {
  name: string;
  kind: SpanKind | undefined;
  attributes: Attributes;
  status?: { code: SpanStatusCode };
}

function recorder() {
  const spans: Recorded[] = [];

  const histograms: {
    name: string;
    unit?: string;
    boundaries: readonly number[] | undefined;
  }[] = [];

  const metrics: Attributes[] = [];

  const startActiveSpan = (
    name: string,
    options: SpanOptions,
    fn: (span: Span) => unknown,
  ) => {
    const record: Recorded = {
      name,
      kind: options.kind,
      attributes: { ...options.attributes },
    };

    spans.push(record);

    const span = {
      setAttribute: (key: string, value: never) => {
        record.attributes[key] = value;

        return span;
      },
      setAttributes: (values: Attributes) => {
        Object.assign(record.attributes, values);

        return span;
      },
      setStatus: (status: { code: SpanStatusCode }) => {
        record.status = status;

        return span;
      },
      recordException: () => undefined,
      isRecording: () => true,
      end: () => undefined,
    };

    return fn(span as unknown as Span);
  };

  const meter = {
    createHistogram: (name: string, options?: MetricOptions) => {
      histograms.push({
        name,
        ...(options?.unit ? { unit: options.unit } : {}),
        boundaries: options?.advice?.explicitBucketBoundaries,
      });

      return {
        record: (_value: number, attributes?: Attributes) =>
          metrics.push(attributes ?? {}),
      };
    },
  } as unknown as Meter;

  return {
    tracer: { startActiveSpan } as unknown as Tracer,
    meter,
    spans,
    histograms,
    metrics,
  };
}

/**
 * Attribute names defined by the 1.46.0 database conventions (and `error.type`
 * from the general registry).
 */
const DB_SPAN_ATTRIBUTES = new Set([
  "db.system.name",
  "db.namespace",
  "db.collection.name",
  "db.operation.name",
  "db.query.summary",
  "db.response.status_code",
  "db.response.returned_rows",
  "error.type",
]);

describe(`OpenTelemetry database semantic conventions ${SPEC_PINS.otelSemconv}`, () => {
  it("SEMCONV_VERSION is SPEC_PINS.otelSemconv", () => {
    expect(SEMCONV_VERSION).toBe(SPEC_PINS.otelSemconv);
  });

  it("a successful operation is a CLIENT span named by db.query.summary with only registered attributes", async () => {
    const { tracer, meter, spans } = recorder();
    const betterSupabase = createSupabase(schema).use(otel({ tracer, meter }));

    const { client } = capturingClient(() => ({
      body: [{ id: "c1" }, { id: "c2" }],
    }));

    await betterSupabase
      .connect(client)
      .customers.list({ where: { name: "secret" }, select: ["id"] })
      .orThrow();
    const [span] = spans;

    expect(span!.kind).toBe(SpanKind.CLIENT);
    expect(span!.name).toBe(span!.attributes["db.query.summary"]);
    expect(span!.attributes).toMatchObject({
      "db.system.name": "postgresql",
      "db.namespace": "postgres|public",
      "db.collection.name": "customers",
      "db.operation.name": "SELECT",
      "db.query.summary": "SELECT customers",
      "db.response.returned_rows": 2,
    });

    for (const key of Object.keys(span!.attributes).filter(
      (name) => !name.startsWith("better_supabase."),
    )) {
      expect(DB_SPAN_ATTRIBUTES).toContain(key);
    }

    expect(span!.status).toBeUndefined();
  });

  it("never records db.query.text or filter values (opt-in attributes stay off)", async () => {
    const { tracer, meter, spans } = recorder();
    const betterSupabase = createSupabase(schema).use(otel({ tracer, meter }));
    const { client } = capturingClient(() => ({ body: [] }));
    await betterSupabase
      .connect(client)
      .customers.list({ where: { name: "secret value" } });

    expect(JSON.stringify(spans)).not.toContain("secret value");
    expect(spans[0]!.attributes).not.toHaveProperty("db.query.text");
  });

  it("a failed operation sets error.type, db.response.status_code and status ERROR", async () => {
    const { tracer, meter, spans, metrics } = recorder();
    const betterSupabase = createSupabase(schema).use(otel({ tracer, meter }));

    const { client } = capturingClient(() => ({
      status: 409,
      body: {
        code: "23505",
        message: "duplicate key value",
        details: null,
        hint: null,
      },
    }));

    await betterSupabase
      .connect(client)
      .customers.create({ name: "Acme", organizationId: "o1" });

    expect(spans[0]!.attributes).toMatchObject({
      "db.operation.name": "INSERT",
      "error.type": "conflict",
      "db.response.status_code": "23505",
    });
    expect(spans[0]!.status?.code).toBe(SpanStatusCode.ERROR);
    expect(metrics[0]).toMatchObject({ "error.type": "conflict" });
  });

  it("records db.client.operation.duration in seconds with the low-cardinality attributes", async () => {
    const { tracer, meter, histograms, metrics } = recorder();
    const betterSupabase = createSupabase(schema).use(otel({ tracer, meter }));
    const { client } = capturingClient(() => ({ body: [] }));
    await betterSupabase.connect(client).customers.list();

    expect(histograms).toEqual([
      {
        name: "db.client.operation.duration",
        unit: "s",
        boundaries: [
          0.001, 0.0025, 0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5,
          10,
        ],
      },
    ]);
    expect(Object.keys(metrics[0]!).toSorted()).toEqual([
      "db.collection.name",
      "db.operation.name",
      "db.system.name",
    ]);
  });
});

// https://github.com/open-telemetry/semantic-conventions-genai, the registry at
// the pinned release. 0.1.0 renamed `cache_creation` to `cache_write`.
const GEN_AI_USAGE = [
  "gen_ai.usage.input_tokens",
  "gen_ai.usage.output_tokens",
  "gen_ai.usage.cache_read.input_tokens",
  "gen_ai.usage.cache_write.input_tokens",
  "gen_ai.usage.reasoning.output_tokens",
];

describe(`OpenTelemetry GenAI semantic conventions ${SPEC_PINS.otelGenAi}`, () => {
  it("names the token counts as the registry does", () => {
    expect(Object.values(TOKEN_USAGE_ATTRIBUTES)).toEqual(GEN_AI_USAGE);
  });

  it("runs a tool in an INTERNAL execute_tool span with the required attributes", async () => {
    const { tracer, spans } = recorder();

    await traceToolCalls({ tracer })({ name: "search", callId: "c1" }, () =>
      Promise.resolve(1),
    );

    expect(spans[0]).toMatchObject({
      name: "execute_tool search",
      kind: SpanKind.INTERNAL,
      attributes: {
        "gen_ai.operation.name": "execute_tool",
        "gen_ai.tool.name": "search",
        "gen_ai.tool.call.id": "c1",
      },
    });
  });
});
