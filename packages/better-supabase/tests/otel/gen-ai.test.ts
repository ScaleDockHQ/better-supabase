import { SpanKind, SpanStatusCode } from "@opentelemetry/api";
import {
  embed,
  generateText,
  isStepCount,
  jsonSchema,
  simulateReadableStream,
  streamText,
  tool,
} from "ai";
import { MockEmbeddingModelV4, MockLanguageModelV4 } from "ai/test";
import Ajv2020 from "ajv/dist/2020.js";
import { readFile } from "node:fs/promises";
import { describe, expect, it } from "vitest";

import type { GenAiTelemetryOptions } from "../../src/otel/index.ts";

import { gatewayOptions } from "../../src/ai-sdk/index.ts";
import { dbError } from "../../src/core/errors.ts";
import { AsyncResult } from "../../src/core/result.ts";
import {
  genAiProviderName,
  genAiTelemetry,
  traceAgentRun,
  traceRetrieval,
} from "../../src/otel/index.ts";
import { telemetryRecorder } from "../fixtures/otel.ts";

const usage = {
  inputTokens: { total: 12, noCache: 8, cacheRead: 4, cacheWrite: 0 },
  outputTokens: { total: 5, text: 3, reasoning: 2 },
};

const SECRET = "Mail jan@example.com about the invoice";

/** Calls `lookup` in the first step and answers in the second. */
const agentModel = () =>
  new MockLanguageModelV4({
    provider: "openai.responses",
    modelId: "gpt-test",
    doGenerate: [
      {
        content: [
          {
            type: "tool-call",
            toolCallId: "c1",
            toolName: "lookup",
            input: JSON.stringify({ email: "jan@example.com" }),
          },
        ],
        finishReason: { unified: "tool-calls", raw: "tool_calls" },
        usage,
        warnings: [],
        response: { id: "r1", modelId: "gpt-test-0101" },
      },
      {
        content: [{ type: "text", text: "Jan is at jan@example.com" }],
        finishReason: { unified: "stop", raw: "stop" },
        usage,
        warnings: [],
        response: { id: "r2", modelId: "gpt-test-0101" },
      },
    ],
  });

const lookup = (execute: () => Promise<unknown>) =>
  tool({
    description: "Looks a person up",
    inputSchema: jsonSchema<{ email: string }>({
      type: "object",
      properties: { email: { type: "string" } },
      required: ["email"],
    }),
    execute,
  });

async function runAgent(
  options: GenAiTelemetryOptions = {},
  execute: () => Promise<unknown> = async () => ({ name: "Jan" }),
) {
  const recorder = telemetryRecorder();

  await generateText({
    model: agentModel(),
    instructions: "Be brief",
    prompt: SECRET,
    temperature: 0,
    tools: { lookup: lookup(execute) },
    stopWhen: isStepCount(3),
    providerOptions: gatewayOptions({
      context: { organizationId: "o1", chatId: "chat1" },
    }),
    telemetry: {
      functionId: "agent:a1",
      integrations: [
        genAiTelemetry({
          tracer: recorder.tracer,
          meter: recorder.meter,
          ...options,
        }),
      ],
    },
  });

  return recorder;
}

describe("genAiTelemetry", () => {
  it("nests the model and tool spans of an agent under one invoke_agent span", async () => {
    const { spans } = await runAgent();

    expect(
      spans.map(({ name, kind, parent, ended }) => ({
        name,
        kind,
        parent,
        ended,
      })),
    ).toEqual([
      {
        name: "invoke_agent",
        kind: SpanKind.INTERNAL,
        parent: undefined,
        ended: 1,
      },
      {
        name: "chat gpt-test",
        kind: SpanKind.CLIENT,
        parent: "invoke_agent",
        ended: 1,
      },
      {
        name: "execute_tool lookup",
        kind: SpanKind.INTERNAL,
        parent: "invoke_agent",
        ended: 1,
      },
      {
        name: "chat gpt-test",
        kind: SpanKind.CLIENT,
        parent: "invoke_agent",
        ended: 1,
      },
    ]);
  });

  it("records the request, the response, the tokens, the tenant and the conversation", async () => {
    const { spans } = await runAgent();

    expect(spans[1]!.attributes).toEqual({
      "better_supabase.tenant": "o1",
      "gen_ai.conversation.id": "chat1",
      "gen_ai.operation.name": "chat",
      "gen_ai.provider.name": "openai",
      "gen_ai.request.model": "gpt-test",
      "gen_ai.request.temperature": 0,
      "gen_ai.response.finish_reasons": ["tool-calls"],
      "gen_ai.response.id": "r1",
      "gen_ai.response.model": "gpt-test-0101",
      "gen_ai.usage.input_tokens": 12,
      "gen_ai.usage.output_tokens": 5,
      "gen_ai.usage.cache_read.input_tokens": 4,
      "gen_ai.usage.reasoning.output_tokens": 2,
    });
    expect(spans[0]!.attributes).toMatchObject({
      "gen_ai.operation.name": "invoke_agent",
      "gen_ai.agent.id": "a1",
      "gen_ai.usage.input_tokens": 24,
      "gen_ai.usage.output_tokens": 10,
    });
  });

  it("says which model the budget replaced", async () => {
    const recorder = telemetryRecorder();

    await generateText({
      model: agentModel(),
      prompt: SECRET,
      providerOptions: gatewayOptions({
        context: {
          organizationId: "o1",
          tags: ["downgraded-from:openai/gpt-5"],
        },
      }),
      telemetry: {
        integrations: [
          genAiTelemetry({ tracer: recorder.tracer, meter: recorder.meter }),
        ],
      },
    });

    expect(recorder.spans[0]!.attributes).toMatchObject({
      "better_supabase.ai.downgraded_from": "openai/gpt-5",
      "gen_ai.request.model": "gpt-test",
    });
  });

  it("keeps every prompt, answer and tool argument out by default", async () => {
    const { spans, metrics } = await runAgent();

    expect(JSON.stringify([spans, metrics])).not.toMatch(/jan|invoice|brief/iu);
  });

  it("replaces personal data in redacted content and keeps the rest", async () => {
    const { spans } = await runAgent({ captureContent: "redacted" });
    const text = JSON.stringify(spans);

    expect(text).not.toContain("jan@example.com");
    expect(text).toContain("[REDACTED:email]");
    expect(text).toContain("about the invoice");
  });

  it("writes content in the JSON shapes of the conventions", async () => {
    const { spans } = await runAgent({ captureContent: "full" });
    const ajv = new Ajv2020({ strict: false, validateFormats: false });

    const check = async (name: string, value: unknown) => {
      const schema: unknown = JSON.parse(
        await readFile(
          new URL(`../standards/schemas/${name}.json`, import.meta.url),
          "utf-8",
        ),
      );

      return ajv.compile(schema as object)(JSON.parse(String(value)));
    };

    const last = spans.at(-1)!.attributes;

    await expect(
      check("gen-ai-input-messages", last["gen_ai.input.messages"]),
    ).resolves.toBe(true);
    await expect(
      check("gen-ai-output-messages", last["gen_ai.output.messages"]),
    ).resolves.toBe(true);
    await expect(
      check("gen-ai-system-instructions", last["gen_ai.system_instructions"]),
    ).resolves.toBe(true);
    expect(JSON.parse(String(last["gen_ai.input.messages"]))).toEqual([
      { role: "user", parts: [{ type: "text", content: SECRET }] },
      {
        role: "assistant",
        parts: [
          {
            type: "tool_call",
            id: "c1",
            name: "lookup",
            arguments: { email: "jan@example.com" },
          },
        ],
      },
      {
        role: "tool",
        parts: [
          {
            type: "tool_call_response",
            id: "c1",
            response: { type: "json", value: { name: "Jan" } },
          },
        ],
      },
    ]);
    expect(spans[2]!.attributes).toMatchObject({
      "gen_ai.tool.call.arguments": '{"email":"jan@example.com"}',
      "gen_ai.tool.call.result": '{"name":"Jan"}',
    });
  });

  it("counts tokens per category and modality, without a tenant on metrics", async () => {
    const { metrics, buckets } = await runAgent();

    const sums: Record<string, number> = {};

    for (const { name, unit, value } of metrics) {
      if (unit === "{token}") {
        sums[name] = (sums[name] ?? 0) + value;
      }
    }

    expect(sums).toEqual({
      "gen_ai.client.inference.usage.input_tokens": 24,
      "gen_ai.client.inference.usage.output_tokens": 10,
      "gen_ai.client.inference.usage.cache_read.input_tokens": 8,
      "gen_ai.client.inference.usage.reasoning.output_tokens": 4,
      "gen_ai.client.inference.operation.input_tokens": 24,
      "gen_ai.client.inference.operation.output_tokens": 10,
    });
    expect(
      metrics.find(
        ({ name }) => name === "gen_ai.client.inference.usage.input_tokens",
      )!.attributes,
    ).toEqual({
      "gen_ai.operation.name": "chat",
      "gen_ai.provider.name": "openai",
      "gen_ai.request.model": "gpt-test",
      "gen_ai.response.model": "gpt-test-0101",
      "gen_ai.token.modality": "text",
    });
    expect(JSON.stringify(metrics)).not.toContain("o1");
    expect(buckets["gen_ai.client.inference.duration"]).toHaveLength(14);
    expect(buckets["gen_ai.invoke_agent.duration"]?.at(-1)).toBe(86_400);
  });

  it("marks a failed tool by its error type, without the message", async () => {
    const { spans, metrics } = await runAgent({}, () =>
      Promise.reject(new RangeError("jan@example.com is not known")),
    );

    const failed = spans.find(({ name }) => name === "execute_tool lookup")!;

    expect(failed.status).toBe(SpanStatusCode.ERROR);
    expect(failed.attributes["error.type"]).toBe("RangeError");
    expect(JSON.stringify(spans)).not.toContain("jan@example.com");
    expect(
      metrics.find(({ name }) => name === "gen_ai.execute_tool.duration")!
        .attributes["error.type"],
    ).toBe("RangeError");
  });

  it("ends every open span when the model call fails", async () => {
    const { tracer, meter, spans } = telemetryRecorder();

    await expect(
      generateText({
        model: new MockLanguageModelV4({
          doGenerate: () => Promise.reject(new TypeError("down")),
        }),
        prompt: "Hi",
        maxRetries: 0,
        telemetry: { integrations: [genAiTelemetry({ tracer, meter })] },
      }),
    ).rejects.toThrow("down");

    expect(spans).toHaveLength(1);
    expect(spans[0]).toMatchObject({
      ended: 1,
      status: SpanStatusCode.ERROR,
      attributes: { "error.type": "TypeError" },
    });
  });

  it("honors recordInputs and recordOutputs of a call", async () => {
    const { tracer, meter, spans } = telemetryRecorder();

    await generateText({
      model: agentModel(),
      prompt: SECRET,
      telemetry: {
        recordInputs: false,
        recordOutputs: false,
        integrations: [
          genAiTelemetry({ tracer, meter, captureContent: "full" }),
        ],
      },
    });

    expect(spans[0]!.name).toBe("chat gpt-test");
    expect(Object.keys(spans[0]!.attributes)).not.toContain(
      "gen_ai.input.messages",
    );
    expect(Object.keys(spans[0]!.attributes)).not.toContain(
      "gen_ai.output.messages",
    );
  });

  it("records the time to the first chunk of a stream", async () => {
    const { tracer, meter, spans, metrics } = telemetryRecorder();

    const result = streamText({
      model: new MockLanguageModelV4({
        doStream: {
          stream: simulateReadableStream({
            chunks: [
              { type: "stream-start", warnings: [] },
              { type: "text-start", id: "t" },
              { type: "text-delta", id: "t", delta: "Hi" },
              { type: "text-end", id: "t" },
              {
                type: "finish",
                finishReason: { unified: "stop", raw: "stop" },
                usage,
              },
            ],
          }),
        },
      }),
      prompt: "Hi",
      telemetry: { integrations: [genAiTelemetry({ tracer, meter })] },
    });

    await result.consumeStream();

    expect(spans[0]!.attributes["gen_ai.request.stream"]).toBe(true);
    expect(spans[0]!.ended).toBe(1);
    expect(metrics.map(({ name }) => name)).toContain(
      "gen_ai.client.inference.time_to_first_chunk",
    );
  });

  it("traces an embedding call with its tokens and dimensions", async () => {
    const { tracer, meter, spans, metrics } = telemetryRecorder();

    await embed({
      model: new MockEmbeddingModelV4({
        provider: "gateway",
        modelId: "openai/text-embedding-3-small",
        doEmbed: async () => ({
          embeddings: [[0.1, 0.2]],
          usage: { tokens: 7 },
          warnings: [],
        }),
      }),
      value: SECRET,
      telemetry: { integrations: [genAiTelemetry({ tracer, meter })] },
    });

    expect(spans).toMatchObject([
      {
        name: "embeddings openai/text-embedding-3-small",
        kind: SpanKind.CLIENT,
        ended: 1,
        attributes: {
          "gen_ai.operation.name": "embeddings",
          "gen_ai.provider.name": "openai",
          "gen_ai.usage.input_tokens": 7,
        },
      },
    ]);
    expect(metrics.map(({ name, value }) => [name, value > 0])).toEqual([
      ["gen_ai.client.embeddings.operation.input_tokens", true],
      ["gen_ai.client.embeddings.duration", true],
    ]);
  });

  it("marks an aborted run without calling it an error", () => {
    const { tracer, meter, spans } = telemetryRecorder();

    const telemetry = genAiTelemetry({
      tracer,
      meter,
      agent: () => ({ name: "support", version: "2" }),
    });

    telemetry.onStart({ callId: "x", operationId: "ai.streamText" });
    telemetry.onLanguageModelCallStart({
      callId: "x",
      provider: "anthropic.messages",
      modelId: "m",
      messages: [{ role: "user", content: [{ type: "image" }] }],
    });
    telemetry.onAbort({ callId: "x" });
    telemetry.onEnd({ callId: "x" });

    expect(spans.map(({ name, ended }) => [name, ended])).toEqual([
      ["invoke_agent support", 1],
      ["chat m", 1],
    ]);
    expect(spans[0]!.status).toBeUndefined();
    expect(spans[0]!.attributes).toMatchObject({
      "better_supabase.ai.aborted": true,
      "gen_ai.agent.version": "2",
    });
  });

  it("ignores end events it has no start for", () => {
    const { tracer, meter, spans } = telemetryRecorder();
    const telemetry = genAiTelemetry({ tracer, meter });

    telemetry.onEnd({ callId: "x" });
    telemetry.onError(new Error("no call id"));
    telemetry.onEmbedEnd({ callId: "x", embedCallId: "y" });
    telemetry.onToolExecutionEnd({
      callId: "x",
      toolCall: { toolCallId: "t", toolName: "lookup" },
    });
    telemetry.onLanguageModelCallEnd({
      callId: "x",
      provider: "p",
      modelId: "m",
      finishReason: "stop",
      usage: {},
    });

    expect(spans).toEqual([]);
  });
});

describe("genAiProviderName", () => {
  it.each([
    ["openai.responses", "gpt", "openai"],
    ["google.vertex.chat", "gemini", "gcp.vertex_ai"],
    ["google.generative-ai", "gemini", "gcp.gemini"],
    ["gateway", "google/gemini", "gcp.gen_ai"],
    ["gateway", "xai/grok", "x_ai"],
    ["gateway", "acme/model", "acme"],
    ["gateway", "model", "gateway"],
    ["mistral.chat", "large", "mistral"],
  ])("names %s %s %s", (provider, modelId, expected) => {
    expect(genAiProviderName(provider, modelId)).toBe(expected);
  });
});

describe("traceRetrieval", () => {
  const hits = [
    { chunkId: "d#0", content: "secret text", score: 0.9 },
    { chunkId: "d#1", content: "more text" },
  ];

  const client = {
    search: (_input: { organizationId: string; query: string; k?: number }) =>
      AsyncResult.ok(hits),
    other: () => "kept",
  };

  it("records the tenant, the limit and the number of results", async () => {
    const { tracer, meter, spans, metrics } = telemetryRecorder();
    const traced = traceRetrieval(client, { tracer, meter });

    await expect(
      traced
        .search({ organizationId: "o1", query: "secret query", k: 5 })
        .orThrow(),
    ).resolves.toEqual(hits);

    expect(traced.other()).toBe("kept");
    expect(spans).toEqual([
      {
        name: "retrieval",
        kind: SpanKind.INTERNAL,
        parent: undefined,
        events: [],
        ended: 1,
        attributes: {
          "better_supabase.tenant": "o1",
          "gen_ai.operation.name": "retrieval",
          "gen_ai.retrieval.top_k": 5,
          "better_supabase.retrieval.results": 2,
        },
      },
    ]);
    expect(metrics[0]!.name).toBe("gen_ai.retrieval.duration");
  });

  it("keeps the query and the document ids, never the text, when capture is on", async () => {
    const { tracer, meter, spans } = telemetryRecorder();
    await traceRetrieval(client, {
      tracer,
      meter,
      captureContent: "redacted",
    }).search({ organizationId: "o1", query: SECRET });

    const { attributes } = spans[0]!;

    expect(attributes["gen_ai.retrieval.query.text"]).toBe(
      "Mail [REDACTED:email] about the invoice",
    );
    expect(
      JSON.parse(String(attributes["gen_ai.retrieval.documents"])),
    ).toEqual([{ id: "d#0", score: 0.9 }, { id: "d#1" }]);
    expect(JSON.stringify(spans)).not.toContain("secret text");
  });

  it("marks a failed search by its error kind", async () => {
    const { tracer, meter, spans } = telemetryRecorder();

    const failing = {
      search: (_input: { query: string }) =>
        AsyncResult.err(dbError("forbidden", "no")),
    };

    const result = await traceRetrieval(failing, { tracer, meter }).search({
      query: "x",
    });

    expect(result.ok).toBe(false);
    expect(spans[0]).toMatchObject({
      ended: 1,
      status: SpanStatusCode.ERROR,
      attributes: { "error.type": "forbidden" },
    });
  });

  it("ends the span when search throws", () => {
    const { tracer, meter, spans } = telemetryRecorder();

    const broken = {
      search: (_input: { query: string }): Promise<unknown> => {
        throw new TypeError("broken");
      },
    };

    expect(() =>
      traceRetrieval(broken, { tracer, meter }).search({ query: "x" }),
    ).toThrow("broken");
    expect(spans[0]!.ended).toBe(1);
  });
});

describe("traceAgentRun", () => {
  it("wraps a run and passes its result and its error through", async () => {
    const { tracer, meter, spans, metrics } = telemetryRecorder();
    const traced = traceAgentRun({ tracer, meter });

    await expect(
      traced({ id: "a1", name: "support" }, () => Promise.resolve(1)),
    ).resolves.toBe(1);
    await expect(
      traced({ name: "support" }, () => Promise.reject(new TypeError("x"))),
    ).rejects.toThrow("x");

    expect(spans.map(({ ended }) => ended)).toEqual([1, 1]);
    expect(spans[1]!.attributes["error.type"]).toBe("TypeError");
    expect(metrics.map(({ attributes }) => attributes)).toEqual([
      {
        "gen_ai.operation.name": "invoke_agent",
        "gen_ai.agent.name": "support",
      },
      {
        "gen_ai.operation.name": "invoke_agent",
        "gen_ai.agent.name": "support",
        "error.type": "TypeError",
      },
    ]);
  });

  it("records no metrics when they are off", async () => {
    const { tracer, meter, metrics } = telemetryRecorder();

    await traceAgentRun({ tracer, meter, metrics: false })({}, () =>
      Promise.resolve(1),
    );

    expect(metrics).toEqual([]);
  });
});
