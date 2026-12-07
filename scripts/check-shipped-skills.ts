// Validates the skills the package ships in `packages/better-supabase/skills`
// against the Agent Skills specification (agentskills.io, 2026-08-04) and this
// repo's token budgets. A skill's name and description load into every agent
// session, its `SKILL.md` body loads on activation, and a reference loads when
// the body links to it, so each layer has its own limit. A generated reference
// once reached 945 KB, which no agent can load. Run with
// `node scripts/check-shipped-skills.ts` (part of `pnpm check:skills`).
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { dirname, join, normalize, relative } from "node:path";
import { exit } from "node:process";

const SKILLS_DIR = "packages/better-supabase/skills";

/** The spec's limits on the frontmatter fields. */
export const SPEC = {
  nameMax: 64,
  descriptionMax: 1024,
  compatibilityMax: 500,
  bodyLines: 500,
  fields: new Set([
    "name",
    "description",
    "license",
    "compatibility",
    "metadata",
    "allowed-tools",
  ]),
} as const;

/** Tokens a `SKILL.md` body may hold: the spec recommends under 5,000. */
export const BODY_TOKENS = 5000;

/**
 * Skills whose body is over `BODY_TOKENS` today, with the ceiling they may not
 * grow past. Lower a ceiling when a body shrinks, and drop the entry once it
 * fits.
 */
export const BODY_CEILINGS = new Map([["better-supabase-api", 7000]]);

/** Tokens one bundled reference file may hold. */
export const REFERENCE_TOKENS = 8000;

/** About four characters per token for English prose and code. */
export function estimateTokens(text: string): number {
  return Math.ceil(text.length / 4);
}

const NAME = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;

export interface Frontmatter {
  readonly fields: ReadonlyMap<string, string>;
  readonly body: string;
}

/**
 * Splits a `SKILL.md` into its top-level frontmatter fields and its body. A
 * field's indented continuation lines (a folded value or `metadata` entries)
 * join its value.
 */
export function parseFrontmatter(text: string): Frontmatter | undefined {
  const match = /^---\r?\n([\s\S]*?)\r?\n---\r?\n?/.exec(text);

  if (!match) {
    return undefined;
  }

  const fields = new Map<string, string>();
  let current: string | undefined;

  for (const line of (match[1] ?? "").split(/\r?\n/)) {
    const field = /^([A-Za-z][\w-]*):\s*(.*)$/.exec(line);

    if (field?.[1] !== undefined) {
      current = field[1];
      fields.set(current, unquote(field[2] ?? ""));
    } else if (current !== undefined && /^\s+\S/.test(line)) {
      const before = fields.get(current) ?? "";
      const joined = `${before} ${line.trim()}`.replace(/^[>|][-+]? /, "");
      fields.set(current, joined.trim());
    }
  }

  return { fields, body: text.slice(match[0].length) };
}

function unquote(value: string): string {
  const trimmed = value.trim();

  return /^(["']).*\1$/.test(trimmed) ? trimmed.slice(1, -1) : trimmed;
}

/** The problems with one skill's frontmatter and body. */
export function checkSkillFile(directory: string, text: string): string[] {
  const parsed = parseFrontmatter(text);

  if (!parsed) {
    return ["SKILL.md has no YAML frontmatter between --- lines"];
  }

  const problems: string[] = [];
  const { fields, body } = parsed;
  const name = fields.get("name") ?? "";
  const description = fields.get("description") ?? "";
  const compatibility = fields.get("compatibility");

  for (const key of fields.keys()) {
    if (!SPEC.fields.has(key)) {
      problems.push(`frontmatter field "${key}" is not in the spec`);
    }
  }

  if (name.length === 0 || name.length > SPEC.nameMax || !NAME.test(name)) {
    problems.push(
      `name "${name}" must be 1 to ${String(SPEC.nameMax)} characters of a-z, 0-9 and single inner hyphens`,
    );
  }

  if (name !== directory) {
    problems.push(`name "${name}" differs from its folder "${directory}"`);
  }

  if (description.length === 0 || description.length > SPEC.descriptionMax) {
    problems.push(
      `description has ${String(description.length)} characters; the spec allows 1 to ${String(SPEC.descriptionMax)}`,
    );
  }

  if (
    compatibility !== undefined &&
    (compatibility.length === 0 || compatibility.length > SPEC.compatibilityMax)
  ) {
    problems.push(
      `compatibility has ${String(compatibility.length)} characters; the spec allows 1 to ${String(SPEC.compatibilityMax)}`,
    );
  }

  const lines = body.split("\n").length;

  if (lines > SPEC.bodyLines) {
    problems.push(
      `SKILL.md has ${String(lines)} body lines; keep it under ${String(SPEC.bodyLines)}`,
    );
  }

  const budget = BODY_CEILINGS.get(directory) ?? BODY_TOKENS;
  const tokens = estimateTokens(body);

  if (tokens > budget) {
    problems.push(
      `SKILL.md body is about ${String(tokens)} tokens; the budget is ${String(budget)}`,
    );
  }

  return problems;
}

/** Relative Markdown link targets in `text`, without anchors. */
export function relativeLinks(text: string): string[] {
  const links: string[] = [];

  for (const match of text.matchAll(/\]\(([^)\s]+)(?:\s+"[^"]*")?\)/g)) {
    const target = (match[1] ?? "").split("#")[0] ?? "";

    if (target && !/^[a-z][a-z0-9+.-]*:|^\/|^#/i.test(target)) {
      links.push(target);
    }
  }

  return links;
}

const walk = (dir: string): string[] =>
  readdirSync(dir).flatMap((entry) => {
    const path = join(dir, entry);

    return statSync(path).isDirectory() ? walk(path) : [path];
  });

/**
 * The problems with one skill folder: its `SKILL.md`, the reference budget,
 * links that point at no file, and bundled files no link reaches.
 */
export function checkSkill(root: string): string[] {
  const directory = relative(dirname(root), root);
  const skillFile = join(root, "SKILL.md");

  if (!existsSync(skillFile)) {
    return [`${skillFile} is missing`];
  }

  const problems = checkSkillFile(
    directory,
    readFileSync(skillFile, "utf-8"),
  ).map((problem) => `${skillFile}: ${problem}`);

  const files = walk(root).filter((file) => file.endsWith(".md"));
  const reached = new Set([normalize(skillFile)]);
  const queue = [normalize(skillFile)];

  for (let file = queue.shift(); file !== undefined; file = queue.shift()) {
    for (const link of relativeLinks(readFileSync(file, "utf-8"))) {
      const target = normalize(join(dirname(file), decodeURI(link)));

      if (!existsSync(target)) {
        problems.push(`${file}: the link ${link} points at no file`);
      } else if (target.endsWith(".md") && !reached.has(target)) {
        reached.add(target);
        queue.push(target);
      }
    }
  }

  for (const file of files) {
    const path = normalize(file);

    if (path === normalize(skillFile)) {
      continue;
    }

    if (!reached.has(path)) {
      problems.push(`${file}: no link from SKILL.md reaches it`);
    }

    const tokens = estimateTokens(readFileSync(file, "utf-8"));

    if (tokens > REFERENCE_TOKENS) {
      problems.push(
        `${file}: about ${String(tokens)} tokens; a reference may hold ${String(REFERENCE_TOKENS)}`,
      );
    }
  }

  return problems;
}

if (import.meta.main) {
  const skills = readdirSync(SKILLS_DIR)
    .map((name) => join(SKILLS_DIR, name))
    .filter((path) => statSync(path).isDirectory());

  const problems = skills.flatMap(checkSkill);

  if (problems.length > 0) {
    console.error(problems.join("\n"));
    exit(1);
  }

  console.log(`Checked ${String(skills.length)} shipped skills.`);
}
