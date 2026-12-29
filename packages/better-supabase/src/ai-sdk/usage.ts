import type { LanguageModelUsage } from "ai";

import type { AiRunRelease, AiRunStatus } from "../blocks/ai-chat/ai-chat.ts";
import type { UsageEntry } from "../blocks/usage/usage.ts";
import type { TokenUsage } from "../core/contracts/token-usage.ts";

import {
  TOKEN_USAGE_METERS,
  tokenUsageOf,
} from "../core/contracts/token-usage.ts";
import { isRecord } from "../core/guards.ts";

export {
  TOKEN_USAGE_ATTRIBUTES,
  TOKEN_USAGE_METERS,
  type TokenUsage,
  type TokenUsageSource,
  tokenUsageOf,
} from "../core/contracts/token-usage.ts";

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
  /**
   * `providerMetadata.gateway.marketCost` of every step together: the market
   * rate for the inference.
   */
  readonly marketCostMicroUsd: number | undefined;
  /**
   * Whether a tenant's own provider key served every step that says
   * (`credentialType` of the successful provider attempt): `false` as soon as
   * one step ran on the app's credentials, and `undefined` when no step has
   * routing metadata.
   */
  readonly byok: boolean | undefined;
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
interface StepCosts {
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
function stepCosts(source: UsageSource): StepCosts {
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
function responseOf(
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

/** The credential type of the provider attempt that succeeded, if recorded. */
function servedByByok(routing: unknown): boolean | undefined {
  if (!isRecord(routing) || !Array.isArray(routing["modelAttempts"])) {
    return undefined;
  }

  for (const model of routing["modelAttempts"]) {
    if (!isRecord(model) || !Array.isArray(model["providerAttempts"])) {
      continue;
    }

    for (const attempt of model["providerAttempts"]) {
      if (
        isRecord(attempt) &&
        attempt["success"] === true &&
        typeof attempt["credentialType"] === "string"
      ) {
        return attempt["credentialType"] === "byok";
      }
    }
  }

  return undefined;
}

/** Whether a tenant's own key served every step that records a credential. */
function allByok(routings: readonly unknown[]): boolean | undefined {
  let byok: boolean | undefined;

  for (const routing of routings) {
    const served = servedByByok(routing);

    if (served === false) {
      return false;
    }

    byok ??= served;
  }

  return byok;
}

/**
 * The usage of a finished generation: a `streamText` or `generateText` result,
 * awaited, or the steps a failed one finished. The cost and the market cost are
 * the sums over every step, and `byok` says whether a tenant's own key served
 * it.
 */
export function usageOf(source: UsageSource): AiUsage {
  const { generationIds, costMicroUsd, marketCostMicroUsd, routings } =
    stepCosts(source);

  return {
    ...(source.usage === undefined
      ? totalsOf((source.steps ?? []).map((step) => step.usage ?? {}))
      : totalsOf([source.usage])),
    ...responseOf(source),
    generationId: generationIds.at(-1),
    generationIds,
    costMicroUsd,
    marketCostMicroUsd,
    byok: allByok(routings),
  };
}

/**
 * The `usage` object a run keeps (`ai_runs.usage`): the `TokenUsage` keys,
 * `totalTokens`, and `provider`, `responseModel`, `finishReason`,
 * `generationIds` (the generation of every step), the market cost and whether a
 * tenant's own key served the call, when known. The SQL copies the token and
 * response keys to the typed columns of `ai_runs`.
 */
export function runUsage(
  usage: TokenUsage &
    Pick<AiUsage, "totalTokens"> &
    Partial<
      Pick<
        AiUsage,
        | "provider"
        | "responseModel"
        | "finishReason"
        | "generationIds"
        | "marketCostMicroUsd"
        | "byok"
      >
    >,
): Readonly<Record<string, number | string | boolean | readonly string[]>> {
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
    ...(usage.marketCostMicroUsd === undefined
      ? {}
      : { marketCostMicroUsd: usage.marketCostMicroUsd }),
    ...(usage.byok === undefined ? {} : { byok: usage.byok }),
  };
}

/** The part of a usage `runRelease` reads. */
export type RunUsage = Parameters<typeof runUsage>[0] &
  Partial<Pick<AiUsage, "generationId" | "costMicroUsd">>;

/** What `runs.release` stores for a generation that ended. */
export function runRelease(
  status: AiRunStatus,
  usage?: RunUsage,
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
 * The usage meters `usageEntries`, `costBackfill` and `meterTelemetry` write.
 * The token meters default to `TOKEN_USAGE_METERS`.
 */
export interface AiUsageMeters {
  /** Micro-USD of the gateway's cost. Default `ai.cost`. */
  readonly cost?: string;
  /** Micro-USD at the market rate. Default `ai.market_cost`. */
  readonly marketCost?: string;
  readonly input?: string;
  readonly output?: string;
  readonly cacheRead?: string;
  readonly cacheWrite?: string;
  readonly reasoning?: string;
}

/** The money meters `usageEntries` writes when `meters` names none. */
export const COST_METERS: {
  readonly cost: "ai.cost";
  readonly marketCost: "ai.market_cost";
} = { cost: "ai.cost", marketCost: "ai.market_cost" };

/**
 * The entries to pass to `usage.recordMany` for a generation: one per token
 * kind, the cost and the market cost. Meters with a zero quantity are left out.
 * Pass `countByok: false` (the default) to leave a call a tenant's own key
 * served out of the money meters, because the tenant pays that provider; tokens
 * are always recorded.
 */
export function usageEntries(
  usage: TokenUsage &
    Partial<Pick<AiUsage, "costMicroUsd" | "marketCostMicroUsd" | "byok">>,
  meters: AiUsageMeters = {},
  options: { readonly countByok?: boolean } = {},
): UsageEntry[] {
  const money = usage.byok !== true || options.countByok === true;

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

  if (money && usage.costMicroUsd !== undefined) {
    entries.push({
      meter: meters.cost ?? COST_METERS.cost,
      quantity: usage.costMicroUsd,
    });
  }

  if (money && usage.marketCostMicroUsd !== undefined) {
    entries.push({
      meter: meters.marketCost ?? COST_METERS.marketCost,
      quantity: usage.marketCostMicroUsd,
    });
  }

  return entries.filter((entry) => (entry.quantity ?? 0) > 0);
}
