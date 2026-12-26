import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { stampOf } from "../../../src/cli/contract/signature.ts";
import { run } from "../../../src/cli/core/run.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

let root = "";

const migration = (name: string): string =>
  join(root, "supabase/migrations", name);

async function cli(...args: string[]) {
  const out: string[] = [];
  const write = (text: string): void => void out.push(text);

  const { code } = await run([...args, "--cwd", root], {
    env: {},
    io: { stdout: write, stderr: write, stdin: () => Promise.resolve("") },
  });

  return { code, output: out.join("") };
}

beforeAll(async () => {
  root = await mkdtemp(join(tmpdir(), "bsb-signature-"));
  await mkdir(join(root, "supabase/migrations"), { recursive: true });
  await writeFile(join(root, ".git"), "");
  await writeFile(
    join(root, "better-supabase.config.json"),
    JSON.stringify({ blocks: ["database-signature"] }),
  );
  await writeFile(
    migration("1_init.sql"),
    [
      ...renderBlocks(["database-signature"])
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
      "create table public.notes (id uuid primary key);",
    ].join("\n"),
  );
});

afterAll(async () => {
  await rm(root, { recursive: true, force: true });
});

describe("contract stamp and pending", { timeout: 120_000 }, () => {
  it("chains each migration to the one before it", async () => {
    expect((await cli("contract", "emit")).code).toBe(0);

    const missing = await cli("contract", "stamp", "--check");

    expect(missing.code).toBe(1);
    expect(missing.output).toContain("is not stamped with the contract");

    expect((await cli("contract", "stamp")).code).toBe(0);
    expect((await cli("contract", "stamp", "--check")).code).toBe(0);
    // The stamp adds a row, not structure, so the contract stays current.
    expect((await cli("contract", "emit", "--check")).code).toBe(0);

    const first = stampOf(await readFile(migration("1_init.sql"), "utf-8"));

    expect(first).toEqual({ to: expect.stringMatching(/^sha256:/) });

    await writeFile(
      migration("2_title.sql"),
      "alter table public.notes add column title text;\n",
    );

    const stale = await cli("contract", "stamp");

    expect(stale.code).toBe(1);
    expect(stale.output).toContain("contract emit");

    await cli("contract", "emit");
    await cli("contract", "stamp");

    const second = stampOf(await readFile(migration("2_title.sql"), "utf-8"));

    expect(second?.from).toBe(first?.to);
    expect(second?.to).not.toBe(first?.to);

    const pending = await cli("contract", "pending", String(first?.to));

    expect(pending.code).toBe(0);
    expect(pending.output).toContain("2_title.sql");
    expect(pending.output).not.toContain("1_init.sql");

    const unknown = await cli("contract", "pending", "sha256:unknown");

    expect(unknown.code).toBe(1);
    expect(unknown.output).toContain("No migration ends at");
  });
});
