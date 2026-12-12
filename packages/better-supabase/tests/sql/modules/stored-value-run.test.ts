import { describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const COMPANY = "44444444-4444-4444-8444-444444444444";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create table public.companies (id uuid primary key, organization_id uuid not null);
`;

// Everyone may do everything in the tenant: these tests are about the engine.
const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into auth.users (id) values ('${ALICE}');
insert into better_supabase.memberships (organization_id, user_id, role) values ('${TENANT}', '${ALICE}', 'owner');
insert into public.companies values ('${COMPANY}', '${TENANT}');
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

const NAMES = [
  "memberships",
  "permissions",
  "subjects",
  "ledger",
  "stored-value",
];

const LAYOUT: BlockSqlLayout = {
  subjects: {
    company: { table: "public.companies", tenant: "organization_id" },
  },
};

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 120_000 };

/** Runs `check` as the service role on a fresh database. */
async function run(
  check: string,
  names: readonly string[] = NAMES,
): Promise<void> {
  const files = renderBlocks(names, LAYOUT);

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
  v_c jsonb;
  v_wallet uuid;
  v_count integer;
  v_total bigint;
  v_hint text;`;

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

const CONSUME_ONE = `better_supabase.consume_stored_value('${TENANT}', jsonb_build_object('walletId', v_wallet, 'quantity', 1))`;

describe("stored value in Postgres", BOOT, () => {
  it("issues, spends and splits what was paid exactly", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
begin
  ${SERVICE}
  v_a := better_supabase.issue_stored_value('${TENANT}',
    '{"partyType":"company","partyId":"${COMPANY}","kind":"pack","unit":"lesson","quantity":3,"paid":1000,"fundingCurrency":"EUR","requestKey":"buy-1"}'::jsonb);
  v_wallet := (v_a -> 'wallet' ->> 'id')::uuid;
  if (v_a -> 'wallet' ->> 'balance')::bigint <> 3 then raise exception 'balance %', v_a; end if;
  v_b := better_supabase.issue_stored_value('${TENANT}',
    '{"partyType":"company","partyId":"${COMPANY}","kind":"pack","unit":"lesson","quantity":3,"paid":1000,"fundingCurrency":"EUR","requestKey":"buy-1"}'::jsonb);
  if v_b -> 'movement' ->> 'id' <> v_a -> 'movement' ->> 'id' then raise exception 'repeat issued again %', v_b; end if;
  select count(*) into v_count from better_supabase.value_lots;
  if v_count <> 1 then raise exception 'lots %', v_count; end if;
  v_b := ${CONSUME_ONE};
  v_b := ${CONSUME_ONE};
  v_b := ${CONSUME_ONE};
  select coalesce(sum(revenue_amount), 0) into v_total from better_supabase.value_movements where kind = 'consume';
  if v_total <> 1000 then raise exception 'revenue %', v_total; end if;
  select count(*) into v_count from better_supabase.value_movements where kind = 'consume' and revenue_amount in (333, 334);
  if v_count <> 3 then raise exception 'shares %', v_count; end if;
  v_c := better_supabase.get_value_wallet(v_wallet);
  if (v_c ->> 'balance')::bigint <> 0 then raise exception 'left %', v_c; end if;
  select count(*) into v_count from better_supabase.value_lots where status = 'exhausted';
  if v_count <> 1 then raise exception 'exhausted %', v_count; end if;
  ${refuses(CONSUME_ONE, "STORED_VALUE_INSUFFICIENT")}
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("spends the earliest expiry first, expires the rest and releases what was paid", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
begin
  ${SERVICE}
  v_a := better_supabase.issue_stored_value('${TENANT}',
    '{"partyType":"company","partyId":"${COMPANY}","kind":"credit","unit":"EUR","quantity":5000,"paid":5000,"fundingCurrency":"EUR","expiresAt":"2099-06-01T00:00:00Z"}'::jsonb);
  v_wallet := (v_a -> 'wallet' ->> 'id')::uuid;
  v_b := better_supabase.issue_stored_value('${TENANT}',
    jsonb_build_object('walletId', v_wallet, 'quantity', 2000, 'expiresAt', '2099-03-01T00:00:00Z'));
  if (v_b -> 'wallet' ->> 'balance')::bigint <> 7000 then raise exception 'balance %', v_b; end if;
  v_c := better_supabase.consume_stored_value('${TENANT}', jsonb_build_object('walletId', v_wallet, 'quantity', 3000));
  if jsonb_array_length(v_c -> 'movements') <> 2 then raise exception 'slices %', v_c; end if;
  select remaining into v_total from better_supabase.value_lots where expires_at = '2099-03-01T00:00:00Z';
  if v_total <> 0 then raise exception 'earliest lot %', v_total; end if;
  select remaining into v_total from better_supabase.value_lots where expires_at = '2099-06-01T00:00:00Z';
  if v_total <> 4000 then raise exception 'later lot %', v_total; end if;
  ${refuses(`better_supabase.consume_stored_value('${TENANT}', jsonb_build_object('walletId', v_wallet, 'quantity', 4001))`, "STORED_VALUE_INSUFFICIENT")}
  select remaining into v_total from better_supabase.value_lots where expires_at = '2099-06-01T00:00:00Z';
  if v_total <> 4000 then raise exception 'a refused spend took value %', v_total; end if;
  v_c := better_supabase.expire_stored_value('${TENANT}', '2099-07-01T00:00:00Z');
  if jsonb_array_length(v_c) <> 1 then raise exception 'expired %', v_c; end if;
  v_c := better_supabase.get_value_wallet(v_wallet);
  if (v_c ->> 'balance')::bigint <> 0 then raise exception 'left %', v_c; end if;
  select released into v_total from better_supabase.value_lots where expires_at = '2099-06-01T00:00:00Z';
  if v_total <> 5000 then raise exception 'released %', v_total; end if;
  v_c := better_supabase.stored_value_liability('${TENANT}');
  if (v_c -> 'currencies' -> 0 ->> 'outstanding')::bigint <> 0 then raise exception 'liability %', v_c; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("redeems a gift card by its code and never stores the code", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
begin
  ${SERVICE}
  v_a := better_supabase.issue_stored_value('${TENANT}',
    '{"kind":"gift_card","unit":"EUR","quantity":5000,"paid":5000,"fundingCurrency":"EUR"}'::jsonb);
  if length(v_a ->> 'code') <> 19 then raise exception 'code %', v_a; end if;
  select count(*) into v_count from better_supabase.value_wallets where to_jsonb(value_wallets)::text like '%' || replace(v_a ->> 'code', '-', '') || '%';
  if v_count <> 0 then raise exception 'the code is stored'; end if;
  v_b := better_supabase.find_gift_card('${TENANT}', lower(replace(v_a ->> 'code', '-', '')));
  if (v_b ->> 'balance')::bigint <> 5000 then raise exception 'find %', v_b; end if;
  if better_supabase.find_gift_card('${TENANT}', 'AAAA-AAAA-AAAA-AAAA') is not null then raise exception 'unknown card found'; end if;
  v_c := better_supabase.consume_stored_value('${TENANT}', jsonb_build_object('code', v_a ->> 'code', 'quantity', 1200));
  if (v_c -> 'wallet' ->> 'balance')::bigint <> 3800 then raise exception 'spent %', v_c; end if;
  ${refuses(`better_supabase.issue_stored_value('${TENANT}', '{"kind":"gift_card","unit":"lesson","quantity":5}'::jsonb)`, "STORED_VALUE_INVALID")}
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refunds paid value, restores a spend and posts every movement on the ledger", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
begin
  ${SERVICE}
  v_a := better_supabase.issue_stored_value('${TENANT}',
    '{"partyType":"company","partyId":"${COMPANY}","kind":"credit","unit":"EUR","quantity":1000,"paid":800,"fundingCurrency":"EUR"}'::jsonb);
  v_wallet := (v_a -> 'wallet' ->> 'id')::uuid;
  v_b := better_supabase.consume_stored_value('${TENANT}', jsonb_build_object('walletId', v_wallet, 'quantity', 250));
  v_c := better_supabase.restore_stored_value((v_b -> 'movements' -> 0 ->> 'id')::uuid, 'booking cancelled');
  if (v_c -> 'wallet' ->> 'balance')::bigint <> 1000 then raise exception 'restored %', v_c; end if;
  ${refuses(`better_supabase.restore_stored_value((v_b -> 'movements' -> 0 ->> 'id')::uuid)`, "STORED_VALUE_NOT_RESTORABLE")}
  v_c := better_supabase.refund_stored_value('${TENANT}', jsonb_build_object('walletId', v_wallet, 'quantity', 500));
  if (v_c -> 'movements' -> 0 ->> 'refundAmount')::bigint <> 400 then raise exception 'refund %', v_c; end if;
  select released + refunded into v_total from better_supabase.value_lots;
  if v_total <> 400 then raise exception 'lot %', v_total; end if;
  v_c := better_supabase.stored_value_liability('${TENANT}');
  if (v_c -> 'currencies' -> 0 ->> 'outstanding')::bigint <> 400 then raise exception 'liability %', v_c; end if;
  select count(*) into v_count from better_supabase.value_movements where ledger_transaction_id is null;
  if v_count <> 0 then raise exception 'movements without a ledger posting %', v_count; end if;
  ${refuses(`better_supabase.close_value_wallet(v_wallet)`, "STORED_VALUE_NOT_EMPTY")}
  v_c := better_supabase.consume_stored_value('${TENANT}', jsonb_build_object('walletId', v_wallet, 'quantity', 500));
  v_c := better_supabase.close_value_wallet(v_wallet, 'left the studio');
  if v_c ->> 'status' <> 'closed' then raise exception 'closed %', v_c; end if;
  ${refuses(`better_supabase.consume_stored_value('${TENANT}', jsonb_build_object('walletId', v_wallet, 'quantity', 1))`, "STORED_VALUE_WALLET_CLOSED")}
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("books a sale as deferred revenue and a spend as revenue when accounting is installed", async () => {
    await expect(
      run(
        `do $$
declare${DECLARE}
begin
  ${SERVICE}
  perform better_supabase.setup_accounting('${TENANT}', 'EUR');
  v_a := better_supabase.issue_stored_value('${TENANT}',
    '{"partyType":"company","partyId":"${COMPANY}","kind":"credit","unit":"EUR","quantity":1000,"paid":1000,"fundingCurrency":"EUR"}'::jsonb);
  v_wallet := (v_a -> 'wallet' ->> 'id')::uuid;
  v_b := better_supabase.consume_stored_value('${TENANT}', jsonb_build_object('walletId', v_wallet, 'quantity', 400));
  select count(*) into v_count from better_supabase.accounting_entries where source_type = 'stored_value_issue';
  if v_count <> 1 then raise exception 'sale entries % gaps %', v_count, (select count(*) from better_supabase.accounting_posting_gaps); end if;
  select count(*) into v_count from better_supabase.accounting_entries where source_type = 'stored_value_release';
  if v_count <> 1 then raise exception 'release entries %', v_count; end if;
  v_b := better_supabase.restore_stored_value((v_b -> 'movements' -> 0 ->> 'id')::uuid);
  select count(*) into v_count from better_supabase.accounting_entries where source_type = 'stored_value_release';
  if v_count <> 2 then raise exception 'restore did not book the release back, entries %', v_count; end if;
end;
$$;`,
        [
          "memberships",
          "permissions",
          "subjects",
          "ledger",
          "periods",
          "accounting",
          "stored-value",
        ],
      ),
    ).resolves.toBeUndefined();
  });
});
