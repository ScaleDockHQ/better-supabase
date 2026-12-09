import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "00000000-0000-4000-8000-000000000001";
const ADA = "11111111-1111-4111-8111-111111111111";
const BOB = "22222222-2222-4222-8222-222222222222";
const CY = "33333333-3333-4333-8333-333333333333";
const DEE = "44444444-4444-4444-8444-444444444444";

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
create table if not exists auth.users (id uuid primary key, email text, raw_user_meta_data jsonb default '{}');
`;

const BLOCKS: AnyBlocksConfig = {
  memberships: { columns: { memberships: { disabledAt: "disabled_at" } } },
  profiles: {
    options: {
      privateColumns: ["email"],
      emailReadPermission: "members.read_emails",
      readPolicy: { members: false, platform: "platform.profiles" },
    },
  },
};

// Like an app policy that lets co-members read each other's profile, and an
// access model where only Ada holds members.read_emails, Cy is suspended and
// Dee is platform staff outside the organization.
const SEED = `
create policy app_peers_read on better_supabase.profiles for select to authenticated using (true);
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$
  select permission <> 'members.read_emails' or auth.uid() = '${ADA}'::uuid
$$;
create or replace function better_supabase.is_platform(permission text)
returns boolean language sql stable as $$
  select permission = 'platform.profiles' and auth.uid() = '${DEE}'::uuid
$$;
insert into auth.users (id, email) values
  ('${ADA}', 'ada@example.com'), ('${BOB}', 'bob@example.com'),
  ('${CY}', 'cy@example.com'), ('${DEE}', 'dee@example.com');
insert into better_supabase.profiles (id, email, username) values
  ('${ADA}', 'ada@example.com', 'ada'), ('${BOB}', 'bob@example.com', 'bob'),
  ('${CY}', 'cy@example.com', 'cyd'), ('${DEE}', 'dee@example.com', 'dee')
  on conflict (id) do update set email = excluded.email;
insert into better_supabase.memberships (organization_id, user_id, role, disabled_at) values
  ('${TENANT}', '${ADA}', 'member', null), ('${TENANT}', '${BOB}', 'member', null),
  ('${TENANT}', '${CY}', 'member', now());
`;

const as = (user: string): string =>
  `perform set_config('request.jwt.claims', '{"sub":"${user}","role":"authenticated"}', true);
  perform set_config('role', 'authenticated', true);`;

async function run(blocks: AnyBlocksConfig, check: string): Promise<void> {
  const files = renderBlocks(["memberships", "permissions", "profiles"], {
    modules: blocks,
  });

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

describe("profiles private columns", { timeout: 120_000 }, () => {
  it("hides a colleague's email, keeps the caller's own and lets a permitted caller, platform staff and the service role read every member's email", async () => {
    await expect(
      run(
        BLOCKS,
        `do $$
declare
  v_hint text;
  v_emails jsonb;
begin
  ${as(BOB)}
  if (select count(*) from better_supabase.profiles p where p.username = 'ada') <> 1 then
    raise exception 'Bob can''t read Ada''s public columns';
  end if;
  begin
    perform p.email from better_supabase.profiles p where p.id = '${ADA}';
    raise exception 'Bob read Ada''s email';
  exception when insufficient_privilege then
    null;
  end;
  if better_supabase.my_profile() ->> 'email' is distinct from 'bob@example.com' then
    raise exception 'Bob can''t read his own email';
  end if;
  begin
    perform better_supabase.profile_emails('${TENANT}');
    raise exception 'Bob read the members'' emails';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'PROFILE_FORBIDDEN' then
      raise exception 'expected PROFILE_FORBIDDEN, got % (%)', v_hint, sqlerrm;
    end if;
  end;
  ${as(ADA)}
  v_emails := better_supabase.profile_emails('${TENANT}');
  if v_emails <> jsonb_build_array(
    jsonb_build_object('userId', '${ADA}', 'email', 'ada@example.com', 'disabled', false),
    jsonb_build_object('userId', '${BOB}', 'email', 'bob@example.com', 'disabled', false),
    jsonb_build_object('userId', '${CY}', 'email', 'cy@example.com', 'disabled', true)
  ) then
    raise exception 'Ada reads %', v_emails;
  end if;
  ${as(DEE)}
  if jsonb_array_length(better_supabase.profile_emails('${TENANT}')) <> 3 then
    raise exception 'platform staff can''t read the members'' emails';
  end if;
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('role', 'service_role', true);
  if jsonb_array_length(better_supabase.profile_emails('${TENANT}')) <> 3 then
    raise exception 'the service role can''t read the members'' emails';
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("grants the whole row when no column is private", () => {
    const sql = renderBlocks(["profiles"], { modules: {} })
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toContain(
      'grant select on "better_supabase"."profiles" to authenticated;',
    );
    expect(sql).not.toContain("profile_emails");
  });

  it("refuses a private column the table lacks", () => {
    expect(() =>
      renderBlocks(["profiles"], {
        modules: { profiles: { options: { privateColumns: ["phone"] } } },
      }),
    ).toThrow(/is not a column of the profiles table/u);
  });
});
