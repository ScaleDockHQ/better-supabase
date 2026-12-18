import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.subscriptions.options`. */
export type SubscriptionsSqlOptions = {
  /**
   * The most periods one subscription bills in one run, so a subscription that
   * was left for years catches up over several runs. Default `24`.
   */
  readonly maxCatchUp?: number;
  /**
   * Issues each invoice the run creates (it gets its number and freezes).
   * `false` leaves every invoice a draft for review. A call can override it.
   * Default `true`.
   */
  readonly issue?: boolean;
  /** Default start options for `start_subscription_for` (B14). */
  readonly start?: unknown;
};

export const subscriptionsSqlOptions: BlockOptionsSchema<SubscriptionsSqlOptions> =
  blockOptions<SubscriptionsSqlOptions>({
    maxCatchUp: option.number({ default: 24 }),
    issue: option.boolean({ default: true }),
    start: option.unknown(),
  });
