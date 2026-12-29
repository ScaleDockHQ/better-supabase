import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

import type { IntrospectionSource } from "../../../src/cli/introspect/source.ts";

import { stampOf } from "../../../src/cli/contract/signature.ts";
import { run } from "../../../src/cli/core/run.ts";
import { replaySource } from "../../../src/cli/introspect/replay.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

const LOCAL = "postgresql://postgres:postgres@127.0.0.1:54322/postgres";
const HOSTED = "postgresql://postgres:secret@db.example.com:5432/postgres";

/** The in-memory Postgres that stands in for every database URL. */
const live = vi.hoisted((): { source?: IntrospectionSource } => ({}));

vi.mock(
  import("../../../src/cli/introspect/source.ts"),
  async (importOriginal) => ({
    ...(await importOriginal()),
    pgSource: () =>
      live.source === undefined
        ? Promise.reject(new Error("no database"))
        : Promise.resolve({ ...live.source, close: () => Promise.resolve() }),
  }),
);

let root = "";

const migration = (name: string): string =>
  join(root, "supabase/migrations", name);

const cli = (...args: string[]) => cliWith({ SUPABASE_DB_URL: LOCAL }, args);

async function cliWith(
  env: Readonly<Record<string, string>>,
  args: readonly string[],
) {
  const out: string[] = [];
  const stdout: string[] = [];
  const write = (text: string): void => void out.push(text);

  const { code } = await run([...args, "--cwd", root], {
    env,
    io: {
      stdout: (text) => {
        stdout.push(text);
        write(text);
      },
      stderr: write,
      stdin: () => Promise.resolve(""),
    },
  });

  return { code, stdout: stdout.join(""), output: out.join("") };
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
  await live.source?.close();
  await rm(root, { recursive: true, force: true });
});

describe("contract stamp and pending", { timeout: 120_000 }, () => {
  // The tests run in order over one folder: each command replays every
  // migration, so one test for all of them ran over the time limit.
  let first: ReturnType<typeof stampOf>;

  it("finds a migration without a stamp", async () => {
    expect((await cli("contract", "emit")).code).toBe(0);

    const missing = await cli("contract", "stamp", "--check");

    expect(missing.code).toBe(1);
    expect(missing.output).toContain("is not stamped with the contract");
  });

  it("stamps the newest migration and leaves the contract current", async () => {
    expect((await cli("contract", "stamp")).code).toBe(0);
    expect((await cli("contract", "stamp", "--check")).code).toBe(0);
    // The stamp adds a row, not structure, so the contract stays current.
    expect((await cli("contract", "emit", "--check")).code).toBe(0);

    first = stampOf(await readFile(migration("1_init.sql"), "utf-8"));

    expect(first).toEqual({ to: expect.stringMatching(/^sha256:/) });
  });

  it("chains each migration to the one before it", async () => {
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
  });

  it("lists the migrations after a hash", async () => {
    const pending = await cli("contract", "pending", String(first?.to));

    expect(pending.code).toBe(0);
    expect(pending.output).toContain("2_title.sql");
    expect(pending.output).not.toContain("1_init.sql");

    const unknown = await cli("contract", "pending", "sha256:unknown");

    expect(unknown.code).toBe(1);
    expect(unknown.output).toContain("No migration ends at");
  });
});

describe("contract sign and verify", { timeout: 120_000 }, () => {
  const read = async (...names: string[]) =>
    Promise.all(
      names.map(async (name) => ({
        path: name,
        // The stamp would sign the database, which is what these tests do.
        sql: (await readFile(migration(name), "utf-8")).replace(
          /^select better_supabase\.sign_database.*$/mu,
          "",
        ),
      })),
    );

  it("asks for the block on a database without it", async () => {
    live.source = await replaySource([
      {
        path: "1.sql",
        sql: "create table public.notes (id uuid primary key);",
      },
    ]);

    const sign = await cli("contract", "sign");
    const verify = await cli("contract", "verify");

    expect(sign.code).toBe(1);
    expect(sign.output).toContain("can't hold a signature yet");
    expect(verify.code).toBe(1);
    expect(verify.output).toContain("The database has no signature.");
    expect(verify.output).toContain("differs from the contract too");

    await live.source.close();
  });

  it("does not sign a schema that differs from the contract", async () => {
    live.source = await replaySource(await read("1_init.sql"));

    const sign = await cli("contract", "sign");

    expect(sign.code).toBe(1);
    expect(sign.output).toContain("it was not signed");
    expect(sign.output).toContain("table public.notes");
    expect((await cli("contract", "verify")).output).toContain(
      "signed    never",
    );
  });

  it("signs a matching schema, then tells a match from drift", async () => {
    live.source ??= await replaySource(await read("1_init.sql"));
    await live.source.queryable.query(
      "alter table public.notes add column title text",
    );

    const unsigned = await cli("contract", "verify");

    expect(unsigned.code).toBe(1);
    expect(unsigned.output).toContain("Run `better-supabase contract sign`");

    expect((await cli("contract", "sign")).code).toBe(0);

    const match = await cli("contract", "verify");

    expect(match.code).toBe(0);
    expect(match.output).toContain("The database matches the contract.");

    await live.source.queryable.query(
      "alter table public.notes add column body text",
    );

    const drift = await cli("contract", "verify");

    expect(drift.code).toBe(1);
    expect(drift.output).toContain("changed after the database was signed");
    // Only what changed: the block's own objects are grouped as in the contract.
    expect(drift.output.match(/^\s*[-+~] .*$/gmu)).toStrictEqual([
      expect.stringContaining("~ table public.notes"),
    ]);

    await live.source.queryable.query(
      "alter table public.notes drop column body",
    );
  });

  it("lists the migrations a database signed for an older contract lacks", async () => {
    await writeFile(
      migration("3_done.sql"),
      "alter table public.notes add column done boolean;\n",
    );
    await cli("contract", "emit");
    await cli("contract", "stamp");

    const older = await cli("contract", "verify", "--json");

    expect(older.code).toBe(1);
    expect(JSON.parse(older.stdout)).toMatchObject({
      data: {
        status: "mismatch",
        pending: [expect.stringContaining("3_done.sql")],
      },
    });
    expect((await cli("contract", "verify")).output).toContain(
      "Migrations after the signed one:",
    );
  });

  it("stops an agent that would sign a hosted database", async () => {
    const refused = await cliWith(
      { SUPABASE_DB_URL: HOSTED, CLAUDECODE: "1" },
      ["contract", "sign"],
    );

    expect(refused.code).not.toBe(0);
    expect(refused.output).toContain("db.example.com");
    expect(refused.output).not.toContain("secret");
  });

  it("refuses a signature row it can't read", async () => {
    live.source = {
      describe: "fake",
      close: () => Promise.resolve(),
      queryable: {
        query: (sql: string) =>
          Promise.resolve({
            rows: [sql.includes("to_regclass") ? { present: true } : {}],
          }),
      },
    };

    const verify = await cli("contract", "verify");

    expect(verify.code).toBe(1);
    expect(verify.output).toContain("can't read");
  });
});

describe("contract stamp without what it needs", { timeout: 120_000 }, () => {
  it("names an empty migrations folder and a missing block", async () => {
    const files = ["1_init.sql", "2_title.sql", "3_done.sql"];
    await Promise.all(files.map((name) => rm(migration(name))));

    expect((await cli("contract", "stamp")).output).toContain(
      "supabase/migrations is empty",
    );

    await writeFile(
      migration("1_plain.sql"),
      "create table public.notes (id uuid primary key);\n",
    );
    await cli("contract", "emit");

    expect((await cli("contract", "stamp")).output).toContain(
      "Add the database-signature block",
    );
  });
});
