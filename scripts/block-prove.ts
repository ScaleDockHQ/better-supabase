// `pnpm block:prove <block>...`: runs what proves a block, in order: its unit
// tests, its golden SQL, then, on the running local stack, its pgTAP files and
// its integration tests. The block map (`pnpm regen block-map`) says which
// files those are.
//
//   pnpm block:prove outbox              one block (or several names)
//   pnpm block:prove --changed           every block your change reaches
//   pnpm block:prove --list              the names
//   --no-db                              skip the database steps and say so
//   --out <file>                         also write the summary as JSON
import { spawn } from "node:child_process";
import { mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { argv, exit } from "node:process";
import * as v from "valibot";

import type {
  BlockEntry,
  BlockMap,
  ProveReport,
  StepKind,
  StepResult,
} from "./block-map-data.ts";

import {
  BLOCK_MAP_PATH,
  blocksTouchedBy,
  findBlock,
  formatSummary,
  readBlockMap,
  repoPaths,
  staleFixtureEntries,
  ROOTS,
  STEP_KINDS,
} from "./block-map-data.ts";
import { changedFiles } from "./check-changed.ts";
import { databaseUp, stackEnv } from "./regen.ts";
import { hasExampleRows, LIBRARY_RESET } from "./seed-state.ts";

const ROOT = join(import.meta.dirname, "..");
const LIB = "packages/better-supabase";

const GOLDEN_TESTS = [
  "tests/sql/render-golden-1.test.ts",
  "tests/sql/render-golden-2.test.ts",
];

const escapeRegExp = (text: string): string =>
  text.replaceAll(/[.*+?^${}()|[\]\\]/g, String.raw`\$&`);

/** The `-t` filter that picks the golden tests of `modules` and no others. */
export const goldenFilter = (modules: readonly string[]): string =>
  `(^|[ >])(${modules.map(escapeRegExp).join("|")}) (renders|stamps|names) `;

const unique = (values: Iterable<string>): string[] =>
  [...new Set(values)].toSorted();

/** The files of one step for the chosen entries, relative to the repo root. */
export function stepFiles(
  entries: readonly BlockEntry[],
  kind: StepKind,
): string[] {
  return unique(entries.flatMap((entry) => repoPaths(entry, kind)));
}

interface Run {
  readonly status: number;
  readonly output: string;
  readonly seconds: number;
}

/** Runs a command, streaming its output, and keeps the output to parse. */
function run(
  command: string,
  args: readonly string[],
  cwd: string,
  env: Readonly<Record<string, string>> = {},
): Promise<Run> {
  const started = performance.now();

  return new Promise((done) => {
    const child = spawn(command, args, {
      cwd,
      env: { ...process.env, ...env },
      stdio: ["ignore", "pipe", "pipe"],
    });

    let output = "";

    const keep = (chunk: Buffer, stream: NodeJS.WriteStream): void => {
      output += chunk.toString();
      stream.write(chunk);
    };

    child.stdout.on("data", (chunk: Buffer) => {
      keep(chunk, process.stdout);
    });
    child.stderr.on("data", (chunk: Buffer) => {
      keep(chunk, process.stderr);
    });
    child.on("close", (status) => {
      done({
        status: status ?? 1,
        output,
        seconds: (performance.now() - started) / 1000,
      });
    });
  });
}

interface VitestCounts {
  readonly passed: number;
  readonly failed: number;
  readonly skipped: number;
}

const vitestReport = v.looseObject({
  numPassedTests: v.number(),
  numFailedTests: v.number(),
  numPendingTests: v.number(),
});

/** The counts in Vitest's JSON report, or undefined when it wrote none. */
export function vitestCounts(json: string): VitestCounts | undefined {
  try {
    const parsed = v.safeParse(vitestReport, JSON.parse(json));

    return parsed.success
      ? {
          passed: parsed.output.numPassedTests,
          failed: parsed.output.numFailedTests,
          skipped: parsed.output.numPendingTests,
        }
      : undefined;
  } catch {
    return undefined;
  }
}

/** The counts in `supabase test db` (pg_prove) output. */
export function tapCounts(output: string): VitestCounts {
  const tests = Number(/Tests=(\d+)/.exec(output)?.[1] ?? "0");

  const failed = [...output.matchAll(/Failed (\d+)\/\d+ subtests/g)].reduce(
    (sum, match) => sum + Number(match[1] ?? "0"),
    0,
  );

  return { passed: tests - failed, failed, skipped: 0 };
}

async function vitestStep(
  kind: StepKind,
  project: "unit" | "integration",
  tests: readonly string[],
  extra: readonly string[],
  files: number,
  env: Readonly<Record<string, string>> = {},
): Promise<StepResult> {
  const report = join(
    tmpdir(),
    `block-prove-${kind}-${String(process.pid)}.json`,
  );

  const args = [
    "exec",
    "vitest",
    "run",
    "--project",
    project,
    ...tests,
    ...extra,
    "--reporter=dot",
    "--reporter=json",
    `--outputFile.json=${report}`,
  ];

  console.log(`\nblock:prove ${kind}: pnpm ${args.join(" ")}`);
  const result = await run("pnpm", args, join(ROOT, LIB), env);
  let json = "";

  try {
    json = readFileSync(report, "utf-8");
    rmSync(report);
  } catch {
    json = "";
  }

  const read = vitestCounts(json) ?? { passed: 0, failed: 0, skipped: 0 };

  // The golden run filters the other modules' tests out; they are not skips.
  const counts = kind === "golden" ? { ...read, skipped: 0 } : read;

  const failed =
    result.status !== 0 || counts.failed > 0 || counts.passed === 0;

  return {
    kind,
    status: failed ? "failed" : "passed",
    files,
    ...counts,
    // A run that fails before any test (a syntax error, a missing file) counts one failure.
    failed: failed && counts.failed === 0 ? 1 : counts.failed,
    seconds: result.seconds,
    command: `(cd ${LIB} && pnpm ${args.slice(0, -2).join(" ")})`,
  };
}

async function pgtapStep(files: readonly string[]): Promise<StepResult> {
  const args = ["exec", "supabase", "test", "db", ...files];
  console.log(`\nblock:prove pgtap: pnpm ${args.join(" ")}`);
  const result = await run("pnpm", args, ROOT);
  const counts = tapCounts(result.output);
  const failed = result.status !== 0 || counts.failed > 0;

  return {
    kind: "pgtap",
    status: failed ? "failed" : "passed",
    files: files.length,
    ...counts,
    failed: failed && counts.failed === 0 ? 1 : counts.failed,
    seconds: result.seconds,
    command: `pnpm ${args.join(" ")}`,
  };
}

const notRun = (kind: StepKind, files: number, note: string): StepResult => ({
  kind,
  status: "not-run",
  files,
  passed: 0,
  failed: 0,
  skipped: 0,
  seconds: 0,
  command: null,
  note,
});

const none = (kind: StepKind): StepResult => ({
  kind,
  status: "none",
  files: 0,
  passed: 0,
  failed: 0,
  skipped: 0,
  seconds: 0,
  command: null,
});

const withNote = (step: StepResult, note: string | undefined): StepResult =>
  note === undefined ? step : { ...step, note };

async function prove(
  entries: readonly BlockEntry[],
  noDb: boolean,
): Promise<ProveReport> {
  const started = performance.now();

  const files = new Map(
    STEP_KINDS.map((kind) => [kind, stepFiles(entries, kind)]),
  );

  const count = (kind: StepKind): number => files.get(kind)?.length ?? 0;
  const needsDb = count("pgtap") + count("integration") > 0;
  const env = stackEnv();
  const up = needsDb && !noDb && (await databaseUp(env["SUPABASE_DB_URL"]));

  if (needsDb && !noDb && !up) {
    console.error(
      `block:prove: ${String(count("pgtap"))} pgTAP files and ${String(count("integration"))} integration test files prove these blocks on the local stack, which is not running. Start it with \`pnpm supabase:start\` and \`pnpm supabase:reset:library\`, then run this command again, or pass --no-db to prove only the unit and golden steps.`,
    );
    exit(2);
  }

  if (
    up &&
    count("pgtap") > 0 &&
    (await hasExampleRows(env["SUPABASE_DB_URL"] ?? ""))
  ) {
    console.error(`block:prove: ${LIBRARY_RESET}`);
    exit(2);
  }

  const stale = staleFixtureEntries(entries, changedFiles());

  const staleNote =
    stale.length === 0
      ? undefined
      : `proves the committed fixture SQL; the changed SQL of ${stale.join(", ")} is not installed until \`pnpm regen fixture-sql\` and a reset`;

  if (staleNote !== undefined && count("pgtap") > 0 && !noDb) {
    console.log(`block:prove: pgTAP ${staleNote}.`);
  }

  const steps: StepResult[] = [];
  const package_ = (path: string): string => path.slice(ROOTS.unit.length);

  for (const kind of STEP_KINDS) {
    const list = files.get(kind) ?? [];

    if (list.length === 0) {
      steps.push(none(kind));
      continue;
    }

    switch (kind) {
      case "unit": {
        steps.push(
          await vitestStep(kind, "unit", list.map(package_), [], list.length),
        );
        break;
      }

      case "golden": {
        const modules = unique(
          entries.flatMap((entry) =>
            entry.golden.map((file) =>
              file
                .replace(/^tests\/sql\/__golden__\//, "")
                .replace(/\.sql$/, ""),
            ),
          ),
        );

        steps.push(
          await vitestStep(
            kind,
            "unit",
            GOLDEN_TESTS,
            ["-t", goldenFilter(modules)],
            list.length,
          ),
        );
        break;
      }

      case "pgtap": {
        steps.push(
          noDb
            ? notRun(kind, list.length, "--no-db was passed")
            : withNote(await pgtapStep(list), staleNote),
        );
        break;
      }

      case "integration": {
        steps.push(
          noDb
            ? notRun(kind, list.length, "--no-db was passed")
            : await vitestStep(
                kind,
                "integration",
                list.map(package_),
                [],
                list.length,
                env,
              ),
        );
        break;
      }

      default: {
        const exhaustive: never = kind;
        throw new Error(`block:prove: unknown step ${String(exhaustive)}`);
      }
    }
  }

  return {
    blocks: entries.map((entry) => entry.name),
    ok: steps.every((step) => step.status !== "failed"),
    seconds: (performance.now() - started) / 1000,
    steps,
  };
}

function chosen(map: BlockMap, args: readonly string[]): BlockEntry[] {
  if (args.includes("--changed")) {
    const selection = blocksTouchedBy(map, changedFiles());

    if (selection.shared.length > 0) {
      console.log(
        `block:prove: ${String(selection.shared.length)} changed block files belong to no single block (shared code, such as ${selection.shared[0] ?? ""}); CI runs the full suites for them.`,
      );
    }

    if (selection.entries.length === 0) {
      console.log("block:prove: no block's files changed against origin/main.");
      exit(0);
    }

    return [...selection.entries];
  }

  const names = args.filter((arg, index) => {
    const previous = args[index - 1];

    return !arg.startsWith("--") && previous !== "--out";
  });

  if (names.length === 0) {
    console.error(
      "block:prove: name a block (`pnpm block:prove outbox`), or pass --changed or --list.",
    );
    exit(1);
  }

  return names.map((name) => {
    const lookup = findBlock(map, name);

    if (!lookup.found) {
      const near =
        lookup.closest.length > 0
          ? ` Closest: ${lookup.closest.join(", ")}.`
          : "";

      console.error(
        `block:prove: no block or SQL module is named "${name}".${near} \`pnpm block:prove --list\` prints every name.`,
      );
      exit(1);
    }

    return lookup.entry;
  });
}

async function main(): Promise<void> {
  const args = argv.slice(2);
  const map = readBlockMap(ROOT);

  if (map === undefined) {
    console.error(
      `block:prove: ${BLOCK_MAP_PATH} is missing; run \`pnpm regen block-map\`.`,
    );
    exit(1);
  }

  if (args.includes("--list")) {
    console.log(map.blocks.map((entry) => entry.name).join("\n"));

    return;
  }

  const entries = chosen(map, args);
  const report = await prove(entries, args.includes("--no-db"));
  const summary = formatSummary(report);

  console.log(`\n${summary}`);

  const outIndex = args.indexOf("--out");
  const out = outIndex === -1 ? undefined : args[outIndex + 1];

  if (out !== undefined) {
    const file = resolve(out);
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(file, `${JSON.stringify(report, null, 2)}\n`);
    console.log(`block:prove: wrote ${out}`);
  }

  if (!report.ok) {
    exit(1);
  }
}

if (import.meta.main) {
  await main();
}
