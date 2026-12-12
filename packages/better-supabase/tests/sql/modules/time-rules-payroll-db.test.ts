import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";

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

const files = renderBlocks(["payroll-export", "time-rules"], {
  modules: {
    "time-entries": { options: { overlap: "allow" } },
    "payroll-export": { options: { sources: ["time-rules"] } },
  },
}).map((file) => ({ ...file, contents: strip(file.contents) }));

describe("payroll export from time rules", () => {
  it(
    "pays the applied hour types and skips unapplied time",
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
  v_profile uuid;
  v_run jsonb;
  v_pay jsonb;
begin
  perform set_config('request.jwt.claims', '{"sub":"${ALICE}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${ALICE}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  v_profile := (better_supabase.save_time_rule_profile('${TENANT}', '{"name":"Care","timeZone":"UTC"}'::jsonb,
    '[{"name":"Sunday","hourType":"sunday","component":"SUN","multiplierBps":15000,"conditions":{"weekdays":[7]}},
      {"name":"Regular","hourType":"regular","multiplierBps":10000,"conditions":{}}]'::jsonb) ->> 'id')::uuid;
  perform better_supabase.log_time('${TENANT}', '2026-12-14 08:00+00', '2026-12-14 16:00+00', null, null, true);
  perform better_supabase.log_time('${TENANT}', '2026-12-20 10:00+00', '2026-12-20 14:00+00', null, null, true);
  v_pay := better_supabase.create_payroll_run('${TENANT}', '{"from":"2026-12-14","to":"2026-12-20"}'::jsonb);
  if jsonb_array_length(v_pay -> 'lines') <> 0 then raise exception 'no applied run, no lines: %', v_pay; end if;
  v_run := better_supabase.unravel_time('${TENANT}', v_profile, '2026-12-14', '2026-12-20', null, false);
  v_pay := better_supabase.refresh_payroll_run((v_pay ->> 'id')::uuid);
  if jsonb_array_length(v_pay -> 'lines') <> 2 then raise exception 'two hour types: %', v_pay -> 'lines'; end if;
  if not exists (select 1 from jsonb_array_elements(v_pay -> 'lines') t where t ->> 'code' = 'SUN' and t ->> 'quantity' = '4.00') then raise exception 'sunday: %', v_pay -> 'lines'; end if;
  if not exists (select 1 from jsonb_array_elements(v_pay -> 'lines') t where t ->> 'code' = 'regular' and t ->> 'quantity' = '8.00') then raise exception 'regular: %', v_pay -> 'lines'; end if;
  perform better_supabase.reverse_time_rule_run((v_run ->> 'runId')::uuid);
  v_pay := better_supabase.refresh_payroll_run((v_pay ->> 'id')::uuid);
  if jsonb_array_length(v_pay -> 'lines') <> 0 then raise exception 'a reversed run pays nothing: %', v_pay -> 'lines'; end if;
end $$;`,
        ],
      });

      expect(stack.url).not.toBe("");
    },
  );
});
