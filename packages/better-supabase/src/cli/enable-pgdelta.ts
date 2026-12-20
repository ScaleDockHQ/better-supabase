import { dirname, resolve } from "node:path";

import type { PlannedFile } from "./core/files.ts";

import { applyPlan } from "./core/files.ts";
import { display } from "./core/io.ts";
import {
  diffEngine,
  findSupabaseRoot,
  readSupabaseConfig,
  tomlGet,
  withConfigValue,
} from "./supabase-config.ts";

export interface PlannedPgDelta {
  readonly file?: PlannedFile;
  readonly lines: readonly string[];
}

/**
 * Plans the `experimental.pgdelta.enabled = true` config edit without writing
 * it yet, so callers can commit it inside a combined `FilePlan`.
 */
export async function planEnablePgDelta(
  root: string,
  dryRun: boolean,
  base: string = root,
): Promise<PlannedPgDelta> {
  const supabaseRoot = findSupabaseRoot(root);
  const toml = await readSupabaseConfig(root);

  if (supabaseRoot === undefined || toml === undefined) {
    return { lines: [] };
  }

  const path = resolve(root, toml.path);
  const shown = display(base, path);

  if (diffEngine(toml) === "pg-delta") {
    return { lines: [] };
  }

  if (
    tomlGet(toml.document, ["experimental", "pgdelta"]) !== undefined ||
    toml.text.includes("pgdelta")
  ) {
    return {
      lines: [
        `Skipped ${shown} (pg-delta is off; set [experimental.pgdelta] enabled = true, remove [db.migrations] schema_paths and use \`supabase db schema declarative sync\` instead of \`supabase db diff\`)`,
      ],
    };
  }

  // A project that lists `[db.migrations] schema_paths` already runs migra;
  // turning pg-delta on would change how its migrations are made.
  const paths = tomlGet(toml.document, ["db", "migrations", "schema_paths"]);

  if (Array.isArray(paths) && paths.length > 0) {
    return {
      lines: [
        `Skipped ${shown} (the project follows migra through [db.migrations] schema_paths; set [experimental.pgdelta] enabled = true, remove schema_paths and use \`supabase db schema declarative sync\` to move to pg-delta)`,
      ],
    };
  }

  return {
    file: {
      path,
      contents: withConfigValue(
        toml,
        ["experimental", "pgdelta", "enabled"],
        true,
      ),
      policy: "edit",
    },
    lines: [`${dryRun ? "Would enable" : "Enabled"} pg-delta in ${shown}`],
  };
}

/**
 * Sets `experimental.pgdelta.enabled = true` in the project config
 * (`config.toml`, `config.json` or `config.jsonc`) when it has no such table,
 * so `supabase db schema declarative sync` runs on pg-delta. A table set to
 * `enabled = false` is left alone, as is a project that lists `[db.migrations]
 * schema_paths`, and a project without a config file gets nothing.
 */
export async function enablePgDelta(
  root: string,
  dryRun: boolean,
  base: string = root,
): Promise<string[]> {
  const planned = await planEnablePgDelta(root, dryRun, base);

  if (planned.file === undefined) {
    return [...planned.lines];
  }

  await applyPlan(
    {
      root: dirname(planned.file.path),
      regenerate: "better-supabase init",
      files: [planned.file],
    },
    { "dry-run": dryRun },
  );

  return [...planned.lines];
}
