/** The published data schemas of the blocks' events. */
export const EVENT_SCHEMAS_URL =
  "https://unpkg.com/better-supabase/schemas/events-v1.json";

/** The key of one version of an event's schema in a schemas document's `$defs`. */
export function schemaKey(type: string, version: number): string {
  return `${type}.v${String(version)}`;
}

/** The `dataschema` of one version of an event in the document at `url`. */
export function schemaUri(url: string, type: string, version: number): string {
  return `${url}#/$defs/${schemaKey(type, version)}`;
}
