import { mkdir, rm, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import { runDbTest as runDbTestUnchecked } from "../../../src/cli/commands/pgtap.ts";
import { checkingData } from "../data-validator.ts";
import { FakeCluster, fakeStack } from "../fixtures/fake-cluster.ts";

const runDbTest = checkingData("db test", runDbTestUnchecked);

let root: string | undefined;

afterEach(async () => {
  if (root !== undefined) {
    await rm(root, { recursive: true, force: true });
    root = undefined;
  }
});

async function project(stdout: string) {
  const stack = await fakeStack(new FakeCluster());
  root = stack.root;
  const tests = join(stack.root, "supabase", "tests");
  await mkdir(tests, { recursive: true });
  await writeFile(join(tests, "setup.sql"), "");
  await writeFile(join(tests, "a.sql"), "");

  return stack.ctx({
    run: () => Promise.resolve({ code: 0, stdout, stderr: "" }),
  });
}

describe("db test", () => {
  it("summarizes a passing run", async () => {
    const ctx = await project("1..1\nok 1");

    const result = await runDbTest(
      { _: ["supabase/tests"], shards: "1", setup: "supabase/tests/setup.sql" },
      ctx,
    );

    expect(result.code).toBe(0);
    expect(result.output).toMatch(
      /^2 of 2 file\(s\) passed, 2 test\(s\), 1 shard\(s\) from postgres, in [\d.]+ s\.$/u,
    );
  });

  it("fails with check_failed and names the files", async () => {
    const ctx = await project("1..1\nnot ok 1 - nope");

    const result = await runDbTest(
      { _: [], shards: "2", from: "postgres" },
      ctx,
    );

    expect(result).toMatchObject({ code: 1, errorCode: "check_failed" });
    expect(result.output).toContain(
      "FAIL supabase/tests/a.sql: 1 test(s) failed",
    );
  });

  it("refuses a bad --shards or --from", async () => {
    const ctx = await project("1..1\nok 1");

    await expect(runDbTest({ _: [], shards: "0" }, ctx)).rejects.toThrow(
      "--shards takes a whole number",
    );
    await expect(runDbTest({ _: [], from: "disk" }, ctx)).rejects.toThrow(
      "--from takes auto, template, postgres, not disk",
    );
  });
});
