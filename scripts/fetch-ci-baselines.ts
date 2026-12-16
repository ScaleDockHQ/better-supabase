// `pnpm regen next-build`: copies the baseline files that CI measured on this commit into the
// working tree. Build sizes differ between machines (a CI build runs a few hundred raw bytes
// away from a local one), so these files take CI's numbers and never a local guess.
//
//   node scripts/fetch-ci-baselines.ts <artifact> [--run <id>]
//
// The `next build` job of verify.yml uploads the artifact on every run, passing or failing.
// The files land in the folder named by CI_ARTIFACTS, and a summary of what moved against the
// committed files goes to stdout so the commit message can say what grew and why.
import { spawnSync } from "node:child_process";
import {
  copyFileSync,
  existsSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { argv, exit } from "node:process";
import * as v from "valibot";

const ROOT = join(import.meta.dirname, "..");

/**
 * The workflow that calls verify.yml, and so owns the run that holds the
 * artifact.
 */
export const WORKFLOW = "ci.yml";

/** Artifact name, and the committed folder its files belong in. */
export const CI_ARTIFACTS = {
  "next-build-baselines": "tests/next-build",
} as const satisfies Record<string, string>;

const folderOf = (name: string): string | undefined =>
  Object.entries(CI_ARTIFACTS).find(([key]) => key === name)?.[1];

export interface Run {
  readonly databaseId: number;
  readonly status: string;
  readonly conclusion: string;
  readonly createdAt: string;
}

export type Pick =
  | { readonly run: Run }
  | { readonly stop: string; readonly code: number };

/**
 * The newest finished run on `sha`, or the reason there is none and what to
 * run.
 */
export const pickRun = (runs: readonly Run[], sha: string): Pick => {
  const newest = runs.toSorted((a, b) =>
    b.createdAt.localeCompare(a.createdAt),
  );

  const done = newest.find((run) => run.status === "completed");

  if (done !== undefined) {
    return { run: done };
  }

  if (newest.length > 0) {
    return {
      stop: `CI is still running on ${sha.slice(0, 10)}. Run \`pnpm ci:wait\`, then \`pnpm regen next-build\` again.`,
      code: 3,
    };
  }

  return {
    stop: `CI has no run on ${sha.slice(0, 10)}. Commit and push the branch (the pull request run measures the numbers), run \`pnpm ci:wait\`, then \`pnpm regen next-build\` again. The numbers come from CI and cannot be measured here.`,
    code: 3,
  };
};

/** A parsed baseline file: numbers under a route or file name, then a size name. */
const BaselineFile = v.record(v.string(), v.record(v.string(), v.number()));

export type Baseline = v.InferOutput<typeof BaselineFile>;

/**
 * One line per number that moved, appeared or vanished between two baseline
 * files.
 */
export const movedNumbers = (before: Baseline, after: Baseline): string[] =>
  [...new Set([...Object.keys(before), ...Object.keys(after)])].flatMap(
    (route) => {
      const was = before[route];
      const now = after[route];

      if (was === undefined) {
        return [`${route}: new`];
      }

      if (now === undefined) {
        return [`${route}: removed`];
      }

      return Object.keys(now).flatMap((size) =>
        was[size] === now[size]
          ? []
          : [
              `${route} ${size}: ${was[size] ?? "none"} to ${now[size] ?? "none"}`,
            ],
      );
    },
  );

const gh = (args: readonly string[]) => {
  const result = spawnSync("gh", args, { encoding: "utf-8" });

  return {
    ok: result.status === 0,
    out: `${result.stdout}${result.stderr}`.trim(),
  };
};

const fail = (message: string, code = 1): never => {
  console.error(`fetch-ci-baselines: ${message}`);
  exit(code);
};

const main = (): void => {
  const [artifact, ...rest] = argv.slice(2);
  const folder = artifact === undefined ? undefined : folderOf(artifact);

  if (artifact === undefined || folder === undefined) {
    return fail(`name an artifact: ${Object.keys(CI_ARTIFACTS).join(", ")}`, 2);
  }

  const runFlag = rest.indexOf("--run");
  let runId = runFlag === -1 ? undefined : rest[runFlag + 1];

  const sha = spawnSync("git", ["rev-parse", "HEAD"], {
    cwd: ROOT,
    encoding: "utf-8",
  }).stdout.trim();

  if (runId === undefined) {
    const listed = gh([
      "run",
      "list",
      "--workflow",
      WORKFLOW,
      "--commit",
      sha,
      "--json",
      "databaseId,status,conclusion,createdAt",
    ]);

    if (!listed.ok) {
      return fail(
        `\`gh run list\` failed: ${listed.out}. Log in with \`gh auth login\` and run \`pnpm regen next-build\` again.`,
      );
    }

    // SAFETY: `gh run list --json databaseId,status,conclusion,createdAt` prints these fields.
    const picked = pickRun(JSON.parse(listed.out || "[]") as Run[], sha);

    if ("stop" in picked) {
      return fail(picked.stop, picked.code);
    }

    runId = String(picked.run.databaseId);
  }

  const scratch = mkdtempSync(join(tmpdir(), "ci-baselines-"));

  try {
    const downloaded = gh([
      "run",
      "download",
      runId,
      "--name",
      artifact,
      "--dir",
      scratch,
    ]);

    if (!downloaded.ok) {
      return fail(
        `run ${runId} has no artifact ${artifact} (${downloaded.out}). The \`next build\` job uploads it after its tests, so it is missing when that job was skipped or did not build, and after 14 days. Push a commit that touches the example or the library and run \`pnpm ci:wait\`, or pass \`--run <id>\` of a run that has it.`,
      );
    }

    const files = readdirSync(scratch).filter((name) => name.endsWith(".json"));

    if (files.length === 0) {
      return fail(`artifact ${artifact} of run ${runId} holds no JSON file`);
    }

    for (const name of files) {
      const destination = join(ROOT, folder, name);

      // A name from the artifact never leaves the folder: only files already committed there.
      if (!existsSync(destination)) {
        return fail(`${name} is not a committed file of ${folder}`);
      }

      const read = (file: string): Baseline =>
        v.parse(BaselineFile, JSON.parse(readFileSync(file, "utf-8")));

      const moved = movedNumbers(read(destination), read(join(scratch, name)));

      copyFileSync(join(scratch, name), destination);
      console.log(
        `fetch-ci-baselines: ${folder}/${name}: ${moved.length} numbers moved (CI run ${runId})`,
      );

      for (const line of moved.slice(0, 5)) {
        console.log(`  ${line}`);
      }

      if (moved.length > 5) {
        console.log(
          `  and ${moved.length - 5} more: see \`git diff ${folder}/${name}\``,
        );
      }
    }

    console.log(
      "fetch-ci-baselines: review `git diff`, then commit with the cause of each raise in the message.",
    );
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
};

if (import.meta.main) {
  main();
}
