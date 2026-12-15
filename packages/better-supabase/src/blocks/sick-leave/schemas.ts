import type { EntitySchema } from "../entity-schema.ts";
import type { ReportSickInput } from "./sick-leave.ts";

import { entitySchema } from "../entity-schema.ts";

/** What `report` takes, with the bounds the SQL checks. */
export const reportSickInputSchema: EntitySchema<ReportSickInput> =
  entitySchema<ReportSickInput>({
    title: "ReportSickInput",
    fields: {
      userId: { kind: "uuid", optional: true },
      startedOn: { kind: "plainDate", optional: true },
      expectedReturnOn: { kind: "plainDate", optional: true },
      absenceBps: {
        kind: "integer",
        optional: true,
        minimum: 1,
        maximum: 10_000,
      },
      note: { kind: "string", optional: true, maxLength: 500 },
      fields: {
        kind: "json",
        optional: true,
        description: "The extra columns to set.",
      },
    },
  });
