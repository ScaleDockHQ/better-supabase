import type { TokenUsageSource } from "../core/contracts/token-usage.ts";

import { tokenUsageOf } from "../core/contracts/token-usage.ts";

/** One model call: a step of a result, or a whole result. */
export interface CacheStep {
  readonly usage?: TokenUsageSource | undefined;
}

export interface CacheReuseOptions {
  /**
   * The share of the previous call's cached prefix the next call has to read.
   * Default `1`: everything the previous call wrote or read.
   */
  readonly ratio?: number;
}

/**
 * Asserts that each model call reads the prompt cache the call before it
 * filled: step 2 reads at least what step 1 wrote plus what step 1 read. Pass
 * the steps of one result, or the results of two turns of one chat in order. It
 * throws with the step and both counts when a call misses, and when the first
 * call neither wrote nor read the cache, which means no marker applied or the
 * prefix is under the provider's minimum.
 */
export function expectCacheReuse(
  steps: readonly CacheStep[],
  options: CacheReuseOptions = {},
): void {
  const usages = steps.map((step) => tokenUsageOf(step.usage));
  const [first] = usages;

  if (first === undefined || usages.length < 2) {
    throw new Error("expectCacheReuse needs at least two model calls.");
  }

  if (first.cacheWriteTokens === 0 && first.cacheReadTokens === 0) {
    throw new Error(
      "The first model call wrote nothing to the prompt cache and read nothing from it. Check the cache markers and the provider's minimum prefix length.",
    );
  }

  const ratio = options.ratio ?? 1;

  for (const [index, usage] of usages.entries()) {
    const before = usages[index - 1];

    if (before === undefined) {
      continue;
    }

    const cached = before.cacheWriteTokens + before.cacheReadTokens;

    if (usage.cacheReadTokens < cached * ratio) {
      throw new Error(
        `Model call ${index + 1} read ${usage.cacheReadTokens} cached tokens, but call ${index} left ${cached} in the cache (${before.cacheWriteTokens} written, ${before.cacheReadTokens} read). Something before the new messages changed: the tools or their order, the system messages, or an earlier message.`,
      );
    }
  }
}

/** Where two prompts first differ. */
export interface PromptPrefixDifference {
  /** The index of the first entry that differs or is missing. */
  readonly index: number;
  readonly before: string | undefined;
  readonly after: string | undefined;
}

/**
 * Compares two prompts entry by entry as JSON text, the way a provider's prompt
 * cache does: `after` has to start with every entry of `before`, byte for byte,
 * with its keys in the same order. Returns the first difference, or `undefined`
 * when `before` is a prefix of `after`.
 */
export function promptPrefixDifference(
  before: readonly unknown[],
  after: readonly unknown[],
): PromptPrefixDifference | undefined {
  for (const [index, entry] of before.entries()) {
    const expected = JSON.stringify(entry);

    const actual =
      index < after.length ? JSON.stringify(after[index]) : undefined;

    if (expected !== actual) {
      return { index, before: expected, after: actual };
    }
  }

  return undefined;
}

/**
 * Asserts that the prompt of a later call starts with the prompt of an earlier
 * one, byte for byte. Pass the messages (or the tools, or the system messages)
 * of two calls of one chat. It throws with the first entry that differs.
 */
export function expectStablePromptPrefix(
  before: readonly unknown[],
  after: readonly unknown[],
): void {
  const difference = promptPrefixDifference(before, after);

  if (difference !== undefined) {
    throw new Error(
      `The prompt changed at entry ${difference.index}, so the prompt cache misses from there on.\nbefore: ${difference.before ?? "(missing)"}\nafter:  ${difference.after ?? "(missing)"}`,
    );
  }
}
