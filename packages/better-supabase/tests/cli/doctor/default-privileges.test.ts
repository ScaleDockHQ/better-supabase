import { describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";
import type {
  Catalog,
  CatalogTable,
  Snapshot,
} from "../../../src/cli/introspect/types.ts";

import { parseSnapshot } from "../../../src/cli/commands/snapshot.ts";
import { RULES, runRules } from "../../../src/cli/doctor/rules.ts";
import { toCatalog } from "../../../src/cli/introspect/catalog.ts";
import { fromCatalog } from "../../../src/cli/introspect/from-catalog.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { moduleSnapshotFixture as fixture } from "../fixtures/library.ts";

const base = await parseSnapshot(fixture);

/** The fixture with only `public.notes`, granted to both API roles. */
function snapshot(): Snapshot {
  const copy = structuredClone(toCatalog(base)) as {
    -readonly [K in keyof Catalog]: Catalog[K];
  };

  const notes = copy.tables.find(
    (table) => table.schema === "public" && table.name === "notes",
  )! as { -readonly [K in keyof CatalogTable]: CatalogTable[K] };

  notes.grants = [
    { role: "anon", privileges: ["SELECT"] },
    { role: "authenticated", privileges: ["SELECT", "INSERT"] },
    { role: "service_role", privileges: ["SELECT"] },
  ];

  copy.tables = [notes];

  const snap = fromCatalog(copy);

  return {
    ...snap,
    extras: {
      ...snap.extras,
      functionInventory: [
        {
          schema: "public",
          name: "archive_note",
          signature: "note uuid",
          execute: ["authenticated"],
          policy: false,
          trigger: false,
        },
        {
          schema: "public",
          name: "touch_note",
          signature: "",
          execute: ["anon", "authenticated"],
          policy: false,
          trigger: true,
        },
      ],
    },
  };
}

const context = (sql: string | undefined): DoctorContext => ({
  config: resolveConfig({}, "/project"),
  snapshot: snapshot(),
  configToml: undefined,
  envFiles: [],
  gitignore: "",
  sources: [],
  ...(sql === undefined
    ? {}
    : { sqlFiles: [{ path: "supabase/schemas/notes.sql", text: sql }] }),
});

const run = (ctx: DoctorContext) =>
  runRules(
    ctx,
    RULES.filter((rule) => rule.code === "BS118"),
  );

describe("Data API access through default privileges (BS118)", () => {
  it("reports tables and functions no file grants to the API roles", async () => {
    const findings = await run(
      context("create table public.notes (id uuid primary key);"),
    );

    expect(findings).toMatchObject([
      {
        code: "BS118",
        severity: "warning",
        target: "public.notes",
        object: { kind: "table", schema: "public", name: "notes" },
        message: expect.stringContaining(
          "anon and authenticated reach table public.notes only through default privileges",
        ),
      },
      {
        target: "public.archive_note(note uuid)",
        object: { kind: "function", schema: "public", name: "archive_note" },
        message: expect.stringContaining("authenticated may execute"),
      },
    ]);
  });

  it("names only the role a file leaves out", async () => {
    const findings = await run(
      context(`grant select on table "public"."notes" to authenticated;
grant execute on function public.archive_note(uuid) to authenticated;`),
    );

    expect(findings).toMatchObject([
      {
        target: "public.notes",
        message: expect.stringMatching(/^anon reach table public\.notes/),
      },
    ]);
  });

  it("accepts bulk grants and the project's own default privileges", async () => {
    expect(
      await run(
        context(`grant select on all tables in schema public to anon, authenticated;
alter default privileges for role postgres in schema public grant execute on functions to authenticated;`),
      ),
    ).toEqual([]);
  });

  it("does not read a default privileges grant as a grant on an object", async () => {
    const findings = await run(
      context(
        "alter default privileges in schema private grant select on tables to anon, authenticated;",
      ),
    );

    expect(findings.map((finding) => finding.target)).toEqual([
      "public.notes",
      "public.archive_note(note uuid)",
    ]);
  });

  it("ignores grants inside comments and skips a project without SQL files", async () => {
    expect(
      await run(
        context(
          "-- grant select on public.notes to anon, authenticated;\ncreate table public.notes ();",
        ),
      ),
    ).toHaveLength(2);
    expect(await run(context(undefined))).toEqual([]);
  });
});
