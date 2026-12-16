import type { Usage, UsageStatus } from "../blocks/usage/usage.ts";
import type { GatewayCost, GatewayCostMeters } from "./gateway-cost.ts";
import type { GatewayOptions } from "./gateway-options.ts";

import { dbError } from "../core/errors.ts";
import { AsyncResult, err, ok } from "../core/result.ts";
import { nowInstant } from "../core/temporal.ts";
import { gatewayCostEntries } from "./gateway-cost.ts";

/** Where an organization stands against its AI budget. */
export interface GatewayBudgetStatus {
  readonly organizationId: string;
  /** Micro-USD spent in the current period. */
  readonly usedMicroUsd: number;
  /** `undefined` when the organization has no budget (quota) for the meter. */
  readonly limitMicroUsd: number | undefined;
  readonly remainingMicroUsd: number | undefined;
  /** When the period resets. */
  readonly resetsAt: UsageStatus["resetsAt"];
}

/** A cheaper model for an organization that used a share of its budget. */
export interface GatewayBudgetTier {
  /**
   * From which used share of the budget, in basis points from 1 to 9999: 8000
   * is 80 percent.
   */
  readonly atBps: number;
  /** The model calls move to. */
  readonly model: string;
  /**
   * The requested models this tier replaces. Default: every other model, also
   * one that costs less than `model`, because the budget knows no prices. List
   * the expensive ones when users can pick a model.
   */
  readonly replaces?: readonly string[];
  /** Models the gateway tries when `model` fails. Default none. */
  readonly fallbacks?: readonly string[];
}

/** A call that runs on a cheaper model than it asked for. */
export interface GatewayModelDowngrade {
  /** The model the call asked for. */
  readonly from: string;
  /** The model to call instead. */
  readonly to: string;
  /** The tier that applied. */
  readonly atBps: number;
  /** The used share of the budget, in basis points. */
  readonly usedBps: number;
  readonly fallbacks: readonly string[];
}

/** What `check` decided about a call that fits the budget. */
export interface GatewayBudgetDecision extends GatewayBudgetStatus {
  /** The model to call: the requested one, or the tier's. */
  readonly model: string | undefined;
  /** Set when `model` is not the requested one. Show it to the user. */
  readonly downgrade: GatewayModelDowngrade | undefined;
}

export interface GatewayBudgetOptions {
  /** The usage block with a service transport; its quotas are the budgets. */
  readonly usage: Pick<Usage, "current" | "recordMany">;
  /** The meter that holds micro-USD. Default `ai.cost`. */
  readonly meter?: string;
  /** The meters `settle` writes besides the money meter. */
  readonly meters?: GatewayCostMeters;
  /**
   * Count a call a tenant's own provider key served. Default `false`: the
   * tenant pays that provider, so it doesn't use up the organization's budget.
   */
  readonly countByok?: boolean;
  /**
   * Cheaper models from a share of the budget on. The highest tier the
   * organization reached applies. `check` then needs the call's `model` and
   * returns the model to use, with `downgrade` when it changed.
   */
  readonly tiers?: readonly GatewayBudgetTier[];
}

export interface GatewayBudgetCheck {
  readonly organizationId: string;
  /**
   * What the call is expected to cost, in micro-USD. The call is refused when
   * less than this is left. Default 0: refused only when nothing is left.
   */
  readonly estimateMicroUsd?: number;
  /** The model the call asks for. Required with `tiers`. */
  readonly model?: string;
  /**
   * The models the organization may use. A tier with another model is skipped,
   * so a downgrade never leaves the organization's list.
   */
  readonly allowed?: readonly string[];
}

export interface GatewayBudgetSettle {
  readonly organizationId: string;
  readonly cost: GatewayCost;
}

/** What `settle` did. */
export interface GatewayBudgetSettled {
  /** `false` when the generation was already settled (a retry). */
  readonly recorded: boolean;
  /**
   * `true` when the response had no cost yet, so nothing money-related was
   * written: enqueue `gatewayCostBackfill` for the generation.
   */
  readonly pending: boolean;
}

/**
 * A budget per organization in Postgres: `check` before a call and `settle`
 * after it. It reads the quota of the usage block's `ai.cost` meter, so the
 * budget is the quota you set per organization or plan, in micro-USD, and it
 * resets with the quota's period.
 *
 * The budget is soft: concurrent calls can each pass `check` and together pass
 * the limit by what they cost, because the cost is only known after the call.
 * Use `estimateMicroUsd` to leave headroom. The AI Gateway's own budgets can't
 * replace this: they scope to the team, a project, an API key or a user, not to
 * an organization, and they don't count calls that use a bring-your-own key.
 */
export interface GatewayBudget {
  /** The organization's standing, without refusing anything. */
  status(organizationId: string): AsyncResult<GatewayBudgetStatus>;
  /**
   * `quota_exceeded` (meter, limit, `retryAfter` seconds) when the budget is
   * used up. Otherwise the model to call: with `tiers`, an organization that
   * used enough of its budget gets the tier's model and a `downgrade` that says
   * so. Pass the decision to `governedGatewayOptions`, which puts it in the
   * call's telemetry.
   */
  check(input: GatewayBudgetCheck): AsyncResult<GatewayBudgetDecision>;
  /** Writes the cost of a finished call once, keyed by its generation id. */
  settle(input: GatewayBudgetSettle): AsyncResult<GatewayBudgetSettled>;
}

/** The tag that says which model a downgraded call asked for. */
const DOWNGRADED_FROM = "downgraded-from:";

/**
 * Gateway options for a downgraded call: the tag `downgraded-from:<model>`,
 * which the gateway's reports and the GenAI spans show, and the tier's own
 * fallbacks. The fallbacks the call had are dropped, because the gateway would
 * answer from the expensive model again when the cheap one fails.
 */
export function downgradedGatewayOptions(
  options: GatewayOptions,
  downgrade: GatewayModelDowngrade | undefined,
): GatewayOptions {
  if (downgrade === undefined) {
    return options;
  }

  return {
    ...Object.fromEntries(
      Object.entries(options).filter(([key]) => key !== "models"),
    ),
    ...(downgrade.fallbacks.length === 0
      ? {}
      : { models: [...downgrade.fallbacks] }),
    tags: [...(options.tags ?? []), `${DOWNGRADED_FROM}${downgrade.from}`],
  };
}

/** The tiers, highest first. Throws for a list that can't be meant. */
function sortedTiers(
  tiers: readonly GatewayBudgetTier[],
): readonly GatewayBudgetTier[] {
  const seen = new Set<number>();

  for (const { atBps, model } of tiers) {
    if (!Number.isInteger(atBps) || atBps < 1 || atBps > 9999) {
      throw new TypeError(
        "createGatewayBudget: a tier's atBps is a whole number from 1 to 9999",
      );
    }

    if (seen.has(atBps)) {
      throw new TypeError(
        `createGatewayBudget: two tiers start at ${String(atBps)}`,
      );
    }

    if (model === "") {
      throw new TypeError("createGatewayBudget: a tier needs a model");
    }

    seen.add(atBps);
  }

  return tiers.toSorted((a, b) => b.atBps - a.atBps);
}

function downgradeOf(
  tiers: readonly GatewayBudgetTier[],
  standing: GatewayBudgetStatus,
  input: { readonly model: string; readonly allowed?: readonly string[] },
): GatewayModelDowngrade | undefined {
  const { limitMicroUsd, usedMicroUsd } = standing;

  if (limitMicroUsd === undefined || limitMicroUsd <= 0) {
    return undefined;
  }

  const usedBps = Math.floor((usedMicroUsd * 10_000) / limitMicroUsd);

  const tier = tiers.find(
    ({ atBps, model, replaces }) =>
      usedBps >= atBps &&
      // The call asks for this tier's model already, so a lower tier must not
      // move it to a more expensive one.
      (model === input.model ||
        ((input.allowed?.includes(model) ?? true) &&
          (replaces?.includes(input.model) ?? true))),
  );

  if (tier === undefined || tier.model === input.model) {
    return undefined;
  }

  return {
    from: input.model,
    to: tier.model,
    atBps: tier.atBps,
    usedBps,
    fallbacks: tier.fallbacks ?? [],
  };
}

export function createGatewayBudget(
  options: GatewayBudgetOptions,
): GatewayBudget {
  const meter = options.meter ?? "ai.cost";
  const tiers = sortedTiers(options.tiers ?? []);
  const meters = { ...options.meters, cost: meter };

  const status = (organizationId: string): AsyncResult<GatewayBudgetStatus> =>
    options.usage
      .current({ organizationId, meter })
      .map((current) => ({
        organizationId,
        usedMicroUsd: current.used,
        limitMicroUsd: current.unlimited ? undefined : current.limit,
        remainingMicroUsd: current.unlimited ? undefined : current.remaining,
        resetsAt: current.resetsAt,
      }));

  return {
    status,
    check: ({ organizationId, estimateMicroUsd = 0, model, allowed }) =>
      status(organizationId).andThen((standing) => {
        if (tiers.length > 0 && model === undefined) {
          return Promise.resolve(
            err(
              dbError(
                "invalid_input",
                "A budget with tiers needs the model of the call.",
              ),
            ),
          );
        }

        const { remainingMicroUsd, limitMicroUsd } = standing;

        const fits =
          remainingMicroUsd === undefined ||
          (estimateMicroUsd > 0
            ? remainingMicroUsd >= estimateMicroUsd
            : remainingMicroUsd > 0);

        if (fits) {
          const downgrade =
            model === undefined
              ? undefined
              : downgradeOf(tiers, standing, {
                  model,
                  ...(allowed === undefined ? {} : { allowed }),
                });

          return Promise.resolve(
            ok({ ...standing, model: downgrade?.to ?? model, downgrade }),
          );
        }

        const retryAfter = Math.max(
          0,
          Math.ceil(
            (standing.resetsAt.epochMilliseconds -
              nowInstant().epochMilliseconds) /
              1000,
          ),
        );

        return Promise.resolve(
          err(
            dbError(
              "quota_exceeded",
              "The organization's AI budget is used up.",
              {
                meter,
                ...(limitMicroUsd === undefined
                  ? {}
                  : { limit: limitMicroUsd }),
                retryAfter,
              },
            ),
          ),
        );
      }),
    settle: ({ organizationId, cost }) => {
      const pending = cost.costMicroUsd === undefined;

      const entries = gatewayCostEntries(cost, meters, {
        ...(options.countByok === undefined
          ? {}
          : { countByok: options.countByok }),
      }).filter((entry) => entry.meter === meter);

      if (entries.length === 0) {
        return new AsyncResult(
          Promise.resolve(ok({ recorded: false, pending })),
        );
      }

      return options.usage
        .recordMany({
          organizationId,
          entries,
          // The same key the cost backfill uses, so a call settled here and
          // again by the backfill counts once.
          ...(cost.generationId === undefined
            ? {}
            : { idempotencyKey: `ai-cost:${cost.generationId}` }),
          source: "ai:gateway",
        })
        .map((recorded) => ({ recorded: recorded.recorded, pending }));
    },
  };
}
