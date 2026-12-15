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

// Everyone may do everything in the tenant: these tests are about the lines.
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

const NAMES = ["memberships", "permissions", "subjects", "quotes"];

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

const LINES = `'[
  {"description": "Design", "quantity": 10, "unitAmount": "5000"},
  {"description": "Build", "quantity": 4, "unitAmount": "9000"},
  {"description": "Hosting", "quantity": 1, "unitAmount": "1000"}
]'::jsonb`;

describe("quote line terms in Postgres", BOOT, () => {
  it("prices tiers and cost plus, and sets the line amounts", async () => {
    await expect(
      run(`do $$
declare
  v_id uuid;
begin
  ${SERVICE}
  if better_supabase.quote_line_price('{"kind":"tiered","mode":"volume","tiers":[{"upTo":10,"unitAmount":"1000"},{"upTo":100,"unitAmount":"800"},{"upTo":null,"unitAmount":"600"}]}'::jsonb, 50) <> 800 then
    raise exception 'volume';
  end if;
  if better_supabase.quote_line_price('{"kind":"tiered","mode":"graduated","tiers":[{"upTo":10,"unitAmount":"1000"},{"upTo":null,"unitAmount":"500"}]}'::jsonb, 20) <> 750 then
    raise exception 'graduated';
  end if;
  if better_supabase.quote_line_price('{"kind":"cost_plus","cost":"2000","markupBps":2500}'::jsonb, 3) <> 2500 then
    raise exception 'cost plus';
  end if;
  v_id := (better_supabase.create_quote('${TENANT}', '{"title": "Site", "currency": "eur"}'::jsonb, ${LINES}) ->> 'id')::uuid;
  perform better_supabase.set_quote_line_terms(v_id, '[
    {"position": 1, "billingMethod": "time_and_materials", "pricing": {"kind":"tiered","mode":"volume","tiers":[{"upTo":5,"unitAmount":"6000"},{"upTo":null,"unitAmount":"4000"}]}},
    {"position": 2, "pricing": {"kind":"cost_plus","cost":"6000","markupBps":5000}},
    {"position": 3, "billingMethod": "subscription"}
  ]'::jsonb);
  if (select unit_amount from better_supabase.quote_lines where parent_id = v_id and position = 1) <> 4000
    or (select unit_amount from better_supabase.quote_lines where parent_id = v_id and position = 2) <> 9000
    or (select total from better_supabase.quotes where id = v_id) <> 10 * 4000 + 4 * 9000 + 1000 then
    raise exception 'lines %', (select jsonb_agg(l) from better_supabase.quote_lines l where parent_id = v_id);
  end if;
  if (select billing_method from better_supabase.quote_line_terms t join better_supabase.quote_lines l on l.id = t.line_id where l.parent_id = v_id and l.position = 3) <> 'subscription' then
    raise exception 'billing method';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("shows the customer a hidden group as one line with its total", async () => {
    await expect(
      run(`do $$
declare
  v_id uuid;
  v_sent jsonb;
  v_public jsonb;
begin
  ${SERVICE}
  v_id := (better_supabase.create_quote('${TENANT}', '{"title": "Site", "currency": "eur"}'::jsonb, ${LINES}) ->> 'id')::uuid;
  perform better_supabase.set_quote_line_groups(v_id, '[{"key": "build", "title": "Website build", "hideDetail": true}]'::jsonb);
  perform better_supabase.set_quote_line_terms(v_id, '[{"position": 1, "group": "build"}, {"position": 2, "group": "build"}]'::jsonb);
  v_sent := better_supabase.send_quote(v_id);
  v_public := better_supabase.public_quote(v_sent ->> 'token');
  if jsonb_array_length(v_public -> 'lines') <> 2
    or v_public #>> '{lines,0,description}' <> 'Website build'
    or v_public #>> '{lines,0,unitAmount}' <> '86000'
    or v_public #>> '{lines,1,description}' <> 'Hosting' then
    raise exception 'public %', v_public -> 'lines';
  end if;
  if jsonb_array_length(better_supabase.get_quote_line_terms(v_id) -> 'lines') <> 3 then
    raise exception 'staff still see every line';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("lets the staff choose which lines continue after acceptance", async () => {
    await expect(
      run(`do $$
declare
  v_id uuid;
  v_chosen jsonb;
begin
  ${SERVICE}
  v_id := (better_supabase.create_quote('${TENANT}', '{"title": "Site", "currency": "eur"}'::jsonb, ${LINES}) ->> 'id')::uuid;
  begin
    perform better_supabase.choose_quote_continuation(v_id, '[1]'::jsonb);
    raise exception 'chose before acceptance';
  exception when others then
    if sqlerrm = 'chose before acceptance' then raise; end if;
  end;
  perform better_supabase.send_quote(v_id);
  perform better_supabase.decide_quote(v_id, 'accepted', null, 'Ann');
  if jsonb_array_length(better_supabase.quote_continuing_lines(v_id)) <> 3 then
    raise exception 'all lines continue before a choice';
  end if;
  v_chosen := better_supabase.choose_quote_continuation(v_id, '[1, 3]'::jsonb);
  if jsonb_array_length(v_chosen) <> 2 or v_chosen #>> '{1,description}' <> 'Hosting' then
    raise exception 'chosen %', v_chosen;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
