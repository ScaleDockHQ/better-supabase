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

const files = renderBlocks(["project-budgets"], {
  modules: { "time-entries": { options: { overlap: "allow" } } },
}).map((file) => ({ ...file, contents: strip(file.contents) }));

const check = (body: string): string => `do $$
declare
  v_project uuid;
  v_task uuid;
  v_budget jsonb;
  v_figures jsonb;
  v_hint text;
begin
  perform set_config('request.jwt.claims', '{"sub":"${ALICE}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${ALICE}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
${body}
end $$;`;

describe("project budgets on Postgres", () => {
  it("declares the tables, functions and permissions", () => {
    const sql = files.map((file) => file.contents).join("\n");

    expect(sql).toContain("project_budgets");
    expect(sql).toContain("project_budget_lines");
    expect(sql).toContain("check_project_budget");
    expect(sql).toContain("project_budgets.manage");
  });

  it(
    "measures hours and cost against a budget and stops at the limit",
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
  v_project := (better_supabase.upsert_project('${TENANT}', null, jsonb_build_object('key', 'ALPHA', 'name', 'Alpha')) ->> 'id')::uuid;
  v_task := (better_supabase.create_task('${TENANT}', jsonb_build_object('title', 'Build', 'projectId', v_project), '{}'::uuid[]) ->> 'id')::uuid;
  perform better_supabase.set_time_rate('${TENANT}', 10000, 'EUR', null, null, null, current_date - 1, 6000);
  perform better_supabase.log_time('${TENANT}', now() - interval '3 hours', now() - interval '1 hour', 'task', v_task::text, true, null, null, 'build');
  perform better_supabase.log_time('${TENANT}', now() - interval '1 hour', now(), 'project', v_project::text, true, null, null, 'plan');
  v_budget := better_supabase.save_project_budget('${TENANT}', v_project,
    jsonb_build_object('name', 'Alpha', 'currency', 'EUR', 'hoursBudget', 4, 'amountBudget', '20000', 'warnBps', 7000, 'stopBps', 10000, 'mode', 'stop'),
    jsonb_build_array(jsonb_build_object('kind', 'task', 'label', 'Build', 'taskId', v_task, 'hours', 3, 'amount', '15000'),
      jsonb_build_object('kind', 'role', 'label', 'Alice', 'userId', '${ALICE}', 'hours', 1)));
  if jsonb_array_length(v_budget -> 'lines') <> 2 then raise exception 'lines: %', v_budget; end if;
  if jsonb_array_length(better_supabase.list_project_budgets('${TENANT}')) <> 1 then raise exception 'list'; end if;
  if better_supabase.get_project_budget(v_project) ->> 'name' <> 'Alpha' then raise exception 'get'; end if;
  v_figures := better_supabase.project_profitability(v_project);
  if (v_figures ->> 'hours')::numeric <> 3 then raise exception 'hours: %', v_figures; end if;
  if v_figures ->> 'costUsed' <> '18000' then raise exception 'cost: %', v_figures; end if;
  if v_figures ->> 'status' <> 'warn' then raise exception 'status: %', v_figures; end if;
  begin
    perform better_supabase.check_project_budget(v_project, 2, 0);
    raise exception 'expected PROJECT_BUDGET_STOPPED';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'PROJECT_BUDGET_STOPPED' then raise exception 'got %: %', v_hint, sqlerrm; end if;
  end;
  if better_supabase.check_project_budget(v_project, 0, 0) ->> 'status' <> 'warn' then raise exception 'check'; end if;
  if jsonb_typeof(better_supabase.project_unbilled_ageing(v_project)) is null then raise exception 'ageing'; end if;
  if jsonb_typeof(better_supabase.project_billing_preview(v_project)) is null then raise exception 'preview'; end if;
  perform better_supabase.delete_project_budget(v_project);
  begin
    perform better_supabase.get_project_budget(v_project);
    raise exception 'expected PROJECT_BUDGET_NOT_FOUND';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'PROJECT_BUDGET_NOT_FOUND' then raise exception 'got %: %', v_hint, sqlerrm; end if;
  end;`),
        ],
      });

      expect(stack.url).not.toBe("");
    },
  );
});
