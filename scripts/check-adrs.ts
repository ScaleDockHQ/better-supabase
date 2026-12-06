// Fails on merge-conflict markers in docs, on two ADR files with one number
// (in `docs/decisions` or `docs/decisions/archive` together), on an ADR that
// `docs/decisions/README.md` does not index at its path, and on an ADR whose
// status is not one `- Status:` line under the title.
// Run with `node scripts/check-adrs.ts`.
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { exit } from "node:process";

const DIR = "docs/decisions";
const ARCHIVE = "archive";
const MARKER = /^(?:\s*)(?:\|{7}|<{7}|>{7})(?:\s|$)/m;
const STATUS = /^- Status: \S/m;

const isAdr = (name: string): boolean =>
  /^\d{4}-.+\.md$/.test(name) && !name.startsWith("0000-");

const active = readdirSync(DIR).filter(isAdr);

const archived = existsSync(`${DIR}/${ARCHIVE}`)
  ? readdirSync(`${DIR}/${ARCHIVE}`).filter(isAdr)
  : [];

// Paths relative to DIR, which is how the index links them.
const files = [...active, ...archived.map((name) => `${ARCHIVE}/${name}`)];

const problems: string[] = [];

const seen = new Map<string, string>();

for (const path of files) {
  const number = path.replace(`${ARCHIVE}/`, "").slice(0, 4);
  const first = seen.get(number);

  if (first) {
    problems.push(`ADR ${number} is used by ${first} and ${path}`);
  }

  seen.set(number, path);
}

const readme = readFileSync(`${DIR}/README.md`, "utf-8");

for (const path of files) {
  if (!readme.includes(`](${path})`)) {
    problems.push(`${DIR}/README.md does not link ${path}`);
  }
}

const linked = new Set<string>();

for (const line of readme.split("\n")) {
  if (!line.startsWith("|")) {
    continue;
  }

  const link = /^\| \[(\d{4})\]\(([^)]+)\)/.exec(line);

  if (link?.[1] && link[2]) {
    if (linked.has(link[1])) {
      problems.push(`${DIR}/README.md lists ${link[1]} twice`);
    }

    if (!existsSync(`${DIR}/${link[2]}`)) {
      problems.push(`${DIR}/README.md links ${link[2]}, which does not exist`);
    }

    linked.add(link[1]);
  } else if (/^\|\s+\|/.test(line) || /^\| =+\s/.test(line)) {
    problems.push(
      `${DIR}/README.md has a stray row: ${line.slice(0, 40).trim()}`,
    );
  }
}

for (const path of files) {
  const text = readFileSync(`${DIR}/${path}`, "utf-8");
  const head = text.split("\n## ")[0] ?? "";

  if (!STATUS.test(head)) {
    problems.push(
      `${DIR}/${path} needs a "- Status: ..." line before its first section`,
    );
  }

  if (/^## Status\s*$/m.test(text)) {
    problems.push(
      `${DIR}/${path} has a "## Status" heading; use the "- Status:" line`,
    );
  }
}

for (const path of [
  "AGENTS.md",
  `${DIR}/README.md`,
  ...files.map((name) => `${DIR}/${name}`),
]) {
  if (MARKER.test(readFileSync(path, "utf-8"))) {
    problems.push(`${path} contains a merge-conflict marker`);
  }
}

if (problems.length > 0) {
  console.error(problems.join("\n"));
  exit(1);
}

console.log(
  `${files.length} ADRs indexed (${active.length} active, ${archived.length} archived).`,
);
