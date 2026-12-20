import { existsSync, readdirSync, rmSync } from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, join } from "node:path";

import type { CliEnv } from "./env.ts";
import type { RunProcess } from "./exec.ts";
import type { SharedMemoryUsage } from "./shm.ts";

import { CliError } from "./core/errors.ts";
import { PROCESS_ENV } from "./env.ts";
import { runProcess, supabaseCli } from "./exec.ts";

/** One stack from `supabase stack list`, as the Supabase CLI persists it. */
export interface ManagedStack {
  readonly id: string;
  readonly projectRoot: string;
  readonly name: string;
  /** `refs/heads/<branch>`, or `detached`. */
  readonly branch: string;
  readonly runtime: string;
  /** The stack's supervisor answers (`owner: reachable`). */
  readonly running: boolean;
}

export interface StackReport extends ManagedStack {
  readonly worktreeExists: boolean;
  /** Undefined for a detached checkout or when git can't tell. */
  readonly branchExists: boolean | undefined;
  /** This checkout's stack. */
  readonly current: boolean;
  /**
   * The stack belongs to this repository: its root is one of the repository's
   * worktrees, a folder inside the main worktree, or a sibling folder named
   * after it (`<repo>-<name>`, where `git worktree add` usually puts them).
   */
  readonly ownProject: boolean;
  /** System V segments its postmaster holds. */
  readonly segments: number;
}

export type PruneReason = "worktree-missing" | "branch-deleted" | "idle";

export interface PruneAction {
  readonly stack: StackReport;
  readonly action: "destroy" | "stop";
  readonly reason: PruneReason;
}

export interface PrunePlan {
  readonly actions: readonly PruneAction[];
  /** Stacks of other repositories it would destroy with `allProjects`. */
  readonly otherProjects: readonly StackReport[];
}

function textField(record: Record<string, unknown>, key: string): string {
  const value = record[key];

  return typeof value === "string" ? value : "";
}

/** Parses `supabase stack list --output-format json`. */
export function parseStackList(stdout: string): readonly ManagedStack[] {
  const start = stdout.indexOf("{");

  const parsed: unknown =
    start === -1 ? undefined : JSON.parse(stdout.slice(start));

  if (
    typeof parsed !== "object" ||
    parsed === null ||
    !("stacks" in parsed) ||
    !Array.isArray(parsed.stacks)
  ) {
    throw new CliError(
      "supabase_cli_failed",
      "supabase stack list printed no stacks array.",
    );
  }

  return parsed.stacks.flatMap((entry: unknown): ManagedStack[] => {
    if (typeof entry !== "object" || entry === null) {
      return [];
    }

    const record = { ...entry };
    const id = textField(record, "id");

    return id === ""
      ? []
      : [
          {
            id,
            projectRoot: textField(record, "project_root"),
            name: textField(record, "name"),
            branch: textField(record, "branch_context"),
            runtime: textField(record, "runtime"),
            running: textField(record, "owner") === "reachable",
          },
        ];
  });
}

export async function listStacks(
  root: string,
  env: CliEnv,
): Promise<readonly ManagedStack[]> {
  const result = await supabaseCli(
    ["stack", "list", "--output-format", "json"],
    root,
    env,
  );

  if (result.code !== 0) {
    throw new CliError(
      "supabase_cli_failed",
      `supabase stack list failed: ${(result.stderr || result.stdout).trim()}`,
    );
  }

  return parseStackList(result.stdout);
}

async function git(
  args: readonly string[],
  cwd: string,
  env: CliEnv,
  run: RunProcess,
): Promise<{ readonly code: number; readonly stdout: string }> {
  const result = await run("git", args, cwd, env);

  return { code: result.code, stdout: result.stdout.trim() };
}

export interface ReportOptions {
  readonly root: string;
  readonly env: CliEnv;
  readonly memory?: SharedMemoryUsage;
  readonly run?: RunProcess;
  readonly exists?: (path: string) => boolean;
}

/**
 * Adds what `stack ls` shows to each stack: worktree, branch, segments,
 * current.
 */
export async function reportStacks(
  stacks: readonly ManagedStack[],
  options: ReportOptions,
): Promise<readonly StackReport[]> {
  const run = options.run ?? runProcess;
  const exists = options.exists ?? existsSync;

  const [head, top, worktrees] = await Promise.all([
    git(
      ["rev-parse", "--symbolic-full-name", "HEAD"],
      options.root,
      options.env,
      run,
    ),
    git(["rev-parse", "--show-toplevel"], options.root, options.env, run),
    git(["worktree", "list", "--porcelain"], options.root, options.env, run),
  ]);

  const roots =
    worktrees.code === 0
      ? worktrees.stdout
          .split("\n")
          .filter((line) => line.startsWith("worktree "))
          .map((line) => line.slice("worktree ".length))
      : [];

  const main = roots[0] ?? (top.code === 0 ? top.stdout : options.root);

  const ownProject = (projectRoot: string): boolean =>
    projectRoot !== "" &&
    ([main, ...roots].some(
      (root) => projectRoot === root || projectRoot.startsWith(`${root}/`),
    ) ||
      (dirname(projectRoot) === dirname(main) &&
        basename(projectRoot).startsWith(`${basename(main)}-`)));

  const counts = new Map<string, number>();

  for (const segment of options.memory?.segments ?? []) {
    if (segment.stackId !== undefined) {
      counts.set(segment.stackId, (counts.get(segment.stackId) ?? 0) + 1);
    }
  }

  return Promise.all(
    stacks.map(async (stack): Promise<StackReport> => {
      const worktreeExists =
        stack.projectRoot !== "" && exists(stack.projectRoot);

      let branchExists: boolean | undefined;

      if (worktreeExists && stack.branch.startsWith("refs/")) {
        const verify = await git(
          ["rev-parse", "--verify", "--quiet", stack.branch],
          stack.projectRoot,
          options.env,
          run,
        );

        branchExists = verify.code === 0;
      }

      const inThisCheckout =
        stack.projectRoot === options.root ||
        (top.code === 0 && stack.projectRoot.startsWith(`${top.stdout}/`)) ||
        stack.projectRoot === top.stdout;

      return {
        ...stack,
        worktreeExists,
        branchExists,
        current:
          inThisCheckout && head.code === 0 && stack.branch === head.stdout,
        ownProject: ownProject(stack.projectRoot),
        segments: counts.get(stack.id) ?? 0,
      };
    }),
  );
}

/**
 * The stacks `stack prune` acts on. A stack whose worktree or branch is gone is
 * destroyed; with `stopIdle`, a running stack of another checkout or branch is
 * only stopped, so its data stays. A stack of another repository is destroyed
 * only with `allProjects`. supabase/cli#7897 asks the CLI to prune these
 * itself.
 */
export function prunePlan(
  stacks: readonly StackReport[],
  options: { readonly stopIdle: boolean; readonly allProjects?: boolean },
): PrunePlan {
  const otherProjects: StackReport[] = [];

  const actions = stacks.flatMap((stack): PruneAction[] => {
    if (stack.current) {
      return [];
    }

    const reason: PruneReason | undefined = stack.worktreeExists
      ? stack.branchExists === false
        ? "branch-deleted"
        : undefined
      : "worktree-missing";

    if (reason !== undefined) {
      if (!stack.ownProject && options.allProjects !== true) {
        otherProjects.push(stack);

        return [];
      }

      return [{ stack, action: "destroy", reason }];
    }

    if (options.stopIdle && stack.running) {
      return [{ stack, action: "stop", reason: "idle" }];
    }

    return [];
  });

  return { actions, otherProjects };
}

/**
 * `~/.supabase/stacks` (or `$SUPABASE_HOME/stacks`), where the Supabase CLI
 * keeps one folder per stack.
 */
export function stacksFolder(env?: CliEnv, home: string = homedir()): string {
  // oxlint-disable-next-line typescript/no-unnecessary-condition -- false positive: CliEnv[PROCESS_ENV] is optional and tsc reads it as possibly undefined (1 finding, tsgolint 7.1.2000)
  const named = env?.[PROCESS_ENV]?.["SUPABASE_HOME"];

  return named === undefined || named === ""
    ? join(home, ".supabase", "stacks")
    : join(named, "stacks");
}

/** Whether `folder` holds no file at any depth. */
function holdsNoFile(folder: string): boolean {
  try {
    return readdirSync(folder, { withFileTypes: true }).every(
      (entry) => entry.isDirectory() && holdsNoFile(join(folder, entry.name)),
    );
  } catch {
    return false;
  }
}

/**
 * The stack folders that hold no file: `supabase stack destroy` removes a
 * stack's state and data but leaves `stacks/<id>/data` behind as empty folders
 * (CLI 3.5.0, on the native and the Docker runtime). Reported in the
 * supabase/cli#7897 thread; remove this once the CLI deletes the folder.
 */
export function emptyStackFolders(folder: string = stacksFolder()): string[] {
  let entries: string[];

  try {
    entries = readdirSync(folder);
  } catch {
    return [];
  }

  return entries
    .filter((name) => /^[0-9a-f]{64}$/u.test(name))
    .map((name) => join(folder, name))
    .filter((path) => holdsNoFile(path));
}

/** Removes folders from `emptyStackFolders`; returns the ones removed. */
export function removeEmptyStackFolders(
  folders: readonly string[],
): readonly string[] {
  return folders.filter((folder) => {
    if (!holdsNoFile(folder)) {
      return false;
    }

    rmSync(folder, { recursive: true, force: true });

    return true;
  });
}

export function branchName(branch: string): string {
  return branch.startsWith("refs/heads/")
    ? branch.slice("refs/heads/".length)
    : branch;
}
