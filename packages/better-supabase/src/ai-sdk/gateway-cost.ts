import type {
  AiChat,
  AiRunRelease,
  AiRunStatus,
} from "../blocks/ai-chat/ai-chat.ts";
import type { JobHandler } from "../blocks/queue/types.ts";
import type { Usage, UsageEntry } from "../blocks/usage/usage.ts";
import type { TokenUsage } from "../core/contracts/token-usage.ts";
import type { CostBackfillPayload, UsageSource } from "./gateway.ts";

import { isRecord } from "../core/block-helpers.ts";
import {
  TOKEN_USAGE_METERS,
  tokenUsageOf,
} from "../core/contracts/token-usage.ts";
import { dbError } from "../core/errors.ts";
import { AsyncResult, err, ok } from "../core/result.ts";
import {
  generationInfos,
  microUsd,
  responseOf,
  runUsage,
  stepCosts,
} from "./gateway.ts";

export {
  TOKEN_USAGE_ATTRIBUTES,
  TOKEN_USAGE_METERS,
  type TokenUsage,
  type TokenUsageSource,
  tokenUsageOf,
} from "../core/contracts/token-usage.ts";

const count = (value: number | undefined): number =>
  typeof value === "number" && Number.isFinite(value) && value > 0
    ? Math.round(value)
    : 0;

/**
 * What the AI Gateway reports for one generation, in the units the cost rows
 * keep: micro-USD for money and plain counts for tokens, in the `TokenUsage`
 * vocabulary of the OpenTelemetry `gen_ai.usage.*` attributes.
 */
export interface GatewayCost extends TokenUsage {
  /** The gateway's generation id (`gen_...`) of the last step. */
  readonly generationId: string | undefined;
  /**
   * The generation id of every step, in order, for `gatewayCostBackfill`. A
   * tool loop makes one gateway generation per step.
   */
  readonly generationIds: readonly string[];
  /**
   * `providerMetadata.gateway.cost` of every step together: inference plus the
   * tools the gateway ran. It leaves out other charges such as zero data
   * retention surcharges. `undefined` while one step has no cost yet.
   */
  readonly costMicroUsd: number | undefined;
  /**
   * `providerMetadata.gateway.marketCost` of every step together: the market
   * rate for the inference.
   */
  readonly marketCostMicroUsd: number | undefined;
  readonly totalTokens: number;
  /**
   * Whether a tenant's own provider key served every step that says
   * (`credentialType` of the successful provider attempt): `false` as soon as
   * one step ran on the app's credentials, and `undefined` when no step has
   * routing metadata.
   */
  readonly byok: boolean | undefined;
  /**
   * The provider that served the call (`routing.finalProvider`), as
   * `gen_ai.provider.name`.
   */
  readonly provider: string | undefined;
  /** The model that answered (`gen_ai.response.model`), when the step says. */
  readonly responseModel: string | undefined;
  /** Why the model stopped (`gen_ai.response.finish_reasons`). */
  readonly finishReason: string | undefined;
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
 * The cost and token detail of a finished generation: a `streamText` or
 * `generateText` result, awaited. The cost and the market cost are the sums
 * over every step. Unlike `usageOf` it also reads the market cost and whether
 * the call used a tenant's own key.
 */
export function gatewayCostOf(source: UsageSource): GatewayCost {
  const usage = source.usage ?? {};
  const tokens = tokenUsageOf(usage);
  const costs = stepCosts(source);

  return {
    generationId: costs.generationIds.at(-1),
    generationIds: costs.generationIds,
    costMicroUsd: costs.costMicroUsd,
    marketCostMicroUsd: costs.marketCostMicroUsd,
    ...tokens,
    totalTokens:
      count(usage.totalTokens) || tokens.inputTokens + tokens.outputTokens,
    byok: allByok(costs.routings),
    ...responseOf(source),
  };
}

/**
 * The `usage` object a run row keeps for a generation (`runs.release` and
 * `runs.setCost` merge it into `ai_runs.usage`): the keys `runRelease` writes
 * (the `TokenUsage` keys, `totalTokens`, `provider`, `responseModel` and
 * `finishReason`, which the SQL copies to typed columns, and `generationIds`),
 * plus the market cost and whether a tenant's own key served the call.
 */
export function costUsage(
  cost: GatewayCost,
): Readonly<Record<string, number | string | boolean | readonly string[]>> {
  return {
    ...runUsage(cost),
    ...(cost.marketCostMicroUsd === undefined
      ? {}
      : { marketCostMicroUsd: cost.marketCostMicroUsd }),
    ...(cost.byok === undefined ? {} : { byok: cost.byok }),
  };
}

/** What `runs.release` stores for a generation that ended, with the cost detail. */
export function gatewayRunRelease(
  status: AiRunStatus,
  cost?: GatewayCost,
  error?: string,
): AiRunRelease {
  return {
    status,
    ...(cost === undefined ? {} : { usage: costUsage(cost) }),
    ...(cost?.generationId === undefined
      ? {}
      : { generationId: cost.generationId }),
    ...(cost?.costMicroUsd === undefined
      ? {}
      : { costMicroUsd: cost.costMicroUsd }),
    ...(error === undefined ? {} : { error }),
  };
}

/**
 * The usage meters `gatewayCostEntries` and `meterTelemetry` write. The token
 * meters default to `TOKEN_USAGE_METERS`.
 */
export interface GatewayCostMeters {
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

/**
 * The entries to pass to `usage.recordMany` for a generation. Meters with a
 * zero quantity are left out. Pass `countByok: false` to leave a tenant's own
 * key out of the money meters (the tenant pays that provider, not the app);
 * tokens are always recorded.
 */
export function gatewayCostEntries(
  cost: GatewayCost,
  meters: GatewayCostMeters = {},
  options: { readonly countByok?: boolean } = {},
): UsageEntry[] {
  const money = cost.byok !== true || options.countByok === true;

  const entries: UsageEntry[] = [
    {
      meter: meters.input ?? TOKEN_USAGE_METERS.inputTokens,
      quantity: cost.inputTokens,
    },
    {
      meter: meters.output ?? TOKEN_USAGE_METERS.outputTokens,
      quantity: cost.outputTokens,
    },
    {
      meter: meters.cacheRead ?? TOKEN_USAGE_METERS.cacheReadTokens,
      quantity: cost.cacheReadTokens,
    },
    {
      meter: meters.cacheWrite ?? TOKEN_USAGE_METERS.cacheWriteTokens,
      quantity: cost.cacheWriteTokens,
    },
    {
      meter: meters.reasoning ?? TOKEN_USAGE_METERS.reasoningTokens,
      quantity: cost.reasoningTokens,
    },
  ];

  if (money && cost.costMicroUsd !== undefined) {
    entries.push({
      meter: meters.cost ?? "ai.cost",
      quantity: cost.costMicroUsd,
    });
  }

  if (money && cost.marketCostMicroUsd !== undefined) {
    entries.push({
      meter: meters.marketCost ?? "ai.market_cost",
      quantity: cost.marketCostMicroUsd,
    });
  }

  return entries.filter((entry) => (entry.quantity ?? 0) > 0);
}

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

/** The payload of a gateway cost backfill job. */
export type GatewayCostBackfillPayload = CostBackfillPayload;

/** What `gatewayCostBackfill` returns once it wrote the cost. */
export interface GatewayCostBackfilled {
  readonly generationIds: readonly string[];
  /** The cost of the generations the gateway knows, together. */
  readonly costMicroUsd: number;
  readonly marketCostMicroUsd: number | undefined;
  /** `true` when the job ran out of time with a generation still unknown. */
  readonly gaveUp: boolean;
  /** The generations the gateway had no cost for when the job gave up. */
  readonly missing: readonly string[];
}

export interface GatewayCostBackfillOptions {
  /** The chat block with a service transport. */
  readonly chats: Pick<AiChat, "runs">;
  readonly gateway: GenerationInfoClient;
  /**
   * The usage block with a service transport; with it the tenant's meters are
   * written.
   */
  readonly usage?: Pick<Usage, "recordMany">;
  readonly meters?: GatewayCostMeters;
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
export function gatewayCostBackfill(
  options: GatewayCostBackfillOptions,
): JobHandler<GatewayCostBackfillPayload> {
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
      } satisfies GatewayCostBackfilled;
    }

    const total = (pick: (info: GenerationInfo) => number | undefined) =>
      sum(infos.map(pick));

    const inputTokens = count(total((info) => info.promptTokens));
    const outputTokens = count(total((info) => info.completionTokens));
    const surcharge = total((info) => info.surchargeCost);
    const gatewayFee = total((info) => info.gatewayCost);

    const cost: GatewayCost = {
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
              ...costUsage(cost),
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
      const entries = gatewayCostEntries(cost, options.meters, {
        ...(options.countByok === undefined
          ? {}
          : { countByok: options.countByok }),
      }).filter(
        (entry) =>
          entry.meter === (options.meters?.cost ?? "ai.cost") ||
          entry.meter === (options.meters?.marketCost ?? "ai.market_cost"),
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
    } satisfies GatewayCostBackfilled;
  };
}

/** The credit balance of the gateway team, in micro-USD. */
export interface GatewayCredits {
  readonly balanceMicroUsd: number;
  readonly totalUsedMicroUsd: number;
}

/** The AI Gateway call the credits check makes (`gateway` from `ai`). */
export interface GatewayCreditsClient {
  getCredits(): PromiseLike<{
    readonly balance: string;
    readonly totalUsed: string;
  }>;
}

/**
 * The gateway team's credit balance. The balance belongs to the whole team, so
 * one organization's calls can't tell whose credits ran out: check it before a
 * call to fail early, and from a schedule to alert someone.
 */
export function gatewayCredits(
  gateway: GatewayCreditsClient,
): AsyncResult<GatewayCredits> {
  return new AsyncResult(
    (async () => {
      try {
        const credits = await gateway.getCredits();
        const balance = microUsd(credits.balance);
        const used = microUsd(credits.totalUsed);

        if (balance === undefined || used === undefined) {
          return err(
            dbError(
              "unexpected",
              "The gateway returned a credit balance that is not a number.",
            ),
          );
        }

        return ok({ balanceMicroUsd: balance, totalUsedMicroUsd: used });
      } catch (error) {
        return err(
          dbError(
            "network",
            error instanceof Error
              ? error.message
              : "The gateway credits lookup failed.",
          ),
        );
      }
    })(),
  );
}

export interface GatewayCreditsCheckOptions {
  readonly gateway: GatewayCreditsClient;
  /** Fail below this balance, in micro-USD. Default 0 (an empty balance). */
  readonly minimumMicroUsd?: number;
}

/**
 * Whether the gateway team has credits left: `ok` with the balance, or
 * `quota_exceeded` for the meter `gateway_credits` when the balance is at or
 * below `minimumMicroUsd`. Call it before a call that must not start without
 * credits; the lookup is one request, so cache it for a few seconds.
 */
export function checkGatewayCredits(
  options: GatewayCreditsCheckOptions,
): AsyncResult<GatewayCredits> {
  const minimum = options.minimumMicroUsd ?? 0;

  return gatewayCredits(options.gateway).andThen((credits) =>
    Promise.resolve(
      credits.balanceMicroUsd > minimum
        ? ok(credits)
        : err(
            dbError("quota_exceeded", "The AI Gateway credits are used up.", {
              meter: "gateway_credits",
              limit: minimum,
            }),
          ),
    ),
  );
}

/**
 * A job handler for a schedule: reads the balance and calls `onLow` when it is
 * at or below `minimumMicroUsd`. It returns the credits so the run shows them.
 */
export function creditsMonitor(
  options: GatewayCreditsCheckOptions & {
    readonly onLow: (credits: GatewayCredits) => unknown;
  },
): JobHandler<unknown> {
  return async () => {
    const credits = await gatewayCredits(options.gateway).orThrow();

    if (credits.balanceMicroUsd <= (options.minimumMicroUsd ?? 0)) {
      await options.onLow(credits);
    }

    return credits;
  };
}
