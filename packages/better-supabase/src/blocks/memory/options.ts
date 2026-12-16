import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.memory.options`. */
export type MemorySqlOptions = {
  readonly dimensions?: unknown;
  readonly type?: unknown;
  /**
   * `"binary"` indexes one bit per dimension instead of the vector, for a much
   * smaller index, and re-scores candidates on the stored vector. Measure the
   * recall before you choose it. Default `"full"`.
   */
  readonly index?: "full" | "binary";
  /** With `index: "binary"`: candidates per requested row. Default 4. */
  readonly rescore?: number;
  readonly textSearch?: unknown;
  readonly maxContent?: number;
  /** `false` lets personal memory have no tenant. */
  readonly tenant?: boolean;
  /**
   * The most live archival facts per owner and tenant; older ones are
   * forgotten.
   */
  readonly maxItems?: number;
};

export const memorySqlOptions: BlockOptionsSchema<MemorySqlOptions> =
  blockOptions<MemorySqlOptions>({
    dimensions: option.unknown(),
    type: option.unknown(),
    index: option.string<"full" | "binary">({ default: "full" }),
    rescore: option.number(),
    textSearch: option.unknown(),
    maxContent: option.number({ default: 100_000 }),
    tenant: option.boolean({ default: true }),
    maxItems: option.number(),
  });
