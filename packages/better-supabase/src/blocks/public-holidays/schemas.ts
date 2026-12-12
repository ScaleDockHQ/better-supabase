import type { EntitySchema } from "../entity-schema.ts";
import type { HolidayCalendarInput } from "./public-holidays.ts";

import { entitySchema } from "../entity-schema.ts";

/** What `saveCalendar` takes, with the bounds the SQL checks. */
export const holidayCalendarInputSchema: EntitySchema<HolidayCalendarInput> =
  entitySchema<HolidayCalendarInput>({
    title: "HolidayCalendarInput",
    fields: {
      country: { kind: "string", minLength: 2, maxLength: 2 },
      region: { kind: "string", optional: true, minLength: 1, maxLength: 6 },
      name: { kind: "string", optional: true, minLength: 1, maxLength: 200 },
      fields: {
        kind: "json",
        optional: true,
        description: "The extra columns to set.",
      },
    },
  });
