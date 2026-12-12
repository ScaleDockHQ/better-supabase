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

const NAMES = ["memberships", "permissions", "streams", "usage", "ai-chat"];

const RUN = "66666666-6666-4666-8666-666666666666";
const CHILD = "77777777-7777-4777-8777-777777777777";

const SEED = `
insert into auth.users (id) values ('${ANN}'), ('${BEN}') on conflict do nothing;
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
grant usage on schema auth to authenticated;
insert into better_supabase.ai_chats (id, tenant_id, owner_id) values ('${CHAT}', '${TENANT}', '${ANN}');
insert into better_supabase.ai_runs (id, chat_id, tenant_id, owner_id, status) values
  ('${RUN}', '${CHAT}', '${TENANT}', '${ANN}', 'running'),
  ('${CHILD}', '${CHAT}', '${TENANT}', '${ANN}', 'running');
update better_supabase.ai_runs set provider_generation_id = 'gen-1' where id = '${CHILD}';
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

describe("ai-chat run cost", BOOT, () => {
  it("records a cost by run or generation and meters it once per run", async () => {
    await expect(
      run(`do $$
declare
  v_hint text;
begin
  ${SERVICE}
  if not better_supabase.set_ai_run_cost(null, 1500, null, '${RUN}') then
    raise exception 'no run took the cost';
  end if;
  if not better_supabase.set_ai_run_cost('gen-1', 700, '{"inputTokens": 10}'::jsonb) then
    raise exception 'no run took the generation cost';
  end if;
  -- A retry and a corrected cost update the run, not the meter.
  perform better_supabase.set_ai_run_cost(null, 1600, null, '${RUN}');
  if (select cost_micro_usd from better_supabase.ai_runs where id = '${RUN}') <> 1600
    or (select input_tokens from better_supabase.ai_runs where id = '${CHILD}') <> 10 then
    raise exception 'the costs were not stored';
  end if;
  if (select array_agg(quantity::bigint order by quantity) from better_supabase.usage_events where meter = 'ai.cost_micro_usd' and tenant_id = '${TENANT}') <> array[700, 1500]::bigint[] then
    raise exception 'metered: %', (select jsonb_agg(to_jsonb(e)) from better_supabase.usage_events e);
  end if;
  if better_supabase.set_ai_run_cost('missing', 5) then
    raise exception 'an unknown generation took a cost';
  end if;
  ${raises(`perform better_supabase.set_ai_run_cost(null, -1, null, '${RUN}');`, "AI_RUN_INVALID")}

  ${as(ANN)}
  ${denied(`perform better_supabase.set_ai_run_cost(null, 5, null, '${RUN}');`)}
  reset role;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
