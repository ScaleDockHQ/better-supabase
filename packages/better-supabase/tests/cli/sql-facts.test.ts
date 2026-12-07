import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { factsOf } from "../../src/cli/schema-reader/index.ts";
import { primeSchemaFacts, readerOptions } from "../../src/cli/sql-facts.ts";

let root = "";

beforeEach(async () => {
  root = await mkdtemp(join(tmpdir(), "bsb-sql-facts-"));
  await mkdir(join(root, "supabase"), { recursive: true });
});

afterEach(async () => {
  await rm(root, { recursive: true, force: true });
});

describe("readerOptions", () => {
  it("reads the Postgres major version from config.toml", async () => {
    expect(await readerOptions(root)).toEqual({});

    await writeFile(
      join(root, "supabase/config.toml"),
      "[db]\nmajor_version = 15\n",
    );

    expect(await readerOptions(root)).toEqual({ majorVersion: 15 });
  });
});

describe("primeSchemaFacts", () => {
  it("throws on a file that does not parse, and keeps empty facts when lenient", async () => {
    const files = [{ path: "bad.sql", text: "select 1 frm x;\n" }];

    await expect(primeSchemaFacts(files, root)).rejects.toThrow(/bad\.sql/);
    expect(await primeSchemaFacts(files, root, { lenient: true })).toEqual([
      expect.objectContaining({ path: "bad.sql" }),
    ]);

    const good = [
      { path: "good.sql", text: "create table public.t (id int);\n" },
    ];

    expect(await primeSchemaFacts(good, root)).toEqual([]);
    expect(factsOf(good[0]!.text).tables).toHaveLength(1);
  });
});
