import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** A holiday calendar as its events carry it. */
export interface HolidayCalendarEventData {
  readonly organizationId: string;
  readonly id: string;
  /** A two-letter country code. */
  readonly country: string;
  readonly region: string | null;
  readonly name: string;
}

/** `holiday_calendar.seeded`: the built-in days were added to a calendar. */
export interface HolidayCalendarSeededEventData extends HolidayCalendarEventData {
  /** How many days were new. */
  readonly added: number;
}

/** The events of the `public-holidays` block: type to data. */
export type PublicHolidaysEvents = {
  readonly "holiday_calendar.created": HolidayCalendarEventData;
  readonly "holiday_calendar.seeded": HolidayCalendarSeededEventData;
};

/**
 * The `public-holidays` block's event types, for its manifest and
 * `onBlockEvent`.
 */
export const publicHolidaysEvents: Events<PublicHolidaysEvents> = defineEvents({
  "holiday_calendar.created": event<HolidayCalendarEventData>(),
  "holiday_calendar.seeded": event<HolidayCalendarSeededEventData>(),
});
