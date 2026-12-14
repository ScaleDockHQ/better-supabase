import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const CUSTOMER = "44444444-4444-4444-8444-444444444444";

const SETUP = `create table public.customers (id uuid primary key, organization_id uuid not null);
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into public.customers values ('${CUSTOMER}', '${TENANT}');
insert into auth.users (id) values ('${ALICE}') on conflict do nothing;
insert into better_supabase.memberships (organization_id, user_id, role)
  values ('${TENANT}', '${ALICE}', 'member') on conflict do nothing;
insert into better_supabase.time_entries (id, tenant_id, user_id, started_at, ended_at, billable, rate, rate_currency, subject_type, subject_id) values
  ('a0000000-0000-4000-8000-000000000001', '${TENANT}', '${ALICE}', '2027-03-01 09:00+00', '2027-03-01 11:00+00', true, 10000, 'EUR', 'customer', '${CUSTOMER}'),
  ('a0000000-0000-4000-8000-000000000002', '${TENANT}', '${ALICE}', '2027-03-02 09:00+00', '2027-03-02 12:00+00', true, 10000, 'EUR', 'customer', '${CUSTOMER}'),
  ('a0000000-0000-4000-8000-000000000003', '${TENANT}', '${ALICE}', '2027-03-03 09:00+00', '2027-03-03 10:00+00', true, 10000, 'EUR', 'customer', '${CUSTOMER}');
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

const files = renderBlocks(["billable-time", "tasks"], {
  modules: { "time-entries": { options: { overlap: "allow" } } },
  subjects: {
    customer: { table: "public.customers", idType: "uuid" },
    task: {
      table: "better_supabase.tasks",
      idType: "uuid",
      tenant: "tenant_id",
    },
  },
}).map((file) => ({ ...file, contents: strip(file.contents) }));

const check = (body: string): string => `do $$
declare
  v_card jsonb;
  v_cards jsonb;
  v_appr jsonb;
  v_unbilled jsonb;
  v_hint text;
begin
  perform set_config('request.jwt.claims', '{"sub":"${ALICE}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${ALICE}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
${body}
end $$;`;

const E1 = "a0000000-0000-4000-8000-000000000001";
const E2 = "a0000000-0000-4000-8000-000000000002";
const E3 = "a0000000-0000-4000-8000-000000000003";

describe("hours cards and customer approval of hours", () => {
  it("declares the tables and functions", () => {
    const sql = files.map((file) => file.contents).join("\n");

    expect(sql).toContain("hours_cards");
    expect(sql).toContain("hours_card_debits");
    expect(sql).toContain("hours_approvals");
    expect(sql).toContain("decide_hours_approval");
  });

  it(
    "debits a card per entry and refuses an overdraw",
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
  v_card := better_supabase.create_hours_card('${TENANT}', jsonb_build_object('hours', 4, 'subjectType', 'customer', 'subjectId', '${CUSTOMER}'));
  if v_card ->> 'balanceSeconds' <> '14400' then raise exception 'new card: %', v_card; end if;
  v_card := better_supabase.debit_hours_card((v_card ->> 'id')::uuid, jsonb_build_array('${E1}'));
  if v_card ->> 'balanceSeconds' <> '7200' or v_card ->> 'usedSeconds' <> '7200' then raise exception 'after debit: %', v_card; end if;
  begin
    perform better_supabase.debit_hours_card((v_card ->> 'id')::uuid, jsonb_build_array('${E2}'));
    raise exception 'expected TIME_HOURS_CARD_EXHAUSTED';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'TIME_HOURS_CARD_EXHAUSTED' then raise exception 'got %: %', v_hint, sqlerrm; end if;
  end;
  begin
    perform better_supabase.debit_hours_card((v_card ->> 'id')::uuid, jsonb_build_array('${E1}'));
    raise exception 'expected TIME_HOURS_CARD_ENTRY_STATE';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'TIME_HOURS_CARD_ENTRY_STATE' then raise exception 'got %: %', v_hint, sqlerrm; end if;
  end;
  v_cards := better_supabase.credit_hours_card('${TENANT}', jsonb_build_array('${E1}'));
  if v_cards -> 0 ->> 'balanceSeconds' <> '14400' then raise exception 'after credit: %', v_cards; end if;
  perform better_supabase.close_hours_card((v_card ->> 'id')::uuid);
  if jsonb_array_length(better_supabase.list_hours_cards('${TENANT}', null, null, true)) <> 0 then raise exception 'closed card still open'; end if;`),
        ],
      });

      expect(stack.url).not.toBe("");
    },
  );

  it(
    "holds hours back until the customer approves them",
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
  v_appr := better_supabase.request_hours_approval('${TENANT}', jsonb_build_object('entryIds', jsonb_build_array('${E1}', '${E2}'), 'subjectType', 'customer', 'subjectId', '${CUSTOMER}'));
  if v_appr ->> 'status' <> 'pending' or v_appr ->> 'seconds' <> '18000' then raise exception 'request: %', v_appr; end if;
  v_unbilled := better_supabase.unbilled_time('${TENANT}', '{}'::jsonb, 'entry');
  if jsonb_array_length(v_unbilled -> 'lines') <> 1 then raise exception 'pending hours are held back: %', v_unbilled; end if;
  v_unbilled := better_supabase.unbilled_time('${TENANT}', jsonb_build_object('requireApproval', true), 'entry');
  if jsonb_array_length(v_unbilled -> 'lines') <> 0 then raise exception 'unapproved hours need approval: %', v_unbilled; end if;
  v_appr := better_supabase.decide_hours_approval((v_appr ->> 'id')::uuid, 'approved', 'fine');
  if v_appr ->> 'status' <> 'approved' then raise exception 'decide: %', v_appr; end if;
  v_unbilled := better_supabase.unbilled_time('${TENANT}', jsonb_build_object('requireApproval', true), 'entry');
  if jsonb_array_length(v_unbilled -> 'lines') <> 2 then raise exception 'approved hours are billable: %', v_unbilled; end if;
  begin
    perform better_supabase.decide_hours_approval((v_appr ->> 'id')::uuid, 'rejected');
    raise exception 'expected TIME_HOURS_APPROVAL_DECIDED';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'TIME_HOURS_APPROVAL_DECIDED' then raise exception 'got %: %', v_hint, sqlerrm; end if;
  end;
  v_appr := better_supabase.request_hours_approval('${TENANT}', jsonb_build_object('entryIds', jsonb_build_array('${E3}')));
  perform better_supabase.decide_hours_approval((v_appr ->> 'id')::uuid, 'rejected', 'too many');
  v_appr := better_supabase.request_hours_approval('${TENANT}', jsonb_build_object('entryIds', jsonb_build_array('${E3}')));
  if v_appr ->> 'status' <> 'pending' then raise exception 'resubmit: %', v_appr; end if;
  if jsonb_array_length(better_supabase.list_hours_approvals('${TENANT}', 'pending')) <> 1 then raise exception 'pending list'; end if;`),
        ],
      });

      expect(stack.url).not.toBe("");
    },
  );
});
