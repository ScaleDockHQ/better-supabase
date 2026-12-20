import { execFile } from "node:child_process";
import { randomBytes } from "node:crypto";
import { mkdir, mkdtemp, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { promisify } from "node:util";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { dbDiffCommand, runDbDiff } from "../../src/cli/commands/db.ts";
import { parseCommandArgs } from "../../src/cli/core/command.ts";
import { inStackDiff } from "../../src/cli/in-stack-diff.ts";
import { validateRunnerSegments } from "../../src/cli/in-stack-segments.ts";
import { resolveConfig } from "../../src/config/resolve.ts";

const execFileAsync = promisify(execFile);

const DB_URL =
  process.env["SUPABASE_DB_URL"] ??
  process.env["DATABASE_URL"] ??
  "postgresql://postgres:postgres@127.0.0.1:54322/postgres";

function urlForDb(baseUrl: string, dbName: string): string {
  const parsed = new URL(baseUrl);
  parsed.pathname = `/${dbName}`;

  return parsed.toString();
}

function quoteIdent(name: string): string {
  return `"${name.replaceAll('"', '""')}"`;
}

async function canConnect(url: string): Promise<boolean> {
  try {
    const pg = await import("pg");

    const client = new pg.Client({
      connectionString: url,
      connectionTimeoutMillis: 2000,
    });

    await client.connect();
    await client.query("select 1");
    await client.end();

    return true;
  } catch {
    return false;
  }
}

const LIVE = await canConnect(DB_URL);

const INITIAL_SCHEMA = `
create type public.ticket_status as enum ('open', 'closed');

create table public.tickets (
  id integer primary key,
  title text not null,
  status public.ticket_status not null default 'open'
);
`;

const SEED_DATA = `
insert into public.tickets (id, title, status) values
  (1, 'Initial open ticket', 'open'),
  (2, 'Initial closed ticket', 'closed');
`;

// Target schema exercises:
// 1. Enum extension ('archived') + immediate use in a partial index & view
// 2. Forward reference: ticket_overview() calls ticket_count_by_status() declared in a later file
const TARGET_FILE_A = `
create type public.ticket_status as enum ('open', 'closed', 'archived');

create table public.tickets (
  id integer primary key,
  title text not null,
  status public.ticket_status not null default 'open'
);

create index tickets_archived_idx on public.tickets (id)
where status = 'archived'::public.ticket_status;

create or replace function public.ticket_overview()
returns integer
language sql
stable
set search_path = ''
as $$
  select public.ticket_count_by_status('archived'::public.ticket_status);
$$;
`;

const TARGET_FILE_B = `
create or replace function public.ticket_count_by_status(p_status public.ticket_status)
returns integer
language sql
stable
set search_path = ''
as $$
  select count(*)::integer from public.tickets where status = p_status;
$$;

create or replace view public.archived_tickets as
select id, title
from public.tickets
where status = 'archived'::public.ticket_status;
`;

const SUPABASE_BIN = resolve(
  import.meta.dirname,
  "../../../../node_modules/.bin/supabase",
);

describe.skipIf(!LIVE)(
  "migration runner parity (live Postgres + Supabase CLI)",
  () => {
    const createdDbs: string[] = [];
    let workDir = "";

    async function createDisposableDb(
      suffix: string,
    ): Promise<{ name: string; url: string }> {
      const pg = await import("pg");
      const name = `bsb_mig_${suffix}_${randomBytes(3).toString("hex")}`;
      const admin = new pg.Client({ connectionString: DB_URL });
      await admin.connect();
      await admin.query(`create database ${quoteIdent(name)}`);
      await admin.end();
      createdDbs.push(name);

      return { name, url: urlForDb(DB_URL, name) };
    }

    beforeAll(async () => {
      workDir = await mkdtemp(join(tmpdir(), "bsb-mig-runner-"));
    });

    afterAll(async () => {
      if (workDir !== "") {
        await rm(workDir, { recursive: true, force: true });
      }

      if (createdDbs.length === 0) {
        return;
      }

      const pg = await import("pg");
      const admin = new pg.Client({ connectionString: DB_URL });
      await admin.connect();

      for (const db of createdDbs) {
        await admin
          .query(`drop database if exists ${quoteIdent(db)} with (force)`)
          .catch(() => {});
      }

      await admin.end();
    });

    it("applies rendered multi-segment migrations through the actual Supabase CLI runner with data preserved and an empty second diff", async () => {
      const pg = await import("pg");
      const delta = await import("@supabase/pg-delta");

      // Create two identical starting databases with initial schema + live rows.
      const planTarget = await createDisposableDb("plan");
      const runnerTarget = await createDisposableDb("runner");
      const declarativeTarget = await createDisposableDb("decl");

      for (const db of [planTarget, runnerTarget]) {
        const client = new pg.Client({ connectionString: db.url });
        await client.connect();
        await client.query(INITIAL_SCHEMA);
        await client.query(SEED_DATA);
        await client.end();
      }

      // Write declarative schema files (note: 01_a.sql forward-references 02_b.sql).
      const schemasDir = join(workDir, "supabase/schemas");
      const migrationsDir = join(workDir, "supabase/migrations");
      await mkdir(schemasDir, { recursive: true });
      await mkdir(migrationsDir, { recursive: true });
      await writeFile(
        join(workDir, "supabase/config.toml"),
        'project_id = "bsb-mig-runner-test"\n',
      );
      await writeFile(join(schemasDir, "01_a.sql"), TARGET_FILE_A);
      await writeFile(join(schemasDir, "02_b.sql"), TARGET_FILE_B);

      const schemaFiles = [
        "supabase/schemas/01_a.sql",
        "supabase/schemas/02_b.sql",
      ];

      // 1. Plan & prove via inStackDiff (exercises clone proof + rendered-file replay proof).
      const planned = await inStackDiff({
        url: planTarget.url,
        root: workDir,
        env: {},
        files: schemaFiles,
        schemasDir: "supabase/schemas",
        migrations: [],
        prove: true,
        allowPlatformStatements: true,
      });

      expect(planned.schemaDml).toEqual([]);
      expect(planned.segmentProblems).toEqual([]);
      expect(planned.blocking).toEqual([]);
      expect(planned.platformBlocked).toBe(false);
      expect(planned.gate.blocked).toBe(false);
      expect(planned.issues).toEqual([]);
      expect(planned.proof).toEqual({ status: "proved" });
      expect(planned.files.length).toBeGreaterThanOrEqual(2);
      // Enum ADD VALUE is isolated in an earlier segment so its commit completes before dependent objects use 'archived'.
      expect(
        planned.files[0]?.contents.toLowerCase().includes("add value"),
      ).toBe(true);

      // 2. Write the ordered segment files via runDbDiff.
      const diffRes = await runDbDiff(
        resolveConfig({ database: { sql: { workflow: "pg-delta" } } }, workDir),
        parseCommandArgs(dbDiffCommand, [
          "-f",
          "evolve_tickets",
          "--prove",
          "--allow-platform-statements",
        ]),
        { SUPABASE_DB_URL: planTarget.url },
      );

      expect(diffRes.code).toBe(0);

      const writtenFiles = (await readdir(migrationsDir))
        .filter((name) => name.endsWith(".sql"))
        .toSorted();

      expect(writtenFiles).toHaveLength(planned.files.length);

      // 3. Apply those exact rendered migration files via the actual Supabase CLI runner!
      const up = await execFileAsync(
        SUPABASE_BIN,
        [
          "migration",
          "up",
          "--workdir",
          workDir,
          `--remote=${runnerTarget.url}`,
          "--include-all",
          "--yes",
        ],
        {
          cwd: workDir,
          env: { ...process.env, SUPABASE_YES: "true" },
          timeout: 60_000,
        },
      );

      expect(up.stdout + up.stderr).not.toContain("ERROR:");

      // 4. Verify existing rows were preserved and new enum value, index, forward-referenced function & view all work.
      const runnerClient = new pg.Client({
        connectionString: runnerTarget.url,
      });

      await runnerClient.connect();

      const rows = await runnerClient.query<{
        id: number;
        title: string;
        status: string;
      }>("select id, title, status::text from public.tickets order by id");

      expect(rows.rows).toEqual([
        { id: 1, title: "Initial open ticket", status: "open" },
        { id: 2, title: "Initial closed ticket", status: "closed" },
      ]);

      // Insert a row using the new enum value and query the forward-referenced function & view.
      await runnerClient.query(
        "insert into public.tickets (id, title, status) values (3, 'Archived ticket', 'archived')",
      );

      const overview = await runnerClient.query<{ ticket_overview: number }>(
        "select public.ticket_overview()",
      );

      expect(overview.rows[0]?.ticket_overview).toBe(1);

      const archivedView = await runnerClient.query<{ id: number }>(
        "select id from public.archived_tickets",
      );

      expect(archivedView.rows).toEqual([{ id: 3 }]);

      await runnerClient.end();

      // 5. Require an empty second diff against the database migrated by the Supabase CLI runner.
      const secondDiff = await inStackDiff({
        url: runnerTarget.url,
        root: workDir,
        env: {},
        files: schemaFiles,
        schemasDir: "supabase/schemas",
        migrations: [],
      });

      expect(secondDiff.sql).toBe("");
      expect(secondDiff.files).toEqual([]);

      // 6. Compare live schema catalog parity against a fresh declarative database.
      const declPool = new pg.Pool({ connectionString: declarativeTarget.url });
      const runnerPool = new pg.Pool({ connectionString: runnerTarget.url });

      const shadow = await delta.provisionCoLocatedShadow(
        declarativeTarget.url,
      );

      const shadowPool = new pg.Pool({ connectionString: shadow.url });

      try {
        const fromScratch = await delta.planSchemaFiles(
          declPool,
          shadowPool,
          [
            { name: "01_a.sql", sql: TARGET_FILE_A },
            { name: "02_b.sql", sql: TARGET_FILE_B },
          ],
          { profile: delta.supabaseProfile, renames: "off" },
        );

        const renderedDecl = delta.renderPlanFiles(fromScratch.plan, {
          allowDrops: false,
        });

        for (const file of renderedDecl.files) {
          const c = await declPool.connect();

          try {
            if (file.transactional) {
              await c.query("begin");
              await c.query(file.contents);
              await c.query("commit");
            } else {
              await c.query(file.contents);
            }
          } finally {
            c.release();
          }
        }

        const [runnerExt, declExt] = await Promise.all([
          delta.extract(runnerPool),
          delta.extract(declPool),
        ]);

        const parity = delta.plan(runnerExt.factBase, declExt.factBase);

        const appDiffs = parity.actions.filter(
          (action) =>
            !(
              "schema" in action.subject &&
              action.subject.schema === "supabase_migrations"
            ) &&
            !(
              "name" in action.subject &&
              action.subject.name === "supabase_migrations"
            ),
        );

        expect(appDiffs).toEqual([]);
      } finally {
        await runnerPool.end();
        await declPool.end();
        await shadowPool.end();
        await shadow.cleanup();
      }
    }, 90_000);

    it("applies standalone non-transactional operations through the Supabase CLI runner", async () => {
      const pg = await import("pg");
      const db = await createDisposableDb("standalone");

      const standaloneDir = await mkdtemp(
        join(tmpdir(), "bsb-mig-standalone-"),
      );

      try {
        const client = new pg.Client({ connectionString: db.url });
        await client.connect();
        await client.query(
          "create table public.events (id integer primary key, kind text not null); insert into public.events values (1, 'boot');",
        );
        await client.end();

        const migrationsDir = join(standaloneDir, "supabase/migrations");
        await mkdir(migrationsDir, { recursive: true });
        await writeFile(
          join(standaloneDir, "supabase/config.toml"),
          'project_id = "bsb-mig-standalone-test"\n',
        );

        // Single-statement non-transactional operation (CREATE INDEX CONCURRENTLY cannot run inside a tx block).
        const concurrentIndexSql =
          "create index concurrently if not exists events_kind_idx on public.events (kind);\n";

        expect(
          validateRunnerSegments([
            {
              suffix: "_1",
              contents: concurrentIndexSql,
              transactional: false,
              actionCount: 1,
            },
          ]),
        ).toEqual([]);

        await writeFile(
          join(migrationsDir, "20261220120000_concurrent_index.sql"),
          concurrentIndexSql,
        );

        await execFileAsync(
          SUPABASE_BIN,
          [
            "migration",
            "up",
            "--workdir",
            standaloneDir,
            `--remote=${db.url}`,
            "--include-all",
            "--yes",
          ],
          {
            cwd: standaloneDir,
            env: { ...process.env, SUPABASE_YES: "true" },
            timeout: 60_000,
          },
        );

        const verify = new pg.Client({ connectionString: db.url });
        await verify.connect();

        const idx = await verify.query<{ indexname: string }>(
          "select indexname from pg_indexes where schemaname = 'public' and tablename = 'events' and indexname = 'events_kind_idx'",
        );

        const rows = await verify.query<{ id: number; kind: string }>(
          "select id, kind from public.events",
        );

        await verify.end();

        expect(idx.rows).toEqual([{ indexname: "events_kind_idx" }]);
        expect(rows.rows).toEqual([{ id: 1, kind: "boot" }]);
      } finally {
        await rm(standaloneDir, { recursive: true, force: true });
      }
    }, 60_000);

    it("refuses unsupported non-transactional multi-statement segments before publication", () => {
      const problems = validateRunnerSegments([
        {
          suffix: "_1",
          contents:
            "alter type public.ticket_status add value 'pending';\ncreate index concurrently idx_x on public.tickets (id);\n",
          transactional: false,
          actionCount: 2,
        },
      ]);

      expect(problems).toHaveLength(1);
      expect(problems[0]).toContain(
        "is non-transactional but contains 2 statements",
      );
    });
  },
);
