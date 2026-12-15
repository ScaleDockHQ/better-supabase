/**
 * Writes the index in `docs/decisions/README.md` from the ADR files: one row
 * per ADR with its link, its `- Summary:` line (or its title), status and date,
 * active ADRs first and `archive/` under its own heading. The hand-written text
 * above the marker line stays. `pnpm adrs` writes it, `pnpm adrs:check` (run by
 * `pnpm check:adrs`) fails when it is stale.
 *
 * The output depends on `docs/decisions/*.md` and
 * `docs/decisions/archive/*.md`. After a merge that touched ADR files, run
 * `pnpm adrs` again.
 */
import { readFileSync, writeFileSync } from "node:fs";
import { argv, exit } from "node:process";

import {
  adrPaths,
  INDEX_FILE,
  MARKER,
  parseAdr,
  readIntro,
  renderIndex,
} from "./adr-index.ts";

/** The README as it should be, or the problems that block rendering it. */
export const expectedIndex = (): { text?: string; problems: string[] } => {
  const problems: string[] = [];
  const adrs = adrPaths().map((path) => parseAdr(path, problems));
  const intro = readIntro(readFileSync(INDEX_FILE, "utf-8"));

  if (intro === undefined) {
    problems.push(`docs/decisions/README.md must contain the line ${MARKER}`);
  }

  return problems.length > 0 || intro === undefined
    ? { problems }
    : { text: `${intro}${renderIndex(adrs)}`, problems };
};

if (import.meta.main) {
  const { text, problems } = expectedIndex();

  if (text === undefined) {
    console.error(problems.join("\n"));
    exit(1);
  }

  if (argv.includes("--check")) {
    if (readFileSync(INDEX_FILE, "utf-8") !== text) {
      console.error(
        "build-adr-index: docs/decisions/README.md is stale; run `pnpm adrs`.",
      );
      exit(1);
    }

    console.log("build-adr-index: docs/decisions/README.md is current.");
  } else {
    writeFileSync(INDEX_FILE, text);
    console.log("build-adr-index: wrote docs/decisions/README.md.");
  }
}
