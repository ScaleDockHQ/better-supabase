import { readFileSync } from "node:fs";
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
