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

const NAMES = ["memberships", "permissions", "streams", "approvals", "ai-chat"];

const BLOCK: AnyBlocksConfig = {
  approvals: {
    options: {
      externalApprovers: true,
      tenantPolicies: true,
      policies: { ai_tool_approval: { "*": { steps: [] } } },
    },
  },
  "ai-chat": { options: { approvals: "block" } },
};

const SEED = `
insert into auth.users (id) values ('${ANN}'), ('${BEN}') on conflict do nothing;
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
grant usage on schema auth to authenticated;
insert into better_supabase.ai_chats (id, tenant_id, owner_id) values ('${CHAT}', '${TENANT}', '${ANN}');
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const as = (user: string): string =>
  `perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"${user}"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);
  set local role authenticated;`;

const record = (id: string, tool: string, input: string): string =>
  `better_supabase.record_ai_tool_approval('${CHAT}', jsonb_build_object('approval_id', '${id}', 'tool', '${tool}', 'tool_call_id', 'call-${id}', 'input', '${input}'::jsonb))`;

const BOOT = { timeout: 90_000 };

async function run(modules: AnyBlocksConfig, check: string): Promise<void> {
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

describe("ai-chat tool approvals on the approvals block", BOOT, () => {
  it("files a call, lets the owner confirm it and consumes it once against its input", async () => {
    await expect(
      run(
        BLOCK,
        `do $$
declare
  v_row jsonb;
  v_req record;
  v_hint text;
begin
  ${SERVICE}
  v_row := ${record("ap-1", "send_email", '{"to": "a@example.com", "body": "hi"}')};
  select * into v_req from better_supabase.approval_requests r where r.id = (v_row ->> 'request_id')::uuid;
  if not found or v_req.subject_type <> 'ai_tool_approval' or v_req.subject_id <> 'ap-1' or v_req.action <> 'send_email'
    or v_req.requested_by <> '${ANN}' or v_req.fingerprint !~ '^[0-9a-f]{64}$' or v_req.policy ->> 'mode' <> 'confirm' then
    raise exception 'unexpected request %', to_jsonb(v_req);
  end if;
  -- A retry returns the same row and files nothing new.
  if (${record("ap-1", "send_email", '{"to": "a@example.com", "body": "hi"}')}) ->> 'request_id' <> v_row ->> 'request_id' then
    raise exception 'a retry filed a second request';
  end if;
  ${raises(`perform better_supabase.consume_ai_tool_approval('ap-1', '{"to": "a@example.com", "body": "hi"}'::jsonb);`, "AI_APPROVAL_NOT_APPROVED")}

  ${as(BEN)}
  ${raises("perform better_supabase.decide_ai_tool_approval('ap-1', true);", "AI_APPROVAL_NOT_FOUND")}
  reset role;
  ${as(ANN)}
  v_row := better_supabase.decide_ai_tool_approval('ap-1', true);
  reset role;
  if v_row ->> 'decision' <> 'approved' or (v_row ->> 'decided_by')::uuid <> '${ANN}' then
    raise exception 'the owner did not approve: %', v_row;
  end if;
  if (select status from better_supabase.approval_requests where id = (v_row ->> 'request_id')::uuid) <> 'approved' then
    raise exception 'the request did not follow the decision';
  end if;

  ${SERVICE}
  ${raises(`perform better_supabase.consume_ai_tool_approval('ap-1', '{"to": "b@example.com", "body": "hi"}'::jsonb);`, "AI_APPROVAL_INPUT_CHANGED")}
  v_row := better_supabase.consume_ai_tool_approval('ap-1', '{"body": "hi",  "to": "a@example.com"}'::jsonb);
  if v_row ->> 'consumed_at' is null then
    raise exception 'not consumed: %', v_row;
  end if;
  select * into v_req from better_supabase.approval_requests r where r.id = (v_row ->> 'request_id')::uuid;
  if v_req.status <> 'consumed' or v_req.consumed_at is null then
    raise exception 'the request was not consumed: %', to_jsonb(v_req);
  end if;
  ${raises(`perform better_supabase.consume_ai_tool_approval('ap-1', '{"to": "a@example.com", "body": "hi"}'::jsonb);`, "AI_APPROVAL_CONSUMED")}
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("turns tool policies into approval rules whose steps decide", async () => {
    await expect(
      run(
        BLOCK,
        `do $$
declare
  v_row jsonb;
  v_hint text;
  v_rule jsonb;
begin
  ${as(ANN)}
  v_row := better_supabase.set_ai_tool_policy('${TENANT}', 'wire_money', 'ask');
  reset role;
  if not exists (
    select 1 from better_supabase.approval_policies p
    where p.tenant_id = '${TENANT}' and p.subject_type = 'ai_tool_approval' and p.action = 'wire_money' and p.enabled
  ) then
    raise exception 'ask did not add an approval rule';
  end if;
  if better_supabase.ai_tool_policies_for('${TENANT}') ->> 'wire_money' <> 'ask' then
    raise exception 'policies miss the rule: %', better_supabase.ai_tool_policies_for('${TENANT}');
  end if;

  -- An approvals manager tightens the rule: Ben approves, Ann can't.
  select to_jsonb(p) into v_rule from better_supabase.approval_policies p where p.action = 'wire_money';
  ${as(ANN)}
  perform better_supabase.upsert_approval_policy('${TENANT}', jsonb_build_object('id', v_rule ->> 'id', 'mode', 'authorize',
    'steps', jsonb_build_array(jsonb_build_object('approvers', jsonb_build_object('users', jsonb_build_array('${BEN}')), 'required', 1))));
  reset role;
  ${SERVICE}
  v_row := ${record("ap-2", "wire_money", '{"amount": 100}')};
  if (select policy -> 'steps' -> 0 -> 'approvers' -> 'users' ->> 0 from better_supabase.approval_requests where id = (v_row ->> 'request_id')::uuid) <> '${BEN}' then
    raise exception 'the rule did not reach the request';
  end if;
  ${as(ANN)}
  ${raises("perform better_supabase.decide_ai_tool_approval('ap-2', true);", "AI_APPROVAL_NOT_FOUND")}
  reset role;
  ${as(BEN)}
  v_row := better_supabase.decide_ai_tool_approval('ap-2', false, 'too much');
  reset role;
  if v_row ->> 'decision' <> 'denied' or v_row ->> 'reason' <> 'too much' then
    raise exception 'Ben did not deny: %', v_row;
  end if;

  ${as(ANN)}
  perform better_supabase.set_ai_tool_policy('${TENANT}', 'wire_money', 'deny');
  reset role;
  if exists (select 1 from better_supabase.approval_policies p where p.action = 'wire_money') then
    raise exception 'deny kept the approval rule';
  end if;
  if better_supabase.ai_tool_policies_for('${TENANT}') ->> 'wire_money' <> 'deny' then
    raise exception 'deny was not stored';
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("consumes a table-mode approval once too", async () => {
    await expect(
      run(
        {},
        `do $$
declare
  v_row jsonb;
  v_hint text;
begin
  ${SERVICE}
  perform ${record("ap-3", "lookup", '{"q": 1}')};
  ${as(ANN)}
  perform better_supabase.decide_ai_tool_approval('ap-3', true);
  reset role;
  ${SERVICE}
  ${raises(`perform better_supabase.consume_ai_tool_approval('ap-3', '{"q": 2}'::jsonb);`, "AI_APPROVAL_INPUT_CHANGED")}
  v_row := better_supabase.consume_ai_tool_approval('ap-3', '{"q": 1}'::jsonb);
  if v_row ->> 'consumed_at' is null then
    raise exception 'table mode did not consume: %', v_row;
  end if;
  ${raises(`perform better_supabase.consume_ai_tool_approval('ap-3', '{"q": 1}'::jsonb);`, "AI_APPROVAL_CONSUMED")}
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("refuses block mode without what it needs", () => {
    expect(() =>
      renderBlocks(["memberships", "permissions", "streams", "ai-chat"], {
        modules: { "ai-chat": { options: { approvals: "block" } } },
      }),
    ).toThrow(/needs the approvals block/u);
    expect(() =>
      renderBlocks(NAMES, {
        modules: { "ai-chat": { options: { approvals: "block" } } },
      }),
    ).toThrow(/tenantPolicies/u);

    const approvals = BLOCK["approvals"];

    const block =
      (chat: Record<string, unknown>, extra = {}) =>
      () =>
        renderBlocks(NAMES, {
          modules: { approvals: { ...approvals, ...extra }, "ai-chat": chat },
        });

    expect(block({ options: { approvals: "queue" } })).toThrow(
      /approvals must be "table" or "block"/u,
    );
    expect(
      block(
        { options: { approvals: "block" } },
        { columns: { requests: { fingerprint: null } } },
      ),
    ).toThrow(/needs the fingerprint column on the approval requests table/u);
    expect(
      block({
        options: { approvals: "block" },
        columns: { approvals: { consumedAt: null } },
      }),
    ).toThrow(/needs the request and consumedAt columns/u);
    expect(
      block({ options: { approvals: "block", approvalSubject: "AI Tool" } }),
    ).toThrow(/approvalSubject must be lowercase/u);
  });
});
