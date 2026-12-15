import { EVENT_SCHEMAS_URL, schemaUri } from "../event-catalog/schema-url.ts";

/** The part of an outbox event `eventDataschema` reads. */
export interface DataschemaEvent {
  readonly type: string;
  readonly schemaVersion?: number;
  readonly source?: string | null;
}

/** The sources of a row event an app table writes, which has no block schema. */
const APP_SOURCES: ReadonlySet<string> = new Set([
  "better-supabase/track_events",
  "better-supabase/app-tables",
]);

/** A state machine's events are published once, for any record. */
const MACHINE_SOURCE = "better-supabase/state-machine";

/**
 * Names each relayed event's schema, for `createOutbox({ dataschema })`.
 *
 * Without a URL it names the ones better-supabase publishes, for the events the
 * blocks record under their own names. An app that renames a block's records,
 * or wants its own events covered too, serves `eventCatalog(...).document({ id
 * })` and passes that URL, which then names the schema of every event.
 */
export function eventDataschema(
  url?: string,
): (event: DataschemaEvent) => string | undefined {
  return ({ type, schemaVersion = 1, source }) => {
    if (url !== undefined) {
      return schemaUri(url, type, schemaVersion);
    }

    if (
      source === undefined ||
      source === null ||
      !source.startsWith("better-supabase/") ||
      APP_SOURCES.has(source)
    ) {
      return;
    }

    return schemaUri(
      EVENT_SCHEMAS_URL,
      source === MACHINE_SOURCE
        ? `*.${type.slice(type.indexOf(".") + 1)}`
        : type,
      schemaVersion,
    );
  };
}
