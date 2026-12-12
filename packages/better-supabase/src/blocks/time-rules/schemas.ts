import type { EntitySchema } from "../entity-schema.ts";
import type { TimeRuleProfileInput } from "./time-rules.ts";

import { entitySchema } from "../entity-schema.ts";

/** What `saveProfile` takes, with the bounds the SQL checks. */
export const timeRuleProfileInputSchema: EntitySchema<TimeRuleProfileInput> =
  entitySchema<TimeRuleProfileInput>({
    title: "TimeRuleProfileInput",
    fields: {
      name: { kind: "string", minLength: 1, maxLength: 200 },
      defaultType: {
        kind: "string",
        optional: true,
        minLength: 1,
        maxLength: 60,
      },
      breakAfterMinutes: { kind: "integer", optional: true, minimum: 1 },
      breakMinutes: { kind: "integer", optional: true, minimum: 1 },
      timeZone: { kind: "string", optional: true, maxLength: 100 },
      country: { kind: "string", optional: true, minLength: 2, maxLength: 2 },
      region: { kind: "string", optional: true, minLength: 1, maxLength: 6 },
      rules: {
        kind: "json",
        array: true,
        optional: true,
        description:
          "The profile's rules in order: `{ name, hourType, component, multiplierBps, conditions }`. Replaces the ones it had.",
      },
      fields: {
        kind: "json",
        optional: true,
        description: "The extra columns to set.",
      },
    },
  });
