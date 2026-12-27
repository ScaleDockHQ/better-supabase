import { cp, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { getContract } from "../../../src/cli/contract/read.ts";
import { run } from "../../../src/cli/core/run.ts";

const TABLE = `create table public.items (
  id uuid primary key,
  name text not null
);
`;

const FUNCTIONS = `create function public.add(a integer, b integer) returns integer
  language sql immutable as $$ select a + b $$;
create function public.pair() returns integer
  language sql immutable as $$ select 1 $$;
create function public.pair(a integer) returns integer
  language sql immutable as $$ select a $$;
comment on function public.add(integer, integer) is '@bsb raises=TOO_BIG';
comment on function public.pair(integer) is '@bsb raises=NO_PAIR';
`;

let dir = "";

const cli = (...argv: string[]) => run([...argv, "--cwd", dir], { env: {} });

/** Writes the schema, emits its contract and copies the files to `<name>.json`. */
async function emit(name: string, sql: string): Promise<void> {
  await writeFile(join(dir, "supabase/schemas/items.sql"), sql);

  const result = await cli("contract", "emit");

  expect(result.stderr).toBe("");
  expect(result.code).toBe(0);

  await Promise.all(
    [".json", ".objects.json"].map((extension) =>
      cp(
        join(dir, `src/lib/supabase/contract${extension}`),
        join(dir, `${name}${extension}`),
      ),
    ),
  );
}

beforeAll(async () => {
  dir = await mkdtemp(join(tmpdir(), "bsb-contract-commands-"));
  await mkdir(join(dir, "supabase/schemas"), { recursive: true });
  await writeFile(
    join(dir, "better-supabase.config.mjs"),
    "export default { gen: { generators: [] } };\n",
  );
  await emit("before", TABLE);
  await emit("after", `${TABLE}${FUNCTIONS}`);
}, 60_000);

afterAll(() => rm(dir, { recursive: true, force: true }));

const data = (stdout: string): Record<string, unknown> =>
  (JSON.parse(stdout) as { data: Record<string, unknown> }).data;

describe("contract emit", () => {
  it("passes --check right after it wrote the contract", async () => {
    expect((await cli("contract", "emit", "--check")).code).toBe(0);
  });

  it("fails --check when the schema changed, without writing", async () => {
    const schema = join(dir, "supabase/schemas/items.sql");
    const text = await readFile(schema, "utf-8");
    await writeFile(schema, TABLE);

    try {
      expect((await cli("contract", "emit", "--check")).code).toBe(1);
      expect(
        await readFile(join(dir, "src/lib/supabase/contract.json"), "utf-8"),
      ).toBe(await readFile(join(dir, "after.json"), "utf-8"));
    } finally {
      await writeFile(schema, text);
    }
  });
});

describe("contract show", () => {
  it("prints the hashes and counts of the project's contract", async () => {
    const { contract } = await getContract(join(dir, "after.json"));
    const result = await cli("contract", "show");

    expect(result.code).toBe(0);
    expect(result.stdout).toContain(contract.hash);
    expect(result.stdout).toContain(contract.storage);
    expect(result.stdout).toContain("1 tables");
  });

  it("reads another file, and leaves out the objects without their hashes", async () => {
    await cp(join(dir, "before.json"), join(dir, "alone.json"));

    const named = data(
      (await cli("contract", "show", "before.json", "--json")).stdout,
    );

    const alone = data(
      (await cli("contract", "show", "alone.json", "--json")).stdout,
    );

    expect(named).toMatchObject({ file: "before.json", tables: 1 });
    expect(named).toHaveProperty("objects");
    expect(alone).not.toHaveProperty("objects");
  });
});

describe("contract diff", () => {
  it("names what changed in the database and in the client", async () => {
    const result = await cli("contract", "diff", "before.json");

    expect(result.code).toBe(0);
    expect(result.stdout).toContain("Database:");
    expect(result.stdout).toContain("Client:");
    expect(result.stdout).toContain("add");
  });

  it("exits 1 with --check only when the contracts differ", async () => {
    const differ = await cli("contract", "diff", "before.json", "--check");

    const same = await cli(
      "contract",
      "diff",
      "after.json",
      "after.json",
      "--check",
    );

    expect(differ.code).toBe(1);
    expect(same.code).toBe(0);
    expect(same.stdout).toContain("Same contract");
  });

  it("prints the differences on stdout with --check and --json", async () => {
    const { code, stdout } = await cli(
      "contract",
      "diff",
      "before.json",
      "--check",
      "--json",
    );

    expect(code).toBe(1);
    expect(data(stdout)).toMatchObject({ equal: false });
  });

  it("says why it can't name objects without both object files", async () => {
    await cp(join(dir, "before.json"), join(dir, "alone.json"));

    expect((await cli("contract", "diff", "alone.json")).stdout).toContain(
      "the objects can't be named",
    );
  });

  it("reports a change only the database sees", async () => {
    await emit(
      "indexed",
      `${TABLE}${FUNCTIONS}create index items_name on public.items (name);\n`,
    );

    const { stdout } = await cli(
      "contract",
      "diff",
      "after.json",
      "indexed.json",
    );

    expect(stdout).toContain("~ table public.items");
    expect(stdout).toContain("Client: unchanged");
  });
});

describe("generated types beside the contract", () => {
  it("names the errors a function and an overload declare", async () => {
    const types = await readFile(
      join(dir, "src/lib/supabase/generated.ts"),
      "utf-8",
    );

    expect(types).toContain('Errors: "TOO_BIG";');
    expect(types).toContain('Errors: "NO_PAIR";');
  });
});

describe("a file that is not a contract", () => {
  it("says so for text and for other JSON", async () => {
    await writeFile(join(dir, "text.json"), "not json");
    await writeFile(join(dir, "other.json"), "{}");

    const text = await cli("contract", "show", "text.json");
    const other = await cli("contract", "show", "other.json");

    expect([text.code, other.code]).toEqual([1, 1]);
    expect(text.stderr).toContain("is not JSON");
    expect(other.stderr).toContain("is not a version 1 contract");
  });
});
