import {
  mkdir,
  mkdtemp,
  readdir,
  readFile,
  rm,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { afterEach, beforeAll, beforeEach, describe, expect, it } from "vitest";

import type { BlocksInput } from "../../../src/config/index.ts";

import { primeModuleDefaults } from "../../../src/cli/adopted-columns.ts";
import { configuredTasks } from "../../../src/cli/commands/gen-pipeline.ts";
import {
  powersyncStreamsCommand,
  runPowerSync as runPowerSyncUnchecked,
} from "../../../src/cli/commands/powersync.ts";
import { hasMigrationSuffix } from "../../../src/cli/sql/migration-names.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { checkingData } from "../data-validator.ts";

const runPowerSync = checkingData("powersync streams", runPowerSyncUnchecked);

const SNAPSHOT = resolve(
  import.meta.dirname,
  "../../../../../supabase/snapshot.json",
);

const BLOCKS = {
  memberships: {},
  organizations: {},
  notifications: {},
  attachments: {},
};

describe("powersync streams", () => {
  let root: string;

  // Reading every block's default SQL is work of the process, not of the first
  // test with a block over an app table.
  beforeAll(async () => {
    await primeModuleDefaults(["memberships"]);
  });

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "better-supabase-powersync-"));
    await mkdir(join(root, "supabase/migrations"), { recursive: true });
    await writeFile(join(root, "supabase/config.toml"), "");
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  const config = (instances?: string[]) =>
    resolveConfig(
      {
        blocks: BLOCKS,
        ...(instances === undefined
          ? {}
          : { gen: { powersync: { instances } } }),
      },
      root,
    );

  const now = () => new Date("2026-10-25T12:00:00Z");

  const migrations = async () =>
    (await readdir(join(root, "supabase/migrations"))).filter((name) =>
      hasMigrationSuffix(name, "_powersync_publication.sql"),
    );

  it("asks for the instances when gen.powersync is unset", async () => {
    expect(await runPowerSync(config(), {}, now)).toMatchObject({
      code: 1,
      errorCode: "config_invalid",
    });
  });

  it("refuses a block that can't sync and an unknown key", async () => {
    expect(
      await runPowerSync(config(["organizations"]), {}, now),
    ).toMatchObject({
      code: 1,
      error: expect.stringContaining("organizations installs organizations"),
    });

    expect(await runPowerSync(config(["inbox"]), {}, now)).toMatchObject({
      code: 1,
      error: "inbox is not a block in the config.",
    });
  });

  it("writes the streams, the schema and one publication migration", async () => {
    const settings = config(["notifications", "attachments"]);

    expect(configuredTasks(settings)).toContain("powersync");

    const first = await runPowerSync(settings, {}, now);

    expect(first.code).toBe(0);

    expect(
      await readFile(join(root, "powersync/sync-streams.yaml"), "utf-8"),
    ).toContain("notifications_recipients:");

    expect(
      await readFile(join(root, "powersync/schema.ts"), "utf-8"),
    ).toContain("export const blockTables");

    expect(await migrations()).toHaveLength(1);

    await runPowerSync(settings, {}, now);

    expect(await migrations()).toHaveLength(1);

    expect(await runPowerSync(settings, { check: true }, now)).toMatchObject({
      code: 0,
    });
  });

  it("declares the publication in the schema files when the repo has them", async () => {
    await mkdir(join(root, "supabase/schemas"), { recursive: true });

    const result = await runPowerSync(config(["notifications"]), {}, now);

    expect(result.code).toBe(0);

    const declared = await readFile(
      join(root, "supabase/schemas/powersync_publication.sql"),
      "utf-8",
    );

    expect(declared).toContain("create publication powersync for table");
    expect(declared).toContain("notification");
  });

  it("adds a new migration when the synced tables change", async () => {
    await runPowerSync(config(["notifications"]), {}, now);

    const later = () => new Date("2026-10-26T12:00:00Z");

    expect(
      await runPowerSync(
        config(["notifications", "attachments"]),
        { check: true },
        later,
      ),
    ).toMatchObject({ code: 1 });

    await runPowerSync(config(["notifications", "attachments"]), {}, later);

    expect(await migrations()).toHaveLength(2);
  });

  const jobsFile = `create table public.jobs (id uuid primary key, organization_id uuid not null, deleted_at timestamptz);
comment on table public.jobs is '@bsb subject type=job deleted-at=deleted_at';
create view public.job_attachments as
  select id, tenant_id as organization_id, subject_id as job_id from better_supabase.attachments where subject_type = 'job';
`;

  it("scopes a projected attachments stream to the app's subject rows", async () => {
    await mkdir(join(root, "supabase/schemas"), { recursive: true });
    await writeFile(join(root, "supabase/schemas/010_app.sql"), jobsFile);

    const result = await runPowerSync(
      config(["memberships", "attachments"]),
      {},
      now,
    );

    expect(result.code).toBe(0);

    expect(
      await readFile(join(root, "powersync/sync-streams.yaml"), "utf-8"),
    ).toContain(
      "subject_id IN (SELECT id::text FROM public.jobs WHERE organization_id IN active_orgs AND deleted_at IS NULL)",
    );
  });

  it("reads a child table's columns from the snapshot and refuses without one", async () => {
    await mkdir(join(root, "supabase/schemas"), { recursive: true });
    await writeFile(join(root, "supabase/schemas/010_app.sql"), jobsFile);

    const result = await runPowerSync(
      resolveConfig(
        {
          blocks: BLOCKS,
          gen: {
            powersync: {
              instances: ["memberships"],
              children: [
                {
                  table: "public.job_parties",
                  parent: "job",
                  column: "job_id",
                },
              ],
            },
          },
        },
        root,
      ),
      {},
      now,
    );

    expect(result).toMatchObject({
      code: 1,
      errorCode: "config_invalid",
      error: expect.stringContaining("has no job_id column"),
    });
  });

  it("takes --instance and --out over the config", async () => {
    const result = await runPowerSync(
      config(["notifications", "attachments"]),
      { instance: "notifications", out: "sync" },
      now,
    );

    expect(result.code).toBe(0);

    expect(
      await readFile(join(root, "sync/sync-streams.yaml"), "utf-8"),
    ).not.toContain("attachments:");
  });

  const read = (path: string) => readFile(join(root, path), "utf-8");

  const streams = async (
    blocks: Record<string, object>,
    instances: string[],
    extra: object = {},
  ) => {
    const result = await runPowerSync(
      resolveConfig(
        {
          database: { source: { snapshot: SNAPSHOT } },
          // SAFETY: the test blocks are valid block entries; the record type is only wider.
          blocks: blocks as BlocksInput,
          gen: { powersync: { instances, ...extra } },
        },
        root,
      ),
      {},
      now,
    );

    expect(result.code).toBe(0);

    return read("powersync/sync-streams.yaml");
  };

  it("takes the adopted tables' columns from the snapshot, whichever way they are named", async () => {
    await streams(
      {
        memberships: {
          schema: "public",
          tables: { memberships: "memberships" },
        },
        organizations: { tables: { organizations: "public.organizations" } },
        notifications: { tables: { preferences: null } },
        attachments: { tables: { attachments: "public.files" } },
      },
      ["memberships", "notifications"],
    );

    expect(await read("powersync/schema.ts")).toContain(
      "export const memberships = new Table({",
    );

    expect(await read("powersync/sync-streams.yaml")).toContain(
      "FROM public.memberships WHERE user_id = auth.user_id()",
    );
  });

  it("streams a child table from the snapshot with the rows of its parent subject", async () => {
    await mkdir(join(root, "supabase/schemas"), { recursive: true });
    await writeFile(join(root, "supabase/schemas/010_app.sql"), jobsFile);

    const yaml = await streams({ memberships: {} }, ["memberships"], {
      children: [
        { table: "public.tasks", parent: "job", column: "project_id" },
      ],
    });

    expect(yaml).toContain(
      "FROM public.tasks WHERE project_id IN (SELECT id FROM public.jobs WHERE organization_id IN active_orgs AND deleted_at IS NULL)",
    );
  });

  it("names a subject after its table when the tag gives no type, and skips other tags", async () => {
    await mkdir(join(root, "supabase/schemas"), { recursive: true });

    await writeFile(
      join(root, "supabase/schemas/010_app.sql"),
      `create table public.visits (id uuid primary key, organization_id uuid not null);
comment on table public.visits is '@bsb subject';
create table public.notes (id uuid primary key);
comment on table public.notes is '@bsb searchable';
create view public.visit_attachments as
  select id, tenant_id as organization_id, subject_id as visit_id from better_supabase.attachments where subject_type = 'visits';
`,
    );

    expect(await streams(BLOCKS, ["memberships", "attachments"])).toContain(
      "subject_id IN (SELECT id::text FROM public.visits WHERE organization_id IN active_orgs)",
    );
  });

  it("adds only the tables a quoted earlier publication migration lacks", async () => {
    await writeFile(
      join(
        root,
        "supabase/migrations/20260101000000_powersync_publication.sql",
      ),
      'alter publication powersync add table "better_supabase"."notification_recipients";\n',
    );

    await runPowerSync(config(["notifications"]), {}, now);

    const [, added] = await migrations();
    const sql = await read(`supabase/migrations/${added}`);

    expect(sql).toContain("notification_events");
    expect(sql).not.toContain("notification_recipients");
  });

  it("creates the migrations folder when the project has none", async () => {
    await rm(join(root, "supabase/migrations"), { recursive: true });

    expect((await runPowerSync(config(["notifications"]), {}, now)).code).toBe(
      0,
    );

    expect(await migrations()).toHaveLength(1);
  });

  it("streams files to every member when roles do not gate the read key", async () => {
    const yaml = await streams(
      { ...BLOCKS, permissions: { model: "catalog" } },
      ["memberships", "attachments"],
    );

    expect(yaml).toContain("WHERE tenant_id IN active_orgs");
    expect(yaml).not.toContain("reader_orgs");
  });

  it("runs from the command with the config of the project", async () => {
    const run = powersyncStreamsCommand as unknown as {
      run: (input: {
        args: object;
        data: unknown;
      }) => Promise<{ code: number }>;
    };

    expect(
      await run.run({
        args: { check: true },
        data: {
          cwd: root,
          config: config(["notifications"]),
          io: {},
          env: {},
          json: false,
        },
      }),
    ).toMatchObject({ code: 1 });
  });
});
