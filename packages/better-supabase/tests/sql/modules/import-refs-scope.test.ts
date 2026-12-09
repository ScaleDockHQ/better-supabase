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

// Two app targets: a child names its parent by the parent's external key.
const TARGETS = `
create table public.parents (id uuid primary key default gen_random_uuid(), scope text not null, key text not null);
create table public.children (id uuid primary key default gen_random_uuid(), key text not null, parent_id uuid);
create function public.import_parent(run uuid, item jsonb, subject_id text) returns jsonb
language sql security definer set search_path = '' as $$
  insert into public.parents (scope, key) values (coalesce(item ->> 'scope', ''), item ->> 'key')
  returning jsonb_build_object('subjectId', id);
$$;
create function public.import_child(run uuid, item jsonb, subject_id text) returns jsonb
language sql security definer set search_path = '' as $$
  insert into public.children (key, parent_id) values (item ->> 'key', (item -> 'resolved' ->> 'parent')::uuid)
  returning jsonb_build_object('subjectId', id);
$$;`;

async function run(check: string): Promise<void> {
  const files = renderBlocks(["imports"], {
    modules: {
      queue: { options: { backend: "table" } },
      imports: {
        options: {
          targets: {
            parent: { subjectType: "parent", write: "public.import_parent" },
            child: {
              subjectType: "child",
              write: "public.import_child",
              refs: { parent: "parent" },
            },
          },
        },
      },
    },
  });

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      ROLES,
      TARGETS,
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

describe("a ref in a scoped import", { timeout: 90_000 }, () => {
  it("resolves to the record of the item's own scope", async () => {
    await expect(
      run(`do $$
declare
  v_run uuid;
begin
  ${SERVICE}
  v_run := (better_supabase.start_import_run('${TENANT}', 'legacy', '{}'::jsonb) ->> 'id')::uuid;
  perform better_supabase.mark_import_running(v_run);
  perform better_supabase.import_upsert_batch(v_run, 'parent',
    '[{"key": "K", "scope": "A", "data": {}}, {"key": "K", "scope": "B", "data": {}}]'::jsonb);
  perform better_supabase.import_upsert_batch(v_run, 'child',
    '[{"key": "C-A", "scope": "A", "data": {}, "refs": {"parent": "K"}},
      {"key": "C-B", "scope": "B", "data": {}, "refs": {"parent": "K"}}]'::jsonb);
  if exists (
    select 1 from public.children c left join public.parents p on p.id = c.parent_id
    where p.scope is distinct from right(c.key, 1)
  ) then
    raise exception 'a child links to the parent of another scope: %',
      (select jsonb_agg(jsonb_build_object('child', c.key, 'parentScope', p.scope))
       from public.children c left join public.parents p on p.id = c.parent_id);
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
