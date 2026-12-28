import type { AiChat, AiModelInput } from "../blocks/ai-chat/ai-chat.ts";
import type { JobHandler } from "../blocks/queue/types.ts";
import type { Usage, UsageStatus } from "../blocks/usage/usage.ts";
import type { DbError } from "../core/errors.ts";
import type { ProblemResponseOptions } from "../core/problem.ts";
import type { GenerationInfoClient } from "./cost-backfill.ts";

import { dbError } from "../core/errors.ts";
import { problemResponse } from "../core/problem.ts";
import { nowInstant } from "../core/temporal.ts";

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
export interface GatewayClient extends GenerationInfoClient {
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
