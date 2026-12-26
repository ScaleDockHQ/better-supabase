import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { readdir } from "node:fs/promises";
import { join } from "node:path";

import type { Skill } from "./shipped.ts";

import { byCodePoint } from "../compare.ts";
import { getIfExists } from "../core/io.ts";
import { SKILL_LIBRARY, skillMetadata } from "./shipped.ts";

/** Where each agent reads skills from, under a project or a home directory. */
export const AGENT_DIRS = {
  cursor: ".cursor/skills",
  claude: ".claude/skills",
  agents: ".agents/skills",
} as const;

export type Agent = keyof typeof AGENT_DIRS;

export const isAgent = (name: string): name is Agent => name in AGENT_DIRS;

// SAFETY: AGENT_DIRS is keyed by Agent, and Object.keys widens the keys to string.
export const AGENTS = Object.keys(AGENT_DIRS) as readonly Agent[];

/**
 * The record `skills install` keeps in each skill folder it writes: the release
 * and a hash of every file, so a later install removes only files it wrote and
 * nobody changed.
 */
export const SKILL_MANIFEST = ".better-supabase.json";

export interface SkillManifest {
  readonly version: string | undefined;
  /** Path relative to the skill folder, to the hash of what the CLI wrote. */
  readonly files: ReadonlyMap<string, string>;
}

/** A hash of `text` that a checkout with CRLF line endings does not change. */
export const contentHash = (text: string): string =>
  `sha256:${createHash("sha256").update(text.replaceAll("\r\n", "\n")).digest("hex")}`;

/** The manifest text for `skill`. */
export function renderSkillManifest(skill: Skill): string {
  const manifest = {
    library: SKILL_LIBRARY,
    ...(skill.version === undefined ? {} : { version: skill.version }),
    files: Object.fromEntries(
      skill.files.map((file) => [file.path, contentHash(file.contents)]),
    ),
  };

  return `${JSON.stringify(manifest, null, 2)}\n`;
}

const isRecord = (value: unknown): value is Readonly<Record<string, unknown>> =>
  typeof value === "object" && value !== null;

/** Whether a manifest path stays inside the skill folder. */
const staysInside = (path: string): boolean =>
  !/^(?:[/\\]|[A-Za-z]:)/.test(path) && !path.split(/[/\\]/).includes("..");

/**
 * A manifest read back. `undefined` for text the CLI did not write, and entries
 * that point outside the folder are dropped, so an edited manifest can't make
 * an install remove another file.
 */
function parseSkillManifest(text: string): SkillManifest | undefined {
  let data: unknown;

  try {
    data = JSON.parse(text);
  } catch {
    return undefined;
  }

  if (
    !isRecord(data) ||
    data["library"] !== SKILL_LIBRARY ||
    !isRecord(data["files"])
  ) {
    return undefined;
  }

  const files = new Map<string, string>();

  for (const [path, hash] of Object.entries(data["files"])) {
    if (typeof hash === "string" && staysInside(path)) {
      files.set(path, hash);
    }
  }

  return {
    version: typeof data["version"] === "string" ? data["version"] : undefined,
    files,
  };
}

/** A better-supabase skill found in an agent's skills folder. */
export interface InstalledSkill {
  readonly name: string;
  readonly agent: Agent;
  /** The folder relative to the base directory, with `/` separators. */
  readonly path: string;
  /**
   * `metadata.library_version`, else the release in the manifest; `undefined`
   * for a copy from before 0.128.
   */
  readonly version: string | undefined;
  readonly manifest: SkillManifest | undefined;
}

/**
 * The better-supabase skills installed under `base`. A folder counts when it
 * has a shipped skill's name and names no other library (releases before 0.128
 * wrote no library), or when `skills install` left its manifest there, as for a
 * skill the package no longer ships.
 */
export async function installedSkills(
  base: string,
  shipped: readonly string[],
  agents: readonly Agent[] = AGENTS,
): Promise<InstalledSkill[]> {
  const found: InstalledSkill[] = [];

  for (const agent of agents) {
    const folder = join(base, AGENT_DIRS[agent]);
    const names = existsSync(folder) ? await readdir(folder) : [];

    for (const name of names.toSorted(byCodePoint)) {
      const contents = await getIfExists(join(folder, name, "SKILL.md"));

      if (contents === undefined) {
        continue;
      }

      const { library = SKILL_LIBRARY, version } = skillMetadata(contents);
      const text = await getIfExists(join(folder, name, SKILL_MANIFEST));

      const manifest =
        text === undefined ? undefined : parseSkillManifest(text);

      if (
        manifest === undefined &&
        !(shipped.includes(name) && library === SKILL_LIBRARY)
      ) {
        continue;
      }

      found.push({
        name,
        agent,
        path: `${AGENT_DIRS[agent]}/${name}`,
        version: version ?? manifest?.version,
        manifest,
      });
    }
  }

  return found;
}
