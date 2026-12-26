import { homedir } from "node:os";
import { join, sep } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";
import type { AnyCommand, CliValues } from "../core/command.ts";
import type { CommandResult, NextStep } from "../core/io.ts";
import type { CliEnv } from "../env.ts";
import type { Agent } from "../skills/installed.ts";
import type { SkillSync } from "../skills/sync.ts";
import type { UpgradeStepFile } from "../skills/upgrade-steps.ts";

import { UPGRADE_FLOOR_RELEASE } from "../../sql/upgrade-floor.ts";
import { defineCliCommand, list } from "../core/command.ts";
import { CliError } from "../core/errors.ts";
import { PLAN_ARGS, planResult } from "../core/files.ts";
import { display } from "../core/io.ts";
import { commandMeta } from "../core/manifest.ts";
import { compareVersions } from "../peers.ts";
import {
  AGENT_DIRS,
  AGENTS,
  installedSkills,
  isAgent,
} from "../skills/installed.ts";
import { getSkills, skillNames, skillsRoot } from "../skills/shipped.ts";
import { hasAgentFolder, syncedLines, syncSkills } from "../skills/sync.ts";
import {
  minorOf,
  stepsBetween,
  UpgradeStepError,
  upgradeSteps,
} from "../skills/upgrade-steps.ts";
import { VERSION } from "../version.ts";

const SOURCE_ARG = {
  source: {
    type: "string",
    description: "Read skills from this folder instead of the package",
    valueHint: "dir",
  },
} as const;

const LIST_ARGS = {
  global: {
    type: "boolean",
    description: "Look for installed copies in your home directory",
  },
  ...SOURCE_ARG,
} as const;

const INSTALL_ARGS = {
  for: {
    type: "string",
    description:
      "cursor (.cursor/skills), claude (.claude/skills) or agents (.agents/skills). Defaults to skills.agents and the folders that hold a copy; without either, to the agent folders the project has, else agents",
    valueHint: "names",
  },
  global: {
    type: "boolean",
    description: "Install into your home directory instead of the project",
  },
  ...SOURCE_ARG,
  check: PLAN_ARGS.check,
  "dry-run": PLAN_ARGS["dry-run"],
} as const;

const STEPS_ARGS = {
  from: {
    type: "string",
    description:
      "The version the app upgrades from. Defaults to the oldest installed skill copy",
    valueHint: "version",
  },
  to: {
    type: "string",
    description: "The version to stop at. Defaults to this release",
    valueHint: "version",
  },
  ...SOURCE_ARG,
} as const;

const baseOf = (
  config: ResolvedConfig,
  global: boolean | undefined,
  env: CliEnv,
): string => (global === true ? (env.HOME ?? homedir()) : config.root);

const installCommand = (global: boolean | undefined): string =>
  `better-supabase skills install${global === true ? " --global" : ""}`;

async function listSkills(
  config: ResolvedConfig,
  args: CliValues<typeof LIST_ARGS>,
  env: CliEnv,
): Promise<CommandResult> {
  const shipped = await getSkills(args.source);

  const copies = await installedSkills(
    baseOf(config, args.global, env),
    shipped.map(({ name }) => name),
  );

  const skills = shipped.map(({ name, description, version }) => ({
    name,
    description,
    version: version ?? null,
    installed: copies
      .filter((copy) => copy.name === name)
      .map((copy) => ({
        agent: copy.agent,
        path: copy.path,
        version: copy.version ?? null,
        current: copy.version === version,
      })),
  }));

  const stale = skills.some(({ installed }) =>
    installed.some(({ current }) => !current),
  );

  const lines = skills.flatMap((skill) => [
    `${skill.name} ${skill.version ?? "(no version)"}`,
    `  ${skill.description}`,
    ...skill.installed.map(
      ({ path, version, current }) =>
        `  ${path}: ${version ?? "unknown version"}${current ? "" : ", stale"}`,
    ),
  ]);

  return {
    code: 0,
    output: lines.join("\n"),
    data: { skills },
    ...(stale
      ? {
          next: [
            {
              command: installCommand(args.global),
              when: "brings the stale copies to this release",
            },
          ],
        }
      : {}),
  };
}

/**
 * The agents to install for: the ones `--for` names. Without it, the ones in
 * the config and the ones that hold a copy, else each agent the project has a
 * folder for, else `agents`.
 */
async function targetAgents(
  base: string,
  source: string,
  requested: readonly string[] | undefined,
  configured: readonly string[],
): Promise<Agent[]> {
  const names = requested ?? configured;
  const unknown = names.filter((name) => !isAgent(name));

  if (unknown.length > 0) {
    throw new CliError(
      "usage",
      `Unknown agent ${unknown.join(", ")}. Use ${AGENTS.join(", ")}.`,
    );
  }

  const named = names.filter(isAgent);

  if (requested !== undefined && named.length > 0) {
    return [...new Set(named)];
  }

  const copies = await installedSkills(base, await skillNames(source));
  const kept = new Set([...named, ...copies.map(({ agent }) => agent)]);

  const agents = AGENTS.filter((agent) =>
    kept.size > 0 ? kept.has(agent) : hasAgentFolder(base, agent),
  );

  return agents.length > 0 ? agents : ["agents"];
}

/** The steps to read next, when a copy moved past a breaking release. */
async function nextSteps(sync: SkillSync, source: string): Promise<NextStep[]> {
  const from = oldest(
    sync.skills.flatMap((skill) =>
      skill.status === "updated" && skill.from !== null ? [skill.from] : [],
    ),
  );

  if (
    from === undefined ||
    stepsBetween(await readSteps(source), from, VERSION).length === 0
  ) {
    return [];
  }

  return [
    {
      command: `better-supabase skills steps --from ${from}`,
      when: "lists what the app has to change since the old release",
    },
  ];
}

async function installSkills(
  config: ResolvedConfig,
  args: CliValues<typeof INSTALL_ARGS>,
  env: CliEnv,
): Promise<CommandResult> {
  const source = args.source ?? skillsRoot();
  const base = baseOf(config, args.global, env);

  const agents = await targetAgents(
    base,
    source,
    args.for === undefined ? undefined : list(args.for),
    config.skills.agents ?? [],
  );

  const sync = await syncSkills(
    base,
    await getSkills(source),
    agents,
    installCommand(args.global),
    args,
  );

  const lines = [
    ...syncedLines(sync),
    ...(args.global === true ? [`Installed under ${base}.`] : []),
  ];

  const result = planResult(sync.plan, sync.applied, {
    summary: lines.join("\n"),
    data: { agents, skills: sync.skills },
  });

  const next = [
    ...(result.next ?? []),
    ...(sync.applied.mode === "check" ? [] : await nextSteps(sync, source)),
  ];

  return {
    ...result,
    ...(result.error === undefined
      ? {}
      : { error: [result.error, ...syncedLines(sync)].join("\n") }),
    ...(next.length === 0 ? {} : { next }),
    ...(sync.unknown.length === 0
      ? {}
      : {
          warnings: [
            `This release does not ship ${sync.unknown.join(", ")}, and the copy has no record of who wrote it. Delete it if you did not add it.`,
          ],
        }),
  };
}

/** The oldest of `versions` that parse. */
const oldest = (versions: readonly string[]): string | undefined =>
  versions
    .filter((version) => compareVersions(version, version) === 0)
    .toSorted((a, b) => compareVersions(a, b) ?? 0)[0];

async function readSteps(root: string): Promise<UpgradeStepFile[]> {
  try {
    return await upgradeSteps(root);
  } catch (error) {
    if (error instanceof UpgradeStepError) {
      throw new CliError("invalid_input", error.message, { cause: error });
    }

    throw error;
  }
}

function checkedVersion(version: string, flag: "--from" | "--to"): string {
  if (compareVersions(version, version) === undefined) {
    throw new CliError(
      "invalid_value",
      `${flag} ${version} is not a version. Write it as 0.120.0 or 0.120.`,
      { flag },
    );
  }

  return version.replace(/^v/, "");
}

async function startVersion(config: ResolvedConfig): Promise<string> {
  const from = oldest(
    (await installedSkills(config.root, await skillNames())).flatMap(
      ({ version }) => (version === undefined ? [] : [version]),
    ),
  );

  if (from === undefined || compareVersions(from, VERSION) === 0) {
    throw new CliError(
      "input_required",
      `${from === undefined ? "No installed skill copy names a version" : `The installed skill copies are already at ${from}`}, so pass the version the app comes from, such as \`better-supabase skills steps --from 0.120.0\`. \`git log -p -- package.json\` shows it.`,
      { missing: ["--from"] },
    );
  }

  return from;
}

/** `path` relative to `root`, or absolute when it lies outside. */
function shownPath(root: string, path: string): string {
  const shown = display(root, path);

  return shown.startsWith("..") ? path.split(sep).join("/") : shown;
}

async function listSteps(
  config: ResolvedConfig,
  args: CliValues<typeof STEPS_ARGS>,
): Promise<CommandResult> {
  const root = args.source ?? skillsRoot();

  const from =
    args.from === undefined
      ? await startVersion(config)
      : checkedVersion(args.from, "--from");

  const to = args.to === undefined ? VERSION : checkedVersion(args.to, "--to");

  if ((compareVersions(to, VERSION) ?? 0) > 0) {
    throw new CliError(
      "invalid_value",
      `This is better-supabase ${VERSION}, which ships no steps to ${to}. Run \`npx better-supabase@${to} skills steps --from ${from}\`.`,
      { flag: "--to" },
    );
  }

  if ((compareVersions(from, to) ?? 0) > 0) {
    throw new CliError(
      "invalid_value",
      `--from ${from} is newer than ${to}. The steps only go up.`,
      { flag: "--from" },
    );
  }

  const steps = stepsBetween(await readSteps(root), from, to).map(
    ({ file, ...step }) => ({
      ...step,
      file: shownPath(config.root, join(root, file)),
    }),
  );

  const floor = minorOf(UPGRADE_FLOOR_RELEASE);
  const below = (compareVersions(from, floor) ?? 0) < 0;

  const heading =
    steps.length === 0
      ? `No upgrade step leads from ${below ? floor : from} to ${to}. Update the package and run \`better-supabase upgrade\`.`
      : `${String(steps.length)} upgrade ${steps.length === 1 ? "step" : "steps"} from ${from} to ${to}. Finish one before you start the next.`;

  const lines = steps.flatMap((step) => [
    "",
    `${step.from} to ${step.to}: ${step.file}`,
    ...Object.entries(step.breaking).map(([id, text]) => `  ${id}: ${text}`),
    ...step.codemods.map((command) => `  codemod: ${command}`),
  ]);

  return {
    code: 0,
    output: [heading, ...lines].join("\n"),
    data: { from, to, steps },
    ...(below
      ? {
          warnings: [
            `Upgrades start at ${floor}. Move the app from ${from} to ${floor} first with that release's CLI, \`npx better-supabase@${floor} upgrade\`, and apply its migrations.`,
          ],
        }
      : {}),
  };
}

export const skillsListCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("skills list"),
  args: LIST_ARGS,
  run: (args, { config, env }) => listSkills(config, args, env),
});

export const skillsInstallCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("skills install"),
  args: INSTALL_ARGS,
  lists: ["for"],
  completions: { for: () => Object.keys(AGENT_DIRS) },
  run: (args, { config, env }) => installSkills(config, args, env),
});

export const skillsStepsCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("skills steps"),
  args: STEPS_ARGS,
  runsWithInvalidConfig: true,
  run: (args, { config }) => listSteps(config, args),
});
