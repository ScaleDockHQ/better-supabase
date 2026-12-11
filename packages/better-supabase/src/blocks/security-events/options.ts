import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks["security-events"].options`. */
export type SecurityEventsSqlOptions = {
  /**
   * Allows streams without a tenant, which get every tenant's events. Off by
   * default: a stream names the tenant whose events it receives.
   */
  readonly appWideStreams?: boolean;
  readonly retention?: string;
};

export const securityEventsSqlOptions: BlockOptionsSchema<SecurityEventsSqlOptions> =
  blockOptions<SecurityEventsSqlOptions>({
    appWideStreams: option.boolean({ default: false }),
    retention: option.string({ default: "7 days" }),
  });
