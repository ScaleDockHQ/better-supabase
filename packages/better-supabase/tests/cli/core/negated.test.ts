import { readdir, readFile } from "node:fs/promises";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { dbDiffCommand } from "../../../src/cli/commands/db.ts";
import { dbResetCommand } from "../../../src/cli/commands/reset.ts";
import { upgradeCommand } from "../../../src/cli/commands/upgrade.ts";
import { parseCommandArgs } from "../../../src/cli/core/command.ts";
import { negatedFlag } from "../../../src/cli/core/negated.ts";
import { cacheOf } from "../../../src/cli/sql/render-cache.ts";

const SRC = join(import.meta.dirname, "../../../src/cli");

async function sources(dir: string): Promise<string[]> {
  const entries = await readdir(dir, { recursive: true, withFileTypes: true });

  return entries
    .filter((entry) => entry.isFile() && entry.name.endsWith(".ts"))
    .map((entry) => join(entry.parentPath, entry.name));
}

describe("negatedFlag", () => {
  it("sees --no-* flags the way citty parses them on the run path", () => {
    expect(
      negatedFlag(parseCommandArgs(dbResetCommand, ["--no-seed"]), "seed"),
    ).toBe(true);
    expect(
      negatedFlag(
        parseCommandArgs(dbDiffCommand, ["--no-strict-coverage"]),
        "strict-coverage",
      ),
    ).toBe(true);
    expect(cacheOf(parseCommandArgs(upgradeCommand, ["--no-cache"]))).toEqual({
      cache: false,
    });
    expect(cacheOf(parseCommandArgs(upgradeCommand, []))).toEqual({
      cache: true,
    });
    expect(negatedFlag({ "no-seed": true }, "seed")).toBe(true);
    expect(negatedFlag({}, "seed")).toBe(false);
  });

  it("is the only reader of a no- prefixed flag in the CLI", async () => {
    const readers: string[] = [];

    for (const file of await sources(SRC)) {
      if (/\b(?:args|flags)\["no-/.test(await readFile(file, "utf-8"))) {
        readers.push(file.slice(SRC.length + 1));
      }
    }

    expect(readers).toEqual([]);
  });
});
