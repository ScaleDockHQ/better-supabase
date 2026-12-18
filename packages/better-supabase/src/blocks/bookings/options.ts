import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.bookings.options`. */
export type BookingsSqlOptions = {
  /** Adds booking series: a recurrence rule that books every occurrence. */
  readonly recurring?: boolean;
  /** Calendar integration mode (`"optional"` | `"required"`). */
  readonly calendar?: string;
  /** Enables due-event reminder runner (R8). */
  readonly dueEvents?: boolean;
  /** Enables multi-day date ranges on bookings (R6). */
  readonly ranges?: boolean;
  /** Enables slot-range exclusion constraints (R6). */
  readonly slotRange?: boolean;
};

export const bookingsSqlOptions: BlockOptionsSchema<BookingsSqlOptions> =
  blockOptions<BookingsSqlOptions>({
    recurring: option.boolean({ default: false }),
    calendar: option.string(),
    dueEvents: option.boolean({ default: false }),
    ranges: option.boolean({ default: false }),
    slotRange: option.boolean({ default: false }),
  });
