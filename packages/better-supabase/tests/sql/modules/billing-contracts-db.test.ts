import { describe, it } from "vitest";

import type { LiteLayout } from "../../support/lite-layouts.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const ROLES = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

const schemaOf = (): readonly string[] =>
  renderBlocks(["memberships", "permissions", "partners", "billing"], {
    modules: {
      billing: {
        options: {
          contracts: { maxDiscountBps: { partner: 2000, platform: null } },
          partnerCommission: {},
        },
      },
    },
  })
    .filter((file) => file.kind === "schema")
    .map((file) =>
      file.contents
        .replaceAll(
          /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
          "",
        )
        .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, ""),
    );

const BILLING: LiteLayout = { migrations: [ROLES, ...schemaOf()] };

const db = liteLayouts([BILLING]);

const check = (body: string): string => `do $$
declare
  v_hint text;
  v_count int;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
${body}
end $$;`;

describe("billing contracts and partner commission", () => {
  it("refuses a status change for a commission entry that does not exist", async () => {
    await db.run(
      BILLING,
      check(`
  begin
    perform better_supabase.set_partner_commission_status(gen_random_uuid(), 'paid');
    raise exception 'expected BILLING_COMMISSION_MISSING';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'BILLING_COMMISSION_MISSING' then
      raise exception 'expected BILLING_COMMISSION_MISSING, got % (%)', v_hint, sqlerrm;
    end if;
  end;`),
    );
  });

  it("locks its tables with RLS and pins the search path of its functions", async () => {
    await db.run(
      BILLING,
      check(`
  select count(*) into v_count from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'better_supabase'
    and c.relname in ('billing_contracts', 'partner_commission_rates', 'partner_commission_entries')
    and c.relrowsecurity;
  if v_count <> 3 then
    raise exception '% of the 3 tables have RLS on', v_count;
  end if;

  select count(*) into v_count from information_schema.role_table_grants
  where table_schema = 'better_supabase'
    and table_name in ('billing_contracts', 'partner_commission_rates', 'partner_commission_entries')
    and grantee in ('anon', 'authenticated', 'PUBLIC');
  if v_count <> 0 then
    raise exception 'client roles hold % grants on the tables', v_count;
  end if;

  select count(*) into v_count from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'better_supabase'
    and p.proname in ('billing_discount_within_cap', 'billing_contracts_cap', 'partner_commission_entries_guard')
    and not coalesce(p.proconfig @> array['search_path=""'], false);
  if v_count <> 0 then
    raise exception '% functions have no fixed search_path', v_count;
  end if;`),
    );
  });
});
