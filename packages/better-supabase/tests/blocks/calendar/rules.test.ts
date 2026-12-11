import { describe, expect, it } from "vitest";

import type { CalendarEvent } from "../../../src/blocks/calendar/occurrences.ts";

import { createCalendar } from "../../../src/blocks/calendar/calendar.ts";
import { toIcs } from "../../../src/blocks/calendar/ics.ts";
import {
  expandOccurrences,
  splitRule,
} from "../../../src/blocks/calendar/occurrences.ts";

const at = (text: string): Temporal.Instant => Temporal.Instant.from(text);

const holiday: CalendarEvent = {
  id: "h1",
  calendarId: "c1",
  uid: "h1",
  title: "Office closed",
  startsAt: at("2025-12-31T23:00:00Z"),
  endsAt: at("2026-01-01T23:00:00Z"),
  allDay: true,
  tz: "Europe/Amsterdam",
  status: "confirmed",
  rrule: "count=3;freq=daily",
  exdates: [],
  attendees: [],
};

describe("calendar rules", () => {
  it("normalizes a rule on write and refuses one the expanders can't follow", async () => {
    const calls: Readonly<Record<string, unknown>>[] = [];

    const calendar = createCalendar({
      transport: {
        call: (_schema: string, _fn: string, args) => {
          calls.push(args);

          return Promise.resolve({ id: "e1", uid: "e1", created: true });
        },
      },
    });

    await calendar
      .upsert({
        calendarId: "c1",
        input: {
          title: "Holiday",
          allDay: true,
          tz: "Europe/Amsterdam",
          rrule: "until=20261231T230000z;freq=yearly",
        },
      })
      .orThrow();

    expect(calls[0]?.["item"]).toMatchObject({
      rrule: "FREQ=YEARLY;UNTIL=20270101",
    });

    const refused = await calendar.upsert({
      calendarId: "c1",
      input: { title: "Every hour", rrule: "FREQ=HOURLY" },
    });

    expect(refused.ok).toBe(false);
    expect(refused.ok ? undefined : refused.error.hint).toBe(
      "CALENDAR_RULE_INVALID",
    );
    expect(calls).toHaveLength(1);
  });

  it("splits an all-day series with a date UNTIL", () => {
    const split = splitRule(
      "FREQ=DAILY;COUNT=5",
      holiday.startsAt.toZonedDateTimeISO(holiday.tz),
      at("2026-01-02T23:00:00Z"),
      { allDay: true },
    );

    expect(split).toEqual({
      before: "FREQ=DAILY;UNTIL=20260102",
      after: "FREQ=DAILY;COUNT=3",
    });
  });

  it("writes FREQ first and keeps an invalid rule to one occurrence", () => {
    const text = toIcs([holiday], { now: at("2026-01-01T00:00:00Z") });

    expect(text).toContain("RRULE:FREQ=DAILY;COUNT=3\r\n");

    const broken = { ...holiday, rrule: "FREQ=DAILY;BYHOUR=9" };

    expect(toIcs([broken], { now: at("2026-01-01T00:00:00Z") })).not.toContain(
      "RRULE",
    );
    expect(
      expandOccurrences([broken], {
        from: at("2025-12-01T00:00:00Z"),
        until: at("2026-02-01T00:00:00Z"),
      }),
    ).toHaveLength(1);
  });
});
