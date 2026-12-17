import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.leases.options`. */
export type LeasesSqlOptions = {
  /**
   * Adds a gist exclusion constraint (ADR 0198) so a unit has at most one
   * active lease per day. Needs `btree_gist`, which the module creates. Rows
   * that already overlap make the migration fail. Default `false`.
   */
  readonly noOverlap?: boolean;
  /** Billing period and currency options (R5). */
  readonly billing?: unknown;
  /** Enables due-event reminder runner (R8). */
  readonly dueEvents?: boolean;
};

export const leasesSqlOptions: BlockOptionsSchema<LeasesSqlOptions> =
  blockOptions<LeasesSqlOptions>({
    noOverlap: option.boolean({ default: false }),
    billing: option.unknown(),
    dueEvents: option.boolean({ default: false }),
  });
