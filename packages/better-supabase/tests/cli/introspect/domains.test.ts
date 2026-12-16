import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import type { Snapshot } from "../../../src/cli/introspect/types.ts";

import { buildModel } from "../../../src/cli/gen/model.ts";
import { toCatalog } from "../../../src/cli/introspect/catalog.ts";
import { baseTypeOf } from "../../../src/cli/introspect/domains.ts";
import { introspect } from "../../../src/cli/introspect/index.ts";
import { liteSource } from "../../../src/cli/introspect/lite.ts";
import {
  generateDatabaseTypes,
  tsTypeOf,
} from "../../../src/cli/introspect/typegen.ts";
import { formatDomain } from "../../../src/cli/sql/format-domains.ts";
import { readSupabaseConfig } from "../../../src/cli/supabase-config.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { getLite } from "../../../src/lite/runtime.ts";

/** The `public` snapshot of a Postgres with Supabase's roles that ran `sql`. */
async function snapshotOf(sql: string): Promise<Snapshot> {
  const lite = await getLite();

  if (!lite) {
    throw new Error("@supabase/lite is a devDependency of these tests");
  }

  const connection = await lite.createPgliteConnection();

  try {
    await new lite.App({
      connection,
      auth: { enabled: true, jwt_secret: "domains".repeat(5) },
    }).init();
    await connection.driver.exec(sql);

    return await introspect(connection.driver, ["public"]);
  } finally {
    await connection.close();
  }
}

const SCORES = `
create domain public.score as int4 not null check (value >= 0);
create domain public.high_score as public.score check (value >= 100);
create domain public.tag_list as text[] not null;
create type public.result as (best public.score, history public.score[]);

create table public.games (
  id uuid primary key,
  points public.score,
  record public.high_score,
  history public.score[],
  tags public.tag_list,
  last public.result,
  rate numeric not null,
  note text not null
);

comment on column public.games.rate is 'From the exchange.\n@hasDefault';
comment on column public.games.note is 'Says @hasDefault inside a sentence.';

create function public.top(minimum public.score, seen public.score[])
returns table (best public.score, others public.score[])
language sql as $$ select 1, array[1] $$;
`;

/** Replaying into PGlite takes seconds, more under coverage. */
describe("domain columns", { timeout: 60_000 }, () => {
  it("are typed as their base type by gen", async () => {
    const email = formatDomain("email", "text");
    const rating = formatDomain("rating", "integer");

    const root = await mkdtemp(join(tmpdir(), "bsb-domains-"));
    await writeFile(join(root, ".git"), "");
    await mkdir(join(root, "supabase/migrations"), { recursive: true });

    await writeFile(
      join(root, "supabase/config.toml"),
      '[db]\ndriver = "sqlite-postgres"\n',
    );

    await writeFile(
      join(root, "supabase/migrations/20260101000000_domains.sql"),
      `create schema bsb;\n${email?.sql}\n${rating?.sql}\ncreate table public.t (id uuid primary key, e bsb.email not null, r bsb.rating);`,
    );

    const source = await liteSource(
      root,
      await readSupabaseConfig(root),
      "sqlite-postgres",
    );

    try {
      const snapshot = await introspect(source.queryable, ["public"]);

      const types = Object.fromEntries(
        snapshot.generator.columns
          .filter((column) => column.table === "t")
          .map((column) => [
            column.name,
            tsTypeOf(snapshot.generator, "public", column.format),
          ]),
      );

      expect(types).toEqual({ id: "string", e: "string", r: "number" });
    } finally {
      await source.close();
      await rm(root, { recursive: true, force: true });
    }
  });

  it("resolve through arrays, domains, composites and functions", async () => {
    const snapshot = await snapshotOf(SCORES);
    const config = resolveConfig({}, "/app");
    const built = buildModel(snapshot, config);
    const { columns } = built.meta.tables["games"]!;

    expect(columns["points"]).toMatchObject({ type: "int4", minimum: 0 });
    expect(columns["points"]?.nullable).toBeUndefined();
    expect(columns["record"]).toMatchObject({ type: "int4", minimum: 100 });

    // The element's NOT NULL and CHECK say nothing about the array.
    expect(columns["history"]).toMatchObject({
      type: "int4",
      array: true,
      nullable: true,
    });
    expect(columns["history"]?.minimum).toBeUndefined();

    expect(columns["tags"]).toMatchObject({ type: "text", array: true });
    expect(columns["tags"]?.nullable).toBeUndefined();

    expect(columns["last"]?.fields).toMatchObject({
      best: { type: "int4" },
      history: { type: "int4", array: true },
    });

    const top = toCatalog(snapshot).functions.find((fn) => fn.name === "top");

    expect(top?.args).toMatchObject([
      { name: "minimum", udt: "int4", isArray: false },
      { name: "seen", udt: "int4", isArray: true },
    ]);
    expect(top?.returnsTable).toMatchObject([
      { name: "best", udt: "int4", notNull: true },
      { name: "others", udt: "_int4" },
    ]);

    expect(built.notices.join("\n")).not.toContain("column types unknown");
  });

  it("makes an @hasDefault column optional on insert in both outputs", async () => {
    const snapshot = await snapshotOf(SCORES);

    const games = toCatalog(snapshot).tables.find(
      (table) => table.name === "games",
    );

    const defaults = (games?.columns ?? [])
      .filter((column) => column.hasDefault)
      .map((column) => column.name);

    expect(defaults).toEqual(["rate"]);

    const types = await generateDatabaseTypes(snapshot.generator, {
      schemas: ["public"],
      postgrestVersion: "14",
    });

    const insert = /Insert: \{([^}]*)\}/.exec(types)?.[1] ?? "";
    expect(insert).toMatch(/\brate\?: number\b/);
    expect(insert).toMatch(/\bnote: string\b/);
  });
});

describe("baseTypeOf", () => {
  it("keeps a type whose base is null, missing or not in the document", () => {
    const type = {
      id: 1,
      name: "score",
      schema: "public",
      format: "score",
      enums: [],
      attributes: [],
      comment: null,
      type_relation_id: null,
    };

    expect(baseTypeOf([type], type)).toBe(type);

    for (const base_type_id of [null, 2]) {
      const entry = { ...type, base_type_id };
      expect(baseTypeOf([entry], entry)).toBe(entry);
    }
  });
});
