import { createRequire } from "node:module";
import { pathToFileURL } from "node:url";

import type { CliLiteConnection } from "../lite.ts";
import type { SupabaseConfig } from "../supabase-config.ts";
import type { SchemaFile } from "./lite.ts";
import type { IntrospectionSource } from "./source.ts";

import { CliError, errorText } from "../core/errors.ts";
import { schemaFiles } from "./lite.ts";
import {
  EXTENSION_STUBS,
  PGLITE_EXTENSIONS,
  PLATFORM_SQL,
} from "./platform-sql.ts";

/** Where PGlite's virtual file system looks for extension files. */
const EXTENSION_DIR = "/pglite/share/postgresql/extension";

/**
 * The parts of `@supabase/lite/pglite` a replay uses. Lite carries PGlite, so
 * the replay needs no dependency of its own.
 */
interface ReplayConnection extends Pick<CliLiteConnection, "close"> {
  readonly driver: CliLiteConnection["driver"] & {
    readonly waitReady: Promise<void>;
    readonly Module?: {
      readonly FS: { writeFile(path: string, contents: string): void };
    };
    exec(sql: string): Promise<unknown>;
  };
}

interface PgliteModule {
  createPgliteConnection(config: {
    readonly pgliteOptions: { readonly extensions: Record<string, unknown> };
  }): Promise<ReplayConnection>;
}

/** `@supabase/lite/pglite` and the PGlite extension modules next to it. */
async function getPglite(): Promise<
  | {
      readonly pglite: PgliteModule;
      readonly extensions: Record<string, unknown>;
    }
  | undefined
> {
  const specifier = "@supabase/lite/pglite";

  try {
    const resolved = import.meta.resolve(specifier);
    const from = createRequire(resolved);

    // SAFETY: @supabase/lite 0.11 exports `createPgliteConnection` with this shape; the catch covers a missing install.
    const pglite = (await import(resolved)) as PgliteModule;

    const extensions = Object.fromEntries(
      await Promise.all(
        Object.values(PGLITE_EXTENSIONS).map(async (entry) => {
          // SAFETY: every entry in PGLITE_EXTENSIONS is written `path#name`.
          const [path, name] = entry.split("#") as [string, string];
          const file = from.resolve(`@electric-sql/pglite/${path}`);

          // `require` resolves the CommonJS build, which has its own copy of
          // PGlite's classes. The module build sits beside it.
          // SAFETY: each PGlite extension module exports the extension under this name.
          const loaded = (await import(
            pathToFileURL(file.replace(/\.cjs$/, ".js")).href
          )) as Record<string, unknown>;

          return [name, loaded[name]] as const;
        }),
      ),
    );

    return { pglite, extensions };
  } catch {
    return undefined;
  }
}

/**
 * SQL a single-connection replay cannot run as written. `concurrently` needs to
 * be outside a transaction, and builds the same index without it. A PostGIS
 * type modifier (`geography(point, 4326)`) needs PostGIS to parse, and the
 * catalog reports the type by its name alone.
 */
export function replayable(sql: string): string {
  return sql
    .replaceAll(
      /\b((?:create\s+(?:unique\s+)?|drop\s+)index)\s+concurrently\b/gi,
      "$1",
    )
    .replaceAll(
      /\b(geography|geometry)\s*\(\s*[a-z]+\s*(?:,\s*\d+\s*)?\)/gi,
      "$1",
    );
}

/**
 * The SQL that builds the project's schema: `supabase/migrations`, or the
 * declarative schema files when it has none. Migrations already hold what the
 * declarative files describe, and they are what a deploy runs.
 */
export async function replayFiles(
  root: string,
  toml: SupabaseConfig | undefined,
): Promise<readonly SchemaFile[]> {
  const { migrations, schemas } = await schemaFiles(root, toml);
  const files = migrations.length > 0 ? migrations : schemas;

  if (files.length === 0) {
    throw new CliError(
      "not_found",
      `No SQL files to read the schema from: ${toml?.dir ?? "supabase"}/migrations and the declarative schema paths are empty.`,
    );
  }

  return files;
}

/**
 * `files` replayed into an in-memory Postgres that stands in for a new Supabase
 * project. Needs no Docker, no local stack and no network.
 */
export async function replaySource(
  files: readonly SchemaFile[],
): Promise<IntrospectionSource> {
  const loaded = await getPglite();

  if (!loaded) {
    throw new CliError(
      "failed",
      "Reading the schema from the SQL files needs @supabase/lite, which carries the in-memory Postgres: pnpm add -D @supabase/lite",
    );
  }

  const connection = await loaded.pglite.createPgliteConnection({
    pgliteOptions: { extensions: loaded.extensions },
  });

  const db = connection.driver;

  try {
    await db.waitReady;

    const fs = db.Module?.FS;

    if (fs === undefined) {
      throw new TypeError("this PGlite build does not expose its file system");
    }

    for (const [name, stub] of Object.entries(EXTENSION_STUBS)) {
      const schema =
        stub.schema === undefined ? "" : `schema = '${stub.schema}'\n`;

      fs.writeFile(
        `${EXTENSION_DIR}/${name}.control`,
        `default_version = '1.0'\nrelocatable = false\n${schema}`,
      );
      fs.writeFile(`${EXTENSION_DIR}/${name}--1.0.sql`, stub.sql);
    }

    await db.exec(PLATFORM_SQL);
  } catch (error) {
    await connection.close();
    throw new CliError(
      "failed",
      `Preparing the in-memory Postgres failed: ${errorText(error)}`,
      { cause: error },
    );
  }

  for (const file of files) {
    try {
      await db.exec(replayable(file.sql));
    } catch (error) {
      await connection.close();
      throw new CliError(
        "failed",
        `Replaying ${file.path} into the in-memory Postgres failed: ${errorText(error)}. When the file needs something the in-memory Postgres doesn't have, read a database instead: better-supabase gen, or --snapshot <file> with a saved snapshot.`,
        { cause: error },
      );
    }
  }

  return {
    queryable: db,
    describe: `${files.length} SQL ${files.length === 1 ? "file" : "files"} (replayed into PGlite)`,
    replay:
      "the SQL files were replayed into an in-memory PGlite, which has no statistics and stands in for some extensions. Pass --db-url-stdin to check a database.",
    close: () => connection.close(),
  };
}
