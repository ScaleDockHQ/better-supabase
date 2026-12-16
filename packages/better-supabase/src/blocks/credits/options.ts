import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.credits.options`. */
export type CreditsSqlOptions = {
  /**
   * Decimal places credits keep, from 0 to 6. Default `2`. A priced line is
   * rounded up to this precision, so a fractional rate never charges less than
   * it says.
   */
  readonly decimals?: number;
  /**
   * Whether usage that costs more than the balance is refused. Default `true`:
   * the usage is not recorded and the call fails with `quota_exceeded`. With
   * `false` the usage is recorded, the balance goes to zero and the transaction
   * keeps the shortfall as `uncovered`.
   */
  readonly enforce?: boolean;
  /**
   * The balance below which the tenant's admins are notified, until a tenant
   * sets its own threshold. Default `0`: no notification.
   */
  readonly lowBalance?: number;
};

export const creditsSqlOptions: BlockOptionsSchema<CreditsSqlOptions> =
  blockOptions<CreditsSqlOptions>({
    decimals: option.number({ default: 2 }),
    enforce: option.boolean({ default: true }),
    lowBalance: option.number({ default: 0 }),
  });
