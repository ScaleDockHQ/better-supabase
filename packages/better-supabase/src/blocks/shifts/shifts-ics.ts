import type { CalendarEventStatus, IcsSource } from "../calendar/ics.ts";
import type { Shift, ShiftStatus } from "./shifts.ts";

import { toIcs } from "../calendar/ics.ts";

export interface ShiftFeedIcsOptions {
  /** `X-WR-CALNAME`. */
  readonly name?: string;
  /**
   * The zone the shifts are written in, with a `VTIMEZONE`, and
   * `X-WR-TIMEZONE`. Default `UTC`.
   */
  readonly tz?: string;
  /**
   * The domain in each `UID`, `shift-<shift id>@<domain>`, so a calendar
   * updates the shift it has. Default `better-supabase.local`.
   */
  readonly domain?: string;
  /** The event title. Default `Shift`. */
  readonly title?: (shift: Shift) => string;
  /** The location, such as the site's name for `shift.locationId`. */
  readonly location?: (shift: Shift) => string | undefined;
  readonly prodId?: string;
  readonly now?: Temporal.Instant;
}

const STATUS: Readonly<Record<ShiftStatus, CalendarEventStatus>> = {
  draft: "tentative",
  published: "confirmed",
  canceled: "cancelled",
};

function shiftEvent(shift: Shift, options: ShiftFeedIcsOptions): IcsSource {
  const location = options.location?.(shift);

  const description = [
    shift.note,
    shift.breakMinutes > 0 ? `Break: ${shift.breakMinutes} minutes` : undefined,
  ]
    .filter((item) => item !== undefined)
    .join("\n");

  return {
    uid: `shift-${shift.id}@${options.domain ?? "better-supabase.local"}`,
    title: options.title?.(shift) ?? "Shift",
    ...(description === "" ? {} : { description }),
    ...(location === undefined ? {} : { location }),
    startsAt: shift.startsAt,
    endsAt: shift.endsAt,
    allDay: false,
    tz: options.tz ?? "UTC",
    status: STATUS[shift.status],
    exdates: [],
    ...(shift.updatedAt === undefined ? {} : { updatedAt: shift.updatedAt }),
  };
}

/**
 * Shifts as an iCalendar file through `toIcs`, for a member's shift feed: one
 * timed event per shift with a `UID` that stays the same across fetches, so a
 * moved or cancelled shift updates in place. A draft is `TENTATIVE` and a
 * cancelled shift `CANCELLED`.
 */
export function shiftFeedIcs(
  shifts: readonly Shift[],
  options: ShiftFeedIcsOptions = {},
): string {
  return toIcs(
    shifts.map((shift) => shiftEvent(shift, options)),
    {
      ...(options.name === undefined ? {} : { name: options.name }),
      ...(options.tz === undefined ? {} : { tz: options.tz }),
      ...(options.prodId === undefined ? {} : { prodId: options.prodId }),
      ...(options.now === undefined ? {} : { now: options.now }),
    },
  );
}
