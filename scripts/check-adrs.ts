// Fails on merge-conflict markers in docs, on two ADR files with one number
// (in `docs/decisions` or `docs/decisions/archive` together), on an ADR that
// lacks its title, `- Status:` or `- Date:` line, and on a
// `docs/decisions/README.md` index that differs from the one `pnpm adrs`
// writes from the ADR files (scripts/build-adr-index.ts).
// Run with `node scripts/check-adrs.ts`.
import { readFileSync } from "node:fs";
import { exit } from "node:process";

import { ADR_DIR, ARCHIVE, adrPaths, INDEX_FILE } from "./adr-index.ts";
import { expectedIndex } from "./build-adr-index.ts";

const DIR = "docs/decisions";
const MARKER = /^(?:\s*)(?:\|{7}|<{7}|>{7})(?:\s|$)/m;

const files = adrPaths();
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

for (const path of files) {
  if (/^## Status\s*$/m.test(readFileSync(`${ADR_DIR}/${path}`, "utf-8"))) {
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

const index = expectedIndex();

problems.push(...index.problems);

if (
  index.text !== undefined &&
  readFileSync(INDEX_FILE, "utf-8") !== index.text
) {
  problems.push(`${DIR}/README.md is stale; run \`pnpm adrs\``);
}

if (problems.length > 0) {
  console.error(problems.join("\n"));
  exit(1);
}

const archived = files.filter((path) => path.startsWith(`${ARCHIVE}/`)).length;

console.log(
  `${files.length} ADRs indexed (${files.length - archived} active, ${archived} archived).`,
);
