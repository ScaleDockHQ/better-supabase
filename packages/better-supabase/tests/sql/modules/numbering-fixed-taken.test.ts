import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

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
create or replace function extensions.digest(data text, type text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const BOOT = { timeout: 90_000 };

// An app's own task target, registered under `imports.options.targets`.
const TARGET = `
create function public.import_task(run uuid, item jsonb, subject_id text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform better_supabase.set_fixed_number('task', item -> 'data' ->> 'number', 'next_free');
  return jsonb_build_object('subjectId', better_supabase.create_task((item ->> 'tenant')::uuid,
    jsonb_build_object('title', item -> 'data' ->> 'title'), null) ->> 'id');
end;
$$;`;

async function run(check: string): Promise<void> {
  const files = renderBlocks(["tasks", "numbering", "imports"], {
    modules: {
      queue: { options: { backend: "table" } },
      imports: {
        options: {
          targets: {
            task: { subjectType: "task", write: "public.import_task" },
          },
        },
      },
    },
  });

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      ROLES,
      TARGET,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ],
    seed: [
      ...files
        .filter((file) => file.kind === "data")
        .map((file) => file.contents),
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

const START = `${SERVICE}
  v_run := (better_supabase.start_import_run('${TENANT}', 'legacy', '{}'::jsonb) ->> 'id')::uuid;
  perform better_supabase.mark_import_running(v_run);
  perform better_supabase.begin_import_session(v_run);
  perform better_supabase.set_fixed_number('task', 'TASK-7');
  perform better_supabase.create_task('${TENANT}', '{"title": "First"}'::jsonb, null);`;

describe("a fixed number that is already taken", BOOT, () => {
  it("fails by default", async () => {
    await expect(
      run(`do $$
declare
  v_run uuid;
begin
  ${START}
  perform better_supabase.set_fixed_number('task', 'TASK-7');
  begin
    perform better_supabase.create_task('${TENANT}', '{"title": "Second"}'::jsonb, null);
    raise exception 'a taken fixed number was accepted';
  exception when unique_violation then
    null;
  end;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("takes the next free number with next_free and reports it", async () => {
    await expect(
      run(`do $$
declare
  v_run uuid;
  v_task jsonb;
begin
  ${START}
  perform better_supabase.set_fixed_number('task', 'TASK-7', 'next_free');
  v_task := better_supabase.create_task('${TENANT}', '{"title": "Second"}'::jsonb, null);
  if (v_task ->> 'number')::bigint <> 8 then
    raise exception 'expected the next free number 8, got %', v_task ->> 'number';
  end if;
  if current_setting('better_supabase.number_reassigned', true) <> 'TASK-7' then
    raise exception 'the reassigned number is not reported: %', current_setting('better_supabase.number_reassigned', true);
  end if;
  perform better_supabase.set_fixed_number('task', 'TASK-20', 'next_free');
  v_task := better_supabase.create_task('${TENANT}', '{"title": "Third"}'::jsonb, null);
  if (v_task ->> 'number')::bigint <> 20 then
    raise exception 'a free fixed number was not kept: %', v_task ->> 'number';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("reports the reassigned number as an item warning of the batch", async () => {
    await expect(
      run(`do $$
declare
  v_run uuid;
  v_out jsonb;
begin
  ${SERVICE}
  v_run := (better_supabase.start_import_run('${TENANT}', 'legacy', '{}'::jsonb) ->> 'id')::uuid;
  perform better_supabase.mark_import_running(v_run);
  v_out := better_supabase.import_upsert_batch(v_run, 'task', '[
    {"key": "a", "data": {"number": "TASK-7", "title": "First"}},
    {"key": "b", "data": {"number": "TASK-7", "title": "Second"}}
  ]'::jsonb);
  if (v_out ->> 'inserted')::int <> 2 or jsonb_array_length(v_out -> 'errors') <> 0 then
    raise exception 'unexpected outcome %', v_out;
  end if;
  if not exists (select 1 from jsonb_array_elements(v_out -> 'warnings') w
    where w.value ->> 'code' = 'IMPORT_NUMBER_REASSIGNED' and w.value ->> 'key' = 'b') then
    raise exception 'no IMPORT_NUMBER_REASSIGNED warning for b: %', v_out;
  end if;
  if (select count(*) from jsonb_array_elements(v_out -> 'warnings') w where w.value ->> 'code' = 'IMPORT_NUMBER_REASSIGNED') <> 1 then
    raise exception 'the warning leaked to another item: %', v_out;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
