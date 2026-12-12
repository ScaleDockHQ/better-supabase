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
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

export interface PublicHolidaysOptions<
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
   * A Standard Schema for the calendar's extra columns (columns the app's
   * schema files add to the table), keyed by database name.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<PublicHolidays<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

/** What `saveCalendar` takes. */
export interface HolidayCalendarInput<F extends object = Record<never, never>> {
  /** A two-letter country code, such as `NL`. */
  readonly country: string;
  /** A region code such as `BY`; absent for the country's national calendar. */
  readonly region?: string;
  /** Default `Public holidays (NL BY)`. */
  readonly name?: string;
  readonly fields?: ExtraFields<F>;
}

/** The days of one country, or of one region of it. `F` types the extra columns. */
export interface HolidayCalendar<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly country: string;
  readonly region?: string;
  readonly name: string;
  /** How many days it holds. */
  readonly holidays: number;
  /** How many days a `seed` added; only on the result of `seed`. */
  readonly added?: number;
  readonly fields: F;
  readonly createdAt: Temporal.Instant;
}

/** One public holiday. */
export interface PublicHoliday {
  readonly on: Temporal.PlainDate;
  readonly name: string;
}

/** Whether a date is a public holiday at a place. */
export interface PublicHolidayLookup {
  readonly on: Temporal.PlainDate;
  readonly isHoliday: boolean;
  readonly name?: string;
}

/** The `public-holidays` SQL module as typed calls. `F` types the extra columns. */
export interface PublicHolidays<F extends object = Record<never, never>> {
  /**
   * Creates the calendar of a country or region when it is missing. Needs
   * `public_holidays.manage`.
   */
  saveCalendar(input: HolidayCalendarInput<F>): AsyncResult<HolidayCalendar<F>>;
  /**
   * Fills a calendar with the built-in days of 2026 to 2030: the national days
   * and, for a region, its own on top. Days already there keep their names.
   */
  seed(input: {
    readonly country: string;
    readonly region?: string;
  }): AsyncResult<HolidayCalendar<F>>;
  /** Adds a day, or renames the one on that date. */
  upsertHoliday(input: {
    readonly calendarId: string;
    readonly on: Temporal.PlainDate;
    readonly name: string;
  }): AsyncResult<PublicHoliday>;
  /** Removes the day on a date; resolves to whether there was one. */
  deleteHoliday(input: {
    readonly calendarId: string;
    readonly on: Temporal.PlainDate;
  }): AsyncResult<boolean>;
  /** The organization's calendars. Needs `public_holidays.read`. */
  calendars(): AsyncResult<readonly HolidayCalendar<F>[]>;
  /**
   * Whether a date is a holiday at a place; a region's calendar wins over its
   * country's.
   */
  holidayOn(input: {
    readonly on: Temporal.PlainDate;
    readonly country: string;
    readonly region?: string;
  }): AsyncResult<PublicHolidayLookup>;
  /** The holidays of a place between two dates, oldest first. */
  holidays(input: {
    readonly from: Temporal.PlainDate;
    readonly to: Temporal.PlainDate;
    readonly country: string;
    readonly region?: string;
  }): AsyncResult<readonly PublicHoliday[]>;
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

function calendarOf(value: unknown, fn: string): HolidayCalendar {
  const row = recordOf(value, fn);
  const region = row["region"];
  const added = row["added"];

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    country: textOf(row["country"]),
    name: textOf(row["name"]),
    holidays: Number(row["holidays"]),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional("region", typeof region === "string" ? region : undefined),
    ...optional("added", added === undefined ? undefined : Number(added)),
  };
}

function holidayOf(value: unknown, fn: string): PublicHoliday {
  const row = recordOf(value, fn);

  return { on: plainDateOf(row["on"]), name: textOf(row["name"]) };
}

/** The `public-holidays` SQL module as typed calls. */
export function createPublicHolidays<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: PublicHolidaysOptions<S>): PublicHolidays<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const calendar =
    (fn: string) =>
    (value: unknown): HolidayCalendar =>
      calendarOf(value, fn);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "holiday calendar fields",
  );

  const client: PublicHolidays<F> = {
    saveCalendar: (input) =>
      fields
        .args(input.fields)
        .andThen((checked) =>
          tenant().andThen((organizationId) =>
            call(
              "save_holiday_calendar",
              {
                tenant: organizationId,
                country: input.country,
                region: input.region ?? null,
                name: input.name ?? null,
                ...(checked === undefined ? {} : { fields: checked }),
              },
              calendar("save_holiday_calendar"),
            ).andThen(fields.row),
          ),
        ),
    seed: ({ country, region }) =>
      tenant().andThen((organizationId) =>
        call(
          "seed_public_holidays",
          { tenant: organizationId, country, region: region ?? null },
          calendar("seed_public_holidays"),
        ).andThen(fields.row),
      ),
    upsertHoliday: ({ calendarId, on, name }) =>
      call(
        "upsert_public_holiday",
        { calendar_id: calendarId, on_date: on.toString(), name },
        (value) => holidayOf(value, "upsert_public_holiday"),
      ),
    deleteHoliday: ({ calendarId, on }) =>
      call(
        "delete_public_holiday",
        { calendar_id: calendarId, on_date: on.toString() },
        (value) => value === true,
      ),
    calendars: () =>
      tenant().andThen((organizationId) =>
        call("list_holiday_calendars", { tenant: organizationId }, (value) =>
          recordsOf(value, "list_holiday_calendars").map(
            calendar("list_holiday_calendars"),
          ),
        ).andThen(fields.rows),
      ),
    holidayOn: ({ on, country, region }) =>
      tenant().andThen((organizationId) =>
        call(
          "public_holiday_on",
          {
            tenant: organizationId,
            on_date: on.toString(),
            country,
            region: region ?? null,
          },
          (value) => {
            const row = recordOf(value, "public_holiday_on");
            const name = row["name"];

            return {
              on: plainDateOf(row["on"]),
              isHoliday: row["isHoliday"] === true,
              ...optional("name", typeof name === "string" ? name : undefined),
            };
          },
        ),
      ),
    holidays: ({ from, to, country, region }) =>
      tenant().andThen((organizationId) =>
        call(
          "list_public_holidays",
          {
            tenant: organizationId,
            from_date: from.toString(),
            to_date: to.toString(),
            country,
            region: region ?? null,
          },
          (value) =>
            recordsOf(value, "list_public_holidays").map((row) =>
              holidayOf(row, "list_public_holidays"),
            ),
        ),
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "public-holidays",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
