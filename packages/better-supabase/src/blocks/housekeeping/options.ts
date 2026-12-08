import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.housekeeping.options`. */
export type HousekeepingSqlOptions = {
  /**
   * How long the hourly job keeps Supabase Auth's audit log
   * (`auth.audit_log_entries`), as an interval of at least one day such as `"90
   * days"`. Unset, the audit log is kept (ADR 1302).
   */
  readonly authAuditLogRetention?: string;
};

export const housekeepingSqlOptions: BlockOptionsSchema<HousekeepingSqlOptions> =
  blockOptions<HousekeepingSqlOptions>({
    authAuditLogRetention: option.string(),
  });
