import { Temporal } from "temporal-polyfill";
import { describe, expect, it, vi } from "vitest";

import {
  checkGatewayCredits,
  creditsMonitor,
} from "../../src/ai-sdk/gateway-credits.ts";
import { ok } from "../../src/core/result.ts";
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

describe("credits", () => {
  const client = (balance: string) => ({
    getCredits: async () => ({ balance, totalUsed: "12.5" }),
  });

  it("passes while a balance is left", async () => {
    const result = await checkGatewayCredits({ gateway: client("3.25") });

    expect(result).toEqual(
      ok({ balanceMicroUsd: 3_250_000, totalUsedMicroUsd: 12_500_000 }),
    );
  });

  it("fails as quota_exceeded at or below the minimum", async () => {
    const result = await checkGatewayCredits({
      gateway: client("1"),
      minimumMicroUsd: 1_000_000,
    });

    expect(result.error).toMatchObject({
      kind: "quota_exceeded",
      meter: "gateway_credits",
    });
  });

  it("calls onLow from the monitor", async () => {
    const onLow = vi.fn();

    const handler = creditsMonitor({
      gateway: client("0.5"),
      minimumMicroUsd: 1_000_000,
      onLow,
    });

    await handler(undefined, job(Temporal.Now.instant()), signal);

    expect(onLow).toHaveBeenCalledWith({
      balanceMicroUsd: 500_000,
      totalUsedMicroUsd: 12_500_000,
    });
  });
});

describe("credits edges", () => {
  it("fails the credits lookup on an error or a balance that is not a number", async () => {
    const failing = await checkGatewayCredits({
      gateway: {
        getCredits: async () => {
          throw new Error("timeout");
        },
      },
    });

    expect(failing.error).toMatchObject({
      kind: "network",
      message: "timeout",
    });

    const nan = await checkGatewayCredits({
      gateway: { getCredits: async () => ({ balance: "x", totalUsed: "1" }) },
    });

    expect(nan.error?.kind).toBe("unexpected");
  });

  it("leaves onLow alone while credits are left", async () => {
    const onLow = vi.fn();

    await creditsMonitor({
      gateway: { getCredits: async () => ({ balance: "5", totalUsed: "1" }) },
      onLow,
    })(undefined, job(Temporal.Now.instant()), signal);

    expect(onLow).not.toHaveBeenCalled();
  });
});
