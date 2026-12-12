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
            found.removedAt !== undefined ||
            found.etag !== (item.etag ?? undefined)
            ? [
                {
                  externalId: item.externalId,
                  subjectType: found?.subjectType,
                  subjectId: found?.subjectId,
                  deleted: found?.removedAt !== undefined,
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
          removedAt: item.deleted === true ? at : undefined,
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
            mapping.removedAt === undefined &&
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
    expect(fake.mappings.get("series-x")?.removedAt).toBeDefined();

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
    expect(fake.mappings.get("a")?.removedAt).toBeDefined();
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

describe("syncCalendar edge cases", () => {
  it("passes the lease, force and signal through and skips an empty page", async () => {
    const fake = fakeConnections({ cursor: "c1" });
    const cal = fakeCalendar();
    const claims: unknown[] = [];
    const signals: unknown[] = [];
    const controller = new AbortController();

    const report = await syncCalendar({
      ...options(fake, cal, {
        apiVersion: 1,
        listChanges: (input) => {
          signals.push(input.signal);

          return AsyncResult.ok({ items: [], nextCursor: "c2" });
        },
      }),
      connections: {
        ...fake.connections,
        claimSync: (input) => {
          claims.push(input);

          return fake.connections.claimSync(input);
        },
      },
      leaseSeconds: 30,
      force: true,
      signal: controller.signal,
    }).orThrow();

    expect(report).toMatchObject({ status: "synced", pages: 1, created: 0 });
    expect(claims).toEqual([
      {
        connectionId: "k1",
        resource: "primary",
        targetType: "calendar",
        targetId: "cal",
        leaseSeconds: 30,
        force: true,
      },
    ]);
    expect(signals).toEqual([controller.signal]);
    expect(fake.state.cursor).toBe("c2");
  });

  it("handles events without etags, gone local copies and unknown series", async () => {
    const fake = fakeConnections({ cursor: "c1" });
    const cal = fakeCalendar();

    fake.mappings.set("old", {
      externalId: "old",
      subjectType: "calendar_event",
      subjectId: "missing",
      etag: "1",
      lastSeenAt: T0,
      removedAt: undefined,
    });

    const report = await syncCalendar(
      options(
        fake,
        cal,
        fakeSource([
          {
            items: [
              {
                id: "fresh",
                cancelled: false,
                event: {
                  title: "fresh v1",
                  startsAt: T0,
                  endsAt: T0.add({ hours: 1 }),
                  allDay: false,
                  tz: "UTC",
                  status: "confirmed",
                },
              },
              { id: "old", etag: "2", cancelled: true },
              { id: "never", cancelled: true },
              {
                id: "orphan_1",
                etag: "1",
                cancelled: true,
                seriesId: "unknown",
                originalStart: T0,
              },
            ],
            nextCursor: "c2",
          },
        ]),
      ),
    ).orThrow();

    expect(report).toMatchObject({ created: 1, deleted: 1, skipped: 1 });
    expect(cal.calls).toEqual(["create l1 fresh v1", "purge missing"]);
    expect(fake.mappings.get("fresh")?.etag).toBeUndefined();
    expect(fake.mappings.get("never")?.removedAt).toBeDefined();
  });

  it("stops on a purge or upsert error that is not not_found", async () => {
    for (const target of ["purge", "upsert"] as const) {
      const fake = fakeConnections({ cursor: "c1" });
      const cal = fakeCalendar();

      fake.mappings.set("a", {
        externalId: "a",
        subjectType: "calendar_event",
        subjectId: "l9",
        etag: "1",
        lastSeenAt: T0,
        removedAt: undefined,
      });

      const failing: CalendarSyncTarget = {
        ...cal.calendar,
        [target]: () => AsyncResult.err(dbError("timeout", `${target} down`)),
      };

      const result = await syncCalendar({
        ...options(
          fake,
          cal,
          fakeSource([
            {
              items: [
                target === "purge"
                  ? { id: "a", etag: "2", cancelled: true }
                  : event("a", "2"),
              ],
            },
          ]),
        ),
        calendar: failing,
      });

      expect(result.ok ? undefined : result.error.message).toBe(
        `${target} down`,
      );
      expect(fake.state.lastError).toBe(`${target} down`);
    }
  });

  it("records a thrown failure as unexpected", async () => {
    const failures: readonly (readonly [
      () => ReturnType<CalendarSyncTarget["upsert"]>,
      string,
    ])[] = [
      [
        () => {
          throw new Error("boom");
        },
        "boom",
      ],
      [
        () =>
          // SAFETY: a result whose promise rejects with a value that is not an
          // Error, which the sync must still record.
          Promise.reject(Symbol.for("plain")) as unknown as ReturnType<
            CalendarSyncTarget["upsert"]
          >,
        "Symbol(plain)",
      ],
    ];

    for (const [upsert, message] of failures) {
      const fake = fakeConnections({ cursor: "c1" });
      const cal = fakeCalendar();

      const result = await syncCalendar({
        ...options(
          fake,
          cal,
          fakeSource([{ items: [event("a", "1")], nextCursor: "c2" }]),
        ),
        calendar: { ...cal.calendar, upsert },
      });

      expect(result.ok ? undefined : result.error).toMatchObject({
        kind: "unexpected",
        message,
      });
    }
  });

  it("returns the failure of recording a failed run", async () => {
    const fake = fakeConnections({ cursor: "c1" });
    const cal = fakeCalendar();

    const result = await syncCalendar({
      ...options(fake, cal, fakeSource(["down"])),
      connections: {
        ...fake.connections,
        failSync: () => AsyncResult.err(dbError("timeout", "db down")),
      },
    });

    expect(result.ok ? undefined : result.error.message).toBe("db down");
  });

  it("sweeps nothing on a first full run and marks stale rows without a local copy", async () => {
    const first = fakeConnections({});
    const cal = fakeCalendar();

    const firstReport = await syncCalendar({
      ...options(first, cal, fakeSource([{ items: [], nextCursor: "c1" }])),
      connections: {
        ...first.connections,
        claimSync: (input) =>
          first.connections
            .claimSync(input)
            .map((sync) =>
              sync === undefined ? sync : { ...sync, lastRunAt: undefined },
            ),
      },
    }).orThrow();

    expect(firstReport).toMatchObject({ fullResync: true, deleted: 0 });

    const again = fakeConnections({ fullResync: true, cursor: "c1" });

    again.mappings.set("ghost", {
      externalId: "ghost",
      subjectType: undefined,
      subjectId: undefined,
      etag: undefined,
      lastSeenAt: T0.subtract({ hours: 1 }),
      removedAt: undefined,
    });

    const report = await syncCalendar(
      options(again, cal, fakeSource([{ items: [], nextCursor: "c2" }])),
    ).orThrow();

    expect(report.deleted).toBe(0);
    expect(again.mappings.get("ghost")?.removedAt).toBeDefined();
  });
});
