import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import {
  defaultShards,
  queueOrder,
  setupFiles,
  testFiles,
} from "../../../src/cli/pgtap/runner.ts";

let root: string | undefined;

afterEach(async () => {
  if (root !== undefined) {
    await rm(root, { recursive: true, force: true });
    root = undefined;
  }
});

describe("defaultShards", () => {
  it("takes half the cores, from one to four", () => {
    expect(defaultShards(1)).toBe(1);
    expect(defaultShards(4)).toBe(2);
    expect(defaultShards(16)).toBe(4);
  });
});

describe("testFiles", () => {
  it("finds .sql and .pg files in sorted order", async () => {
    root = await mkdtemp(join(tmpdir(), "bsb-pgtap-"));
    await mkdir(join(root, "tests", "nested"), { recursive: true });
    await writeFile(join(root, "tests", "b.sql"), "");
    await writeFile(join(root, "tests", "000_setup.sql"), "");
    await writeFile(join(root, "tests", "nested", "a.pg"), "");
    await writeFile(join(root, "tests", "notes.md"), "");

    expect(await testFiles(root, ["tests", "tests/b.sql"])).toEqual([
      "tests/000_setup.sql",
      "tests/b.sql",
      "tests/nested/a.pg",
    ]);
  });

  it("fails for a path that does not exist", async () => {
    root = await mkdtemp(join(tmpdir(), "bsb-pgtap-"));

    await expect(testFiles(root, ["missing"])).rejects.toThrow(
      "does not exist",
    );
  });
});

describe("setupFiles", () => {
  const files = ["t/000_helpers.sql", "t/a.sql", "t/b.sql"];

  it("defaults to the files named 000_*", () => {
    expect(setupFiles(files, undefined)).toEqual(["t/000_helpers.sql"]);
  });

  it("takes the named files instead", () => {
    expect(setupFiles(files, ["t/b.sql"])).toEqual(["t/b.sql"]);
  });
});

describe("queueOrder", () => {
  it("puts the slowest first and unknown files at the median", () => {
    expect(
      queueOrder(["a", "b", "c", "d"], { a: 100, b: 5000, c: 300 }),
    ).toEqual(["b", "c", "d", "a"]);
  });
});
