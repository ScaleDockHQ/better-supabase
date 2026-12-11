import { describe, expect, it } from "vitest";

import type { Calendar } from "../../../src/blocks/calendar/index.ts";
import type {
  CalendarChangePage,
  CalendarSyncSource,
  CalendarSyncTarget,
  ClaimedConnectionSync,
  CalendarSyncOptions,
  ConnectionMapping,
  ExternalCalendarEvent,
} from "../../../src/blocks/connections/index.ts";

import {
  SYNC_TOKEN_INVALID,
  syncCalendar,
} from "../../../src/blocks/connections/index.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult } from "../../../src/core/result.ts";

const T0 = Temporal.Instant.from("2026-12-01T00:00:00Z");

/** `createCalendar`'s client is a sync target as it is. */
export const calendarIsTarget = (calendar: Calendar): CalendarSyncTarget =>
  calendar;

/** The connections block's sync state and mappings, in memory. */
function fakeConnections(start: { cursor?: string; fullResync?: boolean }) {
  let clock = 0;
  const now = (): Temporal.Instant => T0.add({ seconds: (clock += 1) });

  const state = {
    cursor: start.cursor,
    fullResync: start.fullResync ?? start.cursor === undefined,
    failures: 0,
    completed: 0,
    lastError: undefined as string | undefined,
  };

  const mappings = new Map<string, ConnectionMapping>();

  const connections: CalendarSyncOptions["connections"] = {
    claimSync: () => {
      const sync: ClaimedConnectionSync = {
        id: "s1",
        organizationId: "org",
        connectionId: "k1",
        resource: "primary",
        targetType: "calendar",
        targetId: "cal",
        cursor: state.cursor,
        fullResync: state.fullResync,
        status: "idle",
        lastRunAt: now(),
        lastSuccessAt: undefined,
        lastError: undefined,
        lastErrorAt: undefined,
        failures: state.failures,
        nextAttemptAt: T0,
        disabledAt: undefined,
        claim: "claim",
      };

      return AsyncResult.ok(sync);
    },
    completeSync: ({ cursor }) => {
      state.cursor = cursor;
      state.fullResync = false;
      state.completed += 1;

      return AsyncResult.ok(true);
    },
    failSync: ({ error, fullResync }) => {
      state.failures += 1;
      state.lastError = error;

      if (fullResync === true) {
        state.cursor = undefined;
        state.fullResync = true;
      }

      return AsyncResult.ok({
        failures: state.failures,
        nextAttemptAt: T0,
        disabled: false,
      });
    },
    changedMappings: ({ items }) =>
      AsyncResult.ok(
        items.flatMap((item) => {
          const found = mappings.get(item.externalId);

          return found?.subjectId === undefined ||
            found.deletedAt !== undefined ||
            found.etag !== (item.etag ?? undefined)
            ? [
                {
                  externalId: item.externalId,
                  subjectType: found?.subjectType,
                  subjectId: found?.subjectId,
                  deleted: found?.deletedAt !== undefined,
                },
              ]
            : [];
        }),
      ),
    upsertMappings: ({ items }) => {
      const at = now();

      for (const item of items) {
        const found = mappings.get(item.externalId);

        mappings.set(item.externalId, {
          externalId: item.externalId,
          subjectType: item.subjectType ?? found?.subjectType,
          subjectId: item.subjectId ?? found?.subjectId,
          etag: item.etag ?? undefined,
          lastSeenAt: at,
          deletedAt: item.deleted === true ? at : undefined,
        });
      }

      return AsyncResult.ok([]);
    },
    findMappings: ({ externalIds }) =>
      AsyncResult.ok(
        externalIds.flatMap((id) => {
          const found = mappings.get(id);

          return found === undefined ? [] : [found];
        }),
      ),
    staleMappings: ({ seenBefore }) =>
      AsyncResult.ok(
        [...mappings.values()].filter(
          (mapping) =>
            mapping.deletedAt === undefined &&
            Temporal.Instant.compare(mapping.lastSeenAt, seenBefore) < 0,
        ),
      ),
  };

  return { connections, state, mappings };
}

/** A calendar in memory that records every write. */
function fakeCalendar() {
  const events = new Map<string, Record<string, unknown>>();
  const calls: string[] = [];
  let next = 0;

  const calendar: CalendarSyncTarget = {
    upsert: ({ input }) => {
      if (input.id !== undefined) {
        if (!events.has(input.id)) {
          return AsyncResult.err(dbError("not_found", "event not found"));
        }

        calls.push(`update ${input.id} ${input.title}`);
        events.set(input.id, { ...events.get(input.id), ...input });

        return AsyncResult.ok({ id: input.id });
      }

      next += 1;
      const id = `l${next}`;
      calls.push(
        `create ${id} ${input.title}${input.recurrenceId === undefined ? "" : ` of ${input.recurrenceId}`}`,
      );
      events.set(id, { ...input });

      return AsyncResult.ok({ id });
    },
    purge: (id) => {
      calls.push(`purge ${id}`);

      return AsyncResult.ok(events.delete(id));
    },
    cancelOccurrence: ({ seriesId, originalStart }) => {
      calls.push(`cancel ${seriesId} ${originalStart.toString()}`);

      return AsyncResult.ok(true);
    },
  };

  return { calendar, events, calls };
}

const event = (
  id: string,
  etag: string,
  extra: Partial<ExternalCalendarEvent> = {},
): ExternalCalendarEvent => ({
  id,
  etag,
  cancelled: false,
  event: {
    title: `${id} v${etag}`,
    startsAt: T0,
    endsAt: T0.add({ hours: 1 }),
    allDay: false,
    tz: "UTC",
    status: "confirmed",
  },
  ...extra,
});

/** A source that answers each call with the next scripted page or error. */
function fakeSource(
  script: readonly (CalendarChangePage | "gone" | "down")[],
): CalendarSyncSource & { readonly requests: unknown[] } {
  const requests: unknown[] = [];
  let index = 0;

  return {
    apiVersion: 1,
    requests,
    listChanges: (input) => {
      requests.push({ cursor: input.cursor, pageToken: input.pageToken });
      const step = script[index];
      index += 1;

      if (step === "gone") {
        return AsyncResult.err(
          dbError("stale", "Sync token is no longer valid", {
            hint: SYNC_TOKEN_INVALID,
          }),
        );
      }

      if (step === "down" || step === undefined) {
        return AsyncResult.err(dbError("network", "provider down"));
      }

      return AsyncResult.ok(step);
    },
  };
}

const options = (
  fake: ReturnType<typeof fakeConnections>,
  cal: ReturnType<typeof fakeCalendar>,
  source: CalendarSyncSource,
): CalendarSyncOptions => ({
  connections: fake.connections,
  calendar: cal.calendar,
  source,
  connectionId: "k1",
  resource: "primary",
  calendarId: "cal",
});

describe("syncCalendar", () => {
  it("lists everything on the first run, page by page, series before instances", async () => {
    const fake = fakeConnections({});
    const cal = fakeCalendar();

    const source = fakeSource([
      {
        items: [
          event("inst", "1", {
            seriesId: "series",
            originalStart: T0.add({ hours: 24 }),
          }),
          event("series", "1"),
        ],
        nextPageToken: "p2",
      },
      { items: [event("single", "1")], nextCursor: "sync-1" },
    ]);

    const report = await syncCalendar(options(fake, cal, source)).orThrow();

    expect(report).toEqual({
      status: "synced",
      created: 3,
      updated: 0,
      deleted: 0,
      skipped: 0,
      fullResync: true,
      pages: 2,
    });
    expect(source.requests).toEqual([
      { cursor: undefined, pageToken: undefined },
      { cursor: undefined, pageToken: "p2" },
    ]);
    expect(cal.calls).toEqual([
      "create l1 series v1",
      "create l2 inst v1 of l1",
      "create l3 single v1",
    ]);
    expect(fake.state).toMatchObject({ cursor: "sync-1", fullResync: false });
    expect(fake.mappings.get("inst")?.subjectId).toBe("l2");
  });

  it("applies only changed events from the sync token and deletes cancelled ones", async () => {
    const fake = fakeConnections({});
    const cal = fakeCalendar();

    await syncCalendar(
      options(
        fake,
        cal,
        fakeSource([
          {
            items: [event("a", "1"), event("b", "1"), event("series", "1")],
            nextCursor: "sync-1",
          },
        ]),
      ),
    ).orThrow();
    cal.calls.length = 0;

    const source = fakeSource([
      {
        items: [
          event("a", "1"),
          event("b", "2"),
          { id: "series-x", etag: "1", cancelled: true },
          {
            id: "inst",
            etag: "3",
            cancelled: true,
            seriesId: "series",
            originalStart: T0.add({ hours: 48 }),
          },
        ],
        nextCursor: "sync-2",
      },
    ]);

    const report = await syncCalendar(options(fake, cal, source)).orThrow();

    expect(source.requests).toEqual([
      { cursor: "sync-1", pageToken: undefined },
    ]);
    expect(cal.calls).toEqual([
      "update l2 b v2",
      `cancel l3 ${T0.add({ hours: 48 }).toString()}`,
    ]);
    expect(report).toMatchObject({
      created: 0,
      updated: 1,
      deleted: 1,
      fullResync: false,
    });
    expect(fake.mappings.get("series-x")?.deletedAt).toBeDefined();

    cal.calls.length = 0;
    await syncCalendar(
      options(
        fake,
        cal,
        fakeSource([
          {
            items: [{ id: "a", etag: "2", cancelled: true }],
            nextCursor: "sync-3",
          },
        ]),
      ),
    ).orThrow();

    expect(cal.calls).toEqual(["purge l1"]);
    expect(fake.mappings.get("a")?.deletedAt).toBeDefined();
  });

  it("lists everything again after 410 Gone and deletes what the provider dropped", async () => {
    const fake = fakeConnections({});
    const cal = fakeCalendar();

    await syncCalendar(
      options(
        fake,
        cal,
        fakeSource([
          { items: [event("a", "1"), event("b", "1")], nextCursor: "old" },
        ]),
      ),
    ).orThrow();
    cal.calls.length = 0;

    const source = fakeSource([
      "gone",
      { items: [event("a", "1")], nextCursor: "fresh" },
    ]);

    const report = await syncCalendar(options(fake, cal, source)).orThrow();

    expect(source.requests).toEqual([
      { cursor: "old", pageToken: undefined },
      { cursor: undefined, pageToken: undefined },
    ]);
    expect(report).toMatchObject({ fullResync: true, deleted: 1, created: 0 });
    expect(cal.calls).toEqual(["purge l2"]);
    expect(fake.state).toMatchObject({ cursor: "fresh", fullResync: false });
  });

  it("creates an event again when its local copy is gone", async () => {
    const fake = fakeConnections({});
    const cal = fakeCalendar();

    await syncCalendar(
      options(
        fake,
        cal,
        fakeSource([{ items: [event("a", "1")], nextCursor: "c1" }]),
      ),
    ).orThrow();
    cal.events.clear();

    const report = await syncCalendar(
      options(
        fake,
        cal,
        fakeSource([{ items: [event("a", "2")], nextCursor: "c2" }]),
      ),
    ).orThrow();

    expect(report).toMatchObject({ created: 1, updated: 0 });
    expect(fake.mappings.get("a")?.subjectId).toBe("l2");
  });

  it("skips an instance of a series the calendar does not hold", async () => {
    const fake = fakeConnections({});
    const cal = fakeCalendar();

    const report = await syncCalendar(
      options(
        fake,
        cal,
        fakeSource([
          {
            items: [
              event("inst", "1", { seriesId: "unknown", originalStart: T0 }),
            ],
            nextCursor: "c1",
          },
        ]),
      ),
    ).orThrow();

    expect(report).toMatchObject({ created: 0, skipped: 1 });
    expect(cal.calls).toEqual([]);
  });

  it("records a failed run with the provider's error and keeps the cursor", async () => {
    const fake = fakeConnections({ cursor: "kept" });
    const cal = fakeCalendar();
    const result = await syncCalendar(options(fake, cal, fakeSource(["down"])));

    expect(result.ok).toBe(false);
    expect(fake.state).toMatchObject({
      failures: 1,
      lastError: "provider down",
      cursor: "kept",
      completed: 0,
    });
  });

  it("asks for a full resync when the full listing itself fails", async () => {
    const fake = fakeConnections({ cursor: "old" });
    const cal = fakeCalendar();

    const result = await syncCalendar(
      options(fake, cal, fakeSource(["gone", "down"])),
    );

    expect(result.ok).toBe(false);
    expect(fake.state).toMatchObject({ cursor: undefined, fullResync: true });
  });

  it("does nothing when another worker holds the sync", async () => {
    const fake = fakeConnections({});
    const cal = fakeCalendar();

    const report = await syncCalendar({
      ...options(fake, cal, fakeSource([])),
      connections: {
        ...fake.connections,
        claimSync: () => AsyncResult.ok(undefined),
      },
    }).orThrow();

    expect(report.status).toBe("skipped");
    expect(cal.calls).toEqual([]);
  });
});
