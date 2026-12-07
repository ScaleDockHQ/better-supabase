import type { MockInstance } from "vitest";

import { PgParser } from "@supabase/pg-parser";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * The scale gate of the SQL reader (ADR 1308): `gen` on a project with 902
 * migrations (42 MB) parsed every one of them to find 11 audit registrations,
 * which took 12 s and 2.1 GB. The layout must parse only the schema files and
 * the statements of the migrations that can register, drop or rename a table.
 */
const MIGRATIONS = 300;

/** About 15 KB of DDL that no audit or vector reader needs. */
const noise = (n: number): string =>
  Array.from(
    { length: 120 },
    (_, i) =>
      `create table if not exists public.t${String(n)}_${String(i)} (id uuid primary key, name text not null, created_at timestamptz default now());`,
  ).join("\n");

const migration = (n: number): string =>
  `supabase/migrations/2026010${String(1 + Math.floor(n / 100))}${String(n % 100).padStart(6, "0")}_m.sql`;

describe("the layout on a large project", () => {
  let root: string;
  let parse: MockInstance<PgParser["parse"]>;
  let scan: MockInstance<PgParser["scan"]>;

  const events: readonly string[] = [
    "select better_supabase.audit('public.renamed', ignore => '{updated_at}');\nselect better_supabase.audit('public.dropped');\nselect better_supabase.audit('public.unaudited');",
    "set search_path = crm;\ncreate table deals (id int);\nselect better_supabase.audit('deals');\ndrop table deals;",
    "alter table public.renamed rename to moved;",
    "do $$ begin drop table if exists public.dropped; end $$;",
    "select better_supabase.unaudit('public.unaudited');",
    'create trigger bsb_audit after insert on public.triggered for each row execute function better_supabase.audit_row_change(\'{"redact":["secret"]}\');',
  ];

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "bsb-layout-scale-"));
    await mkdir(join(root, "supabase/migrations"), { recursive: true });
    await mkdir(join(root, "supabase/schemas"), { recursive: true });
    await writeFile(
      join(root, "supabase/config.toml"),
      '[db.migrations]\nschema_paths = ["./schemas/*.sql"]\n',
    );

    const every = Math.floor(MIGRATIONS / events.length);

    await Promise.all(
      Array.from({ length: MIGRATIONS }, (_, n) =>
        writeFile(
          join(root, migration(n)),
          n % every === 0 && n / every < events.length
            ? `${noise(n)}\n${events[n / every]!}\n`
            : `${noise(n)}\n`,
        ),
      ),
    );

    await writeFile(
      join(root, "supabase/schemas/010_app.sql"),
      "create table public.kept (id int);\nselect better_supabase.audit('public.kept');\n",
    );

    // Spies that call through, so the counts come from their calls.
    parse = vi.spyOn(PgParser.prototype, "parse");
    scan = vi.spyOn(PgParser.prototype, "scan");

    vi.resetModules();
  });

  afterEach(async () => {
    vi.restoreAllMocks();
    await rm(root, { recursive: true, force: true });
  });

  it(
    "parses the excerpts of a few migrations and reads the registrations in order",
    { timeout: 120_000 },
    async () => {
      const { moduleLayoutFor } = await import("../../src/cli/sql-layout.ts");
      const { resolveConfig } = await import("../../src/config/index.ts");

      const layout = await moduleLayoutFor(
        resolveConfig({ database: { sql: { workflow: "pg-delta" } } }, root),
        { names: ["audit"] },
      );

      expect(layout.auditedTables).toEqual([
        { target: "public.deals", ignore: [], redact: [] },
        { target: "public.kept", ignore: [], redact: [] },
        { target: "public.moved", ignore: ["updated_at"], redact: [] },
        { target: "public.triggered", ignore: [], redact: ["secret"] },
      ]);

      // The noise is 4.4 MB; the excerpts and the schema file are under 1 KB.
      expect(
        parse.mock.calls.reduce((sum, [sql]) => sum + sql.length, 0),
      ).toBeLessThan(20_000);
      expect(parse.mock.calls.length).toBeLessThanOrEqual(events.length + 1);
      // Only the migrations that hold an event are scanned, once to cut the
      // excerpt and once more to read it.
      expect(scan.mock.calls.length).toBeLessThanOrEqual(2 * events.length + 1);
    },
  );

  it(
    "reads the vector schema from the create extension statement of a migration",
    { timeout: 120_000 },
    async () => {
      await writeFile(
        join(root, "supabase/migrations/20260201000000_vector.sql"),
        `${noise(900)}\n-- the vector extension lives in extensions\ncreate extension if not exists vector with schema extensions;\n`,
      );
      await writeFile(
        join(root, "supabase/migrations/20260201000001_note.sql"),
        `${noise(901)}\ncomment on extension plpgsql is 'not vector';\n`,
      );

      const { moduleLayoutFor } = await import("../../src/cli/sql-layout.ts");
      const { resolveConfig } = await import("../../src/config/index.ts");

      const layout = await moduleLayoutFor(
        resolveConfig({ database: { sql: { workflow: "pg-delta" } } }, root),
        { names: ["vector-search"] },
      );

      expect(layout.vectorSchema).toBe("extensions");
      expect(
        parse.mock.calls.reduce((sum, [sql]) => sum + sql.length, 0),
      ).toBeLessThan(20_000);
    },
  );
});
