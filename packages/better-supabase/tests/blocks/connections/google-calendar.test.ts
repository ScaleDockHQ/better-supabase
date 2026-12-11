import { describe, expect, it } from "vitest";

import {
  googleCalendarEvent,
  googleCalendarSource,
  SYNC_TOKEN_INVALID,
} from "../../../src/blocks/connections/index.ts";

function fakeFetch(answers: readonly (readonly [number, unknown])[]) {
  const requests: { url: URL; authorization: string | null }[] = [];
  let index = 0;

  const fetch = (input: RequestInfo | URL, init?: RequestInit) => {
    const [status, body] = answers[index] ?? [500, {}];

    index += 1;
    requests.push({
      url: new URL(String(input)),
      authorization: new Headers(init?.headers).get("authorization"),
    });

    return Promise.resolve(Response.json(body, { status }));
  };

  return { fetch, requests };
}

describe("googleCalendarEvent", () => {
  it("reads a timed series with its rule and exceptions", () => {
    const change = googleCalendarEvent(
      {
        id: "e1",
        etag: '"1"',
        status: "confirmed",
        iCalUID: "e1@google.com",
        summary: "Standup",
        start: {
          dateTime: "2026-12-01T09:00:00+01:00",
          timeZone: "Europe/Amsterdam",
        },
        end: {
          dateTime: "2026-12-01T09:15:00+01:00",
          timeZone: "Europe/Amsterdam",
        },
        recurrence: [
          "RRULE:FREQ=DAILY;COUNT=5",
          "EXDATE;TZID=Europe/Amsterdam:20261203T090000",
        ],
        transparency: "transparent",
      },
      "UTC",
    );

    expect(change).toMatchObject({ id: "e1", etag: '"1"', cancelled: false });
    expect(change?.event).toMatchObject({
      uid: "e1@google.com",
      title: "Standup",
      allDay: false,
      tz: "Europe/Amsterdam",
      rrule: "FREQ=DAILY;COUNT=5",
      transparency: "transparent",
    });
    expect(change?.event?.startsAt.toString()).toBe("2026-12-01T08:00:00Z");
    expect(change?.event?.exdates?.map(String)).toEqual([
      "2026-12-03T08:00:00Z",
    ]);
  });

  it("reads an all-day event in the calendar's time zone", () => {
    const change = googleCalendarEvent(
      { id: "e2", start: { date: "2026-12-24" }, end: { date: "2026-12-25" } },
      "Europe/Amsterdam",
    );

    expect(change?.event).toMatchObject({
      allDay: true,
      tz: "Europe/Amsterdam",
      title: "Untitled",
    });
    expect(change?.event?.startsAt.toString()).toBe("2026-12-23T23:00:00Z");
  });

  it("reads a cancelled instance of a series", () => {
    expect(
      googleCalendarEvent({
        id: "e1_20261203T080000Z",
        status: "cancelled",
        recurringEventId: "e1",
        originalStartTime: { dateTime: "2026-12-03T08:00:00Z" },
      }),
    ).toEqual({
      id: "e1_20261203T080000Z",
      cancelled: true,
      seriesId: "e1",
      originalStart: Temporal.Instant.from("2026-12-03T08:00:00Z"),
    });
  });
});

describe("googleCalendarSource", () => {
  it("pages events.list with the sync token and the access token", async () => {
    const google = fakeFetch([
      [
        200,
        {
          timeZone: "UTC",
          items: [{ id: "a", status: "cancelled" }],
          nextPageToken: "p2",
        },
      ],
      [200, { items: [], nextSyncToken: "s2" }],
    ]);

    const source = googleCalendarSource({
      token: () => "at",
      fetch: google.fetch,
    });

    const first = await source
      .listChanges({ resource: "team@example.com", cursor: "s1" })
      .orThrow();

    const second = await source
      .listChanges({
        resource: "team@example.com",
        cursor: "s1",
        pageToken: "p2",
      })
      .orThrow();

    expect(first).toEqual({
      items: [{ id: "a", cancelled: true }],
      nextPageToken: "p2",
    });
    expect(second).toEqual({ items: [], nextCursor: "s2" });
    expect(google.requests[0]?.url.pathname).toBe(
      "/calendar/v3/calendars/team%40example.com/events",
    );
    expect(google.requests[0]?.url.searchParams.get("syncToken")).toBe("s1");
    expect(google.requests[0]?.url.searchParams.get("showDeleted")).toBe(
      "true",
    );
    expect(google.requests[1]?.url.searchParams.get("pageToken")).toBe("p2");
    expect(google.requests[0]?.authorization).toBe("Bearer at");
  });

  it("answers 410 Gone with the invalid token hint", async () => {
    const google = fakeFetch([
      [410, { error: { message: "Sync token is no longer valid" } }],
      [401, { error: { message: "Invalid Credentials" } }],
    ]);

    const source = googleCalendarSource({
      token: () => Promise.resolve("at"),
      fetch: google.fetch,
    });

    const gone = await source.listChanges({
      resource: "primary",
      cursor: "old",
    });

    const denied = await source.listChanges({ resource: "primary" });

    expect(gone.ok ? undefined : gone.error).toMatchObject({
      kind: "stale",
      hint: SYNC_TOKEN_INVALID,
    });
    expect(denied.ok ? undefined : denied.error.kind).toBe("unauthorized");
  });
});
