/** What one pgTAP file printed, read the way `pg_prove` reads it. */
export interface TapSummary {
  /** The `1..n` line, or `undefined` when the file printed none. */
  readonly planned: number | undefined;
  /** `1..0 # SKIP`: the whole file is skipped. */
  readonly skipped: boolean;
  readonly passed: number;
  /** `not ok` lines without a TODO directive. */
  readonly failed: readonly string[];
  /** `not ok ... # TODO` lines, which do not fail the file. */
  readonly todo: number;
}

const PLAN = /^1\.\.(\d+)(?:\s*#\s*(\w+).*)?$/u;
const RESULT = /^(not )?ok\b(.*)$/u;
const TODO = /#\s*TODO\b/iu;

/** Parses the TAP lines psql printed for one file. */
export function parseTap(output: string): TapSummary {
  let planned: number | undefined;
  let skipped = false;
  let passed = 0;
  let todo = 0;
  const failed: string[] = [];

  for (const raw of output.split("\n")) {
    const line = raw.trim();
    const plan = PLAN.exec(line);

    if (plan !== null) {
      planned = Number(plan[1]);
      skipped = planned === 0 && plan[2]?.toUpperCase() === "SKIP";
      continue;
    }

    const result = RESULT.exec(line);

    if (result === null) {
      continue;
    }

    if (result[1] === undefined) {
      passed += 1;
    } else if (TODO.test(line)) {
      todo += 1;
    } else {
      failed.push(line);
    }
  }

  return { planned, skipped, passed, failed, todo };
}

/** Why a file failed, or `undefined` when it passed. */
export function tapProblem(summary: TapSummary): string | undefined {
  if (summary.failed.length > 0) {
    return `${String(summary.failed.length)} test(s) failed: ${summary.failed.slice(0, 3).join("; ")}`;
  }

  if (summary.skipped) {
    return undefined;
  }

  const ran = summary.passed + summary.todo;

  if (summary.planned === undefined) {
    return ran === 0 ? "printed no tests" : "printed no plan";
  }

  return summary.planned === ran
    ? undefined
    : `planned ${String(summary.planned)} test(s) and ran ${String(ran)}`;
}
