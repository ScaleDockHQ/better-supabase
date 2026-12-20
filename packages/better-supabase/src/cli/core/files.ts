import {
  chmod,
  link,
  mkdir,
  rename,
  rm,
  stat,
  writeFile,
} from "node:fs/promises";
import { dirname, isAbsolute, relative, resolve, sep } from "node:path";

import type { Paint } from "../style.ts";
import type { CommandResult } from "./io.ts";

import { blockFileState } from "../../sql/index.ts";
import { fileDiff } from "../diff.ts";
import { getStagedFile, withStagedFiles } from "../fresh-import.ts";
import { plain } from "../style.ts";
import { CliError } from "./errors.ts";
import { display, getIfExists, sameText } from "./io.ts";
import { sourceFileState } from "./source-hash.ts";

export { getStagedFile, withStagedFiles };

/**
 * `path` resolved under `root`, or an error when it leaves the root (an
 * absolute path elsewhere, or one that climbs out with `..`).
 */
export function insideRoot(root: string, path: string, flag: string): string {
  const resolved = resolve(root, path);
  const inside = relative(root, resolved);

  if (inside === ".." || inside.startsWith(`..${sep}`) || isAbsolute(inside)) {
    throw new CliError(
      "outside_root",
      `${flag} ${path} is outside the project root ${root}. Run the command from the project that owns the file.`,
      { flag },
    );
  }

  return resolved;
}

/**
 * How a planned file treats one that is already on disk:
 *
 * - `generated`: rewritten whenever its contents change.
 * - `owned`: rewritten only while it carries the better-supabase header, so a
 *   file the app wrote by hand is skipped unless `--force` is set.
 * - `create`: written once; an existing file belongs to the app and is skipped
 *   unless `--force` is set.
 * - `edit`: an app file the command rewrites in place (a codemod, a config edit).
 *   It must exist.
 * - `block`: a block schema, data or test file. Rewritten while its `@bsb-hash`
 *   matches the body or the file has no hash yet. A body that no longer matches
 *   its hash was edited by hand and is skipped unless `--force` is set.
 * - `editable`: code the app owns once it edits it (`gen api`). Rewritten while
 *   its `// @bsb-hash` matches the code, ignoring formatting; an edited body is
 *   the app's version and is kept without a conflict. A file with no hash line
 *   is the app's own and is skipped unless `--force` is set.
 */
export type FilePolicy =
  | "generated"
  | "owned"
  | "create"
  | "edit"
  | "block"
  | "editable";

/** Why an `editable` file whose body no longer matches its hash was kept. */
export const APP_EDITED = "edited by the app; kept";

/**
 * Why a block file was left alone. The same text is the skip reason and the
 * command error.
 */
export const HAND_EDITED =
  "edited by hand; move the change to an override file or SQL hook, or pass --force";

/** The command error for block files left alone because they were edited. */
export function handEditedError(files: readonly string[]): string {
  return `${files.join(", ")} ${files.length === 1 ? "was" : "were"} edited by hand, so the CLI left ${files.length === 1 ? "it" : "them"} alone. Move the change to an override file or a SQL hook, or pass --force.`;
}

/**
 * A reason to keep a block file that would otherwise be removed, when its body
 * no longer matches its hash.
 */
export function keepHandEdit(current: string): string | undefined {
  return blockFileState(current) === "edited" ? HAND_EDITED : undefined;
}

export interface PlannedFile {
  /** Relative to the plan's root, or absolute inside it. */
  readonly path: string;
  readonly contents: string;
  /**
   * Defaults to `owned` when the contents carry the better-supabase header,
   * else `generated`.
   */
  readonly policy?: FilePolicy;
  readonly mode?: number;
  /** Shown after the path, like the module that renders the file. */
  readonly note?: string;
  /**
   * The file holds secrets, so `--dry-run` and `--check` name it without a
   * diff.
   */
  readonly secret?: boolean;
  /**
   * Whether the file on disk already matches. Defaults to the text, ignoring
   * line endings.
   */
  readonly same?: (current: string, contents: string) => boolean;
  /**
   * Create the file only if no other process has by the time it is written (a
   * migration whose stamp another tool may take). A clash throws
   * `ExclusiveClash` and writes nothing.
   */
  readonly exclusive?: boolean;
  /** Which task or generator owns this file, for preflight conflict checks. */
  readonly owner?: string;
  /**
   * Internal bookkeeping file (such as the ownership manifest) committed inside
   * the same atomic batch without appearing in user-facing changes, diffs or
   * `--check` drift.
   */
  readonly internal?: boolean;
}

/** A file marked `exclusive` was created by someone else first. */
export class ExclusiveClash extends Error {
  readonly path: string;

  constructor(path: string) {
    super(`${path} was created by another process while this command ran.`);
    this.name = "ExclusiveClash";
    this.path = path;
  }
}

/** The files a command creates, updates, skips or removes. The core applies it. */
export interface FilePlan {
  readonly root: string;
  readonly files: readonly PlannedFile[];
  /**
   * Generated files that are no longer generated, relative to the root. An
   * object can refuse the removal: `keep` returns the skip reason.
   */
  readonly remove?: readonly Removal[];
  /** The command that rewrites the files, named when `--check` finds drift. */
  readonly regenerate: string;
  /** Paths are shown relative to this directory. Defaults to the root. */
  readonly base?: string;
  /** Default owner for files in this plan that do not specify one. */
  readonly owner?: string;
  /**
   * Existing path-to-owner map from earlier phases or the manifest. Preflight
   * rejects writes that conflict with a different owner.
   */
  readonly owners?: ReadonlyMap<string, string>;
  /**
   * Staged files from earlier phases (absolute paths to contents), merged with
   * this plan's files when exposing a staged view to downstream readers.
   */
  readonly staged?: ReadonlyMap<string, string>;
}

/** A path to remove, or one kept when `keep` returns a reason. */
export type Removal =
  | string
  | {
      readonly path: string;
      readonly keep?: (current: string) => string | undefined;
      readonly owner?: string;
    };

export type FileOutcome = "create" | "update" | "unchanged" | "skip" | "remove";

export interface FileChange {
  /** The path shown to people, with forward slashes. */
  readonly file: string;
  readonly outcome: FileOutcome;
  readonly note?: string;
  /** Why a file was skipped. */
  readonly reason?: string;
  /** Producing task or owner when set on the planned entry. */
  readonly owner?: string;
}

/** The flags every writing command takes. */
export interface PlanFlags {
  readonly "dry-run"?: boolean | undefined;
  readonly check?: boolean | undefined;
  readonly force?: boolean | undefined;
  /** Hand-edited paths whose new render is written beside them as `.new`. */
  readonly preserve?: readonly string[] | undefined;
}

/** `--dry-run`, `--check` and `--force`, for a command's `args`. */
export const PLAN_ARGS = {
  "dry-run": {
    type: "boolean",
    description: "Print what would change, with a diff, and write nothing",
  },
  check: {
    type: "boolean",
    description: "Write nothing; exit 1 with a diff when a file would change",
  },
  force: {
    type: "boolean",
    description: "Overwrite files the CLI did not generate",
  },
} as const;

export interface AppliedPlan {
  readonly mode: "write" | "dry-run" | "check";
  readonly changes: readonly FileChange[];
  /**
   * Unified diffs of every create, update and removal, and of each file skipped
   * as written by hand.
   */
  readonly diffs: readonly string[];
  /** Per-owner diffs recorded alongside `diffs` for multi-task plans. */
  readonly diffsByOwner?: ReadonlyMap<string, readonly string[]>;
  /** Whether a file would be created, updated or removed. */
  readonly drift: boolean;
  /**
   * Absolute paths to staged contents for every file in the plan that would be
   * created, updated or kept unchanged, exposed to downstream readers in every
   * mode.
   */
  readonly staged: ReadonlyMap<string, string>;
}

const HEADER = /generated by `?better-supabase/i;

/** Whether `text` carries the better-supabase header in its first lines. */
export function ownedByUs(text: string): boolean {
  return HEADER.test(text.split("\n", 5).join("\n"));
}

const FORCE_HINT = "pass --force to overwrite";
const NOT_OURS = `not generated by better-supabase; ${FORCE_HINT}`;

const KEPT = new Set([NOT_OURS, HAND_EDITED]);

/** Whether the plan skipped a file it will not overwrite without `--force`. */
export const hasConflicts = (applied: AppliedPlan): boolean =>
  applied.changes.some(
    ({ reason }) => reason !== undefined && KEPT.has(reason),
  );

function outcomeOf(
  file: PlannedFile,
  current: string | undefined,
  force: boolean,
): { readonly outcome: FileOutcome; readonly reason?: string } {
  const policy =
    file.policy ?? (ownedByUs(file.contents) ? "owned" : "generated");

  if (current === undefined) {
    return policy === "edit"
      ? { outcome: "skip", reason: "missing" }
      : { outcome: "create" };
  }

  if (
    file.same
      ? file.same(current, file.contents)
      : sameText(current, file.contents)
  ) {
    return { outcome: "unchanged" };
  }

  if (force) {
    return { outcome: "update" };
  }

  switch (policy) {
    case "generated":
    case "edit": {
      return { outcome: "update" };
    }

    case "owned": {
      return ownedByUs(current)
        ? { outcome: "update" }
        : { outcome: "skip", reason: NOT_OURS };
    }

    case "create": {
      return { outcome: "skip", reason: `exists; ${FORCE_HINT}` };
    }

    case "block": {
      return blockFileState(current) === "edited"
        ? { outcome: "skip", reason: HAND_EDITED }
        : { outcome: "update" };
    }

    case "editable": {
      const state = sourceFileState(current);

      switch (state) {
        case "clean": {
          return { outcome: "update" };
        }

        case "edited": {
          return { outcome: "skip", reason: APP_EDITED };
        }

        case "missing": {
          return { outcome: "skip", reason: NOT_OURS };
        }

        default: {
          const unknown: never = state;

          return unknown;
        }
      }
    }

    default: {
      const unknown: never = policy;

      return unknown;
    }
  }
}

interface Staged {
  readonly path: string;
  readonly contents: string;
  readonly mode: number | undefined;
  readonly exclusive?: boolean;
  readonly previousContents: string | undefined;
  readonly previousMode: number | undefined;
}

interface RemovedEntry {
  readonly path: string;
  readonly previousContents: string;
  readonly previousMode: number | undefined;
}

interface ModeChange {
  readonly path: string;
  readonly mode: number;
  readonly previousMode: number | undefined;
}

const fileModeOf = (path: string): Promise<number | undefined> =>
  stat(path).then(
    (info) => info.mode % 0o1000,
    () => undefined,
  );

/**
 * Checks every path and owner in `plan` before any disk write or removal:
 * rejects paths outside `plan.root`, duplicate paths across phases, conflicting
 * owners, and paths scheduled for both writing and removal.
 */
export function preflightPlan(plan: FilePlan): void {
  const base = plan.base ?? plan.root;
  const seen = new Map<string, string | undefined>();
  const existingOwners = new Map<string, string>();

  for (const [rawPath, owner] of plan.owners ?? []) {
    existingOwners.set(resolve(base, rawPath), owner);
  }

  for (const file of plan.files) {
    const path = insideRoot(plan.root, file.path, "path");
    const owner = file.owner ?? plan.owner;
    const shown = display(base, path);

    if (seen.has(path)) {
      const prior = seen.get(path);

      if (prior !== undefined && owner !== undefined && prior !== owner) {
        throw new CliError(
          "file_conflict",
          `${shown} is written by conflicting owners (${prior} and ${owner}).`,
        );
      }

      throw new CliError(
        "file_conflict",
        `${shown} appears more than once in the generation plan.`,
      );
    }

    const recordedOwner = existingOwners.get(path);

    if (
      recordedOwner !== undefined &&
      owner !== undefined &&
      recordedOwner !== owner
    ) {
      throw new CliError(
        "file_conflict",
        `${shown} is owned by ${recordedOwner}, so ${owner} cannot overwrite it.`,
      );
    }

    seen.set(path, owner);
  }

  for (const entry of plan.remove ?? []) {
    const rawPath = typeof entry === "string" ? entry : entry.path;
    const path = insideRoot(plan.root, rawPath, "path");

    if (seen.has(path)) {
      throw new CliError(
        "file_conflict",
        `${display(base, path)} is scheduled for both writing and removal.`,
      );
    }
  }
}

async function restoreFile(
  path: string,
  contents: string,
  mode: number | undefined,
): Promise<void> {
  await mkdir(dirname(path), { recursive: true });
  await writeFile(path, contents);

  if (mode !== undefined) {
    await chmod(path, mode);
  }
}

/**
 * Writes every file to a sibling temporary path first, then publishes all
 * writes, removals and mode updates with best-effort rollback on any I/O
 * failure so a failed write or removal leaves no partial output or premature
 * deletion.
 */
async function commitPlan(
  files: readonly Staged[],
  removed: readonly RemovedEntry[],
  modes: readonly ModeChange[],
): Promise<void> {
  const temporary = files.map(
    (file, index) => `${file.path}.${process.pid}.${index}.tmp`,
  );

  try {
    for (const [index, file] of files.entries()) {
      await mkdir(dirname(file.path), { recursive: true });
      await writeFile(
        temporary[index] ?? file.path,
        file.contents,
        file.mode === undefined ? {} : { mode: file.mode },
      );
    }
  } catch (error) {
    for (const path of temporary) {
      try {
        await rm(path, { force: true });
      } catch {
        // Best-effort cleanup of sibling temp files.
      }
    }

    throw error;
  }

  const appliedWrites: Staged[] = [];
  const appliedRemovals: RemovedEntry[] = [];
  const appliedModes: ModeChange[] = [];

  try {
    for (const [index, file] of files.entries()) {
      const from = temporary[index] ?? file.path;

      if (file.exclusive === true) {
        // A hard link fails when the target exists, where a rename replaces it.
        try {
          await link(from, file.path);
        } catch (error) {
          throw error instanceof Error &&
            "code" in error &&
            error.code === "EEXIST"
            ? new ExclusiveClash(file.path)
            : error;
        }

        await rm(from, { force: true });
      } else {
        await rename(from, file.path);
      }

      appliedWrites.push(file);

      if (file.mode !== undefined) {
        await chmod(file.path, file.mode);
      }
    }

    for (const entry of removed) {
      await rm(entry.path, { force: true });
      appliedRemovals.push(entry);
    }

    for (const entry of modes) {
      await chmod(entry.path, entry.mode);
      appliedModes.push(entry);
    }
  } catch (error) {
    for (const path of temporary) {
      try {
        await rm(path, { force: true });
      } catch {
        // Best-effort cleanup of sibling temp files.
      }
    }

    for (const entry of appliedModes.toReversed()) {
      if (entry.previousMode !== undefined) {
        try {
          await chmod(entry.path, entry.previousMode);
        } catch {
          // Best-effort rollback of file mode.
        }
      }
    }

    for (const entry of appliedRemovals.toReversed()) {
      try {
        await restoreFile(
          entry.path,
          entry.previousContents,
          entry.previousMode,
        );
      } catch {
        // Best-effort rollback of removed file.
      }
    }

    for (const file of appliedWrites.toReversed()) {
      try {
        if (file.previousContents === undefined) {
          await rm(file.path, { force: true });
        } else {
          await restoreFile(
            file.path,
            file.previousContents,
            file.previousMode,
          );
        }
      } catch {
        // Best-effort rollback of published file.
      }
    }

    throw error;
  }
}

/**
 * Applies `plan`: preflights every path and owner, decides what happens to each
 * file, then writes nothing (`--dry-run`, `--check`) or publishes every change
 * atomically with rollback on I/O failure.
 */
export async function applyPlan(
  plan: FilePlan,
  flags: PlanFlags,
  paint: Paint = plain,
): Promise<AppliedPlan> {
  preflightPlan(plan);

  const mode =
    flags.check === true
      ? "check"
      : flags["dry-run"] === true
        ? "dry-run"
        : "write";

  const force = flags.force === true;
  const base = plan.base ?? plan.root;

  // `--preserve` names a path from the project root; plans may hold absolute ones.
  const preserve = new Set(
    (flags.preserve ?? []).map((path) => resolve(base, path)),
  );

  const changes: FileChange[] = [];
  const diffs: string[] = [];
  const diffsByOwner = new Map<string, string[]>();
  const stagedWrites: Staged[] = [];
  const backups: Staged[] = [];
  const modes: ModeChange[] = [];
  const stagedView = new Map<string, string>(plan.staged);
  let visibleWrites = 0;

  const pushDiff = (owner: string | undefined, text: string): void => {
    diffs.push(text);

    if (owner !== undefined) {
      const bucket = diffsByOwner.get(owner) ?? [];
      bucket.push(text);
      diffsByOwner.set(owner, bucket);
    }
  };

  for (const file of plan.files) {
    const path = insideRoot(plan.root, file.path, "path");
    const shown = display(base, path);
    const owner = file.owner ?? plan.owner;
    const internal = file.internal === true;
    const current = await getIfExists(path);

    if (mode === "write" && file.exclusive === true && current !== undefined) {
      throw new ExclusiveClash(path);
    }

    const decided = outcomeOf(file, current, force);
    let { outcome } = decided;
    let { reason } = decided;

    if (reason === HAND_EDITED && preserve.has(path)) {
      outcome = "skip";
      reason = "left in place; the new render is beside it as .new";
      pushDiff(
        owner,
        fileDiff(`${shown}.new`, undefined, file.contents, paint),
      );
      const newPath = `${path}.new`;
      const previousNew = await getIfExists(newPath);
      stagedWrites.push({
        path: newPath,
        contents: file.contents,
        mode: file.mode,
        previousContents: previousNew,
        previousMode:
          previousNew === undefined ? undefined : await fileModeOf(newPath),
      });
      visibleWrites += 1;
      stagedView.set(newPath, file.contents);
    }

    if (!internal) {
      changes.push({
        file: shown,
        outcome,
        ...(file.note ? { note: file.note } : {}),
        ...(reason ? { reason } : {}),
        ...(owner === undefined ? {} : { owner }),
      });
    }

    if (reason === "left in place; the new render is beside it as .new") {
      if (current !== undefined) {
        stagedView.set(path, current);
      }

      continue;
    }

    const conflict = reason !== undefined && KEPT.has(reason);

    if (
      !internal &&
      (outcome === "create" || outcome === "update" || conflict)
    ) {
      pushDiff(
        owner,
        file.secret === true
          ? `${shown} would change (the diff is hidden: the file holds secrets).`
          : fileDiff(shown, current, file.contents, paint),
      );
    }

    if (outcome === "create" || outcome === "update") {
      const previousMode =
        current === undefined ? undefined : await fileModeOf(path);

      if (
        !internal &&
        force &&
        current !== undefined &&
        blockFileState(current) === "edited"
      ) {
        const bakPath = `${path}.bak`;
        const previousBak = await getIfExists(bakPath);
        backups.push({
          path: bakPath,
          contents: current,
          mode: undefined,
          previousContents: previousBak,
          previousMode:
            previousBak === undefined ? undefined : await fileModeOf(bakPath),
        });
        pushDiff(
          owner,
          `Backed up ${shown} to ${shown}.bak before overwriting.`,
        );
      }

      stagedWrites.push({
        path,
        contents: file.contents,
        mode: file.mode,
        ...(file.exclusive === true ? { exclusive: true } : {}),
        previousContents: current,
        previousMode,
      });

      if (!internal) {
        visibleWrites += 1;
        stagedView.set(path, file.contents);
      }
    } else if (outcome === "unchanged") {
      if (!internal) {
        stagedView.set(path, current ?? file.contents);
      }

      if (file.mode !== undefined) {
        modes.push({
          path,
          mode: file.mode,
          previousMode: await fileModeOf(path),
        });
      }
    } else if (!internal && current !== undefined) {
      stagedView.set(path, current);
    }
  }

  const removed: RemovedEntry[] = [];
  const seenRemovals = new Set<string>();

  for (const entry of plan.remove ?? []) {
    const item = typeof entry === "string" ? { path: entry } : entry;
    const path = insideRoot(plan.root, item.path, "path");
    const owner = item.owner ?? plan.owner;

    if (seenRemovals.has(path)) {
      continue;
    }

    seenRemovals.add(path);
    const current = await getIfExists(path);

    if (current === undefined) {
      continue;
    }

    const shown = display(base, path);

    const reason =
      force || item.keep === undefined ? undefined : item.keep(current);

    if (reason !== undefined) {
      changes.push({
        file: shown,
        outcome: "skip",
        reason,
        ...(owner === undefined ? {} : { owner }),
      });
      pushDiff(owner, fileDiff(shown, current, "", paint));
      continue;
    }

    changes.push({
      file: shown,
      outcome: "remove",
      ...(owner === undefined ? {} : { owner }),
    });
    pushDiff(owner, fileDiff(shown, current, "", paint));
    removed.push({
      path,
      previousContents: current,
      previousMode: await fileModeOf(path),
    });
    stagedView.delete(path);
  }

  const blocked = changes.some(
    (change) => change.reason !== undefined && KEPT.has(change.reason),
  );

  if (mode === "write" && blocked) {
    for (const [index, change] of changes.entries()) {
      if (
        change.outcome === "create" ||
        change.outcome === "update" ||
        change.outcome === "remove"
      ) {
        changes[index] = {
          ...change,
          outcome: "skip",
          reason: "not written, because another file was left alone",
        };
      }
    }
  } else if (mode === "write") {
    await commitPlan([...backups, ...stagedWrites], removed, modes);
  }

  return {
    mode,
    changes,
    diffs,
    ...(diffsByOwner.size === 0 ? {} : { diffsByOwner }),
    drift: visibleWrites > 0 || removed.length > 0,
    staged: stagedView,
  };
}

/**
 * Slices a combined `AppliedPlan` down to the changes and diffs owned by
 * `owner`.
 */
export function sliceApplied(applied: AppliedPlan, owner: string): AppliedPlan {
  const changes = applied.changes.filter((change) => change.owner === owner);
  const diffs = applied.diffsByOwner?.get(owner) ?? [];

  return {
    mode: applied.mode,
    changes,
    diffs,
    drift: changes.some(
      (change) =>
        change.outcome === "create" ||
        change.outcome === "update" ||
        change.outcome === "remove",
    ),
    staged: applied.staged,
  };
}

const VERB: Readonly<Record<FileOutcome, readonly [string, string]>> = {
  create: ["Created", "Would create"],
  update: ["Updated", "Would update"],
  remove: ["Removed", "Would remove"],
  unchanged: ["Unchanged", "Unchanged"],
  skip: ["Skipped", "Skipped"],
};

/**
 * One `Created`, `Updated`, `Skipped`, `Unchanged` or `Would create` line per
 * file.
 */
export function changeLines(applied: AppliedPlan): string[] {
  return applied.changes.map(({ file, outcome, note, reason }) => {
    const [done, planned] = VERB[outcome];
    const verb = applied.mode === "write" ? done : planned;
    const extra = [note, reason].filter(Boolean).join("; ");

    return `${verb} ${file}${extra ? ` (${extra})` : ""}`;
  });
}

/** The files a plan changed, for `data.files`. */
export const changedFiles = (applied: AppliedPlan): string[] =>
  applied.changes
    .filter(
      ({ outcome }) =>
        outcome === "create" || outcome === "update" || outcome === "remove",
    )
    .map(({ file }) => file);

/**
 * The result of an applied plan. `--check` fails with the diffs when a file
 * would change; `--dry-run` prints the diffs and the lines; a write prints the
 * lines. `summary` follows the lines, and `data` joins `data.files`.
 */
export function planResult(
  plan: FilePlan,
  applied: AppliedPlan,
  options: {
    readonly summary?: string;
    readonly data?: Readonly<Record<string, unknown>>;
  } = {},
): CommandResult {
  const data = {
    ...options.data,
    files: applied.changes,
    ...(applied.mode === "write"
      ? {}
      : { upToDate: !applied.drift && !hasConflicts(applied) }),
  };

  const lines = changeLines(applied);

  const text = [...lines, ...(options.summary ? [options.summary] : [])].join(
    "\n",
  );

  const conflicts = applied.changes.filter(
    ({ reason }) => reason !== undefined && KEPT.has(reason),
  );

  if (conflicts.length > 0) {
    const owned = conflicts.filter(({ reason }) => reason === NOT_OURS);
    const edited = conflicts.filter(({ reason }) => reason === HAND_EDITED);

    const error = [
      owned.length === 0
        ? undefined
        : `${owned.map(({ file }) => file).join(", ")} ${owned.length === 1 ? "was" : "were"} not generated by better-supabase, so the CLI left ${owned.length === 1 ? "it" : "them"} alone. Pass --force to overwrite.`,
      edited.length === 0
        ? undefined
        : handEditedError(edited.map(({ file }) => file)),
    ]
      .filter((line) => line !== undefined)
      .join(" ");

    return {
      code: 1,
      output: [
        ...(conflicts.length > 0 || applied.mode !== "write"
          ? applied.diffs
          : []),
        text,
      ]
        .filter(Boolean)
        .join("\n\n"),
      error,
      errorCode: "file_conflict",
      data,
    };
  }

  if (applied.mode === "check") {
    if (!applied.drift) {
      return {
        code: 0,
        output:
          applied.changes.length === 1
            ? `${applied.changes[0]?.file} is up to date.`
            : `${applied.changes.length} files are up to date.`,
        data,
      };
    }

    const stale = changedFiles(applied);

    return {
      code: 1,
      output: applied.diffs.join("\n\n"),
      error: `${stale.length === 1 ? `${stale[0]} is` : `${stale.length} files are`} out of date. Run \`${plan.regenerate}\`.`,
      errorCode: "check_failed",
      next: [{ command: plan.regenerate, when: "rewrites the files" }],
      data,
    };
  }

  if (applied.mode === "dry-run") {
    return {
      code: 0,
      output: [...applied.diffs, text].filter(Boolean).join("\n\n"),
      data,
    };
  }

  return { code: 0, output: text, data };
}
