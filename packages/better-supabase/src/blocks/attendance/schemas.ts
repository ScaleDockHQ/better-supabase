import type { EntitySchema } from "../entity-schema.ts";
import type { ClockInInput } from "./attendance.ts";

import { entitySchema } from "../entity-schema.ts";

/** What `clockIn` takes, with the bounds the SQL checks. */
export const clockInInputSchema: EntitySchema<ClockInInput> =
  entitySchema<ClockInInput>({
    title: "ClockInInput",
    fields: {
      userId: { kind: "uuid", optional: true },
      at: { kind: "instant", optional: true },
      source: {
        kind: "enum",
        values: ["web", "mobile", "kiosk", "manual"],
        optional: true,
      },
      location: { kind: "string", optional: true, maxLength: 200 },
      note: { kind: "string", optional: true, maxLength: 2000 },
      fields: {
        kind: "json",
        optional: true,
        description: "The extra columns to set.",
      },
    },
  });
