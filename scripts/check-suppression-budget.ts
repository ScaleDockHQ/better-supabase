// Fails when source files under `packages/better-supabase/src` or `scripts/`
// exceed the committed suppression budget in `scripts/suppression-budget.json`
// or add unexplained lint/type suppressions. The counts only shrink unless
// `--update` is run intentionally.
// Run with `node scripts/check-suppression-budget.ts [--update]`.
import { execFileSync } from "node:child_process";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { argv, exit } from "node:process";
import * as v from "valibot";

export interface SuppressionCounts {
  readonly oxlintDisable: number;
  readonly unexplainedDisable: number;
  readonly tsExpectError: number;
  readonly unexplainedTsExpectError: number;
  readonly tsIgnore: number;
  readonly tsNocheck: number;
  readonly asUnknownAs: number;
}

export interface SuppressionFinding {
  readonly file: string;
  readonly line: number;
  readonly kind: keyof SuppressionCounts;
  readonly text: string;
}

export interface SuppressionScan {
  readonly counts: SuppressionCounts;
  readonly findings: readonly SuppressionFinding[];
}

const BudgetSchema = v.object({
  oxlintDisable: v.number(),
  unexplainedDisable: v.number(),
  tsExpectError: v.number(),
  unexplainedTsExpectError: v.number(),
  tsIgnore: v.number(),
  tsNocheck: v.number(),
  asUnknownAs: v.number(),
});

const SOURCE_FILE = /\.(?:ts|tsx|mts|cts)$/;
const SKIP_FILE = /\.generated\.|\.test(?:-d)?\.ts$/;

const DISABLE_COMMENT =
  /^\s*(?:\/\/|\/\*)\s*(?:oxlint|eslint)-disable(?:-next-line|-line)?\b/;

const HAS_DISABLE_REASON = /--\s*\S/;
const TS_EXPECT_ERROR = /^\s*\/\/\s*@ts-expect-error\b/;
const HAS_TS_EXPECT_REASON = /@ts-expect-error\s+(?:--\s*)?\S/;
const TS_IGNORE = /^\s*\/\/\s*@ts-ignore\b/;
const TS_NOCHECK = /^\s*\/\/\s*@ts-nocheck\b/;
const AS_UNKNOWN_AS = /\bas\s+unknown\s+as\b/;

/** Scans one file's text for lint/type suppressions and double type assertions. */
export function scanText(
  file: string,
  text: string,
): readonly SuppressionFinding[] {
  const findings: SuppressionFinding[] = [];
  const lines = text.split("\n");

  for (const [index, line] of lines.entries()) {
    const lineNumber = index + 1;
    const trimmed = line.trim();

    if (DISABLE_COMMENT.test(line)) {
      findings.push({
        file,
        line: lineNumber,
        kind: "oxlintDisable",
        text: trimmed,
      });

      const previous = (lines[index - 1] ?? "").trim();
      const explainedByPrevious = previous.startsWith("//");

      if (!HAS_DISABLE_REASON.test(line) && !explainedByPrevious) {
        findings.push({
          file,
          line: lineNumber,
          kind: "unexplainedDisable",
          text: trimmed,
        });
      }
    }

    if (TS_EXPECT_ERROR.test(line)) {
      findings.push({
        file,
        line: lineNumber,
        kind: "tsExpectError",
        text: trimmed,
      });

      if (!HAS_TS_EXPECT_REASON.test(line)) {
        findings.push({
          file,
          line: lineNumber,
          kind: "unexplainedTsExpectError",
          text: trimmed,
        });
      }
    }

    if (TS_IGNORE.test(line)) {
      findings.push({
        file,
        line: lineNumber,
        kind: "tsIgnore",
        text: trimmed,
      });
    }

    if (TS_NOCHECK.test(line)) {
      findings.push({
        file,
        line: lineNumber,
        kind: "tsNocheck",
        text: trimmed,
      });
    }

    if (
      !trimmed.startsWith("//") &&
      !trimmed.startsWith("*") &&
      AS_UNKNOWN_AS.test(line)
    ) {
      findings.push({
        file,
        line: lineNumber,
        kind: "asUnknownAs",
        text: trimmed,
      });
    }
  }

  return findings;
}

/** Aggregates findings across all scanned files. */
export function summarizeFindings(
  findings: readonly SuppressionFinding[],
): SuppressionScan {
  const counts: Record<keyof SuppressionCounts, number> = {
    oxlintDisable: 0,
    unexplainedDisable: 0,
    tsExpectError: 0,
    unexplainedTsExpectError: 0,
    tsIgnore: 0,
    tsNocheck: 0,
    asUnknownAs: 0,
  };

  for (const finding of findings) {
    counts[finding.kind] += 1;
  }

  return { counts, findings };
}

/** Compares measured suppression counts against the committed ratchet budget. */
export function budgetViolations(
  actual: SuppressionCounts,
  budget: SuppressionCounts,
): string[] {
  const violations: string[] = [];

  const keys: readonly (keyof SuppressionCounts)[] = [
    "oxlintDisable",
    "unexplainedDisable",
    "tsExpectError",
    "unexplainedTsExpectError",
    "tsIgnore",
    "tsNocheck",
    "asUnknownAs",
  ];

  for (const key of keys) {
    if (actual[key] > budget[key]) {
      violations.push(
        `${key} is ${String(actual[key])}, over budget ${String(budget[key])} (+${String(actual[key] - budget[key])})`,
      );
    }
  }

  return violations;
}

const ROOT = join(import.meta.dirname, "..");
const BASELINE = join(ROOT, "scripts/suppression-budget.json");

function targetFiles(): string[] {
  const tracked = execFileSync(
    "git",
    [
      "ls-files",
      "--cached",
      "--others",
      "--exclude-standard",
      "--",
      "packages/better-supabase/src",
      "scripts",
    ],
    { cwd: ROOT, encoding: "utf-8", maxBuffer: 64 * 1024 * 1024 },
  )
    .split("\n")
    .filter((file) => file.length > 0);

  return tracked.filter(
    (file) =>
      SOURCE_FILE.test(file) &&
      !SKIP_FILE.test(file) &&
      file !== "scripts/check-suppression-budget.ts" &&
      existsSync(join(ROOT, file)),
  );
}

export interface RepositorySuppressionScan {
  readonly fileCount: number;
  readonly scan: SuppressionScan;
}

/**
 * Scans tracked library and script source files and summarizes all suppression
 * counts.
 */
export function scanRepository(): RepositorySuppressionScan {
  const files = targetFiles();

  const findings = files.flatMap((file) =>
    scanText(file, readFileSync(join(ROOT, file), "utf-8")),
  );

  return { fileCount: files.length, scan: summarizeFindings(findings) };
}

function main(): void {
  const { fileCount, scan } = scanRepository();

  if (argv.includes("--update")) {
    writeFileSync(BASELINE, `${JSON.stringify(scan.counts, null, 2)}\n`);
    console.log(
      `Updated scripts/suppression-budget.json from ${String(fileCount)} files.`,
    );

    return;
  }

  if (!existsSync(BASELINE)) {
    console.error(
      "scripts/suppression-budget.json is missing; run `pnpm suppressions:update`.",
    );
    exit(1);
  }

  const budget = v.parse(
    BudgetSchema,
    JSON.parse(readFileSync(BASELINE, "utf-8")),
  );

  const violations = budgetViolations(scan.counts, budget);

  if (violations.length > 0) {
    console.error("Suppression budget exceeded:");

    for (const violation of violations) {
      console.error(`  - ${violation}`);
    }

    const unexplained = scan.findings.filter(
      (finding) =>
        finding.kind === "unexplainedDisable" ||
        finding.kind === "unexplainedTsExpectError",
    );

    if (unexplained.length > 0) {
      console.error("\nUnexplained suppressions:");

      for (const item of unexplained.slice(0, 20)) {
        console.error(`  ${item.file}:${String(item.line)}: ${item.text}`);
      }
    }

    console.error(
      "\nRemove the suppression, add a `-- reason` comment, or update the baseline deliberately with `pnpm suppressions:update`.",
    );
    exit(1);
  }

  console.log(
    `Suppression budget ok across ${String(fileCount)} files (oxlintDisable=${String(scan.counts.oxlintDisable)}/${String(budget.oxlintDisable)}, unexplainedDisable=${String(scan.counts.unexplainedDisable)}/${String(budget.unexplainedDisable)}, asUnknownAs=${String(scan.counts.asUnknownAs)}/${String(budget.asUnknownAs)}).`,
  );
}

if (import.meta.main) {
  main();
}
