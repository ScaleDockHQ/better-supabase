import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.reports.options`. */
export type ReportsSqlOptions = {
  readonly entities?: unknown;
  readonly maxRows?: number;
};

export const reportsSqlOptions: BlockOptionsSchema<ReportsSqlOptions> =
  blockOptions<ReportsSqlOptions>({
    entities: option.unknown({ client: true }),
    maxRows: option.number({ default: 5000 }),
  });
