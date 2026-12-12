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

describe("googleCalendarEvent edge cases", () => {
  it("skips values that are not events", () => {
    expect(googleCalendarEvent(null)).toBeUndefined();
    expect(googleCalendarEvent({ summary: "no id" })).toBeUndefined();
  });

  it("treats an event without times as cancelled", () => {
    expect(
      googleCalendarEvent({ id: "x", start: { date: "2026-12-01" } }),
    ).toEqual({ id: "x", cancelled: true });
    expect(googleCalendarEvent({ id: "y", start: "soon", end: {} })).toEqual({
      id: "y",
      cancelled: true,
    });
  });

  it("reads defaults, tentative, transparent and dated exceptions", () => {
    const change = googleCalendarEvent({
      id: "z",
      status: "tentative",
      transparency: "transparent",
      start: { date: "2026-12-01" },
      end: { date: "2026-12-02" },
      recurrence: [
        "RRULE:FREQ=DAILY",
        "EXDATE;VALUE=DATE:20261203,bad",
        "EXDATE:20261205T090000Z",
        42,
      ],
    });

    expect(change?.cancelled).toBe(false);

    if (change?.cancelled !== false) {
      throw new Error("expected an event");
    }

    expect(change.event).toMatchObject({
      title: "Untitled",
      description: null,
      location: null,
      status: "tentative",
      transparency: "transparent",
      allDay: true,
      tz: "UTC",
      rrule: "FREQ=DAILY",
    });
    expect(change.event?.exdates?.map(String)).toEqual([
      "2026-12-03T00:00:00Z",
      "2026-12-05T09:00:00Z",
    ]);
  });

  it("reads an event without a recurrence list", () => {
    const change = googleCalendarEvent({
      id: "w",
      start: { dateTime: "2026-12-01T09:00:00Z" },
      end: { dateTime: "2026-12-01T10:00:00Z" },
    });

    if (change?.cancelled !== false) {
      throw new Error("expected an event");
    }

    expect(change.event).toMatchObject({ rrule: null, exdates: [] });
  });
});

describe("googleCalendarSource failures", () => {
  it("reports a network failure and an abort", async () => {
    const failing = googleCalendarSource({
      token: () => "at",
      fetch: () => Promise.reject(new Error("offline")),
    });

    const network = await failing.listChanges({ resource: "primary" });

    expect(network.ok ? undefined : network.error).toMatchObject({
      kind: "network",
      message: "offline",
    });

    const controller = new AbortController();

    controller.abort();

    const aborting = googleCalendarSource({
      token: () => "at",
      // A fetch that rejects with a value that is not an Error.
      fetch: () => Promise.reject(Symbol.for("stopped")),
    });

    const aborted = await aborting.listChanges({
      resource: "primary",
      signal: controller.signal,
    });

    expect(aborted.ok ? undefined : aborted.error).toMatchObject({
      kind: "aborted",
      message: "Symbol(stopped)",
    });
  });

  it("names the status when Google sends no message, and refuses an empty body", async () => {
    const google = fakeFetch([
      [500, "oops"],
      [200, "not a list"],
      [200, { items: "nope" }],
    ]);

    const source = googleCalendarSource({
      token: () => "at",
      fetch: google.fetch,
      baseUrl: "https://calendar.example.test/v3",
      pageSize: 0,
    });

    const failed = await source.listChanges({ resource: "primary" });

    expect(failed.ok ? undefined : failed.error.message).toBe(
      "Google Calendar answered 500",
    );

    const empty = await source.listChanges({ resource: "primary" });

    expect(empty.ok ? undefined : empty.error.kind).toBe("unexpected");

    expect(await source.listChanges({ resource: "primary" }).orThrow()).toEqual(
      { items: [] },
    );
    expect(google.requests[0]?.url.host).toBe("calendar.example.test");
    expect(google.requests[0]?.url.searchParams.get("maxResults")).toBe("1");
  });

  it("drops items that are not events", async () => {
    const google = fakeFetch([
      [200, { items: [null, { id: "a", status: "cancelled" }] }],
    ]);

    const source = googleCalendarSource({
      token: () => "at",
      fetch: google.fetch,
    });

    expect(await source.listChanges({ resource: "primary" }).orThrow()).toEqual(
      { items: [{ id: "a", cancelled: true }] },
    );
  });
});
