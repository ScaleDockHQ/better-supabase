import { findSpec } from "./manifest.ts";

/** Where the package's `schemas/` folder is served. */
export const SCHEMAS_URL = "https://unpkg.com/better-supabase/schemas/";

/** The runnable commands that print no `data`: `mcp` speaks JSON-RPC instead. */
export const COMMANDS_WITHOUT_DATA: readonly string[] = ["mcp"];

/** The commands whose whole `data` is a document with a schema of its own. */
const DOCUMENT_SCHEMAS: ReadonlyMap<string, string> = new Map([
  ["config actions", "config-actions-v1.json"],
  ["config policies", "config-policies-v1.json"],
  ["spec emit", "spec-manifest-v1.json"],
  ["spec validate", "spec-manifest-v1.json"],
]);

/** The file under `schemas/` that describes the `data` the command prints. */
export const dataSchemaFile = (path: string): string =>
  DOCUMENT_SCHEMAS.get(path) ?? `cli-data/${path.replaceAll(" ", "-")}-v1.json`;

/**
 * The URL `--help --json` lists for a command's `data`. Commands the app
 * registers are not in the manifest, so they have no schema.
 */
export const dataSchemaUrl = (path: string): string | undefined =>
  findSpec(path.split(" ")) === undefined ||
  COMMANDS_WITHOUT_DATA.includes(path)
    ? undefined
    : `${SCHEMAS_URL}${dataSchemaFile(path)}`;
