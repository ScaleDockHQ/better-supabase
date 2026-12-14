import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OWNER = "22222222-2222-4222-8222-222222222222";
const TECH = "33333333-3333-4333-8333-333333333333";
const DAY = "2030-01-07";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists extensions;
create function extensions.gen_random_bytes(n integer) returns bytea
language sql volatile as $$ select decode(md5(random()::text), 'hex') $$;
create function extensions.digest(data text, type text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
`;

const SEED = `
insert into auth.users (id) values ('${OWNER}'), ('${TECH}');
insert into better_supabase.organizations (id, name, slug) values ('${TENANT}', 'Acme', 'acme');
insert into better_supabase.memberships (organization_id, user_id, role) values
  ('${TENANT}', '${OWNER}', 'owner'), ('${TENANT}', '${TECH}', 'member');
`;

const BOOT = { timeout: 60_000 };

/** Runs plpgsql as the owner, who holds dispatch.manage. */
const asOwner = (body: string): string => `
do $$
declare
  v_order jsonb;
  v_ids uuid[] := '{}';
  v_route jsonb;
  v_result jsonb;
  v_stops jsonb;
begin
  perform set_config('request.jwt.claims', '{"sub":"${OWNER}","role":"authenticated","tenant_id":"${TENANT}"}', true);
  perform set_config('request.jwt.claim.sub', '${OWNER}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  for i in 0..4 loop
    v_order := better_supabase.create_work_order('${TENANT}', 'Job ' || i, null, 'normal', null, null, null, null, null, null,
      '${TECH}', ('${DAY}T0' || (8 + i * 2)::text || ':00:00Z')::timestamptz, null);
    v_ids := v_ids || (v_order ->> 'id')::uuid;
  end loop;
${body}
end;
$$;
`;

describe("work order phases and dependencies in Postgres", BOOT, () => {
  it("stores phases and refuses a dependency loop", async () => {
    const files = renderBlocks([
      "memberships",
      "permissions",
      "organizations",
      "outbox",
      "dispatch",
    ]);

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
        SEED,
        asOwner(`
  v_result := better_supabase.save_work_order_phases(v_ids[1], jsonb_build_array(
    jsonb_build_object('label', 'Strip', 'hours', 6), jsonb_build_object('label', 'Fit', 'hours', 10.5, 'resourceId', '${TECH}')));
  assert jsonb_array_length(v_result) = 2 and v_result -> 1 ->> 'hours' = '10.50', 'phases are stored in order';
  begin
    perform better_supabase.save_work_order_phases(v_ids[1], jsonb_build_array(jsonb_build_object('label', 'Bad', 'hours', 0)));
    assert false, 'zero hours must fail';
  exception when others then
    assert sqlstate <> 'P0004', sqlerrm;
  end;
  assert jsonb_array_length(better_supabase.get_work_order_plan_inputs('${TENANT}') -> 'phases') = 2, 'a failed save keeps the old phases';

  v_result := better_supabase.set_work_order_dependency(v_ids[2], v_ids[1], 'shift');
  assert v_result ->> 'behavior' = 'shift', 'dependency stored';
  perform better_supabase.set_work_order_dependency(v_ids[3], v_ids[2]);
  begin
    perform better_supabase.set_work_order_dependency(v_ids[1], v_ids[3]);
    assert false, 'a loop must fail';
  exception when others then
    declare v_hint text;
    begin
      get stacked diagnostics v_hint = pg_exception_hint;
      assert v_hint = 'DISPATCH_WORK_ORDER_DEPENDENCY_LOOP', coalesce(v_hint, sqlerrm);
    end;
  end;
  perform better_supabase.set_work_order_dependency(v_ids[3], v_ids[2], 'hold');
  assert (select count(*) from jsonb_array_elements(better_supabase.get_work_order_plan_inputs('${TENANT}') -> 'dependencies') d where d ->> 'behavior' = 'hold') = 1, 'upsert changes the behavior';
  assert better_supabase.remove_work_order_dependency(v_ids[3], v_ids[2]), 'removes it';
  assert not better_supabase.remove_work_order_dependency(v_ids[3], v_ids[2]), 'and only once';
`),
      ],
    });

    expect(stack.url).not.toBe("");
  });
});
