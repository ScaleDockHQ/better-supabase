import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const CUSTOMER = "44444444-4444-4444-8444-444444444444";
const ASSET = "55555555-5555-4555-8555-555555555555";
const CONTRACT = "66666666-6666-4666-8666-666666666666";
const OTHER = "77777777-7777-4777-8777-777777777777";

const SETUP = `create schema if not exists pgmq;
create function pgmq.list_queues() returns table (queue_name text) language sql as $$ select null::text where false $$;
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

const SEED = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into auth.users (id) values ('${ALICE}') on conflict do nothing;
insert into better_supabase.assets (id, tenant_id, kind, name) values ('${ASSET}', '${TENANT}', 'pump', 'Pump 1');
insert into better_supabase.contracts (id, tenant_id, title, counterparty_type, counterparty_id, status, starts_on, ends_on, owner_id)
values ('${CONTRACT}', '${TENANT}', 'Service agreement', 'customer', '${CUSTOMER}', 'active', '2026-01-01', '2026-12-31', '${ALICE}'),
  ('${OTHER}', '${TENANT}', 'Premium agreement', 'customer', '${CUSTOMER}', 'active', '2026-01-01', '2026-12-31', '${ALICE}');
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

const files = renderBlocks(["contracts", "dispatch", "assets"]).map((file) => ({
  ...file,
  contents: strip(file.contents),
}));

const run = async (body: string): Promise<void> => {
  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      SETUP,
      ...files.filter((f) => f.kind === "schema").map((f) => f.contents),
    ],
    seed: [
      ...files.filter((f) => f.kind === "data").map((f) => f.contents),
      SEED,
      `do $$
declare
  v_cov jsonb;
  v_ent jsonb;
  v_price jsonb;
  v_hint text;
  v_id uuid;
begin
  perform set_config('request.jwt.claims', '{"sub":"${ALICE}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${ALICE}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
${body}
end $$;`,
    ],
  });

  expect(stack.url).not.toBe("");
};

// A coverage of the service agreement: labour at 9500 an hour, no parts.
const CONTRACT_RATE = `
  v_cov := better_supabase.save_contract_coverage('${TENANT}', jsonb_build_object('contractId', '${CONTRACT}', 'label', 'Labour',
    'coversParts', false, 'coversTravel', false, 'priceRule', 'rate', 'rateAmount', 9500, 'rateCurrency', 'EUR'));
  perform better_supabase.approve_contract_coverage((v_cov ->> 'id')::uuid);
  perform better_supabase.activate_contract_coverage((v_cov ->> 'id')::uuid);`;

describe("service entitlements", () => {
  it("declares the coverage table and the entitlement functions", () => {
    const sql = files.map((file) => file.contents).join("\n");

    expect(sql).toContain("contract_coverages");
    expect(sql).toContain("resolve_entitlement");
    expect(sql).toContain("contracts.revise");
  });

  it(
    "prices labour free under warranty, then at the contract rate after expiry",
    { timeout: 120_000 },
    async () => {
      await run(`${CONTRACT_RATE}
  perform better_supabase.grant_warranty('${TENANT}', '${ASSET}', 6, '2026-03-01');
  v_price := better_supabase.entitlement_price('${TENANT}', 'labour', 12000, 'customer', '${CUSTOMER}', '${ASSET}', '2026-08-31T10:00:00Z', 'EUR');
  if v_price ->> 'source' <> 'warranty' or v_price ->> 'price' <> '0' or (v_price ->> 'covered')::boolean is not true then
    raise exception 'warranty: %', v_price;
  end if;
  v_price := better_supabase.entitlement_price('${TENANT}', 'labour', 12000, 'customer', '${CUSTOMER}', '${ASSET}', '2026-09-01T10:00:00Z', 'EUR');
  if v_price ->> 'source' <> 'contract' or v_price ->> 'price' <> '9500' then
    raise exception 'contract rate: %', v_price;
  end if;
  v_ent := better_supabase.resolve_entitlement('${TENANT}', 'customer', '${CUSTOMER}', '${ASSET}', '2026-09-01T10:00:00Z', 'labour');
  if v_ent ->> 'source' <> 'contract' or v_ent ->> 'warning' <> 'none' then
    raise exception 'resolve: %', v_ent;
  end if;
  v_ent := better_supabase.resolve_entitlement('${TENANT}', 'customer', '${CUSTOMER}', '${ASSET}', '2027-06-01T10:00:00Z', 'labour');
  if v_ent ->> 'warning' <> 'expired' or v_ent ->> 'source' <> 'none' then
    raise exception 'expired: %', v_ent;
  end if;`);
    },
  );

  it(
    "prices only the parts when the contract covers labour alone",
    { timeout: 120_000 },
    async () => {
      await run(`${CONTRACT_RATE}
  v_price := better_supabase.entitlement_price('${TENANT}', 'parts', 4000, 'customer', '${CUSTOMER}', null, '2026-06-01T10:00:00Z', 'EUR');
  if v_price ->> 'price' <> '4000' or v_price ->> 'warning' <> 'not_covered' then
    raise exception 'parts: %', v_price;
  end if;
  v_price := better_supabase.entitlement_price('${TENANT}', 'labour', 12000, 'customer', '${CUSTOMER}', null, '2026-06-01T10:00:00Z', 'EUR', 'billable');
  if v_price ->> 'price' <> '12000' or (v_price ->> 'overridden')::boolean is not true then
    raise exception 'override: %', v_price;
  end if;`);
    },
  );

  it(
    "warns outside coverage hours and ranks overlapping contracts by priority",
    { timeout: 120_000 },
    async () => {
      await run(`
  v_cov := better_supabase.save_contract_coverage('${TENANT}', jsonb_build_object('contractId', '${CONTRACT}', 'days', jsonb_build_array(1, 2, 3, 4, 5),
    'hoursFrom', '08:00', 'hoursTo', '17:00', 'timeZone', 'Europe/Amsterdam', 'priority', 50));
  perform better_supabase.approve_contract_coverage((v_cov ->> 'id')::uuid);
  perform better_supabase.activate_contract_coverage((v_cov ->> 'id')::uuid);
  v_ent := better_supabase.resolve_entitlement('${TENANT}', 'customer', '${CUSTOMER}', null, '2026-06-02T09:00:00Z');
  if v_ent ->> 'warning' <> 'none' then raise exception 'office hours: %', v_ent; end if;
  v_ent := better_supabase.resolve_entitlement('${TENANT}', 'customer', '${CUSTOMER}', null, '2026-06-02T20:00:00Z');
  if v_ent ->> 'warning' <> 'outside_hours' then raise exception 'night: %', v_ent; end if;
  v_ent := better_supabase.resolve_entitlement('${TENANT}', 'customer', '${CUSTOMER}', null, '2026-06-06T09:00:00Z');
  if v_ent ->> 'warning' <> 'outside_hours' then raise exception 'saturday: %', v_ent; end if;
  v_cov := better_supabase.save_contract_coverage('${TENANT}', jsonb_build_object('contractId', '${OTHER}', 'priority', 20));
  perform better_supabase.approve_contract_coverage((v_cov ->> 'id')::uuid);
  perform better_supabase.activate_contract_coverage((v_cov ->> 'id')::uuid);
  v_ent := better_supabase.resolve_entitlement('${TENANT}', 'customer', '${CUSTOMER}', null, '2026-06-06T09:00:00Z');
  if v_ent ->> 'contractId' <> '${OTHER}' or v_ent ->> 'warning' <> 'none' or v_ent ->> 'reason' not like '%priority 20%' then
    raise exception 'priority: %', v_ent;
  end if;`);
    },
  );

  it(
    "keeps one active version and needs approval before activation",
    { timeout: 120_000 },
    async () => {
      await run(`${CONTRACT_RATE}
  v_id := (better_supabase.list_contract_coverages('${TENANT}', '${CONTRACT}', null, 'active') -> 0 ->> 'id')::uuid;
  v_cov := better_supabase.revise_contract_coverage(v_id);
  if (v_cov ->> 'version')::int <> 2 or v_cov ->> 'status' <> 'draft' then raise exception 'revise: %', v_cov; end if;
  begin
    perform better_supabase.activate_contract_coverage((v_cov ->> 'id')::uuid);
    raise exception 'expected COVERAGE_STATE';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'COVERAGE_STATE' then raise exception 'got %: %', v_hint, sqlerrm; end if;
  end;
  perform better_supabase.approve_contract_coverage((v_cov ->> 'id')::uuid);
  perform better_supabase.activate_contract_coverage((v_cov ->> 'id')::uuid);
  if jsonb_array_length(better_supabase.list_contract_coverages('${TENANT}', '${CONTRACT}', null, 'active')) <> 1 then
    raise exception 'one active version expected';
  end if;
  if better_supabase.list_contract_coverages('${TENANT}', '${CONTRACT}', null, 'retired') -> 0 ->> 'id' <> v_id::text then
    raise exception 'the old version retires';
  end if;`);
    },
  );

  it(
    "returns the entitlement next to a new work order",
    { timeout: 120_000 },
    async () => {
      await run(`
  perform better_supabase.grant_warranty('${TENANT}', '${ASSET}', 24);
  v_cov := better_supabase.create_work_order('${TENANT}', 'Replace the pump', asset_id => '${ASSET}');
  if v_cov -> 'entitlement' ->> 'source' <> 'warranty' then
    raise exception 'work order: %', v_cov;
  end if;`);
    },
  );
});
