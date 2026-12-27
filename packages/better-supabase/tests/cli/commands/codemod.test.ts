import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { CODEMODS } from "../../../src/cli/codemod.ts";
import {
  codemodCommand,
  runCodemod as runCodemodUnchecked,
} from "../../../src/cli/commands/codemod.ts";
import { parseCommandArgs } from "../../../src/cli/core/command.ts";
import { CliError } from "../../../src/cli/core/errors.ts";
import { findSpec } from "../../../src/cli/core/manifest.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { checkingData } from "../data-validator.ts";
import { usageError } from "../fixtures/usage.ts";

const runCodemod = checkingData("codemod adopt-names", runCodemodUnchecked);

const READS = "await Promise.all([db.customers.list(), db.orders.count()]);\n";

describe("runCodemod", () => {
  let root: string;

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "bsb-codemod-"));
    await mkdir(join(root, "src/lib"), { recursive: true });
    await mkdir(join(root, "node_modules/x"), { recursive: true });
    await writeFile(join(root, "src/lib/reads.ts"), READS);
    await writeFile(join(root, "src/lib/other.ts"), "export const a = 1;\n");
    await writeFile(join(root, "src/types.d.ts"), READS);
    await writeFile(join(root, "node_modules/x/index.js"), READS);
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  const codemod = (argv: string[]) =>
    runCodemod(
      resolveConfig({}, root),
      // SAFETY: every codemod subcommand declares the same args, so any one parses `argv`.
      parseCommandArgs(codemodCommand("read-many"), argv),
    );

  it("has a subcommand for every registered codemod", () => {
    expect(
      findSpec(["codemod"])?.subcommands?.map((spec) => spec.name),
    ).toEqual(Object.keys(CODEMODS));
  });

  it("asks for a known codemod", async () => {
    expect(await usageError(() => codemod([]))).toContain(
      "Name a codemod:\n  adopt-names",
    );
    expect(await usageError(() => codemod(["naming"]))).toContain(
      'Unknown codemod "naming"',
    );
  });

  it("asks audit-statement for a table", async () => {
    expect(await usageError(() => codemod(["audit-statement"]))).toContain(
      "Name at least one table",
    );
  });

  it("lists the lines a codemod leaves for review, skipping dependencies and declarations", async () => {
    const result = await codemod(["read-many"]);

    expect(result.code).toBe(0);
    expect(result.output).toContain("Nothing to change in 2 files.");
    expect(result.output).toContain("Check these by hand:");
    expect(result.output).toContain("src/lib/reads.ts:1:");
    expect(result.output).not.toContain("node_modules");
    expect(result.output).not.toContain("types.d.ts");
    expect(result.data).toMatchObject({ codemod: "read-many" });
    expect(await readFile(join(root, "src/lib/reads.ts"), "utf-8")).toBe(READS);
  });

  it("reads only the paths it is given", async () => {
    expect((await codemod(["read-many", "src/lib/other.ts"])).output).toBe(
      "Nothing to change in 1 files.",
    );
    expect((await codemod(["read-many", "missing"])).output).toBe(
      "Nothing to change in 0 files.",
    );
  });

  it("skips a nested checkout, such as a linked git worktree", async () => {
    const worktree = join(root, ".claude/worktrees/feature");
    await mkdir(join(worktree, "src"), { recursive: true });
    await writeFile(join(worktree, ".git"), "gitdir: /elsewhere\n");
    await writeFile(join(worktree, "src/reads.ts"), READS);

    const result = await codemod(["read-many"]);

    expect(result.output).not.toContain("worktrees");
    expect(result.output).toContain("Nothing to change in 2 files.");
  });

  it("fails a project codemod with config_invalid when the config did not load", async () => {
    await expect(
      runCodemod(
        resolveConfig({}, root),
        parseCommandArgs(codemodCommand("adopt-names"), [
          "adopt-names",
          "--table",
          "tags.tags",
        ]),
        undefined,
        undefined,
        new CliError("config_invalid", "bad config"),
      ),
    ).rejects.toMatchObject({ code: "config_invalid" });
  });

  it("runs a source codemod while the config does not load", async () => {
    const result = await runCodemod(
      resolveConfig({}, root),
      parseCommandArgs(codemodCommand("read-many"), ["read-many"]),
      undefined,
      undefined,
      new CliError("config_invalid", "bad config"),
    );

    expect(result.code).toBe(0);
    expect(result.output).toContain("src/lib/reads.ts:1:");
  });
});
