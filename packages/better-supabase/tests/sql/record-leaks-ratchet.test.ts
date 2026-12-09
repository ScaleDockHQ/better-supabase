import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { recordLeaks } from "../../src/cli/doctor/record-leaks.ts";
import { SQL_MODULES } from "../../src/sql/registry.ts";

/**
 * The block functions that tell another organization's record from a missing
 * one (doctor's BS125 check), counted per block in
 * `record-leaks-baseline.json`. A count may not grow, so a new function can't
 * add to it, and a lower count must be written down, so a converted block can't
 * slip back. `RECORD_LEAKS_UPDATE=1` writes the counts of this run.
 *
 * The counts read the "with every module" section of each block's golden file,
 * which the render golden tests keep equal to the render.
 */
const baselineFile = join(import.meta.dirname, "record-leaks-baseline.json");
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

function measure(): Record<string, number> {
  const counts: Record<string, number> = {};

  for (const module of Object.keys(SQL_MODULES).toSorted()) {
    const sql = section(module);
    const found = sql === undefined ? 0 : recordLeaks(sql).length;

    if (found > 0) {
      counts[module] = found;
    }
  }

  return counts;
}

describe("block functions that tell a foreign record from a missing one", () => {
  it("stays at the counts in record-leaks-baseline.json", () => {
    const now = measure();

    if (process.env["RECORD_LEAKS_UPDATE"] === "1") {
      writeFileSync(baselineFile, `${JSON.stringify(now, null, 2)}\n`);
    }

    // SAFETY: the baseline is this test's own file, written by `measure`.
    const baseline = JSON.parse(readFileSync(baselineFile, "utf-8")) as Record<
      string,
      number
    >;

    const modules = [
      ...new Set([...Object.keys(now), ...Object.keys(baseline)]),
    ];

    const grew = modules
      .filter((module) => (now[module] ?? 0) > (baseline[module] ?? 0))
      .map(
        (module) =>
          `${module}: ${String(now[module] ?? 0)} (baseline ${String(baseline[module] ?? 0)})`,
      );

    const fell = modules
      .filter((module) => (now[module] ?? 0) < (baseline[module] ?? 0))
      .map(
        (module) =>
          `${module}: ${String(now[module] ?? 0)} (baseline ${String(baseline[module] ?? 0)}); run with RECORD_LEAKS_UPDATE=1 to lower it`,
      );

    expect(grew, "guard each new function with recordGuard").toEqual([]);
    expect(fell, "write the lower count down").toEqual([]);
  });
});
