/**
 * The token counts of one model call, named after the OpenTelemetry GenAI
 * `gen_ai.usage.*` attributes. Every place that keeps tokens (the `ai_runs`
 * columns and `usage` object, the gateway cost helpers, the usage meters of
 * `gatewayCostEntries` and `meterTelemetry`) uses these keys.
 */
export interface TokenUsage {
  /** `gen_ai.usage.input_tokens`: every input token, cached ones included. */
  readonly inputTokens: number;
  /** `gen_ai.usage.output_tokens`: every output token, reasoning included. */
  readonly outputTokens: number;
  /** `gen_ai.usage.cache_read.input_tokens`: input read from the prompt cache. */
  readonly cacheReadTokens: number;
  /** `gen_ai.usage.cache_write.input_tokens`: input written to the cache. */
  readonly cacheWriteTokens: number;
  /** `gen_ai.usage.reasoning.output_tokens`: output spent on reasoning. */
  readonly reasoningTokens: number;
}

/** The OpenTelemetry attribute of each `TokenUsage` key. */
export const TOKEN_USAGE_ATTRIBUTES: {
  readonly [K in keyof TokenUsage]: string;
} = {
  inputTokens: "gen_ai.usage.input_tokens",
  outputTokens: "gen_ai.usage.output_tokens",
  cacheReadTokens: "gen_ai.usage.cache_read.input_tokens",
  cacheWriteTokens: "gen_ai.usage.cache_write.input_tokens",
  reasoningTokens: "gen_ai.usage.reasoning.output_tokens",
};

/** The usage meter each `TokenUsage` key is recorded on by default. */
export const TOKEN_USAGE_METERS: {
  readonly [K in keyof TokenUsage]: string;
} = {
  inputTokens: "ai.input_tokens",
  outputTokens: "ai.output_tokens",
  cacheReadTokens: "ai.cache_read_tokens",
  cacheWriteTokens: "ai.cache_write_tokens",
  reasoningTokens: "ai.reasoning_tokens",
};

/**
 * What `tokenUsageOf` reads: the AI SDK's `LanguageModelUsage` (AI SDK 7), or
 * an older usage object with `cachedInputTokens` and a flat `reasoningTokens`.
 */
export interface TokenUsageSource {
  readonly inputTokens?: number | undefined;
  readonly outputTokens?: number | undefined;
  readonly inputTokenDetails?:
    | {
        readonly cacheReadTokens?: number | undefined;
        readonly cacheWriteTokens?: number | undefined;
      }
    | undefined;
  readonly outputTokenDetails?:
    | { readonly reasoningTokens?: number | undefined }
    | undefined;
  readonly cachedInputTokens?: number | undefined;
  readonly reasoningTokens?: number | undefined;
}

const count = (value: number | undefined): number =>
  typeof value === "number" && Number.isFinite(value) && value > 0
    ? Math.round(value)
    : 0;

/**
 * The token counts of a model call in the `TokenUsage` vocabulary. A count that
 * is missing, negative or not a number is zero.
 */
export function tokenUsageOf(usage: TokenUsageSource | undefined): TokenUsage {
  return {
    inputTokens: count(usage?.inputTokens),
    outputTokens: count(usage?.outputTokens),
    cacheReadTokens: count(
      usage?.inputTokenDetails?.cacheReadTokens ?? usage?.cachedInputTokens,
    ),
    cacheWriteTokens: count(usage?.inputTokenDetails?.cacheWriteTokens),
    reasoningTokens: count(
      usage?.outputTokenDetails?.reasoningTokens ?? usage?.reasoningTokens,
    ),
  };
}
