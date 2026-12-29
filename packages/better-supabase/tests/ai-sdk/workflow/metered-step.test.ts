import { APICallError, NoSuchModelError } from "ai";
import { describe, expect, it, vi } from "vitest";
import { FatalError } from "workflow";

import type { Usage } from "../../../src/blocks/usage/usage.ts";

import { COST_METERS } from "../../../src/ai-sdk/usage.ts";
import {
  meteredStep,
  meterUsage,
  streamTurn,
} from "../../../src/ai-sdk/workflow/index.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../../src/core/result.ts";

const generated = {
  usage: { inputTokens: 100, outputTokens: 20, totalTokens: 120 },
  steps: [
    { providerMetadata: { gateway: { cost: "0.001", generationId: "g1" } } },
    { providerMetadata: { gateway: { cost: "0.002", generationId: "g2" } } },
  ],
};

function usageBlock(fail = false) {
  const recordMany = vi.fn((_input: unknown) =>
    AsyncResult.from(async () =>
      fail ? err(dbError("network", "offline")) : ok([]),
    ),
  );

  // SAFETY: the metered step calls `recordMany` only.
  return { usage: { recordMany } as unknown as Usage, recordMany };
}

const apiError = (isRetryable: boolean): APICallError =>
  new APICallError({
    message: "refused",
    url: "https://ai-gateway.vercel.sh",
    requestBodyValues: {},
    statusCode: isRetryable ? 503 : 400,
    isRetryable,
  });

describe("meteredStep", () => {
  it("records the tokens and the cost of every step under one key", async () => {
    const { usage, recordMany } = usageBlock();

    const metered = await meteredStep({
      run: async () => generated,
      usage,
      organizationId: "org",
      idempotencyKey: "wrun:node1",
      actor: "user",
    });

    expect(metered.result).toBe(generated);
    expect(metered.usage).toMatchObject({
      costMicroUsd: 3000,
      generationIds: ["g1", "g2"],
    });
    expect(recordMany).toHaveBeenCalledOnce();
    expect(recordMany.mock.calls[0]?.[0]).toMatchObject({
      organizationId: "org",
      idempotencyKey: "wrun:node1",
      source: "ai:workflow",
      actor: "user",
      entries: expect.arrayContaining([
        { meter: COST_METERS.cost, quantity: 3000 },
      ]),
    });
  });

  it("records no entry with nothing to count", async () => {
    const { usage, recordMany } = usageBlock();

    const metered = await meteredStep({
      run: async () => ({ usage: {} }),
      usage,
      organizationId: "org",
      idempotencyKey: "k",
    });

    expect(metered.usage).toBeDefined();
    expect(recordMany).not.toHaveBeenCalled();
  });

  it("writes nothing without a tenant or a usage block", async () => {
    const { usage, recordMany } = usageBlock();

    await meteredStep({
      run: async () => generated,
      usage,
      idempotencyKey: "k",
    });
    await meteredStep({
      run: async () => generated,
      organizationId: "org",
      idempotencyKey: "k",
    });

    expect(recordMany).not.toHaveBeenCalled();
  });

  it("names the source the app gives", async () => {
    const { usage, recordMany } = usageBlock();

    await meteredStep({
      run: async () => generated,
      usage,
      organizationId: "org",
      idempotencyKey: "k",
      source: "ai:agent-node",
    });

    expect(recordMany.mock.calls[0]?.[0]).toMatchObject({
      source: "ai:agent-node",
    });
  });

  it("stops the retries for an error a retry can't fix", async () => {
    for (const cause of [
      apiError(false),
      new NoSuchModelError({ modelId: "nope", modelType: "languageModel" }),
    ]) {
      await expect(
        meteredStep({ run: () => Promise.reject(cause), idempotencyKey: "k" }),
      ).rejects.toBeInstanceOf(FatalError);
    }
  });

  it("lets a retryable error through as it is", async () => {
    const cause = apiError(true);

    await expect(
      meteredStep({ run: () => Promise.reject(cause), idempotencyKey: "k" }),
    ).rejects.toBe(cause);
  });

  it("asks the app what is permanent", async () => {
    await expect(
      meteredStep({
        run: () => Promise.reject("quota"),
        idempotencyKey: "k",
        permanent: (error) => error === "quota",
      }),
    ).rejects.toMatchObject({ message: "quota" });
  });

  it("throws when the usage can't be written, so the step runs again", async () => {
    const { usage } = usageBlock(true);

    await expect(
      meteredStep({
        run: async () => generated,
        usage,
        organizationId: "org",
        idempotencyKey: "k",
      }),
    ).rejects.toThrow("offline");
  });
});

describe("meterUsage", () => {
  it("records the steps a failed pass finished, outside a chat", async () => {
    const { usage, recordMany } = usageBlock();

    const pass = await streamTurn({
      messages: [],
      run: async ({ onStepEnd }) => {
        await onStepEnd(generated.steps[0] ?? {});

        throw new Error("model gone");
      },
    });

    expect(pass).toMatchObject({ status: "failed", error: "model gone" });

    await meterUsage(pass.usage, {
      usage,
      organizationId: "org",
      idempotencyKey: "wrun:node1",
      source: "ai:agent-node",
    });

    expect(recordMany).toHaveBeenCalledOnce();
    expect(recordMany.mock.calls[0]?.[0]).toMatchObject({
      organizationId: "org",
      idempotencyKey: "wrun:node1",
      source: "ai:agent-node",
      entries: [{ meter: COST_METERS.cost, quantity: 1000 }],
    });
  });

  it("writes nothing for a pass that finished no step", async () => {
    const { usage, recordMany } = usageBlock();

    await meterUsage(undefined, {
      usage,
      organizationId: "org",
      idempotencyKey: "k",
    });

    expect(recordMany).not.toHaveBeenCalled();
  });

  it("throws when the usage can't be written", async () => {
    const { usage } = usageBlock(true);

    const pass = await streamTurn({
      messages: [],
      run: async () => ({ messages: [], ...generated }),
    });

    await expect(
      meterUsage(pass.usage, {
        usage,
        organizationId: "org",
        idempotencyKey: "k",
      }),
    ).rejects.toThrow("offline");
  });
});
