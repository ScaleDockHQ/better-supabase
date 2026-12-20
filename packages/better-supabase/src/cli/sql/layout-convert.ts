import type { SqlFileClassification } from "@supabase/pg-delta/frontends";

import { classifySqlFiles } from "@supabase/pg-delta/frontends";
import { readdir, readFile } from "node:fs/promises";
import { resolve } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";
import type {
  BlockSqlFile,
  BlockSqlLayout,
  LayoutConversionReport,
  SqlFileLayout,
} from "../../sql/index.ts";
import type { PlannedFile, Removal } from "../core/files.ts";
import type { CommandResult } from "../core/io.ts";
import type { ManifestEntry } from "../gen/manifest.ts";
import type { Paint } from "../style.ts";
import type { SqlFlags } from "./args.ts";
import type { FormatRenderedSqlOptions } from "./format.ts";

import { CONFIG_DEFAULTS } from "../../config/index.ts";
import {
  blockFileState,
  compareSqlLayouts,
  isModuleDataFile,
  moduleFileVersion,
  renderBlocks,
} from "../../sql/index.ts";
import { commitStagedTasks } from "../commands/gen-stage.ts";
import { byCodePoint } from "../compare.ts";
import { CliError } from "../core/errors.ts";
import { changeLines, hasConflicts } from "../core/files.ts";
import { contentHash, getManifest } from "../gen/manifest.ts";
import { plain } from "../style.ts";
import {
  readSupabaseConfig,
  sqlWorkflow,
  tomlNumber,
} from "../supabase-config.ts";
import { formatRenderedSqlFile } from "./format.ts";
import { layoutFor } from "./providers.ts";
import { guardedRemoval, moduleFile } from "./write.ts";

export interface ConvertSqlLayoutOptions {
  /** Block names to render and convert. */
  readonly names: readonly string[];
  /** Current SQL layout configuration. */
  readonly layout?: BlockSqlLayout;
  /** Target layout style (`flat` or `structured`). */
  readonly targetLayout: SqlFileLayout;
  /**
   * Existing `.sql` file contents on disk (keyed by path relative to root),
   * passed to `classifySqlFiles` from `@supabase/pg-delta/frontends`.
   */
  readonly existing?: ReadonlyMap<string, string>;
  /**
   * Previously owned `.sql` paths (from the prior export manifest), passed to
   * `classifySqlFiles` for ownership comparisons.
   */
  readonly previouslyOwned?: ReadonlySet<string>;
  /**
   * Format proposed schema files with `@supabase/pg-delta/sql-format`. Defaults
   * to `true`.
   */
  readonly format?: boolean;
  /** Options forwarded to `formatRenderedSqlFile`. */
  readonly formatOptions?: FormatRenderedSqlOptions;
}

export interface ConvertSqlLayoutResult {
  readonly files: readonly BlockSqlFile[];
  readonly classification: SqlFileClassification;
  readonly report: LayoutConversionReport;
  readonly safe: boolean;
}

/**
 * Checked layout conversion helper: renders the before and target layouts,
 * optionally formats the target schema files with AST verification, compares
 * file ownership with `@supabase/pg-delta/frontends`'s `classifySqlFiles`, and
 * builds a semantic report of changed objects, grants, indexes, dependencies,
 * and reasons.
 */
export async function convertSqlLayout(
  options: ConvertSqlLayoutOptions,
): Promise<ConvertSqlLayoutResult> {
  const baseLayout = options.layout ?? {};
  const beforeRendered = renderBlocks(options.names, baseLayout);

  const beforeFiles: BlockSqlFile[] =
    options.format === false
      ? beforeRendered
      : await Promise.all(
          beforeRendered.map(async (file) =>
            file.kind === "schema"
              ? formatRenderedSqlFile(file, options.formatOptions)
              : file,
          ),
        );

  const targetRendered = renderBlocks(options.names, {
    ...baseLayout,
    fileLayout: options.targetLayout,
  });

  const proposedFiles: BlockSqlFile[] =
    options.format === false
      ? targetRendered
      : await Promise.all(
          targetRendered.map(async (file) =>
            file.kind === "schema"
              ? formatRenderedSqlFile(file, options.formatOptions)
              : file,
          ),
        );

  const existing =
    options.existing ??
    new Map(
      beforeFiles
        .filter((file) => file.kind === "schema")
        .map((file) => [file.path, file.contents]),
    );

  const previouslyOwned =
    options.previouslyOwned ??
    new Set(
      beforeFiles
        .filter((file) => file.kind === "schema")
        .map((file) => file.path),
    );

  const classification = classifySqlFiles({
    proposed: proposedFiles
      .filter((file) => file.kind === "schema")
      .map((file) => ({ name: file.path, sql: file.contents })),
    existing,
    previouslyOwned,
  });

  const report = compareSqlLayouts(beforeFiles, proposedFiles, classification);

  return {
    files: proposedFiles,
    classification,
    report,
    safe: report.equivalent,
  };
}

/** Validates a `--layout` CLI flag value. */
export function parseSqlLayoutFlag(value: string): SqlFileLayout {
  if (value === "flat" || value === "structured") {
    return value;
  }

  throw new CliError(
    "usage",
    `Unknown SQL layout "${value}". Use "flat" or "structured".`,
  );
}

async function readExistingSqlFiles(
  root: string,
  dir: string,
): Promise<Map<string, string>> {
  const found = new Map<string, string>();

  async function walk(current: string): Promise<void> {
    const entries = await readdir(resolve(root, current), {
      withFileTypes: true,
    }).catch(() => []);

    for (const entry of entries.toSorted((a, b) =>
      byCodePoint(a.name, b.name),
    )) {
      const path = `${current}/${entry.name}`;

      if (entry.isDirectory()) {
        await walk(path);
      } else if (entry.isFile() && entry.name.endsWith(".sql")) {
        const text = await readFile(resolve(root, path), "utf-8").catch(
          () => undefined,
        );

        if (text !== undefined) {
          found.set(path, text);
        }
      }
    }
  }

  await walk(dir);

  return found;
}

/** Details produced by a checked layout conversion preview or apply run. */
export interface LayoutConversionPreview {
  readonly targetLayout: SqlFileLayout;
  readonly classification: SqlFileClassification;
  readonly report: LayoutConversionReport;
  readonly collisions: readonly string[];
  readonly edited: readonly string[];
  readonly safe: boolean;
}

/**
 * Formats a readable layout conversion preview showing owners, paths, grants,
 * indexes and dependencies.
 */
function formatConversionPreview(preview: LayoutConversionPreview): string {
  const { targetLayout, classification, report, collisions, edited, safe } =
    preview;

  const lines: string[] = [
    `SQL layout conversion to ${targetLayout} (${report.equivalent ? "semantically equivalent" : "semantic differences found"}):`,
    `  owners: ${String(classification.created.length)} created, ${String(classification.updated.length)} updated, ${String(classification.unchanged.length)} unchanged, ${String(classification.removed.length)} removed, ${String(classification.unmanaged.length)} unmanaged`,
  ];

  const moved = report.objects.filter(
    (entry) =>
      entry.change === "moved" &&
      entry.beforePath !== undefined &&
      entry.afterPath !== undefined,
  );

  if (moved.length > 0) {
    const pathPairs = [
      ...new Set(
        moved.map(
          (entry) =>
            `from ${entry.beforePath ?? ""} to ${entry.afterPath ?? ""}`,
        ),
      ),
    ];

    lines.push(`  renamed paths (${String(pathPairs.length)}):`);

    for (const pair of pathPairs) {
      lines.push(`    ${pair}`);
    }
  }

  lines.push(
    `  grants: ${String(report.grants.length)} entries (${String(report.grants.filter((entry) => entry.change === "moved").length)} moved, ${String(report.grants.filter((entry) => entry.change !== "moved").length)} changed)`,
    `  indexes: ${String(report.indexes.length)} entries (${String(report.indexes.filter((entry) => entry.change === "moved").length)} moved, ${String(report.indexes.filter((entry) => entry.change !== "moved").length)} changed)`,
    `  dependencies: ${String(report.dependencies.length)} changes`,
  );

  for (const dep of report.dependencies) {
    lines.push(`    ${dep.change} ${dep.identity} (${dep.dependency})`);
  }

  if (collisions.length > 0) {
    lines.push(`  collisions (${String(collisions.length)}):`);

    for (const path of collisions) {
      lines.push(`    ${path} (unmanaged file already exists)`);
    }
  }

  if (edited.length > 0) {
    lines.push(`  edited owned files (${String(edited.length)}):`);

    for (const path of edited) {
      lines.push(`    ${path} (hand-edited since last render)`);
    }
  }

  if (!report.equivalent && report.reasons.length > 0) {
    lines.push("  semantic reasons:");

    for (const reason of report.reasons) {
      lines.push(`    ${reason}`);
    }
  }

  if (safe) {
    lines.push("  status: ready to convert.");
  } else {
    lines.push(
      "  status: blocked; resolve collisions, hand-edited files or semantic differences first.",
    );
  }

  return lines.join("\n");
}

/**
 * Runs checked layout conversion for an existing project: inspects ownership
 * via markers and the generation manifest, previews owners, renamed paths,
 * grants, indexes and dependencies, refuses collisions and hand-edited files,
 * and replaces only confirmed owned paths in one atomic commit.
 */
export async function runLayoutConversion(
  config: ResolvedConfig,
  targetLayout: SqlFileLayout,
  args: SqlFlags,
  paint: Paint = plain,
): Promise<CommandResult> {
  const supabaseConfig = await readSupabaseConfig(config.root);
  const workflow = sqlWorkflow(config, supabaseConfig);

  if (workflow === "migrations") {
    return {
      code: 1,
      errorCode: "config_invalid",
      error:
        "Layout conversion applies only to declarative pg-delta projects; the migrations workflow keeps ordered migration files.",
    };
  }

  if (config.blockNames.length === 0) {
    return {
      code: 0,
      output: "blocks is empty; nothing to convert.",
      data: { targetLayout, safe: true },
    };
  }

  const currentLayout = await layoutFor(config, args, config.blockNames);

  const postgresMajor =
    currentLayout.postgresMajor ??
    (supabaseConfig === undefined
      ? undefined
      : tomlNumber(supabaseConfig.document, ["db", "major_version"]));

  const schemaDir = (currentLayout.dir ?? CONFIG_DEFAULTS.sql.dir).replace(
    /\/$/,
    "",
  );

  const existing = await readExistingSqlFiles(config.root, schemaDir);
  const priorManifest = await getManifest(config.root);

  const manifestOwned = new Set(
    priorManifest.entries
      .filter((entry) => entry.task === "sql")
      .map((entry) => entry.path),
  );

  const previouslyOwned = new Set<string>();

  for (const [path, text] of existing) {
    if (
      moduleFileVersion(text) !== undefined ||
      isModuleDataFile(text) ||
      manifestOwned.has(path)
    ) {
      previouslyOwned.add(path);
    }
  }

  const result = await convertSqlLayout({
    names: config.blockNames,
    layout: currentLayout,
    targetLayout,
    existing,
    previouslyOwned,
    format: true,
    ...(postgresMajor === undefined
      ? {}
      : { formatOptions: { postgresMajor } }),
  });

  const collisions = result.files
    .filter(
      (file) =>
        file.kind === "schema" &&
        existing.has(file.path) &&
        !previouslyOwned.has(file.path),
    )
    .map((file) => file.path)
    .toSorted();

  const touchedOwned = new Set([
    ...result.classification.updated,
    ...result.classification.removed.filter((path) =>
      previouslyOwned.has(path),
    ),
  ]);

  const edited = [...touchedOwned]
    .filter((path) => {
      const text = existing.get(path);

      return (
        text !== undefined &&
        moduleFileVersion(text) !== undefined &&
        blockFileState(text) === "edited"
      );
    })
    .toSorted();

  const safe =
    result.report.equivalent && collisions.length === 0 && edited.length === 0;

  const preview: LayoutConversionPreview = {
    targetLayout,
    classification: result.classification,
    report: result.report,
    collisions,
    edited,
    safe,
  };

  const previewText = formatConversionPreview(preview);

  if (args.plan === true || args["dry-run"] === true) {
    return { code: 0, output: previewText, data: preview };
  }

  if (args.check === true) {
    const needsWork =
      !safe ||
      result.classification.created.length > 0 ||
      result.classification.updated.length > 0 ||
      result.classification.removed.some((path) => previouslyOwned.has(path));

    return needsWork
      ? {
          code: 1,
          errorCode: "check_failed",
          error: `SQL layout does not match ${targetLayout}.`,
          output: previewText,
          data: preview,
        }
      : { code: 0, output: previewText, data: preview };
  }

  if (!safe) {
    const problems: string[] = [];

    if (collisions.length > 0) {
      problems.push(`${String(collisions.length)} unmanaged path collision(s)`);
    }

    if (edited.length > 0) {
      problems.push(`${String(edited.length)} hand-edited owned file(s)`);
    }

    if (!result.report.equivalent) {
      problems.push("semantic layout mismatch");
    }

    return {
      code: 1,
      errorCode: "file_conflict",
      error: `Refused SQL layout conversion: ${problems.join(", ")}.`,
      output: previewText,
      data: preview,
    };
  }

  const ownedRemovals = result.classification.removed.filter((path) =>
    previouslyOwned.has(path),
  );

  const schemaFiles = result.files.filter((file) => file.kind === "schema");

  const plannedFiles: PlannedFile[] = schemaFiles.map((file) => ({
    ...moduleFile(file),
    owner: "sql",
  }));

  const removals: Removal[] = ownedRemovals.map((path): Removal => {
    const entry = guardedRemoval(path);

    return typeof entry === "string"
      ? { path: entry, owner: "sql" }
      : { ...entry, owner: "sql" };
  });

  const manifestEntries: ManifestEntry[] = schemaFiles.map((file) => ({
    path: file.path,
    hash: contentHash(file.contents),
    task: "sql",
  }));

  const committed = await commitStagedTasks(
    config,
    [
      {
        task: "sql",
        allowedRoots: [resolve(config.root, schemaDir)],
        files: plannedFiles,
        remove: removals,
        manifestEntries,
        finalize: (applied) =>
          hasConflicts(applied)
            ? {
                code: 1,
                errorCode: "file_conflict",
                error: "Refused SQL layout conversion due to file conflicts.",
                output: [previewText, "", ...changeLines(applied)].join("\n"),
                data: { ...preview, applied },
              }
            : {
                code: 0,
                output: [previewText, "", ...changeLines(applied)].join("\n"),
                data: { ...preview, applied },
              },
      },
    ],
    { "dry-run": false, force: args.force === true },
    paint,
  );

  return committed[0]?.result ?? { code: 0 };
}
