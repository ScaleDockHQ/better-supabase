import { existsSync, realpathSync } from "node:fs";
import { join } from "node:path";

import type { InstalledSkill } from "../skills/installed.ts";
import type { DoctorContext, FindingInput, Rule } from "./rules.ts";

import { compareVersions } from "../peers.ts";
import { AGENT_DIRS, AGENTS, installedSkills } from "../skills/installed.ts";
import { skillNames } from "../skills/shipped.ts";
import { VERSION } from "../version.ts";

/** Skill copies whose version is not the installed release's. */
async function staleSkills(context: DoctorContext): Promise<FindingInput[]> {
  const { root } = context.config;
  const folder = ({ path }: InstalledSkill): string => join(root, path);

  if (!AGENTS.some((agent) => existsSync(join(root, AGENT_DIRS[agent])))) {
    return [];
  }

  const seen = new Set<string>();
  const groups = new Map<string, InstalledSkill[]>();

  for (const copy of await installedSkills(root, await skillNames())) {
    // Agents often share one folder through a symlink, which is one copy.
    const real = realpathSync(folder(copy));

    if (copy.version === VERSION || seen.has(real)) {
      continue;
    }

    seen.add(real);
    const key = `${copy.agent} ${copy.version ?? ""}`;
    groups.set(key, [...(groups.get(key) ?? []), copy]);
  }

  return [...groups.values()].flatMap((copies) => {
    const [first] = copies;

    if (first === undefined) {
      return [];
    }

    const { agent, path, version } = first;
    const names = copies.map(({ name }) => name).join(", ");

    const from =
      version === undefined
        ? "from a release that wrote no version"
        : `for better-supabase ${version}`;

    const steps =
      version !== undefined && (compareVersions(version, VERSION) ?? 0) < 0
        ? ` \`better-supabase skills steps --from ${version}\` lists what changed for the app.`
        : "";

    return [
      {
        message: `${AGENT_DIRS[agent]} has ${names} ${from}, but better-supabase@${VERSION} is installed, so an agent follows another release's instructions. Run \`better-supabase skills install\`.${steps}`,
        target: AGENT_DIRS[agent],
        location: { file: `${path}/SKILL.md`, line: 1 },
      },
    ];
  });
}

/** BS653: an installed skill copy that describes another release. */
export const STALE_SKILLS_RULE: Rule = {
  code: "BS653",
  severity: "warning",
  title: "Agent skill from another release",
  description:
    "A better-supabase skill installed in `.cursor/skills`, `.claude/skills` or `.agents/skills` describes another release than the installed better-supabase, so a coding agent uses APIs and steps that don't match. `better-supabase skills install` brings the copies to the installed release. Skills of other libraries are never reported.",
  check: staleSkills,
};
