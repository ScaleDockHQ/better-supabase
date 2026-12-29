import {
  APICallError,
  InvalidPromptError,
  LoadAPIKeyError,
  NoSuchModelError,
  UnsupportedFunctionalityError,
} from "ai";
import { FatalError } from "workflow";

import type { Usage } from "../../blocks/usage/usage.ts";
import type { AiUsage, AiUsageMeters, UsageSource } from "../usage.ts";

import { usageEntries, usageOf } from "../usage.ts";

export interface MeterUsageOptions {
  /** The usage block with a service transport. Without it nothing is written. */
  readonly usage?: Pick<Usage, "recordMany">;
  /** The tenant the usage counts for. Without it nothing is written. */
  readonly organizationId?: string;
  /**
   * One key per model call, such as the workflow run id and the node id. The
   * Workflow SDK retries a step, and the key makes the retry count once.
   */
  readonly idempotencyKey: string;
  readonly meters?: AiUsageMeters;
  /** Count a tenant's own key toward the money meters. Default `false`. */
  readonly countByok?: boolean;
  /** What used it, kept in the usage history. Default `ai:workflow`. */
  readonly source?: string;
  /** Who the usage is recorded for. */
  readonly actor?: string;
}

export interface MeteredStepOptions<
  RESULT extends UsageSource,
> extends MeterUsageOptions {
  /** The model call: `() => generateText({ ... })`. */
  readonly run: () => PromiseLike<RESULT>;
  /**
   * Whether an error can never succeed on a retry. Default: a provider error
   * the SDK marks as not retryable, an unknown model, a missing key, an invalid
   * prompt or an unsupported feature.
   */
  readonly permanent?: (error: unknown) => boolean;
}

export interface MeteredStepResult<RESULT> {
  readonly result: RESULT;
  /** What the call used, as it was recorded. */
  readonly usage: AiUsage;
}

function permanentError(error: unknown): boolean {
  return (
    (APICallError.isInstance(error) && !error.isRetryable) ||
    NoSuchModelError.isInstance(error) ||
    LoadAPIKeyError.isInstance(error) ||
    InvalidPromptError.isInstance(error) ||
    UnsupportedFunctionalityError.isInstance(error)
  );
}

/**
 * Records a usage on the tenant's meters under the idempotency key, inside a
 * `"use step"` function. It is the write `meteredStep` does, for a usage that
 * exists already: what `streamTurn` returns for an agent that runs in the
 * workflow itself and has no chat to release, such as a workflow node. A pass
 * that failed still has the usage of the steps it finished. A failed write
 * throws, and the retried step records it under the same key.
 */
export async function meterUsage(
  usage: AiUsage | undefined,
  options: MeterUsageOptions,
): Promise<void> {
  if (
    usage === undefined ||
    options.usage === undefined ||
    options.organizationId === undefined
  ) {
    return;
  }

  const entries = usageEntries(usage, options.meters, {
    ...(options.countByok === undefined
      ? {}
      : { countByok: options.countByok }),
  }).filter((entry) => (entry.quantity ?? 0) > 0);

  if (entries.length > 0) {
    await options.usage
      .recordMany({
        organizationId: options.organizationId,
        entries,
        idempotencyKey: options.idempotencyKey,
        source: options.source ?? "ai:workflow",
        ...(options.actor === undefined ? {} : { actor: options.actor }),
      })
      .orThrow();
  }
}

/**
 * One model call inside a `"use step"` function, metered. It runs the call,
 * records its tokens and cost on the tenant's meters under the idempotency key,
 * and throws a `FatalError` for an error a retry can't fix, so the Workflow SDK
 * stops retrying the step. A failed write of the usage throws, and the retried
 * step records it under the same key.
 */
export async function meteredStep<RESULT extends UsageSource>(
  options: MeteredStepOptions<RESULT>,
): Promise<MeteredStepResult<RESULT>> {
  let result: RESULT;

  try {
    result = await options.run();
  } catch (cause) {
    if ((options.permanent ?? permanentError)(cause)) {
      throw new FatalError(
        cause instanceof Error ? cause.message : String(cause),
      );
    }

    throw cause;
  }

  const usage = usageOf(result);

  await meterUsage(usage, options);

  return { result, usage };
}
