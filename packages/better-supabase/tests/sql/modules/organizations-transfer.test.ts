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
        .map((file) => file.contents),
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

const role = (user: string): string =>
  `(select role::text from better_supabase.memberships where organization_id = '${TENANT}' and user_id = '${user}')`;

describe("transfer_ownership_for", { timeout: 120_000 }, () => {
  it("lets the service role hand ownership on and demotes the owner at once", async () => {
    await expect(
      run(
        {},
        `do $$
declare
  v_hint text;
begin
  ${as('{"role":"service_role"}')}
  ${expectHint(`perform better_supabase.transfer_ownership_for('${TENANT}', '${BEN}', ' ')`, "ORGANIZATION_REASON_REQUIRED")}
  if not better_supabase.transfer_ownership_for('${TENANT}', '${BEN}', 'The owner left the company') then
    raise exception 'the transfer returned false';
  end if;
  if ${role(BEN)} <> 'owner' or ${role(ANN)} <> 'admin' then
    raise exception 'Ben is %, Ann is %', ${role(BEN)}, ${role(ANN)};
  end if;
  set constraints all immediate;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("refuses members and owners, and lets platform staff with the key transfer", async () => {
    await expect(
      run(
        {
          organizations: {
            permissions: { transferOwnershipPlatform: "platform.support" },
          },
        },
        `create or replace function better_supabase.is_platform(permission text)
returns boolean language sql stable as $$
  select auth.uid() = '${STAFF}'::uuid and permission = 'platform.support'
$$;
do $$
declare
  v_hint text;
begin
  ${as(`{"sub":"${ANN}","role":"authenticated"}`)}
  ${expectHint(`perform better_supabase.transfer_ownership_for('${TENANT}', '${BEN}', 'Mine to give')`, "ORGANIZATION_FORBIDDEN")}
  ${as(`{"sub":"${STAFF}","role":"authenticated"}`)}
  perform better_supabase.transfer_ownership_for('${TENANT}', '${BEN}', 'Support ticket 42', 'member');
  if ${role(BEN)} <> 'owner' or ${role(ANN)} <> 'member' then
    raise exception 'Ben is %, Ann is %', ${role(BEN)}, ${role(ANN)};
  end if;
  set constraints all immediate;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("refuses the owner role as former_role and runs after_member_change for every changed member", async () => {
    await expect(
      run(
        {},
        `create table public.member_changes (member uuid, kind text);
create or replace function public.after_member_change(organization uuid, member uuid, kind text)
returns void language sql as $$
  insert into public.member_changes values (member, kind)
$$;
do $$
declare
  v_hint text;
begin
  ${as('{"role":"service_role"}')}
  ${expectHint(`perform better_supabase.transfer_ownership_for('${TENANT}', '${BEN}', 'Handover', 'owner')`, "ORGANIZATION_FORMER_ROLE_OWNER")}
  perform better_supabase.transfer_ownership_for('${TENANT}', '${BEN}', 'Handover');
  if (select array_agg(member::text || ':' || kind order by kind) from public.member_changes)
    <> array['${BEN}:owner', '${ANN}:role'] then
    raise exception 'changes %', (select array_agg(member::text || ':' || kind) from public.member_changes);
  end if;
  set constraints all immediate;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("locks the memberships and grants the function to the service role alone without the platform key", () => {
    const sql = (modules: AnyBlocksConfig): string =>
      renderBlocks(["organizations"], { modules })
        .map((file) => file.contents)
        .join("\n");

    const plain = sql({});

    expect(plain).toMatch(
      /perform 1 from "better_supabase"\."memberships" m where m\."organization_id" = organization order by m\."user_id" for update;/u,
    );
    expect(plain).toMatch(
      /revoke execute on function "better_supabase"\."transfer_ownership_for"\([^)]*\) from public, anon, authenticated;/u,
    );
    expect(
      sql({
        organizations: {
          permissions: { transferOwnershipPlatform: "platform.support" },
        },
      }),
    ).toMatch(
      /grant execute on function "better_supabase"\."transfer_ownership_for"\([^)]*\) to authenticated, service_role;/u,
    );
  });
});

describe("transfer_ownership guards", { timeout: 120_000 }, () => {
  const now = "extract(epoch from now())::bigint";

  const claims = (user: string, age: string): string =>
    `perform set_config('request.jwt.claims', jsonb_build_object('sub', '${user}', 'role', 'authenticated', 'amr', jsonb_build_array(jsonb_build_object('method', 'password', 'timestamp', ${now} - ${age})))::text, true);`;

  it("refuses a new owner without an allowed role and accepts an admin", async () => {
    await expect(
      run(
        { organizations: { options: { transferOwnershipRoles: ["admin"] } } },
        `do $$
declare
  v_hint text;
begin
  ${claims(ANN, "0")}
  ${expectHint(`perform better_supabase.transfer_ownership('${TENANT}', '${BEN}')`, "ORGANIZATION_NEW_OWNER_ROLE")}
  update better_supabase.memberships set role = 'admin' where organization_id = '${TENANT}' and user_id = '${BEN}';
  ${claims(ANN, "0")}
  perform better_supabase.transfer_ownership('${TENANT}', '${BEN}');
  if ${role(BEN)} <> 'owner' or ${role(ANN)} <> 'admin' then
    raise exception 'Ben is %, Ann is %', ${role(BEN)}, ${role(ANN)};
  end if;
  set constraints all immediate;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("refuses a caller who signed in too long ago or without an amr timestamp", async () => {
    await expect(
      run(
        {
          organizations: {
            options: { transferOwnershipSignedInWithin: "10 minutes" },
          },
        },
        `do $$
declare
  v_hint text;
begin
  ${claims(ANN, "601")}
  ${expectHint(`perform better_supabase.transfer_ownership('${TENANT}', '${BEN}')`, "ORGANIZATION_REAUTHENTICATION_REQUIRED")}
  ${as(`{"sub":"${ANN}","role":"authenticated","amr":["pwd"]}`)}
  ${expectHint(`perform better_supabase.transfer_ownership('${TENANT}', '${BEN}')`, "ORGANIZATION_REAUTHENTICATION_REQUIRED")}
  ${claims(ANN, "60")}
  perform better_supabase.transfer_ownership('${TENANT}', '${BEN}');
  if ${role(BEN)} <> 'owner' then
    raise exception 'Ben is %', ${role(BEN)};
  end if;
  set constraints all immediate;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("runs before_ownership_transfer, which can refuse the transfer", async () => {
    await expect(
      run(
        {},
        `create or replace function public.before_ownership_transfer(organization uuid, new_owner uuid, former_role text)
returns void language plpgsql as $$
begin
  raise exception 'not today' using errcode = '42501', hint = 'APP_TRANSFER_BLOCKED';
end;
$$;
do $$
declare
  v_hint text;
begin
  ${claims(ANN, "0")}
  ${expectHint(`perform better_supabase.transfer_ownership('${TENANT}', '${BEN}')`, "APP_TRANSFER_BLOCKED")}
  ${as('{"role":"service_role"}')}
  ${expectHint(`perform better_supabase.transfer_ownership_for('${TENANT}', '${BEN}', 'Handover')`, "APP_TRANSFER_BLOCKED")}
  if ${role(BEN)} <> 'member' then
    raise exception 'Ben is %', ${role(BEN)};
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("renders no guard without the options", () => {
    const sql = renderBlocks(["organizations"], {})
      .map((file) => file.contents)
      .join("\n");

    expect(sql).not.toContain("ORGANIZATION_NEW_OWNER_ROLE");
    expect(sql).not.toContain("ORGANIZATION_REAUTHENTICATION_REQUIRED");
  });

  it("refuses a sign-in window that is not a positive interval", () => {
    for (const within of [
      "0 minutes",
      "ten minutes",
      "10 minutes'; drop",
      "5",
    ]) {
      expect(() =>
        renderBlocks(["organizations"], {
          modules: {
            organizations: {
              options: { transferOwnershipSignedInWithin: within },
            },
          },
        }),
      ).toThrow(/transferOwnershipSignedInWithin must be a positive interval/u);
    }
  });
});
