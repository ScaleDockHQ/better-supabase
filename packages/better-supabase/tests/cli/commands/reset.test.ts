import { rm } from "node:fs/promises";
import { afterEach, describe, expect, it } from "vitest";

import {
  runDbReset,
  runTemplateDrop as runTemplateDropUnchecked,
  runTemplateLs as runTemplateLsUnchecked,
  runTemplateSave as runTemplateSaveUnchecked,
} from "../../../src/cli/commands/reset.ts";
import { run } from "../../../src/cli/core/run.ts";
import { templateKey } from "../../../src/cli/db-reset.ts";
import { checkingData } from "../data-validator.ts";
import { FakeCluster, fakeStack } from "../fixtures/fake-cluster.ts";

const runTemplateDrop = checkingData(
  "db template drop",
  runTemplateDropUnchecked,
);

const runTemplateLs = checkingData("db template ls", runTemplateLsUnchecked);

const runTemplateSave = checkingData(
  "db template save",
  runTemplateSaveUnchecked,
);

let root: string | undefined;

afterEach(async () => {
  if (root !== undefined) {
    await rm(root, { recursive: true, force: true });
    root = undefined;
  }
});

const stamp = (key: string): string =>
  JSON.stringify({ key, createdAt: "2026-12-07T00:00:00.000Z" });

describe("db reset and db template", () => {
  it("prints a swap with the services and the restored objects", async () => {
    const cluster = new FakeCluster();

    const stack = await fakeStack(cluster, {
      ready: (service) => service !== "auth",
    });

    root = stack.root;
    const key = await templateKey(stack.root, { seed: true });
    cluster.add(key.name, "template", stamp(key.key));
    cluster.sessions = ["postgrest"];
    cluster.objects = [];

    cluster.objectsAfterSwap = [
      { bucket: "avatars", name: "a.png", version: "" },
      { bucket: "avatars", name: "lost.png", version: "" },
    ];

    const result = await runDbReset({ _: [] }, stack.ctx());

    expect(result.code).toBe(0);
    expect(result.output).toContain(`Swapped postgres for ${key.name}`);
    expect(result.output).toContain("Reconnected: rest.");
    expect(result.output).toContain("Ran supabase seed buckets for 1 bucket");
    expect(result.output).toContain(
      "1 Storage object(s) came back without a file",
    );
  });

  it("lists late services after a swap", async () => {
    const cluster = new FakeCluster();
    const stack = await fakeStack(cluster, { ready: () => false });
    root = stack.root;
    const key = await templateKey(stack.root, { seed: true });
    cluster.add(key.name, "template", stamp(key.key));
    let now = 0;
    const real = performance.now.bind(performance);

    performance.now = () => {
      now += 1000;

      return now;
    };

    try {
      const result = await runDbReset({ _: [] }, stack.ctx());

      expect(result.output).toContain(
        "Still not answering after 15 s: rest, storage.",
      );
    } finally {
      performance.now = real;
    }
  });

  it("runs a full reset with the seed flags", async () => {
    const stack = await fakeStack(new FakeCluster());
    root = stack.root;

    const result = await runDbReset(
      {
        _: [],
        "no-seed": true,
        "sql-paths": "./a.sql, ./b.sql,",
        full: true,
        keep: "3",
      },
      stack.ctx(),
    );

    expect(stack.calls[0]).toEqual([
      "db",
      "reset",
      "--yes",
      "--no-seed",
      "--sql-paths",
      "./a.sql",
      "--sql-paths",
      "./b.sql",
    ]);
    expect(result.output).toContain("Ran supabase db reset (--full) and saved");
  });

  it("refuses a --keep that is not a whole number from 1", async () => {
    const stack = await fakeStack(new FakeCluster());
    root = stack.root;

    await expect(runDbReset({ _: [], keep: "0" }, stack.ctx())).rejects.toThrow(
      "--keep takes a whole number",
    );
  });

  it("saves, lists and drops templates", async () => {
    const cluster = new FakeCluster();
    cluster.add("bsb_template_a", "a", stamp("a"));
    cluster.add("bsb_template_b", "b", null);
    const stack = await fakeStack(cluster);
    root = stack.root;

    const saved = await runTemplateSave({ _: [], keep: "1" }, stack.ctx());

    expect(saved.output).toMatch(
      /^Saved bsb_template_\w+ in [\d.]+ s\.\nDropped bsb_template_b, bsb_template_a\.$/u,
    );

    const listed = await runTemplateLs(stack.ctx());

    expect(listed.output).toMatch(/^bsb_template_\w+ {2}1 MB {2}\d{4}-/u);

    cluster.add("bsb_template_c", "c", null);

    expect((await runTemplateLs(stack.ctx())).output).toContain("unknown date");

    expect((await runTemplateDrop(stack.ctx())).output).toMatch(/^Dropped /u);
    expect((await runTemplateLs(stack.ctx())).output).toBe(
      "No templates in this stack.",
    );
    expect((await runTemplateDrop(stack.ctx())).output).toBe(
      "No templates to drop.",
    );

    const plain = await runTemplateSave(
      { _: [], "no-seed": true },
      stack.ctx(),
    );

    expect(plain.output).not.toContain("Dropped");
  });
});

describe("db reset, db template and db test through the CLI", () => {
  const io = { stdout: (): void => {}, stderr: (): void => {} };

  it.each([
    ["db", "reset", "--yes"],
    ["db", "template", "save"],
    ["db", "template", "ls"],
    ["db", "template", "drop"],
    ["db", "test"],
  ])("%s %s needs a running stack", async (...command) => {
    const stack = await fakeStack(new FakeCluster(), { status: undefined });
    root = stack.root;

    const result = await run([...command, "--json", "--cwd", stack.root], {
      env: { SUPABASE_BIN: stack.env.SUPABASE_BIN ?? "", BSB_AGENT: "no" },
      io,
    });

    expect(result.code).not.toBe(0);
    expect(`${result.stdout}${result.stderr}`).toContain("supabase_cli_failed");
  });
});
