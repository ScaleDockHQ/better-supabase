// Copies the better-supabase version into the files `changeset version` does
// not touch: both VERSION constants, the plugin manifests, server.json, the
// registry items' `better-supabase@^` range and `metadata.library_version` of
// each shipped skill. `pnpm version-packages` runs it after
// `changeset version`, then rebuilds the registry. `check-shipped-skills.ts`
// fails when a skill's version differs from the package.
import { getPackages } from "@manypkg/get-packages";
import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { cwd } from "node:process";

const SKILLS_DIR = "packages/better-supabase/skills";

const MANIFEST_VERSION = /("version":\s*")[^"]+(")/g;
const REGISTRY_RANGE = /("better-supabase@\^)[^"]+(")/g;
const LIBRARY_VERSION = /^(\s+library_version:\s*")[^"]*(")/m;

/**
 * `source` (a `SKILL.md`) with its `metadata.library_version` set to `version`.
 * Throws when the frontmatter has no such field, so a new skill can't ship
 * without one.
 */
export function stampSkill(source: string, version: string): string {
  const end = source.indexOf("\n---", 3);
  const frontmatter = end === -1 ? "" : source.slice(0, end);

  if (!LIBRARY_VERSION.test(frontmatter)) {
    throw new Error(
      "the frontmatter has no metadata.library_version in double quotes",
    );
  }

  return `${frontmatter.replace(LIBRARY_VERSION, `$1${version}$2`)}${source.slice(end)}`;
}

/** Paths relative to the root, and how each file's text takes the version. */
interface VersionedFiles {
  readonly [path: string]: (source: string) => string;
}

/** Each stamped file, relative to `root`, and how `version` lands in it. */
export function versionedFiles(root: string, version: string): VersionedFiles {
  const constant = (): string => `export const VERSION = "${version}";\n`;

  const manifestVersion = (source: string): string =>
    source.replaceAll(MANIFEST_VERSION, `$1${version}$2`);

  const skills = readdirSync(join(root, SKILLS_DIR))
    .map((name) => `${SKILLS_DIR}/${name}/SKILL.md`)
    .filter((path) => existsSync(join(root, path)));

  return {
    "packages/better-supabase/src/core/version.ts": constant,
    "packages/better-supabase/src/cli/version.ts": constant,
    ".claude-plugin/plugin.json": manifestVersion,
    ".claude-plugin/marketplace.json": manifestVersion,
    ".cursor-plugin/plugin.json": manifestVersion,
    "server.json": manifestVersion,
    "packages/registry/registry.json": (source) =>
      source.replaceAll(REGISTRY_RANGE, `$1${version}$2`),
    ...Object.fromEntries(
      skills.map((path) => [
        path,
        (source: string) => stampSkill(source, version),
      ]),
    ),
  };
}

/** Writes `version` into every file under `root`; returns the changed ones. */
export function syncVersions(root: string, version: string): string[] {
  const written: string[] = [];

  for (const [path, update] of Object.entries(versionedFiles(root, version))) {
    const file = join(root, path);
    const current = readFileSync(file, "utf-8");
    let next: string;

    try {
      next = update(current);
    } catch (error) {
      throw new Error(
        `sync-versions: ${path}: ${error instanceof Error ? error.message : String(error)}`,
        { cause: error },
      );
    }

    if (next !== current) {
      writeFileSync(file, next);
      written.push(path);
    }
  }

  return written;
}

if (import.meta.main) {
  const root = cwd();

  const library = (await getPackages(root)).packages.find(
    (candidate) => candidate.packageJson.name === "better-supabase",
  );

  if (library === undefined) {
    throw new Error(
      "sync-versions: no better-supabase package in the workspace",
    );
  }

  const { version } = library.packageJson;
  const written = syncVersions(root, version);

  console.log(
    written.length === 0
      ? `sync-versions: every file is at ${version}.`
      : `sync-versions: wrote ${version} to ${written.join(", ")}.`,
  );
}
