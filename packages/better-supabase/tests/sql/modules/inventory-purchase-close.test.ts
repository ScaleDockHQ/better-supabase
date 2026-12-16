import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";
import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

const sqlOf = (
  names: readonly string[],
  module: string,
  layout: BlockSqlLayout = {},
): string =>
  renderBlocks([...names], layout)
    .filter((file) => file.module === module)
    .map((file) => file.contents)
    .join("\n");

/** The body of the function `name`, up to its closing `$$`. */
const bodyOf = (sql: string, name: string): string => {
  const start = sql.indexOf(`function "better_supabase"."${name}"(`);

  return start === -1 ? "" : sql.slice(start, sql.indexOf("$$;", start));
};

const stock = ["catalog", "inventory", "outbox"];

const ROLES = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 60_000 };

/**
 * One database for a describe: `migrations` and the data files of `files` are
 * applied once in `beforeAll`, so the boot doesn't count against a test's own
 * limit, and each check runs in a transaction that is rolled back.
 */
function database(
  migrations: () => readonly string[],
  seed: () => readonly string[],
): { readonly run: (check: string) => Promise<void> } {
  let connection: PgliteConnection | undefined;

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

    await migrateLite(connection, [...migrations()]);

    for (const sql of seed()) {
      await connection.driver.exec(sql);
    }
  }, 120_000);

  afterAll(async () => {
    await connection?.close();
  });

  return {
    run: async (check) => {
      const driver = connection?.driver;

      if (!driver) {
        throw new Error("the database did not boot");
      }

      await driver.exec("begin");

      try {
        await driver.exec(check);
      } finally {
        await driver.exec("rollback");
      }
    },
  };
}

/** The schema files of `files`, without btree_gist, which PGlite lacks. */
const schemaOf = (files: ReturnType<typeof renderBlocks>): string[] =>
  files
    .filter((file) => file.kind === "schema")
    .map((file) =>
      file.contents.replaceAll(
        /^create extension[^;]*btree_gist[^;]*;$/gimu,
        "",
      ),
    );

const dataOf = (files: ReturnType<typeof renderBlocks>): string[] =>
  files.filter((file) => file.kind === "data").map((file) => file.contents);

const TENANT = "11111111-1111-4111-8111-111111111111";

const inventoryWith = (
  options: Readonly<Record<string, unknown>>,
): BlockSqlLayout => ({ modules: { inventory: { options } } });

describe("closed purchase orders and over-receipt, rendered", () => {
  it("renders the same purchase order functions by default", () => {
    const sql = sqlOf(stock, "inventory");

    expect(sql).not.toContain('"close_purchase_order"(');
    expect(sql).toContain("'received', 'cancelled'))");
    expect(bodyOf(sql, "receive_purchase_order")).toContain(
      "if v_line.received + v_line.quantity > v_line.ordered then",
    );
    expect(sql).not.toContain("pg_get_constraintdef");
  });

  it("adds close_purchase_order and the closed status with closedStatus", () => {
    const sql = sqlOf(
      stock,
      "inventory",
      inventoryWith({ closedStatus: true }),
    );

    expect(bodyOf(sql, "close_purchase_order")).toContain(
      "'purchase_order.closed'",
    );
    expect(sql).toContain("'received', 'closed', 'cancelled'))");
  });

  it("maps the closed label to the app's value", () => {
    const sql = sqlOf(stock, "inventory", {
      modules: {
        inventory: {
          options: { closedStatus: true },
          values: { purchaseOrders: { status: { closed: "done" } } },
        },
      },
    });

    expect(bodyOf(sql, "close_purchase_order")).toContain(`"status" = 'done'`);
  });

  it("drops the receipt limit with overReceipt true and keeps a tolerance", () => {
    const open = bodyOf(
      sqlOf(stock, "inventory", inventoryWith({ overReceipt: true })),
      "receive_purchase_order",
    );

    expect(open).not.toContain("INVENTORY_OVER_RECEIPT");
    expect(open).toContain(
      "least(v_line.quantity, greatest(v_line.ordered - v_line.received, 0))",
    );

    const tolerance = bodyOf(
      sqlOf(stock, "inventory", inventoryWith({ overReceipt: 5 })),
      "receive_purchase_order",
    );

    expect(tolerance).toContain(
      "> v_line.ordered + v_line.ordered * 5 / 100.0 then",
    );
  });

  it("refuses an over-receipt tolerance below 0", () => {
    expect(() =>
      sqlOf(stock, "inventory", inventoryWith({ overReceipt: -1 })),
    ).toThrow(/overReceipt must be a boolean, "confirm" or a tolerance/u);
  });

  it("writes a percent tax rate to the app's line table with lineRates percent", () => {
    const sql = sqlOf(stock, "inventory", {
      modules: {
        inventory: {
          options: { lineRates: "percent" },
          tables: { purchaseOrderLines: "public.purchase_order_lines" },
          columns: { purchaseOrderLines: { taxRateBps: "vat_rate" } },
        },
      },
      ownTables: { "public.purchase_order_lines": "app.sql" },
    });

    expect(bodyOf(sql, "upsert_purchase_order")).toContain(
      "((e ->> 'taxRateBps')::integer / 100.0)",
    );
  });

  it("refuses lineRates percent over the block's own line table", () => {
    expect(() =>
      sqlOf(stock, "inventory", inventoryWith({ lineRates: "percent" })),
    ).toThrow(/needs your own line table/u);
  });
});

const flow = (body: string): string => `do $$
declare
  v_product uuid;
  v_variant uuid;
  v_location uuid;
  v_order uuid;
  v_line uuid;
  v_result jsonb;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  v_product := (better_supabase.upsert_product('${TENANT}', null, 'Tee', null, null, 'physical') ->> 'id')::uuid;
  v_variant := (better_supabase.upsert_variant(v_product, null, 'TEE', '{}'::uuid[], null, null, null, true, false) ->> 'id')::uuid;
  v_location := (better_supabase.upsert_location('${TENANT}', null, 'WH', 'Warehouse', 'warehouse') ->> 'id')::uuid;
  v_order := (better_supabase.upsert_purchase_order('${TENANT}', null, v_location, null, null, 'EUR', null,
    jsonb_build_array(jsonb_build_object('variantId', v_variant, 'quantity', 10, 'unitCost', '500')), null) ->> 'id')::uuid;
  perform better_supabase.place_purchase_order(v_order);
  select id into v_line from better_supabase.purchase_order_lines where purchase_order_id = v_order;
${body}
end $$;`;

describe("closing short and receiving over, in a database", BOOT, () => {
  const files = () =>
    renderBlocks(stock, inventoryWith({ closedStatus: true, overReceipt: 10 }));

  const blocks = database(
    () => [ROLES, ...schemaOf(files())],
    () => dataOf(files()),
  );

  it("closes a partly received order and stops counting the rest as incoming", async () => {
    await expect(
      blocks.run(
        flow(`  perform better_supabase.receive_purchase_order(v_order, jsonb_build_array(jsonb_build_object('lineId', v_line, 'quantity', 4)));
  perform better_supabase.close_purchase_order(v_order);
  if (select status from better_supabase.purchase_orders where id = v_order) <> 'closed'
    or (select incoming from better_supabase.stock_levels where variant_id = v_variant) <> 0
    or (select on_hand from better_supabase.stock_levels where variant_id = v_variant) <> 4 then
    raise exception 'after close %', (select to_jsonb(l) from better_supabase.stock_levels l where variant_id = v_variant);
  end if;
  if not exists (select 1 from better_supabase.outbox_events where type = 'purchase_order.closed') then
    raise exception 'no closed event';
  end if;
  begin
    perform better_supabase.receive_purchase_order(v_order, jsonb_build_array(jsonb_build_object('lineId', v_line, 'quantity', 1)));
    raise exception 'received into a closed order';
  exception when others then
    if sqlerrm = 'received into a closed order' then
      raise;
    end if;
  end;`),
      ),
    ).resolves.toBeUndefined();
  });

  it("receives up to the tolerance over the order and no further", async () => {
    await expect(
      blocks.run(
        flow(`  v_result := better_supabase.receive_purchase_order(v_order, jsonb_build_array(jsonb_build_object('lineId', v_line, 'quantity', 11)));
  if v_result ->> 'status' <> 'received' or (v_result ->> 'backordered')::numeric <> 0
    or (select incoming from better_supabase.stock_levels where variant_id = v_variant) <> 0
    or (select on_hand from better_supabase.stock_levels where variant_id = v_variant) <> 11 then
    raise exception 'after over-receipt % %', v_result, (select to_jsonb(l) from better_supabase.stock_levels l where variant_id = v_variant);
  end if;
  begin
    perform better_supabase.receive_purchase_order(v_order, jsonb_build_array(jsonb_build_object('lineId', v_line, 'quantity', 1)));
    raise exception 'received past the tolerance';
  exception when others then
    if sqlerrm = 'received past the tolerance' then
      raise;
    end if;
  end;`),
      ),
    ).resolves.toBeUndefined();
  });
});

describe(
  "turning the options on over an install made without them",
  BOOT,
  () => {
    const before = () => renderBlocks(stock);

    const after = () =>
      renderBlocks(
        stock,
        inventoryWith({ closedStatus: true, overReceipt: true }),
      );

    const blocks = database(
      () => [ROLES, ...schemaOf(before())],
      () => [...dataOf(before()), ...dataOf(after())],
    );

    it("widens the status and received checks of the block's own tables", async () => {
      await expect(
        blocks.run(`do $$
begin
  if pg_get_constraintdef((select oid from pg_constraint where conname = 'purchase_orders_status_check')) not like '%''closed''%' then
    raise exception 'status check not widened';
  end if;
  if pg_get_constraintdef((select oid from pg_constraint where conname = 'purchase_order_lines_quantity_received_check')) like '%<=%' then
    raise exception 'received check not widened';
  end if;
end $$;`),
      ).resolves.toBeUndefined();
    });
  },
);
