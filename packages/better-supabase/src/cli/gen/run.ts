import { existsSync } from "node:fs";
import { readdir, readFile } from "node:fs/promises";
import { dirname, resolve } from "node:path";

import type {
  GeneratorSourceKind,
  ResolvedConfig,
} from "../../config/index.ts";
import type { BlockSqlFile } from "../../sql/index.ts";
import type { StagedTaskOutcome } from "../commands/gen-stage.ts";
import type { SnapshotSource } from "../commands/snapshot.ts";
import type { FileChange, PlannedFile, Removal } from "../core/files.ts";
import type { CommandResult } from "../core/io.ts";
import type { CliEnv } from "../env.ts";
import type { Snapshot } from "../introspect/types.ts";
import type { Paint } from "../style.ts";
import type { LeftoverOptions, ManifestEntry } from "./manifest.ts";

import {
  moduleLayout,
  renderBlocks,
  resolveBlocks,
  sameBlockFile,
} from "../../sql/index.ts";
import { providerLabel, unsafeKey } from "../authorization.ts";
import { commitStagedTasks } from "../commands/gen-stage.ts";
import { getSnapshot, readsSql, snapshotFile } from "../commands/snapshot.ts";
import { checkConfigSql } from "../config-sql.ts";
import { schemaStampPath } from "../content-mapper.ts";
import {
  changedFiles,
  changeLines,
  hasConflicts,
  withStagedFiles,
} from "../core/files.ts";
import { display, sameText } from "../core/io.ts";
import { fileDiff } from "../diff.ts";
import { providerBucketKeys } from "../doctor/authorization.ts";
import {
  storeTypesModule,
  typesModuleKey,
  writeAtomic,
} from "../introspect/cache.ts";
import { compiledReadSets } from "../read-sets.ts";
import { migrationsDir } from "../sql-layout.ts";
import { markMigration, migrationFile } from "../sql/migration-names.ts";
import {
  latestMigration,
  READ_SETS_SUFFIX,
  sameModuleMigration,
  writesMigrations,
} from "../sql/module-migration.ts";
import { plain } from "../style.ts";
import { VERSION } from "../version.ts";
import {
  ENTITY_PAGE_INDEXES_SUFFIX,
  entityPageIndexSql,
  existingIndexesOf,
} from "./entity-pages.ts";
import {
  contentHash,
  leftoverFiles,
  leftoverRemovals,
  manifestPath,
} from "./manifest.ts";
import { generationNotices } from "./notices.ts";
import {
  PERMISSION_CATALOG_SUFFIX,
  permissionCatalogSql,
} from "./permission-catalog.ts";
import { render } from "./render.ts";
import { checkInstalledModules } from "./rendered-check.ts";

export interface GenOptions extends SnapshotSource {
  readonly config: ResolvedConfig;
  readonly env: CliEnv;
  readonly check: boolean;
  /** Prints what would change and writes nothing. */
  readonly dryRun?: boolean;
  /** Overwrites generated paths that hold a file the CLI did not write. */
  readonly force?: boolean;
  /** Colors the `--check` diffs. */
  readonly paint?: Paint;
  /**
   * The config file, whose text keys the content mapper's cache; mapper mode
   * stores the module it serves there.
   */
  readonly configFile?: string;
  /** Pre-loaded snapshot (tests, watch mode). */
  readonly snapshot?: Snapshot;
  /** How the snapshot was obtained, for `GeneratorInput.provenance`. */
  readonly source?: GeneratorSourceKind;
  /**
   * Writes only the generated files (`gen --metadata --out`): no read-set SQL
   * module, and the project manifest is neither read nor written.
   */
  readonly isolated?: boolean;
  /**
   * Shared staged-files map populated with every rendered file in every mode
   * (`write`, `dry-run`, `check`, `watch`) so downstream pipeline steps read
   * staged outputs without requiring them on disk.
   */
  readonly staged?: Map<string, string>;
  /**
   * Skips rendering the `read-sets` SQL module inside `types` when the `sql`
   * task is running in the same atomic `gen` commit and will render it.
   */
  readonly skipReadSets?: boolean;
  /**
   * Writes no SQL (`contract emit`): the SQL files are what the schema was read
   * from. A read-set module that only `types` owns is still rendered, so the
   * manifest keeps it.
   */
  readonly clientOnly?: boolean;
}

/** Whether `sql` (`upgrade`) owns the `read-sets` SQL module for `config`. */
export function sqlOwnsReadSets(config: ResolvedConfig): boolean {
  return (
    config.blockNames.length > 0 &&
    resolveBlocks(config.blockNames, {}).some(
      (module) => module.name === "read-sets",
    )
  );
}

/** The `read-sets` SQL module file for `config.readSets`, if any are configured. */
async function readSetFile(
  config: ResolvedConfig,
): Promise<BlockSqlFile | undefined> {
  if (config.readSets.length === 0) {
    return undefined;
  }

  const readSets = await compiledReadSets(config);

  // `upgrade` writes the app tables; rendering them here would check their
  // scope against a module list that holds only `read-sets`.
  const { appTables: _appTables, ...layout } = moduleLayout(
    config,
    config.sql.testsDir,
    readSets,
  );

  return renderBlocks(["read-sets"], layout).find(
    (file) => file.module === "read-sets",
  );
}

/**
 * `buckets` keys that reach the authorization provider's functions but aren't
 * marked `sqlComplete: true` in `authorization.permissions`, as error lines.
 */
function rowConditionedBuckets(config: ResolvedConfig): string[] {
  const provider = config.authorization;

  if (!provider) {
    return [];
  }

  return providerBucketKeys(config).flatMap(({ bucket, keys }) =>
    keys.flatMap((key) => {
      const problem = unsafeKey(provider, key);

      return problem
        ? [`  buckets.${bucket}: "${key}" ${problem.reason}. ${problem.fix}`]
        : [];
    }),
  );
}

/**
 * The exit `gen` stops with when bucket keys aren't fully answered by the
 * provider's SQL functions.
 */
export function refuseRowConditionedBuckets(
  config: ResolvedConfig,
): CommandResult | undefined {
  const refused = rowConditionedBuckets(config);

  return refused.length === 0 || !config.authorization
    ? undefined
    : {
        code: 1,
        error: `The SQL functions of ${providerLabel(config.authorization)} decide by role and scope only, so these bucket policies could grant every object in the scope:\n${refused.join("\n")}\nSee doctor BS214.`,
      };
}

interface PlannedMigration {
  readonly suffix: string;
  readonly sql: string;
}

async function planMigrations(
  config: ResolvedConfig,
  entries: readonly PlannedMigration[],
): Promise<{
  readonly files: readonly PlannedFile[];
  readonly unchanged: readonly FileChange[];
}> {
  if (entries.length === 0) {
    return { files: [], unchanged: [] };
  }

  const dir = migrationsDir(config);

  const existing = await readdir(resolve(config.root, dir)).catch(
    (): string[] => [],
  );

  const plannedNames: string[] = [];
  const files: PlannedFile[] = [];
  const unchanged: FileChange[] = [];
  const now = new Date();

  for (const entry of entries) {
    const latest = await latestMigration(config, entry.suffix);

    if (latest !== undefined && sameModuleMigration(latest.text, entry.sql)) {
      unchanged.push({ file: latest.path, outcome: "unchanged" });
      continue;
    }

    const { name } = await migrationFile(
      [...existing, ...plannedNames],
      now,
      entry.suffix,
      entry.sql,
      true,
    );

    plannedNames.push(name);
    const path = `${dir}/${name}`;

    files.push({
      path: resolve(config.root, path),
      contents: markMigration(entry.suffix, entry.sql, VERSION),
      exclusive: true,
      owner: "types",
    });
  }

  return { files, unchanged };
}

export async function stageGen(
  options: GenOptions,
): Promise<StagedTaskOutcome> {
  const { config } = options;
  const refused = refuseRowConditionedBuckets(config);

  if (refused) {
    return { kind: "done", result: refused };
  }

  const badSql = await checkConfigSql(config);

  if (badSql) {
    return { kind: "done", result: badSql };
  }

  const snapshot =
    options.snapshot ?? (await getSnapshot(config, options.env, options));

  const source: GeneratorSourceKind =
    options.source ??
    (snapshot.extras.fromMetadata
      ? "metadata"
      : options.snapshot === undefined &&
          snapshotFile(config, options) === undefined &&
          !readsSql(config, options)
        ? "live"
        : "snapshot");

  const { files, warnings, notices, typesModule } = await render(
    config,
    snapshot,
    { source },
  );

  const badModule = options.isolated
    ? undefined
    : await checkInstalledModules(config);

  if (badModule) {
    return { kind: "done", result: badModule };
  }

  // Expose rendered files in memory so read-set modules and downstream pipeline
  // steps can import them in every mode before any disk write occurs.
  const initialStaged = new Map<string, string>(options.staged);

  for (const file of files) {
    initialStaged.set(resolve(config.root, file.path), file.contents);
  }

  // Under the migrations workflow the read sets go into a migration, which
  // the manifest never lists: a later run must not remove it.
  const migrations = !options.isolated && (await writesMigrations(config));

  const readSets =
    options.isolated || options.skipReadSets === true
      ? undefined
      : await withStagedFiles(initialStaged, () => readSetFile(config));

  const readSetsOwner = sqlOwnsReadSets(config) ? "sql" : "types";

  if (readSets && !migrations) {
    initialStaged.set(resolve(config.root, readSets.path), readSets.contents);
  }

  if (options.staged !== undefined) {
    for (const [path, contents] of initialStaged) {
      options.staged.set(path, contents);
    }
  }

  const manifestEntries: ManifestEntry[] = [
    ...files.map((file) => ({
      path: manifestPath(config.root, file.path),
      hash: contentHash(file.contents),
      task: "types",
    })),
    ...(readSets && !migrations
      ? [
          {
            path: manifestPath(config.root, readSets.path),
            hash: contentHash(readSets.contents),
            task: readSetsOwner,
          },
        ]
      : []),
  ];

  const generated = manifestEntries.map((entry) => entry.path);

  // The catalog rows go into a migration the manifest never lists, as the
  // read sets do under the migrations workflow.
  const managedMigrations: PlannedMigration[] = [];

  if (readSets && migrations && options.clientOnly !== true) {
    managedMigrations.push({
      suffix: READ_SETS_SUFFIX,
      sql: readSets.contents,
    });
  }

  const plansSql = !options.isolated && options.clientOnly !== true;

  if (plansSql && config.gen.permissionCatalog === true) {
    managedMigrations.push({
      suffix: PERMISSION_CATALOG_SUFFIX,
      sql: permissionCatalogSql(config),
    });
  }

  const pageIndexes = plansSql
    ? entityPageIndexSql(
        config,
        true,
        existingIndexesOf(snapshot.extras.tables),
      )
    : undefined;

  if (pageIndexes !== undefined) {
    managedMigrations.push({
      suffix: ENTITY_PAGE_INDEXES_SUFFIX,
      sql: pageIndexes,
    });
  }

  const outputDir = dirname(resolve(config.root, config.output));

  const allowedRoots = options.isolated
    ? [outputDir]
    : [
        resolve(config.root),
        resolve(config.root, config.sql.dir),
        resolve(config.root, config.sql.testsDir),
        resolve(config.root, migrationsDir(config)),
      ];

  const scanRoots = [outputDir];

  const excludeDirs = options.isolated
    ? []
    : [resolve(config.root, config.sql.dir), resolve(outputDir, "api")];

  const leftoverOptions: LeftoverOptions = {
    selectedTasks: new Set(["types"]),
    allowedRoots,
    scanRoots,
    excludeDirs,
    ...(options.isolated === true ? { isolated: true } : {}),
  };

  const notice = (await generationNotices(snapshot, warnings, notices, config))
    .map((line) => `\n${line}`)
    .join("");

  if (options.check) {
    const leftovers = await leftoverFiles(
      config.root,
      generated,
      leftoverOptions,
    );

    const stale: string[] = [];
    const diffs: string[] = [];

    const compare = (
      file: { readonly path: string; readonly contents: string },
      current: string | undefined,
    ): void => {
      const shown = display(config.root, file.path);
      stale.push(shown);
      diffs.push(fileDiff(shown, current, file.contents, options.paint));
    };

    for (const file of files) {
      const path = resolve(config.root, file.path);

      const current = existsSync(path)
        ? await readFile(path, "utf-8")
        : undefined;

      if (!sameText(current, file.contents)) {
        compare(file, current);
      }
    }

    if (readSets && !migrations) {
      const path = resolve(config.root, readSets.path);

      const current = existsSync(path)
        ? await readFile(path, "utf-8")
        : undefined;

      if (!sameBlockFile(current, readSets.contents)) {
        compare(readSets, current);
      }
    }

    for (const entry of managedMigrations) {
      const latest = await latestMigration(config, entry.suffix);

      if (!sameModuleMigration(latest?.text, entry.sql)) {
        compare(
          {
            path:
              latest?.path ?? `${migrationsDir(config)}/<stamp>${entry.suffix}`,
            contents: entry.sql,
          },
          latest?.text,
        );
      }
    }

    if (stale.length > 0 || leftovers.length > 0) {
      const lines = [
        ...stale.map((path) => `  ${path}`),
        ...leftovers.map((path) => `  ${path} (no longer generated)`),
      ];

      return {
        kind: "done",
        result: {
          code: 1,
          output: `${diffs.join("\n\n")}${notice}`,
          error: `Generated files are out of date:\n${lines.join("\n")}\nRun \`better-supabase gen\`.`,
          errorCode: "check_failed",
          data: { upToDate: false, stale, leftovers, warnings },
        },
      };
    }

    return {
      kind: "done",
      result: {
        code: 0,
        output: `Generated files are up to date (${generated.length}).${notice}`,
        data: { upToDate: true, stale: [], leftovers: [], warnings },
      },
    };
  }

  const removals = await leftoverRemovals(
    config.root,
    generated,
    leftoverOptions,
  );

  const basePlannedFiles: PlannedFile[] = [
    ...files.map((file) => ({
      path: resolve(config.root, file.path),
      contents: file.contents,
      owner: "types",
    })),
    ...(readSets && !migrations
      ? [
          {
            path: resolve(config.root, readSets.path),
            contents: readSets.contents,
            same: sameBlockFile,
            owner: readSetsOwner,
          },
        ]
      : []),
  ];

  const resolvedRemovals: Removal[] = removals.map((entry) =>
    typeof entry === "string"
      ? { path: resolve(config.root, entry), owner: "types" }
      : { ...entry, path: resolve(config.root, entry.path), owner: "types" },
  );

  let plannedMigrations = await planMigrations(config, managedMigrations);

  const tables = snapshot.extras.tables.filter((table) =>
    config.schemas.includes(table.schema),
  ).length;

  return {
    kind: "plan",
    plan: {
      task: "types",
      allowedRoots,
      files: [...basePlannedFiles, ...plannedMigrations.files],
      remove: resolvedRemovals,
      manifestEntries,
      staged: initialStaged,
      ...(options.isolated === true ? { isolated: true } : {}),
      ...(managedMigrations.length === 0
        ? {}
        : {
            replanMigrations: async (): Promise<readonly PlannedFile[]> => {
              plannedMigrations = await planMigrations(
                config,
                managedMigrations,
              );

              return [...basePlannedFiles, ...plannedMigrations.files];
            },
          }),
      ...(typesModule === undefined
        ? {}
        : {
            afterCommit: async (): Promise<void> => {
              const configText = options.configFile
                ? await readFile(options.configFile, "utf-8").catch(
                    () => undefined,
                  )
                : undefined;

              const key = await typesModuleKey(config, configText, snapshot);

              if (
                await storeTypesModule(
                  config.root,
                  config.output,
                  key,
                  typesModule,
                )
              ) {
                await writeAtomic(
                  schemaStampPath(config.root, config.output),
                  key,
                ).catch(() => undefined);
              }
            },
          }),
      finalize: (applied) => {
        const changes: FileChange[] = [
          ...applied.changes,
          ...plannedMigrations.unchanged,
        ];

        const summaryPlan = { ...applied, changes };

        if (options.staged !== undefined) {
          for (const [path, contents] of applied.staged) {
            options.staged.set(path, contents);
          }
        }

        const written = changedFiles(summaryPlan);
        const conflicted = hasConflicts(summaryPlan);

        const lines = changeLines(summaryPlan).filter(
          (line) => !line.startsWith("Unchanged "),
        );

        const conflict = conflicted
          ? {
              code: 1,
              errorCode: "file_conflict" as const,
              error:
                "Some generated files were written by hand, so gen left them alone. Pass --force to overwrite them.",
            }
          : { code: 0 };

        return {
          ...conflict,
          output: `${
            lines.length === 0
              ? `No changes (${tables} tables).`
              : `${lines.join("\n")}\n${options.dryRun === true ? "Would generate" : "Generated"} ${tables} tables.`
          }${notice}`,
          data: { tables, written, files: changes, warnings },
        };
      },
    },
  };
}

export async function runGen(options: GenOptions): Promise<CommandResult> {
  const outcome = await stageGen(options);

  if (outcome.kind === "done") {
    return outcome.result;
  }

  const [committed] = await commitStagedTasks(
    options.config,
    [outcome.plan],
    { check: options.check, "dry-run": options.dryRun, force: options.force },
    options.paint ?? plain,
  );

  return committed!.result;
}
