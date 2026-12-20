import { describe, expect, it } from "vitest";

import type { StandardSchemaV1 } from "../../../src/core/standard.ts";

import {
  createCustomObjects,
  customObjectsBlock,
  customObjectsEvents,
} from "../../../src/blocks/custom-objects/index.ts";
import { encodePageCursor } from "../../../src/core/cursor.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-12-01T10:00:00Z";

const FIELD = {
  id: "f1",
  key: "plate",
  label: "Plate",
  type: "text",
  settings: {},
  target: null,
  required: true,
  unique: true,
  indexed: false,
  position: 0,
  archivedAt: null,
  createdAt: AT,
  updatedAt: AT,
};

const OBJECT = {
  id: "obj",
  organizationId: "o",
  key: "vehicle",
  singularLabel: "Vehicle",
  pluralLabel: "Vehicles",
  icon: "car",
  titleField: "plate",
  version: 2,
  archivedAt: null,
  createdBy: "u1",
  createdAt: AT,
  updatedAt: AT,
  fields: [
    FIELD,
    {
      ...FIELD,
      id: "f2",
      key: "fuel",
      label: "Fuel",
      type: "select",
      settings: { options: [{ value: "diesel", label: "Diesel" }] },
      required: false,
      unique: false,
      position: 1,
    },
  ],
};

const RECORD = {
  id: "r1",
  organizationId: "o",
  objectId: "obj",
  objectKey: "vehicle",
  title: "AB-1",
  data: { plate: "AB-1" },
  createdBy: "u1",
  updatedBy: null,
  createdAt: AT,
  updatedAt: AT,
};

/** A Standard Schema that wants `plate` to be a string. */
const plateSchema: StandardSchemaV1<unknown, { plate: string }> = {
  "~standard": {
    version: 1,
    vendor: "test",
    validate: (value) =>
      typeof value === "object" &&
      value !== null &&
      "plate" in value &&
      typeof value.plate === "string"
        ? { value: { plate: value.plate } }
        : { issues: [{ message: "plate must be text" }] },
  },
};

describe("custom objects client", () => {
  it("defines objects and changes fields with expectedVersion", async () => {
    const fake = fieldsTransport({
      create_custom_object: () => OBJECT,
      update_custom_object: () => OBJECT,
      archive_custom_object: () => ({ ...OBJECT, archivedAt: AT }),
      restore_custom_object: () => OBJECT,
      get_custom_object: () => null,
      list_custom_objects: () => [OBJECT],
      create_custom_object_field: () => OBJECT,
      update_custom_object_field: () => OBJECT,
      archive_custom_object_field: () => OBJECT,
      restore_custom_object_field: () => OBJECT,
    });

    const objects = createCustomObjects({ transport: fake });
    const version = Temporal.Instant.from(AT);

    const created = await objects
      .createObject({
        organizationId: "o",
        key: "vehicle",
        singularLabel: "Vehicle",
        pluralLabel: "Vehicles",
        fields: [{ key: "plate", label: "Plate", type: "text" }],
      })
      .orThrow();

    expect(created.fields.map((field) => field.key)).toEqual(["plate", "fuel"]);
    expect(created.fields[1]?.settings).toEqual({
      options: [{ value: "diesel", label: "Diesel" }],
    });
    expect(created.icon).toBe("car");
    expect(created.archivedAt).toBeUndefined();

    await objects.updateObject({
      objectId: "obj",
      changes: { icon: null },
      expectedVersion: version,
    });

    expect(
      (await objects.archiveObject({ objectId: "obj" }).orThrow()).archivedAt,
    ).toEqual(version);

    await objects.restoreObject({ objectId: "obj" });

    expect(
      await objects.getObject({ organizationId: "o", key: "boat" }).orThrow(),
    ).toBeUndefined();
    expect(
      await objects.listObjects({ organizationId: "o" }).orThrow(),
    ).toHaveLength(1);

    await objects.addField({
      objectId: "obj",
      field: { key: "vin", label: "VIN", type: "text", unique: true },
      expectedVersion: version,
    });
    await objects.updateField({
      objectId: "obj",
      key: "plate",
      changes: { type: "long_text" },
    });
    await objects.archiveField({ objectId: "obj", key: "fuel" });
    await objects.restoreField({ objectId: "obj", key: "fuel" });

    expect(fake.calls[0]).toEqual([
      "create_custom_object",
      {
        tenant: "o",
        key: "vehicle",
        singular_label: "Vehicle",
        plural_label: "Vehicles",
        icon: null,
        title_field: null,
        fields: [{ key: "plate", label: "Plate", type: "text" }],
      },
    ]);
    expect(fake.calls[1]).toEqual([
      "update_custom_object",
      { object: "obj", changes: { icon: null }, expected_version: AT },
    ]);
    expect(fake.calls[4]?.[1]).toEqual({ tenant: "o", key: "boat" });
    expect(fake.calls[5]?.[1]).toEqual({
      tenant: "o",
      include_archived: false,
    });
    expect(fake.calls[7]?.[1]).toEqual({
      object: "obj",
      key: "plate",
      changes: { type: "long_text" },
      expected_version: null,
    });
  });

  it("writes, reads and pages records with an opaque cursor", async () => {
    const fake = fieldsTransport({
      create_custom_object_record: () => RECORD,
      update_custom_object_record: () => ({
        ...RECORD,
        data: { plate: "AB-2" },
        updatedBy: "u2",
      }),
      delete_custom_object_record: () => true,
      get_custom_object_record: () => null,
      list_custom_object_records: (args) => ({
        items: [RECORD],
        hasMore: args["after"] === null,
        nextCursor: args["after"] === null ? ["v", "1200", "r1"] : null,
      }),
    });

    const objects = createCustomObjects({ transport: fake });

    const record = await objects
      .createRecord({
        organizationId: "o",
        object: "vehicle",
        data: { plate: "AB-1" },
      })
      .orThrow();

    expect(record).toEqual({
      ...RECORD,
      createdAt: Temporal.Instant.from(AT),
      updatedAt: Temporal.Instant.from(AT),
      updatedBy: undefined,
    });

    const updated = await objects
      .updateRecord({
        recordId: "r1",
        data: { plate: "AB-2" },
        expectedVersion: record.updatedAt,
      })
      .orThrow();

    expect(updated.updatedBy).toBe("u2");
    expect(await objects.deleteRecord({ recordId: "r1" }).orThrow()).toBe(true);
    expect(await objects.getRecord("r1").orThrow()).toBeUndefined();

    const page = await objects
      .listRecords({
        organizationId: "o",
        object: "vehicle",
        filters: [{ field: "mileage", op: "gte", value: 1000 }],
        sort: "mileage",
        direction: "asc",
        limit: 10,
      })
      .orThrow();

    expect(page.hasMore).toBe(true);
    expect(page.nextCursor).toBe(encodePageCursor(["v", "1200", "r1"]));

    const last = await objects
      .listRecords({
        organizationId: "o",
        object: "vehicle",
        after: page.nextCursor ?? "",
      })
      .orThrow();

    expect(last.nextCursor).toBeUndefined();
    expect(fake.calls.at(-1)?.[1]).toEqual({
      tenant: "o",
      object: "vehicle",
      filters: [],
      sort: null,
      direction: null,
      after: ["v", "1200", "r1"],
      page_size: null,
      q: null,
    });

    const bad = await objects.listRecords({
      organizationId: "o",
      object: "vehicle",
      after: "not a cursor",
    });

    expect(bad.ok ? undefined : bad.error.hint).toBe("CURSOR_INVALID");
  });

  it("types and checks the data of objects with a schema", async () => {
    const fake = fieldsTransport({
      get_custom_object_record: () => ({ ...RECORD, data: { plate: 7 } }),
      list_custom_object_records: () => ({
        items: [RECORD],
        hasMore: false,
        nextCursor: null,
      }),
    });

    const objects = createCustomObjects({
      transport: fake,
      schemas: { vehicle: plateSchema },
    });

    const page = await objects
      .listRecords({ organizationId: "o", object: "vehicle" })
      .orThrow();

    const plate: string | undefined = page.items[0]?.data.plate;

    expect(plate).toBe("AB-1");

    const read = await objects.getRecord("r1");

    expect(read.ok ? undefined : read.error.kind).toBe("validation");
  });

  it("declares its entities, limits and events", () => {
    expect(customObjectsBlock.name).toBe("custom-objects");
    expect(Object.keys(customObjectsBlock.entities)).toEqual([
      "custom_object",
      "custom_object_record",
    ]);
    expect(customObjectsBlock.limits).toEqual({
      createRecord: { meter: "custom_object_records_created" },
    });
    expect(customObjectsEvents.types).toContain("custom_object_record.created");
  });
});
