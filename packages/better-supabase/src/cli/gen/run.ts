import { existsSync } from "node:fs";
import { readdir, readFile } from "node:fs/promises";
import { dirname, resolve, sep } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";
import type { BlockSqlFile } from "../../sql/index.ts";
import type { SnapshotSource } from "../commands/snapshot.ts";
import type {
  FileChange,
  FilePlan,
  PlannedFile,
  Removal,
} from "../core/files.ts";
import type { CommandResult } from "../core/io.ts";
import type { CliEnv } from "../env.ts";
import type { Snapshot } from "../introspect/types.ts";
import type { Paint } from "../style.ts";
import type { LeftoverOptions, ManifestEntry } from "./manifest.ts";

import { moduleLayout, renderBlocks, sameBlockFile } from "../../sql/index.ts";
import { providerLabel, unsafeKey } from "../authorization.ts";
import { getSnapshot } from "../commands/snapshot.ts";
import { checkConfigSql } from "../config-sql.ts";
import { schemaStampPath } from "../content-mapper.ts";
import {
  applyPlan,
  changedFiles,
  changeLines,
  ExclusiveClash,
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
  MANIFEST_FILE,
  manifestPath,
  renderManifest,
} from "./manifest.ts";
import { generationNotices } from "./notices.ts";
import {
  PERMISSION_CATALOG_SUFFIX,
  permissionCatalogSql,
} from "./permission-catalog.ts";
import { render } from "./render.ts";
import { checkInstalledModules } from "./rendered-check.ts";

const MIGRATION_ATTEMPTS = 5;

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
}

/** Common ancestor directory containing every path in `dirs`. */
function commonAncestor(dirs: readonly string[]): string {
  const resolved = dirs.map((dir) => resolve(dir));
  let ancestor = resolved[0] ?? resolve(".");

  for (const dir of resolved.slice(1)) {
    while (
      dir !== ancestor &&
      !dir.startsWith(`${ancestor}${sep}`) &&
      dirname(ancestor) !== ancestor
    ) {
      ancestor = dirname(ancestor);
    }
  }

  return ancestor;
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

export async function runGen(options: GenOptions): Promise<CommandResult> {
  const { config } = options;
  const refused = refuseRowConditionedBuckets(config);

  if (refused) {
    return refused;
  }

  const badSql = await checkConfigSql(config);

  if (badSql) {
    return badSql;
  }

  const snapshot =
    options.snapshot ?? (await getSnapshot(config, options.env, options));

  const { files, warnings, notices, typesModule } = await render(
    config,
    snapshot,
  );

  const badModule = options.isolated
    ? undefined
    : await checkInstalledModules(config);

  if (badModule) {
    return badModule;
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

  const readSets = options.isolated
    ? undefined
    : await withStagedFiles(initialStaged, () => readSetFile(config));

  if (readSets && !migrations) {
    initialStaged.set(resolve(config.root, readSets.path), readSets.contents);
  }

  if (options.staged !== undefined) {
    for (const [path, contents] of initialStaged) {
      options.staged.set(path, contents);
    }
  }

  const managedFiles = [
    ...files,
    ...(readSets && !migrations ? [readSets] : []),
  ];

  const manifestEntries: ManifestEntry[] = managedFiles.map((file) => ({
    path: manifestPath(config.root, file.path),
    hash: contentHash(file.contents),
    task: "types",
  }));

  const generated = manifestEntries.map((entry) => entry.path);

  // The catalog rows go into a migration the manifest never lists, as the
  // read sets do under the migrations workflow.
  const managedMigrations: PlannedMigration[] = [];

  if (readSets && migrations) {
    managedMigrations.push({
      suffix: READ_SETS_SUFFIX,
      sql: readSets.contents,
    });
  }

  if (!options.isolated && config.gen.permissionCatalog === true) {
    managedMigrations.push({
      suffix: PERMISSION_CATALOG_SUFFIX,
      sql: permissionCatalogSql(config),
    });
  }

  const pageIndexes = options.isolated
    ? undefined
    : entityPageIndexSql(
        config,
        true,
        existingIndexesOf(snapshot.extras.tables),
      );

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
        code: 1,
        output: `${diffs.join("\n\n")}${notice}`,
        error: `Generated files are out of date:\n${lines.join("\n")}\nRun \`better-supabase gen\`.`,
        errorCode: "check_failed",
        data: { upToDate: false, stale, leftovers, warnings },
      };
    }

    return {
      code: 0,
      output: `Generated files are up to date (${generated.length}).${notice}`,
      data: { upToDate: true, stale: [], leftovers: [], warnings },
    };
  }

  const flags = { "dry-run": options.dryRun, force: options.force };

  const removals = await leftoverRemovals(
    config.root,
    generated,
    leftoverOptions,
  );

  const planRoot = commonAncestor(allowedRoots);

  const manifestPlanFile: PlannedFile | undefined =
    !options.isolated && options.dryRun !== true
      ? {
          path: resolve(config.root, MANIFEST_FILE),
          contents: await renderManifest(
            config.root,
            manifestEntries,
            new Set(["types"]),
          ),
          policy: "generated",
          owner: "types",
        }
      : undefined;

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
            owner: "types",
          },
        ]
      : []),
    ...(manifestPlanFile === undefined ? [] : [manifestPlanFile]),
  ];

  const resolvedRemovals: Removal[] = removals.map((entry) =>
    typeof entry === "string"
      ? resolve(config.root, entry)
      : { ...entry, path: resolve(config.root, entry.path) },
  );

  let applied: Awaited<ReturnType<typeof applyPlan>> | undefined;
  let unchangedMigrations: readonly FileChange[] = [];

  for (let attempt = 1; ; attempt += 1) {
    const plannedMigrations = await planMigrations(config, managedMigrations);
    unchangedMigrations = plannedMigrations.unchanged;

    const unifiedPlan: FilePlan = {
      root: planRoot,
      base: config.root,
      regenerate: "better-supabase gen",
      owner: "types",
      staged: initialStaged,
      files: [...basePlannedFiles, ...plannedMigrations.files],
      remove: resolvedRemovals,
    };

    try {
      applied = await applyPlan(unifiedPlan, flags, options.paint);
      break;
    } catch (error) {
      if (!(error instanceof ExclusiveClash) || attempt >= MIGRATION_ATTEMPTS) {
        throw error;
      }
    }
  }

  const changes: FileChange[] = [
    ...applied.changes.filter((change) => change.file !== MANIFEST_FILE),
    ...unchangedMigrations,
  ];

  const summaryPlan = { ...applied, changes };

  if (options.staged !== undefined) {
    const manifestAbs = resolve(config.root, MANIFEST_FILE);

    for (const [path, contents] of applied.staged) {
      if (path !== manifestAbs) {
        options.staged.set(path, contents);
      }
    }
  }

  const written = changedFiles(summaryPlan);
  const conflicted = hasConflicts(summaryPlan);

  if (typesModule !== undefined && options.dryRun !== true && !conflicted) {
    const configText = options.configFile
      ? await readFile(options.configFile, "utf-8").catch(() => undefined)
      : undefined;

    const key = await typesModuleKey(config, configText, snapshot);

    if (await storeTypesModule(config.root, config.output, key, typesModule)) {
      await writeAtomic(schemaStampPath(config.root, config.output), key).catch(
        () => undefined,
      );
    }
  }

  const tables = snapshot.extras.tables.filter((table) =>
    config.schemas.includes(table.schema),
  ).length;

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
}
