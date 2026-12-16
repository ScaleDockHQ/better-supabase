import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OWNER = "22222222-2222-4222-8222-222222222222";
const PLANNER = "33333333-3333-4333-8333-333333333333";
const NORTH = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const SOUTH = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const NORTH_MACHINE = "c1c1c1c1-c1c1-41c1-81c1-c1c1c1c1c1c1";
const SOUTH_MACHINE = "c2c2c2c2-c2c2-42c2-82c2-c2c2c2c2c2c2";

const PRELUDE = `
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
create table public.machines (id uuid primary key, organization_id uuid not null, depot_id uuid);
alter table public.machines enable row level security;
`;

const SEED = `
insert into auth.users (id) values ('${OWNER}'), ('${PLANNER}');
insert into better_supabase.organizations (id, name, slug) values ('${TENANT}', 'Acme', 'acme');
insert into better_supabase.memberships (organization_id, user_id, role) values
  ('${TENANT}', '${OWNER}', 'owner'), ('${TENANT}', '${PLANNER}', 'admin');
insert into public.machines values ('${NORTH_MACHINE}', '${TENANT}', '${NORTH}'), ('${SOUTH_MACHINE}', '${TENANT}', '${SOUTH}');
`;

const as = (user: string): string =>
  `perform set_config('request.jwt.claims', '{"sub":"${user}","role":"authenticated","tenant_id":"${TENANT}"}', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);`;

const create = (title: string, location: string, machine: string): string => `
  v_order := better_supabase.create_work_order('${TENANT}', '${title}',
    technician => '${OWNER}', starts_at => ('2030-01-07T' || lpad((8 + v_slot)::text, 2, '0') || ':00:00Z')::timestamptz);
  v_slot := v_slot + 2;
  insert into ids values ('${title}', (v_order ->> 'id')::uuid);
  update better_supabase.work_orders set location_id = ${location}, asset_id = ${machine} where id = (v_order ->> 'id')::uuid;
  perform better_supabase.record_work_order_part((v_order ->> 'id')::uuid, 'Bolt');`;

const id = (title: string): string =>
  `(select i.id from ids i where i.title = '${title}')`;

/** Fails unless every read of dispatch shows exactly these work orders. */
const sees = (...titles: readonly string[]): string => {
  const expected = `array[${titles.map((title) => `'${title}'`).join(", ")}]::text[]`;

  const of = (items: string): string =>
    `array(select e ->> 'title' from jsonb_array_elements(${items}) e order by 1)`;

  const hidden = ["anywhere", "north", "south"]
    .filter((title) => !titles.includes(title))
    .map(
      (title) => `
  if better_supabase.get_work_order(${id(title)}) is not null
    or better_supabase.get_work_order_progress(${id(title)}) is not null
    or better_supabase.list_work_order_parts(${id(title)}) <> '[]'
    or better_supabase.list_dispatch_bookings(${id(title)}) <> '[]' then
    raise exception '${title} is outside the scope but a read shows it';
  end if;`,
    );

  const shown = titles.map(
    (title) => `
  if better_supabase.get_work_order(${id(title)}) is null
    or better_supabase.get_work_order_progress(${id(title)}) is null
    or better_supabase.list_work_order_parts(${id(title)}) = '[]' then
    raise exception '${title} is in the scope but a read hides it';
  end if;`,
  );

  return `
  if ${of(`better_supabase.list_work_orders('${TENANT}')`)} <> ${expected} then
    raise exception 'list: %', ${of(`better_supabase.list_work_orders('${TENANT}')`)};
  end if;
  if ${of(`better_supabase.page_work_orders('${TENANT}', '{"paged": true}') -> 'items'`)} <> ${expected} then
    raise exception 'page: %', better_supabase.page_work_orders('${TENANT}', '{"paged": true}');
  end if;
  if (better_supabase.page_work_orders('${TENANT}', '{"count": true}') ->> 'count')::integer <> ${String(titles.length)} then
    raise exception 'count: %', better_supabase.page_work_orders('${TENANT}', '{"count": true}');
  end if;
  if ${of(`better_supabase.dispatch_board('${TENANT}', '2030-01-07', '2030-01-07') -> 'scheduled'`)} <> ${expected} then
    raise exception 'board: %', better_supabase.dispatch_board('${TENANT}', '2030-01-07', '2030-01-07');
  end if;
  if array(select e #>> '{workOrder,title}' from jsonb_array_elements(better_supabase.technician_day('${TENANT}', '2030-01-07', '${OWNER}') -> 'stops') e order by 1) <> ${expected} then
    raise exception 'day: %', better_supabase.technician_day('${TENANT}', '2030-01-07', '${OWNER}');
  end if;${hidden.join("")}${shown.join("")}`;
};

const run = (body: string): string => `do $$
declare
  v_order jsonb;
  v_scope jsonb;
  v_slot integer := 0;
begin
  create temporary table ids (title text, id uuid) on commit drop;
  ${as(OWNER)}
${create("north", `'${NORTH}'`, `'${NORTH_MACHINE}'`)}
${create("south", `'${SOUTH}'`, `'${SOUTH_MACHINE}'`)}
${create("anywhere", "null", "null")}
${body}
end $$;`;

const assign = (kind: string, value?: string): string => `
  ${as(OWNER)}
  v_scope := better_supabase.assign_row_scope('${TENANT}', '${PLANNER}', '${kind}', ${value === undefined ? "null" : `'${value}'`});
  ${as(PLANNER)}`;

const revoke = `
  ${as(OWNER)}
  perform better_supabase.revoke_row_scope((v_scope ->> 'id')::uuid);
  ${as(PLANNER)}`;

const MODULES = [
  "organizations",
  "outbox",
  "subjects",
  "row-scopes",
  "dispatch",
];

/** Installs dispatch with the scopes and runs body; a failed check rejects. */
const check = async (
  on: Record<string, unknown>,
  body: string,
): Promise<void> => {
  const files = renderBlocks(MODULES, {
    subjects: {
      machine: { table: "public.machines", tenant: "organization_id" },
      work_order: { table: "better_supabase.work_orders", tenant: "tenant_id" },
    },
    // SAFETY: the record types of this test are not in the typed registry.
    modules: { "row-scopes": { on } } as AnyBlocksConfig,
  });

  const contents = (kind: string): string[] =>
    files.filter((file) => file.kind === kind).map((file) => file.contents);

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [PRELUDE, ...contents("schema")],
    seed: [...contents("data"), SEED, run(body)],
  });

  expect(stack).toBeDefined();
};

const ALL = ["anywhere", "north", "south"];

describe("row scopes in the dispatch reads", { timeout: 60_000 }, () => {
  it("shows the assigned values, everything without an assignment, and posts and plans alike", async () => {
    await check(
      {
        work_order: {
          scopes: {
            depot: { column: "location_id" },
            mine: { column: "technician_id", relation: "owner" },
          },
        },
      },
      `
  perform better_supabase.save_work_order_phases(${id("north")}, '[{"label": "Prep", "hours": 1}]');
  perform better_supabase.save_work_order_phases(${id("south")}, '[{"label": "Prep", "hours": 1}]');
  perform better_supabase.set_work_order_dependency(${id("north")}, ${id("south")});
  v_order := better_supabase.create_dispatch_booking(${id("south")}, '${OWNER}', '2030-01-07T18:00:00Z');
  insert into ids values ('booking', (v_order ->> 'id')::uuid);
  perform better_supabase.record_booking_journal(${id("booking")}, 'working', '2030-01-07T18:00:00Z', '2030-01-07T19:00:00Z');
  ${as(PLANNER)}
  ${sees(...ALL)}
  if jsonb_array_length(better_supabase.list_booking_journals(${id("booking")})) <> 1 then
    raise exception 'a planner without a scope reads every journal';
  end if;
  ${assign("depot", NORTH)}
  ${sees("anywhere", "north")}
  if better_supabase.list_booking_journals(${id("booking")}) <> '[]' then
    raise exception 'the journal of a hidden work order is readable';
  end if;
  if jsonb_array_length(better_supabase.get_work_order_plan_inputs('${TENANT}') -> 'phases') <> 1
    or jsonb_array_length(better_supabase.get_work_order_plan_inputs('${TENANT}') -> 'dependencies') <> 0 then
    raise exception 'plan inputs: %', better_supabase.get_work_order_plan_inputs('${TENANT}');
  end if;
  ${revoke}
  ${assign("mine")}
  ${sees()}
  ${as(OWNER)}
  ${sees(...ALL)}`,
    );
  });

  it("hides a row without a value when nullVisible is false, and follows a linked record", async () => {
    await check(
      {
        work_order: {
          scopes: {
            machine: { column: "asset_id", via: "machine", nullVisible: false },
          },
        },
        machine: { scopes: { depot: { column: "depot_id" } } },
      },
      `
  ${as(PLANNER)}
  ${sees(...ALL)}
  ${assign("depot", SOUTH)}
  ${sees("south")}`,
    );
  });
});
