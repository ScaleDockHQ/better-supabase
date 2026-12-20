import { describe, expect, it } from "vitest";

import { UnsupportedPostgresVersionError } from "../../../src/cli/schema-reader/index.ts";
import {
  extractOpaqueBodies,
  formatRenderedSql,
  formatRenderedSqlFile,
  restoreTerminator,
  SqlFormatVerificationError,
} from "../../../src/cli/sql/format.ts";
import { convertSqlLayout } from "../../../src/cli/sql/layout-convert.ts";
import { renderBlocks } from "../../../src/sql/index.ts";

describe("CLI SQL safe formatter", () => {
  it("restores missing terminators before trailing line comments", () => {
    expect(restoreTerminator("select 1")).toBe("select 1;");
    expect(restoreTerminator("select 1;")).toBe("select 1;");
    expect(restoreTerminator("select 1 -- note")).toBe("select 1; -- note");
  });

  it("extracts dollar-quoted opaque bodies accurately", () => {
    const sql =
      "create function f() returns void language sql as $$ select 1; $$; create function g() returns void language sql as $body$ select 2; $body$;";

    expect(extractOpaqueBodies(sql)).toEqual([
      "$$ select 1; $$",
      "$body$ select 2; $body$",
    ]);
  });

  it("formats SQL while preserving comments, opaque bodies, AST equivalence, and hash", async () => {
    const raw = [
      "-- better-supabase module: notes",
      "-- @bsb-block notes@1 managed",
      "-- @bsb-hash sha256:0000000000000000000000000000000000000000000000000000000000000000",
      "",
      "-- Table comment must survive.",
      'create table if not exists "public"."notes" ("id" uuid primary key, "body" text not null);',
      "",
      'create or replace function "public"."note_count"() returns bigint language sql stable security invoker set search_path = \'\' as $$',
      "  -- Body comment stays verbatim",
      '  select count(*) from "public"."notes";',
      "$$;",
      "",
    ].join("\n");

    const formatted = await formatRenderedSql(raw);

    expect(formatted).toContain("-- Table comment must survive.");
    expect(formatted).toContain("-- Body comment stays verbatim");
    expect(formatted).toMatch(/^-- @bsb-hash sha256:[0-9a-f]{64}$/m);
    expect(formatted).not.toContain(
      "0000000000000000000000000000000000000000000000000000000000000000",
    );

    const file = await formatRenderedSqlFile({
      module: "notes",
      path: "public/tables/notes.sql",
      kind: "schema",
      contents: raw,
    });

    expect(file.contents).toBe(formatted);
    expect(file.objects?.length ?? 0).toBe(2);
  });

  it("rejects formatting when a formatter alters parsed statements", async () => {
    const sql = 'create table "public"."items" ("id" uuid primary key);';

    await expect(
      formatRenderedSql(sql, {
        formatter: () => [
          'create table "public"."other_items" ("id" uuid primary key)',
        ],
      }),
    ).rejects.toBeInstanceOf(SqlFormatVerificationError);
  });

  it("rejects formatting when a formatter mutates an opaque routine body", async () => {
    const sql =
      'create or replace function "public"."f"() returns int language sql as $$ select 1; $$;';

    await expect(
      formatRenderedSql(sql, {
        formatter: () => [
          'create or replace function "public"."f"() returns int language sql as $$ select 2; $$',
        ],
      }),
    ).rejects.toBeInstanceOf(SqlFormatVerificationError);
  });

  it("defaults missing postgresMajor to 17, accepts 15/16/17, and rejects unsupported majors", async () => {
    const sql = 'create table "public"."items" ("id" uuid primary key);';

    await expect(formatRenderedSql(sql)).resolves.toContain('"items"');

    for (const major of [15, 16, 17]) {
      await expect(
        formatRenderedSql(sql, { postgresMajor: major }),
      ).resolves.toContain('"items"');
    }

    for (const unsupported of [14, 18]) {
      await expect(
        formatRenderedSql(sql, { postgresMajor: unsupported }),
      ).rejects.toBeInstanceOf(UnsupportedPostgresVersionError);
    }
  });
});

describe("checked SQL layout conversion", () => {
  it("converts flat layout to structured layout with ownership and equivalence report", async () => {
    const layout = { dir: "supabase/schemas/_better_supabase" };
    const existingFlat = renderBlocks(["invitations"], layout);

    const existing = new Map<string, string>(
      existingFlat.map((file) => [file.path, file.contents]),
    );

    existing.set(
      "supabase/schemas/_better_supabase/custom_app_view.sql",
      "create view public.custom_app_view as select 1 as n;\n",
    );

    const previouslyOwned = new Set(existingFlat.map((file) => file.path));

    const result = await convertSqlLayout({
      names: ["invitations"],
      layout,
      targetLayout: "structured",
      existing,
      previouslyOwned,
      format: false,
    });

    expect(result.safe).toBe(true);
    expect(result.report.equivalent).toBe(true);
    expect(result.report.files.created.length).toBeGreaterThan(0);
    expect(result.report.files.removed.length).toBeGreaterThan(0);
    expect(result.report.files.unmanaged).toContain(
      "supabase/schemas/_better_supabase/custom_app_view.sql",
    );
    expect(
      result.files.some((file) =>
        file.path.endsWith(
          "/invitations/better_supabase/tables/invitations.sql",
        ),
      ),
    ).toBe(true);
  });

  it("derives default existing and previouslyOwned maps and formats schema files by default", async () => {
    const result = await convertSqlLayout({
      names: ["invitations"],
      targetLayout: "structured",
    });

    expect(result.files.length).toBeGreaterThan(0);
    expect(result.classification.created.length).toBeGreaterThan(0);
  });
});

describe("CLI SQL formatter edge cases", () => {
  it("handles empty, comment-only, and non-schema inputs", async () => {
    expect(restoreTerminator("   ")).toBe("");
    expect(restoreTerminator("-- comment only")).toBe("-- comment only");
    expect(await formatRenderedSql("-- comment only\n")).toBe(
      "-- comment only\n",
    );

    const migration = {
      path: "supabase/migrations/0001_data.sql",
      contents: "insert into public.items values (1);\n",
      kind: "data" as const,
      module: "invitations",
      hash: "sha256:abc",
    };

    expect(await formatRenderedSqlFile(migration)).toBe(migration);
  });

  it("rejects unparseable original SQL, unparseable formatted SQL, and AST drift", async () => {
    await expect(formatRenderedSql("select from where ???;")).rejects.toThrow(
      /original SQL did not parse/,
    );

    await expect(
      formatRenderedSql("select 1;\n", {
        formatter: () => ["select from where ???;"],
      }),
    ).rejects.toThrow(/formatted SQL did not parse/);

    await expect(
      formatRenderedSql("select 1;\n", { formatter: () => ["select 2;"] }),
    ).rejects.toThrow(/different statement AST/);
  });

  it("handles escaped single quotes, double-quoted identifiers, and block comments", async () => {
    const sql = [
      "/* leading block */",
      'create view "public"."v""1" as',
      "select 'it''s /* not a comment */' as label,",
      "  $tag$body;still body$tag$ as raw; -- trailing comment",
      "",
    ].join("\n");

    const formatted = await formatRenderedSql(sql, {
      formatter: (stmts) => stmts,
    });

    expect(formatted).toContain("$tag$body;still body$tag$");
    expect(extractOpaqueBodies(sql)).toEqual(["$tag$body;still body$tag$"]);
  });
});
