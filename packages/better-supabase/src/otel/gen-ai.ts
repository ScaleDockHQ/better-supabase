import type {
  Attributes,
  Context,
  Counter,
  Histogram,
  Meter,
  Span,
  SpanKind as SpanKindType,
  Tracer,
} from "@opentelemetry/api";

import {
  context,
  metrics,
  SpanKind,
  SpanStatusCode,
  trace,
} from "@opentelemetry/api";

import type { PiiKind } from "../blocks/ai-guardrails/heuristics.ts";
import type { TelemetryStart } from "../core/contracts/ai-telemetry.ts";
import type {
  TokenUsage,
  TokenUsageSource,
} from "../core/contracts/token-usage.ts";
import type { ContentCapture } from "./gen-ai-content.ts";

import { BLOCK_ATTRIBUTES } from "../core/block-events.ts";
import { isRecord } from "../core/block-helpers.ts";
import {
  boundedMap,
  gatewayTagOf,
  tenantOfEvent,
} from "../core/contracts/ai-telemetry.ts";
import {
  TOKEN_USAGE_ATTRIBUTES,
  tokenUsageOf,
} from "../core/contracts/token-usage.ts";
import { VERSION } from "../core/version.ts";
import {
  contentWriter,
  inputMessages,
  jsonContent,
  modalityOf,
  outputMessages,
  systemInstructions,
} from "./gen-ai-content.ts";
import { GEN_AI_SCHEMA_URL, INSTRUMENTATION_NAME } from "./instrumentation.ts";

/** The agent of a run, as the `gen_ai.agent.*` attributes name it. */
export interface TracedAgent {
  readonly id?: string;
  /**
   * The name in the span name and on the duration metric, so keep it to a small
   * set of values. Leave it out for agents users create themselves.
   */
  readonly name?: string;
  readonly version?: string;
}

/** What every GenAI tracer takes. */
export interface GenAiOptions {
  readonly tracer?: Tracer;
  readonly meter?: Meter;
  /** Set `false` to record spans only. */
  readonly metrics?: boolean;
  /** Extra attributes on every span, such as `{ "service.namespace": "crm" }`. */
  readonly attributes?: Attributes;
  /**
   * What spans keep of prompts, answers, tool calls and queries. Default `off`.
   * Content goes wherever traces go, with their retention and access.
   */
  readonly captureContent?: ContentCapture;
  /** The kinds `redacted` replaces. Default: every kind `scanPii` finds. */
  readonly redactKinds?: readonly PiiKind[];
}

export interface GenAiTelemetryOptions extends GenAiOptions {
  /**
   * The tenant on `better_supabase.tenant`. Default: the `org:` tag of
   * `gatewayOptions`, then `runtimeContext.organizationId`.
   */
  readonly tenant?: (event: TelemetryStart) => string | undefined;
  /**
   * The agent an operation runs, or `undefined` for a plain model call.
   * Default: the id in a `functionId` of `agent:<id>`, which
   * `createAgentRuntime` sets, and otherwise the `functionId` of a call that
   * has tools.
   */
  readonly agent?: (event: TelemetryStart) => TracedAgent | undefined;
  /**
   * The id on `gen_ai.conversation.id`. Default: the `chat:` tag of
   * `gatewayOptions`.
   */
  readonly conversation?: (event: TelemetryStart) => string | undefined;
}

interface CallEvent {
  readonly callId: string;
  /** `false` when the call set `telemetry: { recordInputs: false }`. */
  readonly recordInputs?: boolean | undefined;
  /** `false` when the call set `telemetry: { recordOutputs: false }`. */
  readonly recordOutputs?: boolean | undefined;
}

interface ModelEvent extends CallEvent {
  readonly provider: string;
  readonly modelId: string;
}

/** The `onLanguageModelCallStart` fields `genAiTelemetry` reads. */
export interface GenAiModelCallStart extends ModelEvent {
  readonly instructions?: unknown;
  readonly messages?: unknown;
  readonly maxOutputTokens?: number | undefined;
  readonly temperature?: number | undefined;
  readonly topP?: number | undefined;
  readonly topK?: number | undefined;
  readonly presencePenalty?: number | undefined;
  readonly frequencyPenalty?: number | undefined;
  readonly stopSequences?: readonly string[] | undefined;
  readonly seed?: number | undefined;
}

/** The `onLanguageModelCallEnd` fields `genAiTelemetry` reads. */
export interface GenAiModelCallEnd extends ModelEvent {
  readonly finishReason: string;
  readonly usage: TokenUsageSource;
  readonly content?: unknown;
  readonly responseId?: string | undefined;
  readonly request?: { readonly url?: string | undefined } | undefined;
  readonly performance?:
    | { readonly timeToFirstOutputMs?: number | undefined }
    | undefined;
}

/** The `onEmbedStart` fields `genAiTelemetry` reads. */
export interface GenAiEmbedStart extends ModelEvent {
  readonly embedCallId: string;
  readonly dimensions?: number | undefined;
}

/** The `onEmbedEnd` fields `genAiTelemetry` reads. */
export interface GenAiEmbedEnd extends CallEvent {
  readonly embedCallId: string;
  readonly usage?: { readonly tokens?: number | undefined } | undefined;
}

/** The tool execution fields `genAiTelemetry` reads. */
export interface GenAiToolEvent extends CallEvent {
  readonly toolCall: {
    readonly toolCallId: string;
    readonly toolName: string;
    readonly input?: unknown;
  };
  /** The output or error, on the end event. */
  readonly toolOutput?: unknown;
}

/**
 * An AI SDK telemetry integration: pass it to `registerTelemetry`. Its hooks
 * are typed by the fields they read, so this subpath does not need `ai`.
 */
export interface GenAiTelemetry {
  readonly onStart: (event: TelemetryStart) => void;
  readonly onLanguageModelCallStart: (event: GenAiModelCallStart) => void;
  readonly onLanguageModelCallEnd: (event: GenAiModelCallEnd) => void;
  readonly onEmbedStart: (event: GenAiEmbedStart) => void;
  readonly onEmbedEnd: (event: GenAiEmbedEnd) => void;
  readonly onToolExecutionStart: (event: GenAiToolEvent) => void;
  readonly onToolExecutionEnd: (event: GenAiToolEvent) => void;
  readonly onEnd: (event: { readonly callId: string }) => void;
  readonly onAbort: (event: { readonly callId: string }) => void;
  readonly onError: (event: unknown) => void;
  readonly executeLanguageModelCall: <T>(options: {
    readonly callId: string;
    readonly execute: () => PromiseLike<T>;
  }) => PromiseLike<T>;
  readonly executeTool: <T>(options: {
    readonly callId: string;
    readonly toolCallId: string;
    readonly execute: () => PromiseLike<T>;
  }) => PromiseLike<T>;
}

/** Seconds, for one model, embedding, tool or retrieval operation. */
const OPERATION_BUCKETS = [
  0.01, 0.02, 0.04, 0.08, 0.16, 0.32, 0.64, 1.28, 2.56, 5.12, 10.24, 20.48,
  40.96, 81.92,
];

const AGENT_DURATION = "gen_ai.invoke_agent.duration";

/** Seconds, for a whole agent run. */
const AGENT_BUCKETS = [
  0.1, 0.2, 0.4, 0.8, 1.6, 3.2, 6.4, 12.8, 25.6, 51.2, 102.4, 204.8, 409.6, 900,
  1800, 3600, 7200, 14_400, 43_200, 86_400,
];

const TOKEN_BUCKETS = [
  1, 4, 16, 64, 256, 1024, 4096, 16_384, 65_536, 262_144, 1_048_576, 4_194_304,
  16_777_216, 67_108_864,
];

/** The counter of each `TokenUsage` key. */
const USAGE_COUNTERS: { readonly [K in keyof TokenUsage]: string } = {
  inputTokens: "gen_ai.client.inference.usage.input_tokens",
  outputTokens: "gen_ai.client.inference.usage.output_tokens",
  cacheReadTokens: "gen_ai.client.inference.usage.cache_read.input_tokens",
  cacheWriteTokens: "gen_ai.client.inference.usage.cache_write.input_tokens",
  reasoningTokens: "gen_ai.client.inference.usage.reasoning.output_tokens",
};

const USAGE_KEYS = [
  "inputTokens",
  "outputTokens",
  "cacheReadTokens",
  "cacheWriteTokens",
  "reasoningTokens",
] as const satisfies readonly (keyof TokenUsage)[];

type Instruments = ReturnType<typeof instruments>;

/** Makes each instrument once, the first time it records. */
function instruments(meter: Meter | undefined) {
  const histograms = new Map<string, Histogram>();
  const counters = new Map<string, Counter>();

  const histogram = (
    name: string,
    unit: string,
    buckets: number[],
    value: number,
    attributes: Attributes,
  ): void => {
    if (meter === undefined) {
      return;
    }

    let instrument = histograms.get(name);

    if (instrument === undefined) {
      instrument = meter.createHistogram(name, {
        unit,
        advice: { explicitBucketBoundaries: buckets },
      });
      histograms.set(name, instrument);
    }

    instrument.record(value, attributes);
  };

  return {
    duration: (
      name: string,
      started: number,
      attributes: Attributes,
      buckets: number[],
    ): void => {
      histogram(
        name,
        "s",
        buckets,
        (performance.now() - started) / 1000,
        attributes,
      );
    },
    seconds: (name: string, value: number, attributes: Attributes): void => {
      histogram(name, "s", OPERATION_BUCKETS, value, attributes);
    },
    tokens: (name: string, value: number, attributes: Attributes): void => {
      if (value > 0) {
        histogram(name, "{token}", TOKEN_BUCKETS, value, attributes);
      }
    },
    count: (name: string, value: number, attributes: Attributes): void => {
      if (meter === undefined || value <= 0) {
        return;
      }

      let counter = counters.get(name);

      if (counter === undefined) {
        counter = meter.createCounter(name, { unit: "{token}" });
        counters.set(name, counter);
      }

      counter.add(value, attributes);
    },
  };
}

function signals(options: GenAiOptions) {
  const scope = { schemaUrl: GEN_AI_SCHEMA_URL };

  return {
    tracer:
      options.tracer ??
      trace.getTracerProvider().getTracer(INSTRUMENTATION_NAME, VERSION, scope),
    meters: instruments(
      options.metrics === false
        ? undefined
        : (options.meter ??
            metrics.getMeter(INSTRUMENTATION_NAME, VERSION, scope)),
    ),
    clean: contentWriter(options.captureContent ?? "off", options.redactKinds),
  };
}

/** Provider prefixes of the AI SDK and the AI Gateway, longest first. */
const PROVIDERS: readonly (readonly [prefix: string, name: string])[] = [
  ["google.vertex", "gcp.vertex_ai"],
  ["google-vertex", "gcp.vertex_ai"],
  ["google.generative-ai", "gcp.gemini"],
  ["vertex", "gcp.vertex_ai"],
  ["google", "gcp.gen_ai"],
  ["amazon-bedrock", "aws.bedrock"],
  ["bedrock", "aws.bedrock"],
  ["azure-openai", "azure.ai.openai"],
  ["azure", "azure.ai.openai"],
  ["anthropic", "anthropic"],
  ["openai", "openai"],
  ["mistral", "mistral"],
  ["moonshotai", "moonshot_ai"],
  ["cohere", "cohere"],
  ["groq", "groq"],
  ["deepseek", "deepseek"],
  ["perplexity", "perplexity"],
  ["ollama", "ollama"],
  ["xai", "x_ai"],
];

/**
 * `gen_ai.provider.name` for an AI SDK provider, such as `openai` for
 * `openai.responses`. A call through the AI Gateway names the provider in front
 * of its model id.
 */
export function genAiProviderName(provider: string, modelId: string): string {
  const slash = modelId.indexOf("/");

  const name = (
    provider.startsWith("gateway") && slash > 0
      ? modelId.slice(0, slash)
      : provider
  ).toLowerCase();

  const known = PROVIDERS.find(
    ([prefix]) =>
      name === prefix ||
      name.startsWith(`${prefix}.`) ||
      name.startsWith(`${prefix}-`),
  );

  return known?.[1] ?? name;
}

/** Without the keys that have no value. */
function defined(
  values: Readonly<Record<string, Attributes[string] | undefined>>,
): Attributes {
  return Object.fromEntries(
    Object.entries(values).filter(([, value]) => value !== undefined),
  );
}

function errorType(error: unknown): string {
  return error instanceof Error && error.name !== "" ? error.name : "_OTHER";
}

/** Error messages can quote the prompt, so only the type is recorded. */
function failSpan(span: Span, type: string): void {
  span.setAttribute("error.type", type);
  span.setStatus({ code: SpanStatusCode.ERROR });
}

function serverOf(url: string | undefined): Attributes {
  if (url === undefined || !URL.canParse(url)) {
    return {};
  }

  const { hostname, port, protocol } = new URL(url);

  return {
    "server.address": hostname,
    "server.port":
      port === "" ? (protocol === "http:" ? 80 : 443) : Number(port),
  };
}

/** A span that is open, with what its metric needs. */
interface OpenSpan {
  readonly span: Span;
  readonly context: Context;
  readonly started: number;
  readonly metric: Attributes;
}

interface OpenCall extends OpenSpan {
  readonly callId: string;
  readonly input: "text" | "unknown";
}

/** Records the duration on `name` and ends the span, as failed with `type`. */
function closeSpan(
  meters: Instruments,
  entry: OpenSpan,
  name: string,
  type?: string,
): void {
  if (type !== undefined) {
    failSpan(entry.span, type);
  }

  meters.duration(
    name,
    entry.started,
    type === undefined ? entry.metric : { ...entry.metric, "error.type": type },
    name === AGENT_DURATION ? AGENT_BUCKETS : OPERATION_BUCKETS,
  );
  entry.span.end();
}

/** One operation between `onStart` and its end. */
interface Operation {
  /** Where its spans nest: inside the agent span, when there is one. */
  readonly parent: Context;
  readonly shared: Attributes;
  readonly agent: OpenSpan | undefined;
  readonly agentName: string | undefined;
  readonly usage: { input: number; output: number };
}

function defaultAgent(event: TelemetryStart): TracedAgent | undefined {
  const { functionId, tools } = event;

  if (functionId?.startsWith("agent:") === true) {
    return { id: functionId.slice("agent:".length) };
  }

  const called = isRecord(tools) && Object.keys(tools).length > 0;

  return called ? { ...(functionId ? { name: functionId } : {}) } : undefined;
}

/**
 * Spans and metrics for every AI SDK call, with the OpenTelemetry GenAI
 * conventions of `SPEC_PINS.otelGenAi`: `chat <model>` and `embeddings <model>`
 * client spans, an `invoke_agent` span around an agent's steps, and an
 * `execute_tool <name>` span per tool call. Prompts, answers and tool arguments
 * stay out unless `captureContent` is set.
 *
 * ```ts
 * registerTelemetry(genAiTelemetry(), meterTelemetry({ usage }));
 * ```
 */
export function genAiTelemetry(
  options: GenAiTelemetryOptions = {},
): GenAiTelemetry {
  const { tracer, meters, clean } = signals(options);
  const tenantOf = options.tenant ?? tenantOfEvent;
  const agentOf = options.agent ?? defaultAgent;

  const conversationOf =
    options.conversation ??
    ((event: TelemetryStart) => gatewayTagOf(event, "chat:"));

  const operations = boundedMap<Operation>();
  const chats = boundedMap<OpenCall>();
  const embeds = boundedMap<OpenCall>();
  const tools = boundedMap<OpenCall>();

  const open = (
    callId: string,
    name: string,
    kind: SpanKindType,
    attributes: Attributes,
    metric: Attributes,
    input: "text" | "unknown" = "unknown",
  ): OpenCall => {
    const operation = operations.get(callId);
    const parent = operation?.parent ?? context.active();

    const span = tracer.startSpan(
      name,
      {
        kind,
        attributes: {
          ...options.attributes,
          ...operation?.shared,
          ...attributes,
          ...metric,
        },
      },
      parent,
    );

    return {
      callId,
      span,
      context: trace.setSpan(parent, span),
      started: performance.now(),
      metric,
      input,
    };
  };

  const close = (entry: OpenSpan, name: string, type?: string): void => {
    closeSpan(meters, entry, name, type);
  };

  /** Ends what an operation left open, then the operation itself. */
  const finish = (callId: string, type?: string): void => {
    const leftovers = [
      [chats, "gen_ai.client.inference.duration"],
      [embeds, "gen_ai.client.embeddings.duration"],
      [tools, "gen_ai.execute_tool.duration"],
    ] as const;

    for (const [map, metric] of leftovers) {
      for (const [key, entry] of map) {
        if (entry.callId === callId) {
          map.delete(key);
          close(entry, metric, type);
        }
      }
    }

    const operation = operations.get(callId);
    operations.delete(callId);

    if (operation?.agent === undefined) {
      return;
    }

    const { input, output } = operation.usage;
    operation.agent.span.setAttributes(
      defined({
        "gen_ai.usage.input_tokens": input > 0 ? input : undefined,
        "gen_ai.usage.output_tokens": output > 0 ? output : undefined,
      }),
    );
    close(operation.agent, AGENT_DURATION, type);
  };

  const toolKey = (callId: string, toolCallId: string): string =>
    `${callId}:${toolCallId}`;

  return {
    onStart: (event) => {
      const tenant = tenantOf(event);

      const shared = defined({
        [BLOCK_ATTRIBUTES.tenant]: tenant,
        "gen_ai.conversation.id": conversationOf(event),
        // `gen_ai.request.model` is the cheaper model the budget chose.
        "better_supabase.ai.downgraded_from": gatewayTagOf(
          event,
          "downgraded-from:",
        ),
      });

      const agent = agentOf(event);
      const active = context.active();

      if (agent === undefined) {
        operations.set(event.callId, {
          parent: active,
          shared,
          agent: undefined,
          agentName: undefined,
          usage: { input: 0, output: 0 },
        });

        return;
      }

      const opened = startAgent(tracer, active, agent, {
        ...options.attributes,
        ...shared,
        ...defined({ "gen_ai.request.model": event.modelId }),
      });

      operations.set(event.callId, {
        parent: opened.context,
        shared,
        agent: opened,
        agentName: agent.name,
        usage: { input: 0, output: 0 },
      });
    },

    onLanguageModelCallStart: (event) => {
      const contents = Array.isArray(event.messages)
        ? event.messages.map((message: unknown) =>
            isRecord(message) ? message["content"] : undefined,
          )
        : [undefined];

      const captured = clean !== undefined && event.recordInputs !== false;

      const entry = open(
        event.callId,
        `chat ${event.modelId}`,
        SpanKind.CLIENT,
        defined({
          "gen_ai.request.max_tokens": event.maxOutputTokens,
          "gen_ai.request.temperature": event.temperature,
          "gen_ai.request.top_p": event.topP,
          "gen_ai.request.top_k": event.topK,
          "gen_ai.request.presence_penalty": event.presencePenalty,
          "gen_ai.request.frequency_penalty": event.frequencyPenalty,
          "gen_ai.request.stop_sequences":
            event.stopSequences === undefined
              ? undefined
              : [...event.stopSequences],
          "gen_ai.request.seed": event.seed,
          "gen_ai.input.messages": captured
            ? inputMessages(event.messages, clean)
            : undefined,
          "gen_ai.system_instructions":
            captured && event.instructions !== undefined
              ? systemInstructions(event.instructions, clean)
              : undefined,
        }),
        {
          "gen_ai.operation.name": "chat",
          "gen_ai.provider.name": genAiProviderName(
            event.provider,
            event.modelId,
          ),
          "gen_ai.request.model": event.modelId,
        },
        modalityOf(contents),
      );

      chats.get(event.callId)?.span.end();
      chats.set(event.callId, entry);
    },

    onLanguageModelCallEnd: (event) => {
      const entry = chats.get(event.callId);

      if (entry === undefined) {
        return;
      }

      chats.delete(event.callId);

      const usage = tokenUsageOf(event.usage);
      const firstOutputMs = event.performance?.timeToFirstOutputMs;

      const metric: Attributes = {
        ...entry.metric,
        "gen_ai.response.model": event.modelId,
        ...serverOf(event.request?.url),
      };

      entry.span.setAttributes(
        defined({
          ...metric,
          "gen_ai.response.finish_reasons": [event.finishReason],
          "gen_ai.response.id": event.responseId,
          "gen_ai.request.stream":
            firstOutputMs === undefined ? undefined : true,
          "gen_ai.response.time_to_first_chunk":
            firstOutputMs === undefined ? undefined : firstOutputMs / 1000,
          "gen_ai.output.messages":
            clean === undefined || event.recordOutputs === false
              ? undefined
              : outputMessages(event.content, event.finishReason, clean),
        }),
      );

      for (const key of USAGE_KEYS) {
        if (usage[key] > 0) {
          entry.span.setAttribute(TOKEN_USAGE_ATTRIBUTES[key], usage[key]);
        }
      }

      const output = modalityOf([event.content]);

      for (const key of USAGE_KEYS) {
        meters.count(
          USAGE_COUNTERS[key],
          usage[key],
          key === "reasoningTokens"
            ? metric
            : {
                ...metric,
                "gen_ai.token.modality":
                  key === "outputTokens" ? output : entry.input,
              },
        );
      }

      meters.tokens(
        "gen_ai.client.inference.operation.input_tokens",
        usage.inputTokens,
        metric,
      );
      meters.tokens(
        "gen_ai.client.inference.operation.output_tokens",
        usage.outputTokens,
        metric,
      );

      if (firstOutputMs !== undefined) {
        meters.seconds(
          "gen_ai.client.inference.time_to_first_chunk",
          firstOutputMs / 1000,
          metric,
        );
      }

      const total = operations.get(event.callId)?.usage;

      if (total !== undefined) {
        total.input += usage.inputTokens;
        total.output += usage.outputTokens;
      }

      close(
        { ...entry, metric },
        "gen_ai.client.inference.duration",
        event.finishReason === "error" ? "_OTHER" : undefined,
      );
    },

    onEmbedStart: (event) => {
      embeds.set(
        event.embedCallId,
        open(
          event.callId,
          `embeddings ${event.modelId}`,
          SpanKind.CLIENT,
          defined({ "gen_ai.embeddings.dimension.count": event.dimensions }),
          {
            "gen_ai.operation.name": "embeddings",
            "gen_ai.provider.name": genAiProviderName(
              event.provider,
              event.modelId,
            ),
            "gen_ai.request.model": event.modelId,
          },
        ),
      );
    },

    onEmbedEnd: (event) => {
      const entry = embeds.get(event.embedCallId);

      if (entry === undefined) {
        return;
      }

      embeds.delete(event.embedCallId);

      const { inputTokens } = tokenUsageOf({
        inputTokens: event.usage?.tokens,
      });

      if (inputTokens > 0) {
        entry.span.setAttribute("gen_ai.usage.input_tokens", inputTokens);
      }

      meters.tokens(
        "gen_ai.client.embeddings.operation.input_tokens",
        inputTokens,
        entry.metric,
      );
      close(entry, "gen_ai.client.embeddings.duration");
    },

    onToolExecutionStart: (event) => {
      const { toolCallId, toolName, input } = event.toolCall;

      tools.set(
        toolKey(event.callId, toolCallId),
        open(
          event.callId,
          `execute_tool ${toolName}`,
          SpanKind.INTERNAL,
          defined({
            "gen_ai.tool.call.id": toolCallId,
            "gen_ai.agent.name": operations.get(event.callId)?.agentName,
            "gen_ai.tool.call.arguments":
              clean === undefined || event.recordInputs === false
                ? undefined
                : jsonContent(input, clean),
          }),
          {
            "gen_ai.operation.name": "execute_tool",
            "gen_ai.tool.name": toolName,
            "gen_ai.tool.type": "function",
          },
        ),
      );
    },

    onToolExecutionEnd: (event) => {
      const key = toolKey(event.callId, event.toolCall.toolCallId);
      const entry = tools.get(key);

      if (entry === undefined) {
        return;
      }

      tools.delete(key);

      const result = isRecord(event.toolOutput) ? event.toolOutput : {};

      if (result["type"] === "tool-error") {
        close(
          entry,
          "gen_ai.execute_tool.duration",
          errorType(result["error"]),
        );

        return;
      }

      if (clean !== undefined && event.recordOutputs !== false) {
        entry.span.setAttribute(
          "gen_ai.tool.call.result",
          jsonContent(result["output"], clean),
        );
      }

      close(entry, "gen_ai.execute_tool.duration");
    },

    onEnd: (event) => {
      finish(event.callId);
    },

    onAbort: (event) => {
      operations
        .get(event.callId)
        ?.agent?.span.setAttribute("better_supabase.ai.aborted", true);
      chats
        .get(event.callId)
        ?.span.setAttribute("better_supabase.ai.aborted", true);
      finish(event.callId);
    },

    onError: (event) => {
      if (!isRecord(event) || typeof event["callId"] !== "string") {
        return;
      }

      finish(event["callId"], errorType(event["error"]));
    },

    executeLanguageModelCall: ({ callId, execute }) =>
      context.with(chats.get(callId)?.context ?? context.active(), execute),

    executeTool: ({ callId, toolCallId, execute }) =>
      context.with(
        tools.get(toolKey(callId, toolCallId))?.context ?? context.active(),
        execute,
      ),
  };
}

function startAgent(
  tracer: Tracer,
  parent: Context,
  agent: TracedAgent,
  attributes: Attributes,
): OpenSpan {
  const metric = defined({
    "gen_ai.operation.name": "invoke_agent",
    "gen_ai.agent.name": agent.name,
  });

  const span = tracer.startSpan(
    agent.name === undefined ? "invoke_agent" : `invoke_agent ${agent.name}`,
    {
      kind: SpanKind.INTERNAL,
      attributes: {
        ...attributes,
        ...metric,
        ...defined({
          "gen_ai.agent.id": agent.id,
          "gen_ai.agent.version": agent.version,
        }),
      },
    },
    parent,
  );

  return {
    span,
    context: trace.setSpan(parent, span),
    started: performance.now(),
    metric,
  };
}

/**
 * Runs an agent in an `invoke_agent` span, for a runtime whose steps the AI SDK
 * does not report as one operation, such as a durable workflow or an agent of
 * another SDK. `genAiTelemetry` already does this for AI SDK agents. The model,
 * tool and database spans inside `run` nest under it.
 *
 * ```ts
 * const traceAgent = traceAgentRun();
 * await traceAgent({ id: agent.id, name: "support" }, () => runTurn(turn));
 * ```
 */
export function traceAgentRun(
  options: Omit<GenAiOptions, "captureContent" | "redactKinds"> = {},
): <T>(agent: TracedAgent, run: () => Promise<T>) => Promise<T> {
  const { tracer, meters } = signals(options);

  return async (agent, run) => {
    const entry = startAgent(
      tracer,
      context.active(),
      agent,
      options.attributes ?? {},
    );

    try {
      const result = await context.with(entry.context, run);
      closeSpan(meters, entry, AGENT_DURATION);

      return result;
    } catch (error) {
      closeSpan(meters, entry, AGENT_DURATION, errorType(error));

      throw error;
    }
  };
}

/** A client whose `search` `traceRetrieval` wraps, such as the knowledge block. */
export interface RetrievalClient {
  search(input: never): PromiseLike<unknown>;
}

/** The document ids and scores of a search result, without their text. */
function retrieved(hits: readonly unknown[]): string {
  return JSON.stringify(
    hits.flatMap((hit) => {
      if (!isRecord(hit)) {
        return [];
      }

      const id = hit["chunkId"] ?? hit["id"];
      const score = hit["score"];

      return typeof id === "string"
        ? [{ id, ...(typeof score === "number" ? { score } : {}) }]
        : [];
    }),
  );
}

/**
 * The same client with each `search` in a `retrieval` span that has the tenant,
 * the requested number of results and how many came back. The embedding call
 * and the database query inside it nest under the span. With `captureContent`
 * the span also keeps the query text, and the ids and scores of the results.
 *
 * ```ts
 * const search = searchTool(traceRetrieval(knowledge), organizationId, {
 *   audience: "internal",
 * });
 * ```
 */
export function traceRetrieval<C extends RetrievalClient>(
  client: C,
  options: GenAiOptions = {},
): C {
  const { tracer, meters, clean } = signals(options);
  const metric: Attributes = { "gen_ai.operation.name": "retrieval" };

  const search = (input: never): PromiseLike<unknown> => {
    const request: unknown = input;
    const values = isRecord(request) ? request : {};
    const { k, query, organizationId } = values;
    const text = isRecord(query) ? query["text"] : query;

    const span = tracer.startSpan("retrieval", {
      kind: SpanKind.INTERNAL,
      attributes: {
        ...options.attributes,
        ...metric,
        ...defined({
          [BLOCK_ATTRIBUTES.tenant]:
            typeof organizationId === "string" ? organizationId : undefined,
          "gen_ai.retrieval.top_k": typeof k === "number" ? k : undefined,
          "gen_ai.retrieval.query.text":
            clean !== undefined && typeof text === "string"
              ? String(clean(text))
              : undefined,
        }),
      },
    });

    const entry: OpenSpan = {
      span,
      context: trace.setSpan(context.active(), span),
      started: performance.now(),
      metric,
    };

    const end = (type?: string): void => {
      closeSpan(meters, entry, "gen_ai.retrieval.duration", type);
    };

    const settle = (result: unknown): void => {
      if (!isRecord(result) || result["ok"] !== true) {
        const error = isRecord(result) ? result["error"] : undefined;
        const kind = isRecord(error) ? error["kind"] : undefined;
        end(typeof kind === "string" ? kind : "_OTHER");

        return;
      }

      const hits = Array.isArray(result["data"]) ? result["data"] : [];
      span.setAttribute("better_supabase.retrieval.results", hits.length);

      if (clean !== undefined) {
        span.setAttribute("gen_ai.retrieval.documents", retrieved(hits));
      }

      end();
    };

    try {
      const found = context.with(entry.context, () => client.search(input));

      // The caller gets the block's own AsyncResult; this only listens to it.
      void Promise.resolve(found).then(settle, (error: unknown) => {
        end(errorType(error));
      });

      return found;
    } catch (error) {
      end(errorType(error));

      throw error;
    }
  };

  return { ...client, search };
}
