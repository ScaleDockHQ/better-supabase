import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const LEAVE_TYPE = "33333333-3333-4333-8333-333333333333";

const SETUP = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into auth.users (id) values ('${ALICE}') on conflict do nothing;
insert into better_supabase.memberships (organization_id, user_id, role)
  values ('${TENANT}', '${ALICE}', 'member') on conflict do nothing;
insert into better_supabase.leave_types (id, tenant_id, key, name, unit, paid)
  values ('${LEAVE_TYPE}', '${TENANT}', 'vacation', 'Vacation', 'days', true);
`;

const strip = (sql: string): string =>
  sql
    .replaceAll(
      /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
      "",
    )
    .replaceAll(
      /,\s*constraint \S+ exclude using gist \([^;]*?\)\s*where \([^)]*\)/gu,
      "",
    )
    .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, "");

const files = renderBlocks(["payroll-export", "time-entries", "leave"], {
  modules: { "time-entries": { options: { overlap: "allow" } } },
}).map((file) => ({ ...file, contents: strip(file.contents) }));

describe("payroll input check", () => {
  it(
    "lists running time, unapproved weeks and pending leave per person",
    { timeout: 120_000 },
    async () => {
      await using stack = await liteStack({
        driver: "pglite",
        migrations: [
          SETUP,
          ...files.filter((f) => f.kind === "schema").map((f) => f.contents),
        ],
        seed: [
          ...files.filter((f) => f.kind === "data").map((f) => f.contents),
          ALLOW,
          `do $$
declare
  v_pay jsonb;
  v_open jsonb;
  v_failed boolean := false;
begin
  perform set_config('request.jwt.claims', '{"sub":"${ALICE}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${ALICE}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform better_supabase.log_time('${TENANT}', '2026-12-14 08:00+00', '2026-12-14 16:00+00', null, null, true);
  perform better_supabase.log_time('${TENANT}', '2026-12-15 08:00+00', '2026-12-15 12:00+00', null, null, true);
  insert into better_supabase.leave_requests (tenant_id, user_id, type_id, starts_on, ends_on, amount)
    values ('${TENANT}', '${ALICE}', '${LEAVE_TYPE}', '2026-12-17', '2026-12-18', 2);
  v_pay := better_supabase.create_payroll_run('${TENANT}', '{"from":"2026-12-14","to":"2026-12-20"}'::jsonb);
  v_open := better_supabase.check_payroll_run_input((v_pay ->> 'id')::uuid);
  if jsonb_array_length(v_open) <> 2 then
    raise exception 'unapproved time and pending leave: %', v_open;
  end if;
  if not exists (select 1 from jsonb_array_elements(v_open) o
      where o ->> 'source' = 'unapproved_time' and (o ->> 'count')::integer = 2 and o ->> 'userId' = '${ALICE}') then
    raise exception 'two unapproved entries: %', v_open;
  end if;
  if not exists (select 1 from jsonb_array_elements(v_open) o
      where o ->> 'source' = 'pending_leave' and (o ->> 'count')::integer = 1) then
    raise exception 'one pending request: %', v_open;
  end if;
  update better_supabase.leave_requests set approved_at = now() where type_id = '${LEAVE_TYPE}';
  v_open := better_supabase.check_payroll_run_input((v_pay ->> 'id')::uuid);
  if exists (select 1 from jsonb_array_elements(v_open) o where o ->> 'source' = 'pending_leave') then
    raise exception 'approved leave is no longer open: %', v_open;
  end if;
  begin
    perform better_supabase.check_payroll_run_input('44444444-4444-4444-8444-444444444444');
  exception when others then
    v_failed := sqlerrm like '%no such payroll run%';
  end;
  if not v_failed then
    raise exception 'an unknown run is refused';
  end if;
end $$;`,
        ],
      });

      expect(stack.url).not.toBe("");
    },
  );
});
