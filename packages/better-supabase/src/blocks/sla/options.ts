import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.sla.options`. */
export type SlaSqlOptions = {
  readonly businessHours?: unknown;
  /**
   * How a record's policy is linked on its own: `first` takes the best-ranked
   * match (the default), `unique` links one only when exactly one policy
   * matches, so a planner chooses between several.
   */
  readonly autoLink?: "first" | "unique";
};

export const slaSqlOptions: BlockOptionsSchema<SlaSqlOptions> =
  blockOptions<SlaSqlOptions>({
    businessHours: option.unknown(),
    autoLink: option.string<"first" | "unique">({ default: "first" }),
  });
