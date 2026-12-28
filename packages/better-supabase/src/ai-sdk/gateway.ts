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
import {
  TOKEN_USAGE_METERS,
  tokenUsageOf,
} from "../core/contracts/token-usage.ts";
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
  /** The gateway's generation id of the last step. */
  readonly generationId: string | undefined;
  /**
   * The gateway's generation id of every step, in order, for `costBackfill`
   * when the cost isn't known yet.
   */
  readonly generationIds: readonly string[];
  /**
   * The cost of every step together in millionths of a US dollar. `undefined`
   * while the gateway hasn't reported the cost of one of them.
   */
  readonly costMicroUsd: number | undefined;
}

/** One step of a generation, as far as the usage helpers read it. */
export interface UsageStep {
  /** Its `gateway` entry carries the step's generation id, cost and routing. */
  readonly providerMetadata?: unknown;
  readonly finishReason?: unknown;
  readonly response?: { readonly modelId?: unknown } | undefined;
  readonly model?: { readonly provider?: unknown } | undefined;
  /** The step's own token counts, added up when the source has no total. */
  readonly usage?: Partial<LanguageModelUsage> | undefined;
}

/** What `usageOf` reads: a `streamText` or `generateText` result, awaited. */
export interface UsageSource {
  /**
   * The usage of every step together. Without it, the steps' own usage is added
   * up, which is all a generation that failed half way has.
   */
  readonly usage?: Partial<LanguageModelUsage> | undefined;
  /**
   * Every step of the generation. Each step is one gateway generation with its
   * own id and cost, so the cost of a run is their sum. The last step says
   * which model answered and why it stopped.
   */
  readonly steps?: readonly UsageStep[] | undefined;
}

const count = (value: number | undefined): number =>
  typeof value === "number" && Number.isFinite(value) ? value : 0;

/**
 * A non-negative amount of US dollars, from the number or string a gateway
 * field holds.
 */
function dollars(value: unknown): number | undefined {
  const amount =
    typeof value === "number"
      ? value
      : typeof value === "string" && value.trim() !== ""
        ? Number(value)
        : Number.NaN;

  return Number.isFinite(amount) && amount >= 0 ? amount : undefined;
}

/** Parses a USD amount (`"0.00042"` or a number) into micro-USD. */
export function microUsd(value: unknown): number | undefined {
  const amount = dollars(value);

  return amount === undefined ? undefined : Math.round(amount * 1_000_000);
}

const label = (value: unknown): string | undefined =>
  typeof value === "string" && value !== "" ? value : undefined;

const gatewayOf = (step: UsageStep | undefined): Record<string, unknown> => {
  const metadata = step?.providerMetadata;

  return isRecord(metadata) && isRecord(metadata["gateway"])
    ? metadata["gateway"]
    : {};
};

/** What the gateway reported for the steps of a generation together. */
export interface StepCosts {
  /** The generation id of every step that has one, in order. */
  readonly generationIds: readonly string[];
  /**
   * The sum of the steps' costs, or `undefined` when no step has one or a step
   * with a generation id has none yet.
   */
  readonly costMicroUsd: number | undefined;
  /** The sum of the market costs the steps reported. */
  readonly marketCostMicroUsd: number | undefined;
  /** The `routing` entry of every step, in order. */
  readonly routings: readonly unknown[];
}

/**
 * Adds up what the gateway reported per step. A tool loop makes one gateway
 * generation per step, and each reports only its own cost.
 */
export function stepCosts(source: UsageSource): StepCosts {
  const generationIds: string[] = [];
  let cost: number | undefined;
  let marketCost: number | undefined;
  let pending = false;

  const steps = source.steps ?? [];

  for (const step of steps) {
    const gateway = gatewayOf(step);
    const generationId = label(gateway["generationId"]);
    const stepCost = dollars(gateway["cost"]);
    const stepMarketCost = dollars(gateway["marketCost"]);

    if (generationId !== undefined && !generationIds.includes(generationId)) {
      generationIds.push(generationId);
    }

    if (stepCost === undefined) {
      pending ||= generationId !== undefined;
    } else {
      cost = (cost ?? 0) + stepCost;
    }

    if (stepMarketCost !== undefined) {
      marketCost = (marketCost ?? 0) + stepMarketCost;
    }
  }

  return {
    generationIds,
    // The steps are added in dollars and rounded once, so many cheap steps
    // don't each round to zero.
    costMicroUsd: pending ? undefined : microUsd(cost),
    marketCostMicroUsd: microUsd(marketCost),
    routings: steps.map((step) => gatewayOf(step)["routing"]),
  };
}

/**
 * The provider, response model and finish reason of a finished generation: the
 * gateway's final provider when it routed the last step, else that step's model
 * provider.
 */
export function responseOf(
  source: UsageSource,
): Pick<AiUsage, "provider" | "responseModel" | "finishReason"> {
  const step = source.steps?.at(-1);
  const routing = gatewayOf(step)["routing"];

  return {
    provider:
      label(isRecord(routing) ? routing["finalProvider"] : undefined) ??
      label(step?.model?.provider),
    responseModel: label(step?.response?.modelId),
    finishReason: label(step?.finishReason),
  };
}

/** The token counts of `usages` together. */
function totalsOf(
  usages: readonly Partial<LanguageModelUsage>[],
): TokenUsage & Pick<AiUsage, "totalTokens"> {
  const total = {
    inputTokens: 0,
    outputTokens: 0,
    cacheReadTokens: 0,
    cacheWriteTokens: 0,
    reasoningTokens: 0,
    totalTokens: 0,
  };

  for (const usage of usages) {
    const tokens = tokenUsageOf(usage);

    total.inputTokens += tokens.inputTokens;
    total.outputTokens += tokens.outputTokens;
    total.cacheReadTokens += tokens.cacheReadTokens;
    total.cacheWriteTokens += tokens.cacheWriteTokens;
    total.reasoningTokens += tokens.reasoningTokens;
    total.totalTokens +=
      count(usage.totalTokens) || tokens.inputTokens + tokens.outputTokens;
  }

  return total;
}

/**
 * The usage of a generation, with the gateway's cost of every step together
 * when it has one.
 */
export function usageOf(source: UsageSource): AiUsage {
  const { generationIds, costMicroUsd } = stepCosts(source);

  return {
    ...(source.usage === undefined
      ? totalsOf((source.steps ?? []).map((step) => step.usage ?? {}))
      : totalsOf([source.usage])),
    ...responseOf(source),
    generationId: generationIds.at(-1),
    generationIds,
    costMicroUsd,
  };
}

/**
 * The `usage` object a run keeps (`ai_runs.usage`): the `TokenUsage` keys,
 * `totalTokens`, and `provider`, `responseModel`, `finishReason` and
 * `generationIds` (the generation of every step) when known. The SQL copies the
 * token and response keys to the typed columns of `ai_runs`.
 */
export function runUsage(
  usage: TokenUsage &
    Pick<AiUsage, "totalTokens"> &
    Partial<
      Pick<
        AiUsage,
        "provider" | "responseModel" | "finishReason" | "generationIds"
      >
    >,
): Readonly<Record<string, number | string | readonly string[]>> {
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
    ...(usage.generationIds === undefined || usage.generationIds.length === 0
      ? {}
      : { generationIds: usage.generationIds }),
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
 * The usage meters `usageEntries` writes. The token meters default to
 * `TOKEN_USAGE_METERS`.
 */
export interface AiUsageMeters {
  readonly input?: string;
  readonly output?: string;
  readonly cacheRead?: string;
  readonly cacheWrite?: string;
  readonly reasoning?: string;
  /** Micro-USD; left out unless named. */
  readonly cost?: string;
}

/**
 * The entries to pass to `usage.recordMany` for a generation: one per token
 * kind, and the cost when `meters.cost` names a meter. Meters with a zero
 * quantity are left out.
 */
export function usageEntries(
  usage: AiUsage,
  meters: AiUsageMeters = {},
): UsageEntry[] {
  const entries: UsageEntry[] = [
    {
      meter: meters.input ?? TOKEN_USAGE_METERS.inputTokens,
      quantity: usage.inputTokens,
    },
    {
      meter: meters.output ?? TOKEN_USAGE_METERS.outputTokens,
      quantity: usage.outputTokens,
    },
    {
      meter: meters.cacheRead ?? TOKEN_USAGE_METERS.cacheReadTokens,
      quantity: usage.cacheReadTokens,
    },
    {
      meter: meters.cacheWrite ?? TOKEN_USAGE_METERS.cacheWriteTokens,
      quantity: usage.cacheWriteTokens,
    },
    {
      meter: meters.reasoning ?? TOKEN_USAGE_METERS.reasoningTokens,
      quantity: usage.reasoningTokens,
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
  /** The gateway generation of every step of the run. */
  readonly generationIds: readonly string[];
  /** The run the summed cost is written to. Defaults to the run of the last id. */
  readonly runId?: string;
  /** With `usage` and `meter`, the cost is also recorded on the tenant's meter. */
  readonly organizationId?: string;
}

/** A generation the gateway can't answer for yet; the queue retries the job. */
export class GatewayCostPendingError extends Error {
  readonly generationId: string;

  constructor(generationId: string, cause?: unknown) {
    super(`The gateway has no cost for ${generationId} yet.`, { cause });
    this.name = "GatewayCostPendingError";
    this.generationId = generationId;
  }
}

const statusOf = (error: unknown): number | undefined =>
  isRecord(error) && typeof error["statusCode"] === "number"
    ? error["statusCode"]
    : undefined;

/** What `generationInfos` found. */
export interface GenerationInfos<T> {
  /** What the gateway knows, in the order of the ids. */
  readonly infos: readonly T[];
  /** The ids the gateway still had no cost for when the job gave up. */
  readonly missing: readonly string[];
}

/**
 * Looks up every generation of a run. The gateway ingests usage after the
 * response, so a lookup can answer 404, or a record without a cost, for a short
 * while: this throws `GatewayCostPendingError` so the queue retries the job.
 * Once the job is older than `giveUpAfterSeconds` it returns what is known and
 * lists the rest as `missing`.
 */
export async function generationInfos<T extends { readonly totalCost: number }>(
  gateway: { getGenerationInfo(params: { id: string }): PromiseLike<T> },
  generationIds: readonly string[],
  job: { readonly enqueuedAt: Temporal.Instant },
  giveUpAfterSeconds: number,
): Promise<GenerationInfos<T>> {
  const infos: T[] = [];
  const missing: string[] = [];

  const age = nowInstant().epochMilliseconds - job.enqueuedAt.epochMilliseconds;

  for (const id of generationIds) {
    let info: T | undefined;
    let cause: unknown;

    try {
      info = await gateway.getGenerationInfo({ id });
    } catch (error) {
      if (statusOf(error) !== 404) {
        throw error;
      }

      cause = error;
    }

    if (info !== undefined && microUsd(info.totalCost) !== undefined) {
      infos.push(info);
      continue;
    }

    if (age < giveUpAfterSeconds * 1000) {
      throw new GatewayCostPendingError(id, cause);
    }

    missing.push(id);
  }

  return { infos, missing };
}

const DEFAULT_GIVE_UP_SECONDS = 24 * 60 * 60;

export interface CostBackfillOptions {
  /** The chat block with a service transport. */
  readonly chats: Pick<AiChat, "runs">;
  readonly gateway: Pick<GatewayClient, "getGenerationInfo">;
  readonly usage?: Pick<Usage, "record">;
  /** The micro-USD meter, such as `ai.cost`. */
  readonly meter?: string;
  /**
   * How long after the job was enqueued a generation the gateway still has no
   * cost for is given up on. The job then writes the cost of the generations it
   * knows, or nothing when it knows none, and returns. Default 24 hours.
   */
  readonly giveUpAfterSeconds?: number;
  /** Called when the job gives up, with the generation ids it has no cost for. */
  readonly onGiveUp?: (generationIds: readonly string[]) => void;
}

/**
 * A job handler that looks up the cost of every generation of a run in the AI
 * Gateway and writes the sum to the run (`runs.setCost`). Enqueue it when
 * `usageOf` found no cost. It throws `GatewayCostPendingError` so the queue
 * retries while the gateway doesn't know a generation yet, and gives up after
 * `giveUpAfterSeconds`. It returns the cost it wrote, or `undefined` when it
 * wrote none.
 */
export function costBackfill(
  options: CostBackfillOptions,
): JobHandler<CostBackfillPayload> {
  const giveUpAfter = options.giveUpAfterSeconds ?? DEFAULT_GIVE_UP_SECONDS;

  return async (payload, job) => {
    const { infos, missing } = await generationInfos(
      options.gateway,
      payload.generationIds,
      job,
      giveUpAfter,
    );

    if (missing.length > 0) {
      options.onGiveUp?.(missing);
    }

    const generationId = payload.generationIds.at(-1);

    if (infos.length === 0 || generationId === undefined) {
      return;
    }

    let cost = 0;
    let inputTokens: number | undefined;
    let outputTokens: number | undefined;

    for (const info of infos) {
      cost += info.totalCost;

      if (info.promptTokens !== undefined) {
        inputTokens = (inputTokens ?? 0) + info.promptTokens;
      }

      if (info.completionTokens !== undefined) {
        outputTokens = (outputTokens ?? 0) + info.completionTokens;
      }
    }

    const costMicroUsd = microUsd(cost) ?? 0;

    await options.chats.runs
      .setCost({
        generationId,
        ...(payload.runId === undefined ? {} : { runId: payload.runId }),
        costMicroUsd,
        // The token counts of a lookup that misses a generation would lower the
        // run's totals, so they are written only when every one is known.
        usage:
          missing.length > 0
            ? { missingGenerationIds: missing }
            : {
                ...(inputTokens === undefined ? {} : { inputTokens }),
                ...(outputTokens === undefined ? {} : { outputTokens }),
              },
      })
      .orThrow();

    if (
      options.usage !== undefined &&
      options.meter !== undefined &&
      payload.organizationId !== undefined &&
      costMicroUsd > 0
    ) {
      await options.usage
        .record({
          organizationId: payload.organizationId,
          meter: options.meter,
          quantity: costMicroUsd,
          idempotencyKey: `ai-cost:${generationId}`,
          source: "ai:gateway",
        })
        .orThrow();
    }

    return costMicroUsd;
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
