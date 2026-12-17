import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const ACME = "11111111-1111-4111-8111-111111111111";
const GLOBEX = "11111111-1111-4111-8111-111111111112";
const ALICE = "22222222-2222-4222-8222-222222222222";
const BOB = "33333333-3333-4333-8333-333333333333";
const CAROL = "44444444-4444-4444-8444-444444444444";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const BLOCKS: AnyBlocksConfig = {
  "custom-objects": { options: { maxObjects: 2, maxFields: 6 } },
};

const SEED = `
insert into auth.users (id) values ('${ALICE}'), ('${BOB}'), ('${CAROL}');
insert into better_supabase.organizations (id, name, slug) values
  ('${ACME}', 'Acme', 'acme'), ('${GLOBEX}', 'Globex', 'globex');
insert into better_supabase.memberships (organization_id, user_id, role) values
  ('${ACME}', '${ALICE}', 'owner'), ('${ACME}', '${BOB}', 'member'),
  ('${GLOBEX}', '${CAROL}', 'owner');
`;

const as = (user: string): string =>
  `perform set_config('request.jwt.claims', '{"sub":"${user}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);`;

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 60_000 };

const VEHICLES = `better_supabase.create_custom_object('${ACME}', 'vehicle', 'Vehicle', 'Vehicles', 'car', 'plate', '[
  {"key": "plate", "label": "Plate", "type": "text", "required": true, "unique": true},
  {"key": "mileage", "label": "Mileage", "type": "number", "indexed": true},
  {"key": "fuel", "label": "Fuel", "type": "select", "settings": {"options": [{"value": "diesel"}, {"value": "electric"}]}},
  {"key": "owner", "label": "Owner", "type": "user"},
  {"key": "price", "label": "Price", "type": "money", "settings": {"currency": "EUR"}}
]')`;

async function run(check: string): Promise<void> {
  const files = renderBlocks(
    ["memberships", "permissions", "organizations", "custom-objects"],
    { modules: BLOCKS },
  );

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
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

/** A block that passes when `body` raises with `hint`. */
const refuses = (body: string, hint: string): string => `
  begin
    ${body}
    raise exception 'expected ${hint}';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then
      raise exception 'expected ${hint}, got %: %', v_hint, sqlerrm;
    end if;
  end;`;

describe("custom objects in the database", BOOT, () => {
  it("defines an object, validates records and keeps titles in step", async () => {
    await expect(
      run(`do $$
declare
  v_object jsonb;
  v_record jsonb;
  v_hint text;
begin
  ${as(ALICE)}
  v_object := ${VEHICLES};
  if jsonb_array_length(v_object -> 'fields') <> 5 then
    raise exception 'fields: %', v_object;
  end if;
  v_record := better_supabase.create_custom_object_record('${ACME}', 'vehicle',
    '{"plate": "AB-123-C", "mileage": 1200, "fuel": "diesel", "owner": "${BOB}", "price": {"amount": "1250000", "currency": "EUR"}}');
  if v_record ->> 'title' <> 'AB-123-C' then
    raise exception 'title: %', v_record;
  end if;
  ${refuses(`perform better_supabase.create_custom_object_record('${ACME}', 'vehicle', '{"plate": "X-1", "colour": "red"}');`, "CUSTOM_OBJECT_DATA_INVALID")}
  ${refuses(`perform better_supabase.create_custom_object_record('${ACME}', 'vehicle', '{"mileage": 3}');`, "CUSTOM_OBJECT_DATA_INVALID")}
  ${refuses(`perform better_supabase.create_custom_object_record('${ACME}', 'vehicle', '{"plate": "X-2", "fuel": "petrol"}');`, "CUSTOM_OBJECT_DATA_INVALID")}
  ${refuses(`perform better_supabase.create_custom_object_record('${ACME}', 'vehicle', '{"plate": "X-3", "mileage": "far"}');`, "CUSTOM_OBJECT_DATA_INVALID")}
  ${refuses(`perform better_supabase.create_custom_object_record('${ACME}', 'vehicle', '{"plate": "X-4", "owner": "${CAROL}"}');`, "CUSTOM_OBJECT_DATA_INVALID")}
  ${refuses(`perform better_supabase.create_custom_object_record('${ACME}', 'vehicle', '{"plate": "AB-123-C"}');`, "CUSTOM_OBJECT_VALUE_TAKEN")}
  v_record := better_supabase.update_custom_object_record((v_record ->> 'id')::uuid, '{"plate": "ZZ-999-Z", "fuel": null}', (v_record ->> 'updatedAt')::timestamptz);
  if v_record ->> 'title' <> 'ZZ-999-Z' or v_record -> 'data' ? 'fuel' then
    raise exception 'update: %', v_record;
  end if;
  ${refuses(`perform better_supabase.update_custom_object_record((v_record ->> 'id')::uuid, '{"mileage": 5}', '2000-01-01');`, "STALE_WRITE")}
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("lists by filters and sorts with keyset paging", async () => {
    await expect(
      run(`do $$
declare
  v_page jsonb;
  v_next jsonb;
  i integer;
begin
  ${as(ALICE)}
  perform ${VEHICLES};
  for i in 1..5 loop
    perform better_supabase.create_custom_object_record('${ACME}', 'vehicle',
      jsonb_build_object('plate', 'P-' || i, 'mileage', i * 100, 'fuel', case when i % 2 = 0 then 'diesel' else 'electric' end));
  end loop;
  v_page := better_supabase.list_custom_object_records('${ACME}', 'vehicle', '[{"field": "fuel", "op": "eq", "value": "electric"}]');
  if jsonb_array_length(v_page -> 'items') <> 3 then
    raise exception 'eq: %', v_page;
  end if;
  v_page := better_supabase.list_custom_object_records('${ACME}', 'vehicle', '[{"field": "mileage", "op": "gte", "value": 300}]', 'mileage', 'asc', null, 2);
  if jsonb_array_length(v_page -> 'items') <> 2 or v_page -> 'items' -> 0 -> 'data' ->> 'plate' <> 'P-3'
    or not (v_page ->> 'hasMore')::boolean then
    raise exception 'page 1: %', v_page;
  end if;
  v_next := better_supabase.list_custom_object_records('${ACME}', 'vehicle', '[{"field": "mileage", "op": "gte", "value": 300}]', 'mileage', 'asc',
    array(select jsonb_array_elements_text(v_page -> 'nextCursor')), 2);
  if jsonb_array_length(v_next -> 'items') <> 1 or v_next -> 'items' -> 0 -> 'data' ->> 'plate' <> 'P-5' then
    raise exception 'page 2: %', v_next;
  end if;
  v_page := better_supabase.list_custom_object_records('${ACME}', 'vehicle', '[]', null, null, null, 50, 'P-4');
  if jsonb_array_length(v_page -> 'items') <> 1 then
    raise exception 'search: %', v_page;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("keeps tenants apart, enforces caps and refuses unsafe type changes", async () => {
    await expect(
      run(`do $$
declare
  v_object jsonb;
  v_record jsonb;
  v_hint text;
begin
  ${as(ALICE)}
  v_object := ${VEHICLES};
  v_record := better_supabase.create_custom_object_record('${ACME}', 'vehicle', '{"plate": "AB-1", "mileage": 10}');
  perform better_supabase.create_custom_object('${ACME}', 'boat', 'Boat', 'Boats');
  ${refuses(`perform better_supabase.create_custom_object('${ACME}', 'plane', 'Plane', 'Planes');`, "CUSTOM_OBJECT_LIMIT_REACHED")}
  ${refuses(
    `perform better_supabase.create_custom_object_field((v_object ->> 'id')::uuid, '{"key": "a", "label": "A", "type": "text"}');
    perform better_supabase.create_custom_object_field((v_object ->> 'id')::uuid, '{"key": "b", "label": "B", "type": "text"}');`,
    "CUSTOM_OBJECT_LIMIT_REACHED",
  )}
  ${refuses(`perform better_supabase.update_custom_object_field((v_object ->> 'id')::uuid, 'mileage', '{"type": "date"}');`, "CUSTOM_OBJECT_FIELD_CHANGE_REFUSED")}
  ${refuses(`perform better_supabase.archive_custom_object_field((v_object ->> 'id')::uuid, 'plate');`, "CUSTOM_OBJECT_FIELD_CHANGE_REFUSED")}

  ${as(BOB)}
  ${refuses(`perform better_supabase.create_custom_object('${ACME}', 'truck', 'Truck', 'Trucks');`, "CUSTOM_OBJECT_FORBIDDEN")}
  perform better_supabase.create_custom_object_record('${ACME}', 'vehicle', '{"plate": "BOB-1"}');

  ${as(CAROL)}
  if better_supabase.get_custom_object_record((v_record ->> 'id')::uuid) is not null then
    raise exception 'Carol reads an Acme record';
  end if;
  if jsonb_array_length(better_supabase.list_custom_objects('${GLOBEX}')) <> 0 then
    raise exception 'Globex sees objects';
  end if;
  ${refuses(`perform better_supabase.create_custom_object_record('${ACME}', 'vehicle', '{"plate": "C-1"}');`, "CUSTOM_OBJECT_NOT_FOUND")}
  ${refuses(`perform better_supabase.update_custom_object_record((v_record ->> 'id')::uuid, '{"plate": "C-2"}');`, "CUSTOM_OBJECT_RECORD_NOT_FOUND")}
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("relates objects, widens types and archives without losing data", async () => {
    await expect(
      run(`do $$
declare
  v_object jsonb;
  v_garage jsonb;
  v_record jsonb;
  v_hint text;
begin
  ${as(ALICE)}
  v_object := ${VEHICLES};
  v_record := better_supabase.create_custom_object_record('${ACME}', 'vehicle', '{"plate": "AB-1", "mileage": 10}');
  v_garage := better_supabase.create_custom_object('${ACME}', 'garage', 'Garage', 'Garages', null, null,
    '[{"key": "vehicle", "label": "Vehicle", "type": "relation", "target": "object:vehicle"}]');
  perform better_supabase.create_custom_object_record('${ACME}', 'garage', jsonb_build_object('vehicle', v_record ->> 'id'));
  ${refuses(`perform better_supabase.create_custom_object_record('${ACME}', 'garage', '{"vehicle": "${CAROL}"}');`, "CUSTOM_OBJECT_DATA_INVALID")}

  perform better_supabase.create_custom_object_field((v_object ->> 'id')::uuid, '{"key": "note", "label": "Note", "type": "text"}');
  perform better_supabase.update_custom_object_record((v_record ->> 'id')::uuid, '{"note": "Winter tyres"}');
  ${refuses(`perform better_supabase.update_custom_object_field((v_object ->> 'id')::uuid, 'plate', '{"type": "long_text", "unique": false}');`, "CUSTOM_OBJECT_FIELD_CHANGE_REFUSED")}
  v_object := better_supabase.update_custom_object_field((v_object ->> 'id')::uuid, 'note', '{"type": "long_text"}');
  if v_object ->> 'version' <> '3' then
    raise exception 'version: %', v_object;
  end if;
  ${refuses(`perform better_supabase.update_custom_object_field((v_object ->> 'id')::uuid, 'fuel', '{"required": true}');`, "CUSTOM_OBJECT_FIELD_CHANGE_REFUSED")}

  perform better_supabase.archive_custom_object_field((v_object ->> 'id')::uuid, 'mileage');
  ${refuses(`perform better_supabase.update_custom_object_record((v_record ->> 'id')::uuid, '{"mileage": 11}');`, "CUSTOM_OBJECT_DATA_INVALID")}
  v_record := better_supabase.update_custom_object_record((v_record ->> 'id')::uuid, '{"plate": "AB-2"}');
  if (v_record -> 'data' ->> 'mileage') <> '10' then
    raise exception 'archived value lost: %', v_record;
  end if;
  perform better_supabase.restore_custom_object_field((v_object ->> 'id')::uuid, 'mileage');

  perform better_supabase.archive_custom_object((v_object ->> 'id')::uuid);
  ${refuses(`perform better_supabase.update_custom_object_record((v_record ->> 'id')::uuid, '{"plate": "AB-3"}');`, "CUSTOM_OBJECT_ARCHIVED")}
  perform better_supabase.restore_custom_object((v_object ->> 'id')::uuid);
  if not better_supabase.delete_custom_object_record((v_record ->> 'id')::uuid) then
    raise exception 'delete';
  end if;
  perform better_supabase.create_custom_object_record('${ACME}', 'vehicle', '{"plate": "AB-2"}');
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
