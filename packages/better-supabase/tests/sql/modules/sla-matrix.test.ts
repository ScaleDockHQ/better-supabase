import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";
import { entryOf } from "../../fixtures/block-entry.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const TICKET = "44444444-4444-4444-8444-444444444444";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create table public.tickets (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  status text not null default 'open',
  priority text
);
`;

const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into auth.users (id) values ('${ALICE}');
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

const layout = (autoLink: string): Parameters<typeof renderBlocks>[1] => ({
  subjects: {
    ticket: {
      table: "public.tickets",
      idType: "uuid",
      tenant: "organization_id",
    },
  },
  modules: {
    sla: entryOf({
      autoLink,
      on: { ticket: { status: "status", priority: "priority" } },
    }),
  },
});

const MODULES = ["memberships", "permissions", "subjects", "sla"];
const BOOT = { timeout: 120_000 };

async function run(autoLink: string, check: string): Promise<void> {
  const files = renderBlocks(MODULES, layout(autoLink));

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
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

describe("sla priority matrix and auto-linking", () => {
  it("renders the matrix, the match list and the at-risk flag", () => {
    const sql = renderBlocks(MODULES, layout("first"))
      .filter((file) => file.module === "sla")
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toContain("priority_matrix");
    expect(sql).toContain("SLA_MATRIX_INVALID");
    expect(sql).toContain("sla_priority_of");
    expect(sql).toContain("sla_matching_policies");
    expect(sql).toContain("'atRisk'");
  });

  it("rejects an unknown autoLink mode", () => {
    expect(() => renderBlocks(MODULES, layout("many"))).toThrow(
      /autoLink must be/u,
    );
  });
});

describe("sla priority matrix in Postgres", BOOT, () => {
  it("resolves a priority from the matrix of the only policy that has one", async () => {
    await expect(
      run(
        "first",
        `do $$
declare
  v_priority text;
begin
  ${SERVICE}
  begin
    perform better_supabase.upsert_sla_policy('${TENANT}', null, '{"subjectType":"ticket","name":"Bad","resolutionMinutes":60,"priorityMatrix":{"high":"p1"}}'::jsonb);
    raise exception 'a bad matrix was accepted';
  exception when others then
    if sqlerrm not like '%priorityMatrix%' then raise; end if;
  end;
  perform better_supabase.upsert_sla_policy('${TENANT}', null, '{"subjectType":"ticket","name":"Matrix","resolutionMinutes":60,"priorityMatrix":{"high":{"high":"p1","low":"p3"},"low":{"high":"p2","low":"p4"}}}'::jsonb);
  v_priority := better_supabase.sla_priority_of('${TENANT}', 'ticket', 'high', 'low');
  if v_priority is distinct from 'p3' then raise exception 'expected p3, got %', v_priority; end if;
  if better_supabase.sla_priority_of('${TENANT}', 'ticket', 'high', 'none') is not null then
    raise exception 'an unlisted pair gave a priority';
  end if;
  perform better_supabase.upsert_sla_policy('${TENANT}', null, '{"subjectType":"ticket","name":"Second matrix","priority":"p1","resolutionMinutes":30,"priorityMatrix":{"high":{"high":"p1"}}}'::jsonb);
  if better_supabase.sla_priority_of('${TENANT}', 'ticket', 'high', 'low') is not null then
    raise exception 'two matrices must give no priority';
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("links the best match with first, and none of several with unique", async () => {
    const check = (expected: number): string => `do $$
declare
  v_clocks jsonb;
  v_matches jsonb;
begin
  ${SERVICE}
  perform better_supabase.upsert_sla_policy('${TENANT}', null, '{"subjectType":"ticket","name":"Any","resolutionMinutes":60}'::jsonb);
  perform better_supabase.upsert_sla_policy('${TENANT}', null, '{"subjectType":"ticket","name":"Urgent","priority":"p1","resolutionMinutes":30}'::jsonb);
  insert into public.tickets (id, organization_id, priority) values ('${TICKET}', '${TENANT}', 'p1');
  v_matches := better_supabase.sla_matching_policies('ticket', '${TICKET}', 'p1');
  if jsonb_array_length(v_matches) <> 2 or v_matches -> 0 ->> 'name' <> 'Urgent' then
    raise exception 'unexpected matches %', v_matches;
  end if;
  if (select count(*) from better_supabase.sla_clocks) <> ${expected} then
    raise exception 'expected ${expected} clocks, got %', (select count(*) from better_supabase.sla_clocks);
  end if;
  v_clocks := better_supabase.start_sla_clocks('ticket', '${TICKET}', 'p1', false, (v_matches -> 1 ->> 'id')::uuid);
  if jsonb_array_length(v_clocks) <> 1 then raise exception 'the chosen policy did not start a clock'; end if;
  if (select count(*) from better_supabase.sla_clocks c join better_supabase.sla_policies p on p.id = c.policy_id where p.name = 'Any') <> 1 then
    raise exception 'the chosen policy was not linked';
  end if;
end;
$$;`;

    await expect(run("first", check(1))).resolves.toBeUndefined();
    await expect(run("unique", check(0))).resolves.toBeUndefined();
  });

  it("flags a running clock past its warning share as at risk", async () => {
    await expect(
      run(
        "first",
        `do $$
declare
  v_clocks jsonb;
begin
  ${SERVICE}
  perform better_supabase.upsert_sla_policy('${TENANT}', null, '{"subjectType":"ticket","name":"Any","resolutionMinutes":100,"warnAtPercent":50}'::jsonb);
  insert into public.tickets (id, organization_id) values ('${TICKET}', '${TENANT}');
  v_clocks := better_supabase.sla_clocks_of('ticket', '${TICKET}');
  if (v_clocks -> 0 ->> 'atRisk')::boolean then raise exception 'a fresh clock is not at risk'; end if;
  update better_supabase.sla_clocks set started_at = now() - interval '60 minutes', due_at = now() + interval '40 minutes';
  v_clocks := better_supabase.sla_clocks_of('ticket', '${TICKET}');
  if not (v_clocks -> 0 ->> 'atRisk')::boolean then raise exception 'past 50 percent should be at risk'; end if;
  update better_supabase.sla_clocks set due_at = now() - interval '1 minute';
  v_clocks := better_supabase.sla_clocks_of('ticket', '${TICKET}');
  if (v_clocks -> 0 ->> 'atRisk')::boolean then raise exception 'a breached clock is not at risk'; end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });
});
