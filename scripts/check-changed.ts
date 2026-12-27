// Narrow check for the files you changed: format, lint, typecheck and the tests that cover them.
// `pnpm verify` runs everything in CI; this finishes in seconds on a leaf file.
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  writeFileSync,
} from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { argv, cwd, exit } from "node:process";

import {
  ARTIFACTS,
  commandLine,
  HOOK_BUDGET_SECONDS,
  isInputOf,
  isOutputOf,
} from "./artifact-registry.ts";
import { blocksTouchedBy, readBlockMap } from "./block-map-data.ts";
import { select } from "./select-tests.ts";

/**
 * A selection this large is CI's job; locally the narrow mirror and related
 * tests run instead.
 */
export const LOCAL_SELECTION_CAP = 25;

/** `vitest related` is only worth running for a file this few modules import. */
export const RELATED_IMPORTER_CAP = 3;

const SOURCE = /\.(?:ts|tsx|mts|cts|js|jsx|mjs|cjs)$/;

const INTEGRATION_TEST = /\.integration\.test\.(?:ts|tsx)$/;
const MIGRATION = /^supabase\/migrations\/[^/]+\.sql$/;

const FORMATTED =
  /\.(?:ts|tsx|mts|cts|js|jsx|mjs|cjs|json|jsonc|md|mdx|css|yml|yaml)$/;

/**
 * Files a generator writes in its own format; the hook neither formats nor
 * lints them.
 */
export const GENERATED: RegExp =
  /(?:\.generated\.|\/generated\.|database\.types\.ts$|snapshot\.json$|[/.]contract\.(?:json|objects\.json|js|d\.ts)$)/;

const repoRoot = (() => {
  let dir = cwd();

  while (!existsSync(join(dir, "pnpm-workspace.yaml"))) {
    const parent = dirname(dir);

    if (parent === dir) {
      return cwd();
    }

    dir = parent;
  }

  return dir;
})();

const lines = (command: string, args: string[]): string[] => {
  const result = spawnSync(command, args, { cwd: repoRoot, encoding: "utf-8" });

  if (result.error !== undefined) {
    console.error(
      command === "rg"
        ? "ripgrep (rg) is required: brew install ripgrep"
        : `${command} could not run: ${String(result.error)}`,
    );
    exit(1);
  }

  return result.stdout.split("\n").filter((line) => line.length > 0);
};

/** Files changed against `origin/main`, plus uncommitted and untracked ones. */
export const changedFiles = (): string[] => {
  const base = "origin/main";

  const files = new Set([
    ...lines("git", [
      "diff",
      "--name-only",
      "--diff-filter=d",
      `${base}...HEAD`,
    ]),
    ...lines("git", ["diff", "--name-only", "--diff-filter=d", "HEAD"]),
    ...lines("git", ["ls-files", "--others", "--exclude-standard"]),
  ]);

  return [...files].filter((file) => existsSync(join(repoRoot, file)));
};

/**
 * The nearest folder with a package.json, relative to the repo root ("" for the
 * root).
 */
export const workspaceOf = (file: string): string => {
  let dir = dirname(file);

  while (dir !== "." && dir !== "/") {
    if (existsSync(join(repoRoot, dir, "package.json"))) {
      return dir;
    }

    dir = dirname(dir);
  }

  return "";
};

/** The unit test that mirrors a source path, when it exists. */
export const mirrorTest = (file: string): string | undefined => {
  const match = /^(.*?)\/src\/(.+)\.(?:ts|tsx)$/.exec(file);

  if (match === null) {
    return undefined;
  }

  const candidate = `${match[1]}/tests/${match[2]}.test.ts`;

  return existsSync(join(repoRoot, candidate)) ? candidate : undefined;
};

const directImporters = (workspace: string, file: string): string[] => {
  const name = file
    .slice(file.lastIndexOf("/") + 1)
    .replace(/\.(?:ts|tsx)$/, "");

  return lines("rg", [
    "--files-with-matches",
    "--glob",
    "*.{ts,tsx}",
    `from ["'][^"']*/${name}(?:\\.[jt]sx?)?["']`,
    join(workspace, "src"),
  ]);
};

/**
 * Source files that import `file` directly or through other source files. It
 * stops counting past the cap: a file two hops from `render.ts` has two direct
 * importers, but `vitest related` would run most of the suite for it.
 */
export const importerCount = (workspace: string, file: string): number => {
  const seen = new Set<string>([file]);
  const pending = [file];

  while (pending.length > 0 && seen.size <= RELATED_IMPORTER_CAP + 1) {
    const current = pending.shift();

    if (current === undefined) {
      break;
    }

    for (const importer of directImporters(workspace, current)) {
      if (!seen.has(importer)) {
        seen.add(importer);
        pending.push(importer);
      }
    }
  }

  return seen.size - 1;
};

interface Step {
  readonly name: string;
  readonly command: string;
  readonly args: string[];
  readonly cwd: string;
  readonly env?: Readonly<Record<string, string>>;
  /** Printed when the step fails: what to run to fix it. */
  readonly hint?: string;
}

const run = (step: Step): boolean => {
  const started = Date.now();

  const result = spawnSync(step.command, step.args, {
    cwd: step.cwd,
    encoding: "utf-8",
    env: { ...process.env, ...step.env, FORCE_COLOR: "0" },
  });

  const seconds = ((Date.now() - started) / 1000).toFixed(1);

  if (result.status === 0) {
    console.log(`ok   ${step.name} (${seconds} s)`);

    return true;
  }

  console.log(`FAIL ${step.name} (${seconds} s)`);
  console.log(
    (result.stdout + result.stderr).trim().split("\n").slice(-40).join("\n"),
  );

  if (step.hint !== undefined) {
    console.log(step.hint);
  }

  return false;
};

const hasScript = (workspace: string, script: string): boolean => {
  // SAFETY: the file is a package.json; only `scripts` is read.
  const manifest = JSON.parse(
    readFileSync(join(repoRoot, workspace, "package.json"), "utf-8"),
  ) as { scripts?: Record<string, string> };

  return manifest.scripts?.[script] !== undefined;
};

const IMPORT = /(?:from|import\()\s*["'](\.[^"']+)["']/g;

/** The files under `tests/` that the workspace's Vitest setup files reach. */
export const setupHelpers = (workspace: string): ReadonlySet<string> => {
  const tests = join(repoRoot, workspace, "tests");
  const setup = join(tests, "setup");

  const pending = existsSync(setup)
    ? readdirSync(setup).map((file) => join(setup, file))
    : [];

  const seen = new Set(pending);

  for (const file of pending) {
    for (const [, specifier = ""] of readFileSync(file, "utf-8").matchAll(
      IMPORT,
    )) {
      const target = join(dirname(file), specifier);

      if (
        target.startsWith(`${tests}/`) &&
        !seen.has(target) &&
        existsSync(target)
      ) {
        seen.add(target);
        pending.push(target);
      }
    }
  }

  return new Set([...seen].map((file) => relative(repoRoot, file)));
};

/**
 * `vitest related` reruns every test for a Vitest config, a file the config
 * imports or a file its setup files import; CI runs those.
 */
const inVitestConfig = (workspace: string, file: string): boolean => {
  const config = join(repoRoot, workspace, "vitest.config.ts");
  const path = relative(workspace, file);

  return (
    path === "vitest.config.ts" ||
    setupHelpers(workspace).has(file) ||
    (existsSync(config) &&
      readFileSync(config, "utf-8").includes(`"./${path}"`))
  );
};

const describeNeeds = (needs: readonly string[]): string =>
  needs
    .map((need) =>
      need === "ci" ? "numbers from the CI machine" : `the local ${need}`,
    )
    .join(" and ");

/**
 * The checks of the generated files a change reaches
 * (scripts/artifact-registry.ts). A changed output always runs its check, so a
 * hand edit fails here; a changed input runs it when it fits
 * `HOOK_BUDGET_SECONDS`. Every entry it leaves to CI gets one note.
 */
/**
 * Brings `dist` up to date for a check that reads it; a cache hit when nothing
 * changed.
 */
const BUILD_STEP: Step = {
  name: "build better-supabase",
  command: join(repoRoot, "node_modules/.bin/turbo"),
  args: [
    "run",
    "build",
    "--filter=better-supabase",
    "--output-logs=errors-only",
  ],
  cwd: repoRoot,
};

/**
 * The artifact checks `pnpm check` runs, and the lines for those it leaves to
 * CI.
 */
export interface ArtifactPlan {
  readonly steps: Step[];
  readonly notes: string[];
}

export const artifactSteps = (files: readonly string[]): ArtifactPlan => {
  const steps: Step[] = [];
  const notes: string[] = [];

  for (const artifact of ARTIFACTS) {
    const output = files.some((file) => isOutputOf(artifact, file));
    const input = files.some((file) => isInputOf(artifact, file));
    const regen = `pnpm regen ${artifact.name}`;

    if (!output && !input) {
      continue;
    }

    const blocked = artifact.needs.filter((need) => need !== "build");

    if (blocked.length > 0) {
      if (output || artifact.kind === "generated") {
        notes.push(
          `${artifact.name}: ${output ? "a generated file" : "an input"} changed, and its check needs ${describeNeeds(blocked)}, so CI runs it. \`${regen}\` rewrites it.`,
        );
      }

      continue;
    }

    const seconds = artifact.checkSeconds;

    if (!output && (seconds === undefined || seconds > HOOK_BUDGET_SECONDS)) {
      if (artifact.kind === "generated") {
        notes.push(
          `${artifact.name}: an input changed; its check takes ${seconds === undefined ? "longer than the hook allows" : `about ${String(seconds)} s`}, so CI runs it. Run \`${regen}\` when the change can move it.`,
        );
      }

      continue;
    }

    const [command, ...args] = artifact.check.run;

    if (
      artifact.needs.includes("build") &&
      !steps.some((step) => step.name === BUILD_STEP.name)
    ) {
      steps.push(BUILD_STEP);
    }

    steps.push({
      name: `fresh ${artifact.name}`,
      command,
      args,
      cwd: join(repoRoot, artifact.check.cwd ?? "."),
      env: artifact.check.env ?? {},
      hint: `${artifact.name} is stale or was edited by hand (${commandLine(artifact.check)} failed). Run \`${regen}\` and commit what it writes.`,
    });
  }

  if (
    files.some((file) => file.startsWith("supabase/migrations/")) &&
    existsSync(join(repoRoot, "scripts/check-migration-order.ts"))
  ) {
    steps.push({
      name: "migration order",
      command: "node",
      args: ["scripts/check-migration-order.ts"],
      cwd: repoRoot,
      hint: "Rename the new migration so its version sorts after the newest one on origin/main.",
    });
  }

  return { steps, notes };
};

export const planSteps = (files: string[]): Step[] => {
  const steps: Step[] = [];

  const bin = (name: string): string =>
    join(repoRoot, "node_modules/.bin", name);

  const formatted = files.filter(
    (file) => FORMATTED.test(file) && !GENERATED.test(file),
  );

  if (formatted.length > 0) {
    steps.push({
      name: `format ${formatted.length} files`,
      command: bin("oxfmt"),
      args: ["--check", "--no-error-on-unmatched-pattern", ...formatted],
      cwd: repoRoot,
    });
  }

  // The migrations the branch adds or edits, linted as the database workflow
  // lints them (squawk with .squawk.toml), so a lint finding fails here first.
  const migrations = files.filter((file) => MIGRATION.test(file));

  if (migrations.length > 0) {
    steps.push({
      name: `squawk ${migrations.length} migrations`,
      command: bin("squawk"),
      args: migrations,
      cwd: repoRoot,
      hint: "Fix the migration, or regenerate it from supabase/schemas. .squawk.toml lists the rules the Supabase CLI makes moot; an ignore comment in the migration needs the reason.",
    });
  }

  const byWorkspace = new Map<string, string[]>();

  for (const file of files.filter(
    (entry) => SOURCE.test(entry) && !GENERATED.test(entry),
  )) {
    const workspace = workspaceOf(file);
    byWorkspace.set(workspace, [...(byWorkspace.get(workspace) ?? []), file]);
  }

  for (const [workspace, workspaceFiles] of byWorkspace) {
    if (workspace === "") {
      steps.push(
        {
          name: "lint (root)",
          command: bin("oxlint"),
          args: [
            "-c",
            "oxlint.config.ts",
            "--no-error-on-unmatched-pattern",
            ...workspaceFiles,
          ],
          cwd: repoRoot,
        },
        {
          name: "typecheck (root tooling)",
          command: bin("tsc"),
          args: ["--noEmit", "-p", "tsconfig.json"],
          cwd: repoRoot,
        },
      );
      continue;
    }

    const inside = workspaceFiles.map((file) => relative(workspace, file));
    steps.push({
      name: `lint ${workspace}`,
      command: bin("oxlint"),
      args: ["--no-error-on-unmatched-pattern", ...inside],
      cwd: join(repoRoot, workspace),
    });

    if (hasScript(workspace, "typecheck")) {
      steps.push({
        name: `typecheck ${workspace}`,
        command: "pnpm",
        args: ["run", "typecheck"],
        cwd: join(repoRoot, workspace),
      });
    }
  }

  const tests = new Map<string, Set<string>>();

  for (const file of files) {
    const workspace = workspaceOf(file);

    if (workspace === "" || !hasScript(workspace, "test")) {
      continue;
    }

    const set = tests.get(workspace) ?? new Set<string>();

    if (INTEGRATION_TEST.test(file)) {
      // It needs the local stack; `pnpm test:integration` and CI run it.
    } else if (/\.test\.(?:ts|tsx)$/.test(file)) {
      set.add(relative(workspace, file));
    } else if (SOURCE.test(file)) {
      const mirror = mirrorTest(file);

      if (mirror !== undefined) {
        set.add(relative(workspace, mirror));
      }

      if (
        !inVitestConfig(workspace, file) &&
        importerCount(workspace, file) <= RELATED_IMPORTER_CAP
      ) {
        set.add(`related:${relative(workspace, file)}`);
      }
    }

    tests.set(workspace, set);
  }

  // The library's tests come from the selector CI uses, when it picks few enough to run here.
  const library = "packages/better-supabase";

  const selection =
    byWorkspace.has(library) || tests.has(library)
      ? select(files, repoRoot)
      : undefined;

  const picked = selection?.tests.length ?? 0;

  if (
    selection?.mode === "files" &&
    picked > 0 &&
    picked <= LOCAL_SELECTION_CAP
  ) {
    tests.set(library, new Set(selection.tests));
  } else if (picked > LOCAL_SELECTION_CAP) {
    console.log(
      `CI runs ${picked} library test files for this change; running the narrow set here.`,
    );
  }

  for (const [workspace, entries] of tests) {
    const direct = [...entries].filter(
      (entry) => !entry.startsWith("related:"),
    );

    const related = [...entries]
      .filter((entry) => entry.startsWith("related:"))
      .map((entry) => entry.slice("related:".length));

    const root = join(repoRoot, workspace);
    const vitest = join(repoRoot, "node_modules/.bin/vitest");

    // Workspaces without a `unit` project (next-config) run their one config.
    const configPath = join(root, "vitest.config.ts");

    const project =
      existsSync(configPath) &&
      /name:\s*["']unit["']/.test(readFileSync(configPath, "utf-8"))
        ? ["--project", "unit"]
        : [];

    if (direct.length > 0) {
      steps.push({
        name: `test ${workspace} (${direct.length} files)`,
        command: vitest,
        args: ["run", ...project, ...direct],
        cwd: root,
      });
    }

    if (related.length > 0) {
      steps.push({
        name: `test ${workspace} (related to ${related.length} files)`,
        command: vitest,
        args: ["related", "--run", ...project, ...related],
        cwd: root,
      });
    }
  }

  return steps;
};

/**
 * The same changed files with the same contents pass once: pre-commit checks
 * what pre-push would.
 */
const fingerprint = (files: string[]): string => {
  const hash = createHash("sha1");

  for (const file of files.toSorted()) {
    hash.update(`${file}\0`);
    hash.update(readFileSync(join(repoRoot, file)));
  }

  return hash.digest("hex");
};

const PASSED = join(repoRoot, "node_modules/.cache/check-changed-passed");

/** One line naming `pnpm block:prove` when the change reaches a block. */
const blockProofNote = (files: readonly string[]): string | undefined => {
  try {
    const map = readBlockMap(repoRoot);

    const names =
      map === undefined
        ? []
        : blocksTouchedBy(map, files).entries.map((entry) => entry.name);

    if (names.length === 0) {
      return undefined;
    }

    const shown =
      names.length > 4
        ? `${names.slice(0, 4).join(", ")} and ${String(names.length - 4)} more`
        : names.join(", ");

    return `this change reaches the ${shown} block${names.length === 1 ? "" : "s"}; \`pnpm block:prove --changed\` runs the unit, golden, pgTAP and integration tests of each.`;
  } catch {
    return undefined;
  }
};

const main = (): void => {
  const given = argv
    .slice(2)
    .filter((arg) => arg !== "--force")
    .map((file) => relative(repoRoot, resolve(file)));

  const files = given.length > 0 ? given : changedFiles();

  if (files.length === 0) {
    console.log("No changed files.");

    return;
  }

  const stamp = fingerprint(files);

  if (
    !argv.includes("--force") &&
    existsSync(PASSED) &&
    readFileSync(PASSED, "utf-8") === stamp
  ) {
    console.log(
      "These files already passed the check. Pass --force to run it again.",
    );

    return;
  }

  const artifacts = artifactSteps(files);

  for (const note of artifacts.notes) {
    console.log(`note ${note}`);
  }

  const proof = blockProofNote(files);

  if (proof !== undefined) {
    console.log(`note ${proof}`);
  }

  const steps = [...planSteps(files), ...artifacts.steps];

  // Apps and tests resolve `better-supabase` through its built `dist`, so a
  // fresh checkout builds it once (a Turbo cache hit afterwards).
  const needsLibrary = steps.some(
    (step) =>
      step.cwd !== repoRoot && !step.cwd.endsWith("packages/better-supabase"),
  );

  if (
    needsLibrary &&
    !existsSync(join(repoRoot, "packages/better-supabase/dist"))
  ) {
    steps.unshift({
      name: "build better-supabase (first run)",
      command: join(repoRoot, "node_modules/.bin/turbo"),
      args: ["run", "build", "--filter=better-supabase"],
      cwd: repoRoot,
    });
  }

  const failed = steps.filter((step) => !run(step));

  if (failed.length > 0) {
    console.log(
      `\n${failed.length} step(s) failed. CI runs the rest (pnpm verify).`,
    );
    exit(1);
  }

  mkdirSync(dirname(PASSED), { recursive: true });
  writeFileSync(PASSED, stamp);
};

if (
  process.argv[1] !== undefined &&
  resolve(process.argv[1]) === resolve(import.meta.filename)
) {
  main();
}
