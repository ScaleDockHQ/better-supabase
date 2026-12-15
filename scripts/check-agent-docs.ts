// Fails when AGENTS.md outgrows its budget, links a file that does not exist,
// or when AGENTS.md, CONTRIBUTING.md, a rule or a docs/agents page names a
// `pnpm <script>` that package.json does not define or a `pnpm regen <name>`
// that scripts/artifact-registry.ts lacks. Run with
// `node scripts/check-agent-docs.ts`.
import { spawnSync } from "node:child_process";
import { existsSync, globSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { exit } from "node:process";
import * as v from "valibot";

import { ARTIFACTS } from "./artifact-registry.ts";

export const AGENTS_BUDGET_BYTES = 16_000;

/** The documents whose relative links are checked. */
const LINKED = ["AGENTS.md", "docs/agents/commands.md"];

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

/** The repo-relative link targets of a Markdown document, anchors removed. */
export const localLinks = (text: string): string[] =>
  [...text.matchAll(/\]\((?!https?:|#|mailto:)([^)#\s]+)/g)].map(
    (match) => match[1] ?? "",
  );

export function problemsFor(
  files: Record<string, string>,
  scripts: ReadonlySet<string>,
  exists: (path: string) => boolean,
  entries: ReadonlySet<string> = new Set(),
  commands: ReadonlySet<string> = new Set(),
): string[] {
  const problems: string[] = [];
  const agents = files["AGENTS.md"] ?? "";

  if (Buffer.byteLength(agents) > AGENTS_BUDGET_BYTES) {
    problems.push(
      `AGENTS.md is ${Buffer.byteLength(agents)} bytes; the budget is ${AGENTS_BUDGET_BYTES}. Move detail to docs/agents.`,
    );
  }

  for (const [path, text] of Object.entries(files)) {
    // Links are checked in the documents written for readers.
    const links = LINKED.includes(path) ? localLinks(text) : [];

    for (const link of links) {
      if (!exists(join(dirname(path), link))) {
        problems.push(`${path} links ${link}, which does not exist`);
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

function main(): void {
  const paths = [
    ...LINKED,
    "CONTRIBUTING.md",
    ...globSync(".agents/rules/*.mdc"),
    // `docs/agents/archive` keeps past audits as they were written.
    ...globSync("docs/agents/*.md").filter((path) => !LINKED.includes(path)),
  ];

  const files = Object.fromEntries(
    paths.map((path) => [path, readFileSync(path, "utf-8")]),
  );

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

  const problems = problemsFor(
    files,
    new Set(Object.keys(manifest.scripts)),
    existsSync,
    new Set(ARTIFACTS.map((artifact) => artifact.name)),
    commands,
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
