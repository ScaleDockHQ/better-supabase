import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists extensions;
create or replace function extensions.digest(data text, type text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

async function run(check: string): Promise<void> {
  const files = renderBlocks(["invoices", "imports"], {
    modules: { queue: { options: { backend: "table" } } },
  });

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
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

const ITEM = (key: string, extra: string): string =>
  `{"key": "${key}", "data": {"number": "${key}", "issuedOn": "2024-03-01", "currency": "EUR", "direction": "purchase",
    "lines": [{"description": "Parts", "quantity": 1, "unitAmount": "5000"}]${extra}}}`;

describe("importing a purchase invoice", { timeout: 90_000 }, () => {
  it("takes supplierReference at the top level of the item and in attrs", async () => {
    await expect(
      run(`do $$
declare
  v_run uuid;
  v_out jsonb;
begin
  ${SERVICE}
  v_run := (better_supabase.start_import_run('${TENANT}', 'legacy', '{}'::jsonb) ->> 'id')::uuid;
  perform better_supabase.mark_import_running(v_run);
  v_out := better_supabase.import_upsert_batch(v_run, 'invoice', '[
    ${ITEM("P-1", `, "supplierReference": "SUP-001"`)},
    ${ITEM("P-2", `, "attrs": {"supplierReference": "SUP-002"}`)}
  ]'::jsonb);
  if jsonb_array_length(v_out -> 'errors') <> 0 then
    raise exception 'errors %', v_out -> 'errors';
  end if;
  if (select supplier_reference from better_supabase.invoices where identifier = 'P-1') is distinct from 'SUP-001' then
    raise exception 'top-level supplierReference was dropped: %', (select supplier_reference from better_supabase.invoices where identifier = 'P-1');
  end if;
  if (select supplier_reference from better_supabase.invoices where identifier = 'P-2') is distinct from 'SUP-002' then
    raise exception 'attrs supplierReference was dropped';
  end if;
  v_out := better_supabase.import_upsert_batch(v_run, 'invoice', '[
    ${ITEM("P-1", `, "supplierReference": "SUP-101", "update": "apply"`)}
  ]'::jsonb);
  if (select supplier_reference from better_supabase.invoices where identifier = 'P-1') is distinct from 'SUP-101' then
    raise exception 'an applied update kept the old supplierReference: %', v_out;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
