// Verifies that branches with `fix:` commits include a regression test or
// doctor SQL fixture so corrections become permanent checks.
// Run with `node scripts/check-correction-tests.ts [--base origin/main]`.
import { execFileSync } from "node:child_process";
import { join } from "node:path";
import { argv, exit } from "node:process";

const ROOT = join(import.meta.dirname, "..");

const FIX_SUBJECT = /^fix(?:\([^)]+\))?!?:\s/;

const TEST_OR_FIXTURE =
  /(?:\.test(?:-d)?\.ts$|\.test\.sql$|^tests\/|^supabase\/tests\/|\/tests\/cli\/doctor\/fixtures\/)/;

/** Returns subjects that match Conventional Commit `fix:` or `fix(<scope>):`. */
export function filterFixSubjects(subjects: readonly string[]): string[] {
  return subjects.filter((subject) => FIX_SUBJECT.test(subject.trim()));
}

/**
 * True when at least one changed path is a unit, type, SQL or doctor fixture
 * test.
 */
export function hasTestOrFixtureChange(files: readonly string[]): boolean {
  return files.some((file) => TEST_OR_FIXTURE.test(file.replaceAll("\\", "/")));
}

export interface CorrectionCheckResult {
  readonly ok: boolean;
  readonly fixCommits: readonly string[];
  readonly hasTests: boolean;
  readonly message: string;
}

/**
 * Evaluates whether a set of commit subjects and changed paths satisfies the
 * correction-to-test rule.
 */
export function checkCorrectionTests(
  subjects: readonly string[],
  files: readonly string[],
): CorrectionCheckResult {
  const fixCommits = filterFixSubjects(subjects);

  if (fixCommits.length === 0) {
    return {
      ok: true,
      fixCommits: [],
      hasTests: hasTestOrFixtureChange(files),
      message: "No fix commits in range; correction-test check passed.",
    };
  }

  const hasTests = hasTestOrFixtureChange(files);

  if (hasTests) {
    return {
      ok: true,
      fixCommits,
      hasTests: true,
      message: `Found ${String(fixCommits.length)} fix commit(s) backed by test or fixture changes.`,
    };
  }

  return {
    ok: false,
    fixCommits,
    hasTests: false,
    message: `Found ${String(fixCommits.length)} fix commit(s) without a test or doctor fixture change:\n${fixCommits.map((subject) => `  - ${subject}`).join("\n")}\nAdd a regression test or a positive/negative fixture pair.`,
  };
}

function gitLines(args: readonly string[]): string[] {
  try {
    const out = execFileSync("git", args, {
      cwd: ROOT,
      encoding: "utf-8",
      stdio: ["ignore", "pipe", "pipe"],
    });

    return out
      .split("\n")
      .map((line) => line.trim())
      .filter((line) => line !== "");
  } catch {
    return [];
  }
}

function main(): void {
  const args = argv.slice(2);
  const baseIdx = args.indexOf("--base");

  const base =
    baseIdx !== -1 && args[baseIdx + 1] !== undefined
      ? args[baseIdx + 1]!
      : "origin/main";

  const subjects = gitLines(["log", `${base}..HEAD`, "--format=%s"]);
  const committed = gitLines(["diff", "--name-only", `${base}...HEAD`]);

  const working = gitLines([
    "status",
    "--porcelain=v1",
    "--untracked-files=all",
  ]).map((line) => line.slice(3).trim());

  const files = [...new Set([...committed, ...working])];
  const result = checkCorrectionTests(subjects, files);

  if (!result.ok) {
    console.error(result.message);
    exit(1);
  }

  console.log(result.message);
}

if (import.meta.main) {
  main();
}
