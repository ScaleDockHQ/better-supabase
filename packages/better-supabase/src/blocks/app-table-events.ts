import type {
  StandardJSONSchemaV1,
  StandardSchemaV1,
} from "@standard-schema/spec";

import { isRecord } from "../core/guards.ts";

/**
 * The data of an app table event (ADR 0048): `<type>.created`, `.updated` and
 * `.deleted`, written by the trigger `tables.<table>.events` adds.
 */
export interface AppTableEventData {
  /** The row id. */
  readonly id: string | number;
  /** The row's tenant, for tables kept per tenant. */
  readonly organizationId?: string;
  /** Set when the table registers a subject. */
  readonly subjectType?: string;
  readonly subjectId?: string;
  /** The columns an update changed, `updated_at` left out. */
  readonly changed?: readonly string[];
  /** The values of the columns in `events.include`. */
  readonly [column: string]: unknown;
}

/** What `appTableEventSchema` is: a Standard Schema with its JSON Schema. */
export interface AppTableEventSchema {
  readonly "~standard": StandardSchemaV1.Props<unknown, AppTableEventData> &
    StandardJSONSchemaV1.Props<unknown, AppTableEventData>;
}

const JSON_SCHEMA = {
  type: "object",
  properties: {
    id: { type: ["string", "number"], description: "The row id." },
    organizationId: {
      type: ["string", "null"],
      description: "The row's tenant, for tables kept per tenant.",
    },
    subjectType: { type: ["string", "null"] },
    subjectId: { type: ["string", "null"] },
    changed: {
      type: ["array", "null"],
      items: { type: "string" },
      description: "The columns an update changed.",
    },
  },
  required: ["id"],
};

/**
 * The schema of an app table event's data, which `blocks.generated.ts` gives
 * each one, so `eventCatalog` can document it.
 */
export const appTableEventSchema: AppTableEventSchema = {
  "~standard": {
    version: 1,
    vendor: "better-supabase",
    validate: (value) =>
      isAppTableEventData(value)
        ? { value }
        : { issues: [{ message: "Expected an object with the row's id" }] },
    jsonSchema: { input: () => JSON_SCHEMA, output: () => JSON_SCHEMA },
  },
};

function isAppTableEventData(value: unknown): value is AppTableEventData {
  return (
    isRecord(value) &&
    (typeof value["id"] === "string" || typeof value["id"] === "number")
  );
}
