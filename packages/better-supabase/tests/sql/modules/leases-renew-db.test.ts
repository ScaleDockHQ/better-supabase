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
  renderBlocks(
    ["memberships", "permissions", "subjects", "assets", "ledger", "leases"],
    {},
  )
    .filter((file) => file.kind === "schema")
    .map((file) =>
      file.contents
        .replaceAll(
          /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
          "",
        )
        .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, ""),
    );

const LEASES: LiteLayout = { migrations: [ROLES, ...schemaOf()] };

const db = liteLayouts([LEASES]);

const TENANT = "00000000-0000-4000-8000-000000000001";

// Lease A runs January to July and lease B of the same unit from July on,
// both active. Renewing A past July overlaps B.
const fixture = `
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  insert into better_supabase.assets (tenant_id, kind, name)
    values ('${TENANT}', 'unit', 'Flat 2A') returning id into v_unit;
  insert into better_supabase.leases
    (tenant_id, unit_id, party_type, party_id, title, status, starts_on, ends_on, rent, currency)
    values ('${TENANT}', v_unit, 'customer', 'a', 'A', 'active', '2026-01-01', '2026-07-01', 100, 'EUR')
    returning id into v_a;
  insert into better_supabase.leases
    (tenant_id, unit_id, party_type, party_id, title, status, starts_on, ends_on, rent, currency)
    values ('${TENANT}', v_unit, 'customer', 'b', 'B', 'active', '2026-07-01', null, 100, 'EUR');`;

describe("renew_lease", () => {
  it("refuses a renewal that overlaps another active lease of the unit", async () => {
    await db.run(
      LEASES,
      `do $$
declare
  v_unit uuid;
  v_a uuid;
  v_hint text;
begin${fixture}
  begin
    perform better_supabase.renew_lease(v_a, '2026-12-31');
    raise exception 'expected LEASE_OVERLAP';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'LEASE_OVERLAP' then
      raise exception 'expected LEASE_OVERLAP, got % (%)', v_hint, sqlerrm;
    end if;
  end;
end $$;`,
    );
  });

  it("renews up to the day the next lease starts", async () => {
    await db.run(
      LEASES,
      `do $$
declare
  v_unit uuid;
  v_a uuid;
begin${fixture}
  update better_supabase.leases set ends_on = '2026-05-01' where id = v_a;
  if better_supabase.renew_lease(v_a, '2026-07-01') ->> 'endsOn' <> '2026-07-01' then
    raise exception 'the renewal did not move the end';
  end if;
end $$;`,
    );
  });
});
