import { existsSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";
import type { CliEnv } from "../env.ts";
import type { IntrospectOptions } from "../introspect/index.ts";
import type { IntrospectionSource } from "../introspect/source.ts";
import type { Snapshot } from "../introspect/types.ts";
import type { SupabaseConfig } from "../supabase-config.ts";

import { resolveShares } from "../../config/shares.ts";
import { databaseUrl } from "../config.ts";
import { accessToken } from "../core/credentials.ts";
import { CliError, errorText } from "../core/errors.ts";
import { connect } from "../db.ts";
import { apiTypeSchemas, BLOCK_SCHEMA } from "../gen/api-schemas.ts";
import { bootstrapFunctionNames } from "../gen/bootstrap-tables.ts";
import { cachedIntrospect, cachedReplay } from "../introspect/cache.ts";
import { introspect } from "../introspect/index.ts";
import { liteDriverOf, liteSource } from "../introspect/lite.ts";
import { replayFiles, replaySource } from "../introspect/replay.ts";
import { managementSource, pgSource } from "../introspect/source.ts";
import {
  TypegenMissingError,
  validateGeneratorMetadata,
} from "../introspect/typegen.ts";
import {
  apiExtraSearchPath,
  pgFunctionHooks,
  readSupabaseConfig,
} from "../supabase-config.ts";

const SNAPSHOT_SCHEMA_URL =
  "https://unpkg.com/better-supabase/schemas/snapshot-v3.json";

/** Where `gen --save-snapshot` writes when `database.source.snapshot` is unset. */
export const DEFAULT_SNAPSHOT_PATH = "supabase/snapshot.json";

/** Schemas that are always read, for doctor checks on helper functions. */
const EXTRA_SCHEMAS = [BLOCK_SCHEMA];

/**
 * Schemas of schema-qualified `authorization.tables` names. An unqualified name
 * uses `config.schemas`, so it adds nothing here.
 */
export function declaredTableSchemas(
  config: ResolvedConfig,
): readonly string[] {
  const schemas = new Set<string>();

  for (const name of Object.keys(resolveShares(config).tables)) {
    const dot = name.indexOf(".");

    if (dot > 0) {
      schemas.add(name.slice(0, dot));
    }
  }

  return [...schemas];
}

export interface SnapshotSource {
  readonly snapshotPath?: string;
  readonly dbUrl?: string;
  readonly projectRef?: string;
  /** Ignore `source.snapshot` and read the database. */
  readonly live?: boolean;
  /** Replay the project's SQL files into an in-memory Postgres instead. */
  readonly sql?: boolean;
  /** Ends the database connection or Management API request (Ctrl-C). */
  readonly signal?: AbortSignal;
  /** Reuses the snapshot cached for an unchanged catalog fingerprint. */
  readonly cache?: boolean;
  /**
   * Schemas to read on top of the config. Doctor passes the schemas named by
   * `authorization.tables`, which may sit outside `schemas`.
   */
  readonly extraSchemas?: readonly string[];
}

type Env = CliEnv;

export interface ManagementTarget {
  readonly projectRef: string;
  readonly accessToken: string;
  readonly apiUrl?: string;
}

/** The hosted project to read through the Management API, if any. */
export function managementTarget(
  config: ResolvedConfig,
  env: Env,
  source: SnapshotSource,
): ManagementTarget | undefined {
  if (source.dbUrl) {
    return undefined;
  }

  const projectRef =
    source.projectRef ??
    (config.source.dbUrl ? undefined : config.source.projectRef);

  if (!projectRef) {
    return undefined;
  }

  const token = accessToken(config, env);

  if (!token) {
    throw new CliError(
      "auth_required",
      `Reading project ${projectRef} needs a Supabase access token. Set SUPABASE_ACCESS_TOKEN to a token scoped to this project (https://supabase.com/dashboard/account/tokens), or read the database with $DATABASE_URL, $SUPABASE_DB_URL or --db-url-stdin.`,
      { flag: "SUPABASE_ACCESS_TOKEN" },
    );
  }

  return {
    projectRef,
    accessToken: token.value,
    ...(env.SUPABASE_API_URL ? { apiUrl: env.SUPABASE_API_URL } : {}),
  };
}

/**
 * Where to read the schema from: `--db-url-stdin`, `--project-ref`, then the
 * config's `source.dbUrl` / `source.projectRef`, a Supabase Lite project's
 * `[db] driver`, `$DATABASE_URL`, `$SUPABASE_DB_URL`, and finally the local
 * stack.
 */
export async function openSource(
  config: ResolvedConfig,
  env: Env,
  source: SnapshotSource,
  open: typeof connect = connect,
): Promise<IntrospectionSource> {
  if (source.dbUrl) {
    return pgSource(source.dbUrl, open, source.signal);
  }

  const target = managementTarget(config, env, source);

  if (target) {
    return managementSource({
      ...target,
      ...(source.signal ? { signal: source.signal } : {}),
    });
  }

  if (!config.source.dbUrl && config.source.lite !== false) {
    const ref =
      source.projectRef ??
      (source.dbUrl ? undefined : config.source.projectRef);

    const toml = await readSupabaseConfig(
      config.root,
      ref ? { projectRef: ref } : {},
    );

    const driver =
      liteDriverOf(toml) ??
      (config.source.lite === true ? "sqlite-postgres" : undefined);

    if (driver) {
      return liteSource(config.root, toml, driver, open);
    }
  }

  return pgSource(await databaseUrl(config, env), open, source.signal);
}

/** Whether `getSnapshot` reads a saved file rather than a database. */
export function snapshotFile(
  config: ResolvedConfig,
  source: SnapshotSource,
): string | undefined {
  return (
    source.snapshotPath ??
    (source.live || source.sql || source.dbUrl || source.projectRef
      ? undefined
      : config.source.snapshot)
  );
}

/**
 * Whether the schema comes from the project's SQL files: asked for, or
 * `database.source.sql` with no flag that names another source.
 */
export function readsSql(
  config: ResolvedConfig,
  source: SnapshotSource,
): boolean {
  return (
    source.sql === true ||
    (config.source.sql === true &&
      snapshotFile(config, source) === undefined &&
      !source.live &&
      !source.dbUrl &&
      !source.projectRef)
  );
}

/** The schemas and catalog details every source reads. */
function readOptions(
  config: ResolvedConfig,
  source: SnapshotSource,
  toml: SupabaseConfig | undefined,
): {
  readonly schemas: readonly string[];
  readonly options: IntrospectOptions;
} {
  return {
    schemas: [
      ...new Set([
        ...config.schemas,
        ...apiTypeSchemas(config),
        ...EXTRA_SCHEMAS,
        ...(source.extraSchemas ?? []),
      ]),
    ],
    options: {
      hooks: toml ? pgFunctionHooks(toml.document) : [],
      functions: bootstrapFunctionNames(config),
      shareable: config.authorization !== undefined,
      extraSearchPath: toml ? apiExtraSearchPath(toml.document) : [],
    },
  };
}

/**
 * Loads a saved snapshot or introspects the database. With `shared`, it
 * introspects over that source and leaves closing it to the caller, so later
 * queries reuse the connection.
 */
export async function getSnapshot(
  config: ResolvedConfig,
  env: Env,
  source: SnapshotSource,
  open: typeof connect = connect,
  shared?: () => Promise<IntrospectionSource>,
): Promise<Snapshot> {
  const path = snapshotFile(config, source);

  if (path) {
    return getSnapshotFile(resolve(config.root, path), path);
  }

  if (readsSql(config, source)) {
    const toml = await readSupabaseConfig(config.root, {});
    const files = await replayFiles(config.root, toml);
    const { schemas, options } = readOptions(config, source, toml);

    const read = async (): Promise<Snapshot> => {
      const db = await replaySource(files);

      try {
        return await introspect(db.queryable, schemas, options);
      } finally {
        await db.close();
      }
    };

    return source.cache
      ? cachedReplay(config.root, files, [schemas, options], read)
      : read();
  }

  const ref =
    source.projectRef ??
    (source.dbUrl || config.source.dbUrl
      ? undefined
      : config.source.projectRef);

  const [tomlRead, opened] = await Promise.allSettled([
    readSupabaseConfig(config.root, ref ? { projectRef: ref } : {}),
    shared ? shared() : openSource(config, env, source, open),
  ]);

  if (tomlRead.status === "rejected") {
    if (opened.status === "fulfilled" && !shared) {
      await opened.value.close().catch(() => undefined);
    }

    throw tomlRead.reason;
  }

  if (opened.status === "rejected") {
    throw opened.reason;
  }

  const db = opened.value;
  const { schemas, options } = readOptions(config, source, tomlRead.value);

  try {
    const read = (): Promise<Snapshot> =>
      introspect(db.queryable, schemas, options);

    return await (source.cache
      ? cachedIntrospect(
          config.root,
          db,
          [
            schemas,
            options.extraSearchPath,
            options.hooks,
            options.functions,
            options.shareable,
          ],
          read,
        )
      : read());
  } finally {
    if (!shared) {
      await db.close();
    }
  }
}

async function getSnapshotFile(
  absolute: string,
  label: string = absolute,
): Promise<Snapshot> {
  if (!existsSync(absolute)) {
    throw new CliError("not_found", `Snapshot not found: ${label}`);
  }

  return parseSnapshot(JSON.parse(await readFile(absolute, "utf-8")), label);
}

/** Validates a parsed snapshot document. */
export async function parseSnapshot(
  data: unknown,
  label: string = "snapshot",
): Promise<Snapshot> {
  // The CLI's introspection cache stores `{ key, snapshot }`; read the snapshot.
  const unwrapped =
    typeof data === "object" &&
    data !== null &&
    !("version" in data) &&
    "key" in data &&
    "snapshot" in data
      ? data.snapshot
      : data;

  // SAFETY: every field is checked below before the document is returned as a Snapshot.
  const doc = unwrapped as Partial<Snapshot> | null;

  const found: unknown = doc?.version;

  if (!doc || typeof doc !== "object" || found !== 3) {
    throw new CliError(
      "invalid_input",
      `${label} is not a version 3 snapshot. Run \`better-supabase gen --save-snapshot\` to refresh it.`,
    );
  }

  if (
    !Array.isArray(doc.schemas) ||
    !doc.extras ||
    !Array.isArray(doc.extras.tables)
  ) {
    throw new CliError(
      "invalid_input",
      `${label} is missing "schemas" or "extras".`,
    );
  }

  // Snapshots taken before typegen 0.11 hold a domain's base type here instead
  // of in `generator.types`, so a function that uses one would become `unknown`.
  if (doc.extras.domains?.some((domain) => "baseType" in domain)) {
    throw new CliError(
      "invalid_input",
      `${label} records domains the way better-supabase 0.113 did. Run \`better-supabase gen --save-snapshot\` to refresh it.`,
    );
  }

  let generator;

  try {
    generator = await validateGeneratorMetadata(doc.generator);
  } catch (cause) {
    if (cause instanceof TypegenMissingError) {
      throw cause;
    }

    throw new CliError(
      "invalid_input",
      `${label} has invalid "generator" metadata: ${errorText(cause)}`,
      { cause },
    );
  }

  // A version 2 snapshot upgrades as it is: every field version 3 adds is
  // optional, so it reads as a version 3 snapshot that has none of them.
  return {
    version: 3,
    schemas: doc.schemas,
    generator,
    extras: {
      tables: doc.extras.tables,
      // oxlint-disable-next-line typescript/no-unnecessary-condition -- snapshots from older releases have no buckets.
      buckets: doc.extras.buckets ?? [],
      // oxlint-disable-next-line typescript/no-unnecessary-condition -- snapshots from older releases have no realtime.
      realtime: doc.extras.realtime ?? [],
      ...(doc.extras.roleSettings
        ? { roleSettings: doc.extras.roleSettings }
        : {}),
      ...(doc.extras.functions ? { functions: doc.extras.functions } : {}),
      ...(doc.extras.functionSources
        ? { functionSources: doc.extras.functionSources }
        : {}),
      ...(doc.extras.hooks ? { hooks: doc.extras.hooks } : {}),
      ...(doc.extras.functionComments
        ? { functionComments: doc.extras.functionComments }
        : {}),
      ...(doc.extras.functionInventory
        ? { functionInventory: doc.extras.functionInventory }
        : {}),
      ...(doc.extras.viewColumnComments
        ? { viewColumnComments: doc.extras.viewColumnComments }
        : {}),
      ...(doc.extras.domains ? { domains: doc.extras.domains } : {}),
    },
  };
}

/**
 * Containers at this depth or shallower spread over lines, so the document and
 * its `generator` and `extras` sections are indented; every entry inside them
 * (a function, a column, a table) is one line. A diff still names the entry
 * that changed, and the file is about half the size of an indented one.
 */
const SPREAD_DEPTH = 2;

const isObject = (value: unknown): value is Readonly<Record<string, unknown>> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

/**
 * One JSON line; `undefined` is `null`, as `JSON.stringify` writes it in an
 * array.
 */
const oneLine = (value: unknown): string =>
  value === undefined ? "null" : JSON.stringify(value);

/**
 * `JSON.stringify` of `value`, with containers down to `SPREAD_DEPTH` spread
 * over lines.
 */
function entryLines(value: unknown, depth: number): string {
  const pad = "  ".repeat(depth);

  if (depth <= SPREAD_DEPTH && Array.isArray(value) && value.length > 0) {
    const items = value.map((item: unknown) => `${pad}  ${oneLine(item)}`);

    return `[\n${items.join(",\n")}\n${pad}]`;
  }

  if (depth <= SPREAD_DEPTH && isObject(value)) {
    const entries = Object.entries(value).filter(
      ([, item]) => item !== undefined,
    );

    if (entries.length > 0) {
      const lines = entries.map(
        ([key, item]) =>
          `${pad}  ${JSON.stringify(key)}: ${entryLines(item, depth + 1)}`,
      );

      return `{\n${lines.join(",\n")}\n${pad}}`;
    }
  }

  return oneLine(value);
}

/**
 * The snapshot file: the published `$schema` first, one line per entry, and
 * each function's `complete_statement` empty. That field repeats `definition`
 * in a `create function` statement, postgrest-typegen only checks that it is a
 * string, and nothing here reads it, so it would double the file for nothing.
 */
export function serializeSnapshot(snapshot: Snapshot): string {
  const { $schema: _ignored, ...rest } = snapshot;

  const functions = rest.generator.functions.map((fn) => ({
    ...fn,
    complete_statement: "",
  }));

  return `${entryLines(
    {
      $schema: SNAPSHOT_SCHEMA_URL,
      ...rest,
      generator: { ...rest.generator, functions },
    },
    0,
  )}\n`;
}
