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

describe("dispatch routes in Postgres", BOOT, () => {
  it("keeps a manual order over the optimizer until it is re-run", async () => {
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
  -- A manual plan is manual, and an automatic re-plan skips it.
  v_route := better_supabase.plan_dispatch_route('${TENANT}', '${TECH}', '${DAY}', v_ids);
  v_result := better_supabase.technician_day('${TENANT}', '${DAY}', '${TECH}');
  assert v_result ->> 'source' = 'manual', 'plan_dispatch_route marks the route manual';
  v_result := better_supabase.optimize_dispatch_route('${TENANT}', '${TECH}', '${DAY}',
    (select jsonb_agg(jsonb_build_object('id', id)) from unnest(v_ids) id), 'nearest-neighbour', true);
  assert (v_result ->> 'skipped')::boolean, 'a re-plan leaves a manual route alone';

  -- The explicit run plans it, with travel per stop.
  v_result := better_supabase.optimize_dispatch_route('${TENANT}', '${TECH}', '${DAY}',
    (select jsonb_agg(jsonb_build_object('id', id, 'travelSeconds', 600 + n * 60, 'travelMeters', 5000, 'arriveAt', '${DAY}T09:00:00Z') order by n)
       from unnest(array[v_ids[5], v_ids[4], v_ids[3], v_ids[2], v_ids[1]]) with ordinality as u(id, n)),
    'openrouteservice', false);
  assert not (v_result ->> 'skipped')::boolean, 'an explicit run plans the route';
  v_result := better_supabase.technician_day('${TENANT}', '${DAY}', '${TECH}');
  assert v_result ->> 'source' = 'optimizer' and v_result ->> 'optimizer' = 'openrouteservice', 'the route is the optimizer''s';
  assert (v_result #>> '{stops,0,workOrder,id}')::uuid = v_ids[5], 'the planned order is kept';
  assert (v_result #>> '{stops,0,travelSeconds}')::integer = 660, 'travel time is stored per stop';
  assert (v_result #>> '{stops,0,travelMeters}')::integer = 5000, 'travel distance is stored per stop';

  -- Cancelling the third stop and re-planning the rest drops it.
  perform better_supabase.set_work_order_status(v_ids[3], 'cancelled', 'no access');
  v_result := better_supabase.optimize_dispatch_route('${TENANT}', '${TECH}', '${DAY}',
    (select jsonb_agg(jsonb_build_object('id', id, 'travelSeconds', 300) order by n)
       from unnest(array[v_ids[1], v_ids[2], v_ids[4], v_ids[5]]) with ordinality as u(id, n)),
    'nearest-neighbour', true);
  assert not (v_result ->> 'skipped')::boolean, 'a re-plan of an optimizer route runs';
  v_result := better_supabase.technician_day('${TENANT}', '${DAY}', '${TECH}');
  assert jsonb_array_length(v_result -> 'stops') = 4, 'the cancelled job is off the route';

  -- Ordering by hand again takes the route back from the optimizer.
  v_route := better_supabase.plan_dispatch_route('${TENANT}', '${TECH}', '${DAY}', array[v_ids[5], v_ids[4]]);
  v_result := better_supabase.technician_day('${TENANT}', '${DAY}', '${TECH}');
  assert v_result ->> 'source' = 'manual' and (v_result #>> '{stops,0,travelSeconds}') is null, 'a manual order clears the plan';
  assert (select count(*) from better_supabase.outbox_events where type = 'dispatch_route.planned' and payload ->> 'source' = 'optimizer') = 2;
`),
      ],
    });

    expect(stack.url).not.toBe("");
  });
});
