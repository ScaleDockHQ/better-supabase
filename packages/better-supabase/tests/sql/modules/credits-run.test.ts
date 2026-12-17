import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

// Everyone may do everything in the tenant: these tests are about the engine.
const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
insert into auth.users (id) values ('${ALICE}') on conflict do nothing;
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

const NAMES = ["memberships", "permissions", "usage", "outbox", "credits"];

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 120_000 };

/** Runs `check` on a fresh database with `NAMES` installed. */
async function run(
  check: string,
  modules: AnyBlocksConfig = {},
  names: readonly string[] = NAMES,
): Promise<void> {
  const files = renderBlocks(names, { modules });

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

const DECLARE = `
  v_a jsonb;
  v_b jsonb;
  v_count integer;
  v_hint text;
  v_grant uuid;`;

/** PL/pgSQL that runs `call` and fails unless it raises with hint `hint`. */
const refuses = (call: string, hint: string): string => `
  v_hint := null;
  begin
    perform ${call};
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
  end;
  if v_hint is distinct from '${hint}' then
    raise exception '% gave hint %', $q$${call}$q$, v_hint;
  end if;`;

const balance = `(better_supabase.credit_balance('${TENANT}') ->> 'balance')::numeric`;

describe("credits in Postgres", BOOT, () => {
  it("prices usage at the rate card and spends the grant that expires first", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
begin
  ${SERVICE}
  perform better_supabase.set_credit_rate('ai.tokens', 1, 1000, 'token', 'AI tokens');
  perform better_supabase.set_credit_rate('exports', 5);
  v_a := better_supabase.grant_credits('${TENANT}', '{"kind":"top_up","amount":100,"requestKey":"pack-1"}'::jsonb);
  v_b := better_supabase.grant_credits('${TENANT}', '{"kind":"top_up","amount":100,"requestKey":"pack-1"}'::jsonb);
  if v_a -> 'grant' ->> 'id' <> v_b -> 'grant' ->> 'id' then raise exception 'repeat granted twice %', v_b; end if;
  perform better_supabase.grant_credits('${TENANT}', jsonb_build_object('amount', 10, 'expiresAt', now() + interval '1 day'));
  if ${balance} <> 110 then raise exception 'balance %', ${balance}; end if;

  v_a := better_supabase.estimate_credits('${TENANT}', '[{"meter":"ai.tokens","quantity":2500},{"meter":"exports"},{"meter":"free"}]'::jsonb);
  if (v_a ->> 'total')::numeric <> 7.5 then raise exception 'estimate %', v_a; end if;
  if v_a ->> 'status' <> 'ok' or (v_a -> 'lines' -> 2 ->> 'priced')::boolean then raise exception 'estimate lines %', v_a; end if;
  if v_a -> 'lines' -> 0 ->> 'unit' <> 'token' then raise exception 'unit %', v_a; end if;

  v_a := better_supabase.spend_credits('${TENANT}', '[{"meter":"exports","quantity":3}]'::jsonb, 'run-1');
  if (v_a ->> 'balance')::numeric <> 95 then raise exception 'after spend %', v_a; end if;
  v_a := better_supabase.spend_credits('${TENANT}', '[{"meter":"exports","quantity":3}]'::jsonb, 'run-1');
  if (v_a ->> 'recorded')::boolean or (v_a ->> 'balance')::numeric <> 95 then raise exception 'repeat charged %', v_a; end if;

  select count(*) into v_count from better_supabase.credit_grants where remaining = 0 and status = 'exhausted' and amount = 10;
  if v_count <> 1 then raise exception 'the expiring grant was not spent first'; end if;

  -- Recording usage directly pays for it too.
  perform better_supabase.record_usage('${TENANT}', 'ai.tokens', 1500);
  if ${balance} <> 93.5 then raise exception 'record_usage did not pay %', ${balance}; end if;

  v_a := better_supabase.credit_balance('${TENANT}');
  if jsonb_array_length(v_a -> 'meters') <> 2 or (v_a ->> 'used')::numeric <> 16.5 then raise exception 'breakdown %', v_a; end if;
  if jsonb_array_length(better_supabase.list_credit_transactions('${TENANT}')) <> 4 then
    raise exception 'history %', better_supabase.list_credit_transactions('${TENANT}');
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refuses usage the balance can't pay for and records none of it", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
begin
  ${SERVICE}
  perform better_supabase.set_credit_rate('exports', 5);
  perform better_supabase.grant_credits('${TENANT}', '{"amount":7}'::jsonb);
  ${refuses(`better_supabase.spend_credits('${TENANT}', '[{"meter":"exports","quantity":2}]'::jsonb)`, "CREDITS_INSUFFICIENT")}
  ${refuses(`better_supabase.record_usage('${TENANT}', 'exports', 2)`, "CREDITS_INSUFFICIENT")}
  if better_supabase.usage_used('${TENANT}', 'exports') <> 0 then raise exception 'refused usage was recorded'; end if;
  if better_supabase.estimate_credits('${TENANT}', '[{"meter":"exports","quantity":2}]'::jsonb) ->> 'status' <> 'insufficient' then
    raise exception 'estimate did not see the shortfall';
  end if;
  ${refuses(`better_supabase.adjust_credits('${TENANT}', -8, 'too much')`, "CREDITS_INSUFFICIENT")}
  v_a := better_supabase.adjust_credits('${TENANT}', -2, 'goodwill reversal', 'adj-1');
  if (v_a ->> 'balance')::numeric <> 5 then raise exception 'adjust %', v_a; end if;
  ${refuses(`better_supabase.grant_credits('${TENANT}', '{"kind":"adjustment","amount":1}'::jsonb)`, "CREDITS_INVALID")}
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("records the shortfall as uncovered with enforce off", async () => {
    await expect(
      run(
        `do $$
declare${DECLARE}
begin
  ${SERVICE}
  perform better_supabase.set_credit_rate('exports', 5);
  perform better_supabase.grant_credits('${TENANT}', '{"amount":7}'::jsonb);
  perform better_supabase.record_usage('${TENANT}', 'exports', 2);
  if ${balance} <> 0 then raise exception 'balance %', ${balance}; end if;
  if (select uncovered from better_supabase.credit_transactions where kind = 'consume') <> 3 then
    raise exception 'uncovered not kept';
  end if;
end;
$$;`,
        { credits: { options: { enforce: false } } },
      ),
    ).resolves.toBeUndefined();
  });

  it("grants a plan allowance per period and expires grants past their date", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
begin
  ${SERVICE}
  perform better_supabase.set_credit_allowance(null, '*', 50, 'month');
  perform better_supabase.set_credit_rate('exports', 5);
  v_a := better_supabase.credit_balance('${TENANT}');
  if (v_a ->> 'balance')::numeric <> 50 or (v_a -> 'allowance' ->> 'remaining')::numeric <> 50 then raise exception 'pending allowance %', v_a; end if;
  perform better_supabase.record_usage('${TENANT}', 'exports', 1);
  select count(*) into v_count from better_supabase.credit_grants where kind = 'allowance';
  if v_count <> 1 or ${balance} <> 45 then raise exception 'allowance grant % balance %', v_count, ${balance}; end if;
  perform better_supabase.record_usage('${TENANT}', 'exports', 1);
  select count(*) into v_count from better_supabase.credit_grants where kind = 'allowance';
  if v_count <> 1 then raise exception 'a second allowance in one period'; end if;

  v_grant := (better_supabase.grant_credits('${TENANT}', jsonb_build_object('amount', 20, 'expiresAt', now() + interval '1 hour')) -> 'grant' ->> 'id')::uuid;
  update better_supabase.credit_grants set expires_at = now() - interval '1 minute', created_at = now() - interval '2 hours' where id = v_grant;
  if better_supabase.expire_credits() <> 1 then raise exception 'expire_credits'; end if;
  if (select status from better_supabase.credit_grants where id = v_grant) <> 'expired' then raise exception 'not expired'; end if;
  if (select amount from better_supabase.credit_transactions where kind = 'expire') <> -20 then raise exception 'no expire transaction'; end if;

  v_grant := (better_supabase.grant_credits('${TENANT}', '{"amount":10}'::jsonb) -> 'grant' ->> 'id')::uuid;
  perform better_supabase.revoke_credit_grant(v_grant, 'refunded');
  if ${balance} <> 40 then raise exception 'after revoke %', ${balance}; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("marks the low balance once and records the event", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
begin
  ${SERVICE}
  perform better_supabase.set_credit_rate('exports', 5);
  perform better_supabase.grant_credits('${TENANT}', '{"amount":30}'::jsonb);
  perform better_supabase.set_credit_threshold('${TENANT}', 20);
  perform better_supabase.record_usage('${TENANT}', 'exports', 1);
  if (select low_notified_at from better_supabase.credit_accounts) is not null then raise exception 'notified above threshold'; end if;
  perform better_supabase.record_usage('${TENANT}', 'exports', 1);
  perform better_supabase.record_usage('${TENANT}', 'exports', 1);
  select count(*) into v_count from better_supabase.outbox_events where type = 'credit_account.low_balance_reached';
  if v_count <> 1 then raise exception 'low balance events %', v_count; end if;
  if not (better_supabase.credit_balance('${TENANT}') ->> 'low')::boolean then raise exception 'not low'; end if;
  perform better_supabase.grant_credits('${TENANT}', '{"amount":50}'::jsonb);
  if (select low_notified_at from better_supabase.credit_accounts) is not null then raise exception 'notice not cleared'; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("keeps grants and rates to the service role and platform staff", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
begin
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"${ALICE}"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  ${refuses(`better_supabase.grant_credits('${TENANT}', '{"amount":7}'::jsonb)`, "CREDITS_FORBIDDEN")}
  ${refuses("better_supabase.set_credit_rate('exports', 5)", "CREDITS_FORBIDDEN")}
  ${refuses(`better_supabase.set_credit_allowance(null, '*', 5)`, "CREDITS_FORBIDDEN")}
  if jsonb_array_length(better_supabase.list_credit_rates()) <> 0 then raise exception 'rates'; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
