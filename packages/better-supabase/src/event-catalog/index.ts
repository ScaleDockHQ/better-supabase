import type { StandardJSONSchemaV1 } from "@standard-schema/spec";

import type { GeneratedBlocks } from "../blocks/block-config.ts";
import type { EntityNames } from "../core/entity-naming.ts";
import type { Events } from "../core/event-map.ts";
import type { JsonSchema } from "../spec/model.ts";
import type { CatalogEvent } from "./catalog-types.ts";

import { entityNames } from "../core/entity-naming.ts";
import { isRecord } from "../core/guards.ts";
import { CATALOG_EVENTS, CATALOG_SCHEMAS } from "./catalog.generated.ts";
import { EVENT_SCHEMAS_URL, schemaKey, schemaUri } from "./schema-url.ts";

/** One event of `eventCatalog`, under the names the app configured. */
export interface EventCatalogEntry {
  /** Such as `order.placed`, without the CloudEvents prefix. */
  readonly type: string;
  /** The version of its data. */
  readonly version: number;
  /** The blocks that record it; empty for an event of the app. */
  readonly blocks: readonly string[];
  /**
   * The collection its subject starts with: `orders` in `orders/<id>`. Unset
   * for an event only a client reports, which the outbox never holds.
   */
  readonly subject?: string;
  /** Whether it is meant for webhook subscribers. */
  readonly public: boolean;
  /** The JSON Schema (2020-12) of its data; open for an event without one. */
  readonly schema: JsonSchema;
  /** The name of the schema, which events with the same data share. */
  readonly schemaName?: string;
  /**
   * Where better-supabase publishes the schema. Unset for an event of the app
   * and for one whose names the app changed; host `document()` for those.
   */
  readonly dataschema?: string;
}

/** What `EventCatalog.document` takes. */
export interface EventSchemasOptions {
  /** The URL the app serves the document at, which `dataschema` names. */
  readonly id: string;
  readonly title?: string;
  readonly description?: string;
}

/** The events an app's outbox holds, with the schema of each. */
export interface EventCatalog {
  /** Sorted by type. */
  readonly entries: readonly EventCatalogEntry[];
  get(type: string): EventCatalogEntry | undefined;
  /**
   * The schemas as one JSON Schema document with `$defs/<type>.v<version>`, for
   * an app that serves its own. Pass its URL to `eventDataschema`.
   */
  document(options: EventSchemasOptions): JsonSchema;
}

const OPEN: JsonSchema = { type: "object" };

/** `schema` with its keys under the configured entity names. */
function renamedSchema(schema: JsonSchema, names: EntityNames): JsonSchema {
  const properties = schema["properties"];
  const required = schema["required"];

  if (!names.renamed || !isRecord(properties)) {
    return schema;
  }

  return {
    ...schema,
    properties: Object.fromEntries(
      Object.entries(properties).map(([key, value]) => [
        names.rename(key),
        value,
      ]),
    ),
    ...(Array.isArray(required)
      ? { required: required.map((key) => names.rename(String(key))) }
      : {}),
  };
}

/** A block's event as the app's database records it. */
function blockEntry(
  type: string,
  event: CatalogEvent,
  names: EntityNames,
): EventCatalogEntry {
  const version = event.version ?? 1;
  const published = CATALOG_SCHEMAS[event.schema] ?? OPEN;
  const schema = renamedSchema(published, names);
  const name = names.rename(type);

  const unchanged =
    name === type && JSON.stringify(schema) === JSON.stringify(published);

  return {
    type: name,
    version,
    blocks: event.blocks,
    ...(event.subject === undefined
      ? {}
      : { subject: names.rename(event.subject) }),
    public: event.public === true,
    schema,
    ...(unchanged
      ? {
          schemaName: event.schema,
          dataschema: schemaUri(EVENT_SCHEMAS_URL, type, version),
        }
      : {}),
  };
}

/** The schema a validator writes for its output, when it can. */
function jsonSchemaOf(schema: object | undefined): JsonSchema {
  if (schema === undefined || !("~standard" in schema)) {
    return OPEN;
  }

  // SAFETY: every Standard JSON Schema field on ~standard is optional here,
  // and a missing one is handled below.
  const standard = schema["~standard"] as Partial<StandardJSONSchemaV1.Props>;
  const written = standard.jsonSchema?.output({ target: "draft-2020-12" });

  if (written === undefined) {
    return OPEN;
  }

  const { $schema: _, ...rest } = written;

  return rest;
}

/**
 * An event of `defineEvents`. One named `<record>.status_changed` (and the
 * other events of a state machine) has the schema the machine records.
 */
function appEntry(type: string, events: Events): EventCatalogEntry {
  const template = `*.${type.slice(type.indexOf(".") + 1)}`;
  const machine = CATALOG_EVENTS[template];

  if (machine !== undefined && events.schemas?.[type] === undefined) {
    const version = machine.version ?? 1;

    return {
      type,
      version,
      blocks: machine.blocks,
      ...(machine.subject === undefined ? {} : { subject: machine.subject }),
      public: machine.public === true,
      schema: CATALOG_SCHEMAS[machine.schema] ?? OPEN,
      schemaName: machine.schema,
      dataschema: schemaUri(EVENT_SCHEMAS_URL, template, version),
    };
  }

  return {
    type,
    version: events.versions?.[type] ?? 1,
    blocks: [],
    public: events.public?.includes(type) === true,
    schema: jsonSchemaOf(events.schemas?.[type]),
  };
}

/**
 * Every event the installed blocks and the app record, with its version and the
 * JSON Schema of its data: `eventCatalog(blockConfig, machineEvents,
 * appTableEvents)`, from `blocks.generated.ts`. Give it to
 * `events.cloudEvents.catalog` for AsyncAPI.
 *
 * It holds the schemas of every block, so import it where a document is built
 * and not in code a request runs.
 */
export function eventCatalog(
  blocks: GeneratedBlocks,
  ...appEvents: readonly Events[]
): EventCatalog {
  const found = new Map<string, EventCatalogEntry>();

  for (const [key, entry] of Object.entries(blocks)) {
    const block = entry.block ?? key;
    const names = entityNames(entry.names?.entities ?? []);

    for (const [type, event] of Object.entries(CATALOG_EVENTS)) {
      if (event.blocks.includes(block) && !type.startsWith("*.")) {
        const own = blockEntry(type, event, names);

        found.set(own.type, found.get(own.type) ?? own);
      }
    }
  }

  for (const events of appEvents) {
    for (const type of events.types) {
      found.set(type, found.get(type) ?? appEntry(type, events));
    }
  }

  const entries = [...found.values()].toSorted((a, b) =>
    a.type < b.type ? -1 : 1,
  );

  return {
    entries,
    get: (type) => found.get(type),
    document: ({ id, title, description }) => ({
      $schema: "https://json-schema.org/draft/2020-12/schema",
      $id: id,
      ...(title === undefined ? {} : { title }),
      ...(description === undefined ? {} : { description }),
      $defs: Object.fromEntries(
        entries.map((entry) => [
          schemaKey(entry.type, entry.version),
          entry.schema,
        ]),
      ),
    }),
  };
}
