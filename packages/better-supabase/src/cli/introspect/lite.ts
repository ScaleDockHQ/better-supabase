import { existsSync } from "node:fs";
import { readdir, readFile } from "node:fs/promises";
import { join } from "node:path";

import type { LiteDriver } from "../../server/index.ts";
import type { SupabaseConfig } from "../supabase-config.ts";
import type { IntrospectionSource } from "./source.ts";

import { CliError, errorText } from "../core/errors.ts";
import { connect } from "../db.ts";
import { LITE_DRIVERS, getCliLite } from "../lite.ts";
import { schemaPaths, tomlGet } from "../supabase-config.ts";
import { pgSource } from "./source.ts";

function isLiteDriver(value: unknown): value is LiteDriver {
  return LITE_DRIVERS.some((driver) => driver === value);
}

/**
 * `[db] driver` from `supabase/config.toml`. Only Supabase Lite reads this key,
 * so its presence marks a Lite project.
 */
export function liteDriverOf(toml?: SupabaseConfig): LiteDriver | undefined {
  const driver = tomlGet(toml?.document ?? {}, ["db", "driver"]);

  if (driver === undefined) {
    return undefined;
  }

  if (isLiteDriver(driver)) {
    return driver;
  }

  throw new CliError(
    "config_invalid",
    `[db] driver = ${JSON.stringify(driver)} in ${toml?.path ?? "supabase/config.toml"} is not a Supabase Lite driver (${LITE_DRIVERS.join(", ")}).`,
    { flag: "[db] driver" },
  );
}

/** One SQL file of the project, with its path relative to the root. */
export interface SchemaFile {
  readonly path: string;
  readonly sql: string;
}

/**
 * `supabase/migrations/*.sql` in version order, and the declarative schema
 * files.
 */
export async function schemaFiles(
  root: string,
  toml?: SupabaseConfig,
): Promise<{
  readonly migrations: readonly SchemaFile[];
  readonly schemas: readonly SchemaFile[];
}> {
  const dir = join(toml?.dir ?? "supabase", "migrations");

  const names = existsSync(join(root, dir))
    ? (await readdir(join(root, dir)))
        .filter((name) => name.endsWith(".sql"))
        .toSorted()
    : [];

  const { files } = await schemaPaths(root, toml);

  const read = (paths: readonly string[]): Promise<readonly SchemaFile[]> =>
    Promise.all(
      paths.map(async (path) => ({
        path,
        sql: await readFile(join(root, path), "utf-8"),
      })),
    );

  const [migrations, schemas] = await Promise.all([
    read(names.map((name) => join(dir, name))),
    read(files),
  ]);

  return { migrations, schemas };
}

/**
 * Where `gen` reads a Supabase Lite project's schema: the `postgres` driver's
 * `[db] url`, or, for `pglite` and `sqlite-postgres`, an in-memory PGlite with
 * Lite's auth schema that `supabase/migrations` and the declarative schema
 * files are replayed into.
 */
export async function liteSource(
  root: string,
  toml: SupabaseConfig | undefined,
  driver: LiteDriver,
  open: typeof connect = connect,
): Promise<IntrospectionSource> {
  switch (driver) {
    case "postgres": {
      const url = tomlGet(toml?.document ?? {}, ["db", "url"]);

      if (typeof url !== "string" || !/^postgres(ql)?:\/\//.test(url)) {
        throw new CliError(
          "missing_value",
          `The Supabase Lite postgres driver needs [db] url = "postgres://..." in ${toml?.path ?? "supabase/config.toml"}, or pass --db-url-stdin.`,
          { flag: "[db] url" },
        );
      }

      return pgSource(url, open);
    }

    case "sqlite": {
      throw new CliError(
        "config_invalid",
        'gen reads Postgres DDL, and the bare sqlite driver takes native SQLite DDL. Switch to [db] driver = "sqlite-postgres" or "pglite", or save a snapshot with `better-supabase gen --save-snapshot`.',
        { flag: "[db] driver" },
      );
    }

    case "pglite":
    case "sqlite-postgres": {
      break;
    }

    default: {
      const exhaustive: never = driver;

      return exhaustive;
    }
  }

  const lite = await getCliLite();

  if (!lite) {
    throw new CliError(
      "failed",
      "Reading a Supabase Lite project needs @supabase/lite: pnpm add -D @supabase/lite",
    );
  }

  const connection = await lite.createPgliteConnection();

  try {
    const app = new lite.App({
      connection,
      auth: { enabled: true, jwt_secret: "better-supabase-gen".repeat(2) },
    });

    await app.init();

    const { migrations, schemas } = await schemaFiles(root, toml);

    const ddl = [...migrations, ...schemas]
      .map((file) => file.sql)
      .filter((part) => part.trim() !== "")
      .join("\n;\n");

    if (ddl !== "") {
      await connection.createMigrator(ddl).migrate();
    }
  } catch (error) {
    await connection.close();
    throw new CliError(
      "failed",
      `Replaying the Supabase Lite schema into PGlite failed: ${errorText(error)}`,
      { cause: error },
    );
  }

  return {
    queryable: connection.driver,
    describe: `Supabase Lite schema (${driver}, replayed into PGlite)`,
    replay: `the Supabase Lite ${driver} schema was replayed into an in-memory PGlite, which has no statistics or Supabase roles. Set [db] driver = "postgres" with a [db] url, or pass --db-url-stdin, to check a database.`,
    close: () => connection.close(),
  };
}
