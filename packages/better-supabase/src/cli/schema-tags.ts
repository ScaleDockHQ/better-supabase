import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

import type { ResolvedConfig } from "../config/index.ts";
import type { TableComment } from "./gen/table-tags.ts";

import { tableTagComments } from "../sql/index.ts";
import { withTableTags } from "./gen/table-tags.ts";
import {
  readSupabaseConfig,
  schemaPaths,
  sqlWorkflow,
} from "./supabase-config.ts";

/** The `@bsb` table comments in the project's declarative schema files. */
export async function schemaTagComments(
  config: ResolvedConfig,
): Promise<TableComment[]> {
  const toml = await readSupabaseConfig(config.root);

  const { files } = await schemaPaths(
    config.root,
    toml,
    sqlWorkflow(config, toml),
  );

  const texts = await Promise.all(
    files.map((path) => readFile(resolve(config.root, path), "utf-8")),
  );

  return texts.flatMap((sql) => tableTagComments(sql));
}

/**
 * `config` with the features the schema files' `@bsb` table comments turn on
 * (ADR 0102), so the SQL modules, `gen` and doctor read the same config. The
 * `block-table` and `column` mapping tags (ADR 1190) come first, so the record
 * types the blocks register point at the mapped tables before the other tags
 * look a table's type up. A key the config sets itself wins. `appTables` stays
 * as declared: `encrypted` and `events` tags describe tables whose SQL the
 * files already hold, and `gen` reads them from the snapshot.
 */
export async function withSchemaTags(
  config: ResolvedConfig,
): Promise<ResolvedConfig> {
  const comments = await schemaTagComments(config);

  const mapped = comments.some(
    (table) => table.comment?.includes(MAPPING_TAG) === true,
  )
    ? await withAppMappingTags(config)
    : config;

  const tagged = withTableTags(mapped, comments);

  return tagged === config
    ? config
    : { ...tagged, appTables: config.appTables };
}

const MAPPING_TAG = "block-table=";

/**
 * `config` with the app's mapping tags. Reading the column tags needs the SQL
 * parser, which config loading doesn't load otherwise, so it loads on demand:
 * only a project whose files hold a `block-table` tag pays for it.
 */
async function withAppMappingTags(
  config: ResolvedConfig,
): Promise<ResolvedConfig> {
  const [{ appMappingTags }, { resolvedWithMappingTags }] = await Promise.all([
    import("./sql-layout.ts"),
    import("./mapping-tags.ts"),
  ]);

  return resolvedWithMappingTags(config, await appMappingTags(config));
}
