import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.dispatch.options`. */
export type DispatchSqlOptions = {
  /** Extra columns on the work orders table, as `extraColumns` elsewhere. */
  /** The IANA zone a work order's `day` and the board's days are in. */
  readonly timeZone?: string;
  /** A slot's length when only its start is given, as a Postgres interval. */
  readonly defaultDuration?: string;
  /**
   * Whether a break in a booking journal can be billable. Default `false`: a
   * break is never billed unless the app turns this on and the entry says so.
   */
  readonly billableBreaks?: boolean;
};

export const dispatchSqlOptions: BlockOptionsSchema<DispatchSqlOptions> =
  blockOptions<DispatchSqlOptions>({
    timeZone: option.string({ default: "UTC", client: true }),
    defaultDuration: option.string({ default: "1 hour" }),
    billableBreaks: option.boolean({ default: false }),
  });
