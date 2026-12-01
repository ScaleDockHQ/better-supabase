import { existsSync, readdirSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

import type { CliEnv } from "../env.ts";

import { CliError } from "../core/errors.ts";

export type PgTool = "pg_dump" | "psql";

const PLATFORM: Readonly<Record<string, string>> = {
  "darwin-arm64": "darwin-arm64",
  "darwin-x64": "darwin-x64",
  "linux-arm64": "linux-arm64",
  "linux-x64": "linux-x64",
};

function compareVersions(a: string, b: string): number {
  return a.localeCompare(b, undefined, { numeric: true });
}

/**
 * The `bin` folders of one cached version, the most recently written first.
 * Newer CLI releases put each download under a content hash
 * (`<platform>/<sha256>/bin`); older ones wrote `<platform>/bin`.
 */
function versionBinFolders(platformDir: string): string[] {
  if (!existsSync(platformDir)) {
    return [];
  }

  const hashed = readdirSync(platformDir, { withFileTypes: true })
    .filter((entry) => entry.isDirectory() && entry.name !== "bin")
    .map((entry) => join(platformDir, entry.name, "bin"))
    .filter((folder) => existsSync(folder))
    .map((folder) => ({ folder, written: statSync(folder).mtimeMs }))
    .toSorted((a, b) => b.written - a.written)
    .map(({ folder }) => folder);

  const legacy = join(platformDir, "bin");

  return existsSync(legacy) ? [...hashed, legacy] : hashed;
}

/**
 * The Postgres client tools the native stack engine downloads
 * (`~/.supabase/cache/stack/slim-services/postgres/<version>/<platform>/<sha256>/bin`,
 * or `<version>/<platform>/bin` from older CLI releases), the newest version
 * first. They match the server the stack runs, which `pg_dump` requires.
 * `$BETTER_SUPABASE_PG_BIN` names another folder and wins. Workaround for
 * supabase/cli#7900: call the Supabase CLI once it can write a schema snapshot
 * or report its Postgres tools path, instead of reading its cache.
 */
function pgBinFolders(env: CliEnv, home: string = homedir()): string[] {
  const named = env.BETTER_SUPABASE_PG_BIN;

  if (named !== undefined && named !== "") {
    return [named];
  }

  const platform = PLATFORM[`${process.platform}-${process.arch}`];

  const root = join(
    home,
    ".supabase",
    "cache",
    "stack",
    "slim-services",
    "postgres",
  );

  if (platform === undefined || !existsSync(root)) {
    return [];
  }

  return readdirSync(root)
    .toSorted(compareVersions)
    .toReversed()
    .flatMap((version) => versionBinFolders(join(root, version, platform)));
}

/**
 * The path of a client tool, or the bare name for the PATH when the cache has
 * none.
 */
export function pgTool(tool: PgTool, env: CliEnv, home?: string): string {
  const folder = pgBinFolders(env, home).find((candidate) =>
    existsSync(join(candidate, tool)),
  );

  return folder === undefined ? tool : join(folder, tool);
}

/** Throws unless the tool answers `--version`. */
export function missingTool(tool: PgTool, output: string): CliError {
  return new CliError(
    "dependency_missing",
    `baseline needs ${tool}, and it could not run: ${output}. Start a stack with --runtime native once (it downloads the Postgres tools), or put the Postgres client tools on the PATH or in $BETTER_SUPABASE_PG_BIN.`,
  );
}
