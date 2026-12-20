import { readdir, readFile } from "node:fs/promises";
import { resolve } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";
import type { BlockSqlFile } from "../../sql/index.ts";
import type { PlannedFile } from "../core/files.ts";

import { moduleSchemaExtensions } from "../../sql/index.ts";
import { changeLines } from "../core/files.ts";
import { migrationsDir } from "../sql-layout.ts";
import { readSupabaseConfig, sqlWorkflow } from "../supabase-config.ts";
import { VERSION } from "../version.ts";
import {
  hasMigrationSuffix,
  markMigration,
  migrationFile,
  withoutMarker,
} from "./migration-names.ts";
import { writeMigration } from "./migration-write.ts";

/** The migration the migrations workflow writes the SQL modules into. */
export const MODULES_SUFFIX = "_better_supabase_modules.sql";

/**
 * The migration `gen` writes the read-sets module into under the migrations
 * workflow.
 */
export const READ_SETS_SUFFIX = "_better_supabase_read_sets.sql";

const UPGRADE_START = "-- @bsb-upgrade-start";
const UPGRADE_END = "-- @bsb-upgrade-end";

/**
 * Whether the project runs the migrations workflow, with no declarative
 * schemas.
 */
export async function writesMigrations(
  config: ResolvedConfig,
): Promise<boolean> {
  return (
    sqlWorkflow(config, await readSupabaseConfig(config.root)) === "migrations"
  );
}

/** What goes into one module migration. */
export interface BlockSqlMigrationParts {
  readonly files: readonly BlockSqlFile[];
  /** `upgrade` steps, already commented, that run before the schema bodies. */
  readonly upgrade?: readonly string[];
  /** The `realtime.policies` file. */
  readonly topics?: string;
}

/**
 * One migration that holds, in order, the extensions, the upgrade steps, each
 * module's schema body with its `@bsb-block` header, the realtime topic
 * policies and the data statements. Every statement is re-runnable, so a later
 * migration carries all of them, not only the changes.
 */
export function renderModuleMigration(parts: BlockSqlMigrationParts): string {
  const schema = parts.files.filter((file) => file.kind === "schema");
  const data = parts.files.filter((file) => file.kind === "data");

  const modules = [
    ...new Set(schema.map((file) => file.instance ?? file.module)),
  ];

  const extensions = moduleSchemaExtensions(parts.files);
  const upgrade = parts.upgrade ?? [];

  const sections = [
    [
      `-- better-supabase sql: ${modules.length > 0 ? `the SQL modules ${modules.join(", ")}` : "the realtime topic policies"}, in one migration (database.sql.workflow: 'migrations').`,
      "-- Managed by `better-supabase add` and `better-supabase upgrade`, which write a new migration when they change.",
      "-- Change them through `blocks` in better-supabase.config.ts and the module's SQL hooks.",
    ].join("\n"),
    ...(extensions.length > 0
      ? [extensions.map((extension) => extension.statement).join("\n")]
      : []),
    ...(upgrade.length > 0
      ? [[UPGRADE_START, ...upgrade, UPGRADE_END].join("\n\n")]
      : []),
    ...schema.map((file) => file.contents.trim()),
    ...(parts.topics === undefined ? [] : [parts.topics.trim()]),
    ...data.map((file) => file.contents.trim()),
  ];

  return `${sections.join("\n\n")}\n`;
}

/**
 * The migration without its marker line, upgrade steps and package versions,
 * which a later one doesn't repeat.
 */
function comparable(text: string): string {
  return withoutMarker(text.replaceAll("\r\n", "\n"))
    .replace(/\n\n-- @bsb?-upgrade-start\n[\s\S]*?\n-- @bsb?-upgrade-end/, "")
    .replaceAll(
      /^(-- better-supabase module: [^\n(]*?)(?: \([^)]*\))?$/gm,
      "$1",
    );
}

/** Whether two module migrations hold the same modules. */
export const sameModuleMigration = (
  current: string | undefined,
  expected: string,
): boolean =>
  current !== undefined && comparable(current) === comparable(expected);

/** Whether a module migration holds `contents` (one module's file) unchanged. */
export const migrationHolds = (text: string, contents: string): boolean =>
  comparable(text).includes(comparable(contents.trim()));

/** The newest migration that ends in `suffix`, with its text. */
export async function latestMigration(
  config: ResolvedConfig,
  suffix: string,
): Promise<{ readonly path: string; readonly text: string } | undefined> {
  const dir = migrationsDir(config);

  const names: string[] = await readdir(resolve(config.root, dir)).catch(
    () => [],
  );

  const latest = names
    .toSorted()
    .findLast((name) => hasMigrationSuffix(name, suffix));

  if (latest === undefined) {
    return undefined;
  }

  return {
    path: `${dir}/${latest}`,
    text: await readFile(resolve(config.root, dir, latest), "utf-8"),
  };
}

const MODULE_MARKERS =
  /^-- @bsb-block ([a-zA-Z0-9-]+)@(\d+)(?: [a-z]+(?: ([a-z0-9-]+))?)?$/gm;

/**
 * The modules and versions a module migration installs, from its `@bsb-block`
 * lines.
 */
export function migrationModules(text: string): ReadonlyMap<string, number> {
  return new Map(
    [...text.matchAll(MODULE_MARKERS)].map((match) => [
      match[1]!,
      Number(match[2]),
    ]),
  );
}

/**
 * The instances a module migration installs under another name than their
 * block, each to its block.
 */
export function migrationInstances(text: string): ReadonlyMap<string, string> {
  return new Map(
    [...text.matchAll(MODULE_MARKERS)].flatMap((match) =>
      match[3] === undefined ? [] : [[match[1]!, match[3]] as const],
    ),
  );
}

/**
 * Plans a new migration ending in `suffix` without writing it, unless the
 * newest one already holds the same statements.
 */
export async function planLatestMigration(
  config: ResolvedConfig,
  suffix: string,
  contents: string,
  options: { readonly now: Date; readonly force?: boolean },
): Promise<{ readonly file?: PlannedFile; readonly unchangedLine?: string }> {
  const latest = await latestMigration(config, suffix);

  if (
    options.force !== true &&
    latest !== undefined &&
    sameModuleMigration(latest.text, contents)
  ) {
    return {
      unchangedLine: `Unchanged ${latest.path} (it has these statements)`,
    };
  }

  const dir = migrationsDir(config);

  const names: string[] = await readdir(resolve(config.root, dir)).catch(
    (): string[] => [],
  );

  const picked = await migrationFile(
    names,
    options.now,
    suffix,
    contents,
    options.force !== true,
  );

  return {
    file: {
      path: `${dir}/${picked.name}`,
      contents: markMigration(suffix, contents, VERSION),
      exclusive: true,
      owner: "sql",
    },
  };
}

/**
 * Writes `contents` as a new migration ending in `suffix`, unless the newest
 * one already holds the same statements. `force` writes it anyway, for upgrade
 * steps that have to run once.
 */
export async function writeLatestMigration(
  config: ResolvedConfig,
  suffix: string,
  contents: string,
  options: {
    readonly now: Date;
    readonly dryRun: boolean;
    readonly force?: boolean;
  },
): Promise<{
  readonly path: string;
  readonly wrote: boolean;
  readonly line: string;
}> {
  const latest = await latestMigration(config, suffix);

  if (
    options.force !== true &&
    latest !== undefined &&
    sameModuleMigration(latest.text, contents)
  ) {
    return {
      path: latest.path,
      wrote: false,
      line: `Unchanged ${latest.path} (it has these statements)`,
    };
  }

  const dir = migrationsDir(config);

  const { path, applied } = await writeMigration(config, {
    dir,
    now: () => options.now,
    suffix,
    contents,
    regenerate: "better-supabase upgrade",
    flags: { "dry-run": options.dryRun },
    reuse: options.force !== true,
  });

  return {
    path,
    wrote: applied.mode === "write",
    line: changeLines(applied).join("\n"),
  };
}
