/**
 * Pure CLI argument definitions shared between command implementations and
 * lightweight `--help` metadata modules, so `--help` never imports config
 * loaders, SQL templates or native parsers.
 */

/**
 * The connection string from stdin, for commands that connect but read no
 * schema.
 */
export const DB_URL_STDIN_ARG = {
  "db-url-stdin": {
    type: "boolean",
    description:
      "Read the connection string from stdin instead of the config, $DATABASE_URL or $SUPABASE_DB_URL",
  },
} as const;

/** The named local stack, for commands that connect to one. */
export const STACK_ARG = {
  stack: {
    type: "string",
    description:
      "Use the stack in supabase/stacks/<name>/config.toml (default $BETTER_SUPABASE_STACK) instead of the default local stack",
    valueHint: "name",
  },
} as const;

/**
 * Where to read the schema from, shared by gen, introspect, doctor, adopt and
 * apply.
 */
export const SOURCE_ARGS = {
  snapshot: {
    type: "string",
    description: "Read a saved snapshot instead of the database",
    valueHint: "file",
  },
  "db-url-stdin": {
    type: "boolean",
    description:
      "Read the connection string from stdin instead of the config, $DATABASE_URL or $SUPABASE_DB_URL",
  },
  "project-ref": {
    type: "string",
    description: "Read a hosted project through the Management API",
    valueHint: "ref",
  },
} as const;

/** The flags `gen --save-snapshot` reads. */
export const SAVE_SNAPSHOT_ARGS = {
  "save-snapshot": {
    type: "boolean",
    description:
      "Read the database and save the schema as a snapshot file instead of generating",
  },
  out: {
    type: "string",
    description:
      "With --save-snapshot: the snapshot file, defaulting to database.source.snapshot, supabase/snapshot.json, or supabase/generator-metadata.json. With --metadata: the directory to write every generated file into",
    valueHint: "file",
  },
  kind: {
    type: "string",
    description:
      "With --save-snapshot: snapshot (the default) or generator-metadata (postgrest-typegen's input)",
    valueHint: "snapshot|generator-metadata",
  },
} as const;

/** The files `gen --metadata` can write to stdout. */
export const EMITS = [
  "schema",
  "types",
  "zod",
  "valibot",
  "json-schema",
  "standard-schema",
] as const;
