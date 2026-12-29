import { describe, expect, it } from "vitest";

import {
  COST_METERS,
  runRelease,
  runUsage,
  usageEntries,
  usageOf,
} from "../../src/ai-sdk/usage.ts";

/**
 * The shape of a gateway response as the AI Gateway docs show it:
 * `providerMetadata.gateway` has `cost`, `marketCost`, `generationId` and
 * `routing`, and AI SDK 7 splits usage into input and output token details.
 */
const recorded = {
  usage: {
    inputTokens: 1200,
    outputTokens: 300,
    totalTokens: 1500,
    inputTokenDetails: {
      noCacheTokens: 200,
      cacheReadTokens: 900,
      cacheWriteTokens: 100,
    },
    outputTokenDetails: { textTokens: 180, reasoningTokens: 120 },
  },
  steps: [
    {
      providerMetadata: {
        gateway: {
          cost: "0.0045405",
          marketCost: "0.005",
          generationId: "gen_01ABC",
          routing: {
            finalProvider: "anthropic",
            modelAttempts: [
              {
                providerAttempts: [
                  {
                    provider: "anthropic",
                    credentialType: "system",
                    success: true,
                  },
                ],
              },
            ],
          },
        },
      },
    },
  ],
};

const routedWith = (credentialType: string) => ({
  modelAttempts: [{ providerAttempts: [{ credentialType, success: true }] }],
});

describe("usageOf", () => {
  it("reads cost, market cost, cache and reasoning tokens", () => {
    expect(usageOf(recorded)).toEqual({
      generationId: "gen_01ABC",
      generationIds: ["gen_01ABC"],
      costMicroUsd: 4541,
      marketCostMicroUsd: 5000,
      inputTokens: 1200,
      outputTokens: 300,
      totalTokens: 1500,
      cacheReadTokens: 900,
      cacheWriteTokens: 100,
      reasoningTokens: 120,
      byok: false,
      provider: "anthropic",
    });
  });

  it("flags a call a tenant's own key served", () => {
    const byok = usageOf({
      ...recorded,
      steps: [
        {
          providerMetadata: {
            gateway: {
              cost: "0.001",
              routing: {
                modelAttempts: [
                  {
                    providerAttempts: [
                      { credentialType: "system", success: false },
                      { credentialType: "byok", success: true },
                    ],
                  },
                ],
              },
            },
          },
        },
      ],
    });

    expect(byok.byok).toBe(true);
  });

  it("adds the cost and market cost of every step", () => {
    const cost = usageOf({
      usage: { inputTokens: 50, outputTokens: 10 },
      steps: [
        {
          providerMetadata: {
            gateway: {
              cost: "0.0010004",
              marketCost: "0.002",
              generationId: "gen_1",
              routing: routedWith("byok"),
            },
          },
        },
        {
          providerMetadata: {
            gateway: {
              cost: "0.0020004",
              marketCost: "0.003",
              generationId: "gen_2",
              routing: { ...routedWith("system"), finalProvider: "openai" },
            },
          },
        },
      ],
    });

    expect(cost).toMatchObject({
      // 0.0030008 USD, rounded once.
      costMicroUsd: 3001,
      marketCostMicroUsd: 5000,
      generationId: "gen_2",
      generationIds: ["gen_1", "gen_2"],
      provider: "openai",
      // One step ran on the app's credentials, so the money meters count.
      byok: false,
    });
    expect(runUsage(cost)).toMatchObject({
      generationIds: ["gen_1", "gen_2"],
      marketCostMicroUsd: 5000,
    });
  });

  it("leaves the cost unknown while a step has none", () => {
    const cost = usageOf({
      usage: { inputTokens: 5, outputTokens: 1 },
      steps: [
        {
          providerMetadata: {
            gateway: { cost: "0.001", generationId: "gen_1" },
          },
        },
        { providerMetadata: { gateway: { generationId: "gen_2" } } },
      ],
    });

    expect(cost.costMicroUsd).toBeUndefined();
    expect(cost.generationIds).toEqual(["gen_1", "gen_2"]);
  });

  it("copes with a response without gateway metadata", () => {
    const cost = usageOf({ usage: { inputTokens: 3, outputTokens: 4 } });

    expect(cost).toMatchObject({
      costMicroUsd: undefined,
      totalTokens: 7,
      byok: undefined,
    });
  });
});

describe("runUsage and runRelease", () => {
  it("keeps the extra token kinds on the run", () => {
    const cost = usageOf(recorded);

    expect(runUsage(cost)).toMatchObject({
      cacheReadTokens: 900,
      cacheWriteTokens: 100,
      reasoningTokens: 120,
      marketCostMicroUsd: 5000,
    });

    expect(runRelease("completed", cost)).toMatchObject({
      status: "completed",
      generationId: "gen_01ABC",
      costMicroUsd: 4541,
    });
  });
});

describe("usageEntries", () => {
  it("records money and every token kind, and skips zeros", () => {
    const entries = usageEntries(usageOf(recorded));

    expect(entries.map((entry) => entry.meter).toSorted()).toEqual([
      "ai.cache_read_tokens",
      "ai.cache_write_tokens",
      "ai.cost",
      "ai.input_tokens",
      "ai.market_cost",
      "ai.output_tokens",
      "ai.reasoning_tokens",
    ]);
  });

  it("leaves a tenant's own key out of the money meters by default", () => {
    const cost = { ...usageOf(recorded), byok: true };

    const meters = (countByok?: boolean): string[] =>
      usageEntries(cost, {}, countByok === undefined ? {} : { countByok }).map(
        (entry) => entry.meter,
      );

    expect(meters()).not.toContain("ai.cost");
    expect(meters(true)).toContain("ai.cost");
    expect(meters()).toContain("ai.input_tokens");
  });
});

describe("usage edges", () => {
  it("reads no byok flag from routing without a recorded success", () => {
    const routed = (routing: unknown) =>
      usageOf({
        usage: { inputTokens: 1, outputTokens: 1, totalTokens: 2 },
        steps: [{ providerMetadata: { gateway: { routing } } }],
      }).byok;

    expect(routed({})).toBeUndefined();
    expect(
      routed({
        modelAttempts: [
          "x",
          { providerAttempts: "x" },
          { providerAttempts: [{ success: true }, "x"] },
        ],
      }),
    ).toBeUndefined();
  });

  it("names the meters the caller picked", () => {
    const meters = usageEntries(usageOf(recorded), {
      input: "in",
      output: "out",
      cacheRead: "cr",
      cacheWrite: "cw",
      reasoning: "rs",
      cost: "usd",
      marketCost: "market",
    }).map((entry) => entry.meter);

    expect(meters.toSorted()).toEqual([
      "cr",
      "cw",
      "in",
      "market",
      "out",
      "rs",
      "usd",
    ]);
  });
});

const step = (gateway: Record<string, unknown>) => ({
  providerMetadata: { gateway },
});

describe("usageOf on steps", () => {
  it("adds the token counts of the steps when the generation has no total", () => {
    const one = {
      inputTokens: 10,
      outputTokens: 5,
      totalTokens: 15,
      inputTokenDetails: {
        noCacheTokens: 7,
        cacheReadTokens: 2,
        cacheWriteTokens: 1,
      },
      outputTokenDetails: { textTokens: 4, reasoningTokens: 1 },
    };

    expect(
      usageOf({
        steps: [
          { ...step({ cost: "0.001", generationId: "gen_1" }), usage: one },
          {
            ...step({ cost: "0.002", generationId: "gen_2" }),
            usage: { inputTokens: 3, outputTokens: 1 },
          },
          step({ generationId: undefined }),
        ],
      }),
    ).toMatchObject({
      inputTokens: 13,
      outputTokens: 6,
      totalTokens: 19,
      cacheReadTokens: 2,
      cacheWriteTokens: 1,
      reasoningTokens: 1,
      generationIds: ["gen_1", "gen_2"],
      costMicroUsd: 3000,
    });
  });

  it("reads the totals and the gateway cost", () => {
    expect(
      usageOf({
        usage: {
          inputTokens: 10,
          outputTokens: 5,
          totalTokens: 15,
          inputTokenDetails: {
            noCacheTokens: 8,
            cacheReadTokens: 2,
            cacheWriteTokens: undefined,
          },
          outputTokenDetails: { textTokens: 4, reasoningTokens: 1 },
        },
        steps: [step({ cost: "0.0004215", generationId: "gen_1" })],
      }),
    ).toEqual({
      inputTokens: 10,
      outputTokens: 5,
      totalTokens: 15,
      cacheReadTokens: 2,
      cacheWriteTokens: 0,
      reasoningTokens: 1,
      provider: undefined,
      responseModel: undefined,
      finishReason: undefined,
      generationId: "gen_1",
      generationIds: ["gen_1"],
      costMicroUsd: 422,
    });
  });

  it("adds the cost of every step and keeps every generation id", () => {
    const usage = usageOf({
      usage: { inputTokens: 30, outputTokens: 9 },
      steps: [
        step({ cost: "0.0010004", generationId: "gen_1" }),
        step({ cost: "0.0020004", generationId: "gen_2" }),
        {
          ...step({
            cost: 0.0030004,
            generationId: "gen_3",
            routing: { finalProvider: "anthropic" },
          }),
          finishReason: "stop",
          response: { modelId: "claude" },
        },
      ],
    });

    expect(usage).toMatchObject({
      // The sum is rounded once: 0.0060012 USD.
      costMicroUsd: 6001,
      generationId: "gen_3",
      generationIds: ["gen_1", "gen_2", "gen_3"],
      provider: "anthropic",
      responseModel: "claude",
      finishReason: "stop",
    });
  });

  it("leaves the cost unknown while one step has none", () => {
    const usage = usageOf({
      usage: { inputTokens: 3, outputTokens: 1 },
      steps: [
        step({ cost: "0.001", generationId: "gen_1" }),
        step({ generationId: "gen_2" }),
      ],
    });

    expect(usage.costMicroUsd).toBeUndefined();
    expect(usage.generationIds).toEqual(["gen_1", "gen_2"]);
  });

  it("reads zero without steps and drops a cost that is no amount", () => {
    expect(usageOf({})).toEqual({
      inputTokens: 0,
      outputTokens: 0,
      totalTokens: 0,
      cacheReadTokens: 0,
      cacheWriteTokens: 0,
      reasoningTokens: 0,
      provider: undefined,
      responseModel: undefined,
      finishReason: undefined,
      generationId: undefined,
      generationIds: [],
      costMicroUsd: undefined,
    });
    expect(
      usageOf({ steps: [step({ cost: "" })] }).costMicroUsd,
    ).toBeUndefined();
    expect(
      usageOf({ steps: [step({ cost: -1 })] }).costMicroUsd,
    ).toBeUndefined();
    expect(
      usageOf({
        usage: { inputTokens: 3, outputTokens: undefined },
        steps: [step({ cost: 0.5 })],
      }),
    ).toMatchObject({ totalTokens: 3, costMicroUsd: 500_000 });
  });

  it("keeps the generation ids in the run's usage", () => {
    const usage = usageOf({
      usage: { inputTokens: 1, outputTokens: 1 },
      steps: [
        step({ cost: 0.001, generationId: "gen_1" }),
        step({ cost: 0.001, generationId: "gen_2" }),
      ],
    });

    expect(runRelease("completed", usage)).toMatchObject({
      generationId: "gen_2",
      costMicroUsd: 2000,
      usage: { generationIds: ["gen_1", "gen_2"] },
    });
  });
});

describe("usageEntries without a cost", () => {
  it("names the meters, skips zero and records the cost by default", () => {
    const usage = usageOf({
      usage: { inputTokens: 4, outputTokens: 0 },
      steps: [step({ cost: 0.000002 })],
    });

    expect(usageEntries(usage)).toEqual([
      { meter: "ai.input_tokens", quantity: 4 },
      { meter: COST_METERS.cost, quantity: 2 },
    ]);
    expect(
      usageEntries(usage, { input: "in", output: "out", cost: "ai.cost" }),
    ).toEqual([
      { meter: "in", quantity: 4 },
      { meter: "ai.cost", quantity: 2 },
    ]);
  });

  it("writes cache read, cache write and reasoning rows", () => {
    const usage = usageOf({
      usage: {
        inputTokens: 100,
        outputTokens: 40,
        inputTokenDetails: {
          noCacheTokens: 20,
          cacheReadTokens: 70,
          cacheWriteTokens: 10,
        },
        outputTokenDetails: { textTokens: 25, reasoningTokens: 15 },
      },
    });

    expect(usageEntries(usage)).toEqual([
      { meter: "ai.input_tokens", quantity: 100 },
      { meter: "ai.output_tokens", quantity: 40 },
      { meter: "ai.cache_read_tokens", quantity: 70 },
      { meter: "ai.cache_write_tokens", quantity: 10 },
      { meter: "ai.reasoning_tokens", quantity: 15 },
    ]);
    expect(
      usageEntries(usage, {
        cacheRead: "cr",
        cacheWrite: "cw",
        reasoning: "rs",
      }).map((entry) => entry.meter),
    ).toEqual(["ai.input_tokens", "ai.output_tokens", "cr", "cw", "rs"]);
  });
});
