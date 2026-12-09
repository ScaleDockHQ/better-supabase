import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

// The stock_serial import target on one database: history rows (out,
// scrapped) are written without moving stock, and an in_stock row only checks
// a serial that a movement already put in stock. Each test is rolled back.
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
create or replace function extensions.gen_random_bytes(n integer) returns bytea
language sql volatile as $$ select decode(md5(random()::text), 'hex') $$;
create or replace function extensions.digest(data text, type text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
create schema if not exists realtime;
create or replace function realtime.send(payload jsonb, event text, topic text, private boolean default true)
returns void language sql as $$ select $$;
`;

const BLOCKS = ["catalog", "inventory", "imports"];

const OPTIONS = { modules: { queue: { options: { backend: "table" } } } };

/**
 * A serial-tracked drill (DRILL-1), an untracked one (DRILL-2), locations A and
 * B, bin A1 and A2 at A, and S-1 received at A and S-2 into bin A1.
 */
const SETUP = `
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('request.jwt.claim.role', 'service_role', true);
do $$
declare
  v_product uuid;
  v_drill uuid;
  v_plain uuid;
  v_a uuid;
  v_b uuid;
  v_bin uuid;
begin
  insert into better_supabase.products (tenant_id, slug, title) values ('${TENANT}', 'drill', 'Drill') returning id into v_product;
  insert into better_supabase.product_variants (tenant_id, product_id, sku) values ('${TENANT}', v_product, 'DRILL-1') returning id into v_drill;
  insert into better_supabase.product_variants (tenant_id, product_id, sku) values ('${TENANT}', v_product, 'DRILL-2') returning id into v_plain;
  insert into better_supabase.stock_items (variant_id, tenant_id, tracking) values (v_drill, '${TENANT}', 'serial');
  insert into better_supabase.inventory_locations (tenant_id, code, name) values ('${TENANT}', 'A', 'A') returning id into v_a;
  insert into better_supabase.inventory_locations (tenant_id, code, name) values ('${TENANT}', 'B', 'B') returning id into v_b;
  insert into better_supabase.stock_bins (tenant_id, location_id, code) values ('${TENANT}', v_a, 'A1') returning id into v_bin;
  insert into better_supabase.stock_bins (tenant_id, location_id, code) values ('${TENANT}', v_a, 'A2');
  perform better_supabase.move_stock('${TENANT}', v_drill, v_a, 1, 'receipt', null, null, null, '{"serials": ["S-1"]}'::jsonb);
  perform better_supabase.move_stock('${TENANT}', v_drill, v_a, 1, 'receipt', null, null, null,
    jsonb_build_object('serials', jsonb_build_array('S-2'), 'binId', v_bin));
end;
$$;`;

/** A call of import_stock_serial with `data`, for a new key or `subject`. */
const serial = (data: string, subject = "null"): string =>
  `better_supabase.import_stock_serial(gen_random_uuid(), jsonb_build_object('tenant', '${TENANT}'::uuid, 'data', ${data}::jsonb), ${subject})`;

/** A `do` block that expects `call` to raise with `code` as its hint. */
const refuses = (call: string, code: string): string => `do $$
declare
  v_hint text;
  v_message text;
begin
  begin
    perform ${call};
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint, v_message = message_text;
    if v_hint is distinct from '${code}' then
      raise exception 'expected ${code}, got % (%)', v_hint, v_message;
    end if;
    return;
  end;
  raise exception 'expected ${code}';
end;
$$;`;

const ROWS = `(select jsonb_object_agg(serial, jsonb_build_object('status', status, 'location', location_id, 'bin', bin_id))
  from better_supabase.stock_serials)`;

describe("stock serial import", { timeout: 120_000 }, () => {
  let connection: PgliteConnection | undefined;

  const check = async (block: string): Promise<void> => {
    const driver = connection?.driver;

    if (!driver) {
      throw new Error("the database did not boot");
    }

    await driver.exec("begin");

    try {
      await driver.exec(`${SETUP}\n${block}`);
    } finally {
      await driver.exec("rollback");
    }
  };

  beforeAll(async () => {
    const lite = await getLite();

    if (!lite) {
      throw new Error("@supabase/lite is a devDependency of these tests");
    }

    connection = await lite.createPgliteConnection();
    await new lite.App({
      connection,
      auth: {
        enabled: true,
        jwt_secret: "x".repeat(32),
        publishable_key: "sb_publishable_test",
        secret_key: "sb_secret_test",
      },
    }).init();

    const files = renderBlocks(BLOCKS, OPTIONS);

    await migrateLite(connection, [
      ROLES,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ]);

    for (const file of files.filter((each) => each.kind === "data")) {
      await connection.driver.exec(file.contents);
    }
  }, 120_000);

  afterAll(async () => {
    await connection?.close();
  });

  it("answers unchanged for an in-stock serial that matches, and changes nothing", async () => {
    await expect(
      check(`do $$
declare
  v_before jsonb := ${ROWS};
  v_out jsonb;
begin
  v_out := ${serial(`'{"sku": "DRILL-1", "serial": "S-1", "location": "A"}'`)};
  if (v_out ->> 'unchanged') is distinct from 'true'
    or (v_out ->> 'subjectId')::uuid <> (select id from better_supabase.stock_serials where serial = 'S-1') then
    raise exception 'S-1 %', v_out;
  end if;
  v_out := ${serial(`'{"sku": "DRILL-1", "serial": "S-2", "location": "A", "bin": "A1"}'`)};
  if (v_out ->> 'unchanged') is distinct from 'true' then
    raise exception 'S-2 %', v_out;
  end if;
  if ${ROWS} <> v_before then
    raise exception 'rows changed: % to %', v_before, ${ROWS};
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refuses an in-stock row for a serial that isn't in stock at that location", async () => {
    await expect(
      check(`${refuses(serial(`'{"sku": "DRILL-1", "serial": "S-9", "location": "A"}'`), "INVENTORY_SERIAL_NOT_IN_STOCK")}
${refuses(serial(`'{"sku": "DRILL-1", "serial": "S-1", "location": "B"}'`), "INVENTORY_SERIAL_NOT_IN_STOCK")}
do $$
begin
  perform ${serial(`'{"sku": "DRILL-1", "serial": "S-8", "status": "out"}'`)};
end;
$$;
${refuses(serial(`'{"sku": "DRILL-1", "serial": "S-8", "location": "A"}'`), "INVENTORY_SERIAL_NOT_IN_STOCK")}
do $$
begin
  if exists (select 1 from better_supabase.stock_serials where serial = 'S-9')
    or (select status from better_supabase.stock_serials where serial = 'S-8') <> 'out' then
    raise exception 'rows %', ${ROWS};
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refuses an in-stock row whose bin or lot differs from the serial's own", async () => {
    await expect(
      check(`${refuses(serial(`'{"sku": "DRILL-1", "serial": "S-2", "location": "A", "bin": "A2"}'`), "INVENTORY_SERIAL_MOVED")}
${refuses(serial(`'{"sku": "DRILL-1", "serial": "S-1", "location": "A", "bin": "A1"}'`), "INVENTORY_SERIAL_MOVED")}
${refuses(serial(`'{"sku": "DRILL-1", "serial": "S-1", "location": "A", "lot": "L-1"}'`), "INVENTORY_SERIAL_MOVED")}
do $$
begin
  if (select bin_id from better_supabase.stock_serials where serial = 'S-2')
      <> (select id from better_supabase.stock_bins where code = 'A1')
    or exists (select 1 from better_supabase.stock_lots) then
    raise exception 'rows %', ${ROWS};
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refuses to take an in-stock serial out, which only a movement may do", async () => {
    await expect(
      check(`${refuses(serial(`'{"sku": "DRILL-1", "serial": "S-1", "status": "out"}'`), "INVENTORY_SERIAL_IN_STOCK")}
${refuses(serial(`'{"sku": "DRILL-1", "serial": "S-2", "status": "scrapped"}'`), "INVENTORY_SERIAL_IN_STOCK")}
do $$
begin
  if (select count(*) from better_supabase.stock_serials where status = 'in_stock') <> 2 then
    raise exception 'rows %', ${ROWS};
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("writes a history row with its lot and no location, which a later inbound movement takes over", async () => {
    await expect(
      check(`do $$
declare
  v_drill uuid := (select id from better_supabase.product_variants where sku = 'DRILL-1');
  v_a uuid := (select id from better_supabase.inventory_locations where code = 'A');
  v_out jsonb;
  v_id uuid;
begin
  v_out := ${serial(`'{"sku": "DRILL-1", "serial": "S-7", "status": "out", "location": "A", "bin": "A1", "lot": "L-7", "lotExpiresOn": "2030-01-01"}'`)};
  v_id := (v_out ->> 'subjectId')::uuid;
  if (select (status, location_id, bin_id) from better_supabase.stock_serials where id = v_id)
      is distinct from ('out'::text, null::uuid, null::uuid)
    or (select l.code from better_supabase.stock_serials x join better_supabase.stock_lots l on l.id = x.lot_id where x.id = v_id) <> 'L-7'
    or (select on_hand from better_supabase.stock_levels where variant_id = v_drill and location_id = v_a) <> 2 then
    raise exception 'history row % %', v_out, ${ROWS};
  end if;
  v_out := ${serial(`'{"sku": "DRILL-1", "serial": "S-7", "status": "scrapped"}'`, "v_id::text")};
  if (select status from better_supabase.stock_serials where id = v_id) <> 'scrapped' then
    raise exception 'scrapped % %', v_out, ${ROWS};
  end if;
  perform better_supabase.move_stock('${TENANT}', v_drill, v_a, 1, 'receipt', null, null, null, '{"serials": ["S-7"]}'::jsonb);
  if (select (status, location_id) from better_supabase.stock_serials where id = v_id) is distinct from ('in_stock'::text, v_a)
    or (select on_hand from better_supabase.stock_levels where variant_id = v_drill and location_id = v_a) <> 3 then
    raise exception 'after receipt %', ${ROWS};
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("keeps a re-imported serial on its variant and off another row's serial number", async () => {
    await expect(
      check(`do $$
begin
  perform set_config('t.s', ${serial(`'{"sku": "DRILL-1", "serial": "S-5", "status": "out"}'`)} ->> 'subjectId', true);
  perform ${serial(`'{"sku": "DRILL-1", "serial": "S-6", "status": "out"}'`)};
end;
$$;
${refuses(serial(`'{"sku": "DRILL-1", "serial": "S-6", "status": "out"}'`, "current_setting('t.s')"), "INVENTORY_SERIAL_TAKEN")}
${refuses(serial(`'{"sku": "DRILL-2", "serial": "S-5", "status": "out"}'`, "current_setting('t.s')"), "IMPORT_ITEM_INVALID")}
do $$
begin
  perform ${serial(`'{"sku": "DRILL-1", "serial": "S-5b", "status": "scrapped"}'`, "current_setting('t.s')")};
  if (select (serial, status) from better_supabase.stock_serials where id = current_setting('t.s')::uuid)
    is distinct from ('S-5b'::text, 'scrapped'::text) then
    raise exception 'renamed %', ${ROWS};
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refuses a variant that doesn't track serial numbers", async () => {
    await expect(
      check(
        refuses(
          serial(`'{"sku": "DRILL-2", "serial": "X-1", "status": "out"}'`),
          "IMPORT_ITEM_INVALID",
        ),
      ),
    ).resolves.toBeUndefined();
  });

  it("counts a matching in-stock row as unchanged and a refused one as an item error in a run", async () => {
    await expect(
      check(`do $$
declare
  v_run uuid;
  v_out jsonb;
begin
  v_run := (better_supabase.start_import_run('${TENANT}', 'legacy', '{}'::jsonb) ->> 'id')::uuid;
  perform better_supabase.mark_import_running(v_run);
  v_out := better_supabase.import_upsert_batch(v_run, 'stock_serial', '[
    {"key": "s1", "data": {"sku": "DRILL-1", "serial": "S-1", "location": "A"}},
    {"key": "s3", "data": {"sku": "DRILL-1", "serial": "S-3", "status": "out"}},
    {"key": "s9", "data": {"sku": "DRILL-1", "serial": "S-9", "location": "A"}}
  ]'::jsonb);
  if (v_out ->> 'unchanged')::int <> 1 or (v_out ->> 'inserted')::int <> 1 or jsonb_array_length(v_out -> 'errors') <> 1
    or v_out -> 'errors' -> 0 ->> 'code' <> 'INVENTORY_SERIAL_NOT_IN_STOCK' then
    raise exception 'unexpected outcome %', v_out;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
