import type { SqlFileClassification } from "@supabase/pg-delta/frontends";

import { classifySqlFiles } from "@supabase/pg-delta/frontends";

import type {
  BlockSqlFile,
  BlockSqlLayout,
  LayoutConversionReport,
  SqlFileLayout,
} from "../../sql/index.ts";
import type { FormatRenderedSqlOptions } from "./format.ts";

import { compareSqlLayouts, renderBlocks } from "../../sql/index.ts";
import { formatRenderedSqlFile } from "./format.ts";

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
  const beforeFiles = renderBlocks(options.names, baseLayout);

  const targetRendered = renderBlocks(options.names, {
    ...baseLayout,
    fileLayout: options.targetLayout,
  });

  const proposedFiles: BlockSqlFile[] =
    options.format === false
      ? targetRendered
      : await Promise.all(
          targetRendered.map((file) =>
            formatRenderedSqlFile(file, options.formatOptions),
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
