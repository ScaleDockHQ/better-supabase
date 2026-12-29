import { Temporal } from "temporal-polyfill";
import { describe, expect, it, vi } from "vitest";

import type { AiChat } from "../../src/blocks/ai-chat/index.ts";
import type { Usage, UsageStatus } from "../../src/blocks/usage/index.ts";

import {
  modelCatalogRefresh,
  modelInputOf,
  problem429,
  usageQuota,
} from "../../src/ai-sdk/gateway.ts";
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
