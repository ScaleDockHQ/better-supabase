import type { BlockFields, FieldsOf } from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type {
  CountOptions,
  FacetOptions,
  RequiredTenantOption,
} from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { CalendarAlarm, CalendarDefaultAlarm } from "./alarms.ts";
import type {
  CalendarEventKind,
  CalendarTransparency,
  DefaultBreak,
  DefaultWorkingHours,
  FreeBusy,
  WeeklyHours,
  WorkingHours,
  WorkingHoursInput,
} from "./availability.ts";
import type { CalendarBootstrap } from "./bootstrap.ts";
import type { CalendarEventTarget } from "./calendar-items.ts";
import type {
  AttendeeResponse,
  AttendeeRole,
  CalendarAttendee,
  CalendarEventStatus,
} from "./ics.ts";
import type {
  CalendarEvent,
  CalendarOccurrence,
  OccurrenceOptions,
  OccurrenceRange,
} from "./occurrences.ts";

import {
  allWithFields,
  blockFields,
  extraOf,
  withFields,
} from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import {
  entityList,
  foundOrNotFound,
  noTenant,
  tenantOrOption,
} from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { AsyncResult, ok } from "../../core/result.ts";
import {
  blockCall,
  isRecord,
  oneOf,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { alarmOf, defaultAlarmOf, reminderOf } from "./alarms.ts";
import {
  CALENDAR_EVENT_KINDS,
  CALENDAR_TRANSPARENCIES,
  defaultWorkingHoursOf,
  freeBusyOf,
  workingHoursOf,
} from "./availability.ts";
import { bootstrapOf, calendarInfoOf } from "./bootstrap.ts";
import {
  copyOf,
  importItem,
  itemOf,
  withNormalRule,
} from "./calendar-items.ts";
import { parseIcs, toIcs } from "./ics.ts";
import { calendarListSurface, eventListSurface } from "./lists.ts";
import { expandOccurrences, splitRule } from "./occurrences.ts";

export interface CalendarOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> {
  /**
   * A Standard Schema for the event columns the app adds (columns the app's
   * schema files add to the table), keyed by column name. It types and parses
   * them on `events`, and validates them on `upsert` and the occurrence edits,
   * which return a `validation` error for a bad value.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Calendar<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly transport: BlockTransport;
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
}

export interface CalendarInfo {
  readonly id: string;
  readonly name: string;
  readonly tz: string;
  readonly color?: string;
  readonly ownerType?: string;
  readonly ownerId?: string;
  /** With the columns the app's schema files add: the calendar's own columns. */
  readonly fields?: Readonly<Record<string, unknown>>;
  readonly visibility?: CalendarVisibility;
  readonly description?: string;
  readonly rank?: string;
  readonly isDefault?: boolean;
}

export type CalendarVisibility = "shared" | "private";

/** What a calendar share link reads, for an app that renders the feed itself. */
export interface CalendarFeedData<F extends object = Record<never, never>> {
  readonly calendar: Pick<CalendarInfo, "id" | "name" | "tz" | "color">;
  /** The organization, with the organizations block. */
  readonly organization?: { readonly id: string; readonly name?: string };
  /** The member who created the link. */
  readonly createdBy?: string;
  /** With their reminders, attendees and extra columns. */
  readonly events: readonly (CalendarEvent & F)[];
}

/** What a `calendar_user` share link reads: every calendar its user reads. */
export interface CalendarUserFeedData<F extends object = Record<never, never>> {
  readonly userId: string;
  readonly organization?: { readonly id: string; readonly name?: string };
  readonly calendars: readonly Pick<
    CalendarInfo,
    "id" | "name" | "tz" | "color"
  >[];
  readonly events: readonly (CalendarEvent & F)[];
}

export type CalendarGrantRole = "viewer" | "editor";

export interface CalendarGrant {
  readonly userId: string;
  readonly role: CalendarGrantRole;
}

export interface CalendarAttributes {
  readonly name?: string;
  readonly tz?: string;
  readonly color?: string | null;
  readonly visibility?: CalendarVisibility;
  readonly description?: string | null;
  readonly rank?: string | null;
  readonly isDefault?: boolean;
}

export interface CalendarAttendeeInput {
  readonly email?: string;
  readonly name?: string;
  readonly userId?: string;
  readonly role?: AttendeeRole;
  readonly subjectType?: string;
  readonly subjectId?: string;
  readonly organizer?: boolean;
  readonly optional?: boolean;
}

/** The fields of an event to write. Fields left out keep their value on update. */
export interface CalendarEventInput {
  readonly title?: string;
  readonly description?: string | null;
  readonly location?: string | null;
  readonly startsAt?: Temporal.Instant;
  readonly endsAt?: Temporal.Instant;
  readonly allDay?: boolean;
  readonly tz?: string;
  readonly status?: CalendarEventStatus;
  /** An RFC 5545 `RRULE` value, or `null` to end the recurrence. */
  readonly rrule?: string | null;
  readonly exdates?: readonly Temporal.Instant[];
  readonly rdates?: readonly Temporal.Instant[];
  readonly visibility?: "public" | "private";
  readonly subjectType?: string | null;
  readonly subjectId?: string | null;
  readonly color?: string | null;
  /** Default `event`. */
  readonly kind?: CalendarEventKind;
  /** Default `opaque`; `transparent` events don't make anyone busy. */
  readonly transparency?: CalendarTransparency;
  /**
   * On an `out_of_office` or `focus_time` block: decline the owner's open
   * invitations to single events it covers, and new ones. Default `false`.
   */
  readonly autoDecline?: boolean;
  /**
   * Replaces the event's alarms (`VALARM`), which every reader of the event
   * gets in exports and feeds. Left out, they stay as they are.
   */
  readonly alarms?: readonly CalendarAlarm[];
  /** Only on insert. Default the new id. */
  readonly uid?: string;
}

export interface CalendarOccurrenceRef {
  readonly seriesId: string;
  readonly originalStart: Temporal.Instant;
}

export interface CalendarSaveOptions {
  /**
   * The user a new event is created by and owned by, for a server that saves on
   * a user's behalf. Only the service role may name a user other than the
   * caller.
   */
  readonly actor?: string;
}

export interface SavedCalendarEvent {
  readonly id: string;
  readonly uid: string;
  readonly created: boolean;
}

export interface CalendarImport {
  readonly created: number;
  readonly updated: number;
  /** Events without a UID or DTSTART, and overrides of an unknown series. */
  readonly skipped: number;
}

/** `F` is the extra event fields `options.fields` describes. */
export interface Calendar<F extends object = Record<never, never>> {
  createCalendar(input: {
    organizationId: string;
    name: string;
    options?:
      | ({
          readonly tz?: string;
          readonly ownerType?: string;
          readonly ownerId?: string;
          /**
           * With the columns the app's schema files add: values for those
           * columns.
           */
          readonly fields?: Readonly<Record<string, unknown>>;
        } & Omit<CalendarAttributes, "name" | "tz">)
      | undefined;
  }): AsyncResult<{ readonly id: string }>;
  updateCalendar(input: {
    id: string;
    attributes: CalendarAttributes;
  }): AsyncResult<boolean>;
  deleteCalendar(id: string): AsyncResult<boolean>;
  /**
   * One keyset page of the organization's calendars by name. `filters` takes
   * `ownerType`; `q` matches the name (ADR 1077).
   */
  pageCalendars(
    options: PageOptions & RequiredTenantOption,
  ): AsyncResult<ListPage<CalendarInfo>>;
  /** Counts per `ownerType` for the page's `q` and filters. */
  calendarFacets(
    options: FacetOptions & RequiredTenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many calendars match the page's `q` and filters. */
  countCalendars(
    options: CountOptions & RequiredTenantOption,
  ): AsyncResult<Count>;
  /** One calendar, or a `not_found` error. */
  getCalendar(calendarId: string): AsyncResult<CalendarInfo>;
  /**
   * One keyset page of the stored events the caller reads, the earliest start
   * first: single events, series and their overrides, as `events` returns them.
   * `filters` takes `calendarId`, `status`, `subjectType`, `subjectId`, `from`
   * and `to` (an instant); `q` matches the title and location. Series stay
   * unexpanded: `occurrences` expands them (ADR 1077).
   */
  page(options?: PageOptions): AsyncResult<ListPage<CalendarEvent & F>>;
  /** Counts per `status` or `calendarId` for the page's `q` and filters. */
  facets(options?: FacetOptions): AsyncResult<readonly FacetResult[]>;
  /** How many events match the page's `q` and filters. */
  count(options?: CountOptions): AsyncResult<Count>;
  /** One event, or a `not_found` error. */
  getEvent(eventId: string): AsyncResult<CalendarEvent & F>;
  /**
   * What a calendar page reads, in one call: the organization's calendars, the
   * occurrences in `range` (series expanded), those in `upcoming` when given
   * and the caller's reminders on events. `reminders` is empty without the
   * reminders block or the right to manage reminders.
   */
  bootstrap(
    input: {
      organizationId: string;
      range: OccurrenceRange;
      upcoming?: OccurrenceRange | undefined;
    } & OccurrenceOptions,
  ): AsyncResult<CalendarBootstrap>;
  /**
   * Inserts an event, or updates the one with `id`. Keys besides the input's
   * own are the event's extra columns. A new event with `recurrenceId` and
   * `originalStart` overrides that occurrence of the series.
   */
  upsert(
    input: {
      calendarId: string;
      input: CalendarEventInput & Partial<F> & CalendarEventTarget;
    } & CalendarSaveOptions,
  ): AsyncResult<SavedCalendarEvent>;
  /** With `options.defaultAlarms`: the alarms a new event of the calendar gets. */
  defaultAlarms(calendarId: string): AsyncResult<CalendarDefaultAlarm[]>;
  /**
   * With `options.defaultAlarms`: replaces the calendar's default alarms, for
   * events saved from now on. Needs the right to manage the calendar.
   */
  setDefaultAlarms(input: {
    calendarId: string;
    alarms: readonly CalendarDefaultAlarm[];
  }): AsyncResult<CalendarDefaultAlarm[]>;
  /**
   * Removes an event for good, with its overrides. Set its `status` to
   * `cancelled` instead to keep it in the calendar.
   */
  purge(eventId: string): AsyncResult<boolean>;
  /** The rows that can fall in the range: events, series and their overrides. */
  events(input: {
    calendarIds: readonly string[];
    range: OccurrenceRange;
  }): AsyncResult<(CalendarEvent & F)[]>;
  /** The occurrences in the range, series expanded. */
  occurrences(
    input: {
      calendarIds: readonly string[];
      range: OccurrenceRange;
    } & OccurrenceOptions,
  ): AsyncResult<CalendarOccurrence[]>;
  /** Changes one occurrence: an override for a series, else the event. */
  editOccurrence(input: {
    occurrence: CalendarOccurrence;
    changes: CalendarEventInput & Partial<F>;
  }): AsyncResult<SavedCalendarEvent>;
  /**
   * Changes an occurrence and every later one: splits the series, unless the
   * occurrence is its first. Pass `rrule` when the change moves the weekday.
   */
  editFollowing(input: {
    occurrence: CalendarOccurrence;
    changes: CalendarEventInput & Partial<F>;
  }): AsyncResult<{ readonly id: string }>;
  /** Removes one occurrence of a series (an `EXDATE`), or a single event. */
  cancelOccurrence(
    occurrence: CalendarOccurrence | CalendarOccurrenceRef,
  ): AsyncResult<boolean>;
  setAttendee(input: {
    eventId: string;
    attendee: CalendarAttendeeInput;
  }): AsyncResult<boolean>;
  removeAttendee(input: {
    eventId: string;
    email: string;
  }): AsyncResult<boolean>;
  removeAttendeeById(attendeeId: string): AsyncResult<boolean>;
  setGrant(input: {
    calendarId: string;
    userId: string;
    role: CalendarGrantRole;
  }): AsyncResult<boolean>;
  removeGrant(input: {
    calendarId: string;
    userId: string;
  }): AsyncResult<boolean>;
  grants(calendarId: string): AsyncResult<CalendarGrant[]>;
  /** The signed-in user answers an invitation. */
  respond(input: {
    eventId: string;
    response: AttendeeResponse;
  }): AsyncResult<boolean>;
  /** Upserts the events of an iCalendar file by UID. */
  importIcs(input: {
    calendarId: string;
    text: string;
  }): AsyncResult<CalendarImport>;
  /** The calendar's events as an iCalendar file. */
  exportIcs(input: {
    calendar: CalendarInfo;
    range?: OccurrenceRange | undefined;
  }): AsyncResult<string>;
  /**
   * The iCalendar feed of a share link to a calendar (`subjectType:
   * "calendar"`), or `null` when the token is unknown, revoked or expired.
   */
  feed(token: string): AsyncResult<string | null>;
  userFeed(token: string): AsyncResult<string | null>;
  /**
   * What `feed` serializes, parsed: the calendar with its colour, the
   * organization, the link's creator and the events with their reminders and
   * extra columns, or `null` for an unknown, revoked or expired token.
   */
  feedData(token: string): AsyncResult<CalendarFeedData<F> | null>;
  /** What `userFeed` serializes, parsed. */
  userFeedData(token: string): AsyncResult<CalendarUserFeedData<F> | null>;
  /** Replaces a member's weekly working hours. Returns how many stretches. */
  setWorkingHours(input: {
    organizationId: string;
    input: WorkingHoursInput;
  }): AsyncResult<number>;
  /** The working hours of the members that set them (all when omitted). */
  workingHours(input: {
    organizationId: string;
    userIds?: readonly string[] | undefined;
    /** With `workingHours.owner: "employee"`. */
    employeeIds?: readonly string[] | undefined;
  }): AsyncResult<WorkingHours[]>;
  /**
   * Replaces the organization's default week (`workingHours.defaults`), which
   * free/busy uses for people without hours of their own. Unpaid breaks come
   * off it. Needs calendar manage. Returns how many stretches.
   */
  setDefaultWorkingHours(input: {
    organizationId: string;
    tz: string;
    hours: readonly WeeklyHours[];
    breaks?: readonly DefaultBreak[] | undefined;
  }): AsyncResult<number>;
  /** The organization's default week, or `null` without one. */
  defaultWorkingHours(
    organizationId: string,
  ): AsyncResult<DefaultWorkingHours | null>;
  /**
   * When each member is busy in the range (at most 62 days, 100 members):
   * events on calendars they own, invitations they haven't declined,
   * out-of-office and focus-time blocks, and approved leave. It returns ranges,
   * never titles.
   */
  freeBusy(input: {
    organizationId: string;
    userIds: readonly string[];
    range: OccurrenceRange;
  }): AsyncResult<FreeBusy[]>;
}

const ROLES: readonly AttendeeRole[] = [
  "chair",
  "required",
  "optional",
  "non-participant",
];

const RESPONSES: readonly AttendeeResponse[] = [
  "needs-action",
  "accepted",
  "declined",
  "tentative",
];

const STATUSES: readonly CalendarEventStatus[] = [
  "confirmed",
  "tentative",
  "cancelled",
];

function attendeeOf(value: Record<string, unknown>): CalendarAttendee {
  const text = (key: string) => {
    const found = optionalText(value[key]);

    return found === undefined ? {} : { [key]: found };
  };

  const flag = (key: string) =>
    typeof value[key] === "boolean" ? { [key]: value[key] } : {};

  return {
    email: optionalText(value["email"]) ?? "",
    ...text("name"),
    ...text("userId"),
    role: oneOf(value["role"], ROLES, "required"),
    response: oneOf(value["response"], RESPONSES, "needs-action"),
    ...text("id"),
    ...text("subjectType"),
    ...text("subjectId"),
    ...flag("organizer"),
    ...flag("optional"),
  };
}

function feedCalendarOf(
  value: unknown,
): Pick<CalendarInfo, "id" | "name" | "tz" | "color"> {
  const row = recordOf(value, "calendar feed");
  const color = optionalText(row["color"]);

  return {
    id: textOf(row["id"]),
    name: textOf(row["name"]),
    tz: optionalText(row["tz"]) ?? "UTC",
    ...(color === undefined ? {} : { color }),
  };
}

function feedOrganizationOf(
  value: unknown,
): { readonly id: string; readonly name?: string } | undefined {
  if (!isRecord(value)) {
    return undefined;
  }

  const name = optionalText(value["name"]);

  return { id: textOf(value["id"]), ...(name === undefined ? {} : { name }) };
}

/** A `list_calendar_events` or `calendar_feed` row as an event. */
export function calendarEventOf(value: unknown): CalendarEvent {
  const row = recordOf(value, "calendar event");

  const text = (key: string) => {
    const found = optionalText(row[key]);

    return found === undefined ? {} : { [key]: found };
  };

  const originalStart = optionalInstant(row["originalStart"]);
  const updatedAt = optionalInstant(row["updatedAt"]);
  const exdates = Array.isArray(row["exdates"]) ? row["exdates"] : [];
  const rdates = Array.isArray(row["rdates"]) ? row["rdates"] : undefined;

  return {
    id: textOf(row["id"]),
    calendarId: textOf(row["calendarId"]),
    uid: textOf(row["uid"]),
    title: optionalText(row["title"]) ?? "",
    ...text("description"),
    ...text("location"),
    startsAt: requiredInstant(row["startsAt"], "startsAt"),
    endsAt: requiredInstant(row["endsAt"], "endsAt"),
    allDay: row["allDay"] === true,
    tz: optionalText(row["tz"]) ?? "UTC",
    status: oneOf(row["status"], STATUSES, "confirmed"),
    ...text("rrule"),
    exdates: exdates.map((date) => requiredInstant(date, "exdate")),
    ...text("recurrenceId"),
    ...(originalStart === undefined ? {} : { originalStart }),
    ...text("subjectType"),
    ...text("subjectId"),
    ...text("color"),
    ...(row["kind"] === undefined
      ? {}
      : { kind: oneOf(row["kind"], CALENDAR_EVENT_KINDS, "event") }),
    ...(row["transparency"] === undefined
      ? {}
      : {
          transparency: oneOf(
            row["transparency"],
            CALENDAR_TRANSPARENCIES,
            "opaque",
          ),
        }),
    ...(typeof row["autoDecline"] === "boolean"
      ? { autoDecline: row["autoDecline"] }
      : {}),
    attendees: recordsOf(row["attendees"], "attendees").map(attendeeOf),
    reminders: recordsOf(row["reminders"], "reminders").map(reminderOf),
    ...(row["alarms"] === undefined
      ? {}
      : { alarms: recordsOf(row["alarms"], "alarms").map(alarmOf) }),
    ...(updatedAt === undefined ? {} : { updatedAt }),
    ...(rdates === undefined
      ? {}
      : { rdates: rdates.map((date) => requiredInstant(date, "rdate")) }),
    ...(row["visibility"] === undefined
      ? {}
      : {
          visibility: oneOf(
            row["visibility"],
            ["public", "private"] as const,
            "public",
          ),
        }),
    ...text("ownerId"),
  };
}

const INFINITE = { from: "-infinity", until: "infinity" } as const;

function attributesOf(
  input: Omit<CalendarAttributes, "name" | "tz">,
): Record<string, unknown> {
  const attrs: Record<string, unknown> = {};

  for (const key of [
    "color",
    "visibility",
    "description",
    "rank",
    "isDefault",
  ] as const) {
    if (input[key] !== undefined) {
      attrs[key] = input[key];
    }
  }

  return attrs;
}

/** The keys of an event write the block types itself. */
const EVENT_INPUT: ReadonlySet<string> = new Set([
  "id",
  "title",
  "description",
  "location",
  "startsAt",
  "endsAt",
  "allDay",
  "tz",
  "status",
  "rrule",
  "exdates",
  "rdates",
  "visibility",
  "subjectType",
  "subjectId",
  "color",
  "kind",
  "transparency",
  "autoDecline",
  "alarms",
  "uid",
  "recurrenceId",
  "originalStart",
]);

export function createCalendar<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: CalendarOptions<S>): Calendar<FieldsOf<S>> {
  type F = FieldsOf<S>;

  const call = blockCall(options.transport, options.schema, options.mappers);
  const fields: BlockFields<F> = blockFields(options.fields, "event fields");

  /** The item a write sends, with its extra fields validated. */
  const checked = (
    input: Parameters<typeof itemOf>[0],
  ): AsyncResult<Record<string, unknown>> => {
    const normal = withNormalRule(input);

    return normal.ok
      ? AsyncResult.from(() =>
          fields.write(extraOf(normal.data, EVENT_INPUT)),
        ).map((extra) => ({ ...extra, ...itemOf(normal.data) }))
      : AsyncResult.err(normal.error);
  };

  const saved = (value: unknown): SavedCalendarEvent => {
    const row = recordOf(value, "upsert_calendar_event");

    return {
      id: textOf(row["id"]),
      uid: textOf(row["uid"]),
      created: row["created"] === true,
    };
  };

  const save = ({
    calendarId,
    input,
    ...saveOptions
  }: {
    calendarId: string;
    input: Parameters<typeof itemOf>[0];
  } & CalendarSaveOptions): AsyncResult<SavedCalendarEvent> =>
    checked(input).andThen((item) =>
      call(
        "upsert_calendar_event",
        {
          calendar_id: calendarId,
          item,
          ...(saveOptions.actor === undefined
            ? {}
            : { actor: saveOptions.actor }),
        },
        saved,
      ),
    );

  const defaultAlarmsOf = (value: unknown): CalendarDefaultAlarm[] =>
    recordsOf(value, "calendar default alarms").map(defaultAlarmOf);

  const list = ({
    calendarIds,
    range,
  }: {
    calendarIds: readonly string[];
    range: OccurrenceRange | typeof INFINITE;
  }): AsyncResult<(CalendarEvent & F)[]> =>
    call(
      "list_calendar_events",
      {
        calendar_ids: [...calendarIds],
        range_start: range.from.toString(),
        range_end: range.until.toString(),
      },
      (value) =>
        recordsOf(value, "list_calendar_events").map(
          (raw) => [raw, calendarEventOf(raw)] as const,
        ),
    ).andThen((rows) => allWithFields(fields, rows));

  const feedEvents = (
    value: unknown,
    fn: string,
  ): AsyncResult<(CalendarEvent & F)[]> =>
    AsyncResult.from(() =>
      allWithFields(
        fields,
        recordsOf(value, fn).map((raw) => [raw, calendarEventOf(raw)] as const),
      ),
    );

  const eventPages = entityList<readonly [unknown, CalendarEvent]>({
    entity: "calendar event",
    surface: eventListSurface,
    call,
    tenant: noTenant,
    fn: "page_calendar_events",
    rowOf: (raw) => [raw, calendarEventOf(raw)] as const,
  });

  const calendarPages = entityList<CalendarInfo, RequiredTenantOption>({
    entity: "calendar",
    surface: calendarListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_calendars",
    rowOf: (raw) => calendarInfoOf(raw),
  });

  const client: Calendar<F> = {
    page: (pageOptions) =>
      eventPages
        .page(pageOptions)
        .andThen((page) =>
          AsyncResult.from(() => allWithFields(fields, page.items)).map(
            (items) => ({ ...page, items }),
          ),
        ),
    facets: (facetOptions) => eventPages.facets(facetOptions),
    count: (countOptions) => eventPages.count(countOptions),
    getEvent: (eventId) =>
      call("get_calendar_event", { event_id: eventId }, (value) => value)
        .andThen((value) => foundOrNotFound("calendar event", value, eventId))
        .andThen((value) => withFields(fields, value, calendarEventOf(value))),
    pageCalendars: calendarPages.page,
    calendarFacets: calendarPages.facets,
    countCalendars: calendarPages.count,
    getCalendar: (calendarId) =>
      call("get_calendar", { calendar_id: calendarId }, (value) =>
        isRecord(value) ? calendarInfoOf(value) : undefined,
      ).andThen((calendar) =>
        foundOrNotFound("calendar", calendar, calendarId),
      ),
    createCalendar: ({ organizationId, name, options: extra = {} }) => {
      const attrs = attributesOf(extra);

      return call(
        "create_calendar",
        {
          tenant: organizationId,
          name,
          tz: extra.tz ?? "UTC",
          owner_type: extra.ownerType ?? null,
          owner_id: extra.ownerId ?? null,
          ...(extra.fields === undefined ? {} : { fields: extra.fields }),
          ...(Object.keys(attrs).length === 0 ? {} : { attrs }),
        },
        (value) => ({ id: textOf(recordOf(value, "create_calendar")["id"]) }),
      );
    },
    updateCalendar: ({ id, attributes }) =>
      call(
        "update_calendar",
        {
          calendar_id: id,
          attrs: {
            ...attributesOf(attributes),
            ...(attributes.name === undefined ? {} : { name: attributes.name }),
            ...(attributes.tz === undefined ? {} : { tz: attributes.tz }),
          },
        },
        (value) => value === true,
      ),
    deleteCalendar: (id) =>
      call("delete_calendar", { calendar_id: id }, (value) => value === true),
    bootstrap: ({ organizationId, range, upcoming, ...occurrenceOptions }) =>
      call(
        "calendar_bootstrap",
        {
          tenant: organizationId,
          range_start: range.from.toString(),
          range_end: range.until.toString(),
          ...(upcoming === undefined
            ? {}
            : {
                upcoming_start: upcoming.from.toString(),
                upcoming_end: upcoming.until.toString(),
              }),
        },
        (value) => recordOf(value, "calendar_bootstrap"),
      ).andThen((row) =>
        AsyncResult.from(() =>
          bootstrapOf(
            row,
            async ({ key, window }) => {
              const events = await allWithFields(
                fields,
                recordsOf(row[key], key).map(
                  (raw) => [raw, calendarEventOf(raw)] as const,
                ),
              );

              return events.ok
                ? ok(expandOccurrences(events.data, window, occurrenceOptions))
                : events;
            },
            { range, upcoming },
          ),
        ),
      ),
    upsert: save,
    defaultAlarms: (calendarId) =>
      call(
        "list_calendar_default_alarms",
        { calendar_id: calendarId },
        defaultAlarmsOf,
      ),
    setDefaultAlarms: ({ calendarId, alarms }) =>
      call(
        "set_calendar_default_alarms",
        {
          calendar_id: calendarId,
          alarms: alarms.map((alarm) => {
            const { id: _id, ...item } = alarm;

            return item;
          }),
        },
        defaultAlarmsOf,
      ),
    purge: (eventId) =>
      call(
        "purge_calendar_event",
        { event_id: eventId },
        (value) => value === true,
      ),
    events: list,
    occurrences: ({ calendarIds, range, ...occurrenceOptions }) =>
      list({ calendarIds, range }).map((events) =>
        expandOccurrences(events, range, occurrenceOptions),
      ),
    editOccurrence: ({ occurrence, changes }) => {
      const series = occurrence.series;

      if (!occurrence.recurring || series === undefined) {
        return save({
          calendarId: occurrence.event.calendarId,
          input: { ...changes, id: occurrence.event.id },
        });
      }

      if (occurrence.event.recurrenceId !== undefined) {
        return save({
          calendarId: occurrence.event.calendarId,
          input: { ...changes, id: occurrence.event.id },
        });
      }

      return save({
        calendarId: series.calendarId,
        input: {
          ...copyOf(series),
          startsAt: occurrence.start,
          endsAt: occurrence.end,
          ...changes,
          rrule: null,
          exdates: [],
          ...(series.rdates === undefined ? {} : { rdates: [] }),
          recurrenceId: series.id,
          originalStart: occurrence.originalStart,
        },
      });
    },
    editFollowing: ({ occurrence, changes }) => {
      const series = occurrence.series;

      if (!occurrence.recurring || series?.rrule === undefined) {
        return save({
          calendarId: occurrence.event.calendarId,
          input: { ...changes, id: occurrence.event.id },
        }).map(({ id }) => ({ id }));
      }

      if (occurrence.originalStart.equals(series.startsAt)) {
        return save({
          calendarId: series.calendarId,
          input: { ...changes, id: series.id },
        }).map(({ id }) => ({ id }));
      }

      let rules: ReturnType<typeof splitRule>;

      try {
        rules = splitRule(
          series.rrule,
          series.startsAt.toZonedDateTimeISO(series.tz),
          occurrence.originalStart,
          { allDay: series.allDay },
        );
      } catch (cause) {
        return AsyncResult.err(
          dbError(
            "invalid_input",
            cause instanceof Error ? cause.message : String(cause),
            { hint: "CALENDAR_SPLIT_INVALID" },
          ),
        );
      }

      const length = series.endsAt.since(series.startsAt);

      return checked({
        ...copyOf(series),
        startsAt: occurrence.originalStart,
        endsAt: occurrence.originalStart.add(length),
        rrule: rules.after,
        ...changes,
      }).andThen((item) =>
        call(
          "split_calendar_event",
          {
            event_id: series.id,
            split_at: occurrence.originalStart.toString(),
            before_rrule: rules.before,
            item,
          },
          (value) => ({
            id: textOf(recordOf(value, "split_calendar_event")["id"]),
          }),
        ),
      );
    },
    cancelOccurrence: (occurrence) => {
      if ("seriesId" in occurrence) {
        return call(
          "cancel_calendar_occurrence",
          {
            event_id: occurrence.seriesId,
            original_starts_at: occurrence.originalStart.toString(),
          },
          (value) => value === true,
        );
      }

      const series = occurrence.series;

      if (!occurrence.recurring || series === undefined) {
        return call(
          "purge_calendar_event",
          { event_id: occurrence.event.id },
          (value) => value === true,
        );
      }

      return call(
        "cancel_calendar_occurrence",
        {
          event_id: series.id,
          original_starts_at: occurrence.originalStart.toString(),
        },
        (value) => value === true,
      );
    },
    setAttendee: ({ eventId, attendee }) =>
      attendee.email === undefined ||
      attendee.subjectType !== undefined ||
      attendee.subjectId !== undefined ||
      attendee.organizer !== undefined ||
      attendee.optional !== undefined
        ? call(
            "set_calendar_attendee",
            { event_id: eventId, attendee: { ...attendee } },
            (value) => isRecord(value) && typeof value["id"] === "string",
          )
        : call(
            "set_calendar_attendee",
            {
              event_id: eventId,
              email: attendee.email,
              name: attendee.name ?? null,
              user_id: attendee.userId ?? null,
              role: attendee.role ?? "required",
            },
            (value) => value === true,
          ),
    removeAttendee: ({ eventId, email }) =>
      call(
        "delete_calendar_attendee",
        { event_id: eventId, email },
        (value) => value === true,
      ),
    removeAttendeeById: (attendeeId) =>
      call(
        "delete_calendar_attendee",
        { attendee_id: attendeeId },
        (value) => value === true,
      ),
    setGrant: ({ calendarId, userId, role }) =>
      call(
        "set_calendar_grant",
        { calendar_id: calendarId, user_id: userId, role },
        (value) => value === true,
      ),
    removeGrant: ({ calendarId, userId }) =>
      call(
        "delete_calendar_grant",
        { calendar_id: calendarId, user_id: userId },
        (value) => value === true,
      ),
    grants: (calendarId) =>
      call("list_calendar_grants", { calendar_id: calendarId }, (value) =>
        recordsOf(value, "list_calendar_grants").map((row) => ({
          userId: textOf(row["userId"]),
          role: oneOf(row["role"], ["viewer", "editor"] as const, "viewer"),
        })),
      ),
    respond: ({ eventId, response }) =>
      call(
        "respond_calendar_event",
        { event_id: eventId, response },
        (value) => value === true,
      ),
    importIcs: ({ calendarId, text }) => {
      const parsed = parseIcs(text);

      return call(
        "import_calendar_events",
        {
          calendar_id: calendarId,
          source: { events: parsed.events.map(importItem) },
        },
        (value) => {
          const row = recordOf(value, "import_calendar_events");

          return {
            created: Number(row["created"] ?? 0),
            updated: Number(row["updated"] ?? 0),
            skipped: Number(row["skipped"] ?? 0) + parsed.skipped,
          };
        },
      );
    },
    exportIcs: ({ calendar, range }) =>
      list({ calendarIds: [calendar.id], range: range ?? INFINITE }).map(
        (events) => toIcs(events, { name: calendar.name, tz: calendar.tz }),
      ),
    feed: (token) =>
      client
        .feedData(token)
        .map((data) =>
          data === null
            ? null
            : toIcs(data.events, {
                name: data.calendar.name,
                tz: data.calendar.tz,
              }),
        ),
    userFeed: (token) =>
      client
        .userFeedData(token)
        .map((data) => (data === null ? null : toIcs(data.events))),
    feedData: (token) =>
      call("calendar_feed", { token }, (value) => value).andThen((value) => {
        if (value === null || value === undefined) {
          return AsyncResult.ok(null);
        }

        const row = recordOf(value, "calendar_feed");
        const organization = feedOrganizationOf(row["organization"]);
        const createdBy = optionalText(row["createdBy"]);

        return feedEvents(row["events"], "calendar_feed").map((events) => ({
          calendar: feedCalendarOf(row["calendar"]),
          ...(organization === undefined ? {} : { organization }),
          ...(createdBy === undefined ? {} : { createdBy }),
          events,
        }));
      }),
    userFeedData: (token) =>
      call("calendar_user_feed", { token }, (value) => value).andThen(
        (value) => {
          if (value === null || value === undefined) {
            return AsyncResult.ok(null);
          }

          const row = recordOf(value, "calendar_user_feed");
          const organization = feedOrganizationOf(row["organization"]);

          return feedEvents(row["events"], "calendar_user_feed").map(
            (events) => ({
              userId: textOf(row["userId"]),
              ...(organization === undefined ? {} : { organization }),
              calendars: recordsOf(row["calendars"], "calendar_user_feed").map(
                feedCalendarOf,
              ),
              events,
            }),
          );
        },
      ),
    setWorkingHours: ({ organizationId, input }) =>
      call(
        "set_calendar_working_hours",
        {
          tenant: organizationId,
          user_id: input.userId ?? null,
          tz: input.tz,
          hours: input.hours.map((hour) => ({ ...hour })),
          ...(input.employeeId === undefined
            ? {}
            : { employee_id: input.employeeId }),
        },
        (value) => Number(value ?? 0),
      ),
    workingHours: ({ organizationId, userIds, employeeIds }) =>
      call(
        "list_calendar_working_hours",
        {
          tenant: organizationId,
          user_ids: userIds === undefined ? null : [...userIds],
          ...(employeeIds === undefined
            ? {}
            : { employee_ids: [...employeeIds] }),
        },
        workingHoursOf,
      ),
    setDefaultWorkingHours: ({ organizationId, tz, hours, breaks }) =>
      call(
        "set_calendar_default_hours",
        {
          tenant: organizationId,
          tz,
          hours: hours.map((hour) => ({ ...hour })),
          breaks: (breaks ?? []).map((item) => ({ ...item })),
        },
        (value) => Number(value ?? 0),
      ),
    defaultWorkingHours: (organizationId) =>
      call(
        "get_calendar_default_hours",
        { tenant: organizationId },
        defaultWorkingHoursOf,
      ),
    freeBusy: ({ organizationId, userIds, range }) =>
      call(
        "calendar_free_busy",
        {
          tenant: organizationId,
          user_ids: [...userIds],
          range_start: range.from.toString(),
          range_end: range.until.toString(),
        },
        freeBusyOf,
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "calendar",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
