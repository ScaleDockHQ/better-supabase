import type { ShareLinkFeedOptions } from "../feed-options.ts";
import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/**
 * How structured rule columns store BYDAY and BYMONTHDAY: weekday codes in
 * lower case, one month day per rule, and an ordinal weekday (`2TU`) in two
 * columns of the app's rules table.
 */
export type CalendarRuleDialect = {
  readonly weekdays?: "upper" | "lower";
  readonly monthDay?: "list" | "scalar";
  readonly ordinal?: { readonly weekday: string; readonly position: string };
};

export type CalendarReadOnly = {
  readonly column: string;
  readonly values: readonly string[];
};

/**
 * An app function `schema.name(calendar_id uuid, user_id uuid)`, or the
 * authorization provider's per-row grants of `key` on its resource `rows` (its
 * `rowsWithFor` template, answered for the user asked about).
 */
export type CalendarAccessHook =
  | string
  | { readonly rows: string; readonly key: string };

export type CalendarAccessFunctions = {
  readonly read?: CalendarAccessHook;
  readonly write?: CalendarAccessHook;
  readonly share?: CalendarAccessHook;
};

/** `blocks.calendar.options.workingHours`. */
export type CalendarWorkingHoursOptions = {
  /**
   * `"employee"` keys working hours by a row of the employees block, so staff
   * without an account have hours. Default `"user"`.
   */
  readonly owner?: "user" | "employee";
  /**
   * Weeks in the rota, 1 to 4. With 2 or more each stretch carries a `week`,
   * counted from `cycleAnchor`. Default 1.
   */
  readonly cycleWeeks?: number;
  /** The Monday week 1 starts on, `YYYY-MM-DD`. Default `2001-01-01`. */
  readonly cycleAnchor?: string;
  /**
   * An organization default week with breaks (`calendar_default_hours`), which
   * free/busy uses for people who set no hours of their own. Default `false`.
   */
  readonly defaults?: boolean;
};

/** `blocks.calendar.options`. */
export type CalendarSqlOptions = {
  /**
   * Columns of the app's own on the calendars table, which `create_calendar`
   * takes as `fields` and `list_calendars` returns under `fields`.
   */
  readonly access?: boolean;
  readonly accessFunctions?: CalendarAccessFunctions;
  readonly userFeed?: boolean;
  readonly feed?: ShareLinkFeedOptions;
  readonly recurrence?: "inline" | "table";
  readonly rdates?: boolean;
  readonly attendeeKey?: "email" | "any";
  readonly calendarDetails?: boolean;
  readonly ruleDialect?: CalendarRuleDialect;
  readonly readOnly?: CalendarReadOnly;
  /**
   * Alarms per calendar (`calendar_default_alarms`) that
   * `upsert_calendar_event` copies onto a new event that sets no `alarms`.
   * Needs the alarms table.
   */
  readonly defaultAlarms?: boolean;
  /**
   * Adds a gist exclusion constraint (ADR 0198) so a calendar has no two
   * opaque, single, timed events at the same time. Needs `btree_gist`, which
   * the module creates. Rows that already overlap make the migration fail.
   * Default `false`.
   */
  readonly noOverlap?: boolean;
  /**
   * Working hours by employee, a rota of several weeks and an organization
   * default week with breaks. Every part is off by default.
   */
  readonly workingHours?: CalendarWorkingHoursOptions;
};

export const calendarSqlOptions: BlockOptionsSchema<CalendarSqlOptions> =
  blockOptions<CalendarSqlOptions>({
    access: option.boolean({ default: false }),
    accessFunctions: option.unknown<CalendarAccessFunctions>(),
    userFeed: option.boolean({ default: false }),
    feed: option.unknown<ShareLinkFeedOptions>(),
    recurrence: option.string<"inline" | "table">({ default: "inline" }),
    rdates: option.boolean({ default: false }),
    attendeeKey: option.string<"email" | "any">({ default: "email" }),
    calendarDetails: option.boolean({ default: false }),
    ruleDialect: option.unknown<CalendarRuleDialect>(),
    readOnly: option.unknown<CalendarReadOnly>(),
    defaultAlarms: option.boolean({ default: false }),
    workingHours: option.unknown<CalendarWorkingHoursOptions>(),
    noOverlap: option.boolean({ default: false }),
  });
