import type { IcsSource } from "../calendar/ics.ts";
import type {
  LeaveFeed,
  LeaveFeedBusy,
  LeaveFeedEntry,
  LeavePartial,
} from "./leave.ts";

import { toIcs } from "../calendar/ics.ts";

export interface LeaveFeedIcsOptions {
  /** `X-WR-CALNAME`. Default the team's or the organization's name. */
  readonly name?: string;
  /**
   * The zone the leave days are in, and `X-WR-TIMEZONE`. Default `UTC`, which
   * keeps a day a day for every subscriber.
   */
  readonly tz?: string;
  /**
   * The domain in each `UID`, `leave-<request id>@<domain>`, so a calendar
   * updates the entry it has. Default `better-supabase.local`.
   */
  readonly domain?: string;
  /** The title of leave without a name or a type. Default `Out of office`. */
  readonly label?: string;
  readonly prodId?: string;
  readonly now?: Temporal.Instant;
}

const PART: Readonly<Record<LeavePartial, string | undefined>> = {
  full: undefined,
  morning: "morning",
  afternoon: "afternoon",
  hours: "hours",
};

function part(entry: LeaveFeedEntry | LeaveFeedBusy): string | undefined {
  const parts = [
    entry.startPart === undefined
      ? undefined
      : PART[entry.startPart] && `starts ${PART[entry.startPart]}`,
    entry.endPart === undefined
      ? undefined
      : PART[entry.endPart] && `ends ${PART[entry.endPart]}`,
  ].filter((item) => item !== undefined);

  if (parts.length > 0) {
    return parts.join(", ");
  }

  return PART[entry.partial];
}

function leaveEvent(
  entry: LeaveFeedEntry | LeaveFeedBusy,
  options: LeaveFeedIcsOptions,
): IcsSource {
  const tz = options.tz ?? "UTC";
  const type = "type" in entry ? entry.type : undefined;
  const label = options.label ?? "Out of office";
  const title = [entry.name, type ?? label].filter(Boolean).join(": ");
  const note = part(entry);

  return {
    uid: `leave-${entry.id}@${options.domain ?? "better-supabase.local"}`,
    title,
    ...(note === undefined ? {} : { description: note }),
    // All-day: DTEND is the day after the last day (RFC 5545 3.6.1).
    startsAt: entry.startsOn.toZonedDateTime({ timeZone: tz }).toInstant(),
    endsAt: entry.endsOn
      .add({ days: 1 })
      .toZonedDateTime({ timeZone: tz })
      .toInstant(),
    allDay: true,
    tz,
    status: "confirmed",
    // Someone else's leave doesn't block the subscriber's own time.
    transparency: "transparent",
    exdates: [],
    updatedAt: entry.updatedAt,
  };
}

/**
 * A leave feed as an iCalendar file through `toIcs`: one all-day event per
 * request, from its first day to the day after its last (DTEND is exclusive),
 * with a `UID` that stays the same across fetches. Confidential leave in
 * `feed.busy` shows as `label` without its type.
 */
export function leaveFeedIcs(
  feed: LeaveFeed,
  options: LeaveFeedIcsOptions = {},
): string {
  const name = options.name ?? feed.teamName ?? feed.organizationName;

  return toIcs(
    [...feed.requests, ...(feed.busy ?? [])].map((entry) =>
      leaveEvent(entry, options),
    ),
    {
      ...(name === undefined ? {} : { name }),
      ...(options.tz === undefined ? {} : { tz: options.tz }),
      ...(options.prodId === undefined ? {} : { prodId: options.prodId }),
      ...(options.now === undefined ? {} : { now: options.now }),
    },
  );
}
