import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const CAROL = "66666666-6666-4666-8666-666666666666";
const DAVE = "77777777-7777-4777-8777-777777777777";
const ALICE_EMPLOYEE = "44444444-4444-4444-8444-444444444444";
const CAROL_EMPLOYEE = "55555555-5555-4555-8555-555555555555";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists auth;
create or replace function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;
create function public.week_needs_approval(tenant uuid, timesheet_id uuid) returns boolean
language sql stable as $$ select false $$;
create function public.flip_needs_approval(tenant uuid, id uuid) returns boolean
language plpgsql volatile as $$
declare
  v_n integer := coalesce(nullif(current_setting('test.flips', true), ''), '0')::integer + 1;
begin
  perform set_config('test.flips', v_n::text, false);
  return v_n % 2 = 0;
end;
$$;
create function public.claim_needs_approval(tenant uuid, expense_id uuid) returns boolean
language plpgsql stable as $$
begin
  return (select e.amount from better_supabase.expenses e where e.id = expense_id) >= 1000;
end;
$$;
`;

// Only Carol holds the approve keys.
const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$
  select permission not like '%.approve' or auth.uid() = '${CAROL}'::uuid
$$;
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$
  select permission not like '%.approve' or member = '${CAROL}'::uuid
$$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into auth.users (id) values ('${ALICE}'), ('${CAROL}') on conflict do nothing;
insert into better_supabase.memberships (organization_id, user_id, role)
  select '${TENANT}', u, 'member' from unnest(array['${ALICE}', '${CAROL}']::uuid[]) u
  on conflict do nothing;
`;

const EMPLOYEES = `
insert into better_supabase.employees (id, tenant_id, user_id, name, manager_id) values
  ('${CAROL_EMPLOYEE}', '${TENANT}', '${CAROL}', 'Carol', null),
  ('${ALICE_EMPLOYEE}', '${TENANT}', '${ALICE}', 'Alice', '${CAROL_EMPLOYEE}');
`;

const TOP = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$
  select permission not like '%.approve' or auth.uid() in ('${CAROL}'::uuid, '${ALICE}'::uuid, '${DAVE}'::uuid)
$$;
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$
  select permission not like '%.approve' or member in ('${CAROL}'::uuid, '${ALICE}'::uuid, '${DAVE}'::uuid)
$$;
insert into auth.users (id) values ('${DAVE}') on conflict do nothing;
insert into better_supabase.memberships (organization_id, user_id, role)
  values ('${TENANT}', '${DAVE}', 'member') on conflict do nothing;
${EMPLOYEES}`;

const as = (user: string): string =>
  `perform set_config('request.jwt.claims', '{"sub":"${user}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);`;

const BOOT = { timeout: 120_000 };

async function run(
  names: readonly string[],
  modules: AnyBlocksConfig,
  check: string,
  seed = "",
): Promise<void> {
  const files = renderBlocks(names, { modules }).map((file) => ({
    ...file,
    contents: file.contents
      .replace(
        "create extension if not exists btree_gist with schema extensions;",
        "",
      )
      .replace(
        'create extension if not exists "btree_gist" with schema "extensions";',
        "",
      ),
  }));

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      ROLES,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ],
    seed: [
      ...files
        .filter((file) => file.kind === "data")
        .map((file) => file.contents),
      ALLOW,
      seed,
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

describe("top of chain in the approvals flow", BOOT, () => {
  it.each(["user", "employee"] as const)(
    "approves the week of an approver without a manager at once while others can decide it (owner %s)",
    async (owner) => {
      await expect(
        run(
          ["employees", "time-entries"],
          {
            "time-entries": {
              options: {
                owner,
                selfDecideWhenTopOfChain: true,
                overlap: "allow",
              },
            },
          },
          `do $$
declare
  v_sheet jsonb;
begin
  ${as(CAROL)}
  perform better_supabase.log_time('${TENANT}', '2099-03-02T09:00:00Z', '2099-03-02T10:00:00Z');
  v_sheet := better_supabase.submit_timesheet('${TENANT}', '2099-03-02');
  if v_sheet ->> 'status' <> 'approved' then
    raise exception 'the week of an approver without a manager is %', v_sheet;
  end if;
  ${as(ALICE)}
  perform better_supabase.log_time('${TENANT}', '2099-03-02T09:00:00Z', '2099-03-02T10:00:00Z');
  v_sheet := better_supabase.submit_timesheet('${TENANT}', '2099-03-02');
  if v_sheet ->> 'status' <> 'submitted' then
    raise exception 'the week of an approver with an active manager is %', v_sheet;
  end if;
end;
$$;`,
          TOP,
        ),
      ).resolves.toBeUndefined();
    },
  );

  describe("a suspended manager up the chain", () => {
    const SUSPENDED = `${TOP}
update better_supabase.memberships set disabled_at = now()
  where organization_id = '${TENANT}' and user_id = '${CAROL}';
`;

    it("lets the leave requester decide their own leave", async () => {
      await expect(
        run(
          ["employees", "leave"],
          { leave: { options: { selfDecideWhenTopOfChain: true } } },
          `do $$
begin
  ${as(ALICE)}
  if not better_supabase.leave_self_decides('${TENANT}') then
    raise exception 'a suspended manager keeps Alice from deciding her leave';
  end if;
end;
$$;`,
          SUSPENDED,
        ),
      ).resolves.toBeUndefined();
    });

    it("lets the expense owner decide their own claim", async () => {
      await expect(
        run(
          ["employees", "expenses"],
          {
            expenses: {
              tables: { reports: null, lines: null },
              options: {
                standaloneApprovals: true,
                selfDecideWhenTopOfChain: true,
              },
            },
          },
          `do $$
declare
  v_expense uuid;
begin
  ${as(ALICE)}
  v_expense := (better_supabase.create_expense('${TENANT}', '2099-03-02', 900, 'EUR') ->> 'id')::uuid;
  perform better_supabase.submit_expense(v_expense);
  if not better_supabase.expense_self_decides(v_expense) then
    raise exception 'a suspended manager keeps Alice from deciding her claim';
  end if;
end;
$$;`,
          SUSPENDED,
        ),
      ).resolves.toBeUndefined();
    });

    it("approves the owner's week at once", async () => {
      await expect(
        run(
          ["employees", "time-entries"],
          {
            "time-entries": {
              options: { selfDecideWhenTopOfChain: true, overlap: "allow" },
            },
          },
          `do $$
declare
  v_sheet jsonb;
begin
  ${as(ALICE)}
  perform better_supabase.log_time('${TENANT}', '2099-03-02T09:00:00Z', '2099-03-02T10:00:00Z');
  v_sheet := better_supabase.submit_timesheet('${TENANT}', '2099-03-02');
  if v_sheet ->> 'status' <> 'approved' then
    raise exception 'a suspended manager keeps Alice''s week at %', v_sheet;
  end if;
end;
$$;`,
          SUSPENDED,
        ),
      ).resolves.toBeUndefined();
    });
  });

  it.each(["user", "employee"] as const)(
    "keeps the week of an approver without a manager for another approver under selfApproveWhenTopOfChain (owner %s)",
    async (owner) => {
      await expect(
        run(
          ["employees", "time-entries"],
          {
            "time-entries": {
              options: {
                owner,
                selfApproveWhenTopOfChain: true,
                overlap: "allow",
              },
            },
          },
          `do $$
declare
  v_sheet jsonb;
begin
  ${as(CAROL)}
  perform better_supabase.log_time('${TENANT}', '2099-03-02T09:00:00Z', '2099-03-02T10:00:00Z');
  v_sheet := better_supabase.submit_timesheet('${TENANT}', '2099-03-02');
  if v_sheet ->> 'status' <> 'submitted' then
    raise exception 'the week of an approver others can decide is %', v_sheet;
  end if;
end;
$$;`,
          TOP,
        ),
      ).resolves.toBeUndefined();
    },
  );
});
