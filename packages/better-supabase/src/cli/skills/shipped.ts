import { existsSync } from "node:fs";
import { readdir, readFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

import { byCodePoint } from "../compare.ts";

/** What `metadata.library` holds in a skill better-supabase ships. */
export const SKILL_LIBRARY = "better-supabase";

/** The `skills/` folder of the `better-supabase` package this CLI ships in. */
export function skillsRoot(): string {
  const root = join(
    dirname(fileURLToPath(import.meta.resolve("better-supabase/package.json"))),
    "skills",
  );

  if (!existsSync(root)) {
    throw new Error("Could not find the better-supabase skills folder.");
  }

  return root;
}

/** The `metadata` a `SKILL.md` names its library and release with. */
export interface SkillMetadata {
  readonly library?: string;
  readonly version?: string;
}

/**
 * `metadata.library` and `metadata.library_version` from the frontmatter of a
 * `SKILL.md`. Empty for a skill that declares neither.
 */
export function skillMetadata(contents: string): SkillMetadata {
  const frontmatter = /^---\r?\n([\s\S]*?)\r?\n---/.exec(contents)?.[1] ?? "";

  const entries =
    /^metadata:[ \t]*\r?\n((?:[ \t]+.*(?:\r?\n|$))+)/m.exec(frontmatter)?.[1] ??
    "";

  const value = (key: string): string | undefined =>
    new RegExp(
      `^[ \\t]+${key}:[ \\t]*["']?([^"'\\r\\n]+?)["']?[ \\t]*$`,
      "m",
    ).exec(entries)?.[1];

  const library = value("library");
  const version = value("library_version");

  return {
    ...(library === undefined ? {} : { library }),
    ...(version === undefined ? {} : { version }),
  };
}

export interface SkillFile {
  /** Relative to the skill folder, with `/` separators. */
  readonly path: string;
  readonly contents: string;
}

export interface Skill {
  readonly name: string;
  readonly description: string;
  /** The release the skill describes, from `metadata.library_version`. */
  readonly version: string | undefined;
  /** The `SKILL.md` contents. */
  readonly contents: string;
  /** `SKILL.md` first, then its reference files. */
  readonly files: readonly SkillFile[];
}

async function getTree(root: string, prefix = ""): Promise<SkillFile[]> {
  const files: SkillFile[] = [];
  const entries = await readdir(join(root, prefix), { withFileTypes: true });

  for (const entry of entries.toSorted((a, b) => byCodePoint(a.name, b.name))) {
    const path = prefix ? `${prefix}/${entry.name}` : entry.name;

    if (entry.isDirectory()) {
      files.push(...(await getTree(root, path)));
    } else if (entry.isFile()) {
      files.push({ path, contents: await readFile(join(root, path), "utf-8") });
    }
  }

  return files;
}

/** The names of the skill folders under `root`, sorted. */
export async function skillNames(
  root: string = skillsRoot(),
): Promise<string[]> {
  return (await readdir(root))
    .filter((name) => existsSync(join(root, name, "SKILL.md")))
    .toSorted(byCodePoint);
}

/** The skills under `root` with every file, by default the ones this CLI ships. */
export async function getSkills(root: string = skillsRoot()): Promise<Skill[]> {
  const skills: Skill[] = [];

  for (const name of await skillNames(root)) {
    const tree = await getTree(join(root, name));
    const main = tree.find((file) => file.path === "SKILL.md")!;

    skills.push({
      name,
      description: /^description:\s*(.+)$/m.exec(main.contents)?.[1] ?? "",
      version: skillMetadata(main.contents).version,
      contents: main.contents,
      files: [main, ...tree.filter((file) => file !== main)],
    });
  }

  return skills;
}
