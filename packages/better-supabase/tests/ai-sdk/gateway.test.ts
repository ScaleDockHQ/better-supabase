import { Temporal } from "temporal-polyfill";
import { describe, expect, it, vi } from "vitest";

import type { AiChat } from "../../src/blocks/ai-chat/index.ts";
import type { Usage, UsageStatus } from "../../src/blocks/usage/index.ts";

import { runRelease } from "../../src/ai-sdk/gateway.ts";
import {
  costBackfill,
  GatewayCostPendingError,
  gatewayOptions,
  modelCatalogRefresh,
  modelInputOf,
  problem429,
  usageEntries,
  usageOf,
  usageQuota,
} from "../../src/ai-sdk/index.ts";
import { dbError } from "../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../src/core/result.ts";
import { provideTemporal } from "../../src/core/temporal.ts";

provideTemporal(Temporal);

const job = (enqueuedAt: Temporal.Instant = Temporal.Now.instant()): never =>
  ({
    id: 1,
    queue: "q",
    payload: undefined,
    attempts: 1,
    maxAttempts: 5,
    enqueuedAt,
  }) as never;

const signal = new AbortController().signal;

const status = (over: Partial<UsageStatus> = {}): UsageStatus => ({
  meter: "ai.tokens",
  used: 100,
  limit: 100,
  remaining: 0,
  unlimited: false,
  period: "month",
  startsAt: undefined,
  resetsAt: Temporal.Instant.from("2030-01-01T00:01:00Z"),
  ...over,
});

describe("gatewayOptions", () => {
  it("tags the tenant, the chat and the feature", () => {
    expect(
      gatewayOptions(
        { userId: "u", organizationId: "o", chatId: "c", feature: "chat" },
        // @ts-expect-error a non-string tag is dropped at runtime
        { order: ["anthropic"], tags: ["team:x", 1] },
      ),
    ).toEqual({
      gateway: {
        order: ["anthropic"],
        user: "u",
        tags: ["org:o", "chat:c", "feature:chat", "team:x"],
      },
    });
    expect(gatewayOptions({})).toEqual({ gateway: {} });
  });

  it("takes the user only from the caller and appends the app's tags", () => {
    expect(
      gatewayOptions(
        { userId: "u", organizationId: "o", tags: ["agent:a1"] },
        { user: "model-said", tags: ["team:x"] },
      ),
    ).toEqual({
      gateway: { user: "u", tags: ["org:o", "agent:a1", "team:x"] },
    });
    expect(gatewayOptions({}, { user: "model-said" })).toEqual({ gateway: {} });
  });
});

const step = (gateway: Record<string, unknown>) => ({
  providerMetadata: { gateway },
});

describe("usageOf", () => {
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

describe("usageEntries", () => {
  it("names the meters and skips zero", () => {
    const usage = usageOf({
      usage: { inputTokens: 4, outputTokens: 0 },
      steps: [step({ cost: 0.000002 })],
    });

    expect(usageEntries(usage)).toEqual([
      { meter: "ai.input_tokens", quantity: 4 },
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

describe("problem429", () => {
  it("answers a block error as is", async () => {
    const response = problem429(
      dbError("rate_limited", "slow down", { retryAfter: 7 }),
    );

    expect(response.status).toBe(429);
    expect(response.headers.get("retry-after")).toBe("7");
  });

  it("adds extra members to either kind of input", async () => {
    const fromError = problem429(
      dbError("rate_limited", "slow down", { retryAfter: 7 }),
      undefined,
      { extra: { plan: "free" }, headers: { "x-plan": "free" } },
    );

    expect(await fromError.json()).toMatchObject({
      kind: "rate_limited",
      plan: "free",
    });
    expect(fromError.headers.get("x-plan")).toBe("free");

    const fromStatus = problem429(
      status(),
      Temporal.Instant.from("2030-01-01T00:00:00Z"),
      {
        format: (problem) => ({ ...problem, title: "Out of tokens" }),
        extra: { upgradeUrl: "/billing" },
      },
    );

    expect(await fromStatus.json()).toMatchObject({
      title: "Out of tokens",
      upgradeUrl: "/billing",
      meter: "ai.tokens",
    });
  });

  it("takes the decision of another limiter", async () => {
    const plain = problem429({ retryAfter: 11.2 });

    expect(plain.status).toBe(429);
    expect(plain.headers.get("content-type")).toBe("application/problem+json");
    expect(plain.headers.get("retry-after")).toBe("12");
    expect(await plain.json()).toMatchObject({
      status: 429,
      kind: "rate_limited",
      detail: "Too many requests.",
      retryAfter: 12,
    });

    const full = problem429(
      {
        kind: "quota_exceeded",
        retryAfter: 0,
        detail: "The plan's messages are used up.",
        code: "PLAN_LIMIT",
        policy: "messages",
        quota: 100,
        window: 60,
      },
      undefined,
      { extra: { plan: "free" } },
    );

    expect(full.headers.get("retry-after")).toBe("1");
    expect(full.headers.get("ratelimit")).toBe('"messages";a=0;w=1');
    expect(full.headers.get("ratelimit-policy")).toBe('"messages";q=100;w=60');
    expect(await full.json()).toMatchObject({
      kind: "quota_exceeded",
      code: "PLAN_LIMIT",
      detail: "The plan's messages are used up.",
      "violated-policies": ["messages"],
      plan: "free",
    });

    const quota = problem429({ kind: "quota_exceeded", retryAfter: 1 });

    expect(await quota.json()).toMatchObject({
      detail: "The quota is used up.",
    });
  });

  it("builds a quota error from a usage status", async () => {
    const response = problem429(
      status(),
      Temporal.Instant.from("2030-01-01T00:00:00Z"),
    );

    expect(response.status).toBe(429);
    expect(response.headers.get("retry-after")).toBe("60");
    expect(await response.json()).toMatchObject({
      kind: "quota_exceeded",
      meter: "ai.tokens",
      limit: 100,
    });

    const unlimited = problem429(
      status({
        limit: undefined,
        resetsAt: Temporal.Instant.from("2000-01-01T00:00:00Z"),
      }),
    );

    expect(unlimited.headers.get("retry-after")).toBe("1");
  });
});

describe("usageQuota", () => {
  const usage = (
    result: ReturnType<Usage["current"]>,
  ): Pick<Usage, "current"> => ({ current: () => result });

  it("passes while units remain or without a quota", async () => {
    expect(
      await usageQuota(
        usage(AsyncResult.from(async () => ok(status({ remaining: 5 })))),
        "m",
      )("o"),
    ).toBeUndefined();
    expect(
      await usageQuota(
        usage(
          AsyncResult.from(async () => ok(status({ remaining: undefined }))),
        ),
        "m",
      )("o"),
    ).toBeUndefined();
  });

  it("returns quota_exceeded or the read error", async () => {
    const exceeded = await usageQuota(
      usage(
        AsyncResult.from(async () =>
          ok(status({ resetsAt: Temporal.Now.instant().add({ hours: 1 }) })),
        ),
      ),
      "ai.tokens",
    )("o");

    expect(exceeded).toMatchObject({
      kind: "quota_exceeded",
      meter: "ai.tokens",
      limit: 100,
    });

    const noLimit = await usageQuota(
      usage(AsyncResult.from(async () => ok(status({ limit: undefined })))),
      "m",
    )("o");

    expect(noLimit).not.toHaveProperty("limit");

    const failed = await usageQuota(
      usage(
        AsyncResult.from<UsageStatus>(async () =>
          err(dbError("network", "down")),
        ),
      ),
      "m",
    )("o");

    expect(failed).toMatchObject({ kind: "network" });
  });
});

describe("costBackfill", () => {
  const notFound = () =>
    Object.assign(new Error("not found"), { statusCode: 404 });

  const chatsWith = (setCost: unknown) =>
    ({ runs: { setCost } }) as unknown as Pick<AiChat, "runs">;

  it("writes the cost and records it on the meter", async () => {
    const setCost = vi.fn(() => AsyncResult.from(async () => ok(true)));

    const record = vi.fn(() =>
      AsyncResult.from(async () => ok({ recorded: true, today: 1, used: 1 })),
    );

    const handler = costBackfill({
      chats: chatsWith(setCost),
      gateway: {
        getGenerationInfo: async () => ({
          totalCost: 0.0012,
          promptTokens: 10,
          completionTokens: 4,
        }),
      },
      usage: { record },
      meter: "ai.cost",
    });

    expect(
      await handler(
        { generationIds: ["gen"], organizationId: "o" },
        job(),
        signal,
      ),
    ).toBe(1200);
    expect(setCost).toHaveBeenCalledWith({
      generationId: "gen",
      costMicroUsd: 1200,
      usage: { inputTokens: 10, outputTokens: 4 },
    });
    expect(record).toHaveBeenCalledWith({
      organizationId: "o",
      meter: "ai.cost",
      quantity: 1200,
      idempotencyKey: "ai-cost:gen",
      source: "ai:gateway",
    });
  });

  it("looks up every step's generation and writes the sum to the run", async () => {
    const setCost = vi.fn(() => AsyncResult.from(async () => ok(true)));

    const record = vi.fn(() =>
      AsyncResult.from(async () => ok({ recorded: true, today: 1, used: 1 })),
    );

    const costs: Record<string, number> = {
      gen_1: 0.001,
      gen_2: 0.002,
      gen_3: 0.003,
    };

    const getGenerationInfo = vi.fn(async ({ id }: { id: string }) => ({
      totalCost: costs[id] ?? Number.NaN,
      promptTokens: 10,
      completionTokens: 2,
    }));

    const handler = costBackfill({
      chats: chatsWith(setCost),
      gateway: { getGenerationInfo },
      usage: { record },
      meter: "ai.cost",
    });

    expect(
      await handler(
        {
          generationIds: ["gen_1", "gen_2", "gen_3"],
          runId: "run_1",
          organizationId: "o",
        },
        job(),
        signal,
      ),
    ).toBe(6000);
    expect(getGenerationInfo.mock.calls.map(([params]) => params.id)).toEqual([
      "gen_1",
      "gen_2",
      "gen_3",
    ]);
    expect(setCost).toHaveBeenCalledExactlyOnceWith({
      generationId: "gen_3",
      runId: "run_1",
      costMicroUsd: 6000,
      usage: { inputTokens: 30, outputTokens: 6 },
    });
    expect(record).toHaveBeenCalledExactlyOnceWith({
      organizationId: "o",
      meter: "ai.cost",
      quantity: 6000,
      idempotencyKey: "ai-cost:gen_3",
      source: "ai:gateway",
    });
  });

  it("skips the meter without one and throws on a failed write", async () => {
    const handler = costBackfill({
      chats: chatsWith(() =>
        AsyncResult.from(async () => err(dbError("not_found", "no run"))),
      ),
      gateway: { getGenerationInfo: async () => ({ totalCost: 0.1 }) },
    });

    await expect(
      handler({ generationIds: ["g"] }, job(), signal),
    ).rejects.toThrow("no run");
  });

  it("writes a cost of zero the gateway reported, without a meter row", async () => {
    const setCost = vi.fn(() => AsyncResult.from(async () => ok(true)));
    const record = vi.fn();

    const free = costBackfill({
      chats: chatsWith(setCost),
      gateway: { getGenerationInfo: async () => ({ totalCost: 0 }) },
      usage: { record },
      meter: "ai.cost",
    });

    expect(
      await free({ generationIds: ["g"], organizationId: "o" }, job(), signal),
    ).toBe(0);
    expect(setCost).toHaveBeenCalledWith(
      expect.objectContaining({ costMicroUsd: 0 }),
    );
    expect(record).not.toHaveBeenCalled();
  });

  it("retries while the gateway has no cost yet, and never writes zero for it", async () => {
    const setCost = vi.fn(() => AsyncResult.from(async () => ok(true)));

    const unknown = costBackfill({
      chats: chatsWith(setCost),
      gateway: {
        getGenerationInfo: async () => {
          throw notFound();
        },
      },
    });

    await expect(
      unknown({ generationIds: ["g"] }, job(), signal),
    ).rejects.toBeInstanceOf(GatewayCostPendingError);

    const costless = costBackfill({
      chats: chatsWith(setCost),
      gateway: { getGenerationInfo: async () => ({ totalCost: Number.NaN }) },
    });

    await expect(
      costless({ generationIds: ["g"] }, job(), signal),
    ).rejects.toBeInstanceOf(GatewayCostPendingError);

    expect(setCost).not.toHaveBeenCalled();
  });

  it("gives up after the limit and writes what it knows", async () => {
    const setCost = vi.fn(() => AsyncResult.from(async () => ok(true)));
    const onGiveUp = vi.fn();
    const old = Temporal.Now.instant().subtract({ hours: 2 });

    const none = costBackfill({
      chats: chatsWith(setCost),
      gateway: {
        getGenerationInfo: async () => {
          throw notFound();
        },
      },
      giveUpAfterSeconds: 3600,
      onGiveUp,
    });

    expect(
      await none({ generationIds: ["g"] }, job(old), signal),
    ).toBeUndefined();
    expect(setCost).not.toHaveBeenCalled();
    expect(onGiveUp).toHaveBeenCalledWith(["g"]);

    const some = costBackfill({
      chats: chatsWith(setCost),
      gateway: {
        getGenerationInfo: async ({ id }) => {
          if (id === "gen_2") {
            throw notFound();
          }

          return { totalCost: 0.001, promptTokens: 5, completionTokens: 1 };
        },
      },
      giveUpAfterSeconds: 3600,
    });

    expect(
      await some({ generationIds: ["gen_1", "gen_2"] }, job(old), signal),
    ).toBe(1000);
    expect(setCost).toHaveBeenCalledExactlyOnceWith({
      generationId: "gen_2",
      costMicroUsd: 1000,
      usage: { missingGenerationIds: ["gen_2"] },
    });
  });

  it("rethrows a gateway error that is no 404", async () => {
    const handler = costBackfill({
      chats: chatsWith(vi.fn()),
      gateway: {
        getGenerationInfo: async () => {
          throw Object.assign(new Error("boom"), { statusCode: 500 });
        },
      },
    });

    await expect(
      handler({ generationIds: ["g"] }, job(), signal),
    ).rejects.toThrow("boom");
  });
});

describe("modelCatalogRefresh", () => {
  it("upserts the language models", async () => {
    const upsert = vi.fn(() => AsyncResult.from(async () => ok(2)));

    const handler = modelCatalogRefresh({
      chats: { models: { upsert } } as unknown as Pick<AiChat, "models">,
      gateway: {
        getAvailableModels: async () => ({
          models: [
            {
              id: "openai/gpt-5",
              name: "GPT-5",
              description: "big",
              pricing: {
                input: "0.000001",
                output: "0.000002",
                cachedInputTokens: undefined,
              },
              modelType: "language",
            },
            { id: "local", name: "Local", pricing: null },
            { id: "openai/embed", name: "Embed", modelType: "embedding" },
          ],
        }),
      },
      plans: (model) => (model.id === "local" ? ["pro"] : undefined),
      prune: true,
    });

    expect(await handler(undefined, job(), signal)).toBe(2);
    expect(upsert).toHaveBeenCalledWith({
      models: [
        {
          id: "openai/gpt-5",
          provider: "openai",
          name: "GPT-5",
          pricing: { input: "0.000001", output: "0.000002" },
          capabilities: { modelType: "language", description: "big" },
        },
        {
          id: "local",
          provider: "local",
          name: "Local",
          pricing: {},
          capabilities: {},
          plans: ["pro"],
        },
      ],
      prune: true,
    });
  });

  it("maps one model", () => {
    expect(modelInputOf({ id: "a/b", name: "B" }, ["x"])).toMatchObject({
      provider: "a",
      plans: ["x"],
    });
  });
});
