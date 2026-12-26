// Fails when a release declares a breaking change and the consumer skill has no
// upgrade step for it. A changeset declares one with a sentence that starts
// with "Breaking" or a paragraph that starts with "To migrate", as the
// changelog has done since 0.95. Each pending one needs an entry with its file
// name in `packages/better-supabase/skills/better-supabase/upgrades/
// <from>-to-<to>/instructions.md`, and each released section needs a step for
// its minor. It also checks every step's frontmatter, sections, codemods and
// its row in `references/upgrading.md`. The workflow is in
// `.agents/rules/maintainer-skills.mdc`.
// Run with `node scripts/check-upgrade-steps.ts` (part of `pnpm check:skills`).
import { assembleReleasePlan } from "@changesets/assemble-release-plan";
import { readConfig } from "@changesets/config";
import { readPreState } from "@changesets/pre";
import { readChangesets } from "@changesets/read";
import { getPackages } from "@manypkg/get-packages";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { cwd, exit } from "node:process";

import type { UpgradeStepFile } from "../packages/better-supabase/src/cli/skills/upgrade-steps.ts";

import { findSpec } from "../packages/better-supabase/src/cli/core/manifest.ts";
import { compareVersions } from "../packages/better-supabase/src/cli/peers.ts";
import {
  minorOf,
  UPGRADES_DIR,
  upgradeSteps,
} from "../packages/better-supabase/src/cli/skills/upgrade-steps.ts";
import { UPGRADE_FLOOR_RELEASE } from "../packages/better-supabase/src/sql/upgrade-floor.ts";

const LIBRARY = "better-supabase";
const PACKAGE = "packages/better-supabase";
const REFERENCE = "better-supabase/references/upgrading.md";
const GUIDE = ".agents/rules/maintainer-skills.mdc";

/**
 * How a changeset or changelog section declares a breaking change: a sentence,
 * list item, bold lead or heading that starts with "Breaking", "is breaking",
 * or a paragraph that starts with "To migrate".
 */
const BREAKING =
  /(?:^|[.:]\s+|\*\*|#\s+|-\s+)Breaking\b|\b(?:is|are) (?:a )?breaking\b|(?:^|\.)\s*To migrate\b/m;

/** Whether `text` declares a breaking change. */
export const declaresBreaking = (text: string): boolean => BREAKING.test(text);

/** The released versions in `changelog`, newest first, with their text. */
export function changelogSections(
  changelog: string,
): { readonly version: string; readonly text: string }[] {
  return changelog
    .split(/^## /m)
    .slice(1)
    .map((section) => {
      const end = section.indexOf("\n");

      return {
        version: section.slice(0, end).trim(),
        text: section.slice(end),
      };
    });
}

/** Released minors since the upgrade floor that declare a breaking change. */
export function breakingMinors(changelog: string): string[] {
  const floor = minorOf(UPGRADE_FLOOR_RELEASE);

  return [
    ...new Set(
      changelogSections(changelog)
        .filter(
          ({ version, text }) =>
            (compareVersions(minorOf(version), floor) ?? 0) > 0 &&
            declaresBreaking(text),
        )
        .map(({ version }) => minorOf(version)),
    ),
  ];
}

export interface PendingChangeset {
  readonly id: string;
  readonly summary: string;
  readonly releases: readonly {
    readonly name: string;
    readonly type: string;
  }[];
}

export interface StepSources {
  readonly steps: readonly UpgradeStepFile[];
  readonly changelog: string;
  readonly changesets: readonly PendingChangeset[];
  /** The version in package.json. */
  readonly current: string;
  /** The version the pending changesets release; `current` when none does. */
  readonly next: string;
}

const template = (id: string, from: string, to: string): string =>
  [
    `Add it to ${PACKAGE}/skills/${UPGRADES_DIR}/${from}-to-${to}/instructions.md:`,
    "",
    "---",
    `from: "${from}"`,
    `to: "${to}"`,
    "breaking:",
    `  ${id}: "One sentence that says what changed."`,
    "codemods: []",
    "---",
    "",
    `# ${from} to ${to}`,
    "",
    `## ${id}`,
    "",
    "What to look for, what to change it to, and what to do before the migration.",
    "",
    `Then add the step's row to ${PACKAGE}/skills/${REFERENCE}. See ${GUIDE}.`,
  ].join("\n");

/** Breaking changes, released or pending, that no upgrade step covers. */
export function missingSteps({
  steps,
  changelog,
  changesets,
  current,
  next,
}: StepSources): string[] {
  const byMinor = new Map(steps.map((step) => [step.to, step]));
  const from = minorOf(current);
  const to = minorOf(next);

  const released = breakingMinors(changelog)
    .filter((minor) => !byMinor.has(minor))
    .map(
      (minor) =>
        `CHANGELOG.md declares a breaking change in ${minor}, and no upgrade step leads to it. Add ${UPGRADES_DIR}/<previous minor>-to-${minor}/instructions.md. See ${GUIDE}.`,
    );

  const pending = changesets.flatMap(({ id, summary, releases }) => {
    const release = releases.find(({ name }) => name === LIBRARY);

    if (release === undefined || !declaresBreaking(summary)) {
      return [];
    }

    if (release.type === "patch" || release.type === "none") {
      return [
        `.changeset/${id}.md declares a breaking change as a ${release.type}. A breaking change ships in a minor while the version is 0.x, so set "${LIBRARY}": minor.`,
      ];
    }

    return byMinor.get(to)?.breaking[id] === undefined
      ? [
          `.changeset/${id}.md declares a breaking change, and the step to ${to} has no "${id}" entry. ${template(id, from, to)}`,
        ]
      : [];
  });

  const early = steps
    .filter((step) => (compareVersions(step.to, to) ?? 0) > 0)
    .map(
      (step) =>
        `${step.file}: no pending changeset releases ${step.to}; the next release is ${next}`,
    );

  return [...released, ...pending, ...early];
}

/**
 * The problems with one step's file: a change without a section, a codemod the
 * CLI doesn't have, or a missing row in the reference.
 */
export function stepProblems(
  step: UpgradeStepFile,
  text: string,
  reference: string,
): string[] {
  const link = `../${step.file.replace(/^better-supabase\//, "")}`;
  const row = reference.split("\n").find((line) => line.includes(`(${link})`));
  const ids = Object.keys(step.breaking);
  const problems: string[] = [];

  if ((compareVersions(step.from, step.to) ?? 0) >= 0) {
    problems.push(`${step.from} is not older than ${step.to}`);
  }

  for (const id of ids) {
    if (!text.split(/\r?\n/).includes(`## ${id}`)) {
      problems.push(`has no "## ${id}" section`);
    }
  }

  for (const command of step.codemods) {
    const name = /^better-supabase codemod ([a-z-]+)(?: |$)/.exec(command)?.[1];

    if (name === undefined || findSpec(["codemod", name]) === undefined) {
      problems.push(`"${command}" is not a better-supabase codemod`);
    }
  }

  if (row === undefined) {
    problems.push(`${REFERENCE} has no row that links ${link}`);
  } else {
    for (const id of ids) {
      if (!row.includes(`\`${id}\``)) {
        problems.push(`its row in ${REFERENCE} does not name \`${id}\``);
      }
    }
  }

  return problems.map((problem) => `${step.file}: ${problem}`);
}

const main = async (): Promise<void> => {
  const root = cwd();
  const skills = join(root, PACKAGE, "skills");
  const read = (path: string): string => readFileSync(path, "utf-8");
  const packages = await getPackages(root);
  const { config, errors } = await readConfig(root, packages);

  if (config === undefined) {
    throw new Error(`invalid .changeset/config.json\n${errors.join("\n")}`);
  }

  const library = packages.packages.find(
    ({ packageJson }) => packageJson.name === LIBRARY,
  );

  if (library === undefined) {
    throw new Error(`no ${LIBRARY} package in the workspace`);
  }

  const changesets = await readChangesets(root);

  const plan = assembleReleasePlan(
    changesets,
    packages,
    config,
    await readPreState(root),
  );

  const current = library.packageJson.version;
  const steps = await upgradeSteps(skills);
  const reference = read(join(skills, REFERENCE));

  const problems = [
    ...steps.flatMap((step) =>
      stepProblems(step, read(join(skills, step.file)), reference),
    ),
    ...missingSteps({
      steps,
      changelog: read(join(root, PACKAGE, "CHANGELOG.md")),
      changesets,
      current,
      next:
        plan.releases.find(({ name }) => name === LIBRARY)?.newVersion ??
        current,
    }),
  ];

  if (problems.length > 0) {
    console.error(problems.join("\n\n"));
    exit(1);
  }

  console.log(
    `Checked ${String(steps.length)} upgrade steps and ${String(changesets.length)} changesets.`,
  );
};

if (import.meta.main) {
  await main();
}
