import { describe, expect, it } from "vitest";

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

// PGlite has no pgcrypto; the quote link needs random bytes and a sha256.
const PGCRYPTO = `
create schema if not exists extensions;
create or replace function extensions.gen_random_bytes(n integer) returns bytea
language sql volatile as $$
  select decode(substr(repeat(md5(random()::text), 8), 1, n * 2), 'hex')
$$;
create or replace function extensions.digest(data text, kind text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
create or replace function extensions.digest(data bytea, kind text) returns bytea
language sql immutable as $$ select sha256(data) $$;
`;

// Everyone may do everything in the tenant: these tests are about the alternatives.
const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into auth.users (id) values ('${ALICE}');
insert into better_supabase.memberships (organization_id, user_id, role) values ('${TENANT}', '${ALICE}', 'owner');
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

const NAMES = [
  "memberships",
  "permissions",
  "subjects",
  "outbox",
  "pipelines",
  "deals",
  "quotes",
];

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 120_000 };

async function run(check: string): Promise<void> {
  const files = renderBlocks(NAMES, {});

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      ROLES,
      PGCRYPTO,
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

const QUOTE = `'{"title": "Option", "currency": "eur"}'::jsonb`;
const LINE = `'[{"description": "Work", "quantity": 1, "unitAmount": "1000"}]'::jsonb`;

describe("alternative quotes in Postgres", BOOT, () => {
  it("withdraws the other alternatives and wins the deal when one is accepted", async () => {
    await expect(
      run(`do $$
declare
  v_deal uuid;
  v_a uuid;
  v_b uuid;
  v_c uuid;
  v_set jsonb;
begin
  ${SERVICE}
  v_deal := (better_supabase.create_deal('${TENANT}', '{"name": "Acme", "closeOn": "2026-12-01", "amount": "1000", "currency": "eur"}'::jsonb, null) ->> 'id')::uuid;
  v_a := (better_supabase.create_quote('${TENANT}', ${QUOTE}, ${LINE}) ->> 'id')::uuid;
  v_b := (better_supabase.create_quote('${TENANT}', ${QUOTE}, ${LINE}) ->> 'id')::uuid;
  v_c := (better_supabase.create_quote('${TENANT}', ${QUOTE}, ${LINE}) ->> 'id')::uuid;
  v_set := better_supabase.create_quote_alternatives('${TENANT}', v_deal, jsonb_build_array(
    jsonb_build_object('quote', v_a, 'label', 'Basic'), jsonb_build_object('quote', v_b, 'label', 'Premium')));
  if jsonb_array_length(v_set -> 'quotes') <> 2 then
    raise exception 'set %', v_set;
  end if;
  begin
    perform better_supabase.create_quote_alternatives('${TENANT}', v_deal, jsonb_build_array(
      jsonb_build_object('quote', v_c), jsonb_build_object('quote', v_a)));
    raise exception 'second set';
  exception when others then
    if sqlerrm = 'second set' then raise; end if;
  end;
  perform better_supabase.send_quote(v_a);
  perform better_supabase.send_quote(v_b);
  perform better_supabase.decide_quote(v_b, 'accepted', null, 'Ann');
  if (select status from better_supabase.quotes where id = v_a) <> 'withdrawn'
    or (select status from better_supabase.quotes where id = v_b) <> 'accepted'
    or (select status from better_supabase.quotes where id = v_c) <> 'draft' then
    raise exception 'statuses';
  end if;
  if (select outcome from better_supabase.deals where id = v_deal) <> 'won' then
    raise exception 'deal not won';
  end if;
  if better_supabase.get_quote_alternatives('${TENANT}', v_deal) ->> 'acceptedQuote' <> v_b::text then
    raise exception 'accepted quote not recorded';
  end if;
  if (select count(*) from better_supabase.outbox_events where type = 'quote.withdrawn') <> 1 then
    raise exception 'withdrawn event';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
