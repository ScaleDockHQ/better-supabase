import { existsSync } from "node:fs";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { run } from "../../../src/cli/core/run.ts";

const WIRING =
  'import { createBlocks } from "better-supabase/blocks";\n\nexport const blocks = createBlocks({ transport }, {});\n';

const AUDIT_SCHEMA = "supabase/schemas/900_better_supabase_003_audit.sql";

describe("remove", () => {
  let dir: string;

  const config = async () =>
    JSON.parse(
      await readFile(join(dir, "better-supabase.config.json"), "utf-8"),
    ) as { blocks: string[] };

  beforeEach(async () => {
    dir = await mkdtemp(join(tmpdir(), "better-supabase-remove-"));
    await mkdir(join(dir, "lib"), { recursive: true });
    await writeFile(join(dir, "lib/blocks.ts"), WIRING);
    await writeFile(
      join(dir, "better-supabase.config.json"),
      JSON.stringify({ blocks: [] }),
    );
    const added = await run(["add", "audit", "--cwd", dir]);

    if (added.code !== 0) {
      throw new Error(`add audit failed: ${added.stderr}`);
    }
  });

  afterEach(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  it("takes a block out of the config, lib/blocks.ts and the schema files", async () => {
    expect(await readFile(join(dir, "lib/blocks.ts"), "utf-8")).toContain(
      "auditBlock",
    );
    expect(existsSync(join(dir, AUDIT_SCHEMA))).toBe(true);

    const result = await run(["remove", "audit", "--json", "--cwd", dir]);

    const envelope = JSON.parse(result.stdout) as {
      data: { blocks: string[]; removed: string[] };
      next: { command: string }[];
    };

    expect(result.code).toBe(0);
    expect(envelope.data.blocks).toEqual(["audit"]);
    expect(envelope.data.removed).toContain(AUDIT_SCHEMA);
    expect(envelope.next[0]?.command).toBe(
      "better-supabase db diff -f remove_audit",
    );
    expect((await config()).blocks).not.toContain("audit");
    expect(await readFile(join(dir, "lib/blocks.ts"), "utf-8")).toBe(WIRING);
    expect(existsSync(join(dir, AUDIT_SCHEMA))).toBe(false);
  });

  it.each([
    ["alone", [{ block: "governance" }], []],
    ["next to another object", ["governance", { block: "tags" }], ["tags"]],
  ])(
    "upgrades and removes a composite in the object form, %s",
    async (_form, blocks, others) => {
      await writeFile(
        join(dir, "better-supabase.config.json"),
        JSON.stringify({ blocks }),
      );

      const upgraded = await run(["upgrade", "--cwd", dir]);

      expect(upgraded.stderr).not.toContain("there is no SQL module");
      expect(upgraded.code).toBe(0);

      const removed = await run(["remove", "governance", "--cwd", dir]);

      expect(removed.code).toBe(0);

      const left = (await config()).blocks.map((entry: unknown) =>
        typeof entry === "string" ? entry : (entry as { block: string }).block,
      );

      expect(left).toEqual([
        ...others,
        "audit",
        "field-history",
        "data-lifecycle",
      ]);
    },
  );

  it("adds a composite by name and removes it, keeping or dropping its parts", async () => {
    await writeFile(
      join(dir, "better-supabase.config.json"),
      JSON.stringify({ blocks: [] }),
    );

    const added = await run(["add", "governance", "--cwd", dir]);

    expect(added.code).toBe(0);
    expect((await config()).blocks).toEqual(["governance"]);
    expect(existsSync(join(dir, AUDIT_SCHEMA))).toBe(true);

    const kept = await run(["remove", "governance", "--cwd", dir]);

    expect(kept.code).toBe(0);
    expect((await config()).blocks).toEqual(
      expect.arrayContaining(["audit", "field-history", "data-lifecycle"]),
    );
    expect((await config()).blocks).not.toContain("governance");
    expect(existsSync(join(dir, AUDIT_SCHEMA))).toBe(true);

    await writeFile(
      join(dir, "better-supabase.config.json"),
      JSON.stringify({ blocks: ["governance"] }),
    );

    const all = await run([
      "remove",
      "governance",
      "--with-parts",
      "--cwd",
      dir,
    ]);

    expect(all.code).toBe(0);
    expect((await config()).blocks).toEqual([]);
    expect(existsSync(join(dir, AUDIT_SCHEMA))).toBe(false);

    const misuse = await run(["remove", "audit", "--with-parts", "--cwd", dir]);

    expect(misuse.code).not.toBe(0);
  });

  it("writes nothing with --dry-run", async () => {
    const result = await run(["remove", "audit", "--dry-run", "--cwd", dir]);

    expect(result.code).toBe(0);
    expect(result.stdout).toContain("Dry run: nothing written.");
    expect((await config()).blocks).toContain("audit");
    expect(existsSync(join(dir, AUDIT_SCHEMA))).toBe(true);
  });

  it("refuses no names, unknown names and a block another one requires", async () => {
    expect((await run(["remove", "--cwd", dir])).stderr).toContain(
      "Name the blocks to remove",
    );

    const unknown = await run(["remove", "nope", "--cwd", dir]);

    expect(unknown.code).toBe(2);
    expect(unknown.stderr).toContain("nope isn't in blocks");

    await writeFile(
      join(dir, "better-supabase.config.json"),
      JSON.stringify({ blocks: ["memberships", "invitations"] }),
    );

    const required = await run(["remove", "memberships", "--cwd", dir]);

    expect(required.code).toBe(2);
    expect(required.stderr).toContain("memberships is required by invitations");
  });

  it("names the wiring it can't edit and the config it can't change", async () => {
    await writeFile(join(dir, "lib/blocks.ts"), "export const blocks = 1;\n");

    const unwired = await run(["remove", "audit", "--cwd", dir]);

    expect(unwired.code).toBe(0);
    expect(unwired.stdout).toContain(
      "Take audit out of lib/blocks.ts yourself",
    );

    await rm(join(dir, "better-supabase.config.json"));
    await writeFile(
      join(dir, "better-supabase.config.ts"),
      'const shared = ["audit"];\n\nexport default { blocks: shared };\n',
    );

    const followed = await run(["remove", "audit", "--cwd", dir]);

    // The list lives in a constant: the edit follows it to its declaration.
    expect(followed.code).toBe(0);
    expect(
      await readFile(join(dir, "better-supabase.config.ts"), "utf-8"),
    ).toContain("const shared = [];");

    await writeFile(
      join(dir, "better-supabase.config.ts"),
      'const load = () => ["audit"];\nexport default { blocks: load() };\n',
    );

    const refused = await run(["remove", "audit", "--cwd", dir]);

    expect(refused.code).toBe(2);
    expect(refused.stderr).toContain("wasn't changed");
  });
});
