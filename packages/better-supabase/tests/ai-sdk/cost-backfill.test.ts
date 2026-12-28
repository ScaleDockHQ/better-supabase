import { Temporal } from "temporal-polyfill";
import { describe, expect, it, vi } from "vitest";

import type { AiChat } from "../../src/blocks/ai-chat/index.ts";

import {
  costBackfill,
  GatewayCostPendingError,
} from "../../src/ai-sdk/cost-backfill.ts";
import { dbError } from "../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../src/core/result.ts";
import { provideTemporal } from "../../src/core/temporal.ts";

provideTemporal(Temporal);

const signal = new AbortController().signal;

const job = (enqueuedAt: Temporal.Instant = Temporal.Now.instant()): never =>
  ({
    id: 1,
    queue: "q",
    payload: undefined,
    attempts: 1,
    maxAttempts: 5,
    enqueuedAt,
  }) as never;

describe("costBackfill", () => {
  const info = {
    totalCost: 0.0045405,
    marketCost: 0.005,
    surchargeCost: 0.0001,
    promptTokens: 1200,
    completionTokens: 300,
    cachedTokens: 900,
    cacheCreationTokens: 100,
    reasoningTokens: 120,
    isByok: false,
    providerName: "anthropic",
  };

  const setup = (getGenerationInfo: () => Promise<typeof info>) => {
    const setCost = vi.fn(() => new AsyncResult(Promise.resolve(ok(true))));

    const recordMany = vi.fn(
      () =>
        new AsyncResult(
          Promise.resolve(ok({ recorded: true, today: {}, used: {} })),
        ),
    );

    const handler = costBackfill({
      chats: { runs: { setCost } } as unknown as Pick<AiChat, "runs">,
      gateway: { getGenerationInfo },
      usage: { recordMany },
      giveUpAfterSeconds: 3600,
    });

    return { handler, setCost, recordMany };
  };

  it("writes the run and the money meters once", async () => {
    const { handler, setCost, recordMany } = setup(async () => info);

    const result = await handler(
      { generationIds: ["gen_1"], organizationId: "org" },
      job(Temporal.Now.instant()),
      signal,
    );

    expect(result).toMatchObject({
      generationIds: ["gen_1"],
      costMicroUsd: 4541,
      gaveUp: false,
      missing: [],
    });

    expect(setCost).toHaveBeenCalledWith({
      generationId: "gen_1",
      costMicroUsd: 4541,
      usage: expect.objectContaining({
        cacheWriteTokens: 100,
        surchargeMicroUsd: 100,
      }),
    });

    expect(recordMany).toHaveBeenCalledWith(
      expect.objectContaining({
        organizationId: "org",
        idempotencyKey: "ai-cost:gen_1",
      }),
    );
  });

  it("throws while the gateway doesn't know the generation yet", async () => {
    const { handler, setCost } = setup(async () => {
      throw Object.assign(new Error("not found"), { statusCode: 404 });
    });

    await expect(
      handler(
        { generationIds: ["gen_2"] },
        job(Temporal.Now.instant()),
        signal,
      ),
    ).rejects.toBeInstanceOf(GatewayCostPendingError);

    expect(setCost).not.toHaveBeenCalled();
  });

  it("gives up once the job is older than the limit", async () => {
    const { handler, setCost } = setup(async () => {
      throw Object.assign(new Error("not found"), { statusCode: 404 });
    });

    const old = Temporal.Now.instant().subtract({ hours: 2 });

    await expect(
      handler({ generationIds: ["gen_3"] }, job(old), signal),
    ).resolves.toMatchObject({ gaveUp: true, missing: ["gen_3"] });

    expect(setCost).not.toHaveBeenCalled();
  });

  it("looks up every step's generation and writes the sums to the run", async () => {
    const setCost = vi.fn(() => new AsyncResult(Promise.resolve(ok(true))));

    const recordMany = vi.fn(
      () =>
        new AsyncResult(
          Promise.resolve(ok({ recorded: true, today: {}, used: {} })),
        ),
    );

    const getGenerationInfo = vi.fn(async ({ id }: { id: string }) => ({
      ...info,
      totalCost: id === "gen_1" ? 0.001 : 0.002,
      marketCost: 0.004,
    }));

    const handler = costBackfill({
      chats: { runs: { setCost } } as unknown as Pick<AiChat, "runs">,
      gateway: { getGenerationInfo },
      usage: { recordMany },
    });

    const result = await handler(
      {
        generationIds: ["gen_1", "gen_2"],
        runId: "run_1",
        organizationId: "org",
      },
      job(Temporal.Now.instant()),
      signal,
    );

    expect(getGenerationInfo).toHaveBeenCalledTimes(2);
    expect(result).toMatchObject({
      generationIds: ["gen_1", "gen_2"],
      costMicroUsd: 3000,
      marketCostMicroUsd: 8000,
      gaveUp: false,
    });
    expect(setCost).toHaveBeenCalledExactlyOnceWith({
      generationId: "gen_2",
      runId: "run_1",
      costMicroUsd: 3000,
      usage: expect.objectContaining({
        inputTokens: 2400,
        outputTokens: 600,
        cacheReadTokens: 1800,
        reasoningTokens: 240,
        marketCostMicroUsd: 8000,
        surchargeMicroUsd: 200,
        generationIds: ["gen_1", "gen_2"],
      }),
    });
    expect(recordMany).toHaveBeenCalledExactlyOnceWith(
      expect.objectContaining({
        idempotencyKey: "ai-cost:gen_2",
        entries: [
          { meter: "ai.cost", quantity: 3000 },
          { meter: "ai.market_cost", quantity: 8000 },
        ],
      }),
    );
  });

  it("rethrows other errors", async () => {
    const { handler } = setup(async () => {
      throw Object.assign(new Error("boom"), { statusCode: 500 });
    });

    await expect(
      handler(
        { generationIds: ["gen_4"] },
        job(Temporal.Now.instant()),
        signal,
      ),
    ).rejects.toThrow("boom");
  });
});

describe("costBackfill edges", () => {
  it("backfills the run only, with the gateway fee, without a tenant", async () => {
    const setCost = vi.fn(() => new AsyncResult(Promise.resolve(ok(true))));
    const recordMany = vi.fn();

    const handler = costBackfill({
      chats: { runs: { setCost } } as unknown as Pick<AiChat, "runs">,
      gateway: {
        getGenerationInfo: async () => ({
          totalCost: 0.001,
          gatewayCost: 0.0002,
        }),
      },
      usage: { recordMany },
    });

    const result = await handler(
      { generationIds: ["gen_2"] },
      job(Temporal.Now.instant()),
      signal,
    );

    expect(result).toMatchObject({ costMicroUsd: 1000, gaveUp: false });
    expect(setCost).toHaveBeenCalledWith(
      expect.objectContaining({
        usage: expect.objectContaining({ gatewayCostMicroUsd: 200 }),
      }),
    );
    expect(recordMany).not.toHaveBeenCalled();
  });

  it("writes no meters for a free byok generation, or counts it when asked", async () => {
    const setCost = vi.fn(() => new AsyncResult(Promise.resolve(ok(true))));

    const recordMany = vi.fn(
      () =>
        new AsyncResult(
          Promise.resolve(ok({ recorded: true, today: {}, used: {} })),
        ),
    );

    const handlerFor = (countByok?: boolean) =>
      costBackfill({
        chats: { runs: { setCost } } as unknown as Pick<AiChat, "runs">,
        gateway: {
          getGenerationInfo: async () => ({ totalCost: 0.002, isByok: true }),
        },
        usage: { recordMany },
        meters: { cost: "usd", marketCost: "market" },
        ...(countByok === undefined ? {} : { countByok }),
      });

    await handlerFor()(
      { generationIds: ["gen_3"], organizationId: "org" },
      job(Temporal.Now.instant()),
      signal,
    );

    expect(recordMany).not.toHaveBeenCalled();

    await handlerFor(true)(
      { generationIds: ["gen_3"], organizationId: "org" },
      job(Temporal.Now.instant()),
      signal,
    );

    expect(recordMany).toHaveBeenCalledWith(
      expect.objectContaining({ entries: [{ meter: "usd", quantity: 2000 }] }),
    );
  });
});

describe("costBackfill on what the gateway does not know", () => {
  const notFound = () =>
    Object.assign(new Error("not found"), { statusCode: 404 });

  const chatsWith = (setCost: unknown) =>
    ({ runs: { setCost } }) as unknown as Pick<AiChat, "runs">;

  it("throws on a failed write of the run", async () => {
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
    const recordMany = vi.fn();

    const free = costBackfill({
      chats: chatsWith(setCost),
      gateway: { getGenerationInfo: async () => ({ totalCost: 0 }) },
      usage: { recordMany },
    });

    await expect(
      free({ generationIds: ["g"], organizationId: "o" }, job(), signal),
    ).resolves.toMatchObject({ costMicroUsd: 0, gaveUp: false });
    expect(setCost).toHaveBeenCalledWith(
      expect.objectContaining({ costMicroUsd: 0 }),
    );
    expect(recordMany).not.toHaveBeenCalled();
  });

  it("retries while a generation has no cost yet, and never writes zero for it", async () => {
    const setCost = vi.fn(() => AsyncResult.from(async () => ok(true)));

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

    await expect(
      none({ generationIds: ["g"] }, job(old), signal),
    ).resolves.toMatchObject({ gaveUp: true, missing: ["g"] });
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

    await expect(
      some({ generationIds: ["gen_1", "gen_2"] }, job(old), signal),
    ).resolves.toMatchObject({ costMicroUsd: 1000, missing: ["gen_2"] });
    expect(setCost).toHaveBeenCalledExactlyOnceWith({
      generationId: "gen_2",
      costMicroUsd: 1000,
      usage: { missingGenerationIds: ["gen_2"] },
    });
  });
});
