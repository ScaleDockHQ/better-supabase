import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

// Pull state per connection on one database: a caller-chosen key is part of a
// pull's identity, complete and advance record a run, a pull can be deleted,
// and failures, recoveries and removals are audited. Each test runs in a
// transaction that is rolled back.
const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";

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

const OPTIONS = {
  modules: {
    queue: { options: { backend: "table" } },
    imports: { options: { pulls: "cursor" } },
  },
};

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

/** The hint `call` (a statement) raises, or 'none'. */
const HINT = `
create or replace function pg_temp.hint_of(call text) returns text language plpgsql as $$
declare
  v_hint text;
begin
  execute call;
  return 'none';
exception when others then
  get stacked diagnostics v_hint = pg_exception_hint;
  return coalesce(v_hint, sqlerrm);
end;
$$;`;

describe("import pulls per connection", { timeout: 120_000 }, () => {
  let connection: PgliteConnection | undefined;

  /** Runs `block` in a transaction that is always rolled back. */
  const check = async (block: string): Promise<void> => {
    const driver = connection?.driver;

    if (!driver) {
      throw new Error("the database did not boot");
    }

    await driver.exec("begin");

    try {
      await driver.exec(`${HINT}\n${block}`);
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

    const files = renderBlocks(["audit", "imports"], OPTIONS);

    await migrateLite(connection, [
      ROLES,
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

  it("claims the pull of each connection on its own", async () => {
    await expect(
      check(`do $$
declare
  v_plain jsonb;
  v_keyed jsonb;
  v_due jsonb;
begin
  ${SERVICE}
  v_plain := better_supabase.claim_import_pull('${TENANT}', 'shop', 300);
  v_keyed := better_supabase.claim_import_pull('${TENANT}', 'shop', 300, 'account-2');
  if v_plain is null or v_keyed is null then
    raise exception 'both connections should be claimed at once: % %', v_plain, v_keyed;
  end if;
  perform better_supabase.advance_import_pull('${TENANT}', 'shop', (v_plain ->> 'claim')::uuid, '{"page": 1}'::jsonb);
  perform better_supabase.advance_import_pull('${TENANT}', 'shop', (v_keyed ->> 'claim')::uuid, '{"page": 9}'::jsonb, null, 'account-2');
  perform better_supabase.complete_import_pull('${TENANT}', 'shop', (v_plain ->> 'claim')::uuid, null, now() - interval '1 minute');
  perform better_supabase.complete_import_pull('${TENANT}', 'shop', (v_keyed ->> 'claim')::uuid, null, now() - interval '1 minute', 'account-2');
  if (select jsonb_object_agg(connection_key, cursor) from better_supabase.import_pulls) <> '{"": {"page": 1}, "account-2": {"page": 9}}'::jsonb then
    raise exception 'each connection keeps its own cursor: %', (select jsonb_object_agg(connection_key, cursor) from better_supabase.import_pulls);
  end if;
  v_due := better_supabase.due_import_pulls(10);
  if (select jsonb_agg(d.value ->> 'key' order by d.value ->> 'key') from jsonb_array_elements(v_due) d) <> '["", "account-2"]'::jsonb then
    raise exception 'due_import_pulls names each connection: %', v_due;
  end if;
  -- One claim does not hold the other connection.
  v_keyed := better_supabase.claim_import_pull('${TENANT}', 'shop', 300, 'account-2');
  if pg_temp.hint_of(format('select better_supabase.complete_import_pull(%L, %L, %L::uuid)', '${TENANT}', 'shop', v_keyed ->> 'claim')) <> 'IMPORT_PULL_NOT_HELD' then
    raise exception 'a claim of one connection completed another';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("leaves exactly one function for each old argument list", async () => {
    await expect(
      check(`do $$
begin
  ${SERVICE}
  if (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'better_supabase' and p.proname in
        ('claim_import_pull', 'advance_import_pull', 'complete_import_pull', 'fail_import_pull', 'due_import_pulls', 'delete_import_pull')) <> 6 then
    raise exception 'an old pull signature was left behind';
  end if;
  -- The old argument lists resolve to one function each.
  perform better_supabase.claim_import_pull('${TENANT}', 'shop');
  perform better_supabase.claim_import_pull('${TENANT}', 'shop2', 60);
  if pg_temp.hint_of(format('select better_supabase.advance_import_pull(%L, %L, %L::uuid, %L::jsonb)', '${TENANT}', 'shop', gen_random_uuid(), '{}')) <> 'IMPORT_PULL_NOT_HELD'
    or pg_temp.hint_of(format('select better_supabase.advance_import_pull(%L, %L, %L::uuid, %L::jsonb, null)', '${TENANT}', 'shop', gen_random_uuid(), '{}')) <> 'IMPORT_PULL_NOT_HELD'
    or pg_temp.hint_of(format('select better_supabase.complete_import_pull(%L, %L, %L::uuid)', '${TENANT}', 'shop', gen_random_uuid())) <> 'IMPORT_PULL_NOT_HELD'
    or pg_temp.hint_of(format('select better_supabase.complete_import_pull(%L, %L, %L::uuid, null, null)', '${TENANT}', 'shop', gen_random_uuid())) <> 'IMPORT_PULL_NOT_HELD'
    or pg_temp.hint_of(format('select better_supabase.fail_import_pull(%L, %L, %L::uuid, %L)', '${TENANT}', 'shop', gen_random_uuid(), 'x')) <> 'IMPORT_PULL_NOT_HELD'
    or pg_temp.hint_of(format('select better_supabase.fail_import_pull(%L, %L, %L::uuid, %L, null)', '${TENANT}', 'shop', gen_random_uuid(), 'x')) <> 'IMPORT_PULL_NOT_HELD' then
    raise exception 'a call with an old argument list does not resolve to one function';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("records a run on complete and advance, of this tenant and source only", async () => {
    await expect(
      check(`do $$
declare
  v_claim uuid;
  v_run uuid;
  v_foreign uuid;
  v_other_source uuid;
begin
  ${SERVICE}
  v_run := (better_supabase.start_import_run('${TENANT}', 'shop', '{}'::jsonb) ->> 'id')::uuid;
  v_foreign := (better_supabase.start_import_run('${OTHER}', 'shop', '{}'::jsonb) ->> 'id')::uuid;
  v_other_source := (better_supabase.start_import_run('${TENANT}', 'crm', '{}'::jsonb) ->> 'id')::uuid;
  v_claim := (better_supabase.claim_import_pull('${TENANT}', 'shop', 300, 'a') ->> 'claim')::uuid;
  if pg_temp.hint_of(format('select better_supabase.complete_import_pull(%L, %L, %L::uuid, null, null, %L, %L::uuid)', '${TENANT}', 'shop', v_claim, 'a', v_foreign)) <> 'IMPORT_NOT_FOUND' then
    raise exception 'another tenant''s run was accepted';
  end if;
  if pg_temp.hint_of(format('select better_supabase.complete_import_pull(%L, %L, %L::uuid, null, null, %L, %L::uuid)', '${TENANT}', 'shop', v_claim, 'a', gen_random_uuid())) <> 'IMPORT_NOT_FOUND' then
    raise exception 'a missing run answers unlike another tenant''s';
  end if;
  if pg_temp.hint_of(format('select better_supabase.advance_import_pull(%L, %L, %L::uuid, %L::jsonb, null, %L, %L::uuid)', '${TENANT}', 'shop', v_claim, '{}', 'a', v_other_source)) <> 'IMPORT_PULL_SOURCE_MISMATCH' then
    raise exception 'a run of another source was accepted';
  end if;
  perform better_supabase.advance_import_pull('${TENANT}', 'shop', v_claim, '{}'::jsonb, null, 'a', v_run);
  if (select run_id from better_supabase.import_pulls where connection_key = 'a') is distinct from v_run then
    raise exception 'advance did not record the run';
  end if;
  update better_supabase.import_pulls set run_id = null where connection_key = 'a';
  perform better_supabase.complete_import_pull('${TENANT}', 'shop', v_claim, null, null, 'a', v_run);
  if (select run_id from better_supabase.import_pulls where connection_key = 'a') is distinct from v_run then
    raise exception 'complete did not record the run';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("deletes a connection's pull, even under a held claim", async () => {
    await expect(
      check(`do $$
declare
  v_claim uuid;
begin
  ${SERVICE}
  v_claim := (better_supabase.claim_import_pull('${TENANT}', 'shop', 300, 'gone') ->> 'claim')::uuid;
  perform better_supabase.claim_import_pull('${TENANT}', 'shop', 300, 'kept');
  if not better_supabase.delete_import_pull('${TENANT}', 'shop', 'gone') then
    raise exception 'the pull was not deleted';
  end if;
  if better_supabase.delete_import_pull('${OTHER}', 'shop', 'kept') then
    raise exception 'another tenant deleted the pull';
  end if;
  if (select array_agg(connection_key) from better_supabase.import_pulls) <> array['kept'] then
    raise exception 'the wrong pull went away';
  end if;
  if pg_temp.hint_of(format('select better_supabase.advance_import_pull(%L, %L, %L::uuid, %L::jsonb, null, %L)', '${TENANT}', 'shop', v_claim, '{}', 'gone')) <> 'IMPORT_PULL_NOT_HELD' then
    raise exception 'the deleted pull''s claim still holds';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("keeps 2000 characters of an error and audits failure, recovery and removal", async () => {
    await expect(
      check(`do $$
declare
  v_claim uuid;
begin
  ${SERVICE}
  v_claim := (better_supabase.claim_import_pull('${TENANT}', 'shop', 300, 'a') ->> 'claim')::uuid;
  perform better_supabase.advance_import_pull('${TENANT}', 'shop', v_claim, '{"page": 2}'::jsonb, null, 'a');
  perform better_supabase.fail_import_pull('${TENANT}', 'shop', v_claim, repeat('x', 3000), null, 'a');
  if (select length(last_error) from better_supabase.import_pulls where connection_key = 'a') <> 2000 then
    raise exception 'last_error keeps 2000 characters';
  end if;
  v_claim := (better_supabase.claim_import_pull('${TENANT}', 'shop', 300, 'a') ->> 'claim')::uuid;
  perform better_supabase.complete_import_pull('${TENANT}', 'shop', v_claim, null, null, 'a');
  v_claim := (better_supabase.claim_import_pull('${TENANT}', 'shop', 300, 'a') ->> 'claim')::uuid;
  perform better_supabase.complete_import_pull('${TENANT}', 'shop', v_claim, null, null, 'a');
  perform better_supabase.delete_import_pull('${TENANT}', 'shop', 'a');
  if (select array_agg(event_type order by id) from better_supabase.audit_events where target_type = 'import_pull')
      is distinct from array['import_pull.failed', 'import_pull.recovered', 'import_pull.deleted'] then
    raise exception 'expected one entry per failure, recovery and removal: %',
      (select array_agg(event_type order by id) from better_supabase.audit_events where target_type = 'import_pull');
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
