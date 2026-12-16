import { describe, expect, it } from "vitest";

import type { LiteLayout } from "../../support/lite-layouts.ts";

import { moduleBody, renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const modules = { credentials: { options: { certificates: true } } } as const;

// PGlite has no Vault extension; this has its names and behaviour.
const VAULT = `
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;
create schema if not exists vault;
create table vault.secrets (id uuid primary key default gen_random_uuid(), name text unique, description text, secret text);
create view vault.decrypted_secrets as select *, secret as decrypted_secret from vault.secrets;
create function vault.create_secret(new_secret text, new_name text, new_description text) returns uuid language sql as $$
  insert into vault.secrets (secret, name, description) values (new_secret, new_name, new_description) returning id $$;
create function vault.update_secret(secret_id uuid, new_secret text) returns void language sql as $$
  update vault.secrets set secret = new_secret where id = secret_id $$;`;

const LAYOUT: LiteLayout = {
  migrations: [
    VAULT,
    ...renderBlocks(["credentials"], { modules })
      .filter((file) => file.kind === "schema")
      .map((file) =>
        file.contents.replaceAll(/^create extension[^;]*vault[^;]*;$/gimu, ""),
      ),
  ],
  seed: [],
};

const db = liteLayouts([LAYOUT]);

const details = (validTo: string): string =>
  `'{"subject":"CN=a","issuer":"CN=ca","serialNumber":"0A","fingerprint":"FF","validFrom":"2026-01-01T00:00:00Z","validTo":"${validTo}"}'`;

describe("credentials with certificates", { timeout: 60_000 }, () => {
  it("lists certificates by expiry and forgets a replaced or deleted one", async () => {
    await db.run(
      LAYOUT,
      `do $$
declare v_list jsonb;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform better_supabase.credential_certificate_set('vault', 'tenant/org-1/bank', 'k1', ${details("2028-01-01T00:00:00Z")});
  perform better_supabase.credential_certificate_set('vault', 'tenant/org-1/bank', 'k2', ${details("2027-01-01T00:00:00Z")});
  perform better_supabase.credential_certificate_set('vault', 'tax', 'k3', ${details("2026-02-01T00:00:00Z")});
  if better_supabase.credential_get('vault', 'tenant/org-1/bank') <> 'k2' then raise exception 'not replaced'; end if;
  v_list := better_supabase.credential_certificates('vault');
  if v_list #>> '{0,secret}' <> 'tax' or v_list #>> '{1,secret}' <> 'bank' or v_list #>> '{1,tenant}' <> 'org-1' or jsonb_array_length(v_list) <> 2 then
    raise exception 'list: %', v_list;
  end if;
  if v_list::text like '%k2%' then raise exception 'the key is listed'; end if;
  if jsonb_array_length(better_supabase.credential_certificates('vault', 'org-1')) <> 1
    or jsonb_array_length(better_supabase.credential_certificates('vault', 'org-2')) <> 0
    or jsonb_array_length(better_supabase.credential_certificates('vault', null, '2026-06-01')) <> 1 then
    raise exception 'filters';
  end if;
  perform better_supabase.credential_set('vault', 'tax', 'token');
  perform better_supabase.credential_delete('vault', 'tenant/org-1/bank');
  if exists (select 1 from better_supabase.credential_certificates) then raise exception 'details are left'; end if;
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"33333333-3333-4333-8333-333333333333"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  begin
    perform better_supabase.credential_certificates('vault');
    raise exception 'a member listed certificates';
  exception when insufficient_privilege then null;
  end;
end $$;`,
    );
  });

  it("adds nothing without the option", () => {
    expect(moduleBody("credentials")).not.toContain("credential_certificates");
  });
});
