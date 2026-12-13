import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";
import type { SubjectsConfig } from "../../../src/config/index.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const MINE = "44444444-4444-4444-8444-444444444444";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create table public.threads (
  id uuid primary key,
  organization_id uuid not null,
  owner_id uuid not null
);
`;

const SUBJECTS: SubjectsConfig = {
  thread: {
    table: "public.threads",
    idType: "uuid",
    permissions: { share: { owner: "owner_id" } },
  },
};

const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
insert into public.threads (id, organization_id, owner_id) values ('${MINE}', '${TENANT}', '${ALICE}');
`;

const AS_ALICE = `perform set_config('request.jwt.claims', '{"sub":"${ALICE}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${ALICE}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);`;

async function run(modules: AnyBlocksConfig, check: string): Promise<void> {
  const files = renderBlocks(["subjects", "share-links"], {
    modules,
    subjects: SUBJECTS,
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
      ALLOW,
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

describe("share link max_uses", { timeout: 60_000 }, () => {
  it("refuses max_uses on a links table without use_count", async () => {
    await expect(
      run(
        { "share-links": { columns: { links: { useCount: null } } } },
        `do $$
declare
  v_link jsonb;
  v_hint text;
begin
  ${AS_ALICE}
  begin
    v_link := better_supabase.create_share_link('${TENANT}', 'thread', '${MINE}', 'view', max_uses => 1);
    v_hint := 'none';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
  end;
  if v_hint is distinct from 'SHARE_MAX_USES_UNSUPPORTED' then
    raise exception 'a single-use link without use_count: % (second resolve %)', v_hint,
      better_supabase.resolve_share_link(v_link ->> 'token') is not null
        and better_supabase.resolve_share_link(v_link ->> 'token') is not null;
  end if;
  v_link := better_supabase.create_share_link('${TENANT}', 'thread', '${MINE}', 'view');
  if better_supabase.resolve_share_link(v_link ->> 'token') is null then
    raise exception 'a link without max_uses did not resolve';
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("spends a single-use link with use_count", async () => {
    await expect(
      run(
        {},
        `do $$
declare
  v_link jsonb;
begin
  ${AS_ALICE}
  v_link := better_supabase.create_share_link('${TENANT}', 'thread', '${MINE}', 'view', max_uses => 1);
  if better_supabase.resolve_share_link(v_link ->> 'token') is null
    or better_supabase.resolve_share_link(v_link ->> 'token') is not null then
    raise exception 'the single-use link did not resolve exactly once';
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });
});
