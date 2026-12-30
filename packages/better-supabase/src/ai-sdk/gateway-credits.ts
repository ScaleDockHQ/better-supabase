import type { JobHandler } from "../blocks/queue/types.ts";

import { dbError } from "../core/errors.ts";
import { AsyncResult, err, ok } from "../core/result.ts";
import { microUsd } from "./usage.ts";

/** The credit balance of the gateway team, in micro-USD. */
export interface GatewayCredits {
  readonly balanceMicroUsd: number;
  readonly totalUsedMicroUsd: number;
}

/** The AI Gateway call the credits check makes (`gateway` from `ai`). */
export interface GatewayCreditsClient {
  getCredits(): PromiseLike<{
    readonly balance: string;
    readonly totalUsed: string;
  }>;
}

/**
 * The gateway team's credit balance. The balance belongs to the whole team, so
 * one organization's calls can't tell whose credits ran out: check it before a
 * call to fail early, and from a schedule to alert someone.
 */
export function gatewayCredits(
  gateway: GatewayCreditsClient,
): AsyncResult<GatewayCredits> {
  return new AsyncResult(
    (async () => {
      try {
        const credits = await gateway.getCredits();
        const balance = microUsd(credits.balance);
        const used = microUsd(credits.totalUsed);

        if (balance === undefined || used === undefined) {
          return err(
            dbError(
              "unexpected",
              "The gateway returned a credit balance that is not a number.",
            ),
          );
        }

        return ok({ balanceMicroUsd: balance, totalUsedMicroUsd: used });
      } catch (error) {
        return err(
          dbError(
            "network",
            error instanceof Error
              ? error.message
              : "The gateway credits lookup failed.",
          ),
        );
      }
    })(),
  );
}

export interface GatewayCreditsCheckOptions {
  readonly gateway: GatewayCreditsClient;
  /** Fail below this balance, in micro-USD. Default 0 (an empty balance). */
  readonly minimumMicroUsd?: number;
}

/**
 * Whether the gateway team has credits left: `ok` with the balance, or
 * `quota_exceeded` for the meter `gateway_credits` when the balance is at or
 * below `minimumMicroUsd`. Call it before a call that must not start without
 * credits; the lookup is one request, so cache it for a few seconds.
 */
export function checkGatewayCredits(
  options: GatewayCreditsCheckOptions,
): AsyncResult<GatewayCredits> {
  const minimum = options.minimumMicroUsd ?? 0;

  return gatewayCredits(options.gateway).andThen((credits) =>
    Promise.resolve(
      credits.balanceMicroUsd > minimum
        ? ok(credits)
        : err(
            dbError("quota_exceeded", "The AI Gateway credits are used up.", {
              meter: "gateway_credits",
              limit: minimum,
            }),
          ),
    ),
  );
}

/**
 * A job handler for a schedule: reads the balance and calls `onLow` when it is
 * at or below `minimumMicroUsd`. It returns the credits so the run shows them.
 */
export function creditsMonitor(
  options: GatewayCreditsCheckOptions & {
    readonly onLow: (credits: GatewayCredits) => unknown;
  },
): JobHandler<unknown> {
  return async () => {
    const credits = await gatewayCredits(options.gateway).orThrow();

    if (credits.balanceMicroUsd <= (options.minimumMicroUsd ?? 0)) {
      await options.onLow(credits);
    }

    return credits;
  };
}
