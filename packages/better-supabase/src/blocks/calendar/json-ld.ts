import type { JsonLd } from "../content/json-ld.ts";

import { nodeId } from "../content/json-ld.ts";

/**
 * Schema.org (version 30.1) `Event` and `Reservation` data for a page or an
 * email. Render either with `jsonLdScript` from
 * `better-supabase/blocks/content`.
 */

/** An event's `eventStatus`. */
export type EventJsonLdStatus =
  | "scheduled"
  | "cancelled"
  | "postponed"
  | "rescheduled";

/** Where an event happens: a place, an online URL, or both. */
export interface EventJsonLdLocation {
  /** The place's name. */
  readonly name?: string;
  /** A street address as one line, or a `PostalAddress` object. */
  readonly address?: string | JsonLd;
  /** The URL an online attendee joins at. */
  readonly url?: string;
}

export interface EventJsonLdInput {
  /** The node's `@id`. Default `url` with `#event`. */
  readonly id?: string;
  readonly name: string;
  readonly startsAt: Temporal.Instant;
  readonly endsAt?: Temporal.Instant;
  /**
   * The zone the times are written in, with their offset. Default `UTC`. An
   * all-day event writes its dates in this zone.
   */
  readonly tz?: string;
  /** Writes `startDate` and `endDate` as dates; `endsAt` is exclusive. */
  readonly allDay?: boolean;
  readonly description?: string;
  /** The event's page. */
  readonly url?: string;
  readonly image?: string | readonly string[];
  /** Default `scheduled`. */
  readonly status?: EventJsonLdStatus;
  /**
   * The start before a postponement or a new date. Schema.org asks for it with
   * `postponed` and `rescheduled`.
   */
  readonly previousStartsAt?: Temporal.Instant;
  readonly location?: EventJsonLdLocation;
  /** A person's or an organization's name, or the object itself. */
  readonly organizer?: string | JsonLd;
  /** Offers, performers and anything else to merge in. */
  readonly extra?: JsonLd;
}

const STATUS: Readonly<Record<EventJsonLdStatus, string>> = {
  scheduled: "https://schema.org/EventScheduled",
  cancelled: "https://schema.org/EventCancelled",
  postponed: "https://schema.org/EventPostponed",
  rescheduled: "https://schema.org/EventRescheduled",
};

/** An ISO 8601 date-time with the offset of `tz`, or a date for all-day. */
function when(
  instant: Temporal.Instant,
  tz: string,
  allDay: boolean,
  exclusiveEnd = false,
): string {
  const zoned = instant.toZonedDateTimeISO(tz);

  if (allDay) {
    // An all-day end is the next midnight; Schema.org wants the last day.
    return (exclusiveEnd ? zoned.subtract({ days: 1 }) : zoned)
      .toPlainDate()
      .toString();
  }

  return zoned.toString({ timeZoneName: "never", smallestUnit: "second" });
}

function place(location: EventJsonLdLocation): JsonLd[] {
  const out: JsonLd[] = [];

  if (location.name !== undefined || location.address !== undefined) {
    out.push({
      "@type": "Place",
      ...(location.name === undefined ? {} : { name: location.name }),
      ...(location.address === undefined
        ? {}
        : {
            address:
              typeof location.address === "string"
                ? location.address
                : { "@type": "PostalAddress", ...location.address },
          }),
    });
  }

  if (location.url !== undefined) {
    out.push({ "@type": "VirtualLocation", url: location.url });
  }

  return out;
}

function attendanceMode(locations: readonly JsonLd[]): string {
  const online = locations.some((item) => item["@type"] === "VirtualLocation");
  const offline = locations.some((item) => item["@type"] === "Place");

  return online && offline
    ? "https://schema.org/MixedEventAttendanceMode"
    : online
      ? "https://schema.org/OnlineEventAttendanceMode"
      : "https://schema.org/OfflineEventAttendanceMode";
}

function party(value: string | JsonLd, type: string): JsonLd {
  return typeof value === "string" ? { "@type": type, name: value } : value;
}

/** The event without `@context`, for nesting in a reservation. */
function eventNode(input: EventJsonLdInput): JsonLd {
  const tz = input.tz ?? "UTC";
  const allDay = input.allDay === true;
  const locations = input.location === undefined ? [] : place(input.location);
  const status = input.status ?? "scheduled";

  return {
    "@type": "Event",
    ...nodeId(input.id, input.url, "event"),
    name: input.name,
    startDate: when(input.startsAt, tz, allDay),
    ...(input.endsAt === undefined
      ? {}
      : { endDate: when(input.endsAt, tz, allDay, true) }),
    eventStatus: STATUS[status],
    eventAttendanceMode: attendanceMode(locations),
    ...(input.previousStartsAt !== undefined &&
    (status === "postponed" || status === "rescheduled")
      ? { previousStartDate: when(input.previousStartsAt, tz, allDay) }
      : {}),
    ...(locations.length === 0
      ? {}
      : { location: locations.length === 1 ? locations[0] : locations }),
    ...(input.description === undefined
      ? {}
      : { description: input.description }),
    ...(input.url === undefined ? {} : { url: input.url }),
    ...(input.image === undefined ? {} : { image: input.image }),
    ...(input.organizer === undefined
      ? {}
      : { organizer: party(input.organizer, "Organization") }),
    ...input.extra,
  };
}

/**
 * A Schema.org `Event` for a calendar event or a bookable session: dates with
 * the offset of `tz` (or plain dates for all-day), `eventStatus`,
 * `eventAttendanceMode` from the location, and `previousStartDate` for a
 * postponed or rescheduled event.
 */
export function eventJsonLd(input: EventJsonLdInput): JsonLd {
  return { "@context": "https://schema.org", ...eventNode(input) };
}

/** A reservation's `reservationStatus`. */
export type ReservationJsonLdStatus =
  | "confirmed"
  | "pending"
  | "cancelled"
  | "hold";

const RESERVATION_STATUS: Readonly<Record<ReservationJsonLdStatus, string>> = {
  confirmed: "https://schema.org/ReservationConfirmed",
  pending: "https://schema.org/ReservationPending",
  cancelled: "https://schema.org/ReservationCancelled",
  hold: "https://schema.org/ReservationHold",
};

export interface ReservationJsonLdInput {
  /** The node's `@id`. Default `url` with `#reservation`. */
  readonly id?: string;
  /** The booking's reference, such as its id or a short code. */
  readonly reservationId: string;
  readonly status: ReservationJsonLdStatus;
  /** Who the reservation is for: a name, or a `Person` object. */
  readonly underName: string | JsonLd;
  /**
   * What is reserved: an event, which makes this an `EventReservation`, or a
   * thing such as a resource, a service or a room.
   */
  readonly reservationFor: EventJsonLdInput | JsonLd;
  readonly bookingTime?: Temporal.Instant;
  readonly modifiedTime?: Temporal.Instant;
  /** The zone `bookingTime` and `modifiedTime` are written in. Default UTC. */
  readonly tz?: string;
  /** Who takes the reservation: a name, or an `Organization` object. */
  readonly provider?: string | JsonLd;
  /** A page where the holder can view or change it. */
  readonly url?: string;
  readonly extra?: JsonLd;
}

const isEventInput = (
  value: EventJsonLdInput | JsonLd,
): value is EventJsonLdInput =>
  typeof value.name === "string" &&
  typeof value.startsAt === "object" &&
  value.startsAt !== null;

/**
 * A Schema.org `Reservation` for a booking, or an `EventReservation` when
 * `reservationFor` is an event: `reservationId`, `reservationStatus`,
 * `underName` and what it is for, with the booking and change times.
 */
export function reservationJsonLd(input: ReservationJsonLdInput): JsonLd {
  const tz = input.tz ?? "UTC";
  const event = isEventInput(input.reservationFor);

  const reservedFor = isEventInput(input.reservationFor)
    ? eventNode(input.reservationFor)
    : input.reservationFor;

  return {
    "@context": "https://schema.org",
    "@type": event ? "EventReservation" : "Reservation",
    ...nodeId(input.id, input.url, "reservation"),
    reservationId: input.reservationId,
    reservationStatus: RESERVATION_STATUS[input.status],
    underName: party(input.underName, "Person"),
    reservationFor: reservedFor,
    ...(input.bookingTime === undefined
      ? {}
      : { bookingTime: when(input.bookingTime, tz, false) }),
    ...(input.modifiedTime === undefined
      ? {}
      : { modifiedTime: when(input.modifiedTime, tz, false) }),
    ...(input.provider === undefined
      ? {}
      : { provider: party(input.provider, "Organization") }),
    ...(input.url === undefined ? {} : { url: input.url }),
    ...input.extra,
  };
}
