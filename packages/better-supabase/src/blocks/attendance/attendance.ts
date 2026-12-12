import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTenantOptions } from "../../core/block-tenant.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { blockFields } from "../../core/block-fields.ts";
import { plainDateOf } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { isRecord } from "../../core/guards.ts";
import {
  applyTemporal,
  blockCall,
  instantArg,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

export interface AttendanceOptions<
  S extends StandardSchemaV1 | undefined = undefined,
>
  extends BlockTemporalOptions, BlockTenantOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /**
   * A Standard Schema for the record's extra columns (columns the app's schema
   * files add to the table), keyed by database name.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Attendance<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

/** What `clockIn` takes. */
export interface ClockInInput<F extends object = Record<never, never>> {
  /** Default: the caller. Another person needs `attendance.manage`. */
  readonly userId?: string;
  /** Default: now. A time of your choosing needs `attendance.manage`. */
  readonly at?: Temporal.Instant;
  /** Default `web`. */
  readonly source?: "web" | "mobile" | "kiosk" | "manual";
  readonly location?: string;
  readonly note?: string;
  readonly fields?: ExtraFields<F>;
}

/** One stretch of presence. `F` types the extra columns. */
export interface AttendanceRecord<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly userId: string;
  readonly clockIn: Temporal.Instant;
  /** Absent while the person is clocked in. */
  readonly clockOut?: Temporal.Instant;
  readonly breakSeconds: number;
  /** Seconds worked, break taken off. Absent while open. */
  readonly workedSeconds?: number;
  readonly source: "web" | "mobile" | "kiosk" | "manual";
  readonly location?: string;
  readonly note?: string;
  readonly correctedAt?: Temporal.Instant;
  readonly correctionReason?: string;
  readonly fields: F;
  readonly createdAt: Temporal.Instant;
}

/** One person's day in a summary. */
export interface AttendanceDay {
  readonly userId: string;
  readonly on: Temporal.PlainDate;
  readonly workedSeconds: number;
  readonly records: number;
  /** Whether a record of the day is still open. */
  readonly open: boolean;
  /** The public holiday the day falls on, when a country was given. */
  readonly holiday?: string;
}

/** The `attendance` SQL module as typed calls. `F` types the extra columns. */
export interface Attendance<F extends object = Record<never, never>> {
  /**
   * Clocks a person in. Needs `attendance.record` for oneself, else
   * `attendance.manage`.
   */
  clockIn(input?: ClockInInput<F>): AsyncResult<AttendanceRecord<F>>;
  /** Closes the person's open record with the seconds of break to take off. */
  clockOut(input?: {
    readonly userId?: string;
    readonly at?: Temporal.Instant;
    readonly breakSeconds?: number;
  }): AsyncResult<AttendanceRecord<F>>;
  /**
   * Corrects a record's times and break. The reason stays on it. Needs
   * `attendance.manage`.
   */
  correct(input: {
    readonly recordId: string;
    readonly clockIn: Temporal.Instant;
    readonly clockOut?: Temporal.Instant;
    readonly breakSeconds?: number;
    readonly reason: string;
  }): AsyncResult<AttendanceRecord<F>>;
  /**
   * Records that started between two dates in `timeZone` (default UTC), newest
   * first.
   */
  list(input: {
    readonly from: Temporal.PlainDate;
    readonly to: Temporal.PlainDate;
    readonly userId?: string;
    readonly timeZone?: string;
  }): AsyncResult<readonly AttendanceRecord<F>[]>;
  /**
   * Hours per person and day, with the public holiday of a day when `country`
   * is given.
   */
  summary(input: {
    readonly from: Temporal.PlainDate;
    readonly to: Temporal.PlainDate;
    readonly userId?: string;
    readonly timeZone?: string;
    readonly country?: string;
    readonly region?: string;
  }): AsyncResult<readonly AttendanceDay[]>;
}

function optional<K extends string, V>(
  key: K,
  value: V | undefined,
): { readonly [P in K]?: V } {
  // SAFETY: a one-key object literal for the key the caller names.
  return (value === undefined ? {} : { [key]: value }) as {
    readonly [P in K]?: V;
  };
}

function optionalText(value: unknown): string | undefined {
  return typeof value === "string" ? value : undefined;
}

function optionalInstant(
  value: unknown,
  field: string,
): Temporal.Instant | undefined {
  return value === null || value === undefined
    ? undefined
    : requiredInstant(value, field);
}

function recordOfRow(value: unknown, fn: string): AttendanceRecord {
  const row = recordOf(value, fn);
  const worked = row["workedSeconds"];

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    userId: textOf(row["userId"]),
    clockIn: requiredInstant(row["clockIn"], "clockIn"),
    breakSeconds: Number(row["breakSeconds"]),
    // SAFETY: the SQL check constraint limits source to these values.
    source: textOf(row["source"]) as AttendanceRecord["source"],
    fields: isRecord(row["fields"]) ? row["fields"] : {},
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional("clockOut", optionalInstant(row["clockOut"], "clockOut")),
    ...optional(
      "workedSeconds",
      worked === null || worked === undefined ? undefined : Number(worked),
    ),
    ...optional("location", optionalText(row["location"])),
    ...optional("note", optionalText(row["note"])),
    ...optional(
      "correctedAt",
      optionalInstant(row["correctedAt"], "correctedAt"),
    ),
    ...optional("correctionReason", optionalText(row["correctionReason"])),
  };
}

/** The `attendance` SQL module as typed calls. */
export function createAttendance<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: AttendanceOptions<S>): Attendance<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const record =
    (fn: string) =>
    (value: unknown): AttendanceRecord =>
      recordOfRow(value, fn);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "attendance record fields",
  );

  const client: Attendance<F> = {
    clockIn: (input = {}) =>
      fields
        .args(input.fields)
        .andThen((checked) =>
          tenant().andThen((organizationId) =>
            call(
              "clock_in",
              {
                tenant: organizationId,
                user_id: input.userId ?? null,
                at: instantArg(input.at) ?? null,
                source: input.source ?? "web",
                location: input.location ?? null,
                note: input.note ?? null,
                ...(checked === undefined ? {} : { fields: checked }),
              },
              record("clock_in"),
            ).andThen(fields.row),
          ),
        ),
    clockOut: (input = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "clock_out",
          {
            tenant: organizationId,
            user_id: input.userId ?? null,
            at: instantArg(input.at) ?? null,
            break_seconds: input.breakSeconds ?? 0,
          },
          record("clock_out"),
        ).andThen(fields.row),
      ),
    correct: (input) =>
      call(
        "correct_attendance",
        {
          record_id: input.recordId,
          clock_in: instantArg(input.clockIn),
          clock_out: instantArg(input.clockOut) ?? null,
          break_seconds: input.breakSeconds ?? 0,
          reason: input.reason,
        },
        record("correct_attendance"),
      ).andThen(fields.row),
    list: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "list_attendance",
          {
            tenant: organizationId,
            from_date: input.from.toString(),
            to_date: input.to.toString(),
            user_id: input.userId ?? null,
            time_zone: input.timeZone ?? "UTC",
          },
          (value) =>
            recordsOf(value, "list_attendance").map(record("list_attendance")),
        ).andThen(fields.rows),
      ),
    summary: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "attendance_summary",
          {
            tenant: organizationId,
            from_date: input.from.toString(),
            to_date: input.to.toString(),
            user_id: input.userId ?? null,
            time_zone: input.timeZone ?? "UTC",
            country: input.country ?? null,
            region: input.region ?? null,
          },
          (value) =>
            recordsOf(value, "attendance_summary").map((row) => ({
              userId: textOf(row["userId"]),
              on: plainDateOf(row["on"]),
              workedSeconds: Number(row["workedSeconds"]),
              records: Number(row["records"]),
              open: row["open"] === true,
              ...optional("holiday", optionalText(row["holiday"])),
            })),
        ),
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "attendance",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
