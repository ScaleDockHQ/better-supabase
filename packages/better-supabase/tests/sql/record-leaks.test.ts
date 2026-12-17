import { readdirSync, readFileSync } from "node:fs";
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
 * the helpers in `src/sql/record-guard.ts` (`loadRecord`,
 * `loadRecordUnguarded`, `requireTouched`, `whenUntouched`, `whenAbsent`,
 * `requireRow` and `branchOnFound`), so every such check names its guard or its
 * reason. Only that file writes `if not found then`.
 */
const sqlSource = join(import.meta.dirname, "../../src/sql");

describe("emitters that branch on a bare `if not found then`", () => {
  it("are none: use a helper from sql/record-guard.ts", () => {
    const bare: string[] = [];

    for (const entry of readdirSync(sqlSource, {
      recursive: true,
      withFileTypes: true,
    })) {
      if (!entry.isFile() || !entry.name.endsWith(".ts")) {
        continue;
      }

      const file = join(entry.parentPath, entry.name);
      const name = file.slice(sqlSource.length + 1);

      if (name === "record-guard.ts") {
        continue;
      }

      const lines = readFileSync(file, "utf-8").split("\n");

      for (const [index, line] of lines.entries()) {
        if (line.includes("if not found then")) {
          bare.push(`${name}:${String(index + 1)}`);
        }
      }
    }

    expect({
      "use a helper from sql/record-guard.ts": bare.toSorted(),
    }).toEqual({ "use a helper from sql/record-guard.ts": [] });
  });
});
