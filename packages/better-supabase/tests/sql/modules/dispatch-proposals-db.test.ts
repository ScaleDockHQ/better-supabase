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

const MODULES = [
  "memberships",
  "permissions",
  "organizations",
  "outbox",
  "dispatch",
];

describe("route proposals in Postgres", BOOT, () => {
  it("holds a proposal until a planner approves it, then saves the routes", async () => {
    const files = renderBlocks(MODULES);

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
  v_stops := (select jsonb_agg(jsonb_build_object('id', id, 'travelSeconds', 300 + n, 'travelMeters', 4000, 'arriveAt', '${DAY}T09:00:00Z') order by n)
    from unnest(array[v_ids[3], v_ids[1], v_ids[2]]) with ordinality as u(id, n));
  v_result := better_supabase.save_route_proposal('${TENANT}', '${DAY}',
    jsonb_build_array(jsonb_build_object('technicianId', '${TECH}', 'optimizer', 'nearest-neighbour', 'stops', v_stops)),
    jsonb_build_array(jsonb_build_object('workOrderId', v_ids[4], 'reason', 'no_location')), 'nearest-neighbour');
  assert v_result ->> 'status' = 'proposed', 'a new proposal is open';
  assert jsonb_array_length(v_result -> 'unassigned') = 1, 'the unassigned list is kept';
  assert better_supabase.technician_day('${TENANT}', '${DAY}', '${TECH}') ->> 'routeId' is null, 'nothing is planned before approval';
  assert (select count(*) from better_supabase.dispatch_routes) = 0, 'no route exists before approval';

  -- A second proposal supersedes the open one.
  v_route := better_supabase.save_route_proposal('${TENANT}', '${DAY}', '[]', '[]');
  assert better_supabase.get_route_proposal((v_result ->> 'id')::uuid) ->> 'status' = 'superseded', 'the older proposal is superseded';
  assert jsonb_array_length(better_supabase.list_route_proposals('${TENANT}', '{"status": "proposed"}')) = 1;
  begin
    perform better_supabase.decide_route_proposal((v_result ->> 'id')::uuid, true);
    raise exception 'a superseded proposal can be approved';
  exception when others then
    assert sqlerrm like '%no longer open%', sqlerrm;
  end;

  -- Rejecting leaves the board alone.
  v_route := better_supabase.decide_route_proposal((v_route ->> 'id')::uuid, false, 'not today');
  assert v_route ->> 'status' = 'rejected' and v_route ->> 'decisionNote' = 'not today' and v_route ->> 'decidedAt' is not null;

  -- Approving saves the route, fixed by hand.
  v_result := better_supabase.save_route_proposal('${TENANT}', '${DAY}',
    jsonb_build_array(jsonb_build_object('technicianId', '${TECH}', 'optimizer', 'nearest-neighbour', 'stops', v_stops)),
    '[]', 'nearest-neighbour');
  v_result := better_supabase.decide_route_proposal((v_result ->> 'id')::uuid, true);
  assert v_result ->> 'status' = 'approved', 'approved';
  v_result := better_supabase.technician_day('${TENANT}', '${DAY}', '${TECH}');
  assert v_result ->> 'source' = 'manual' and v_result ->> 'optimizer' = 'nearest-neighbour', 'approved routes are fixed';
  assert (v_result #>> '{stops,0,workOrder,id}')::uuid = v_ids[3], 'the proposed order is kept';
  assert (v_result #>> '{stops,0,travelSeconds}')::integer = 301, 'travel is stored per stop';
  v_result := better_supabase.optimize_dispatch_route('${TENANT}', '${TECH}', '${DAY}', v_stops, 'nearest-neighbour', true);
  assert (v_result ->> 'skipped')::boolean, 'a re-plan leaves an approved route alone';
`),
      ],
    });

    expect(stack.url).not.toBe("");
  });

  it("refuses malformed proposals and stops that are not the technician's", async () => {
    const files = renderBlocks(MODULES);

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
  begin
    perform better_supabase.save_route_proposal('${TENANT}', '${DAY}', '[{"technicianId": "x", "stops": []}]');
    raise exception 'a bad technician id was accepted';
  exception when others then
    assert sqlerrm like '%technicianId%', sqlerrm;
  end;
  begin
    perform better_supabase.save_route_proposal('${TENANT}', '${DAY}', '[]', ('[{"workOrderId": "' || v_ids[1] || '"}]')::jsonb);
    raise exception 'a missing reason was accepted';
  exception when others then
    assert sqlerrm like '%reason%', sqlerrm;
  end;
  v_result := better_supabase.save_route_proposal('${TENANT}', '${DAY}',
    jsonb_build_array(jsonb_build_object('technicianId', '${OWNER}', 'stops', jsonb_build_array(jsonb_build_object('id', v_ids[1])))));
  begin
    perform better_supabase.decide_route_proposal((v_result ->> 'id')::uuid, true);
    raise exception 'a stop of another technician was accepted';
  exception when others then
    assert sqlerrm like '%live work order of this technician%', sqlerrm;
  end;
  assert better_supabase.get_route_proposal((v_result ->> 'id')::uuid) ->> 'status' = 'proposed', 'a failed approval leaves the proposal open';
`),
      ],
    });

    expect(stack.url).not.toBe("");
  });
});
