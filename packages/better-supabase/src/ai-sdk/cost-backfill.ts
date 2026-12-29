import type { AiChat } from "../blocks/ai-chat/ai-chat.ts";
import type { JobHandler } from "../blocks/queue/types.ts";
import type { Usage } from "../blocks/usage/usage.ts";
import type { AiUsage, AiUsageMeters } from "./usage.ts";

import { isRecord } from "../core/guards.ts";
import { nowInstant } from "../core/temporal.ts";
import { COST_METERS, microUsd, runUsage, usageEntries } from "./usage.ts";

const count = (value: number | undefined): number =>
  typeof value === "number" && Number.isFinite(value) && value > 0
    ? Math.round(value)
    : 0;

/** `GatewayGenerationInfo` as far as the backfill reads it. */
export interface GenerationInfo {
  readonly totalCost: number;
  readonly marketCost?: number;
  readonly surchargeCost?: number;
  readonly gatewayCost?: number;
  readonly isByok?: boolean;
  readonly providerName?: string;
  readonly promptTokens?: number;
  readonly completionTokens?: number;
  readonly reasoningTokens?: number;
  readonly cachedTokens?: number;
  readonly cacheCreationTokens?: number;
}

/** The AI Gateway call `gatewayCostBackfill` makes (`gateway` from `ai`). */
export interface GenerationInfoClient {
  getGenerationInfo(params: { id: string }): PromiseLike<GenerationInfo>;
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
interface GenerationInfos<T> {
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
async function generationInfos<T extends { readonly totalCost: number }>(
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

/** What `costBackfill` returns. */
export interface CostBackfilled {
  readonly generationIds: readonly string[];
  /** The cost of the generations the gateway knows, together. */
  readonly costMicroUsd: number;
  readonly marketCostMicroUsd: number | undefined;
  /** `true` when the job ran out of time with a generation still unknown. */
  readonly gaveUp: boolean;
  /** The generations the gateway had no cost for when the job gave up. */
  readonly missing: readonly string[];
}

export interface CostBackfillOptions {
  /** The chat block with a service transport. */
  readonly chats: Pick<AiChat, "runs">;
  readonly gateway: GenerationInfoClient;
  /**
   * The usage block with a service transport; with it the tenant's meters are
   * written.
   */
  readonly usage?: Pick<Usage, "recordMany">;
  readonly meters?: AiUsageMeters;
  /** Count a tenant's own key toward the money meters. Default `false`. */
  readonly countByok?: boolean;
  /**
   * How long after the job was enqueued a generation the gateway still doesn't
   * know is given up on (the job then returns instead of throwing). Default 24
   * hours.
   */
  readonly giveUpAfterSeconds?: number;
  /** Called when the job gives up, with the generation ids it has no cost for. */
  readonly onGiveUp?: (generationIds: readonly string[]) => void;
}

const sum = (values: readonly (number | undefined)[]): number | undefined => {
  let total: number | undefined;

  for (const value of values) {
    if (value !== undefined) {
      total = (total ?? 0) + value;
    }
  }

  return total;
};

/**
 * A job handler that looks up every generation of a run in the AI Gateway after
 * a call that had no cost in its response, and writes the summed cost, market
 * cost and cache and reasoning tokens to the run and, with `usage`, to the
 * tenant's meters (once per run, so a retry or an earlier write counts once).
 *
 * The gateway ingests usage after the response, so a lookup can answer 404 for
 * a short while: the handler throws `GatewayCostPendingError` and the queue
 * retries it. After `giveUpAfterSeconds` it returns with `gaveUp: true`, writes
 * the cost of the generations it knows (nothing when it knows none) and lists
 * the rest as `missing`, so a generation the gateway never recorded doesn't
 * retry forever.
 */
export function costBackfill(
  options: CostBackfillOptions,
): JobHandler<CostBackfillPayload> {
  const giveUpAfter = options.giveUpAfterSeconds ?? 24 * 60 * 60;

  return async (payload, job) => {
    const { infos, missing } = await generationInfos(
      options.gateway,
      payload.generationIds,
      job,
      giveUpAfter,
    );

    const gaveUp = missing.length > 0;

    if (gaveUp) {
      options.onGiveUp?.(missing);
    }

    const generationId = payload.generationIds.at(-1);

    if (infos.length === 0 || generationId === undefined) {
      return {
        generationIds: payload.generationIds,
        costMicroUsd: 0,
        marketCostMicroUsd: undefined,
        gaveUp,
        missing,
      } satisfies CostBackfilled;
    }

    const total = (pick: (info: GenerationInfo) => number | undefined) =>
      sum(infos.map(pick));

    const inputTokens = count(total((info) => info.promptTokens));
    const outputTokens = count(total((info) => info.completionTokens));
    const surcharge = total((info) => info.surchargeCost);
    const gatewayFee = total((info) => info.gatewayCost);

    const cost: AiUsage = {
      generationId,
      generationIds: payload.generationIds,
      costMicroUsd: microUsd(total((info) => info.totalCost)) ?? 0,
      marketCostMicroUsd: microUsd(total((info) => info.marketCost)),
      inputTokens,
      outputTokens,
      totalTokens: inputTokens + outputTokens,
      cacheReadTokens: count(total((info) => info.cachedTokens)),
      cacheWriteTokens: count(total((info) => info.cacheCreationTokens)),
      reasoningTokens: count(total((info) => info.reasoningTokens)),
      // The app paid for the run as soon as one generation used its credentials.
      byok: infos.some((info) => info.isByok === false)
        ? false
        : infos.some((info) => info.isByok === true)
          ? true
          : undefined,
      provider: infos.at(-1)?.providerName,
      responseModel: undefined,
      finishReason: undefined,
    };

    await options.chats.runs
      .setCost({
        generationId,
        ...(payload.runId === undefined ? {} : { runId: payload.runId }),
        costMicroUsd: cost.costMicroUsd ?? 0,
        // The token counts of a lookup that misses a generation would lower the
        // run's totals, so the usage is written only when every one is known.
        usage: gaveUp
          ? { missingGenerationIds: missing }
          : {
              ...runUsage(cost),
              ...(surcharge === undefined
                ? {}
                : { surchargeMicroUsd: microUsd(surcharge) ?? 0 }),
              ...(gatewayFee === undefined
                ? {}
                : { gatewayCostMicroUsd: microUsd(gatewayFee) ?? 0 }),
            },
      })
      .orThrow();

    if (options.usage !== undefined && payload.organizationId !== undefined) {
      const entries = usageEntries(cost, options.meters, {
        ...(options.countByok === undefined
          ? {}
          : { countByok: options.countByok }),
      }).filter(
        (entry) =>
          entry.meter === (options.meters?.cost ?? COST_METERS.cost) ||
          entry.meter ===
            (options.meters?.marketCost ?? COST_METERS.marketCost),
      );

      if (entries.length > 0) {
        await options.usage
          .recordMany({
            organizationId: payload.organizationId,
            entries,
            idempotencyKey: `ai-cost:${generationId}`,
            source: "ai:gateway",
          })
          .orThrow();
      }
    }

    return {
      generationIds: payload.generationIds,
      costMicroUsd: cost.costMicroUsd ?? 0,
      marketCostMicroUsd: cost.marketCostMicroUsd,
      gaveUp,
      missing,
    } satisfies CostBackfilled;
  };
}
