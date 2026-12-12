import type { Result } from "../../core/result.ts";
import type { CalendarEventInput } from "./calendar.ts";
import type { IcsEvent } from "./ics.ts";
import type { CalendarEvent } from "./occurrences.ts";

import { dbError } from "../../core/errors.ts";
import { normalizeRrule, validateRrule } from "../../core/recurrence.ts";
import { err, ok } from "../../core/result.ts";
import { alarmItem } from "./alarms.ts";

/**
 * The input with its `rrule` normalized (FREQ first, upper case, UNTIL a date
 * for an all-day series), or an `invalid_input` error (hint
 * `CALENDAR_RULE_INVALID`) naming the first problem `validateRrule` finds, so a
 * series is never stored with a rule the expanders would read differently.
 */
export function withNormalRule<
  T extends {
    readonly rrule?: string | null;
    readonly allDay?: boolean;
    readonly tz?: string;
  },
>(input: T): Result<T> {
  if (typeof input.rrule !== "string") {
    return ok(input);
  }

  try {
    return ok({
      ...input,
      rrule: normalizeRrule(input.rrule, {
        ...(input.allDay === undefined ? {} : { allDay: input.allDay }),
        ...(input.tz === undefined ? {} : { tz: input.tz }),
      }),
    });
  } catch (cause) {
    return err(
      dbError(
        "invalid_input",
        cause instanceof Error ? cause.message : String(cause),
        { hint: "CALENDAR_RULE_INVALID" },
      ),
    );
  }
}

/**
 * The event an upsert updates (`id`), or the occurrence of a series a new event
 * overrides (`recurrenceId` and `originalStart`).
 */
export interface CalendarEventTarget {
  readonly id?: string;
  readonly recurrenceId?: string;
  readonly originalStart?: Temporal.Instant;
}

/** The jsonb `upsert_calendar_event` takes. */
export function itemOf(
  input: CalendarEventInput & CalendarEventTarget,
): Record<string, unknown> {
  const item: Record<string, unknown> = {};

  for (const [key, value] of Object.entries(input)) {
    if (value === undefined) {
      continue;
    }

    if ((key === "exdates" || key === "rdates") && Array.isArray(value)) {
      item[key] = value.map(String);
    } else if (key === "alarms" && Array.isArray(value)) {
      item[key] = value.map(alarmItem);
    } else if (
      key === "startsAt" ||
      key === "endsAt" ||
      key === "originalStart"
    ) {
      item[key] = String(value);
    } else {
      item[key] = value;
    }
  }

  return item;
}

/**
 * An imported event as the jsonb `import_calendar_events` takes. A rule
 * `validateRrule` accepts is normalized; one it refuses is kept as written, so
 * an import loses nothing, and it expands as the first occurrence only.
 */
export function importItem(event: IcsEvent): Record<string, unknown> {
  const rrule =
    event.rrule === undefined
      ? null
      : validateRrule(event.rrule).length === 0
        ? normalizeRrule(event.rrule, { allDay: event.allDay, tz: event.tz })
        : event.rrule;

  return itemOf({
    uid: event.uid,
    title: event.title,
    description: event.description ?? null,
    location: event.location ?? null,
    startsAt: event.startsAt,
    endsAt: event.endsAt,
    allDay: event.allDay,
    tz: event.tz,
    status: event.status,
    rrule,
    exdates: event.exdates,
    ...(event.rdates === undefined ? {} : { rdates: event.rdates }),
    ...(event.originalStart === undefined
      ? {}
      : { originalStart: event.originalStart }),
    ...(event.transparency === undefined
      ? {}
      : { transparency: event.transparency }),
    alarms: event.alarms ?? [],
  });
}

/** The fields of a series that an override or a new series starts from. */
export function copyOf(event: CalendarEvent): CalendarEventInput {
  return {
    title: event.title,
    ...(event.description === undefined
      ? {}
      : { description: event.description }),
    ...(event.location === undefined ? {} : { location: event.location }),
    allDay: event.allDay,
    tz: event.tz,
    status: event.status,
    ...(event.subjectType === undefined
      ? {}
      : { subjectType: event.subjectType }),
    ...(event.subjectId === undefined ? {} : { subjectId: event.subjectId }),
    ...(event.color === undefined ? {} : { color: event.color }),
    ...(event.kind === undefined ? {} : { kind: event.kind }),
    ...(event.transparency === undefined
      ? {}
      : { transparency: event.transparency }),
    ...(event.autoDecline === undefined
      ? {}
      : { autoDecline: event.autoDecline }),
    ...(event.visibility === undefined ? {} : { visibility: event.visibility }),
    ...(event.alarms === undefined ? {} : { alarms: event.alarms }),
  };
}
