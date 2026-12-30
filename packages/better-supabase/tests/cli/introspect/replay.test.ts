import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, describe, expect, it } from "vitest";

import { getSnapshot } from "../../../src/cli/commands/snapshot.ts";
import { storageOf } from "../../../src/cli/contract/storage.ts";
import {
  EXTENSION_STUBS,
  PGLITE_EXTENSIONS,
} from "../../../src/cli/introspect/platform-sql.ts";
import {
  replayable,
  replayFiles,
  replaySource,
} from "../../../src/cli/introspect/replay.ts";
import { resolveConfig } from "../../../src/config/index.ts";

const dirs: string[] = [];

async function project(files: Record<string, string>): Promise<string> {
  const root = await mkdtemp(join(tmpdir(), "bsb-replay-"));
  dirs.push(root);
  await writeFile(join(root, ".git"), "");

  for (const [path, text] of Object.entries(files)) {
    await mkdir(join(root, path, ".."), { recursive: true });
    await writeFile(join(root, path), text);
  }

  return root;
}

afterAll(async () => {
  await Promise.all(
    dirs.map((dir) => rm(dir, { recursive: true, force: true })),
  );
});

describe("replayable", () => {
  it("drops what one in-memory connection can't run", () => {
    expect(
      replayable(
        "create unique index concurrently a on t (x); drop index concurrently b; create table p (at extensions.geography(point, 4326), g geometry(Polygon));",
      ),
    ).toBe(
      "create unique index a on t (x); drop index b; create table p (at extensions.geography, g geometry);",
    );
  });
});

describe("replaySource", () => {
  it("installs every extension it stands in for", async () => {
    const names = [
      ...Object.keys(EXTENSION_STUBS),
      ...Object.keys(PGLITE_EXTENSIONS),
    ];

    const source = await replaySource([
      {
        path: "all.sql",
        sql: names
          .map(
            (name) =>
              `create extension if not exists "${name}"${EXTENSION_STUBS[name]?.schema === undefined ? " with schema extensions" : ""};`,
          )
          .join("\n"),
      },
    ]);

    try {
      const { rows } = await source.queryable.query(
        "select extname from pg_extension",
      );

      const installed = rows.map((row: unknown) =>
        typeof row === "object" && row !== null && "extname" in row
          ? row.extname
          : undefined,
      );

      expect(installed).toEqual(expect.arrayContaining(names));
    } finally {
      await source.close();
    }
  }, 60_000);

  it("names the file that fails", async () => {
    await expect(
      replaySource([
        { path: "1_ok.sql", sql: "create table a (id int);" },
        { path: "2_bad.sql", sql: "alter table missing add column b int;" },
      ]),
    ).rejects.toThrow(/Replaying 2_bad\.sql .*"missing" does not exist/);
  }, 60_000);
});

describe("getSnapshot from SQL", () => {
  const sql = `
create extension if not exists pgmq;
select pgmq.create('emails');
create extension postgis with schema extensions;
create table public.places (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references auth.users on delete cascade,
  at extensions.geography(point, 4326)
);
create index concurrently places_at on public.places using gist (at);
alter table public.places enable row level security;
create policy own on public.places for select to authenticated using (owner = (select auth.uid()));
`;

  const read = (root: string) =>
    getSnapshot(resolveConfig({}, root), {}, { sql: true, cache: true });

  it("reads tables, policies and platform references without a database", async () => {
    const root = await project({ "supabase/migrations/1_init.sql": sql });
    const snapshot = await read(root);

    const table = snapshot.extras.tables.find(
      (entry) => entry.schema === "public",
    );

    expect(table).toMatchObject({
      name: "places",
      policies: [
        {
          name: "own",
          roles: ["authenticated"],
          using: "(owner = ( SELECT auth.uid() AS uid))",
        },
      ],
    });
    expect(
      Object.keys(
        storageOf(snapshot, { schemas: ["public"], whole: [] }).objects,
      ),
    ).toEqual(["table public.places"]);
    // The same files come from the cache.
    expect(await read(root)).toEqual(snapshot);
  }, 60_000);

  it("prefers migrations, falls back to schema files, and says when it has neither", async () => {
    const both = await project({
      "supabase/migrations/1_init.sql": "select 1;",
      "supabase/schemas/a.sql": "select 2;",
    });

    const declarative = await project({
      "supabase/schemas/a.sql": "select 2;",
    });

    const empty = await project({ "supabase/config.toml": "" });

    const paths = async (root: string): Promise<string[]> =>
      (await replayFiles(root, undefined)).map((file) => file.path);

    expect(await paths(both)).toEqual(["supabase/migrations/1_init.sql"]);
    expect(await paths(declarative)).toEqual(["supabase/schemas/a.sql"]);
    await expect(paths(empty)).rejects.toThrow(/No SQL files/);
  });
});
