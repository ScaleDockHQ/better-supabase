import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks["database-policies"].options`. */
export type DatabasePoliciesSqlOptions = {
  /**
   * Adds the event triggers that refuse data loss and access widening from raw
   * SQL while the recorded policy forbids it. Off, only the CLI obeys the
   * policy (ADR 1463).
   */
  readonly enforce?: boolean;
};

export const databasePoliciesSqlOptions: BlockOptionsSchema<DatabasePoliciesSqlOptions> =
  blockOptions<DatabasePoliciesSqlOptions>({ enforce: option.boolean() });
