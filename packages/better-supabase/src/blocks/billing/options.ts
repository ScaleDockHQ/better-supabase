import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.billing.options`. */
export type BillingSqlOptions = {
  readonly seatRoles?: readonly string[];
  readonly plans?: unknown;
  readonly tenantKey?: unknown;
  /** Where subscriptions are read from. Default `sync-engine`. */
  readonly subscriptions?: string;
  /** Multi-year contracts and the discount cap per offering party. */
  readonly contracts?: unknown;
  /**
   * Partner commission ledger. Active only when the partners block is
   * installed.
   */
  readonly partnerCommission?: unknown;
};

export const billingSqlOptions: BlockOptionsSchema<BillingSqlOptions> =
  blockOptions<BillingSqlOptions>({
    seatRoles: option.strings({ default: [] }),
    plans: option.unknown(),
    tenantKey: option.unknown(),
    subscriptions: option.string({ default: "sync-engine" }),
    contracts: option.unknown(),
    partnerCommission: option.unknown(),
  });
