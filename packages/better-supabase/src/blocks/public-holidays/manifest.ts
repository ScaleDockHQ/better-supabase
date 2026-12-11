import type { BlockOf } from "../define-block.ts";
import type { PublicHolidaysEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { publicHolidaysEvents } from "./events.ts";
import { createPublicHolidays } from "./public-holidays.ts";
import { holidayCalendarInputSchema } from "./schemas.ts";

/** The `public-holidays` block's manifest (ADR 0029). */
export const publicHolidaysBlock: BlockOf<
  "public-holidays",
  typeof createPublicHolidays,
  PublicHolidaysEvents
> = defineBlock({
  name: "public-holidays",
  sql: ["public-holidays"],
  events: publicHolidaysEvents,
  schemas: { holiday_calendar: { input: holidayCalendarInputSchema } },
  create: createPublicHolidays,
  category: "people",
  entities: { holiday_calendar: { mutability: "read-only" } },
  concerns: ["lifecycle"],
  description:
    "Public holiday calendars per country and region, seeded from built-in days for 2026 to 2030 and edited by hand, with a lookup that attendance, sick leave and time rules use to tell a holiday from a working day.",
});
