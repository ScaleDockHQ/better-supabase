import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.sync.options`. */
export type SyncSqlOptions = {
  readonly maxAttempts?: number;
  readonly retryBaseSeconds?: number;
  readonly retryMaxSeconds?: number;
  readonly leaseSeconds?: number;
};

export const syncSqlOptions: BlockOptionsSchema<SyncSqlOptions> =
  blockOptions<SyncSqlOptions>({
    maxAttempts: option.number({ default: 8 }),
    retryBaseSeconds: option.number({ default: 30 }),
    retryMaxSeconds: option.number({ default: 3600 }),
    leaseSeconds: option.number({ default: 300 }),
  });
