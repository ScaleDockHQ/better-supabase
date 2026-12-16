import { readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { recordLeaks } from "../../src/cli/doctor/record-leaks.ts";
import { SQL_MODULES } from "../../src/sql/registry.ts";

/**
 * No block function tells another organization's record from a missing one
 * (doctor's BS125 check). The test reads the "with every module" section of
 * each block's golden file, which the render golden tests keep equal to the
 * render, so a new or changed function that gives a caller without read access
 * another answer than a missing id fails here.
 */
const golden = join(import.meta.dirname, "__golden__");

function section(module: string): string | undefined {
  let text: string;

  try {
    text = readFileSync(join(golden, `${module}.sql`), "utf-8");
  } catch {
    return undefined;
  }

  const start = text.indexOf("-- ==== with every module: schema");

  if (start === -1) {
    return undefined;
  }

  const end = text.indexOf("\n-- ==== ", start + 1);

  return text.slice(start, end === -1 ? undefined : end);
}

describe("block functions that tell a foreign record from a missing one", () => {
  it("finds none in any block", () => {
    const found = Object.keys(SQL_MODULES)
      .toSorted()
      .flatMap((module) => {
        const sql = section(module);

        return sql === undefined
          ? []
          : recordLeaks(sql).map(
              (leak) => `${module}: ${JSON.stringify(leak)}`,
            );
      });

    expect(found, "guard each new function with recordGuard").toEqual([]);
  });
});

/**
 * A function that loads a record by id and branches on `not found` goes through
 * `loadRecord` (`src/sql/record-guard.ts`), which takes the guard in the same
 * call. The emitters that still write `if not found then` by hand are counted
 * per file in `bare-not-found-baseline.json`. A higher count is a new bare
 * lookup: use `loadRecord`. A lower one fails until `UPDATE_PRACTICES=1`
 * records it, so a migrated site stays migrated.
 */
const baselineFile = join(import.meta.dirname, "bare-not-found-baseline.json");
const sqlSource = join(import.meta.dirname, "../../src/sql");

const BARE = /if not found then/g;

function bareCounts(): Record<string, number> {
  const counts: Record<string, number> = {};

  for (const entry of readdirSync(sqlSource, {
    recursive: true,
    withFileTypes: true,
  })) {
    if (!entry.isFile() || !entry.name.endsWith(".ts")) {
      continue;
    }

    const file = join(entry.parentPath, entry.name);
    const name = file.slice(sqlSource.length + 1);

    // The helper writes the one `not found` branch that every migrated site shares.
    if (name === "record-guard.ts") {
      continue;
    }

    const found = readFileSync(file, "utf-8").match(BARE)?.length ?? 0;

    if (found > 0) {
      counts[name] = found;
    }
  }

  return Object.fromEntries(
    Object.entries(counts).toSorted(([a], [b]) => a.localeCompare(b)),
  );
}

describe("emitters that branch on a bare `if not found then`", () => {
  const now = bareCounts();

  if (process.env["UPDATE_PRACTICES"] === "1") {
    writeFileSync(baselineFile, `${JSON.stringify(now, null, 2)}\n`);
  }

  // SAFETY: the baseline is this test's own file, written by `bareCounts`.
  const baseline = JSON.parse(readFileSync(baselineFile, "utf-8")) as Record<
    string,
    number
  >;

  const files = [...new Set([...Object.keys(now), ...Object.keys(baseline)])];

  const line = (file: string): string =>
    `${file}: ${String(now[file] ?? 0)} (baseline ${String(baseline[file] ?? 0)})`;

  it("adds none: load the record with loadRecord", () => {
    const grown = files.filter(
      (file) => (now[file] ?? 0) > (baseline[file] ?? 0),
    );

    expect({
      "grew, use loadRecord from sql/record-guard.ts": grown.map(line),
    }).toEqual({ "grew, use loadRecord from sql/record-guard.ts": [] });
  });

  it("holds the baseline exact", () => {
    const fixed = files.filter(
      (file) => (now[file] ?? 0) < (baseline[file] ?? 0),
    );

    expect({ "fixed, run `UPDATE_PRACTICES=1`": fixed.map(line) }).toEqual({
      "fixed, run `UPDATE_PRACTICES=1`": [],
    });
  });
});
