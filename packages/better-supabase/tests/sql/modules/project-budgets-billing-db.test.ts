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

const files = renderBlocks(["project-budgets", "billable-time"], {
  modules: { "time-entries": { options: { overlap: "allow" } } },
}).map((file) => ({ ...file, contents: strip(file.contents) }));

const check = (body: string): string => `do $$
declare
  v_project uuid;
  v_budget jsonb;
  v_method jsonb;
  v_change jsonb;
  v_card jsonb;
  v_hint text;
begin
  perform set_config('request.jwt.claims', '{"sub":"${ALICE}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${ALICE}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
${body}
end $$;`;

describe("billing methods and change orders on Postgres", () => {
  it(
    "stores a billing method with phases and walks a change order to approval",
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
          check(`
  v_project := (better_supabase.upsert_project('${TENANT}', null, jsonb_build_object('key', 'BETA', 'name', 'Beta')) ->> 'id')::uuid;
  perform better_supabase.save_project_budget('${TENANT}', v_project, jsonb_build_object('currency', 'EUR', 'hoursBudget', 10, 'amountBudget', '100000'));
  v_method := better_supabase.save_project_billing_method('${TENANT}', v_project, jsonb_build_object('method', 'per_phase'),
    jsonb_build_array(jsonb_build_object('label', 'Design', 'amount', '40000'), jsonb_build_object('label', 'Build', 'amount', '60000')));
  if jsonb_array_length(v_method -> 'phases') <> 2 then raise exception 'phases: %', v_method; end if;
  begin
    perform better_supabase.update_project_phase((v_method -> 'phases' -> 0 ->> 'id')::uuid, jsonb_build_object('billed', true));
    raise exception 'expected PROJECT_PHASE_INVALID';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'PROJECT_PHASE_INVALID' then raise exception 'got %: %', v_hint, sqlerrm; end if;
  end;
  perform better_supabase.update_project_phase((v_method -> 'phases' -> 0 ->> 'id')::uuid, jsonb_build_object('complete', true));
  if better_supabase.get_project_billing_method(v_project) -> 'phases' -> 0 ->> 'completedAt' is null then raise exception 'complete'; end if;
  begin
    perform better_supabase.save_project_billing_method('${TENANT}', v_project, jsonb_build_object('method', 'subscription'));
    raise exception 'expected PROJECT_BILLING_INVALID';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'PROJECT_BILLING_INVALID' then raise exception 'got %: %', v_hint, sqlerrm; end if;
  end;
  v_card := better_supabase.create_hours_card('${TENANT}', jsonb_build_object('hours', 10));
  v_method := better_supabase.save_project_billing_method('${TENANT}', v_project, jsonb_build_object('method', 'hours_card', 'hoursCardId', v_card ->> 'id'));
  if v_method ->> 'hoursCardId' <> v_card ->> 'id' then raise exception 'card: %', v_method; end if;

  v_change := better_supabase.create_change_order('${TENANT}', v_project, jsonb_build_object('title', 'Extra page', 'kind', 'addition', 'hours', 4, 'amount', '30000'));
  if v_change ->> 'number' <> '1' or v_change ->> 'status' <> 'draft' then raise exception 'create: %', v_change; end if;
  begin
    perform better_supabase.decide_change_order((v_change ->> 'id')::uuid, 'approve');
    raise exception 'expected BUDGET_CHANGE_ORDER_STATE';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'BUDGET_CHANGE_ORDER_STATE' then raise exception 'got %: %', v_hint, sqlerrm; end if;
  end;
  perform better_supabase.decide_change_order((v_change ->> 'id')::uuid, 'submit');
  v_change := better_supabase.decide_change_order((v_change ->> 'id')::uuid, 'approve', 'agreed');
  if v_change ->> 'status' <> 'approved' or v_change ->> 'decisionNote' <> 'agreed' then raise exception 'approve: %', v_change; end if;
  v_change := better_supabase.create_change_order('${TENANT}', v_project, jsonb_build_object('title', 'Drop footer', 'kind', 'reduction', 'amount', '5000'));
  if v_change ->> 'number' <> '2' then raise exception 'number: %', v_change; end if;
  v_change := better_supabase.decide_change_order((v_change ->> 'id')::uuid, 'withdraw');
  if jsonb_array_length(better_supabase.list_change_orders(v_project)) <> 2 then raise exception 'list'; end if;
  if jsonb_array_length(better_supabase.list_change_orders(v_project, 'approved')) <> 1 then raise exception 'filter'; end if;
  begin
    perform better_supabase.create_change_order('${TENANT}', v_project, jsonb_build_object('title', 'Nothing', 'kind', 'addition'));
    raise exception 'expected BUDGET_CHANGE_ORDER_INVALID';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'BUDGET_CHANGE_ORDER_INVALID' then raise exception 'got %: %', v_hint, sqlerrm; end if;
  end;`),
        ],
      });

      expect(stack.url).not.toBe("");
    },
  );
});
