import { dirname, relative, resolve, sep } from "node:path";

import type { GenTask, ResolvedConfig } from "../../config/index.ts";
import type {
  AppliedPlan,
  FilePlan,
  PlannedFile,
  PlanFlags,
  Removal,
} from "../core/files.ts";
import type { CommandResult } from "../core/io.ts";
import type { ManifestEntry } from "../gen/manifest.ts";
import type { Paint } from "../style.ts";

import {
  applyPlan,
  ExclusiveClash,
  hasConflicts,
  sliceApplied,
} from "../core/files.ts";
import {
  buildManifestFile,
  leftoverRemovals,
  unselectedOwners,
} from "../gen/manifest.ts";

const MIGRATION_ATTEMPTS = 5;

/** An artifact task (everything except `env`, which writes local keys). */
export type ArtifactTask = Exclude<GenTask, "env">;

/** Proposed files, removals and manifest entries from one selected task. */
export interface StagedTaskPlan {
  readonly task: ArtifactTask;
  /** Directories allowed to hold this task's files and removals. */
  readonly allowedRoots: readonly string[];
  readonly files: readonly PlannedFile[];
  readonly remove?: readonly Removal[];
  /** Non-migration manifest entries produced by this task. */
  readonly manifestEntries: readonly ManifestEntry[];
  /** Files exposed to downstream tasks via `withStagedFiles` before commit. */
  readonly staged?: ReadonlyMap<string, string>;
  /** Isolated `--out` mode: skips reading and writing the project manifest. */
  readonly isolated?: boolean;
  /**
   * Re-plans exclusive migration files when another process claims a stamp
   * between planning and link().
   */
  readonly replanMigrations?: () => Promise<readonly PlannedFile[]>;
  /** Post-commit cache or stamp writes, run only after a clean write commit. */
  readonly afterCommit?: () => Promise<void>;
  /** Builds this task's command result from its slice of the applied plan. */
  readonly finalize: (
    applied: AppliedPlan,
    fullApplied: AppliedPlan,
  ) => CommandResult;
}

export type StagedTaskOutcome =
  | { readonly kind: "plan"; readonly plan: StagedTaskPlan }
  | { readonly kind: "done"; readonly result: CommandResult };

export interface CommittedTask {
  readonly task: ArtifactTask;
  readonly result: CommandResult;
}

/** Shallowest directory that contains every path in `dirs`. */
function commonAncestor(dirs: readonly string[]): string {
  const [first, ...rest] = dirs.map((dir) => resolve(dir));

  if (first === undefined) {
    return resolve(".");
  }

  let current = first;

  for (const target of rest) {
    for (;;) {
      const rel = relative(current, target);

      if (rel === "" || (!rel.startsWith("..") && !rel.startsWith(sep))) {
        break;
      }

      const parent = dirname(current);

      if (parent === current) {
        return current;
      }

      current = parent;
    }
  }

  return current;
}

function tagRemoval(entry: Removal, task: ArtifactTask): Removal {
  return typeof entry === "string"
    ? { path: entry, owner: task }
    : { ...entry, owner: entry.owner ?? task };
}

/**
 * Preflights and commits every staged artifact task together with the portable
 * ownership manifest in a single `FilePlan`, rolling back all writes and
 * removals if any file, manifest write or removal fails.
 */
export async function commitStagedTasks(
  config: ResolvedConfig,
  plans: readonly StagedTaskPlan[],
  flags: PlanFlags,
  paint: Paint,
): Promise<CommittedTask[]> {
  if (plans.length === 0) {
    return [];
  }

  const dryRun = flags["dry-run"] === true;
  const check = flags.check === true;

  const selectedTasks = new Set<string>(
    plans.filter((plan) => plan.isolated !== true).map((plan) => plan.task),
  );

  const allowedRoots = [
    ...new Set([
      resolve(config.root),
      ...plans.flatMap((plan) => plan.allowedRoots.map((dir) => resolve(dir))),
    ]),
  ];

  const planRoot = commonAncestor(allowedRoots);

  const owners =
    selectedTasks.size === 0
      ? undefined
      : await unselectedOwners(config.root, selectedTasks);

  const allManifestEntries = plans.flatMap((plan) =>
    plan.isolated === true ? [] : plan.manifestEntries,
  );

  // Non-`types` tasks track leftovers from the manifest without scanning whole
  // project roots (`types` already includes its directory scan in `plan.remove`).
  const trackedTasks = new Set(
    [...selectedTasks].filter((task) => task !== "types"),
  );

  const trackedRemovals =
    trackedTasks.size === 0
      ? []
      : await leftoverRemovals(
          config.root,
          allManifestEntries.map((entry) => entry.path),
          { selectedTasks: trackedTasks, allowedRoots, scan: false },
        );

  const planRemovals: Removal[] = [];
  const seenRemovals = new Set<string>();

  for (const plan of plans) {
    for (const entry of plan.remove ?? []) {
      const tagged = tagRemoval(entry, plan.task);
      const rawPath = typeof tagged === "string" ? tagged : tagged.path;
      const abs = resolve(config.root, rawPath);

      if (seenRemovals.has(abs)) {
        continue;
      }

      seenRemovals.add(abs);
      planRemovals.push(tagged);
    }
  }

  for (const entry of trackedRemovals) {
    const rawPath = typeof entry === "string" ? entry : entry.path;
    const abs = resolve(config.root, rawPath);

    if (seenRemovals.has(abs)) {
      continue;
    }

    seenRemovals.add(abs);
    planRemovals.push(entry);
  }

  const manifestFile =
    !dryRun && !check && selectedTasks.size > 0
      ? await buildManifestFile(config.root, allManifestEntries, selectedTasks)
      : undefined;

  const replanned = new Map<ArtifactTask, readonly PlannedFile[]>();
  let applied: AppliedPlan;

  for (let attempt = 1; ; attempt += 1) {
    const files: PlannedFile[] = [];

    for (const plan of plans) {
      const taskFiles = replanned.get(plan.task) ?? plan.files;

      for (const file of taskFiles) {
        files.push({
          ...file,
          path: resolve(config.root, file.path),
          owner: file.owner ?? plan.task,
        });
      }
    }

    if (manifestFile !== undefined) {
      files.push(manifestFile);
    }

    const combined: FilePlan = {
      root: planRoot,
      base: config.root,
      regenerate: "better-supabase gen",
      files,
      remove: planRemovals.map((entry) =>
        typeof entry === "string"
          ? resolve(config.root, entry)
          : { ...entry, path: resolve(config.root, entry.path) },
      ),
      ...(owners === undefined || owners.size === 0 ? {} : { owners }),
    };

    try {
      applied = await applyPlan(combined, flags, paint);
      break;
    } catch (error) {
      const hasReplanner = plans.some(
        (plan) => plan.replanMigrations !== undefined,
      );

      if (
        !(error instanceof ExclusiveClash) ||
        !hasReplanner ||
        attempt >= MIGRATION_ATTEMPTS
      ) {
        throw error;
      }

      for (const plan of plans) {
        if (plan.replanMigrations !== undefined) {
          replanned.set(plan.task, await plan.replanMigrations());
        }
      }
    }
  }

  if (!dryRun && !check && !hasConflicts(applied)) {
    for (const plan of plans) {
      await plan.afterCommit?.();
    }
  }

  return plans.map((plan) => ({
    task: plan.task,
    result: plan.finalize(sliceApplied(applied, plan.task), applied),
  }));
}
