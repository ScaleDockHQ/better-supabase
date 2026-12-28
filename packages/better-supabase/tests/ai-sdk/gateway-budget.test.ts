import { Temporal } from "temporal-polyfill";
import { describe, expect, it, vi } from "vitest";

import type {
  GatewayBudgetTier,
  GatewayOptions,
} from "../../src/ai-sdk/index.ts";
import type { Usage, UsageStatus } from "../../src/blocks/usage/index.ts";

import {
  createGatewayBudget,
  gatewayOptions,
  usageOf,
} from "../../src/ai-sdk/index.ts";
import { AsyncResult, ok } from "../../src/core/result.ts";
import { provideTemporal } from "../../src/core/temporal.ts";

provideTemporal(Temporal);

const status = (over: Partial<UsageStatus> = {}): UsageStatus => ({
  meter: "ai.cost",
  used: 400,
  limit: 1000,
  remaining: 600,
  unlimited: false,
  period: "month",
  startsAt: undefined,
  resetsAt: Temporal.Now.instant().add({ minutes: 1 }),
  ...over,
});

const setup = (current: UsageStatus, tiers?: readonly GatewayBudgetTier[]) => {
  const recordMany = vi.fn(
    () =>
      new AsyncResult(
        Promise.resolve(ok({ recorded: true, today: {}, used: {} })),
      ),
  );

  const usage = {
    current: () => new AsyncResult(Promise.resolve(ok(current))),
    recordMany,
  } as unknown as Pick<Usage, "current" | "recordMany">;

  return {
    budget: createGatewayBudget({
      usage,
      ...(tiers === undefined ? {} : { tiers }),
    }),
    recordMany,
  };
};

const cost = (byok = false) => ({
  ...usageOf({
    usage: { inputTokens: 10, outputTokens: 5 },
    steps: [
      {
        providerMetadata: {
          gateway: { cost: "0.0005", generationId: "gen_9" },
        },
      },
    ],
  }),
  byok,
});

describe("createGatewayBudget", () => {
  it("lets a call through while budget is left", async () => {
    const { budget } = setup(status());
    const checked = await budget.check({ organizationId: "o" });

    expect(checked.data).toMatchObject({
      usedMicroUsd: 400,
      limitMicroUsd: 1000,
      remainingMicroUsd: 600,
    });
  });

  it("refuses with quota_exceeded and a retryAfter when it is used up", async () => {
    const { budget } = setup(status({ used: 1000, remaining: 0 }));
    const checked = await budget.check({ organizationId: "o" });

    expect(checked.error).toMatchObject({
      kind: "quota_exceeded",
      meter: "ai.cost",
      limit: 1000,
    });

    expect(
      checked.error?.kind === "quota_exceeded" && checked.error.retryAfter,
    ).toBeGreaterThan(0);
  });

  it("refuses when less than the estimate is left", async () => {
    const { budget } = setup(status());

    expect(
      (await budget.check({ organizationId: "o", estimateMicroUsd: 700 })).ok,
    ).toBe(false);
    expect(
      (await budget.check({ organizationId: "o", estimateMicroUsd: 600 })).ok,
    ).toBe(true);
  });

  it("has no limit without a quota", async () => {
    const { budget } = setup(
      status({ limit: undefined, remaining: undefined, unlimited: true }),
    );

    const checked = await budget.check({
      organizationId: "o",
      estimateMicroUsd: 9e9,
    });

    expect(checked.ok).toBe(true);
  });

  it("settles the cost once per generation", async () => {
    const { budget, recordMany } = setup(status());
    const settled = await budget.settle({ organizationId: "o", cost: cost() });

    expect(settled.data).toEqual({ recorded: true, pending: false });

    expect(recordMany).toHaveBeenCalledWith({
      organizationId: "o",
      entries: [{ meter: "ai.cost", quantity: 500 }],
      idempotencyKey: "ai-cost:gen_9",
      source: "ai:gateway",
    });
  });

  it("does not count a tenant's own key", async () => {
    const { budget, recordMany } = setup(status());

    const settled = await budget.settle({
      organizationId: "o",
      cost: cost(true),
    });

    expect(settled.data).toEqual({ recorded: false, pending: false });
    expect(recordMany).not.toHaveBeenCalled();
  });

  it("reports a missing cost as pending", async () => {
    const { budget, recordMany } = setup(status());

    const settled = await budget.settle({
      organizationId: "o",
      cost: { ...cost(), costMicroUsd: undefined },
    });

    expect(settled.data).toEqual({ recorded: false, pending: true });
    expect(recordMany).not.toHaveBeenCalled();
  });
});

describe("a budget with tiers", () => {
  const SMALL = "openai/gpt-5-mini";
  const NANO = "openai/gpt-5-nano";
  const LARGE = "anthropic/claude-opus-5";

  const tiers: readonly GatewayBudgetTier[] = [
    { atBps: 9500, model: NANO },
    { atBps: 8000, model: SMALL, fallbacks: ["google/gemini-flash"] },
  ];

  const used = (amount: number) =>
    status({ used: amount, remaining: 1000 - amount });

  const check = async (
    amount: number,
    input?: { model: string; allowed?: readonly string[] },
    list = tiers,
  ) =>
    (
      await setup(used(amount), list).budget.check({
        organizationId: "o",
        model: LARGE,
        ...input,
      })
    ).data;

  it("keeps the requested model below the first tier", async () => {
    expect(await check(799)).toMatchObject({
      model: LARGE,
      downgrade: undefined,
    });
  });

  it("moves to the highest tier reached and says so", async () => {
    expect(await check(800)).toMatchObject({
      model: SMALL,
      downgrade: {
        from: LARGE,
        to: SMALL,
        atBps: 8000,
        usedBps: 8000,
        fallbacks: ["google/gemini-flash"],
      },
    });
    expect(await check(950)).toMatchObject({
      model: NANO,
      downgrade: { from: LARGE, usedBps: 9500, fallbacks: [] },
    });
  });

  it("is no downgrade when the call asks for the tier's model", async () => {
    expect(await check(800, { model: SMALL })).toMatchObject({
      model: SMALL,
      downgrade: undefined,
    });
  });

  it("leaves a model the tier doesn't replace", async () => {
    const list = [{ atBps: 8000, model: SMALL, replaces: [LARGE] }];

    expect((await check(900, { model: NANO }, list))?.model).toBe(NANO);
    expect((await check(900, { model: LARGE }, list))?.model).toBe(SMALL);

    // A tier that doesn't replace the model leaves it to the tier below.
    const split = [
      { atBps: 9000, model: NANO, replaces: [SMALL] },
      { atBps: 8000, model: SMALL },
    ];

    expect((await check(900, { model: LARGE }, split))?.model).toBe(SMALL);
    expect((await check(900, { model: NANO }, split))?.model).toBe(NANO);
  });

  it("never picks a model the organization may not use", async () => {
    expect(
      (await check(990, { model: LARGE, allowed: [LARGE, SMALL] }))?.model,
    ).toBe(SMALL);
    expect(await check(990, { model: LARGE, allowed: [LARGE] })).toMatchObject({
      model: LARGE,
      downgrade: undefined,
    });
  });

  it("has no tiers for an organization without a budget", async () => {
    const { budget } = setup(status({ unlimited: true, used: 99_999 }), tiers);

    expect(
      (await budget.check({ organizationId: "o", model: LARGE })).data,
    ).toMatchObject({ model: LARGE, downgrade: undefined });
  });

  it("still refuses a budget that is used up", async () => {
    const { budget } = setup(used(1000), tiers);

    expect(
      (await budget.check({ organizationId: "o", model: LARGE })).error?.kind,
    ).toBe("quota_exceeded");
  });

  it("needs the model, because a downgrade has to say what it replaced", async () => {
    const { budget } = setup(used(1), tiers);

    expect((await budget.check({ organizationId: "o" })).error?.kind).toBe(
      "invalid_input",
    );
  });

  it.each([
    [[{ atBps: 0, model: "a" }], "from 1 to 9999"],
    [[{ atBps: 10_000, model: "a" }], "from 1 to 9999"],
    [[{ atBps: 80.5, model: "a" }], "from 1 to 9999"],
    [[{ atBps: 80, model: "" }], "needs a model"],
    [
      [
        { atBps: 80, model: "a" },
        { atBps: 80, model: "b" },
      ],
      "two tiers start at 80",
    ],
  ])("refuses the tiers %j", (list, message) => {
    expect(() => setup(status(), list)).toThrow(message);
  });

  it("tags the call and drops the fallbacks to other models", async () => {
    const options: GatewayOptions = { models: [LARGE], sort: "cost" };
    const context = { organizationId: "o" };
    const tagged = ["org:o", `downgraded-from:${LARGE}`];

    const built = async (used: number) => {
      const downgrade = (await check(used))?.downgrade;

      return gatewayOptions({
        context,
        options,
        ...(downgrade === undefined ? {} : { downgrade }),
      }).gateway;
    };

    expect(gatewayOptions({ context, options }).gateway).toEqual({
      sort: "cost",
      models: [LARGE],
      tags: ["org:o"],
    });
    expect(await built(800)).toEqual({
      sort: "cost",
      tags: tagged,
      models: ["google/gemini-flash"],
    });
    expect(await built(950)).toEqual({ sort: "cost", tags: tagged });
  });
});
