import type { DbError } from "../../core/errors.ts";
import type {
  CalendarChangePage,
  CalendarSyncEventInput,
  CalendarSyncSource,
  ExternalCalendarEvent,
} from "./calendar-sync.ts";

import { dbError, dbErrorOfStatus } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { temporal } from "../../core/temporal-required.ts";
import { isRecord } from "../shared.ts";
import { SYNC_TOKEN_INVALID } from "./calendar-sync.ts";

const GOOGLE_CALENDAR_API = "https://www.googleapis.com/calendar/v3";

export interface GoogleCalendarSourceOptions {
  /**
   * The access token for each request, such as
   * `credentials.getToken(connection.credentialRef, { subject })`'s token.
   */
  readonly token: () => PromiseLike<string> | string;
  /** Default `globalThis.fetch`. */
  readonly fetch?: typeof globalThis.fetch;
  /** Default `https://www.googleapis.com/calendar/v3`. */
  readonly baseUrl?: string;
  /** Events per page, 1 to 2500. Default 250. */
  readonly pageSize?: number;
}

const DATE = /^(\d{4})-?(\d{2})-?(\d{2})$/u;
const COMPACT = /^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})(Z?)$/u;

const text = (value: unknown): string | undefined =>
  typeof value === "string" && value !== "" ? value : undefined;

/** A Google `start`, `end` or `originalStartTime` as an instant. */
function timeOf(
  value: unknown,
  tz: string,
):
  | {
      readonly at: Temporal.Instant;
      readonly allDay: boolean;
      readonly tz: string;
    }
  | undefined {
  if (!isRecord(value)) {
    return undefined;
  }

  const zone = text(value["timeZone"]) ?? tz;
  const dateTime = text(value["dateTime"]);
  const time = temporal();

  if (dateTime !== undefined) {
    return { at: time.Instant.from(dateTime), allDay: false, tz: zone };
  }

  const date = text(value["date"]);

  return date === undefined
    ? undefined
    : {
        at: time.PlainDate.from(date)
          .toZonedDateTime({ timeZone: zone })
          .toInstant(),
        allDay: true,
        tz: zone,
      };
}

/** The instants of an `EXDATE` line, in its `TZID` or `tz`. */
function exdatesOf(line: string, tz: string): Temporal.Instant[] {
  const colon = line.indexOf(":");
  const params = line.slice(0, colon).split(";");

  const zone =
    params.find((param) => param.startsWith("TZID="))?.slice(5) ?? tz;

  const time = temporal();

  return line
    .slice(colon + 1)
    .split(",")
    .flatMap((value) => {
      const compact = COMPACT.exec(value.trim());

      if (compact !== null) {
        const fields = {
          year: Number(compact[1]),
          month: Number(compact[2]),
          day: Number(compact[3]),
          hour: Number(compact[4]),
          minute: Number(compact[5]),
          second: Number(compact[6]),
        };

        return [
          time.ZonedDateTime.from({
            ...fields,
            timeZone: compact[7] === "Z" ? "UTC" : zone,
          }).toInstant(),
        ];
      }

      const date = DATE.exec(value.trim());

      return date === null
        ? []
        : [
            time.PlainDate.from({
              year: Number(date[1]),
              month: Number(date[2]),
              day: Number(date[3]),
            })
              .toZonedDateTime({ timeZone: zone })
              .toInstant(),
          ];
    });
}

/** One Google Calendar event resource as a change. */
export function googleCalendarEvent(
  value: unknown,
  calendarTz = "UTC",
): ExternalCalendarEvent | undefined {
  if (!isRecord(value)) {
    return undefined;
  }

  const id = text(value["id"]);

  if (id === undefined) {
    return undefined;
  }

  const etag = text(value["etag"]);
  const seriesId = text(value["recurringEventId"]);
  const original = timeOf(value["originalStartTime"], calendarTz);

  const base = {
    id,
    ...(etag === undefined ? {} : { etag }),
    ...(seriesId === undefined ? {} : { seriesId }),
    ...(original === undefined ? {} : { originalStart: original.at }),
  };

  if (value["status"] === "cancelled") {
    return { ...base, cancelled: true };
  }

  const start = timeOf(value["start"], calendarTz);
  const end = timeOf(value["end"], calendarTz);

  if (start === undefined || end === undefined) {
    return { ...base, cancelled: true };
  }

  const lines = Array.isArray(value["recurrence"])
    ? value["recurrence"].filter((line) => typeof line === "string")
    : [];

  const rrule = lines
    .find((line) => line.startsWith("RRULE:"))
    ?.slice("RRULE:".length);

  const exdates = lines
    .filter((line) => line.startsWith("EXDATE"))
    .flatMap((line) => exdatesOf(line, start.tz));

  const uid = text(value["iCalUID"]);
  const description = text(value["description"]);
  const location = text(value["location"]);

  const event: CalendarSyncEventInput = {
    ...(uid === undefined ? {} : { uid }),
    title: text(value["summary"]) ?? "Untitled",
    description: description ?? null,
    location: location ?? null,
    startsAt: start.at,
    endsAt: end.at,
    allDay: start.allDay,
    tz: start.tz,
    status: value["status"] === "tentative" ? "tentative" : "confirmed",
    ...(seriesId === undefined ? { rrule: rrule ?? null, exdates } : {}),
    transparency:
      value["transparency"] === "transparent" ? "transparent" : "opaque",
  };

  return { ...base, cancelled: false, event };
}

/** The error for a Google answer that isn't 2xx. */
function googleError(status: number, body: unknown): DbError {
  const message =
    isRecord(body) &&
    isRecord(body["error"]) &&
    typeof body["error"]["message"] === "string"
      ? body["error"]["message"]
      : `Google Calendar answered ${status}`;

  return status === 410
    ? dbError("stale", message, { hint: SYNC_TOKEN_INVALID })
    : dbErrorOfStatus(status, message, { hint: "CONNECTION_PROVIDER_FAILED" });
}

/**
 * A `CalendarSyncSource` over the Google Calendar API's `events.list`: a full
 * listing without a cursor, the changes since `nextSyncToken` with one, and
 * `CONNECTION_SYNC_TOKEN_INVALID` when Google answers 410 Gone. Deleted events
 * and cancelled instances of a series come back as cancelled changes.
 */
export function googleCalendarSource(
  options: GoogleCalendarSourceOptions,
): CalendarSyncSource {
  const base = options.baseUrl ?? GOOGLE_CALENDAR_API;
  const pageSize = Math.min(Math.max(options.pageSize ?? 250, 1), 2500);

  return {
    apiVersion: 1,
    listChanges: ({ resource, cursor, pageToken, signal }) =>
      AsyncResult.from(async () => {
        const url = new URL(
          `${base}/calendars/${encodeURIComponent(resource)}/events`,
        );

        url.searchParams.set("maxResults", String(pageSize));
        url.searchParams.set("showDeleted", "true");
        url.searchParams.set("singleEvents", "false");

        if (cursor !== undefined) {
          url.searchParams.set("syncToken", cursor);
        }

        if (pageToken !== undefined) {
          url.searchParams.set("pageToken", pageToken);
        }

        let response: Response;

        try {
          const token = await options.token();

          response = await (options.fetch ?? globalThis.fetch)(url, {
            headers: {
              authorization: `Bearer ${token}`,
              accept: "application/json",
            },
            ...(signal === undefined ? {} : { signal }),
          });
        } catch (cause) {
          return err(
            dbError(
              signal?.aborted === true ? "aborted" : "network",
              cause instanceof Error ? cause.message : String(cause),
            ),
          );
        }

        const body: unknown = await response.json().catch(() => null);

        if (!response.ok) {
          return err(googleError(response.status, body));
        }

        if (!isRecord(body)) {
          return err(
            dbError("unexpected", "Google Calendar sent no event list"),
          );
        }

        const tz = text(body["timeZone"]) ?? "UTC";

        const items = Array.isArray(body["items"])
          ? body["items"].flatMap((item) => {
              const change = googleCalendarEvent(item, tz);

              return change === undefined ? [] : [change];
            })
          : [];

        const nextPageToken = text(body["nextPageToken"]);
        const nextCursor = text(body["nextSyncToken"]);

        const page: CalendarChangePage = {
          items,
          ...(nextPageToken === undefined ? {} : { nextPageToken }),
          ...(nextCursor === undefined ? {} : { nextCursor }),
        };

        return ok(page);
      }),
  };
}
