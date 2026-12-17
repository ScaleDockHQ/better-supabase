import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.metrics.options`. */
export type MetricsSqlOptions = {
  readonly metrics?: unknown;
  readonly window?: string;
  /**
   * The span one `metrics_backfill` step rolls up, such as `"30 days"`. Default
   * `"30 days"`.
   */
  readonly backfillChunk?: string;
};

export const metricsSqlOptions: BlockOptionsSchema<MetricsSqlOptions> =
  blockOptions<MetricsSqlOptions>({
    metrics: option.unknown(),
    window: option.string({ default: "3 days" }),
    backfillChunk: option.string({ default: "30 days" }),
  });
