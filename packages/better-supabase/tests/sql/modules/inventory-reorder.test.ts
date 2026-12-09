import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";
import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

const sqlOf = (layout: BlockSqlLayout = {}): string =>
  renderBlocks(["catalog", "inventory", "outbox"], layout)
    .filter((file) => file.module === "inventory")
    .map((file) => file.contents)
    .join("\n");

/** The body of the function `name`, up to its closing `$$`. */
const bodyOf = (sql: string, name: string): string => {
  const start = sql.indexOf(`function "better_supabase"."${name}"(`);

  return sql.slice(start, sql.indexOf("$$;", start));
};

const variantWide: BlockSqlLayout = {
  modules: { inventory: { options: { reorder: "variant" } } },
};

describe("variant-wide reorder settings", () => {
  it("adds nothing without options.reorder", () => {
    const sql = sqlOf();

    expect(sql).not.toContain("stock_reorder_settings");
    expect(sql).toContain("'lowVariantCount', v_low_variant_count");
    expect(sql).toContain("v_low_variants := '[]'::jsonb;");
    expect(sql).toContain("'status', case when t.available <= 0 then 'out'");
    expect(
      sqlOf({ modules: { inventory: { options: { reorder: "location" } } } }),
    ).toBe(sql);
  });

  it("keeps one setting per variant, readable by inventory.read", () => {
    const sql = sqlOf(variantWide);

    expect(sql).toContain(
      'create table "better_supabase"."stock_reorder_settings"',
    );
    expect(sql).toContain('"variant_id" uuid primary key references');
    expect(sql).toContain(
      'stock_reorder_settings_tenant_idx on "better_supabase"."stock_reorder_settings" ("tenant_id", "variant_id")',
    );
    expect(sql).toMatch(
      /create policy bsb_stock_reorder_settings_read on "better_supabase"\."stock_reorder_settings"/u,
    );
  });

  it("writes the variant-wide setting when the location is null", () => {
    const sql = sqlOf(variantWide);

    for (const name of [
      "set_reorder_point",
      "set_reorder_quantity",
      "set_reorder_maximum",
      "set_reorder_supplier",
    ]) {
      const body = bodyOf(sql, name);

      expect(body).toContain(`if ${name}.location is null then`);
      expect(body).toContain(
        'insert into "better_supabase"."stock_reorder_settings" as x',
      );
      expect(body).toContain('on conflict ("variant_id") do update');
    }
  });

  it("reads low variants against their stock summed over the locations", () => {
    const sql = sqlOf(variantWide);
    const overview = bodyOf(sql, "inventory_overview");

    expect(overview).toContain("into v_low_variant_count");
    expect(overview).toContain('coalesce(sum(y."available"), 0) as available');
    expect(overview).toContain("where t.available <= t.reorder_point");

    const page = bodyOf(sql, "page_stock_variants");

    expect(page).toContain(
      'left join "better_supabase"."stock_reorder_settings" r on r."variant_id" = x."id"',
    );
    expect(page).toContain("'reorderPoint', r.\"reorder_point\"::text");
  });

  it("records the event without a location when the summed stock reaches the point", () => {
    const sql = sqlOf(variantWide);
    const move = bodyOf(sql, "move_stock");

    expect(move).toContain("'locationId', null::uuid");
    expect(move).toContain("'stock-levels/' || move_stock.variant::text");
    expect(sqlOf()).not.toContain("'locationId', null::uuid");
  });

  it("follows an app table that lacks the optional columns", () => {
    const sql = sqlOf({
      modules: {
        inventory: {
          options: { reorder: "variant" },
          columns: {
            variantReorder: {
              maxLevel: null,
              reorderSupplierType: null,
              reorderSupplierId: null,
            },
          },
        },
      },
    });

    const maximum = bodyOf(sql, "set_reorder_maximum");

    expect(maximum).not.toContain("stock_reorder_settings");
    expect(sql).toContain("'maxLevel', null::numeric::text");
  });

  it("gives a table of the app's the unique key on the variant", () => {
    expect(sqlOf(variantWide)).not.toContain(
      "stock_reorder_settings_variant_key",
    );

    const sql = sqlOf({
      modules: {
        inventory: {
          options: { reorder: "variant" },
          tables: { variantReorder: "public.reorder_settings" },
        },
      },
      ownTables: { "public.reorder_settings": "app.sql" },
    });

    expect(sql).toContain(
      'create unique index if not exists reorder_settings_variant_key on "public"."reorder_settings" ("variant_id");',
    );
  });

  it("refuses an unknown options.reorder", () => {
    expect(() =>
      sqlOf({ modules: { inventory: { options: { reorder: "bin" } } } }),
    ).toThrow(/options\.reorder/u);
  });
});

const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

/** An organization only the summed-stock test uses, so its counts stay its own. */
const SOLO = "33333333-3333-4333-8333-333333333333";

/**
 * Lite migrates and seeds PGlite in process; booting takes a second or more, so
 * the tests share one database, booted before them.
 */
const BOOT = { timeout: 120_000 };

/** A PGlite database with the variant-wide inventory migrated and seeded. */
async function boot(): Promise<PgliteConnection> {
  const lite = await getLite();

  if (!lite) {
    throw new Error("@supabase/lite is a devDependency of these tests");
  }

  const connection = await lite.createPgliteConnection();

  await new lite.App({
    connection,
    auth: {
      enabled: true,
      jwt_secret: "x".repeat(32),
      publishable_key: "sb_publishable_test",
      secret_key: "sb_secret_test",
    },
  }).init();

  const files = renderBlocks(["catalog", "inventory", "outbox"], variantWide);

  await migrateLite(connection, [
    ROLES,
    ...files
      .filter((file) => file.kind === "schema")
      .map((file) =>
        file.contents.replaceAll(
          /^create extension[^;]*btree_gist[^;]*;$/gimu,
          "",
        ),
      ),
  ]);

  for (const file of files.filter((entry) => entry.kind === "data")) {
    await connection.driver.exec(file.contents);
  }

  return connection;
}

describe("variant-wide reorder settings in Postgres", BOOT, () => {
  let connection: PgliteConnection | undefined;

  beforeAll(async () => {
    connection = await boot();
  }, BOOT.timeout);

  afterAll(async () => {
    await connection?.close();
  });

  it("refuses a caller without inventory.manage and a caller of another tenant", async () => {
    const other = "22222222-2222-4222-8222-222222222222";

    // The permissions model is stubbed: the manager holds inventory.manage in
    // the first tenant only, the reader holds inventory.read there.
    const stub = `create or replace function better_supabase.member_can(member uuid, tenant uuid, permission text)
returns boolean language sql stable as $$
  select (member = '00000000-0000-4000-8000-0000000000a1' and tenant = '${TENANT}' and permission in ('inventory.manage', 'inventory.read'))
    or (member = '00000000-0000-4000-8000-0000000000b1' and tenant = '${TENANT}' and permission = 'inventory.read')
    or (member = '00000000-0000-4000-8000-0000000000c1' and tenant = '${other}' and permission = 'inventory.manage')
$$;`;

    const check = `do $$
declare
  v_product uuid;
  v_variant uuid;
  v_user text;
  v_refused boolean;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  v_product := (better_supabase.upsert_product('${TENANT}', null, 'Tee', null, null, 'physical') ->> 'id')::uuid;
  v_variant := (better_supabase.upsert_variant(v_product, null, 'TEE', '{}'::uuid[], null, null, null, true, false) ->> 'id')::uuid;
  foreach v_user in array array['00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000c1'] loop
    perform set_config('request.jwt.claims', json_build_object('role', 'authenticated', 'sub', v_user)::text, true);
    perform set_config('request.jwt.claim.role', 'authenticated', true);
    perform set_config('request.jwt.claim.sub', v_user, true);
    v_refused := false;
    begin
      perform better_supabase.set_reorder_point(v_variant, null, 10);
    exception when others then
      -- The reader gets FORBIDDEN; the other tenant's caller gets the answer of
      -- a variant that doesn't exist.
      v_refused := sqlstate = case when v_user like '%b1' then '42501' else 'P0002' end;
    end;
    if not v_refused then
      raise exception 'caller % set the variant-wide point', v_user;
    end if;
  end loop;
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-4000-8000-0000000000a1"}', true);
  perform set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000000a1', true);
  perform better_supabase.set_reorder_point(v_variant, null, 10);
  if (select reorder_point from better_supabase.stock_reorder_settings where variant_id = v_variant) <> 10 then
    raise exception 'the manager could not set the point';
  end if;
end $$;`;

    await connection?.driver.exec(stub);
    await connection?.driver.exec(check);

    expect(connection).toBeDefined();
  });

  it("compares the setting with stock summed over the locations", async () => {
    const check = `do $$
declare
  v_product uuid;
  v_variant uuid;
  v_warehouse uuid;
  v_store uuid;
  v_overview jsonb;
  v_row jsonb;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  v_product := (better_supabase.upsert_product('${SOLO}', null, 'Tee', null, null, 'physical') ->> 'id')::uuid;
  v_variant := (better_supabase.upsert_variant(v_product, null, 'TEE', '{}'::uuid[], null, null, null, true, false) ->> 'id')::uuid;
  v_warehouse := (better_supabase.upsert_location('${SOLO}', null, 'WH', 'Warehouse', 'warehouse') ->> 'id')::uuid;
  v_store := (better_supabase.upsert_location('${SOLO}', null, 'ST', 'Store', 'store') ->> 'id')::uuid;
  perform better_supabase.adjust_stock(v_variant, v_warehouse, 8, 'receipt', null);
  perform better_supabase.adjust_stock(v_variant, v_store, 6, 'receipt', null);
  perform better_supabase.set_reorder_point(v_variant, null, 10);
  perform better_supabase.set_reorder_quantity(v_variant, null, 20);
  -- The warehouse keeps its own point, which decides only its own level.
  perform better_supabase.set_reorder_point(v_variant, v_warehouse, 2);
  v_overview := better_supabase.inventory_overview('${SOLO}');
  if (v_overview ->> 'lowVariantCount')::integer <> 0 then
    raise exception 'low at 14 of 10: %', v_overview;
  end if;
  -- 9 left over both locations: the variant is low, the warehouse level is not.
  perform better_supabase.adjust_stock(v_variant, v_store, -5, 'damage', null);
  v_overview := better_supabase.inventory_overview('${SOLO}');
  v_row := v_overview -> 'lowVariants' -> 0;
  if (v_overview ->> 'lowVariantCount')::integer <> 1 or (v_overview ->> 'lowStockCount')::integer <> 0
    or (v_row ->> 'available')::numeric <> 9 or (v_row ->> 'suggestedQuantity')::numeric <> 20 then
    raise exception 'low variants %', v_overview;
  end if;
  if (select count(*) from better_supabase.outbox_events e
      where e.type = 'stock.reorder_point_reached' and not e.payload ? 'locationId') <> 1 then
    raise exception 'variant event %', (select jsonb_agg(e.payload) from better_supabase.outbox_events e);
  end if;
  -- Another drop below the point records no second event.
  perform better_supabase.adjust_stock(v_variant, v_store, -1, 'damage', null);
  if (select count(*) from better_supabase.outbox_events e
      where e.type = 'stock.reorder_point_reached' and not e.payload ? 'locationId') <> 1 then
    raise exception 'second variant event';
  end if;
  v_row := better_supabase.page_stock_variants('${SOLO}') -> 'items' -> 0;
  if v_row ->> 'status' <> 'low' or (v_row ->> 'reorderPoint')::numeric <> 10 then
    raise exception 'variant page %', v_row;
  end if;
  perform better_supabase.set_reorder_point(v_variant, null, null);
  if (better_supabase.inventory_overview('${SOLO}') ->> 'lowVariantCount')::integer <> 0 then
    raise exception 'cleared point still low';
  end if;
  -- A level without a maximum suggests its reorder quantity.
  perform better_supabase.set_reorder_quantity(v_variant, v_warehouse, 7);
  perform better_supabase.adjust_stock(v_variant, v_warehouse, -6, 'damage', null);
  v_row := better_supabase.inventory_overview('${SOLO}') -> 'lowStock' -> 0;
  if (v_row ->> 'suggestedQuantity')::numeric <> 7 then
    raise exception 'level suggestion %', v_row;
  end if;
end $$;`;

    await connection?.driver.exec(check);

    expect(connection).toBeDefined();
  });
});
