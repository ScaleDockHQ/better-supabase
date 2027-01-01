import { mkdir, mkdtemp, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Client, DatabaseError } from "pg";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import type { ScratchDatabase } from "./scratch-database.ts";

import {
  dbDiffCommand,
  dbQueryCommand,
  runDbDiff,
  runDbQuery,
} from "../../src/cli/commands/db.ts";
import {
  dbPolicySetCommand,
  dbPolicyShowCommand,
  runPolicySet,
  runPolicyShow,
} from "../../src/cli/commands/policy.ts";
import { parseCommandArgs } from "../../src/cli/core/command.ts";
import { getPolicyOf } from "../../src/cli/database-policy.ts";
import { resolveConfig } from "../../src/config/index.ts";
import { renderBlocks } from "../../src/sql/render.ts";
import { reachable } from "./block-session.ts";
import { createScratchDatabase } from "./scratch-database.ts";

const live = await reachable();

const READER = `bsb_policy_reader_${String(process.pid)}`;

const LOSS = "DATABASE_POLICY_DATA_LOSS";
const ACCESS = "DATABASE_POLICY_ACCESS_WIDENING";

/** The app's schema: what the target holds before each case. */
const APP = {
  schema: "create schema app;",
  notes: `create table app.notes (id integer primary key, title text, amount integer);
alter table app.notes enable row level security;
alter table app.notes force row level security;
grant select on app.notes to authenticated;`,
  own: "create policy own on app.notes for select to authenticated using (id = 1);",
  tenant:
    "create policy tenant on app.notes as restrictive for select to anon, authenticated using (id < 9);",
  view: `create view app.note_list with (security_invoker = true) as select id, title from app.notes;
grant select on app.note_list to authenticated;`,
  total:
    "create function app.total() returns integer language sql as $$ select 1 $$;",
};

const blockFiles = (...others: readonly "audit"[]): string[] =>
  renderBlocks([...others, "database-policies"], {
    modules: {
      audit: { options: { partitioned: true } },
      "database-policies": { options: { enforce: true } },
    },
  })
    .filter((file) => file.kind === "schema")
    .map((file) => file.contents);

describe.skipIf(!live)("database policies on a live database", () => {
  /** With the audit log, whose registry of partitions holds rows. */
  let audited: ScratchDatabase;
  /** The diff target: the block's own files and the app's. */
  let scratch: ScratchDatabase;
  let client: Client;
  let auditedClient: Client;
  let root = "";

  const env = (): { DATABASE_URL: string } => ({ DATABASE_URL: scratch.url });

  const config = () =>
    resolveConfig({ database: { sql: { workflow: "pg-delta" } } }, root);

  /** Runs `sql` as an ordinary session and rolls it back; the refusal's hint. */
  async function refusal(
    sql: string,
    on: Client = client,
  ): Promise<string | undefined> {
    await on.query("begin");

    try {
      await on.query(sql);

      return undefined;
    } catch (error) {
      return error instanceof DatabaseError
        ? (error.hint ?? error.message)
        : String(error);
    } finally {
      await on.query("rollback");
    }
  }

  const record = async (
    change: string,
    loss: string,
    access: string,
  ): Promise<void> => {
    const result = await runPolicySet(
      config(),
      parseCommandArgs(dbPolicySetCommand, [
        "--change",
        change,
        "--data-loss",
        loss,
        "--access-widening",
        access,
      ]),
      env(),
    );

    expect(result.code).toBe(0);
  };

  const diff = (
    argv: string[],
    policyUrl?: string,
  ): ReturnType<typeof runDbDiff> =>
    runDbDiff(
      config(),
      // The scratch database lacks the platform's own baseline (ADR 1325).
      parseCommandArgs(dbDiffCommand, [
        "--in-stack",
        "--allow-platform-statements",
        "--no-strict-coverage",
        ...argv,
      ]),
      env(),
      undefined,
      policyUrl,
    );

  /** Writes the app's files, with some of them replaced. */
  const writeApp = async (changed: Partial<typeof APP> = {}): Promise<void> => {
    await writeFile(
      join(root, "supabase/schemas/app.sql"),
      Object.values({ ...APP, ...changed }).join("\n\n"),
    );
  };

  beforeAll(async () => {
    scratch = await createScratchDatabase("database_policies");
    await scratch.run([...blockFiles(), Object.values(APP).join("\n")]);
    client = new Client({ connectionString: scratch.url });
    await client.connect();
    audited = await createScratchDatabase("database_policies_audit");
    await audited.run(blockFiles("audit"));
    auditedClient = new Client({ connectionString: audited.url });
    await auditedClient.connect();
    root = await mkdtemp(join(tmpdir(), "bsb-database-policies-"));
    await mkdir(join(root, "supabase/schemas/bsb"), { recursive: true });

    // The files hold what the target has, so a diff plans the app's change only.
    for (const [index, contents] of blockFiles().entries()) {
      await writeFile(
        join(
          root,
          `supabase/schemas/bsb/${String(index).padStart(2, "0")}.sql`,
        ),
        contents,
      );
    }
  }, 120_000);

  beforeEach(async () => {
    await client.query("delete from better_supabase.database_policies");
    await writeApp();
  });

  afterAll(async () => {
    await client.query(`drop role if exists ${READER}`).catch(() => {});
    await client.end();
    await auditedClient.end();
    await scratch.drop();
    await audited.drop();
    await rm(root, { recursive: true, force: true });
  });

  describe("the event triggers, for SQL that never went through the CLI", () => {
    beforeEach(() => record("migrate", "forbidden", "forbidden"));

    it.each([
      ["drop table app.notes cascade", LOSS],
      ["alter table app.notes drop column amount", LOSS],
      ["alter table app.notes alter column amount type smallint", LOSS],
      ["drop schema app cascade", LOSS],
      ["alter table app.notes disable row level security", ACCESS],
      ["alter table app.notes no force row level security", ACCESS],
      ["drop policy own on app.notes", ACCESS],
      ["create policy every on app.notes for select using (true)", ACCESS],
      ["alter policy own on app.notes using (true)", ACCESS],
      ["grant insert on app.notes to authenticated", ACCESS],
      ["alter view app.note_list reset (security_invoker)", ACCESS],
      ["alter function app.total() security definer", ACCESS],
      ["do $$ begin execute 'drop table app.notes cascade'; end $$", LOSS],
    ])("refuses %s", async (sql, hint) => {
      expect(await refusal(sql)).toBe(hint);
    });

    it.each([
      "alter table app.notes add column body text",
      "alter table app.notes alter column amount type bigint",
      "create index on app.notes (title)",
      "create policy few on app.notes as restrictive for select using (id < 5)",
      "revoke select on app.notes from authenticated",
      `create table app.tags (id integer, name text);
       alter table app.tags enable row level security;
       create policy read on app.tags for select to authenticated using (true);
       grant select on app.tags to authenticated`,
      "create temp table t (id integer, extra text); alter table t drop column extra; drop table t",
      "create extension hstore with schema extensions; alter extension hstore update; drop extension hstore",
    ])("lets %s through", async (sql) => {
      expect(await refusal(sql)).toBeUndefined();
    });

    it("lets the audit log drop a month whose retention ended", async () => {
      const partition = `create table better_supabase.audit_events_p202001 partition of better_supabase.audit_events
        for values from ('2020-01-01T00:00:00Z') to ('2020-02-01T00:00:00Z')`;

      await auditedClient.query(
        "insert into better_supabase.database_policies (data_loss, access_widening) values ('forbidden', 'forbidden')",
      );
      await auditedClient.query(partition);
      await auditedClient.query("select better_supabase.purge_audit_log()");

      const { rows } = await auditedClient.query(
        "select to_regclass('better_supabase.audit_events_p202001') as part",
      );

      expect(rows).toEqual([{ part: null }]);
      expect(
        await refusal("drop table better_supabase.audit_events", auditedClient),
      ).toBe(LOSS);
      expect(
        await refusal(
          "select better_supabase.maintain_partitions()",
          auditedClient,
        ),
      ).toBeUndefined();
    });

    // The bypasses the docs name. A change here is a change to the docs.
    it.each([
      "delete from app.notes",
      "truncate app.notes",
      "set local session_replication_role = replica; drop table app.notes cascade",
      "drop event trigger bsb_database_policy_drop; drop table app.notes cascade",
      "delete from better_supabase.database_policies; drop table app.notes cascade",
    ])("does not see %s", async (sql) => {
      expect(await refusal(sql)).toBeUndefined();
    });
  });

  describe("the CLI", () => {
    it("shows the defaults, then what was recorded", async () => {
      const show = () =>
        runPolicyShow(
          config(),
          parseCommandArgs(dbPolicyShowCommand, []),
          env(),
        );

      expect((await show()).data).toMatchObject({
        installed: true,
        enforced: true,
        policy: { recorded: false, dataLoss: "consent" },
      });

      await record("migrate", "forbidden", "consent");

      expect((await show()).data).toMatchObject({
        policy: {
          recorded: true,
          change: ["migrate"],
          dataLoss: "forbidden",
          updatedBy: "postgres",
        },
      });
    });

    it("refuses db query before the file runs", async () => {
      await record("migrate,reconcile", "forbidden", "forbidden");
      await writeFile(
        join(root, "change.sql"),
        "insert into app.notes values (100);\nalter table app.notes drop column amount;",
      );

      await expect(
        runDbQuery(
          config(),
          parseCommandArgs(dbQueryCommand, ["change.sql"]),
          env(),
        ),
      ).rejects.toMatchObject({ code: "policy_forbids" });

      const { rows } = await client.query(
        "select 1 from app.notes where id = 100",
      );

      expect(rows).toEqual([]);
    });

    it("refuses db diff with every flag, and writes no file", async () => {
      await record("migrate", "forbidden", "forbidden");
      await writeApp({
        notes: APP.notes
          .replace(", amount integer", "")
          .replace("alter table app.notes force row level security;\n", ""),
      });

      const refused = diff([
        "--allow-data-loss",
        "--allow-access-widening",
        "-f",
        "drop_amount",
      ]);

      await expect(refused).rejects.toMatchObject({
        code: "policy_forbids",
        problem: {
          issues: [
            expect.stringContaining("amount"),
            "row level security is no longer forced on the owner of app.notes",
          ],
        },
      });
      expect(await readdir(join(root, "supabase"))).toEqual(["schemas"]);
    }, 60_000);

    it("asks for each flag alone while the policy needs consent", async () => {
      await writeApp({
        notes: APP.notes.replace(", amount integer", ""),
        own: "",
      });

      const loss = await diff(["--allow-access-widening"]);

      expect(loss).toMatchObject({ code: 1, errorCode: "check_failed" });
      expect(loss.error).toContain("--allow-data-loss");
      expect(loss.error).not.toContain("--allow-access-widening");

      const access = await diff(["--allow-data-loss"]);

      expect(access).toMatchObject({ code: 1, errorCode: "check_failed" });
      expect(access.error).toContain("policy app.notes.own is dropped");

      expect(
        await diff(["--allow-data-loss", "--allow-access-widening"]),
      ).toMatchObject({ code: 0 });
    }, 120_000);

    it("refuses db diff where only direct changes are allowed", async () => {
      await record("reconcile", "consent", "consent");

      await expect(diff([])).rejects.toMatchObject({ code: "policy_forbids" });
    });

    it.each<[string, Partial<typeof APP>, string[]]>([
      [
        "row level security turned off",
        {
          notes: APP.notes.replace(
            "alter table app.notes enable row level security;\n",
            "",
          ),
        },
        ["row level security is turned off on app.notes"],
      ],
      [
        "a loosened policy",
        { own: APP.own.replace("id = 1", "true") },
        ["policy app.notes.own changes its USING expression"],
      ],
      [
        "a policy for one more role",
        { own: APP.own.replace("authenticated", "anon, authenticated") },
        ["policy app.notes.own lets anon through"],
      ],
      [
        "a restrictive policy that holds fewer roles",
        { tenant: APP.tenant.replace("anon, ", "") },
        ["restrictive policy app.notes.tenant no longer holds anon"],
      ],
      [
        "a new permissive policy",
        {
          own: `${APP.own}\ncreate policy every on app.notes for select to anon using (true);`,
        },
        ["permissive policy app.notes.every lets anon through"],
      ],
      [
        "a wider grant",
        {
          notes: APP.notes.replace(
            "grant select on app.notes",
            "grant select, update on app.notes",
          ),
        },
        ["authenticated gets UPDATE on app.notes"],
      ],
      [
        "a view that stops being security_invoker",
        { view: APP.view.replace(" with (security_invoker = true)", "") },
        [
          "app.note_list is no longer security_invoker, so it reads past row level security",
        ],
      ],
      [
        "a function that becomes security definer",
        { total: APP.total.replace("sql as", "sql security definer as") },
        ["app.total() becomes security definer"],
      ],
      [
        "a new table with its policies and grants",
        {
          total: `${APP.total}
create table app.tags (id integer primary key);
alter table app.tags enable row level security;
create policy tags_read on app.tags for select to authenticated using (true);
grant select on app.tags to authenticated;`,
        },
        [],
      ],
      [
        "a new function's body",
        { total: APP.total.replace("select 1", "select 2") },
        [],
      ],
      [
        "a column that is added",
        {
          notes: APP.notes.replace(
            "amount integer",
            "amount integer, body text",
          ),
        },
        [],
      ],
    ])(
      "classifies %s from the planner's own deltas",
      async (_, changed, expected) => {
        await writeApp(changed);

        const result = await diff([]);

        expect(result.code).toBe(expected.length === 0 ? 0 : 1);
        expect(
          (
            (result.data as { accessWidening?: { message: string }[] })
              .accessWidening ?? []
          ).map(({ message }) => message),
        ).toEqual(expected);
      },
      60_000,
    );

    it("takes an accepted rename for neither data loss nor access widening", async () => {
      const hint = join(root, "supabase/migrations");
      await mkdir(hint, { recursive: true });
      await writeFile(
        join(hint, "20260101000000_rename.sql"),
        "-- bsb: rename app.notes -> app.memos\n",
      );
      await client.query(
        "create schema supabase_migrations; create table supabase_migrations.schema_migrations (version text primary key); insert into supabase_migrations.schema_migrations values ('20260101000000')",
      );
      await record("migrate", "forbidden", "forbidden");
      await writeFile(
        join(root, "supabase/schemas/app.sql"),
        Object.values(APP).join("\n\n").replaceAll("app.notes", "app.memos"),
      );

      try {
        const result = await diff([]);

        expect(result).toMatchObject({ code: 0 });
        expect(result.output).toMatch(/rename to "?memos"?/iu);
      } finally {
        await client.query("drop schema supabase_migrations cascade");
        await rm(hint, { recursive: true, force: true });
      }
    }, 60_000);

    it("writes a migration for a new table that the forbidding database accepts", async () => {
      await record("migrate", "forbidden", "forbidden");
      await writeApp({
        total: `${APP.total}
create table app.tags (id integer primary key, note_id integer references app.notes (id));
alter table app.tags enable row level security;
create policy tags_read on app.tags for select to authenticated using (true);
grant select on app.tags to authenticated;
create view app.tag_list with (security_invoker = true) as select id from app.tags;
grant select on app.tag_list to authenticated;`,
      });

      const { output, code } = await diff([]);

      expect(code).toBe(0);
      expect(await refusal(output ?? "")).toBeUndefined();
    }, 60_000);

    it("fails closed for a role that can't read the policy", async () => {
      await record("migrate", "forbidden", "forbidden");
      await client.query(
        `create role ${READER} login password 'bsb-policy-reader'`,
      );

      const url = new URL(scratch.url);
      url.username = READER;
      url.password = "bsb-policy-reader";

      await expect(getPolicyOf(url.toString())).rejects.toMatchObject({
        code: "policy_unreadable",
      });
      await expect(diff([], url.toString())).rejects.toMatchObject({
        code: "policy_unreadable",
      });
    });
  });
});
