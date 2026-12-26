import { existsSync } from "node:fs";
import { readdir, rmdir } from "node:fs/promises";
import { dirname, join, relative, sep } from "node:path";

import type {
  AppliedPlan,
  FilePlan,
  PlanFlags,
  Removal,
} from "../core/files.ts";
import type { Agent, InstalledSkill } from "./installed.ts";
import type { Skill } from "./shipped.ts";

import { applyPlan } from "../core/files.ts";
import {
  AGENT_DIRS,
  contentHash,
  installedSkills,
  renderSkillManifest,
  SKILL_MANIFEST,
} from "./installed.ts";

/** What a sync does to one skill in one agent's folder. */
export interface SyncedSkill {
  readonly name: string;
  readonly agent: Agent;
  /** The skill folder relative to the base directory. */
  readonly path: string;
  /** `kept` is a retired skill whose `SKILL.md` was edited, so it stays. */
  readonly status: "added" | "updated" | "unchanged" | "removed" | "kept";
  /** The version before. `null` for no copy, or a copy that names none. */
  readonly from: string | null;
  /** The version after. `null` for a skill the package no longer ships. */
  readonly to: string | null;
}

export interface SkillSync {
  readonly plan: FilePlan;
  readonly applied: AppliedPlan;
  readonly skills: readonly SyncedSkill[];
  /**
   * Files this release does not ship, in a copy with no manifest. Nothing says
   * who wrote them, so they stay.
   */
  readonly unknown: readonly string[];
}

const KEPT_EDIT =
  "changed since better-supabase wrote it; this release no longer ships it, so delete it when you don't need it";

/**
 * The files an earlier install wrote into `copy` that `skill` does not have.
 * One whose contents changed since is kept. `skill` is `undefined` for a skill
 * the package no longer ships, and its manifest then goes too.
 */
function obsoleteFiles(
  copy: InstalledSkill,
  skill: Skill | undefined,
): Removal[] {
  const shipped = new Set(skill?.files.map((file) => file.path));

  const files = [...(copy.manifest?.files ?? [])]
    .filter(([path]) => !shipped.has(path))
    .map(([path, hash]) => ({
      path: join(copy.path, path),
      keep: (current: string): string | undefined =>
        contentHash(current) === hash ? undefined : KEPT_EDIT,
    }));

  return skill === undefined
    ? [...files, join(copy.path, SKILL_MANIFEST)]
    : files;
}

/** The files in `folder`, relative to it with `/` separators. */
async function filesIn(folder: string): Promise<string[]> {
  const entries = await readdir(folder, {
    recursive: true,
    withFileTypes: true,
  });

  return entries
    .filter((entry) => entry.isFile())
    .map((entry) =>
      relative(folder, join(entry.parentPath, entry.name)).split(sep).join("/"),
    )
    .toSorted();
}

/** Deletes the folders that `removed` left empty, up to the skills folder. */
async function dropEmptyFolders(
  base: string,
  removed: readonly string[],
): Promise<void> {
  const keep = new Set(
    Object.values(AGENT_DIRS).map((folder) => join(base, folder)),
  );

  for (const file of removed) {
    let folder = dirname(join(base, file));

    while (!keep.has(folder)) {
      try {
        await rmdir(folder);
      } catch {
        // Something else is still in the folder, so it stays.
        break;
      }

      folder = dirname(folder);
    }
  }
}

function syncedSkill(
  applied: AppliedPlan,
  skill: Skill,
  agent: Agent,
  copy: InstalledSkill | undefined,
): SyncedSkill {
  const path = `${AGENT_DIRS[agent]}/${skill.name}`;

  const touched = applied.changes.some(
    ({ file, outcome }) =>
      file.startsWith(`${path}/`) &&
      outcome !== "unchanged" &&
      outcome !== "skip",
  );

  return {
    name: skill.name,
    agent,
    path,
    status: copy === undefined ? "added" : touched ? "updated" : "unchanged",
    from: copy?.version ?? null,
    to: skill.version ?? null,
  };
}

function retiredSkill(
  applied: AppliedPlan,
  { name, agent, path, version }: InstalledSkill,
): SyncedSkill {
  const kept = applied.changes.some(
    ({ file, outcome }) => file === `${path}/SKILL.md` && outcome === "skip",
  );

  return {
    name,
    agent,
    path,
    status: kept ? "kept" : "removed",
    from: version ?? null,
    to: null,
  };
}

/**
 * Brings the copies of `skills` in each agent's folder under `base` to the
 * shipped files: writes what differs, and removes a file an earlier install
 * wrote that this release does not ship, unless it was edited.
 */
export async function syncSkills(
  base: string,
  skills: readonly Skill[],
  agents: readonly Agent[],
  regenerate: string,
  flags: PlanFlags,
): Promise<SkillSync> {
  const copies = await installedSkills(
    base,
    skills.map(({ name }) => name),
    agents,
  );

  const shipped = new Map(skills.map((skill) => [skill.name, skill]));
  const unknown: string[] = [];

  for (const copy of copies) {
    if (copy.manifest === undefined) {
      const known = new Set(
        shipped.get(copy.name)?.files.map(({ path }) => path),
      );

      unknown.push(
        ...(await filesIn(join(base, copy.path)))
          .filter((path) => !known.has(path))
          .map((path) => `${copy.path}/${path}`),
      );
    }
  }

  const plan: FilePlan = {
    root: base,
    regenerate,
    files: agents.flatMap((agent) =>
      skills.flatMap((skill) => [
        ...skill.files.map((file) => ({
          path: join(AGENT_DIRS[agent], skill.name, file.path),
          contents: file.contents,
          policy: "generated" as const,
        })),
        {
          path: join(AGENT_DIRS[agent], skill.name, SKILL_MANIFEST),
          contents: renderSkillManifest(skill),
          internal: true,
        },
      ]),
    ),
    remove: copies.flatMap((copy) =>
      obsoleteFiles(copy, shipped.get(copy.name)),
    ),
  };

  const applied = await applyPlan(plan, flags);

  if (applied.mode === "write") {
    await dropEmptyFolders(
      base,
      applied.changes
        .filter(({ outcome }) => outcome === "remove")
        .map(({ file }) => file),
    );
  }

  return {
    plan,
    applied,
    unknown,
    skills: [
      ...agents.flatMap((agent) =>
        skills.map((skill) =>
          syncedSkill(
            applied,
            skill,
            agent,
            copies.find(
              (copy) => copy.agent === agent && copy.name === skill.name,
            ),
          ),
        ),
      ),
      ...copies
        .filter((copy) => !shipped.has(copy.name))
        .map((copy) => retiredSkill(applied, copy)),
    ],
  };
}

const versionText = (version: string | null): string =>
  version ?? "an unknown version";

function syncedText({ status, from, to }: SyncedSkill, write: boolean): string {
  const would = write ? "" : "would be ";

  switch (status) {
    case "added": {
      return `${would}added at ${versionText(to)}`;
    }

    case "updated": {
      return from === to
        ? `${would}restored to ${versionText(to)}`
        : `${would}updated from ${versionText(from)} to ${versionText(to)}`;
    }

    case "unchanged": {
      return `current at ${versionText(to)}`;
    }

    case "removed": {
      return `${would}removed, because this release no longer ships it`;
    }

    case "kept": {
      return "kept, because it was edited; this release no longer ships it";
    }

    default: {
      const unreachable: never = status;

      return unreachable;
    }
  }
}

/** One line per skills folder and outcome, naming the skills it covers. */
export function syncedLines({ applied, skills }: SkillSync): string[] {
  const groups = new Map<string, string[]>();

  for (const skill of skills) {
    const text = `${AGENT_DIRS[skill.agent]}: ${syncedText(skill, applied.mode === "write")}`;
    groups.set(text, [...(groups.get(text) ?? []), skill.name]);
  }

  return [...groups].map(([text, names]) => `${text} (${names.join(", ")})`);
}

/** Whether `base` has the folder an agent keeps its settings in. */
export const hasAgentFolder = (base: string, agent: Agent): boolean =>
  existsSync(join(base, dirname(AGENT_DIRS[agent])));
