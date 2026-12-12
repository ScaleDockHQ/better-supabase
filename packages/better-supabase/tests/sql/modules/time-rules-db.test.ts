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

const files = renderBlocks(["time-rules", "public-holidays"], {
  modules: { "time-entries": { options: { overlap: "allow" } } },
}).map((file) => ({ ...file, contents: strip(file.contents) }));

const check = (body: string): string => `do $$
declare
  v_profile jsonb;
  v_id uuid;
  v_dry jsonb;
  v_run jsonb;
  v_hint text;
  v_before integer;
begin
  perform set_config('request.jwt.claims', '{"sub":"${ALICE}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${ALICE}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
${body}
end $$;`;

const WEEK = `
  v_profile := better_supabase.save_time_rule_profile('${TENANT}',
    '{"name":"Care","timeZone":"UTC","country":"DE"}'::jsonb,
    '[{"name":"Sunday","hourType":"sunday","component":"SUN","multiplierBps":15000,"conditions":{"weekdays":[7]}},
      {"name":"Evening","hourType":"evening","component":"EVE","multiplierBps":12500,"conditions":{"from":"20:00","to":"24:00"}},
      {"name":"Regular","hourType":"regular","multiplierBps":10000,"conditions":{}}]'::jsonb);
  v_id := (v_profile ->> 'id')::uuid;
  perform better_supabase.log_time('${TENANT}', '2026-12-14 08:00+00', '2026-12-14 16:00+00', null, null, true);
  perform better_supabase.log_time('${TENANT}', '2026-12-15 18:00+00', '2026-12-15 23:00+00', null, null, true);
  perform better_supabase.log_time('${TENANT}', '2026-12-20 10:00+00', '2026-12-20 14:00+00', null, null, true);
  select count(*) into v_before from better_supabase.time_entries;`;

async function run(body: string): Promise<void> {
  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      SETUP,
      ...files.filter((f) => f.kind === "schema").map((f) => f.contents),
    ],
    seed: [
      ...files.filter((f) => f.kind === "data").map((f) => f.contents),
      ALLOW,
      check(body),
    ],
  });

  expect(stack.url).not.toBe("");
}

describe("time rules on Postgres", () => {
  it("declares the tables and permissions", () => {
    const sql = files.map((file) => file.contents).join("\n");

    expect(sql).toContain("time_rule_profiles");
    expect(sql).toContain("time_rule_lines");
    expect(sql).toContain("time_rules.run");
  });

  it(
    "splits a week into hour types, applies it once and reverses it",
    { timeout: 120_000 },
    async () => {
      await run(`${WEEK}
  v_dry := better_supabase.unravel_time('${TENANT}', v_id, '2026-12-14', '2026-12-20', null, true);
  if v_dry ->> 'runId' is not null then raise exception 'a dry run saves nothing: %', v_dry; end if;
  if not exists (select 1 from jsonb_array_elements(v_dry -> 'totals') t where t ->> 'hourType' = 'regular' and (t ->> 'minutes')::integer = 600) then raise exception 'regular: %', v_dry -> 'totals'; end if;
  if not exists (select 1 from jsonb_array_elements(v_dry -> 'totals') t where t ->> 'hourType' = 'evening' and (t ->> 'minutes')::integer = 180 and t ->> 'component' = 'EVE') then raise exception 'evening: %', v_dry -> 'totals'; end if;
  if not exists (select 1 from jsonb_array_elements(v_dry -> 'totals') t where t ->> 'hourType' = 'sunday' and (t ->> 'minutes')::integer = 240 and (t ->> 'multiplierBps')::integer = 15000) then raise exception 'sunday: %', v_dry -> 'totals'; end if;
  if not exists (select 1 from jsonb_array_elements(v_dry -> 'rules') t where t ->> 'name' = 'Sunday' and (t ->> 'minutes')::integer = 240) then raise exception 'rules: %', v_dry -> 'rules'; end if;
  v_run := better_supabase.unravel_time('${TENANT}', v_id, '2026-12-14', '2026-12-20', null, false);
  if v_run ->> 'runId' is null then raise exception 'applied run: %', v_run; end if;
  if jsonb_array_length(better_supabase.time_rule_totals('${TENANT}', '2026-12-14', '2026-12-20', null)) <> 3 then raise exception 'totals: %', better_supabase.time_rule_totals('${TENANT}', '2026-12-14', '2026-12-20', null); end if;
  begin
    perform better_supabase.unravel_time('${TENANT}', v_id, '2026-12-14', '2026-12-20', null, false);
    raise exception 'expected TIME_RULES_RUN_OVERLAPS';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'TIME_RULES_RUN_OVERLAPS' then raise exception 'got %: %', v_hint, sqlerrm; end if;
  end;
  perform better_supabase.reverse_time_rule_run((v_run ->> 'runId')::uuid);
  if jsonb_array_length(better_supabase.time_rule_totals('${TENANT}', '2026-12-14', '2026-12-20', null)) <> 0 then raise exception 'a reversed run counts for nothing'; end if;
  if (select count(*) from better_supabase.time_entries) <> v_before then raise exception 'raw entries are untouched'; end if;
  if jsonb_array_length(better_supabase.list_time_rule_runs('${TENANT}')) <> 1 then raise exception 'runs'; end if;
  if better_supabase.get_time_rule_run((v_run ->> 'runId')::uuid) ->> 'status' <> 'reversed' then raise exception 'status'; end if;`);
    },
  );

  it(
    "counts weekly overtime, takes the break and skips public holidays",
    { timeout: 120_000 },
    async () => {
      await run(`
  perform better_supabase.seed_public_holidays('${TENANT}', 'DE', null);
  v_profile := better_supabase.save_time_rule_profile('${TENANT}',
    '{"name":"Shop","timeZone":"UTC","country":"DE","breakAfterMinutes":360,"breakMinutes":30}'::jsonb,
    '[{"name":"Holiday","hourType":"holiday","multiplierBps":20000,"conditions":{"publicHoliday":true}},
      {"name":"Overtime","hourType":"overtime","multiplierBps":15000,"conditions":{"weeklyAfterHours":8}},
      {"name":"Regular","hourType":"regular","multiplierBps":10000,"conditions":{}}]'::jsonb);
  v_id := (v_profile ->> 'id')::uuid;
  perform better_supabase.log_time('${TENANT}', '2026-12-14 08:00+00', '2026-12-14 18:00+00', null, null, true);
  perform better_supabase.log_time('${TENANT}', '2026-12-25 08:00+00', '2026-12-25 12:00+00', null, null, true);
  v_dry := better_supabase.unravel_time('${TENANT}', v_id, '2026-12-14', '2026-12-27', null, true);
  if not exists (select 1 from jsonb_array_elements(v_dry -> 'totals') t where t ->> 'hourType' = 'holiday') then raise exception 'holiday: %', v_dry -> 'totals'; end if;
  if not exists (select 1 from jsonb_array_elements(v_dry -> 'totals') t where t ->> 'hourType' = 'overtime') then raise exception 'overtime: %', v_dry -> 'totals'; end if;
  if not exists (select 1 from jsonb_array_elements(v_dry -> 'totals') t where t ->> 'hourType' = 'break' and (t ->> 'minutes')::integer = 30) then raise exception 'the break is its own type: %', v_dry -> 'totals'; end if;
  if jsonb_array_length(better_supabase.list_time_rule_profiles('${TENANT}')) <> 1 then raise exception 'profiles'; end if;
  if better_supabase.get_time_rule_profile(v_id) ->> 'name' <> 'Shop' then raise exception 'get'; end if;
  perform better_supabase.delete_time_rule_profile(v_id);
  if jsonb_array_length(better_supabase.list_time_rule_profiles('${TENANT}')) <> 0 then raise exception 'deleted'; end if;`);
    },
  );
});
