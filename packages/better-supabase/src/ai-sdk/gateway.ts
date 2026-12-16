import type { LanguageModelUsage } from "ai";

import type {
  AiChat,
  AiModelInput,
  AiRunRelease,
  AiRunStatus,
} from "../blocks/ai-chat/ai-chat.ts";
import type { JobHandler } from "../blocks/queue/types.ts";
import type { Usage, UsageEntry, UsageStatus } from "../blocks/usage/usage.ts";
import type { TokenUsage } from "../core/contracts/token-usage.ts";
import type { DbError } from "../core/errors.ts";
import type { ProblemResponseOptions } from "../core/problem.ts";

import { isRecord } from "../core/block-helpers.ts";
import { tokenUsageOf } from "../core/contracts/token-usage.ts";
import { dbError } from "../core/errors.ts";
import { problemResponse } from "../core/problem.ts";
import { nowInstant } from "../core/temporal.ts";

export {
  gatewayOptions,
  type GatewayContext,
  type GatewayOptions,
} from "./gateway-options.ts";

/**
 * Token counts (in the `TokenUsage` vocabulary of the OpenTelemetry
 * `gen_ai.usage.*` attributes), the response detail and the gateway's cost of
 * one generation.
 */
export interface AiUsage extends TokenUsage {
  readonly totalTokens: number;
  /** The provider that served the call (`gen_ai.provider.name`). */
  readonly provider: string | undefined;
  /** The model that answered (`gen_ai.response.model`). */
  readonly responseModel: string | undefined;
  /** Why the model stopped (`gen_ai.response.finish_reasons`). */
  readonly finishReason: string | undefined;
  /**
   * The gateway's generation id, for `costBackfill` when the cost isn't known
   * yet.
   */
  readonly generationId: string | undefined;
  /** The cost in millionths of a US dollar, when the gateway reported it. */
  readonly costMicroUsd: number | undefined;
}

/** What `usageOf` reads: a `streamText` or `generateText` result, awaited. */
export interface UsageSource {
  /** The usage of every step together (AI SDK 7). */
  readonly usage?: Partial<LanguageModelUsage> | undefined;
  /**
   * The last step: its `providerMetadata` carries the gateway's cost, its
   * `response.modelId` the model that answered and `finishReason` why it
   * stopped.
   */
  readonly finalStep?:
    | {
        readonly providerMetadata?: unknown;
        readonly finishReason?: unknown;
        readonly response?: { readonly modelId?: unknown } | undefined;
        readonly model?: { readonly provider?: unknown } | undefined;
      }
    | undefined;
  /** The older name of `usage`, read when `usage` is missing. */
  readonly totalUsage?: Partial<LanguageModelUsage> | undefined;
  /** The last step's metadata, read when `finalStep` is missing. */
  readonly providerMetadata?: unknown;
}

const count = (value: number | undefined): number =>
  typeof value === "number" && Number.isFinite(value) ? value : 0;

/** Parses a USD amount (`"0.00042"` or a number) into micro-USD. */
export function microUsd(value: unknown): number | undefined {
  const amount =
    typeof value === "number"
      ? value
      : typeof value === "string" && value.trim() !== ""
        ? Number(value)
        : Number.NaN;

  return Number.isFinite(amount) && amount >= 0
    ? Math.round(amount * 1_000_000)
    : undefined;
}

const label = (value: unknown): string | undefined =>
  typeof value === "string" && value !== "" ? value : undefined;

/**
 * The provider, response model and finish reason of a finished generation: the
 * gateway's final provider when it routed the call, else the step's model
 * provider.
 */
export function responseOf(
  source: UsageSource,
): Pick<AiUsage, "provider" | "responseModel" | "finishReason"> {
  const step = source.finalStep;
  const metadata = step?.providerMetadata ?? source.providerMetadata;

  const gateway =
    isRecord(metadata) && isRecord(metadata["gateway"])
      ? metadata["gateway"]
      : {};

  const routing = gateway["routing"];

  return {
    provider:
      label(isRecord(routing) ? routing["finalProvider"] : undefined) ??
      label(step?.model?.provider),
    responseModel: label(step?.response?.modelId),
    finishReason: label(step?.finishReason),
  };
}

/** The usage of a finished generation, with the gateway's cost when it has one. */
export function usageOf(source: UsageSource): AiUsage {
  const usage = source.usage ?? source.totalUsage ?? {};
  const tokens = tokenUsageOf(usage);

  const metadata =
    source.finalStep?.providerMetadata ?? source.providerMetadata;

  const gateway =
    isRecord(metadata) && isRecord(metadata["gateway"])
      ? metadata["gateway"]
      : {};

  const generationId = gateway["generationId"];

  return {
    ...tokens,
    totalTokens:
      count(usage.totalTokens) || tokens.inputTokens + tokens.outputTokens,
    ...responseOf(source),
    generationId: typeof generationId === "string" ? generationId : undefined,
    costMicroUsd: microUsd(gateway["cost"]),
  };
}

/**
 * The `usage` object a run keeps (`ai_runs.usage`): the `TokenUsage` keys,
 * `totalTokens`, and `provider`, `responseModel` and `finishReason` when known.
 * The SQL copies these keys to the typed columns of `ai_runs`.
 */
export function runUsage(
  usage: TokenUsage &
    Pick<AiUsage, "totalTokens"> &
    Partial<Pick<AiUsage, "provider" | "responseModel" | "finishReason">>,
): Readonly<Record<string, number | string>> {
  return {
    inputTokens: usage.inputTokens,
    outputTokens: usage.outputTokens,
    totalTokens: usage.totalTokens,
    cacheReadTokens: usage.cacheReadTokens,
    cacheWriteTokens: usage.cacheWriteTokens,
    reasoningTokens: usage.reasoningTokens,
    ...(usage.provider === undefined ? {} : { provider: usage.provider }),
    ...(usage.responseModel === undefined
      ? {}
      : { responseModel: usage.responseModel }),
    ...(usage.finishReason === undefined
      ? {}
      : { finishReason: usage.finishReason }),
  };
}

/** What `runs.release` stores for a generation that ended. */
export function runRelease(
  status: AiRunStatus,
  usage?: AiUsage,
  error?: string,
): AiRunRelease {
  return {
    status,
    ...(usage === undefined ? {} : { usage: runUsage(usage) }),
    ...(usage?.generationId === undefined
      ? {}
      : { generationId: usage.generationId }),
    ...(usage?.costMicroUsd === undefined
      ? {}
      : { costMicroUsd: usage.costMicroUsd }),
    ...(error === undefined ? {} : { error }),
  };
}

/**
 * The usage meters `usageEntries` writes, by default `ai.input_tokens` and
 * `ai.output_tokens`.
 */
export interface AiUsageMeters {
  readonly input?: string;
  readonly output?: string;
  /** Micro-USD; left out unless named. */
  readonly cost?: string;
}

/** The entries to pass to `usage.recordMany` for a generation. */
export function usageEntries(
  usage: AiUsage,
  meters: AiUsageMeters = {},
): UsageEntry[] {
  const entries: UsageEntry[] = [
    { meter: meters.input ?? "ai.input_tokens", quantity: usage.inputTokens },
    {
      meter: meters.output ?? "ai.output_tokens",
      quantity: usage.outputTokens,
    },
  ];

  if (meters.cost !== undefined && usage.costMicroUsd !== undefined) {
    entries.push({ meter: meters.cost, quantity: usage.costMicroUsd });
  }

  return entries.filter((entry) => (entry.quantity ?? 0) > 0);
}

/**
 * A refusal of the app's own limiter or billing service, for `problem429`. The
 * rate limit client's result fits too.
 */
export interface LimitDecision {
  /** Seconds until the caller may try again, rounded up to at least 1. */
  readonly retryAfter: number;
  /**
   * `rate_limited` (default) for too many requests, `quota_exceeded` for a
   * quota or allowance that is used up.
   */
  readonly kind?: "rate_limited" | "quota_exceeded";
  /** The problem's `detail`. Defaults to a sentence for the `kind`. */
  readonly detail?: string;
  /** The problem's `code`, in upper case with underscores: `CHAT_LIMIT`. */
  readonly code?: string;
  /** The policy for the `RateLimit` fields and `violated-policies`. */
  readonly policy?: string;
  /** How much the policy allows in `window` seconds. */
  readonly quota?: number;
  readonly window?: number;
}

const LIMIT_DETAIL = {
  rate_limited: "Too many requests.",
  quota_exceeded: "The quota is used up.",
} as const;

function limitError(decision: LimitDecision): DbError {
  const { kind = "rate_limited", detail, code, policy, quota } = decision;
  const { retryAfter, window } = decision;

  return dbError(kind, detail ?? LIMIT_DETAIL[kind], {
    retryAfter: Math.max(1, Math.ceil(retryAfter)),
    ...(code === undefined ? {} : { code }),
    ...(policy === undefined ? {} : { policy }),
    ...(quota === undefined ? {} : { quota }),
    ...(window === undefined ? {} : { window }),
  });
}

function isDbError(
  decision: DbError | UsageStatus | LimitDecision,
): decision is DbError {
  return "kind" in decision && "status" in decision;
}

/** What `problem429` adds to the response. */
export interface Problem429Options extends Pick<
  ProblemResponseOptions,
  "headers" | "format" | "instance"
> {
  /** Members added to the Problem Details body, after `format` ran. */
  readonly extra?: Readonly<Record<string, unknown>>;
}

function responseOptions(options: Problem429Options): ProblemResponseOptions {
  const { extra, format, ...rest } = options;

  if (extra === undefined) {
    return { ...rest, format };
  }

  return {
    ...rest,
    format: (problem, error) => ({
      ...(format ? format(problem, error) : problem),
      ...extra,
    }),
  };
}

/**
 * A 429 Problem Details response for a quota or rate limit: pass the
 * `quota_exceeded` or `rate_limited` error a block returned, the `UsageStatus`
 * of a meter with nothing left, or a `LimitDecision` of your own limiter. It
 * carries `Retry-After`.
 */
export function problem429(
  decision: DbError | UsageStatus | LimitDecision,
  now: Temporal.Instant = nowInstant(),
  options: Problem429Options = {},
): Response {
  if (isDbError(decision)) {
    return problemResponse(decision, responseOptions(options));
  }

  if (!("resetsAt" in decision)) {
    return problemResponse(limitError(decision), responseOptions(options));
  }

  const retryAfter = Math.max(
    1,
    Math.ceil(now.until(decision.resetsAt).total("seconds")),
  );

  return problemResponse(
    dbError("quota_exceeded", `The ${decision.meter} quota is used up.`, {
      meter: decision.meter,
      ...(decision.limit === undefined ? {} : { limit: decision.limit }),
      retryAfter,
    }),
    responseOptions(options),
  );
}

/**
 * The quota check `createAssistant` runs before a generation: the error when
 * `meter` has nothing left for the tenant, otherwise `undefined`.
 */
export function usageQuota(
  usage: Pick<Usage, "current">,
  meter: string,
): (organizationId: string) => Promise<DbError | undefined> {
  return async (organizationId) => {
    const status = await usage.current({ organizationId, meter });

    if (!status.ok) {
      return status.error;
    }

    const { remaining, limit } = status.data;

    if (remaining === undefined || remaining > 0) {
      return;
    }

    const retryAfter = Math.max(
      1,
      Math.ceil(nowInstant().until(status.data.resetsAt).total("seconds")),
    );

    return dbError("quota_exceeded", `The ${meter} quota is used up.`, {
      meter,
      ...(limit === undefined ? {} : { limit }),
      retryAfter,
    });
  };
}

/** The AI Gateway calls the job handlers make (`gateway` from `ai`). */
export interface GatewayClient {
  getGenerationInfo(params: {
    id: string;
  }): PromiseLike<{
    readonly totalCost: number;
    readonly model?: string;
    readonly promptTokens?: number;
    readonly completionTokens?: number;
  }>;
  getAvailableModels(): PromiseLike<{
    readonly models: readonly GatewayModelEntry[];
  }>;
}

/** One model of `gateway.getAvailableModels()`. */
export interface GatewayModelEntry {
  readonly id: string;
  readonly name: string;
  readonly description?: string | null;
  readonly pricing?: Readonly<Record<string, string | undefined>> | null;
  readonly modelType?: string | null;
}

/** The payload of a cost backfill job. */
export interface CostBackfillPayload {
  readonly generationId: string;
  /** With `usage` and `meter`, the cost is also recorded on the tenant's meter. */
  readonly organizationId?: string;
}

export interface CostBackfillOptions {
  /** The chat block with a service transport. */
  readonly chats: Pick<AiChat, "runs">;
  readonly gateway: Pick<GatewayClient, "getGenerationInfo">;
  readonly usage?: Pick<Usage, "record">;
  /** The micro-USD meter, such as `ai.cost`. */
  readonly meter?: string;
}

/**
 * A job handler that looks up a generation's cost in the AI Gateway and writes
 * it to the run (`runs.setCost`). Enqueue it when `usageOf` found no cost; it
 * throws so the queue retries while the gateway doesn't know it yet.
 */
export function costBackfill(
  options: CostBackfillOptions,
): JobHandler<CostBackfillPayload> {
  return async (payload) => {
    const info = await options.gateway.getGenerationInfo({
      id: payload.generationId,
    });

    const cost = microUsd(info.totalCost) ?? 0;
    await options.chats.runs
      .setCost({
        generationId: payload.generationId,
        costMicroUsd: cost,
        usage: {
          ...(info.promptTokens === undefined
            ? {}
            : { inputTokens: info.promptTokens }),
          ...(info.completionTokens === undefined
            ? {}
            : { outputTokens: info.completionTokens }),
        },
      })
      .orThrow();

    if (
      options.usage !== undefined &&
      options.meter !== undefined &&
      payload.organizationId !== undefined &&
      cost > 0
    ) {
      await options.usage
        .record({
          organizationId: payload.organizationId,
          meter: options.meter,
          quantity: cost,
          idempotencyKey: `ai-cost:${payload.generationId}`,
          source: "ai:gateway",
        })
        .orThrow();
    }

    return cost;
  };
}

export interface ModelCatalogRefreshOptions {
  /** The chat block with a service transport. */
  readonly chats: Pick<AiChat, "models">;
  readonly gateway: Pick<GatewayClient, "getAvailableModels">;
  /** Keeps a model; defaults to language models. */
  readonly filter?: (model: GatewayModelEntry) => boolean;
  /** Plans per model id, for models only some plans may use. */
  readonly plans?: (model: GatewayModelEntry) => readonly string[] | undefined;
  /** Deletes catalog rows the gateway no longer lists. Defaults to false. */
  readonly prune?: boolean;
}

const isLanguageModel = (model: GatewayModelEntry): boolean =>
  model.modelType === undefined ||
  model.modelType === null ||
  model.modelType === "language";

/** The catalog row for a gateway model. */
export function modelInputOf(
  model: GatewayModelEntry,
  plans?: readonly string[],
): AiModelInput {
  const pricing: Record<string, string> = {};

  for (const [key, value] of Object.entries(model.pricing ?? {})) {
    if (typeof value === "string") {
      pricing[key] = value;
    }
  }

  return {
    id: model.id,
    provider: model.id.split("/", 1)[0] ?? "gateway",
    name: model.name,
    pricing,
    capabilities: {
      ...(model.modelType ? { modelType: model.modelType } : {}),
      ...(model.description ? { description: model.description } : {}),
    },
    ...(plans === undefined ? {} : { plans }),
  };
}

/**
 * A job handler that copies the AI Gateway's model list into the chat block's
 * catalog (`models.upsert`); schedule it daily.
 */
export function modelCatalogRefresh(
  options: ModelCatalogRefreshOptions,
): JobHandler<unknown> {
  const keep = options.filter ?? isLanguageModel;

  return async () => {
    const { models } = await options.gateway.getAvailableModels();

    const rows = models
      .filter(keep)
      .map((model) => modelInputOf(model, options.plans?.(model)));

    return options.chats.models
      .upsert({ models: rows, prune: options.prune ?? false })
      .orThrow();
  };
}
