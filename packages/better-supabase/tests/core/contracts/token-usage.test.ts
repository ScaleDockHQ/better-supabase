import { describe, expect, it } from "vitest";

import {
  TOKEN_USAGE_ATTRIBUTES,
  tokenUsageOf,
} from "../../../src/core/contracts/token-usage.ts";

describe("tokenUsageOf", () => {
  it("reads the AI SDK 7 usage", () => {
    expect(
      tokenUsageOf({
        inputTokens: 10,
        outputTokens: 4,
        inputTokenDetails: { cacheReadTokens: 6, cacheWriteTokens: 1 },
        outputTokenDetails: { reasoningTokens: 2 },
      }),
    ).toEqual({
      inputTokens: 10,
      outputTokens: 4,
      cacheReadTokens: 6,
      cacheWriteTokens: 1,
      reasoningTokens: 2,
    });
  });

  it("reads the older flat keys and turns bad counts into zero", () => {
    expect(
      tokenUsageOf({
        inputTokens: -3,
        outputTokens: Number.NaN,
        cachedInputTokens: 2.6,
        reasoningTokens: 1,
      }),
    ).toEqual({
      inputTokens: 0,
      outputTokens: 0,
      cacheReadTokens: 3,
      cacheWriteTokens: 0,
      reasoningTokens: 1,
    });
    expect(tokenUsageOf(undefined).inputTokens).toBe(0);
  });

  it("maps each key to its OpenTelemetry attribute", () => {
    expect(TOKEN_USAGE_ATTRIBUTES.cacheReadTokens).toBe(
      "gen_ai.usage.cache_read.input_tokens",
    );
    expect(TOKEN_USAGE_ATTRIBUTES.reasoningTokens).toBe(
      "gen_ai.usage.reasoning.output_tokens",
    );
  });
});
