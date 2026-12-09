import { describe, expect, it } from "vitest";

import type { DoctorContext } from "../../src/cli/doctor/rules.ts";

import { enrichedAppTables } from "../../src/cli/doctor/app-table-scope.ts";
import { primeSchemaFacts } from "../../src/cli/sql-facts.ts";
import { ownershipFiles, writtenByBlocks } from "../../src/cli/sql-layout.ts";

const drop = "drop function if exists public.edit_note(uuid, text);\n";

describe("which files the library wrote", () => {
  it("recognises a migration by its marker line", () => {
    expect(
      writtenByBlocks({
        path: "supabase/migrations/20270101000000_anything.sql",
        text: `-- @bsb-migration modules 1.2.3\n${drop}`,
      }),
    ).toBe(true);
  });

  it("recognises an older library migration by its header, without the marker", () => {
    for (const header of [
      "-- better-supabase sql: the SQL modules notes, in one migration.",
      "-- better-supabase add --adopt: the rows and settings of notes that no data migration holds yet.",
      "-- better-supabase upgrade: steps that run before the schema diff.",
      "-- The permission catalog of the installed blocks and the default grants of the owner,",
      "-- The indexes the entity page lists need, one per declared sort, facet and",
    ]) {
      expect(
        writtenByBlocks({
          path: "supabase/migrations/20270101000000_notes.sql",
          text: `${header}\n\n${drop}`,
        }),
      ).toBe(true);
    }

    // A reviewed migration may carry the project's own comments first.
    expect(
      writtenByBlocks({
        path: "supabase/migrations/20270101000000_reviewed.sql",
        text: `-- squawk-ignore-file ban-drop-column\n-- Reviewed by the team.\n\n-- better-supabase upgrade: steps pg-delta can't express.\n${drop}`,
      }),
    ).toBe(true);
  });

  it("reads a project migration named like a library one as the project's", () => {
    expect(
      writtenByBlocks({
        path: "supabase/migrations/20270101000000_better_supabase_upgrade.sql",
        text: drop,
      }),
    ).toBe(false);
    expect(
      writtenByBlocks({
        path: "supabase/migrations/20270101000000_better_supabase_modules_v2-0a1b2c3d.sql",
        text: `-- Drop the old note editor.\n${drop}-- better-supabase sql: after the first statement\n`,
      }),
    ).toBe(false);
  });
});

describe("ownership of tables and functions", () => {
  const schema = {
    path: "supabase/schemas/notes.sql",
    text: "create table public.notes (id uuid primary key);",
  };

  const migration = {
    path: "supabase/migrations/20270101000000_notes.sql",
    text: "create table public.notes (id uuid primary key);",
  };

  it("comes from the schema files when the project has them", () => {
    expect(ownershipFiles([schema, migration])).toEqual([schema]);
    expect(ownershipFiles([schema])).toEqual([schema]);
  });

  it("comes from the migrations in a project without schema files", () => {
    expect(ownershipFiles([migration])).toEqual([migration]);
  });

  /** The doctor context `enrichedAppTables` reads. */
  const context = (
    files: readonly { readonly path: string; readonly text: string }[],
  ): DoctorContext =>
    // SAFETY: enrichedAppTables reads only `sqlFiles` and these config keys.
    ({
      sqlFiles: files,
      config: { schemas: ["public"], appTables: { notes: {} } },
    }) as unknown as DoctorContext;

  const blockTable = (path: string) => ({
    path,
    text: "-- @bsb-migration modules 1.2.3\ncreate table public.notes (id uuid primary key);",
  });

  it("reads an app table a library migration created as the project's when a schema file declares it", () => {
    // The schema files decide: the project's file creates the table, so the
    // entry enriches it, whatever a migration says.
    expect([
      ...enrichedAppTables(
        context([
          schema,
          blockTable("supabase/migrations/20270101000000_modules.sql"),
        ]),
      ),
    ]).toEqual(["notes"]);
  });

  it("reads an app table a library migration created as the library's without schema files", async () => {
    const created = blockTable(
      "supabase/migrations/20270101000000_modules.sql",
    );

    await primeSchemaFacts([created], process.cwd());

    expect([...enrichedAppTables(context([created]))]).toEqual([]);
  });
});
