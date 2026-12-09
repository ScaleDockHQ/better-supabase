import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ANN = "22222222-2222-4222-8222-222222222222";
const BEN = "33333333-3333-4333-8333-333333333333";
const STAFF = "44444444-4444-4444-8444-444444444444";

const STUB = `
do $$
declare r text;
begin
  foreach r in array array['anon', 'authenticated', 'service_role', 'supabase_auth_admin'] loop
    if not exists (select 1 from pg_roles where rolname = r) then
      execute format('create role %I', r);
    end if;
  end loop;
end;
$$;
create schema if not exists auth;
create or replace function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('request.jwt.claims', true)::jsonb ->> 'sub', '')::uuid $$;
create or replace function auth.jwt() returns jsonb language sql stable as
  $$ select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb $$;
create table if not exists auth.users (id uuid primary key);
`;

const SEED = `
insert into auth.users (id) values ('${ANN}'), ('${BEN}'), ('${STAFF}') on conflict do nothing;
insert into better_supabase.organizations (id, name, slug) values ('${TENANT}', 'Acme', 'acme');
insert into better_supabase.memberships (organization_id, user_id, role) values
  ('${TENANT}', '${ANN}', 'owner'), ('${TENANT}', '${BEN}', 'member');
`;

const as = (claims: string): string =>
  `perform set_config('request.jwt.claims', '${claims}', true);`;

const expectHint = (call: string, hint: string): string => `
  begin
    ${call};
    raise exception 'expected ${hint}';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then
      raise exception 'expected ${hint}, got % (%)', v_hint, sqlerrm;
    end if;
  end;`;

async function run(modules: AnyBlocksConfig, check: string): Promise<void> {
  const files = renderBlocks(["organizations"], { modules });

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      STUB,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) =>
          file.contents.replace(
            /(create table "better_supabase"\."organizations" \([\s\S]*?\n\);\n)/u,
            '$1alter table "better_supabase"."organizations" add column website text;\n',
          ),
        ),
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

const MODULES: AnyBlocksConfig = {
  organizations: {
    options: { attributes: ["website"], hookAttributes: ["plan"] },
  },
};

describe("organization attributes", { timeout: 120_000 }, () => {
  it("refuses an attrs key that is neither a column nor a hook attribute, and stores the rest", async () => {
    await expect(
      run(
        MODULES,
        `do $$
declare
  v_hint text;
  v_org uuid;
begin
  ${as(`{"sub":"${ANN}","role":"authenticated"}`)}
  ${expectHint(`perform better_supabase.update_organization('${TENANT}', '{"website":"https://acme.test","checkout_auto_print":true}')`, "ORGANIZATION_ATTRIBUTE_UNKNOWN")}
  begin
    perform better_supabase.update_organization('${TENANT}', '{"zeta":1,"alpha":2}');
  exception when others then
    if sqlerrm <> 'Unknown organization attributes: alpha, zeta' then
      raise exception 'the error names %', sqlerrm;
    end if;
  end;
  if (select website from better_supabase.organizations where id = '${TENANT}') is not null then
    raise exception 'a refused update stored the website';
  end if;
  perform better_supabase.update_organization('${TENANT}', '{"name":"Acme BV","website":"https://acme.test","plan":"pro"}');
  if (select website from better_supabase.organizations where id = '${TENANT}') <> 'https://acme.test' then
    raise exception 'the website was not stored';
  end if;
  ${expectHint(`perform better_supabase.create_organization('{"name":"Beta","slug":"beta","colour":"red"}')`, "ORGANIZATION_ATTRIBUTE_UNKNOWN")}
  ${as('{"role":"service_role"}')}
  v_org := better_supabase.create_organization('{"name":"Gamma","slug":"gamma","owner_id":"${BEN}","website":"https://gamma.test"}');
  if v_org is null then
    raise exception 'the service role could not create with owner_id';
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });
});
