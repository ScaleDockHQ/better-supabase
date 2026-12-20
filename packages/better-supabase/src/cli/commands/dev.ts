import { existsSync } from "node:fs";
import { readdir } from "node:fs/promises";
import {
  basename,
  dirname,
  isAbsolute,
  join,
  relative,
  resolve,
} from "node:path";

import type { GenTask, ResolvedConfig } from "../../config/index.ts";
import type { AnyCommand, CliContext } from "../core/command.ts";
import type { CommandResult } from "../core/io.ts";
import type { GenOptions } from "../gen/run.ts";
import type { IntrospectionSource } from "../introspect/source.ts";
import type { Snapshot } from "../introspect/types.ts";
import type { Waker } from "../watch.ts";

import { moduleLayout, renderBlocks } from "../../sql/index.ts";
import { configImportFiles } from "../cache/config-imports.ts";
import { CACHE_DIR } from "../cache/store.ts";
import { defineCliCommand, list } from "../core/command.ts";
import { CliError } from "../core/errors.ts";
import { commandMeta } from "../core/manifest.ts";
import { MANIFEST_FILE, getManifest } from "../gen/manifest.ts";
import { mapperFilePath } from "../gen/render.ts";
import { GEN_TASKS } from "../names.ts";
import { migrationsDir, schemasDirOf } from "../sql-layout.ts";
import { writesMigrations } from "../sql/module-migration.ts";
import {
  readSupabaseConfig,
  schemaPaths,
  sqlWorkflow,
} from "../supabase-config.ts";
import { fileWaker, parseInterval, stampFiles, watchLoop } from "../watch.ts";
import { parseTasks, selectTasks, stepInputs } from "./gen-pipeline.ts";
import { poll, runTasks } from "./gen-tasks.ts";
import { openSource, snapshotFile } from "./snapshot.ts";
import { SOURCE_ARGS, sourceArgs } from "./source-args.ts";

const ARGS = {
  only: {
    type: "string",
    description: `Tasks to run: ${GEN_TASKS.join(", ")}. Defaults to gen.tasks, or every task the config sets up`,
    valueHint: "list",
  },
  force: {
    type: "boolean",
    description:
      "Overwrite a file at a generated path that the CLI did not write",
  },
  interval: {
    type: "string",
    description:
      "Milliseconds between checks when no file event arrives. Defaults to gen.watchInterval, then 2000",
    valueHint: "ms",
  },
  ...SOURCE_ARGS,
} as const;

/** How long after a self-write completes its filesystem events are ignored. */
const SELF_WRITE_SETTLE_MS = 250;

function isInsideDir(path: string, dir: string): boolean {
  const rel = relative(dir, path);

  return rel === "" || (!rel.startsWith("..") && !isAbsolute(rel));
}

function isSecretPath(absPath: string): boolean {
  const name = basename(absPath);

  return name === ".env" || name.startsWith(".env.");
}

/**
 * Whether `absPath` is a replaceable generated output (never a migration or
 * secret).
 */
function isReplaceableOutput(absPath: string, migrationsAbs: string): boolean {
  const normalized = resolve(absPath);

  return !isInsideDir(normalized, migrationsAbs) && !isSecretPath(normalized);
}

/**
 * Replaceable SQL outputs owned by `sql` for `config`, honoring custom
 * `sql.prefix` and `realtime.policies.file` while excluding migrations, secrets
 * and hand-written files.
 */
async function replaceableSqlOutputs(
  config: ResolvedConfig,
): Promise<readonly string[]> {
  const migrationsAbs = resolve(config.root, migrationsDir(config));
  const migrations = await writesMigrations(config);
  const outputs = new Set<string>();

  if (!migrations && config.realtime.policies !== undefined) {
    const topicsAbs = resolve(config.root, config.realtime.policies.file);

    if (isReplaceableOutput(topicsAbs, migrationsAbs)) {
      outputs.add(topicsAbs);
    }
  }

  if (
    config.blockNames.length > 0 ||
    Object.keys(config.appTables).length > 0
  ) {
    const layout = moduleLayout(config, config.sql.testsDir);
    const rendered = renderBlocks(config.blockNames, layout);

    for (const file of rendered) {
      if (migrations && file.kind !== "test") {
        continue;
      }

      const abs = resolve(config.root, file.path);

      if (isReplaceableOutput(abs, migrationsAbs)) {
        outputs.add(abs);
      }
    }
  }

  return [...outputs].toSorted();
}

/** Walks up from `target` to the nearest existing ancestor directory. */
function nearestExistingDir(target: string): string | undefined {
  let dir = resolve(target);

  for (;;) {
    if (existsSync(dir)) {
      return dir;
    }

    const parent = dirname(dir);

    if (parent === dir) {
      return undefined;
    }

    dir = parent;
  }
}

/**
 * Resolves the app's schema files and directories from `supabase/config.*`,
 * `sql.dir` and `supabase/schemas`, excluding better-supabase's own generated
 * SQL files (both default and custom `sql.prefix`).
 */
async function resolveSchemaWatch(
  config: ResolvedConfig,
  ownSqlFiles: ReadonlySet<string> = new Set(),
): Promise<{
  readonly files: readonly string[];
  readonly dirs: readonly string[];
  readonly configPath: string | undefined;
}> {
  const toml = await readSupabaseConfig(config.root);
  const workflow = sqlWorkflow(config, toml);
  const resolved = await schemaPaths(config.root, toml, workflow);
  const dirs = new Set<string>();
  const files = new Set<string>();

  const configuredSchemasDir = resolve(config.root, await schemasDirOf(config));
  const configuredSqlDir = resolve(config.root, config.sql.dir);
  const prefix = `${config.sql.prefix}_`;

  const topicsFile =
    config.realtime.policies === undefined
      ? undefined
      : resolve(config.root, config.realtime.policies.file);

  const isOwnGeneratedSql = (absPath: string): boolean => {
    const normalized = resolve(absPath);

    if (ownSqlFiles.has(normalized) || normalized === topicsFile) {
      return true;
    }

    const name = basename(normalized);

    return (
      name.startsWith(prefix) &&
      name.endsWith(".sql") &&
      (isInsideDir(normalized, configuredSqlDir) ||
        isInsideDir(normalized, configuredSchemasDir))
    );
  };

  dirs.add(configuredSchemasDir);
  dirs.add(configuredSqlDir);

  for (const file of resolved.files) {
    const abs = resolve(config.root, file);

    if (!isOwnGeneratedSql(abs)) {
      files.add(abs);
      dirs.add(dirname(abs));
    }
  }

  for (const dir of [...dirs]) {
    const names = await readdir(dir, { recursive: true }).catch(
      (): string[] => [],
    );

    for (const name of names) {
      const normalized = name.replaceAll("\\", "/");

      if (normalized.endsWith(".sql")) {
        const abs = resolve(dir, name);

        if (!isOwnGeneratedSql(abs)) {
          files.add(abs);
        }
      }
    }
  }

  const configPath = toml ? resolve(config.root, toml.path) : undefined;

  return {
    files: [...files].toSorted(),
    dirs: [...dirs].toSorted(),
    configPath,
  };
}

/**
 * All task dependency files beyond `stepInputs` (read sets, realtime policy
 * modules, saved snapshots, tenant seed entries).
 */
function taskDependencies(
  config: ResolvedConfig,
  tasks: readonly GenTask[],
): string[] {
  const at = (path: string): string => resolve(config.root, path);
  const deps = new Set<string>(stepInputs(config, tasks));

  if (tasks.includes("types")) {
    for (const entry of config.readSets) {
      deps.add(at(entry));
    }

    if (config.source.snapshot !== undefined) {
      deps.add(at(config.source.snapshot));
    }
  }

  if (tasks.includes("sql") || tasks.includes("spec")) {
    for (const entry of config.realtime.policies?.from ?? []) {
      deps.add(at(entry));
    }
  }

  if (tasks.includes("powersync") && config.source.snapshot !== undefined) {
    deps.add(at(config.source.snapshot));
  }

  if (tasks.includes("seed")) {
    const perTenant = at(config.seed.perTenant);

    if (existsSync(perTenant)) {
      deps.add(perTenant);
    }
  }

  return [...deps].toSorted();
}

/**
 * Expected generated outputs for `tasks`, used to detect missing outputs and
 * trigger regeneration when a generated file is removed while `dev` is
 * running.
 */
function expectedOutputs(
  config: ResolvedConfig,
  tasks: readonly GenTask[],
  tracked: ReadonlySet<string> = new Set(),
  sqlOutputs: readonly string[] = [],
): string[] {
  const at = (path: string): string => resolve(config.root, path);
  const migrationsAbs = at(migrationsDir(config));
  const outputs = new Set<string>();

  for (const path of tracked) {
    if (isReplaceableOutput(path, migrationsAbs)) {
      outputs.add(resolve(path));
    }
  }

  if (tasks.includes("types")) {
    outputs.add(at(config.output));
    outputs.add(
      at(
        config.gen.contentMapper === true
          ? mapperFilePath(config)
          : config.databaseTypesOutput,
      ),
    );
  }

  if (tasks.includes("sql")) {
    for (const path of sqlOutputs) {
      if (isReplaceableOutput(path, migrationsAbs)) {
        outputs.add(resolve(path));
      }
    }
  }

  if (tasks.includes("powersync") && config.gen.powersync !== undefined) {
    const dir = at(config.gen.powersync.out ?? "powersync");
    outputs.add(join(dir, "sync-streams.yaml"));
    outputs.add(join(dir, "schema.ts"));
  }

  if (tasks.includes("spec")) {
    for (const output of config.specs.outputs) {
      if (output.file !== undefined) {
        outputs.add(at(output.file));
      }
    }
  }

  if (tasks.includes("seed")) {
    outputs.add(at(config.seed.file));
  }

  return [...outputs].toSorted();
}

/** Returns any expected output paths that do not exist on disk. */
export function missingOutputs(outputs: readonly string[]): string[] {
  return outputs.filter((path) => !existsSync(path));
}

export interface DevWatchPlan {
  readonly configFiles: readonly string[];
  readonly schemaFiles: readonly string[];
  readonly taskFiles: readonly string[];
  readonly outputFiles: readonly string[];
  readonly watchPaths: readonly string[];
}

/**
 * Computes the complete watch set for `dev`: the config file and every module
 * it imports, resolved schema paths, task dependencies, and output directories
 * (including nearest existing ancestors for missing outputs).
 */
export async function resolveWatchPlan(
  options: GenOptions,
  tasks: readonly GenTask[],
  configFile: string | undefined,
  trackedOutputs: ReadonlySet<string> = new Set(),
): Promise<DevWatchPlan> {
  const configFiles =
    configFile === undefined ? [] : await configImportFiles(configFile);

  const sqlOutputs = tasks.includes("sql")
    ? await replaceableSqlOutputs(options.config)
    : [];

  const ownSqlFiles = new Set<string>(sqlOutputs);

  for (const path of trackedOutputs) {
    if (path.endsWith(".sql")) {
      ownSqlFiles.add(resolve(path));
    }
  }

  const schema = await resolveSchemaWatch(options.config, ownSqlFiles);
  const taskFiles = taskDependencies(options.config, tasks);

  const manifestOutputs = new Set<string>(trackedOutputs);

  if (tasks.includes("types")) {
    const manifest = await getManifest(options.config.root);

    for (const entry of manifest.entries) {
      if (entry.task === "types") {
        manifestOutputs.add(resolve(options.config.root, entry.path));
      }
    }
  }

  const outputFiles = expectedOutputs(
    options.config,
    tasks,
    manifestOutputs,
    sqlOutputs,
  );

  const watchSet = new Set<string>();

  for (const file of configFiles) {
    watchSet.add(file);
    const dir = nearestExistingDir(dirname(file));

    if (dir !== undefined) {
      watchSet.add(dir);
    }
  }

  if (schema.configPath !== undefined) {
    watchSet.add(schema.configPath);
  }

  for (const dir of schema.dirs) {
    const existing = nearestExistingDir(dir);

    if (existing !== undefined) {
      watchSet.add(existing);
    }
  }

  for (const file of taskFiles) {
    const existing = nearestExistingDir(dirname(file));

    if (existing !== undefined) {
      watchSet.add(existing);
    }
  }

  for (const file of outputFiles) {
    const existing = nearestExistingDir(dirname(file));

    if (existing !== undefined) {
      watchSet.add(existing);
    }
  }

  return {
    configFiles,
    schemaFiles: [
      ...schema.files,
      ...(schema.configPath === undefined ? [] : [schema.configPath]),
    ],
    taskFiles,
    outputFiles,
    watchPaths: [...watchSet].toSorted(),
  };
}

/**
 * Tracks paths written by `dev` itself so filesystem events caused by
 * self-writes do not re-trigger the watch loop.
 */
export interface SelfWriteGuard {
  readonly beginWrite: () => void;
  readonly record: (paths: Iterable<string>) => void;
  readonly endWrite: () => void;
  readonly shouldIgnore: (eventPath: string) => boolean;
}

export function createSelfWriteGuard(
  root: string,
  settleMs: number = SELF_WRITE_SETTLE_MS,
  now: () => number = () => Date.now(),
): SelfWriteGuard {
  const manifestAbs = resolve(root, MANIFEST_FILE);
  const cacheAbs = resolve(root, CACHE_DIR);
  const writtenUntil = new Map<string, number>();
  let writing = false;

  const normalize = (path: string): string => resolve(path);

  return {
    beginWrite: () => {
      writing = true;
    },
    record: (paths) => {
      const expires = now() + settleMs;

      for (const path of paths) {
        writtenUntil.set(normalize(path), expires);
      }
    },
    endWrite: () => {
      writing = false;
      const expires = now() + settleMs;

      for (const path of writtenUntil.keys()) {
        writtenUntil.set(path, expires);
      }
    },
    shouldIgnore: (eventPath) => {
      const normalized = normalize(eventPath);

      if (
        normalized === manifestAbs ||
        normalized.startsWith(`${cacheAbs}/`) ||
        normalized.endsWith(".tmp")
      ) {
        return true;
      }

      if (writing) {
        return true;
      }

      const until = writtenUntil.get(normalized);

      if (until === undefined) {
        return false;
      }

      if (now() <= until) {
        return true;
      }

      writtenUntil.delete(normalized);

      return false;
    },
  };
}

/**
 * Runs the tasks again whenever something they read changes, and prints `Ready`
 * on stderr once the first run has finished. A file event starts the next round
 * at once, and the interval is the fallback for a platform or a database source
 * that raises none. A database source keeps one connection open and polls the
 * catalog fingerprint, so an unchanged schema costs one small query; the schema
 * is read only when `types` runs. A changed config file (or any module it
 * imports) is loaded again, refreshes watches and forces a full run. A changed
 * schema file, task dependency or missing output triggers regeneration while
 * self-writes are ignored. A failed run is reported once and retried every
 * interval until it succeeds.
 */
async function develop(
  initial: GenOptions,
  requested: readonly GenTask[] | undefined,
  interval: number,
  context: CliContext,
): Promise<CommandResult> {
  let options = initial;
  let last = "";
  let inputs = "";
  let db: IntrospectionSource | undefined;
  let ready = false;
  const trackedOutputs = new Set<string>();
  let selfWrites = createSelfWriteGuard(options.config.root);

  const closeDb = async (): Promise<void> => {
    await db?.close().catch(() => undefined);
    db = undefined;
  };

  let watchPlan = await resolveWatchPlan(
    options,
    selectTasks(options.config, requested),
    context.configFile,
    trackedOutputs,
  );

  let waker: Waker = fileWaker(watchPlan.watchPaths, context.signal, {
    ignore: (eventPath) => selfWrites.shouldIgnore(eventPath),
  });

  const refreshWaker = async (): Promise<void> => {
    waker.close();
    selfWrites = createSelfWriteGuard(options.config.root);
    watchPlan = await resolveWatchPlan(
      options,
      selectTasks(options.config, requested),
      context.configFile,
      trackedOutputs,
    );
    waker = fileWaker(watchPlan.watchPaths, context.signal, {
      ignore: (eventPath) => selfWrites.shouldIgnore(eventPath),
    });
  };

  const stampInputs = async (
    tasks: readonly GenTask[],
    sqlOutputs: readonly string[],
  ): Promise<string> => {
    const ownSqlFiles = new Set<string>(sqlOutputs);

    for (const path of trackedOutputs) {
      if (path.endsWith(".sql")) {
        ownSqlFiles.add(resolve(path));
      }
    }

    const schema = await resolveSchemaWatch(options.config, ownSqlFiles);
    const deps = taskDependencies(options.config, tasks);

    return JSON.stringify([
      await stampFiles(deps),
      await stampFiles([
        ...schema.files,
        ...(schema.configPath === undefined ? [] : [schema.configPath]),
      ]),
    ]);
  };

  const tick = async (): Promise<CommandResult | undefined> => {
    const tasks = selectTasks(options.config, requested);

    const sqlOutputs = tasks.includes("sql")
      ? await replaceableSqlOutputs(options.config)
      : [];

    const current = await stampInputs(tasks, sqlOutputs);

    const outputs = expectedOutputs(
      options.config,
      tasks,
      trackedOutputs,
      sqlOutputs,
    );

    const missing = ready ? missingOutputs(outputs) : [];

    let polled: { marker: string; snapshot?: Snapshot } | undefined;

    if (tasks.includes("types")) {
      try {
        db ??=
          snapshotFile(options.config, options) === undefined
            ? await openSource(options.config, options.env, options)
            : undefined;
        polled = await poll(options, db, missing.length > 0 ? "" : last);
      } catch (cause) {
        await closeDb();
        throw cause;
      }
    }

    const run: readonly GenTask[] | undefined =
      polled?.snapshot || missing.length > 0
        ? tasks
        : current === inputs
          ? undefined
          : tasks.filter((task) => task !== "types");

    if (!run || run.length === 0) {
      return undefined;
    }

    const staged = new Map<string, string>();
    selfWrites.beginWrite();

    let result: CommandResult;

    try {
      result = await runTasks(run, {
        ...options,
        staged,
        ...(polled?.snapshot
          ? {
              snapshot: polled.snapshot,
              source:
                snapshotFile(options.config, options) === undefined
                  ? "live"
                  : "snapshot",
            }
          : {}),
      });
    } finally {
      selfWrites.record(staged.keys());
      selfWrites.endWrite();
    }

    if (result.code === 0) {
      const migrationsAbs = resolve(
        options.config.root,
        migrationsDir(options.config),
      );

      for (const path of staged.keys()) {
        if (isReplaceableOutput(path, migrationsAbs)) {
          trackedOutputs.add(resolve(path));
        }
      }

      last = polled?.marker ?? last;
      inputs = await stampInputs(tasks, sqlOutputs);

      if (!ready) {
        ready = true;
        context.log.info("Ready");
      }
    }

    return result;
  };

  try {
    return await watchLoop({
      interval,
      context,
      configFiles: () =>
        context.configFile === undefined
          ? []
          : configImportFiles(context.configFile),
      wait: (ms) => waker.wait(ms),
      reload: async (config) => {
        options = { ...options, config };
        last = "";
        inputs = "";
        trackedOutputs.clear();
        await closeDb();
        await refreshWaker();
      },
      tick,
    });
  } finally {
    waker.close();
    await closeDb();
  }
}

export const devCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("dev"),
  args: ARGS,
  lists: ["only"],
  completions: { only: () => GEN_TASKS },
  run: async (args, context) => {
    const requested =
      args.only === undefined ? undefined : parseTasks(list(args.only));

    if (typeof requested === "string") {
      throw new CliError("usage", requested);
    }

    if (selectTasks(context.config, requested).length === 0) {
      throw new CliError("usage", "--only names no task.");
    }

    const interval = parseInterval(
      args.interval,
      context.config.gen.watchInterval,
    );

    if (typeof interval === "string") {
      throw new CliError("usage", interval);
    }

    const options: GenOptions = {
      config: context.config,
      ...(context.configFile ? { configFile: context.configFile } : {}),
      env: context.env,
      check: false,
      dryRun: false,
      force: args.force === true,
      paint: context.paint,
      ...(await sourceArgs(args, context.io)),
      ...(context.signal ? { signal: context.signal } : {}),
      cache: true,
    };

    return develop(options, requested, interval, context);
  },
});
