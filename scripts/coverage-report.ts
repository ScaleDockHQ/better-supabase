// Summarizes merged Vitest coverage for CI: exact global and CLI threshold
// deficits plus uncovered function and branch locations in changed files.
//
//   node scripts/coverage-report.ts [--coverage-dir <dir>] [--base <ref>] [--changed <path>...]
import { execFileSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { relative, resolve } from "node:path";
import { argv, cwd, stdout } from "node:process";
import { fileURLToPath, pathToFileURL } from "node:url";

export type CoverageMetric = "statements" | "lines" | "functions" | "branches";

export type Thresholds = Readonly<Record<CoverageMetric, number>>;

export interface MetricCounts {
  readonly total: number;
  readonly covered: number;
  readonly pct: number;
}

export type FileSummary = Readonly<Record<CoverageMetric, MetricCounts>>;

export type CoverageSummaryJson = Readonly<Record<string, FileSummary>>;

interface Position {
  readonly line: number;
  readonly column: number | null;
}

interface LocationRange {
  readonly start: Position;
  readonly end: Position;
}

interface FunctionEntry {
  readonly name?: string;
  readonly decl?: LocationRange;
  readonly loc?: LocationRange;
  readonly line?: number;
}

interface BranchEntry {
  readonly type?: string;
  readonly loc?: LocationRange;
  readonly locations?: readonly LocationRange[];
  readonly line?: number;
}

export interface FileCoverageDetail {
  readonly path: string;
  readonly fnMap?: Readonly<Record<string, FunctionEntry>>;
  readonly f?: Readonly<Record<string, number>>;
  readonly branchMap?: Readonly<Record<string, BranchEntry>>;
  readonly b?: Readonly<Record<string, readonly number[]>>;
}

export type CoverageFinalJson = Readonly<Record<string, FileCoverageDetail>>;

export interface MetricDeficit {
  readonly metric: CoverageMetric;
  readonly covered: number;
  readonly total: number;
  readonly pct: number;
  readonly threshold: number;
  readonly pctDeficit: number;
  readonly itemsNeeded: number;
}

export interface UncoveredFunction {
  readonly name: string;
  readonly line: number;
  readonly column: number | null;
}

export interface UncoveredBranch {
  readonly type: string;
  readonly line: number;
  readonly column: number | null;
  readonly arm: number;
  readonly totalArms: number;
}

export interface FileDiagnostics {
  readonly file: string;
  readonly summary?: FileSummary;
  readonly uncoveredFunctions: readonly UncoveredFunction[];
  readonly uncoveredBranches: readonly UncoveredBranch[];
}

export interface CoverageDiagnostics {
  readonly global: readonly MetricDeficit[];
  readonly cli: readonly MetricDeficit[];
  readonly changedFiles: readonly FileDiagnostics[];
  readonly topGapFiles: readonly FileDiagnostics[];
}

export const COVERAGE_METRICS: readonly CoverageMetric[] = [
  "statements",
  "lines",
  "functions",
  "branches",
];

// Mirrors packages/better-supabase/vitest.config.ts thresholds.
export const DEFAULT_GLOBAL_THRESHOLDS: Thresholds = {
  statements: 97,
  lines: 97,
  functions: 98,
  branches: 91,
};

export const DEFAULT_CLI_THRESHOLDS: Thresholds = {
  statements: 97,
  lines: 97,
  functions: 98,
  branches: 91,
};

const ROOT = fileURLToPath(new URL("..", import.meta.url));
const MAX_LOCATIONS_PER_FILE = 15;
const MAX_TOP_GAP_FILES = 10;

function normalizePath(filePath: string, root: string): string {
  const rel = filePath.startsWith("/")
    ? relative(root, filePath)
    : filePath.replace(/^\.\//u, "");

  return rel.replaceAll("\\", "/");
}

function roundPct(covered: number, total: number): number {
  if (total === 0) {
    return 100;
  }

  return Math.round((covered / total) * 10_000) / 100;
}

function computeDeficits(
  counts: Readonly<Record<CoverageMetric, { covered: number; total: number }>>,
  thresholds: Thresholds,
): MetricDeficit[] {
  return COVERAGE_METRICS.map((metric) => {
    const { covered, total } = counts[metric];
    const threshold = thresholds[metric];
    const pct = roundPct(covered, total);

    const pctDeficit =
      pct < threshold ? Math.round((threshold - pct) * 100) / 100 : 0;

    const required = Math.ceil((threshold / 100) * total);
    const itemsNeeded = pct < threshold ? Math.max(0, required - covered) : 0;

    return { metric, covered, total, pct, threshold, pctDeficit, itemsNeeded };
  });
}

function aggregateSummary(
  summary: CoverageSummaryJson,
  predicate: (relPath: string) => boolean,
  root: string,
): Record<CoverageMetric, { covered: number; total: number }> {
  const totals: Record<CoverageMetric, { covered: number; total: number }> = {
    statements: { covered: 0, total: 0 },
    lines: { covered: 0, total: 0 },
    functions: { covered: 0, total: 0 },
    branches: { covered: 0, total: 0 },
  };

  for (const [key, entry] of Object.entries(summary)) {
    if (key === "total") {
      continue;
    }

    const rel = normalizePath(key, root);

    if (!predicate(rel)) {
      continue;
    }

    for (const metric of COVERAGE_METRICS) {
      totals[metric].covered += entry[metric].covered;
      totals[metric].total += entry[metric].total;
    }
  }

  return totals;
}

function isCliSource(relPath: string): boolean {
  return (
    /(?:^|\/)src\/cli\/.+\.ts$/u.test(relPath) &&
    !/(?:^|\/)src\/cli\/bin\.ts$/u.test(relPath)
  );
}

function extractFileDiagnostics(
  relPath: string,
  detail: FileCoverageDetail,
  summary?: FileSummary,
): FileDiagnostics {
  const uncoveredFunctions: UncoveredFunction[] = [];
  const fnMap = detail.fnMap ?? {};
  const fnCounts = detail.f ?? {};

  for (const [id, fn] of Object.entries(fnMap)) {
    if ((fnCounts[id] ?? 0) === 0) {
      const start = fn.decl?.start ?? fn.loc?.start;

      uncoveredFunctions.push({
        name: fn.name && fn.name !== "" ? fn.name : "(anonymous)",
        line: start?.line ?? fn.line ?? 0,
        column: start?.column ?? null,
      });
    }
  }

  uncoveredFunctions.sort((a, b) => a.line - b.line);

  const uncoveredBranches: UncoveredBranch[] = [];
  const branchMap = detail.branchMap ?? {};
  const branchCounts = detail.b ?? {};

  for (const [id, branch] of Object.entries(branchMap)) {
    const counts = branchCounts[id] ?? [];

    for (let arm = 0; arm < counts.length; arm += 1) {
      if (counts[arm] === 0) {
        const start = branch.locations?.[arm]?.start ?? branch.loc?.start;

        uncoveredBranches.push({
          type: branch.type ?? "branch",
          line: start?.line ?? branch.line ?? 0,
          column: start?.column ?? null,
          arm,
          totalArms: counts.length,
        });
      }
    }
  }

  uncoveredBranches.sort((a, b) => a.line - b.line || a.arm - b.arm);

  const diagnostics: FileDiagnostics =
    summary === undefined
      ? { file: relPath, uncoveredFunctions, uncoveredBranches }
      : { file: relPath, summary, uncoveredFunctions, uncoveredBranches };

  return diagnostics;
}

/**
 * Builds structured coverage deficits and uncovered locations from Istanbul
 * JSON.
 */
export function analyzeCoverage(options: {
  readonly summary: CoverageSummaryJson;
  readonly final?: CoverageFinalJson;
  readonly changedFiles?: readonly string[];
  readonly root?: string;
  readonly globalThresholds?: Thresholds;
  readonly cliThresholds?: Thresholds;
}): CoverageDiagnostics {
  const root = options.root ?? ROOT;

  const globalThresholds =
    options.globalThresholds ?? DEFAULT_GLOBAL_THRESHOLDS;

  const cliThresholds = options.cliThresholds ?? DEFAULT_CLI_THRESHOLDS;

  const totalEntry = options.summary["total"];

  const globalCounts =
    totalEntry === undefined
      ? aggregateSummary(options.summary, () => true, root)
      : {
          statements: {
            covered: totalEntry.statements.covered,
            total: totalEntry.statements.total,
          },
          lines: {
            covered: totalEntry.lines.covered,
            total: totalEntry.lines.total,
          },
          functions: {
            covered: totalEntry.functions.covered,
            total: totalEntry.functions.total,
          },
          branches: {
            covered: totalEntry.branches.covered,
            total: totalEntry.branches.total,
          },
        };

  const cliCounts = aggregateSummary(options.summary, isCliSource, root);

  const global = computeDeficits(globalCounts, globalThresholds);
  const cli = computeDeficits(cliCounts, cliThresholds);

  const summaryByRel = new Map<string, FileSummary>();

  for (const [key, value] of Object.entries(options.summary)) {
    if (key !== "total") {
      summaryByRel.set(normalizePath(key, root), value);
    }
  }

  const normalizedChanged = new Set(
    (options.changedFiles ?? []).map((file) => normalizePath(file, root)),
  );

  const changedDiagnostics: FileDiagnostics[] = [];
  const allGapDiagnostics: FileDiagnostics[] = [];
  const cliFailed = cli.some((entry) => entry.pctDeficit > 0);
  const globalFailed = global.some((entry) => entry.pctDeficit > 0);

  if (options.final !== undefined) {
    for (const [key, detail] of Object.entries(options.final)) {
      const rel = normalizePath(detail.path || key, root);
      const summary = summaryByRel.get(rel);

      const matchesChanged =
        normalizedChanged.has(rel) ||
        normalizedChanged.has(`packages/better-supabase/${rel}`);

      if (matchesChanged) {
        const diag = extractFileDiagnostics(rel, detail, summary);

        if (
          diag.uncoveredFunctions.length > 0 ||
          diag.uncoveredBranches.length > 0
        ) {
          changedDiagnostics.push(diag);
        }
      }

      if (globalFailed || (cliFailed && isCliSource(rel))) {
        const diag = extractFileDiagnostics(rel, detail, summary);

        if (
          diag.uncoveredFunctions.length > 0 ||
          diag.uncoveredBranches.length > 0
        ) {
          allGapDiagnostics.push(diag);
        }
      }
    }
  }

  const byUncovered = (a: FileDiagnostics, b: FileDiagnostics): number =>
    b.uncoveredFunctions.length +
      b.uncoveredBranches.length -
      (a.uncoveredFunctions.length + a.uncoveredBranches.length) ||
    a.file.localeCompare(b.file);

  changedDiagnostics.sort(byUncovered);
  allGapDiagnostics.sort(byUncovered);

  return {
    global,
    cli,
    changedFiles: changedDiagnostics,
    topGapFiles: allGapDiagnostics.slice(0, MAX_TOP_GAP_FILES),
  };
}

function formatScopeTable(
  heading: string,
  deficits: readonly MetricDeficit[],
): string {
  const lines = [
    `### ${heading}`,
    "",
    "| Metric | Covered | Actual | Threshold | Deficit |",
    "| --- | ---: | ---: | ---: | --- |",
  ];

  for (const row of deficits) {
    const deficit =
      row.pctDeficit > 0
        ? `-${row.pctDeficit.toFixed(2)}% (need +${String(row.itemsNeeded)})`
        : "pass";

    lines.push(
      `| ${row.metric} | ${String(row.covered)}/${String(row.total)} | ${row.pct.toFixed(2)}% | ${String(row.threshold)}% | ${deficit} |`,
    );
  }

  return lines.join("\n");
}

function formatLocation(line: number, column: number | null): string {
  return column === null
    ? `L${String(line)}`
    : `L${String(line)}:${String(column)}`;
}

function formatFileSection(diag: FileDiagnostics): string {
  const lines: string[] = [];

  const summaryText =
    diag.summary === undefined
      ? ""
      : ` (stmts ${diag.summary.statements.pct.toFixed(2)}%, lines ${diag.summary.lines.pct.toFixed(2)}%, funcs ${diag.summary.functions.pct.toFixed(2)}%, branches ${diag.summary.branches.pct.toFixed(2)}%)`;

  lines.push(`- \`${diag.file}\`${summaryText}`);

  if (diag.uncoveredFunctions.length > 0) {
    const shown = diag.uncoveredFunctions
      .slice(0, MAX_LOCATIONS_PER_FILE)
      .map((fn) => `\`${fn.name}\` (${formatLocation(fn.line, fn.column)})`);

    const extra =
      diag.uncoveredFunctions.length > MAX_LOCATIONS_PER_FILE
        ? ` (+${String(diag.uncoveredFunctions.length - MAX_LOCATIONS_PER_FILE)} more)`
        : "";

    lines.push(
      `  - Uncovered functions (${String(diag.uncoveredFunctions.length)}): ${shown.join(", ")}${extra}`,
    );
  }

  if (diag.uncoveredBranches.length > 0) {
    const shown = diag.uncoveredBranches
      .slice(0, MAX_LOCATIONS_PER_FILE)
      .map(
        (br) =>
          `${br.type} ${formatLocation(br.line, br.column)} [arm ${String(br.arm + 1)}/${String(br.totalArms)}]`,
      );

    const extra =
      diag.uncoveredBranches.length > MAX_LOCATIONS_PER_FILE
        ? ` (+${String(diag.uncoveredBranches.length - MAX_LOCATIONS_PER_FILE)} more)`
        : "";

    lines.push(
      `  - Uncovered branches (${String(diag.uncoveredBranches.length)}): ${shown.join(", ")}${extra}`,
    );
  }

  return lines.join("\n");
}

/** Renders the diagnostics as concise Markdown for CI logs and step summaries. */
export function formatCoverageReport(diagnostics: CoverageDiagnostics): string {
  const anyFailure =
    diagnostics.global.some((row) => row.pctDeficit > 0) ||
    diagnostics.cli.some((row) => row.pctDeficit > 0);

  const sections: string[] = [
    anyFailure
      ? "## Merged coverage diagnostics (threshold failed)"
      : "## Merged coverage diagnostics (all thresholds passed)",
    "",
    formatScopeTable("Global (`src/**/*.ts`)", diagnostics.global),
    "",
    formatScopeTable("CLI (`src/cli/**`)", diagnostics.cli),
  ];

  if (diagnostics.changedFiles.length > 0) {
    sections.push(
      "",
      "### Uncovered functions and branches in changed files",
      "",
      ...diagnostics.changedFiles.map(formatFileSection),
    );
  } else if (anyFailure && diagnostics.topGapFiles.length > 0) {
    sections.push(
      "",
      "### Largest uncovered function and branch gaps",
      "",
      ...diagnostics.topGapFiles.map(formatFileSection),
    );
  }

  return `${sections.join("\n")}\n`;
}

function readChangedFilesFromGit(base: string, root: string): string[] {
  if (base === "") {
    return [];
  }

  for (const range of [`${base}...HEAD`, `${base}..HEAD`]) {
    try {
      const output = execFileSync("git", ["diff", "--name-only", range], {
        cwd: root,
        encoding: "utf-8",
        stdio: ["ignore", "pipe", "ignore"],
      });

      return output
        .split("\n")
        .map((line) => line.trim())
        .filter((line) => line !== "");
    } catch {
      // Try the fallback range when the merge base is unavailable in a shallow clone.
    }
  }

  return [];
}

interface ParsedArgs {
  readonly coverageDir: string;
  readonly base: string;
  readonly changed: readonly string[];
}

function parseArgs(args: readonly string[]): ParsedArgs {
  let coverageDir = resolve(ROOT, "packages/better-supabase/coverage");
  let base = "";
  const changed: string[] = [];

  for (let index = 0; index < args.length; index += 1) {
    const token = args[index];

    if (token === "--coverage-dir" && args[index + 1] !== undefined) {
      coverageDir = resolve(cwd(), args[index + 1]!);
      index += 1;
    } else if (token === "--base" && args[index + 1] !== undefined) {
      base = args[index + 1]!;
      index += 1;
    } else if (token === "--changed" && args[index + 1] !== undefined) {
      changed.push(args[index + 1]!);
      index += 1;
    }
  }

  return { coverageDir, base, changed };
}

function main(): void {
  const options = parseArgs(argv.slice(2));
  const summaryPath = resolve(options.coverageDir, "coverage-summary.json");
  const finalPath = resolve(options.coverageDir, "coverage-final.json");

  if (!existsSync(summaryPath)) {
    stdout.write(`No coverage summary found at ${summaryPath}.\n`);

    return;
  }

  // SAFETY: Istanbul json-summary output matches CoverageSummaryJson.
  const summary = JSON.parse(
    readFileSync(summaryPath, "utf-8"),
  ) as CoverageSummaryJson;

  // SAFETY: Istanbul json output matches CoverageFinalJson when present.
  const final = existsSync(finalPath)
    ? (JSON.parse(readFileSync(finalPath, "utf-8")) as CoverageFinalJson)
    : undefined;

  const changedFiles =
    options.changed.length > 0
      ? options.changed
      : readChangedFilesFromGit(options.base, ROOT);

  const diagnostics = analyzeCoverage(
    final === undefined
      ? { summary, changedFiles, root: ROOT }
      : { summary, final, changedFiles, root: ROOT },
  );

  stdout.write(formatCoverageReport(diagnostics));
}

if (
  argv[1] !== undefined &&
  import.meta.url === pathToFileURL(resolve(argv[1])).href
) {
  main();
}
