import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { liteStack } from "../../../src/testing/lite.ts";
import { renderBlocks } from "../app-columns.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ANN = "22222222-2222-4222-8222-222222222222";
const BEN = "33333333-3333-4333-8333-333333333333";
const CHAT = "44444444-4444-4444-8444-444444444444";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const NAMES = ["memberships", "permissions", "streams", "agents", "ai-chat"];

const AGENT = "55555555-5555-4555-8555-555555555555";
const RUN = "66666666-6666-4666-8666-666666666666";
const CHILD = "77777777-7777-4777-8777-777777777777";

const SEED = `
insert into auth.users (id) values ('${ANN}'), ('${BEN}') on conflict do nothing;
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
grant usage on schema auth to authenticated;
insert into better_supabase.ai_chats (id, tenant_id, owner_id) values ('${CHAT}', '${TENANT}', '${ANN}');
insert into better_supabase.agents (id, tenant_id, slug, name) values ('${AGENT}', '${TENANT}', 'triage', 'Triage');
insert into better_supabase.ai_runs (id, chat_id, tenant_id, owner_id, status) values
  ('${RUN}', '${CHAT}', '${TENANT}', '${ANN}', 'running'),
  ('${CHILD}', '${CHAT}', '${TENANT}', '${ANN}', 'running');
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const as = (user: string): string =>
  `perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"${user}"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);
  set local role authenticated;`;

const BOOT = { timeout: 90_000 };

async function run(
  check: string,
  modules: AnyBlocksConfig = {},
): Promise<void> {
  const files = renderBlocks(NAMES, { modules });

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
      SEED,
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

/** Runs `body` and fails unless it raises with `hint`. */
const raises = (body: string, hint: string): string => `
  begin
    ${body}
    raise exception 'expected ${hint}';
  exception when others then
    if coalesce(nullif(sqlerrm, ''), '') like 'expected %' then
      raise;
    end if;
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then
      raise exception 'expected ${hint}, got % (%)', v_hint, sqlerrm;
    end if;
  end;`;

/** Runs `body` and fails unless it is refused for lack of privilege. */
const denied = (body: string): string => `
  begin
    ${body}
    raise exception 'expected a refusal';
  exception when insufficient_privilege then
    null;
  end;`;

describe("ai-chat run evidence", BOOT, () => {
  it("links runs, orders events, records handoffs and lets only the owner read them", async () => {
    await expect(
      run(`do $$
declare
  v_row jsonb;
  v_list jsonb;
  v_hint text;
begin
  ${SERVICE}
  v_row := better_supabase.update_ai_run('${CHILD}', jsonb_build_object('parent_run_id', '${RUN}', 'actor_kind', 'agent', 'actor_id', 'planner', 'agent_id', '${AGENT}'));
  if v_row ->> 'parent_run_id' <> '${RUN}' or v_row ->> 'actor_kind' <> 'agent' or v_row ->> 'agent_id' <> '${AGENT}' then
    raise exception 'not linked: %', v_row;
  end if;
  ${raises(`perform better_supabase.update_ai_run('${RUN}', jsonb_build_object('parent_run_id', '${CHILD}'));`, "AI_RUN_INVALID")}
  ${raises(`perform better_supabase.update_ai_run('${RUN}', jsonb_build_object('actor_kind', 'robot'));`, "AI_RUN_INVALID")}
  -- An absent key keeps its value; null clears it.
  v_row := better_supabase.update_ai_run('${CHILD}', jsonb_build_object('actor_id', null));
  if v_row ->> 'actor_id' is not null or v_row ->> 'actor_kind' <> 'agent' then
    raise exception 'patch semantics: %', v_row;
  end if;

  v_row := better_supabase.record_ai_run_event('${CHILD}', jsonb_build_object('kind', 'tool_call', 'key', 'c1', 'tool', 'search', 'tool_call_id', 'call-1', 'payload', jsonb_build_object('q', 'x')));
  if (v_row ->> 'seq')::integer <> 1 or v_row ->> 'chat_id' <> '${CHAT}' then
    raise exception 'first event: %', v_row;
  end if;
  if (better_supabase.record_ai_run_event('${CHILD}', jsonb_build_object('kind', 'tool_call', 'key', 'c1')) ->> 'seq')::integer <> 1 then
    raise exception 'a keyed retry recorded twice';
  end if;
  perform better_supabase.record_ai_run_event('${CHILD}', jsonb_build_object('kind', 'tool_result', 'tool_call_id', 'call-1'));
  ${raises(`perform better_supabase.record_ai_run_event('${CHILD}', jsonb_build_object('kind', 'Bad Kind'));`, "AI_RUN_EVENT_INVALID")}

  v_row := better_supabase.record_ai_run_handoff('${CHILD}', jsonb_build_object('to_agent_id', 'billing', 'reason', 'invoice question'));
  if v_row ->> 'from_agent_id' <> '${AGENT}' or v_row ->> 'to_agent_id' <> 'billing' then
    raise exception 'handoff: %', v_row;
  end if;
  ${raises(`perform better_supabase.record_ai_run_handoff('${CHILD}', jsonb_build_object('to_agent_id', 'billing'));`, "AI_RUN_HANDOFF_INVALID")}
  if (select agent_id from better_supabase.ai_runs where id = '${CHILD}') <> 'billing' then
    raise exception 'the handoff did not move the run to its target';
  end if;

  -- The agent catalog names the run's agent.
  perform better_supabase.update_ai_run('${RUN}', jsonb_build_object('agent_id', '${AGENT}'));
  if better_supabase.get_ai_run('${RUN}') ->> 'agent_name' <> 'Triage' then
    raise exception 'no agent name: %', better_supabase.get_ai_run('${RUN}');
  end if;

  ${as(BEN)}
  ${denied(`perform better_supabase.record_ai_run_event('${CHILD}', jsonb_build_object('kind', 'error'));`)}
  ${denied(`perform better_supabase.update_ai_run('${CHILD}', '{}'::jsonb);`)}
  ${raises(`perform better_supabase.list_ai_run_events('${CHILD}');`, "AI_RUN_NOT_FOUND")}
  if exists (select 1 from better_supabase.ai_run_events) or exists (select 1 from better_supabase.ai_run_handoffs) then
    raise exception 'another user reads the run evidence';
  end if;
  reset role;

  ${as(ANN)}
  v_list := better_supabase.list_ai_run_events('${CHILD}');
  if jsonb_array_length(v_list) <> 3
    or array(select e ->> 'kind' from jsonb_array_elements(v_list) e) <> array['tool_call', 'tool_result', 'handoff']
    or array(select (e ->> 'seq')::integer from jsonb_array_elements(v_list) e) <> array[1, 2, 3] then
    raise exception 'events out of order: %', v_list;
  end if;
  if jsonb_array_length(better_supabase.list_ai_run_events('${CHILD}', 2)) <> 1 then
    raise exception 'after did not page';
  end if;
  if jsonb_array_length(better_supabase.list_ai_run_handoffs('${CHILD}')) <> 1 then
    raise exception 'handoffs: %', better_supabase.list_ai_run_handoffs('${CHILD}');
  end if;
  if (select count(*) from better_supabase.ai_run_events) <> 3 then
    raise exception 'the owner reads no events through RLS';
  end if;
  reset role;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
