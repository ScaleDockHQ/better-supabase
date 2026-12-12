import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.payroll-export.options`. */
export type PayrollExportSqlOptions = {
  /** The IANA zone that assigns an entry or a shift to a day. Default `UTC`. */
  readonly timeZone?: string;
  /**
   * The blocks a run collects lines from: `time-entries`, `leave`, `shifts` and
   * `time-rules`. Default `["time-entries", "leave"]`; scheduled shifts overlap
   * worked time, so they are opt-in. `time-rules` takes the place of
   * `time-entries`: it pays the applied runs by hour type and wage component,
   * so a period needs a run before it has worked lines.
   */
  readonly sources?: readonly string[];
};

export const payrollExportSqlOptions: BlockOptionsSchema<PayrollExportSqlOptions> =
  blockOptions<PayrollExportSqlOptions>({
    timeZone: option.string({ default: "UTC" }),
    sources: option.strings(),
  });
