export type { CalendarBootstrap } from "./bootstrap.ts";

export type { CalendarEventTarget } from "./calendar-items.ts";

export {
  calendarEventOf,
  createCalendar,
  type Calendar,
  type CalendarAttendeeInput,
  type CalendarAttributes,
  type CalendarEventInput,
  type CalendarFeedData,
  type CalendarGrant,
  type CalendarGrantRole,
  type CalendarImport,
  type CalendarInfo,
  type CalendarOccurrenceRef,
  type CalendarOptions,
  type CalendarUserFeedData,
  type CalendarVisibility,
  type CalendarSaveOptions,
  type SavedCalendarEvent,
} from "./calendar.ts";

export {
  commonFreeTime,
  defaultWorkingHoursOf,
  freeBusyOf,
  workingHoursOf,
  type BusyRange,
  type CalendarEventKind,
  type CalendarTransparency,
  type CommonFreeTimeOptions,
  type DefaultBreak,
  type DefaultWorkingHours,
  type FreeBusy,
  type WeeklyHours,
  type WorkingHours,
  type WorkingHoursInput,
} from "./availability.ts";

export {
  fromEventCalendarUpdate,
  seriesOf,
  toEventCalendarEvents,
  toEventCalendarResources,
  type EventCalendarEvent,
  type EventCalendarOptions,
  type EventCalendarResource,
  type OccurrenceMove,
} from "./event-calendar.ts";

export {
  parseIcs,
  toIcs,
  type AttendeeResponse,
  type AttendeeRole,
  type CalendarAttendee,
  type CalendarEventStatus,
  type IcsEvent,
  type IcsSource,
  type IcsTodo,
  type IcsTodoStatus,
  type ParsedIcs,
  type ToIcsOptions,
} from "./ics.ts";

export {
  eventJsonLd,
  reservationJsonLd,
  type EventJsonLdInput,
  type EventJsonLdLocation,
  type EventJsonLdStatus,
  type ReservationJsonLdInput,
  type ReservationJsonLdStatus,
} from "./json-ld.ts";

export {
  expandOccurrences,
  splitRule,
  type CalendarEvent,
  type CalendarOccurrence,
  type OccurrenceOptions,
  type OccurrenceRange,
  type SplitRuleOptions,
  type SplitRules,
} from "./occurrences.ts";

export { createCalendarController } from "./client.ts";

export type {
  CalendarActions,
  CalendarController,
  CalendarControllerOptions,
  CalendarSnapshot,
} from "./client.ts";

export { calendarBlock } from "./manifest.ts";

export { calendarEvents } from "./events.ts";

export type { CalendarEvents } from "./events.ts";

export { calendarAlarmSchema, calendarEventInputSchema } from "./schemas.ts";

export type {
  CalendarAlarm,
  CalendarAlarmAction,
  CalendarDefaultAlarm,
  CalendarReminder,
} from "./alarms.ts";
