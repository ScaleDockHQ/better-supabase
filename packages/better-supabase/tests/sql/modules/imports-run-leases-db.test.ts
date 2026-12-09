import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

// Run leases and staging on one database: maintenance ends a run whose lease
// and heartbeat ran out as a cancel or a failure would, a chunk of a later wave
// waits without spending a queue attempt, and a run can close its staging.
// Each test runs in a transaction that is rolled back.
const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists extensions;
create or replace function extensions.gen_random_bytes(n integer) returns bytea
language sql volatile as $$ select decode(md5(random()::text), 'hex') $$;
create or replace function extensions.digest(data text, type text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
create schema if not exists realtime;
create or replace function realtime.send(payload jsonb, event text, topic text, private boolean default true)
returns void language sql as $$ select $$;
`;

const APP = `
create table public.parents (id uuid primary key default gen_random_uuid(), key text not null);
create table public.children (id uuid primary key default gen_random_uuid(), key text not null);
create function public.import_parent(run uuid, item jsonb, subject_id text) returns jsonb
language sql as $$
  insert into public.parents (key) values (item ->> 'key') returning jsonb_build_object('subjectId', id);
$$;
create function public.import_child(run uuid, item jsonb, subject_id text) returns jsonb
language sql as $$
  insert into public.children (key) values (item ->> 'key') returning jsonb_build_object('subjectId', id);
$$;`;

const imports = (chunks: Readonly<Record<string, unknown>>) => ({
  modules: {
    queue: { options: { backend: "table" } },
    imports: {
      options: {
        chunks,
        targets: {
          parent: { subjectType: "parent", write: "public.import_parent" },
          child: { subjectType: "child", write: "public.import_child" },
        },
      },
    },
  },
});

const BLOCKS = ["memberships", "permissions", "queue", "imports"];

const OPTIONS = imports({
  staleAfter: "30 minutes",
  requireClosedStaging: true,
});

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

const START = `${SERVICE}
  v_run := (better_supabase.start_import_run('${TENANT}', 'legacy',
    '{"plan": {"waves": [["parent"], ["child"]]}}'::jsonb) ->> 'id')::uuid;`;

/** Makes the run look idle since `age` ago: no lease, no heartbeat. */
const idle = (age: string): string => `
  update better_supabase.import_runs set lease_expires_at = now() - interval '1 second',
    heartbeat_at = null, started_at = null, created_at = now() - interval '${age}'
  where id = v_run;`;

/** The maintenance function of `chunks`, rendered on its own. */
const maintenanceOf = (chunks: Readonly<Record<string, unknown>>): string => {
  const sql = renderBlocks(BLOCKS, imports(chunks))
    .filter((file) => file.module === "imports" && file.kind === "schema")
    .map((file) => file.contents)
    .join("\n");

  const start = sql.indexOf("-- The imports job of maintenance()");
  const end = sql.indexOf("$$;", sql.indexOf("as $$", start)) + 3;

  return sql.slice(start, end);
};

describe("import run leases and staging", { timeout: 120_000 }, () => {
  let connection: PgliteConnection | undefined;

  /** Runs `block` in a transaction that is always rolled back. */
  const check = async (block: string): Promise<void> => {
    const driver = connection?.driver;

    if (!driver) {
      throw new Error("the database did not boot");
    }

    await driver.exec("begin");

    try {
      await driver.exec(block);
    } finally {
      await driver.exec("rollback");
    }
  };

  beforeAll(async () => {
    const lite = await getLite();

    if (!lite) {
      throw new Error("@supabase/lite is a devDependency of these tests");
    }

    connection = await lite.createPgliteConnection();
    await new lite.App({
      connection,
      auth: {
        enabled: true,
        jwt_secret: "x".repeat(32),
        publishable_key: "sb_publishable_test",
        secret_key: "sb_secret_test",
      },
    }).init();

    const files = renderBlocks(BLOCKS, OPTIONS);

    await migrateLite(connection, [
      ROLES,
      APP,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ]);

    for (const file of files.filter((each) => each.kind === "data")) {
      await connection.driver.exec(file.contents);
    }
  }, 120_000);

  afterAll(async () => {
    await connection?.close();
  });

  it("cancels a pending run that never stored a chunk, with an issue row", async () => {
    await expect(
      check(`do $$
declare
  v_run uuid;
  v_out jsonb;
begin
  ${START}
  ${idle("2 hours")}
  v_out := better_supabase.import_chunk_maintenance();
  if (v_out ->> 'canceled')::int <> 1 then
    raise exception 'expected one canceled run: %', v_out;
  end if;
  if (select status || '/' || outcome from better_supabase.import_runs where id = v_run) <> 'canceled/stale' then
    raise exception 'the run is not canceled as stale';
  end if;
  if not exists (select 1 from better_supabase.import_run_issues where run_id = v_run and code = 'IMPORT_RUN_STALE') then
    raise exception 'no IMPORT_RUN_STALE issue row';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("keeps a run alive while its lease or heartbeat is live", async () => {
    await expect(
      check(`do $$
declare
  v_run uuid;
  v_out jsonb;
begin
  ${START}
  perform better_supabase.mark_import_running(v_run);
  ${idle("2 hours")}
  -- A worker that heartbeats with a lease longer than staleAfter.
  perform better_supabase.heartbeat_import_run(v_run, 7200);
  update better_supabase.import_runs set heartbeat_at = now() - interval '1 hour' where id = v_run;
  v_out := better_supabase.import_chunk_maintenance();
  if (v_out ->> 'canceled')::int <> 0 then
    raise exception 'a run inside its lease was canceled: %', v_out;
  end if;
  -- A recent heartbeat keeps it alive once the lease is gone.
  update better_supabase.import_runs set lease_expires_at = now() - interval '1 second', heartbeat_at = now() where id = v_run;
  v_out := better_supabase.import_chunk_maintenance();
  if (v_out ->> 'canceled')::int <> 0 then
    raise exception 'a run with a live heartbeat was canceled: %', v_out;
  end if;
  if (select status from better_supabase.import_runs where id = v_run) <> 'running' then
    raise exception 'the run is not running';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("fails a stale run with onStale: 'fail' and records import.failed", async () => {
    await expect(
      check(`${maintenanceOf({ staleAfter: "30 minutes", onStale: "fail" })}
do $$
declare
  v_run uuid;
  v_out jsonb;
begin
  ${START}
  perform better_supabase.mark_import_running(v_run);
  ${idle("2 hours")}
  v_out := better_supabase.import_chunk_maintenance();
  if (v_out ->> 'failed')::int <> 1 then
    raise exception 'expected one failed run: %', v_out;
  end if;
  if (select status || '/' || outcome from better_supabase.import_runs where id = v_run) <> 'failed/stale' then
    raise exception 'the run is not failed as stale';
  end if;
  if not exists (select 1 from better_supabase.import_runs r, jsonb_array_elements(r.errors) e
      where r.id = v_run and e.value ->> 'code' = 'IMPORT_RUN_STALE') then
    raise exception 'the run has no IMPORT_RUN_STALE error';
  end if;
  if not exists (select 1 from better_supabase.import_run_issues where run_id = v_run and code = 'IMPORT_RUN_STALE') then
    raise exception 'no IMPORT_RUN_STALE issue row';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("waits for an open wave without spending a queue attempt", async () => {
    await expect(
      check(`do $$
declare
  v_run uuid;
  v_out jsonb;
begin
  ${START}
  perform better_supabase.mark_import_running(v_run);
  perform better_supabase.store_import_chunk(v_run, 'parent', 0, '[{"key": "p", "data": {}}]'::jsonb);
  perform better_supabase.store_import_chunk(v_run, 'child', 0, '[{"key": "c", "data": {}}]'::jsonb);
  v_out := better_supabase.process_import_chunk(v_run, 'child', 0);
  if (v_out ->> 'waiting')::boolean is not true then
    raise exception 'expected the child chunk to wait: %', v_out;
  end if;
  if (select status from better_supabase.import_chunks where run_id = v_run and entity = 'child') <> 'pending' then
    raise exception 'the waiting chunk is not pending';
  end if;
  if not exists (select 1 from better_supabase.job_messages
      where queue = 'imports' and message -> 'payload' ->> 'entity' = 'child' and visible_at > now()) then
    raise exception 'no delayed job for the waiting chunk';
  end if;
  v_out := better_supabase.process_import_chunk(v_run, 'parent', 0);
  v_out := better_supabase.process_import_chunk(v_run, 'child', 0);
  if (v_out ->> 'inserted')::int <> 1 then
    raise exception 'the child chunk was not written once its wave opened: %', v_out;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("skips a chunk of a run that is no longer running", async () => {
    await expect(
      check(`do $$
declare
  v_run uuid;
  v_out jsonb;
begin
  ${START}
  perform better_supabase.mark_import_running(v_run);
  perform better_supabase.store_import_chunk(v_run, 'parent', 0, '[{"key": "p", "data": {}}]'::jsonb);
  perform better_supabase.cancel_import_run(v_run);
  v_out := better_supabase.process_import_chunk(v_run, 'parent', 0);
  if (v_out ->> 'skipped')::boolean is not true then
    raise exception 'expected a skip: %', v_out;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("closes staging: no new chunks, and finish requires it", async () => {
    await expect(
      check(`do $$
declare
  v_run uuid;
  v_hint text;
begin
  ${START}
  perform better_supabase.mark_import_running(v_run);
  perform better_supabase.store_import_chunk(v_run, 'parent', 0, '[{"key": "p", "data": {}}]'::jsonb);
  perform better_supabase.process_import_chunk(v_run, 'parent', 0);
  begin
    perform better_supabase.finish_import_run(v_run);
    raise exception 'finish ran with staging open';
  exception when others then
    if sqlerrm = 'finish ran with staging open' then
      raise;
    end if;
    get stacked diagnostics v_hint = pg_exception_hint;
  end;
  if v_hint is distinct from 'IMPORT_STAGING_OPEN' then
    raise exception 'expected IMPORT_STAGING_OPEN, got %', v_hint;
  end if;
  perform better_supabase.close_import_staging(v_run);
  if (better_supabase.import_chunk_progress(v_run) ->> 'stagingClosed')::boolean is not true then
    raise exception 'progress does not report closed staging';
  end if;
  begin
    perform better_supabase.store_import_chunk(v_run, 'child', 0, '[{"key": "c", "data": {}}]'::jsonb);
    raise exception 'a chunk was stored after staging closed';
  exception when others then
    if sqlerrm = 'a chunk was stored after staging closed' then
      raise;
    end if;
  end;
  perform better_supabase.finish_import_run(v_run);
  if (select status from better_supabase.import_runs where id = v_run) <> 'completed' then
    raise exception 'the run did not finish';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
