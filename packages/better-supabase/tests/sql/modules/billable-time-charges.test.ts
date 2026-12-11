import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const BOB = "33333333-3333-4333-8333-333333333333";

const CUSTOMER = "44444444-4444-4444-8444-444444444444";
const MILESTONE = "55555555-5555-4555-8555-555555555555";

const SETUP = `create table public.customers (id uuid primary key, organization_id uuid not null);
create table public.milestones (id uuid primary key, organization_id uuid not null);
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
insert into public.milestones values ('${MILESTONE}', '${TENANT}');
insert into auth.users (id) values ('${ALICE}'), ('${BOB}') on conflict do nothing;
insert into better_supabase.memberships (organization_id, user_id, role)
  values ('${TENANT}', '${ALICE}', 'member'), ('${TENANT}', '${BOB}', 'member') on conflict do nothing;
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
    milestone: { table: "public.milestones", idType: "uuid" },
    task: {
      table: "better_supabase.tasks",
      idType: "uuid",
      tenant: "tenant_id",
    },
  },
}).map((file) => ({ ...file, contents: strip(file.contents) }));

const check = (body: string): string => `do $$
declare
  v_rule jsonb;
  v_made jsonb;
  v_task uuid;
  v_ids jsonb;
  v_inv jsonb;
  v_hint text;
begin
  perform set_config('request.jwt.claims', '{"sub":"${ALICE}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${ALICE}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
${body}
end $$;`;

describe("charge rules and the pending-charge queue", () => {
  it("declares the tables, functions and the approve permission", () => {
    const sql = files.map((file) => file.contents).join("\n");

    expect(sql).toContain("billing_charge_rules");
    expect(sql).toContain("billing_charges");
    expect(sql).toContain("billable_time.approve");
  });

  it(
    "bills a milestone fee once, through approval and an invoice",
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
  v_rule := better_supabase.save_charge_rule('${TENANT}', jsonb_build_object('name', 'Annual accounts filed', 'kind', 'fixed_fee',
    'trigger', 'completion', 'refType', 'milestone', 'refId', '${MILESTONE}', 'subjectType', 'customer', 'subjectId', '${CUSTOMER}', 'amount', 120000, 'currency', 'EUR'));
  v_made := better_supabase.fire_charges('${TENANT}', jsonb_build_object('trigger', 'completion', 'refType', 'milestone', 'refId', '${MILESTONE}'));
  if jsonb_array_length(v_made) <> 1 or v_made -> 0 ->> 'amount' <> '120000' or v_made -> 0 ->> 'status' <> 'pending' then
    raise exception 'first fire: %', v_made;
  end if;
  v_made := better_supabase.fire_charges('${TENANT}', jsonb_build_object('trigger', 'completion', 'refType', 'milestone', 'refId', '${MILESTONE}'));
  if jsonb_array_length(v_made) <> 0 then
    raise exception 'second fire: %', v_made;
  end if;
  v_ids := jsonb_build_array(better_supabase.list_charges('${TENANT}', 'pending') -> 0 ->> 'id');
  begin
    perform better_supabase.invoice_charges('${TENANT}', '{}'::jsonb, '{}'::jsonb);
    raise exception 'expected CHARGE_EMPTY';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CHARGE_EMPTY' then raise exception 'got %: %', v_hint, sqlerrm; end if;
  end;
  perform better_supabase.approve_charges('${TENANT}', v_ids);
  v_inv := better_supabase.invoice_charges('${TENANT}', '{}'::jsonb, jsonb_build_object('subject', jsonb_build_object('type', 'customer', 'id', '${CUSTOMER}')));
  if v_inv ->> 'total' <> '120000' then
    raise exception 'invoice: %', v_inv;
  end if;
  if jsonb_array_length(better_supabase.list_charges('${TENANT}', 'invoiced')) <> 1 then
    raise exception 'not invoiced';
  end if;`),
        ],
      });

      expect(stack.url).not.toBe("");
    },
  );

  it(
    "marks up a pass-through cost and refuses self approval",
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
  v_rule := better_supabase.save_charge_rule('${TENANT}', jsonb_build_object('name', 'Travel', 'kind', 'expense',
    'trigger', 'source', 'markupBps', 1500));
  v_made := better_supabase.fire_charges('${TENANT}', jsonb_build_object('trigger', 'source', 'kind', 'expense', 'refType', 'customer', 'refId', '${MILESTONE}',
    'subjectType', 'customer', 'subjectId', '${CUSTOMER}', 'costAmount', 10000, 'costCurrency', 'EUR', 'userId', '${ALICE}'));
  if v_made -> 0 ->> 'amount' <> '11500' or v_made -> 0 ->> 'cost' <> '10000' then
    raise exception 'markup: %', v_made;
  end if;
  v_ids := jsonb_build_array(v_made -> 0 ->> 'id');
  begin
    perform better_supabase.approve_charges('${TENANT}', v_ids);
    raise exception 'expected CHARGE_SELF_APPROVAL';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CHARGE_SELF_APPROVAL' then raise exception 'got %: %', v_hint, sqlerrm; end if;
  end;
  perform set_config('request.jwt.claims', '{"sub":"${BOB}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${BOB}', true);
  perform better_supabase.approve_charges('${TENANT}', v_ids);
  perform better_supabase.void_charges('${TENANT}', '[]'::jsonb);`),
        ],
      });

      expect(stack.url).not.toBe("");
    },
  );

  it(
    "fires a completion rule when a task completes, once",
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
  v_task := (better_supabase.create_task('${TENANT}', jsonb_build_object('title', 'File the annual accounts'), '{}'::uuid[]) ->> 'id')::uuid;
  perform better_supabase.save_charge_rule('${TENANT}', jsonb_build_object('name', 'Annual accounts filed', 'kind', 'fixed_fee',
    'trigger', 'completion', 'refType', 'task', 'refId', v_task::text, 'subjectType', 'customer', 'subjectId', '${CUSTOMER}', 'amount', 120000, 'currency', 'EUR'));
  perform better_supabase.close_task(v_task, 'completed');
  if jsonb_array_length(better_supabase.list_charges('${TENANT}', 'pending')) <> 1 then
    raise exception 'one pending charge expected';
  end if;
  update better_supabase.tasks set state = 'started' where id = v_task;
  perform better_supabase.close_task(v_task, 'completed');
  if jsonb_array_length(better_supabase.list_charges('${TENANT}')) <> 1 then
    raise exception 'completing again must add none';
  end if;`),
        ],
      });

      expect(stack.url).not.toBe("");
    },
  );
});
