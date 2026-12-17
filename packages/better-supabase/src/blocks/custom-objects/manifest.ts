import type { BlockOf } from "../define-block.ts";
import type { CustomObjectsEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { createCustomObjects } from "./custom-objects.ts";
import { customObjectsEvents } from "./events.ts";
import { customObjectsSqlOptions } from "./options.ts";

/** The `custom-objects` block's manifest (ADR 0029). */
export const customObjectsBlock: BlockOf<
  "custom-objects",
  typeof createCustomObjects,
  CustomObjectsEvents
> = defineBlock({
  name: "custom-objects",
  sql: ["custom-objects"],
  options: { "custom-objects": customObjectsSqlOptions },
  events: customObjectsEvents,
  create: createCustomObjects,
  category: "database",
  entities: {
    // A field is part of its object: addField, updateField, archiveField and
    // restoreField raise the object's version and record custom_object.updated.
    custom_object: {
      mutability: "editable",
      emits: { create: true, update: true, archive: true, restore: true },
      expectedVersion: true,
      idempotent: ["create"],
      permissions: {
        read: "custom_objects.read",
        manage: "custom_objects.manage",
      },
    },
    custom_object_record: {
      mutability: "editable",
      search: ["title"],
      emits: { create: true, update: true, delete: true },
      expectedVersion: true,
      idempotent: ["create"],
      permissions: {
        read: "custom_objects.read",
        create: "custom_objects.write",
        update: "custom_objects.write",
        delete: "custom_objects.write",
      },
    },
  },
  concerns: ["lifecycle", "search"],
  limits: { createRecord: { meter: "custom_object_records_created" } },
  meters: { createRecord: { meter: "custom_object_records_created" } },
  description:
    "Entity types a tenant defines at runtime, with typed fields (text, number, money, dates, selects, relations, users, email, url), and their records in one jsonb table: Postgres checks every write against the fields, keeps unique and indexed values in side tables, lists with filters, sorts and keyset pages, and registers records as subjects.",
});
