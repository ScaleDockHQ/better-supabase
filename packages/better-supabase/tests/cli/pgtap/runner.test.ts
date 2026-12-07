import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { basename, join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";

import type { ExecResult } from "../../../src/cli/exec.ts";

import { templateKey } from "../../../src/cli/db-reset.ts";
import {
  defaultShards,
  queueOrder,
  runPgtap,
  setupFiles,
  testFiles,
} from "../../../src/cli/pgtap/runner.ts";
import { FakeCluster, fakeStack } from "../fixtures/fake-cluster.ts";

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

describe("runPgtap", () => {
  type Run = (args: readonly string[]) => ExecResult;

  const tap = (stdout: string): ExecResult => ({ code: 0, stdout, stderr: "" });

  /** Answers each test file by its name, and pgTAP's install with success. */
  const byFile =
    (answers: Readonly<Record<string, ExecResult>>): Run =>
    (args) => {
      const file = args[args.indexOf("-f") + 1];

      const name =
        file === undefined || !args.includes("-f") ? "" : basename(file);

      return answers[name] ?? tap("1..1\nok 1");
    };

  async function project(cluster: FakeCluster, run: Run) {
    const stack = await fakeStack(cluster);
    root = stack.root;
    const tests = join(stack.root, "supabase", "tests");
    await mkdir(tests, { recursive: true });
    await writeFile(join(tests, "000_helpers.sql"), "");
    await writeFile(join(tests, "a.sql"), "");
    await writeFile(join(tests, "b.sql"), "");
    await writeFile(join(tests, "c.sql"), "");
    const seen: { readonly args: readonly string[] }[] = [];

    const ctx = stack.ctx({
      run: (_command, args) => {
        seen.push({ args });

        return Promise.resolve(run(args));
      },
    });

    return { stack, ctx, seen, timings: join(stack.root, "timings.json") };
  }

  it("runs every file in postgres with one shard and records timings", async () => {
    const cluster = new FakeCluster();
    const { ctx, seen, timings } = await project(cluster, byFile({}));

    const result = await runPgtap(ctx, { shards: 1, timingsFile: timings });

    expect(result).toMatchObject({
      shards: 1,
      source: "postgres",
      failed: 0,
      tests: 4,
    });
    expect(result.files.find((file) => file.setup)?.file).toBe(
      "supabase/tests/000_helpers.sql",
    );
    expect(seen[0]?.args).toContain(
      "create extension if not exists pgtap with schema extensions",
    );
    expect(
      Object.keys(JSON.parse(await readFile(timings, "utf-8"))),
    ).toHaveLength(4);
    expect([...cluster.databases.keys()]).toEqual(["postgres"]);
  });

  it("copies postgres per shard, reports failures and drops the copies", async () => {
    const cluster = new FakeCluster();
    cluster.add("bsb_clone_999999999_0", "stale");

    const { ctx, seen } = await project(
      cluster,
      byFile({
        "a.sql": tap("1..2\nok 1\nnot ok 2 - broken"),
        "b.sql": { code: 3, stdout: "", stderr: "ERROR: boom\nline 2" },
      }),
    );

    const result = await runPgtap(ctx, { shards: 2, from: "postgres" });

    expect(result).toMatchObject({ shards: 2, source: "postgres", failed: 2 });
    expect(result.files.map((file) => file.problem)).toEqual([
      undefined,
      "1 test(s) failed: not ok 2 - broken",
      "ERROR: boom line 2",
      undefined,
    ]);
    expect(result.timings).toHaveProperty("clones");
    expect(new Set(result.files.slice(1).map((file) => file.shard))).toEqual(
      new Set([0, 1]),
    );
    expect(
      seen.some(({ args }) =>
        args.some((arg) => arg.endsWith(`/bsb_clone_${String(process.pid)}_1`)),
      ),
    ).toBe(true);
    expect([...cluster.databases.keys()]).toEqual(["postgres"]);
  });

  it("copies the matching template, and needs one for --from template", async () => {
    const cluster = new FakeCluster();
    const { stack, ctx } = await project(cluster, byFile({}));

    await expect(
      runPgtap(ctx, { shards: 2, from: "template" }),
    ).rejects.toThrow("No template matches");

    const key = await templateKey(stack.root, { seed: true });
    cluster.add(key.name, "template");

    expect((await runPgtap(ctx, { shards: 2 })).source).toBe(key.name);
    expect((await runPgtap(ctx, { shards: 2, setup: [] })).source).toBe(
      key.name,
    );
  });

  it("falls back to postgres when no template matches", async () => {
    const { ctx } = await project(new FakeCluster(), byFile({}));

    expect((await runPgtap(ctx, { shards: 3 })).source).toBe("postgres");
  });

  it("fails without psql, without pgTAP or without test files", async () => {
    const missing = await project(new FakeCluster(), () => ({
      code: 127,
      stdout: "",
      stderr: "psql: not found",
    }));

    await expect(
      runPgtap(missing.ctx, { shards: 1, setup: [] }),
    ).rejects.toThrow("Could not install pgTAP");

    const noPsql = await project(new FakeCluster(), (args) =>
      args.includes("-c")
        ? tap("")
        : { code: 127, stdout: "", stderr: "not found" },
    );

    await expect(runPgtap(noPsql.ctx, { shards: 1 })).rejects.toThrow(
      "db test needs psql",
    );

    const empty = await project(new FakeCluster(), byFile({}));
    await mkdir(join(empty.stack.root, "empty"));

    await expect(runPgtap(empty.ctx, { paths: ["empty"] })).rejects.toThrow(
      "No .sql or .pg files",
    );
  });

  it("orders by the saved timings and ignores a broken timings file", async () => {
    const { ctx, timings } = await project(new FakeCluster(), byFile({}));

    await writeFile(timings, "not json");
    expect(
      (await runPgtap(ctx, { shards: 1, timingsFile: timings })).failed,
    ).toBe(0);

    await writeFile(
      timings,
      JSON.stringify({ "supabase/tests/c.sql": 900, x: "y" }),
    );
    expect(
      (await runPgtap(ctx, { shards: 1, timingsFile: timings })).failed,
    ).toBe(0);
  });
});

describe("runPgtap edge cases", () => {
  it("prints a heartbeat, flags slow files and survives a failing cleanup", async () => {
    const cluster = new FakeCluster();
    cluster.closeFails = true;
    const stack = await fakeStack(cluster);
    root = stack.root;
    const tests = join(stack.root, "supabase", "tests");
    await mkdir(tests, { recursive: true });
    await writeFile(join(tests, "a.sql"), "");
    await writeFile(join(tests, "b.sql"), "");
    let now = 0;

    // The clock jumps ten minutes at each reading, so every file looks slow.
    const clock = vi.spyOn(performance, "now").mockImplementation(() => {
      now += 600_000;

      return now;
    });

    // Fire the heartbeat once at once instead of after a minute.
    const interval = vi
      .spyOn(globalThis, "setInterval")
      .mockImplementation((handler: () => void) => {
        handler();

        // SAFETY: the runner only passes the handle back to clearInterval.
        return 0 as unknown as ReturnType<typeof setInterval>;
      });

    const ctx = stack.ctx({
      run: (_command, args) => {
        if (args.includes("-f")) {
          cluster.failOn = /^drop database/u;
        }

        return Promise.resolve({ code: 0, stdout: "1..1\nok 1", stderr: "" });
      },
    });

    try {
      const result = await runPgtap(ctx, { shards: 2, from: "postgres" });

      expect(result.slow).toEqual([
        "supabase/tests/a.sql",
        "supabase/tests/b.sql",
      ]);
      expect(stack.logs.join("\n")).toContain(
        "still running supabase/tests/a.sql",
      );
      expect(stack.logs.join("\n")).toContain("Could not drop bsb_clone_");
    } finally {
      clock.mockRestore();
      interval.mockRestore();
    }
  });
});
