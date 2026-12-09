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

describe("self-decide in the approvals flow", BOOT, () => {
  it("lets an expense owner nobody else can decide for approve their own claim", async () => {
    await expect(
      run(
        ["expenses"],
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
  v_approval uuid;
begin
  ${as(CAROL)}
  v_expense := (better_supabase.create_expense('${TENANT}', '2099-03-02', 1250, 'EUR') ->> 'id')::uuid;
  perform better_supabase.submit_expense(v_expense);
  select id into v_approval from better_supabase.approval_requests where subject_type = 'expense' and subject_id = v_expense::text;
  if not better_supabase.approval_eligible(v_approval)
    or v_approval <> all (select better_supabase.approval_eligible_ids('${TENANT}')) then
    raise exception 'the only approver can''t decide their own claim';
  end if;
  perform better_supabase.decide_approval(v_approval, 'approved');
  if better_supabase.get_expense(v_expense) ->> 'status' <> 'approved' then
    raise exception 'the expense is %', better_supabase.get_expense(v_expense) ->> 'status';
  end if;
  ${as(ALICE)}
  v_expense := (better_supabase.create_expense('${TENANT}', '2099-03-02', 900, 'EUR') ->> 'id')::uuid;
  perform better_supabase.submit_expense(v_expense);
  select id into v_approval from better_supabase.approval_requests where subject_type = 'expense' and subject_id = v_expense::text;
  if better_supabase.approval_eligible(v_approval)
    or v_approval = any (array(select better_supabase.approval_eligible_ids_in(array['${TENANT}'::uuid]))) then
    raise exception 'an owner without the approve key decides their own claim';
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("lets an expense owner at the top of the chain approve their own claim while others can", async () => {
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
  v_approval uuid;
begin
  ${as(CAROL)}
  v_expense := (better_supabase.create_expense('${TENANT}', '2099-03-02', 1250, 'EUR') ->> 'id')::uuid;
  perform better_supabase.submit_expense(v_expense);
  select id into v_approval from better_supabase.approval_requests where subject_type = 'expense' and subject_id = v_expense::text;
  if not better_supabase.expense_self_decides(v_expense)
    or not better_supabase.approval_eligible(v_approval)
    or v_approval <> all (select better_supabase.approval_eligible_ids('${TENANT}')) then
    raise exception 'the top of the chain can''t decide their own claim';
  end if;
  ${as(DAVE)}
  if not better_supabase.approval_eligible(v_approval) then
    raise exception 'another approver can''t decide the top of the chain''s claim';
  end if;
  ${as(CAROL)}
  perform better_supabase.decide_approval(v_approval, 'approved');
  if better_supabase.get_expense(v_expense) ->> 'status' <> 'approved' then
    raise exception 'the expense is %', better_supabase.get_expense(v_expense) ->> 'status';
  end if;
  ${as(ALICE)}
  v_expense := (better_supabase.create_expense('${TENANT}', '2099-03-02', 900, 'EUR') ->> 'id')::uuid;
  perform better_supabase.submit_expense(v_expense);
  select id into v_approval from better_supabase.approval_requests where subject_type = 'expense' and subject_id = v_expense::text;
  if better_supabase.expense_self_decides(v_expense)
    or better_supabase.approval_eligible(v_approval)
    or v_approval = any (array(select better_supabase.approval_eligible_ids_in(array['${TENANT}'::uuid]))) then
    raise exception 'an approver with a manager decides their own claim';
  end if;
  ${as(CAROL)}
  v_expense := (better_supabase.create_expense('${TENANT}', '2099-03-02', 700, 'EUR', null, null, null, '${ALICE}') ->> 'id')::uuid;
  if better_supabase.expense_self_decides(v_expense) then
    raise exception 'the creator of a claim for someone else decides it while others can';
  end if;
end;
$$;`,
        TOP,
      ),
    ).resolves.toBeUndefined();
  });

  it("lets a leave requester at the top of the chain approve their own leave while others can", async () => {
    await expect(
      run(
        ["employees", "leave"],
        { leave: { options: { selfDecideWhenTopOfChain: true } } },
        `do $$
declare
  v_type uuid;
  v_id uuid;
  v_approval uuid;
begin
  ${as(CAROL)}
  v_type := (better_supabase.upsert_leave_type('${TENANT}', 'holiday', 'Holiday', 'days', true, false) ->> 'id')::uuid;
  if not better_supabase.leave_self_decides('${TENANT}') then
    raise exception 'the top of the chain doesn''t decide their own leave';
  end if;
  v_id := (better_supabase.request_leave('${TENANT}', v_type, '2099-03-02', '2099-03-03') ->> 'id')::uuid;
  v_approval := (select r.approval_id from better_supabase.leave_requests r where r.id = v_id);
  if not better_supabase.leave_request_self_decides(v_id)
    or not better_supabase.approval_eligible(v_approval) then
    raise exception 'the top of the chain can''t decide their own leave';
  end if;
  ${as(DAVE)}
  if not better_supabase.approval_eligible(v_approval) then
    raise exception 'another approver can''t decide the top of the chain''s leave';
  end if;
  ${as(CAROL)}
  perform better_supabase.decide_approval(v_approval, 'approved');
  if (select r.approved_at is null from better_supabase.leave_requests r where r.id = v_id) then
    raise exception 'the self approval did not book the leave';
  end if;
  ${as(ALICE)}
  if better_supabase.leave_self_decides('${TENANT}') then
    raise exception 'an approver with a manager decides their own leave';
  end if;
  v_id := (better_supabase.request_leave('${TENANT}', v_type, '2099-04-06', '2099-04-07') ->> 'id')::uuid;
  v_approval := (select r.approval_id from better_supabase.leave_requests r where r.id = v_id);
  if better_supabase.leave_request_self_decides(v_id)
    or better_supabase.approval_eligible(v_approval) then
    raise exception 'an approver with a manager decides their own leave';
  end if;
end;
$$;`,
        TOP,
      ),
    ).resolves.toBeUndefined();
  });

  it("asks the expense set form once for the caller's own requests in approval_eligible_ids_in", () => {
    const sql = renderBlocks(["expenses"], {
      modules: {
        expenses: {
          tables: { reports: null, lines: null },
          options: {
            standaloneApprovals: true,
            selfDecideWhenTopOfChain: true,
          },
        },
      },
    })
      .map((file) => file.contents)
      .join("\n");

    const body =
      /function "better_supabase"."approval_eligible_ids_in"[\s\S]*?\$\$;/u.exec(
        sql,
      )?.[0];

    expect(body).toContain("self_decided as materialized");
    expect(body).toContain(
      '"better_supabase"."expense_self_decides_many"(own.bsb_ids)',
    );
    expect(body).not.toContain('"better_supabase"."expense_self_decides"(');
    expect(body).toContain(
      'case when q.bsb_me is distinct from q."requested_by" then true',
    );
  });

  it("approves a claim at once when the app says it needs no approval", async () => {
    await expect(
      run(
        ["expenses"],
        {
          expenses: {
            tables: { reports: null, lines: null },
            options: {
              standaloneApprovals: true,
              approvalRequired: "public.claim_needs_approval",
            },
          },
        },
        `do $$
declare
  v_expense uuid;
begin
  ${as(ALICE)}
  v_expense := (better_supabase.create_expense('${TENANT}', '2099-03-02', 500, 'EUR') ->> 'id')::uuid;
  perform better_supabase.submit_expense(v_expense);
  if better_supabase.get_expense(v_expense) ->> 'status' <> 'approved'
    or exists (select 1 from better_supabase.approval_requests where subject_id = v_expense::text) then
    raise exception 'a small claim is %', better_supabase.get_expense(v_expense) ->> 'status';
  end if;
  v_expense := (better_supabase.create_expense('${TENANT}', '2099-03-02', 5000, 'EUR') ->> 'id')::uuid;
  perform better_supabase.submit_expense(v_expense);
  if better_supabase.get_expense(v_expense) ->> 'status' <> 'submitted'
    or not exists (select 1 from better_supabase.approval_requests where subject_id = v_expense::text and status = 'pending') then
    raise exception 'a large claim is %', better_supabase.get_expense(v_expense) ->> 'status';
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("asks approvalRequired once, so a claim is always filed or approved", async () => {
    await expect(
      run(
        ["expenses"],
        {
          expenses: {
            tables: { reports: null, lines: null },
            options: {
              standaloneApprovals: true,
              approvalRequired: "public.flip_needs_approval",
            },
          },
        },
        `do $$
declare
  v_expense uuid;
  v_n integer;
  v_filed boolean;
begin
  ${as(ALICE)}
  for v_n in 1..4 loop
    v_expense := (better_supabase.create_expense('${TENANT}', '2099-03-02', 100 * v_n, 'EUR') ->> 'id')::uuid;
    perform better_supabase.submit_expense(v_expense);
    v_filed := exists (select 1 from better_supabase.approval_requests where subject_id = v_expense::text and status = 'pending');
    if v_filed = (better_supabase.get_expense(v_expense) ->> 'status' = 'approved') then
      raise exception 'claim % is %, filed %', v_n, better_supabase.get_expense(v_expense) ->> 'status', v_filed;
    end if;
  end loop;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("refuses an expense self-decide rule without standalone approvals or with approvers it can't count", () => {
    expect(() =>
      renderBlocks(["expenses"], {
        modules: {
          expenses: {
            tables: { reports: null, lines: null },
            options: { selfDecideWhenTopOfChain: true },
          },
        },
      }),
    ).toThrow(/needs standaloneApprovals/u);
    expect(() =>
      renderBlocks(["expenses"], {
        modules: {
          expenses: {
            tables: { reports: null, lines: null },
            options: {
              standaloneApprovals: true,
              selfDecideWhenTopOfChain: true,
              policy: { steps: [{ approvers: { role: "admin" } }] },
            },
          },
        },
      }),
    ).toThrow(/counts only/u);
  });

  it("approves a week at once when its owner is the only approver", async () => {
    await expect(
      run(
        ["time-entries"],
        {
          "time-entries": {
            options: { selfApproveWhenTopOfChain: true, overlap: "allow" },
          },
        },
        `do $$
declare
  v_sheet jsonb;
begin
  ${as(CAROL)}
  perform better_supabase.log_time('${TENANT}', '2099-03-02T09:00:00Z', '2099-03-02T10:00:00Z');
  v_sheet := better_supabase.submit_timesheet('${TENANT}', '2099-03-02');
  if v_sheet ->> 'status' <> 'approved' or exists (select 1 from better_supabase.approval_requests where subject_id = v_sheet ->> 'id') then
    raise exception 'the only approver''s week is %', v_sheet;
  end if;
  ${as(ALICE)}
  perform better_supabase.log_time('${TENANT}', '2099-03-02T09:00:00Z', '2099-03-02T10:00:00Z');
  v_sheet := better_supabase.submit_timesheet('${TENANT}', '2099-03-02');
  if v_sheet ->> 'status' <> 'submitted' then
    raise exception 'a week of a member without the approve key is %', v_sheet;
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("approves an employee's week at once when the app says it needs no approval", async () => {
    await expect(
      run(
        ["employees", "time-entries"],
        {
          "time-entries": {
            options: {
              owner: "employee",
              approvalRequired: "public.week_needs_approval",
              overlap: "allow",
            },
          },
        },
        `do $$
declare
  v_sheet jsonb;
begin
  ${as(ALICE)}
  perform better_supabase.log_time('${TENANT}', '2099-03-02T09:00:00Z', '2099-03-02T10:00:00Z');
  v_sheet := better_supabase.submit_timesheet('${TENANT}', '2099-03-02');
  if v_sheet ->> 'status' <> 'approved' or exists (select 1 from better_supabase.approval_requests where subject_id = v_sheet ->> 'id') then
    raise exception 'the week is %', v_sheet;
  end if;
end;
$$;`,
        EMPLOYEES,
      ),
    ).resolves.toBeUndefined();
  });

  it("approves the top of the chain's week at once and files the others", async () => {
    await expect(
      run(
        ["employees", "time-entries"],
        {
          "time-entries": {
            options: {
              owner: "employee",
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
  if v_sheet ->> 'status' <> 'approved' or v_sheet ->> 'decidedBy' is distinct from '${CAROL}' then
    raise exception 'the top of the chain''s week is %', v_sheet;
  end if;
  ${as(ALICE)}
  perform better_supabase.log_time('${TENANT}', '2099-03-02T09:00:00Z', '2099-03-02T10:00:00Z');
  v_sheet := better_supabase.submit_timesheet('${TENANT}', '2099-03-02');
  if v_sheet ->> 'status' <> 'submitted' then
    raise exception 'Alice''s week is %', v_sheet;
  end if;
end;
$$;`,
        EMPLOYEES,
      ),
    ).resolves.toBeUndefined();
  });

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

  it("refuses self approval when a policy step doesn't name the approve key", () => {
    expect(() =>
      renderBlocks(["employees", "time-entries"], {
        modules: {
          "time-entries": {
            options: {
              selfApproveWhenTopOfChain: true,
              policy: { steps: [{ approvers: { manager: true } }] },
            },
          },
        },
      }),
    ).toThrow(/every policy step names/u);
  });

  it("refuses the week options without approvals", () => {
    expect(() =>
      renderBlocks(["time-entries"], {
        modules: {
          "time-entries": {
            options: { approvals: false, selfApproveWhenTopOfChain: true },
          },
        },
      }),
    ).toThrow(/need approvals/u);
  });
});
