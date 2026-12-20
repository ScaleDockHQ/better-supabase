// Groups recent `fix:` commits by scope and root-cause area alongside current
// suppression counts so repeated bugs turn into lint, doctor or test gates.
// Run with `node scripts/report-corrections.ts [--days 7] [--json]`.
import { execFileSync } from "node:child_process";
import { join } from "node:path";
import { argv } from "node:process";

import type { SuppressionCounts } from "./check-suppression-budget.ts";

import { scanRepository } from "./check-suppression-budget.ts";

const ROOT = join(import.meta.dirname, "..");

export interface FixCommitEntry {
  readonly sha: string;
  readonly date: string;
  readonly scope: string;
  readonly subject: string;
}

export interface RepeatCauseGroup {
  readonly scope: string;
  readonly count: number;
  readonly repeatCandidate: boolean;
  readonly commits: readonly FixCommitEntry[];
}

export interface CorrectionsReport {
  readonly days: number;
  readonly totalFixes: number;
  readonly repeatCandidates: readonly RepeatCauseGroup[];
  readonly groups: readonly RepeatCauseGroup[];
  readonly suppressions: SuppressionCounts;
}

const SCOPE_PATTERN = /^fix(?:\(([^)]+)\))?!?:\s*(.*)$/;

/**
 * Parses `<sha>\t<date>\t<subject>` lines from `git log` into structured fix
 * entries.
 */
export function parseFixLog(output: string): FixCommitEntry[] {
  const entries: FixCommitEntry[] = [];

  for (const raw of output.split("\n")) {
    const line = raw.trim();

    if (line === "") {
      continue;
    }

    const [sha = "", date = "", ...rest] = line.split("\t");
    const subject = rest.join("\t").trim();
    const match = SCOPE_PATTERN.exec(subject);

    if (match === null) {
      continue;
    }

    const scope = (match[1] ?? "unscoped").trim().toLowerCase();

    entries.push({ sha, date, scope, subject });
  }

  return entries;
}

/** Groups fix commits by scope and flags repeat causes (`count >= 2`). */
export function groupCorrections(
  entries: readonly FixCommitEntry[],
): RepeatCauseGroup[] {
  const byScope = new Map<string, FixCommitEntry[]>();

  for (const entry of entries) {
    const list = byScope.get(entry.scope) ?? [];

    list.push(entry);
    byScope.set(entry.scope, list);
  }

  return [...byScope.entries()]
    .map(([scope, commits]) => ({
      scope,
      count: commits.length,
      repeatCandidate: commits.length >= 2,
      commits,
    }))
    .toSorted((a, b) => b.count - a.count || a.scope.localeCompare(b.scope));
}

function recentFixLog(days: number): string {
  try {
    return execFileSync(
      "git",
      [
        "log",
        `--since=${String(days)} days ago`,
        "--no-merges",
        "--format=%h\t%cs\t%s",
      ],
      { cwd: ROOT, encoding: "utf-8", stdio: ["ignore", "pipe", "pipe"] },
    );
  } catch {
    return "";
  }
}

function formatReport(report: CorrectionsReport): string {
  const lines = [
    `Corrections report (last ${String(report.days)} days)`,
    `Total fix commits: ${String(report.totalFixes)}`,
    `Repeat-cause scopes (>= 2 fixes): ${String(report.repeatCandidates.length)}`,
  ];

  if (report.groups.length === 0) {
    lines.push("  (no fix commits in window)");
  } else {
    for (const group of report.groups) {
      const tag = group.repeatCandidate ? " [repeat guardrail candidate]" : "";

      lines.push(`  - ${group.scope}: ${String(group.count)}${tag}`);

      for (const commit of group.commits.slice(0, 5)) {
        lines.push(`      ${commit.sha} ${commit.date} ${commit.subject}`);
      }
    }
  }

  lines.push(
    "Current suppressions:",
    `  oxlint-disable: ${String(report.suppressions.oxlintDisable)} (unexplained: ${String(report.suppressions.unexplainedDisable)})`,
    `  @ts-expect-error: ${String(report.suppressions.tsExpectError)} (unexplained: ${String(report.suppressions.unexplainedTsExpectError)})`,
    `  @ts-ignore: ${String(report.suppressions.tsIgnore)}, @ts-nocheck: ${String(report.suppressions.tsNocheck)}, double casts: ${String(report.suppressions.asUnknownAs)}`,
  );

  return lines.join("\n");
}

function main(): void {
  const args = argv.slice(2);
  const daysIdx = args.indexOf("--days");

  const rawDays =
    daysIdx !== -1 && args[daysIdx + 1] !== undefined
      ? Number(args[daysIdx + 1])
      : 7;

  const days =
    Number.isFinite(rawDays) && rawDays > 0 ? Math.floor(rawDays) : 7;

  const json = args.includes("--json");

  const entries = parseFixLog(recentFixLog(days));
  const groups = groupCorrections(entries);
  const { scan } = scanRepository();

  const report: CorrectionsReport = {
    days,
    totalFixes: entries.length,
    repeatCandidates: groups.filter((group) => group.repeatCandidate),
    groups,
    suppressions: scan.counts,
  };

  console.log(json ? JSON.stringify(report, null, 2) : formatReport(report));
}

if (import.meta.main) {
  main();
}
