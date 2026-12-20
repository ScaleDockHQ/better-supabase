// Fails when AGENTS.md authored text outgrows its 6 KiB budget, when a nested
// AGENTS.md sits under .agents/ or .cursor/, when a relative link points to a
// missing file, or when AGENTS.md, CONTRIBUTING.md, a rule, a docs/agents page
// or an agent task names a `pnpm <script>` that package.json lacks or a
// `pnpm regen <name>` that scripts/artifact-registry.ts lacks. Also prints the
// total always-loaded guidance byte breakdown.
// Run with `node scripts/check-agent-docs.ts`.
import { spawnSync } from "node:child_process";
import { existsSync, globSync, lstatSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { exit } from "node:process";
import * as v from "valibot";

import { ARTIFACTS } from "./artifact-registry.ts";

/** Authored byte budget for root AGENTS.md (excluding managed blocks). */
export const AGENTS_BUDGET_BYTES = 6144;

const MANAGED_BLOCK = /<!-- BEGIN:[\w-]+ -->[\s\S]*?<!-- END:[\w-]+ -->/g;

/** Removes tool-managed blocks from AGENTS.md before measuring authored bytes. */
export const authoredAgentsText = (text: string): string =>
  text
    .replaceAll(MANAGED_BLOCK, "")
    .replaceAll(/\n{3,}/g, "\n\n")
    .trim();

/** True when a rule's YAML frontmatter sets `alwaysApply: true`. */
export const isAlwaysApplyRule = (text: string): boolean => {
  const match = /^---\r?\n([\s\S]*?)\r?\n---/.exec(text);

  return match !== null && /^alwaysApply:\s*true\b/m.test(match[1] ?? "");
};

export interface GuidanceEntry {
  readonly path: string;
  readonly bytes: number;
}

export interface AlwaysLoadedSummary {
  readonly agentsAuthoredBytes: number;
  readonly agentsTotalBytes: number;
  readonly alwaysApplyRules: readonly GuidanceEntry[];
  readonly nestedAgents: readonly GuidanceEntry[];
  readonly totalBytes: number;
  readonly totalAuthoredBytes: number;
}

/**
 * Computes the always-loaded guidance footprint across root docs, rules and
 * nested AGENTS.md files.
 */
export function alwaysLoadedSummary(
  files: Readonly<Record<string, string>>,
  nestedAgents: readonly GuidanceEntry[] = [],
): AlwaysLoadedSummary {
  const agents = files["AGENTS.md"] ?? "";
  const agentsTotalBytes = Buffer.byteLength(agents);
  const agentsAuthoredBytes = Buffer.byteLength(authoredAgentsText(agents));

  const alwaysApplyRules = Object.entries(files)
    .filter(
      ([path, text]) =>
        path.startsWith(".agents/rules/") &&
        path.endsWith(".mdc") &&
        isAlwaysApplyRule(text),
    )
    .map(([path, text]): GuidanceEntry => ({
      path,
      bytes: Buffer.byteLength(text),
    }))
    .toSorted((a, b) => a.path.localeCompare(b.path));

  const ruleBytes = alwaysApplyRules.reduce((sum, item) => sum + item.bytes, 0);
  const nestedBytes = nestedAgents.reduce((sum, item) => sum + item.bytes, 0);

  return {
    agentsAuthoredBytes,
    agentsTotalBytes,
    alwaysApplyRules,
    nestedAgents,
    totalBytes: agentsTotalBytes + ruleBytes + nestedBytes,
    totalAuthoredBytes: agentsAuthoredBytes + ruleBytes + nestedBytes,
  };
}

/** The script names a document runs as `pnpm <name>`, minus built-in commands. */
export const pnpmScripts = (text: string): string[] => {
  const builtIn = new Set([
    "install",
    "exec",
    "dlx",
    "add",
    "remove",
    "why",
    "view",
    "changeset",
    "run",
    "test",
    "build",
    "dev",
    "audit",
  ]);

  return [
    ...new Set(
      [...text.matchAll(/`pnpm ([a-z][\w:-]*)/g)]
        .map((match) => match[1] ?? "")
        .filter((name) => !builtIn.has(name)),
    ),
  ];
};

/** Pnpm commands that run the package script of the same name. */
const RUNS_SCRIPT = new Set(["run", "start", "stop", "restart", "test"]);

/**
 * The commands pnpm runs itself, read from `pnpm --help`: a root script with
 * one of these names runs only as `pnpm run <name>` (`pnpm catalog` manages
 * dependency catalogs).
 */
export const pnpmCommands = (help: string): Set<string> => {
  const section = help.split(/^Commands:$/m)[1]?.split(/^Options:$/m)[0] ?? "";

  return new Set(
    [...section.matchAll(/^ {2}([a-z][\w-]*)\s/gm)]
      .map((match) => match[1] ?? "")
      .filter((name) => !RUNS_SCRIPT.has(name)),
  );
};

/** The entry names a document passes to `pnpm regen`. */
export const regenNames = (text: string): string[] => [
  ...new Set(
    [...text.matchAll(/`pnpm regen ((?:[a-z][\w-]* ?)+)`/g)].flatMap((match) =>
      (match[1] ?? "").trim().split(" "),
    ),
  ),
];

/**
 * The repo-relative link targets of a Markdown document, anchors and code
 * blocks removed.
 */
export const localLinks = (text: string): string[] => {
  const withoutFences = text.replaceAll(/```[\s\S]*?```/g, "");

  return [
    ...withoutFences.matchAll(/\]\((?!https?:|#|mailto:)([^)#\s]+)/g),
  ].map((match) => match[1] ?? "");
};

export function problemsFor(
  files: Record<string, string>,
  scripts: ReadonlySet<string>,
  exists: (path: string) => boolean,
  entries: ReadonlySet<string> = new Set(),
  commands: ReadonlySet<string> = new Set(),
  nestedAgents: readonly GuidanceEntry[] = [],
): string[] {
  const problems: string[] = [];
  const agents = files["AGENTS.md"] ?? "";
  const authoredBytes = Buffer.byteLength(authoredAgentsText(agents));

  if (authoredBytes > AGENTS_BUDGET_BYTES) {
    problems.push(
      `AGENTS.md authored text is ${authoredBytes} bytes; the budget is ${AGENTS_BUDGET_BYTES}. Move detail to docs/agents.`,
    );
  }

  for (const nested of nestedAgents) {
    problems.push(
      `${nested.path} (${nested.bytes} bytes) is a nested AGENTS.md that auto-loads as an always-applied rule; rename it to FULL_GUIDE.md`,
    );
  }

  for (const [path, text] of Object.entries(files)) {
    const checkLinks =
      path === "AGENTS.md" ||
      path.startsWith(".agents/rules/") ||
      path.startsWith("docs/agents/") ||
      path.startsWith("scripts/agent-tasks/");

    if (checkLinks) {
      for (const link of localLinks(text)) {
        if (!exists(join(dirname(path), link))) {
          problems.push(`${path} links ${link}, which does not exist`);
        }
      }
    }

    for (const name of pnpmScripts(text)) {
      if (commands.has(name)) {
        problems.push(
          `${path} names \`pnpm ${name}\`, which runs pnpm's own command; write \`pnpm run ${name}\` or \`pnpm regen\``,
        );
      } else if (!scripts.has(name)) {
        problems.push(
          `${path} names \`pnpm ${name}\`, which package.json lacks`,
        );
      }
    }

    for (const name of regenNames(text)) {
      if (!entries.has(name)) {
        problems.push(
          `${path} names \`pnpm regen ${name}\`, which \`pnpm regen --list\` lacks`,
        );
      }
    }
  }

  return problems;
}

function findNestedAgents(): GuidanceEntry[] {
  const seen = new Set<string>();
  const candidates: string[] = [...globSync(".agents/**/AGENTS.md")];

  // Include non-symlinked files under .cursor/ (skip .cursor/skills -> ../.agents/skills).
  if (existsSync(".cursor")) {
    for (const entry of globSync(".cursor/**/AGENTS.md")) {
      const top = entry.split("/")[1];

      if (
        top !== undefined &&
        lstatSync(join(".cursor", top)).isSymbolicLink()
      ) {
        continue;
      }

      candidates.push(entry);
    }
  }

  return candidates
    .filter((path) => {
      if (seen.has(path)) {
        return false;
      }

      seen.add(path);

      return existsSync(path);
    })
    .map((path): GuidanceEntry => ({
      path,
      bytes: Buffer.byteLength(readFileSync(path, "utf-8")),
    }))
    .toSorted((a, b) => a.path.localeCompare(b.path));
}

function main(): void {
  const paths = [
    "AGENTS.md",
    "CONTRIBUTING.md",
    ...globSync(".agents/rules/*.mdc"),
    // `docs/agents/archive` keeps past audits as they were written.
    ...globSync("docs/agents/*.md"),
    ...globSync("scripts/agent-tasks/*.md"),
  ];

  const files = Object.fromEntries(
    paths.map((path) => [path, readFileSync(path, "utf-8")]),
  );

  const nestedAgents = findNestedAgents();

  const manifest = v.parse(
    v.looseObject({ scripts: v.record(v.string(), v.string()) }),
    JSON.parse(readFileSync("package.json", "utf-8")),
  );

  const help = spawnSync("pnpm", ["--help"], { encoding: "utf-8" }).stdout;
  const commands = pnpmCommands(help);

  if (commands.size === 0) {
    console.error(
      "check-agent-docs: `pnpm --help` listed no commands; update pnpmCommands.",
    );
    exit(1);
  }

  const summary = alwaysLoadedSummary(files, nestedAgents);

  const problems = problemsFor(
    files,
    new Set(Object.keys(manifest.scripts)),
    existsSync,
    new Set(ARTIFACTS.map((artifact) => artifact.name)),
    commands,
    nestedAgents,
  );

  const ruleList = summary.alwaysApplyRules
    .map((rule) => `${rule.path} (${rule.bytes} B)`)
    .join(", ");

  console.log(
    `Always-loaded guidance: AGENTS.md authored ${summary.agentsAuthoredBytes}/${AGENTS_BUDGET_BYTES} B (total ${summary.agentsTotalBytes} B), ${summary.alwaysApplyRules.length} alwaysApply rules [${ruleList}], ${summary.nestedAgents.length} nested AGENTS.md, total ${summary.totalBytes} B (${summary.totalAuthoredBytes} B authored + rules).`,
  );

  if (problems.length > 0) {
    console.error(problems.join("\n"));
    exit(1);
  }

  console.log("Agent docs are in budget and name real scripts.");
}

if (import.meta.main) {
  main();
}
