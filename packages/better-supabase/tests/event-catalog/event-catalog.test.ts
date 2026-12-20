import { Ajv2020 } from "ajv/dist/2020.js";
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import type { GeneratedBlocks } from "../../src/blocks/block-config.ts";

import { appTableEventSchema } from "../../src/blocks/app-table-events.ts";
import { BLOCK_MANIFESTS } from "../../src/blocks/registry.ts";
import {
  defineMachineEvents,
  statusEventTemplates,
} from "../../src/blocks/state-machine/events.ts";
import { blockConfigEntries } from "../../src/cli/gen/blocks.ts";
import { resolveConfig } from "../../src/config/index.ts";
import { defineEvents, event } from "../../src/core/event-map.ts";
import {
  CATALOG_EVENTS,
  CATALOG_SCHEMAS,
} from "../../src/event-catalog/catalog.generated.ts";
import { eventCatalog } from "../../src/event-catalog/index.ts";
import { eventDataschema } from "../../src/events/index.ts";
import { SQL_MODULES } from "../../src/sql/registry.ts";

const PUBLISHED = "https://unpkg.com/better-supabase/schemas/events-v1.json";

const blocksOf = (
  blocks: Parameters<typeof resolveConfig>[0]["blocks"] & {},
): GeneratedBlocks => blockConfigEntries(resolveConfig({ blocks }, "/project"));

// SAFETY: the generator writes the document, a JSON Schema with $defs.
const published = JSON.parse(
  readFileSync(
    new URL("../../schemas/events-v1.json", import.meta.url),
    "utf-8",
  ),
) as { readonly $id: string; readonly $defs: Record<string, object> };

const ajv = (): Ajv2020 =>
  new Ajv2020({ allowUnionTypes: true, strict: false, validateFormats: false });

describe("the generated catalog", () => {
  it("has every event type of every block, and the state machine's", () => {
    const types = [
      ...BLOCK_MANIFESTS.flatMap((block) => block.events.types),
      ...statusEventTemplates.types,
    ];

    expect(Object.keys(CATALOG_EVENTS).toSorted()).toStrictEqual(
      [...new Set(types)].toSorted(),
    );
  });

  it("requires only keys the SQL writes", () => {
    const missing = Object.values(SQL_MODULES).flatMap((module) =>
      Object.entries(module.names?.events ?? {}).flatMap(([type, spec]) => {
        const name = CATALOG_EVENTS[type]?.schema ?? "";
        const required = CATALOG_SCHEMAS[name]?.["required"];

        return (Array.isArray(required) ? required : [])
          .filter((key) => spec?.payload.includes(String(key)) === false)
          .map((key) => `${type}: ${String(key)}`);
      }),
    );

    expect(missing).toStrictEqual([]);
  });

  it("gives an event the same version in SQL as in the event map", () => {
    const wrong = Object.values(SQL_MODULES).flatMap((module) =>
      Object.entries(module.names?.events ?? {})
        .filter(
          ([type, spec]) =>
            (spec?.version ?? 1) !== (CATALOG_EVENTS[type]?.version ?? 1),
        )
        .map(([type]) => `${module.name}: ${type}`),
    );

    expect(wrong).toStrictEqual([]);
  });

  it("publishes a document every dataschema resolves in", () => {
    const validator = ajv();
    validator.addSchema(published);
    const url = eventDataschema();

    const uri = url({
      type: "order.placed",
      schemaVersion: 1,
      source: "better-supabase/orders",
    });

    expect(uri).toBe(`${PUBLISHED}#/$defs/order.placed.v1`);
    expect(published.$id).toBe(PUBLISHED);

    const validate = validator.getSchema(
      `${PUBLISHED}#/$defs/*.status_changed.v1`,
    );

    const data = {
      id: "1",
      from: null,
      to: "won",
      reason: null,
      organizationId: null,
      subjectType: "deal",
      subjectId: "1",
    };

    expect(validate?.(data)).toBe(true);
    expect(validate?.({ ...data, to: 3 })).toBe(false);

    // Every entry compiles.
    const failed = Object.keys(published.$defs).filter(
      (key) =>
        typeof validator.getSchema(`${PUBLISHED}#/$defs/${key}`) !== "function",
    );

    expect(failed).toEqual([]);
  }, 60_000);
});

describe("eventCatalog", () => {
  it("lists the installed blocks' events with their schema", () => {
    const catalog = eventCatalog(blocksOf({ orders: {} }));

    expect(catalog.get("order.placed")).toMatchObject({
      type: "order.placed",
      version: 1,
      blocks: ["orders"],
      subject: "orders",
      schemaName: "CommerceSubjectEventData",
      dataschema: `${PUBLISHED}#/$defs/order.placed.v1`,
    });

    expect(catalog.get("deal.won")).toBeUndefined();

    expect(catalog.entries.map((entry) => entry.type)).toStrictEqual(
      catalog.entries.map((entry) => entry.type).toSorted(),
    );
  });

  it("lists an event two blocks record once", () => {
    const { entries } = eventCatalog(
      blocksOf({ memberships: {}, organizations: {}, waitlist: {} }),
    );

    expect(
      entries.filter((entry) => entry.type === "organization.member_added"),
    ).toHaveLength(1);
  });

  it("uses the names the app gave a block's records", () => {
    const catalog = eventCatalog(
      blocksOf({ tasks: { names: { task: "ticket" } } }),
    );

    expect(catalog.get("task.created")).toBeUndefined();

    const entry = catalog.get("ticket.created");

    expect(entry).toMatchObject({ subject: "tickets", blocks: ["tasks"] });
    // The published schema has the former names.
    expect(entry?.dataschema).toBeUndefined();
    expect(JSON.stringify(entry?.schema)).not.toContain('"taskId"');
  });

  it("adds the machines' events, unless a block records one itself", () => {
    const catalog = eventCatalog(
      blocksOf({ shipments: {} }),
      defineMachineEvents(["deal", "shipment"], ["deal"]),
    );

    expect(catalog.get("deal.status_changed")).toMatchObject({
      blocks: ["state-machine"],
      dataschema: `${PUBLISHED}#/$defs/*.status_changed.v1`,
    });
    expect(catalog.get("deal.status_paused")).toBeDefined();
    expect(catalog.get("shipment.status_paused")).toBeUndefined();
    expect(catalog.get("shipment.status_changed")?.blocks).toStrictEqual([
      "shipments",
    ]);
  });

  it("adds the app's events, with the schema of a validator", () => {
    const catalog = eventCatalog(
      {},
      defineEvents({
        "task.created": event(appTableEventSchema, { version: 2 }),
        "survey.sent": event<{ id: string }>({ public: true }),
      }),
    );

    expect(catalog.get("task.created")).toMatchObject({
      version: 2,
      blocks: [],
      public: false,
      schema: { type: "object", required: ["id"] },
    });

    expect(catalog.get("survey.sent")).toStrictEqual({
      type: "survey.sent",
      version: 1,
      blocks: [],
      public: true,
      schema: { type: "object" },
    });
  });

  it("writes a document of its own for an app that serves one", () => {
    const id = "https://app.example/events.json";

    const document = eventCatalog(
      blocksOf({ tasks: { names: { task: "ticket" } } }),
    ).document({ id, title: "Events" });

    const validator = ajv();
    validator.addSchema(document);

    const uri = eventDataschema(id)({ type: "ticket.created" });

    expect(uri).toBe(`${id}#/$defs/ticket.created.v1`);
    expect(validator.getSchema(uri ?? "")).toBeTypeOf("function");
  });
});

describe("eventDataschema", () => {
  const url = eventDataschema();

  it("names the one schema of every machine's events", () => {
    expect(
      url({
        type: "deal.status_changed",
        schemaVersion: 1,
        source: "better-supabase/state-machine",
      }),
    ).toBe(`${PUBLISHED}#/$defs/*.status_changed.v1`);
  });

  it("names none for an event of the app", () => {
    expect(url({ type: "survey.sent", source: "app/survey" })).toBeUndefined();
    expect(url({ type: "survey.sent" })).toBeUndefined();

    expect(
      url({ type: "task.created", source: "better-supabase/app-tables" }),
    ).toBeUndefined();
  });
});
