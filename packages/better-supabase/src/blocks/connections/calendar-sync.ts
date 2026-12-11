import type { DbError } from "../../core/errors.ts";
import type { Result } from "../../core/result.ts";
import type {
  ClaimedConnectionSync,
  ConnectionMappingWrite,
  Connections,
  PendingConnectionItem,
} from "./connections.ts";

import { dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { injectableOf } from "../shared.ts";

/** The hint of the error a source returns when the provider dropped the cursor. */
export const SYNC_TOKEN_INVALID = "CONNECTION_SYNC_TOKEN_INVALID";

/**
 * The fields of an event a calendar sync writes: the subset of the calendar
 * block's `CalendarEventInput` a provider fills.
 */
export interface CalendarSyncEventInput {
  readonly uid?: string;
  readonly title: string;
  readonly description?: string | null;
  readonly location?: string | null;
  readonly startsAt: Temporal.Instant;
  readonly endsAt: Temporal.Instant;
  readonly allDay: boolean;
  readonly tz: string;
  readonly status: "confirmed" | "tentative" | "cancelled";
  readonly rrule?: string | null;
  readonly exdates?: readonly Temporal.Instant[];
  readonly transparency?: "opaque" | "transparent";
}

/** One changed event as a provider lists it. */
export interface ExternalCalendarEvent {
  /** The provider's id, unique within the resource. */
  readonly id: string;
  /** The provider's etag or a content hash: a sync skips an unchanged one. */
  readonly etag?: string;
  /** The provider deleted it, or cancelled the instance. */
  readonly cancelled: boolean;
  /** For one instance of a series: the series' external id. */
  readonly seriesId?: string;
  /** For one instance of a series: when it was due before it changed. */
  readonly originalStart?: Temporal.Instant;
  /** What to write; unset for a cancelled event. */
  readonly event?: CalendarSyncEventInput;
}

/** One page of changes. */
export interface CalendarChangePage {
  readonly items: readonly ExternalCalendarEvent[];
  /** The next page of this listing. */
  readonly nextPageToken?: string;
  /** On the last page: the cursor the next run starts from. */
  readonly nextCursor?: string;
}

/**
 * Lists a calendar's changes at a provider. Versioned (`apiVersion: 1`).
 * Without a cursor it lists every event; with one, what changed since. When the
 * provider no longer accepts the cursor it returns an error with the hint
 * `CONNECTION_SYNC_TOKEN_INVALID`, and the sync lists everything again.
 */
export interface CalendarSyncSource {
  readonly apiVersion?: 1;
  listChanges(input: {
    readonly resource: string;
    readonly cursor?: string;
    readonly pageToken?: string;
    readonly signal?: AbortSignal;
  }): AsyncResult<CalendarChangePage>;
}

/**
 * The calendar block's client methods a sync writes through. `createCalendar`
 * returns one.
 */
export interface CalendarSyncTarget {
  upsert(input: {
    calendarId: string;
    input: CalendarSyncEventInput & {
      readonly id?: string;
      readonly recurrenceId?: string;
      readonly originalStart?: Temporal.Instant;
    };
  }): AsyncResult<{ readonly id: string }>;
  purge(eventId: string): AsyncResult<boolean>;
  cancelOccurrence(occurrence: {
    seriesId: string;
    originalStart: Temporal.Instant;
  }): AsyncResult<boolean>;
}

export interface CalendarSyncOptions {
  readonly connections: Pick<
    Connections,
    | "claimSync"
    | "completeSync"
    | "failSync"
    | "changedMappings"
    | "upsertMappings"
    | "findMappings"
    | "staleMappings"
  >;
  readonly calendar: CalendarSyncTarget;
  readonly source: CalendarSyncSource;
  readonly connectionId: string;
  /** The provider's calendar id, such as `primary`. */
  readonly resource: string;
  /** The local calendar the events go into. */
  readonly calendarId: string;
  /** The subject type mappings name events by. Default `calendar_event`. */
  readonly subjectType?: string;
  readonly leaseSeconds?: number;
  /** Runs before the backoff has passed. */
  readonly force?: boolean;
  readonly signal?: AbortSignal;
}

/** What a sync run did. */
export interface CalendarSyncReport {
  /** `skipped`: another worker holds the sync, or it is disabled or waiting. */
  readonly status: "synced" | "skipped";
  readonly created: number;
  readonly updated: number;
  readonly deleted: number;
  /** Instances of a series the calendar does not hold. */
  readonly skipped: number;
  /** The run listed every event, at the start or after the cursor was dropped. */
  readonly fullResync: boolean;
  readonly pages: number;
}

interface Counts {
  created: number;
  updated: number;
  deleted: number;
  skipped: number;
  pages: number;
}

/** A failed step with the error to record. */
class SyncStop extends Error {
  readonly error: DbError;

  constructor(error: DbError) {
    super(error.message);
    this.error = error;
  }
}

/** The event without its uid, which only an insert sets. */
function withoutUid(event: CalendarSyncEventInput): CalendarSyncEventInput {
  const copy: {
    -readonly [K in keyof CalendarSyncEventInput]: CalendarSyncEventInput[K];
  } = { ...event };

  delete copy.uid;

  return copy;
}

async function must<T>(result: PromiseLike<Result<T>>): Promise<T> {
  const done = await result;

  if (!done.ok) {
    throw new SyncStop(done.error);
  }

  return done.data;
}

/** Purge and cancel answer `not_found` for what is already gone. */
async function gone(result: PromiseLike<Result<boolean>>): Promise<void> {
  const done = await result;

  if (!done.ok && done.error.kind !== "not_found") {
    throw new SyncStop(done.error);
  }
}

/**
 * Syncs one provider calendar into a local calendar: claims the run, pages the
 * provider's changes from the stored cursor, applies only the events whose etag
 * changed through the calendar block's functions, maps each to its local event,
 * deletes cancelled ones, and stores the new cursor. When the provider drops
 * the cursor (Google's 410 Gone) it lists everything again and deletes the
 * local events the listing no longer has. A failure is recorded with backoff
 * and returned.
 */
export function syncCalendar(
  options: CalendarSyncOptions,
): AsyncResult<CalendarSyncReport> {
  const source = injectableOf("calendar sync source", options.source);

  const { connections, calendar, connectionId, resource, calendarId } = options;

  const subjectType = options.subjectType ?? "calendar_event";
  const signal = options.signal;

  return connections
    .claimSync({
      connectionId,
      resource,
      targetType: "calendar",
      targetId: calendarId,
      ...(options.leaseSeconds === undefined
        ? {}
        : { leaseSeconds: options.leaseSeconds }),
      ...(options.force === undefined ? {} : { force: options.force }),
    })
    .andThen((sync) =>
      AsyncResult.from(async (): Promise<Result<CalendarSyncReport>> => {
        const counts: Counts = {
          created: 0,
          updated: 0,
          deleted: 0,
          skipped: 0,
          pages: 0,
        };

        if (sync === undefined) {
          return ok({ status: "skipped", fullResync: false, ...counts });
        }

        let full = sync.fullResync || sync.cursor === undefined;

        try {
          const cursor = await run(sync, full, counts).catch(
            async (cause: unknown) => {
              if (
                cause instanceof SyncStop &&
                cause.error.hint === SYNC_TOKEN_INVALID &&
                !full
              ) {
                full = true;

                return run(sync, true, counts);
              }

              throw cause;
            },
          );

          if (full) {
            await sweep(sync, counts);
          }

          await must(connections.completeSync({ sync, cursor }));

          return ok({ status: "synced", fullResync: full, ...counts });
        } catch (cause) {
          const error =
            cause instanceof SyncStop
              ? cause.error
              : dbError(
                  "unexpected",
                  cause instanceof Error ? cause.message : String(cause),
                );

          const failed = await connections.failSync({
            sync,
            error: error.message,
            fullResync: full || error.hint === SYNC_TOKEN_INVALID,
          });

          return failed.ok ? err(error) : failed;
        }
      }),
    );

  /** Pages the listing to its end and returns the new cursor. */
  async function run(
    sync: ClaimedConnectionSync,
    full: boolean,
    counts: Counts,
  ): Promise<string | undefined> {
    let pageToken: string | undefined;

    for (;;) {
      const page = await must(
        source.listChanges({
          resource,
          ...(full || sync.cursor === undefined ? {} : { cursor: sync.cursor }),
          ...(pageToken === undefined ? {} : { pageToken }),
          ...(signal === undefined ? {} : { signal }),
        }),
      );

      counts.pages += 1;
      await apply(page.items, counts);

      if (page.nextPageToken === undefined) {
        return page.nextCursor;
      }

      pageToken = page.nextPageToken;
    }
  }

  /** Applies one page: series and single events first, then instances. */
  async function apply(
    items: readonly ExternalCalendarEvent[],
    counts: Counts,
  ): Promise<void> {
    if (items.length === 0) {
      return;
    }

    const pending = new Map<string, PendingConnectionItem>(
      (
        await must(
          connections.changedMappings({
            connectionId,
            resource,
            items: items.map((item) => ({
              externalId: item.id,
              etag: item.etag ?? null,
            })),
          }),
        )
      ).map((item) => [item.externalId, item]),
    );

    const seriesIds = [
      ...new Set(
        items.flatMap((item) =>
          item.seriesId === undefined ? [] : [item.seriesId],
        ),
      ),
    ];

    const series = new Map<string, string>();

    if (seriesIds.length > 0) {
      for (const mapping of await must(
        connections.findMappings({
          connectionId,
          resource,
          externalIds: seriesIds,
        }),
      )) {
        if (
          mapping.deletedAt === undefined &&
          mapping.subjectId !== undefined
        ) {
          series.set(mapping.externalId, mapping.subjectId);
        }
      }
    }

    const ordered = [
      ...items.filter((item) => item.seriesId === undefined),
      ...items.filter((item) => item.seriesId !== undefined),
    ];

    const writes: ConnectionMappingWrite[] = [];

    for (const item of ordered) {
      const known = pending.get(item.id);
      const etag = item.etag ?? null;

      if (known === undefined) {
        // Unchanged: only counts as seen.
        writes.push({ externalId: item.id, etag });
        continue;
      }

      const live = known.deleted ? undefined : known.subjectId;

      if (item.cancelled || item.event === undefined) {
        if (live !== undefined) {
          await gone(calendar.purge(live));
          counts.deleted += 1;
        } else if (
          item.seriesId !== undefined &&
          item.originalStart !== undefined
        ) {
          const master = series.get(item.seriesId);

          if (master === undefined) {
            counts.skipped += 1;
            continue;
          }

          await gone(
            calendar.cancelOccurrence({
              seriesId: master,
              originalStart: item.originalStart,
            }),
          );
          counts.deleted += 1;
        }

        writes.push({ externalId: item.id, etag, deleted: true });
        continue;
      }

      let override: {
        readonly recurrenceId: string;
        readonly originalStart: Temporal.Instant;
      } | null = null;

      if (item.seriesId !== undefined) {
        const master = series.get(item.seriesId);

        if (master === undefined || item.originalStart === undefined) {
          counts.skipped += 1;
          continue;
        }

        override = { recurrenceId: master, originalStart: item.originalStart };
      }

      const id = await save(item.event, live, override);

      if (live === undefined || id !== live) {
        counts.created += 1;
      } else {
        counts.updated += 1;
      }

      if (item.seriesId === undefined) {
        series.set(item.id, id);
      }

      writes.push({ externalId: item.id, etag, subjectType, subjectId: id });
    }

    if (writes.length > 0) {
      await must(
        connections.upsertMappings({ connectionId, resource, items: writes }),
      );
    }
  }

  /** Writes an event; one whose local copy is gone is created again. */
  async function save(
    event: CalendarSyncEventInput,
    id: string | undefined,
    override: {
      readonly recurrenceId: string;
      readonly originalStart: Temporal.Instant;
    } | null,
  ): Promise<string> {
    if (id !== undefined) {
      const updated = await calendar.upsert({
        calendarId,
        input: { ...withoutUid(event), id },
      });

      if (updated.ok) {
        return updated.data.id;
      }

      if (updated.error.kind !== "not_found") {
        throw new SyncStop(updated.error);
      }
    }

    const created = await must(
      calendar.upsert({
        calendarId,
        input: override === null ? event : { ...event, ...override },
      }),
    );

    return created.id;
  }

  /** After a full listing: deletes what the provider no longer has. */
  async function sweep(
    sync: ClaimedConnectionSync,
    counts: Counts,
  ): Promise<void> {
    const seenBefore = sync.lastRunAt;

    if (seenBefore === undefined) {
      return;
    }

    const stale = await must(
      connections.staleMappings({ connectionId, resource, seenBefore }),
    );

    if (stale.length === 0) {
      return;
    }

    for (const mapping of stale) {
      if (mapping.subjectId !== undefined) {
        await gone(calendar.purge(mapping.subjectId));
        counts.deleted += 1;
      }
    }

    await must(
      connections.upsertMappings({
        connectionId,
        resource,
        items: stale.map((mapping) => ({
          externalId: mapping.externalId,
          etag: mapping.etag ?? null,
          deleted: true,
        })),
      }),
    );
  }
}
