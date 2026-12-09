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

/**
 * Purchase order tables an app keeps itself: no location, supplier type or text
 * number.
 */
const appOrders: BlockSqlLayout = {
  modules: {
    inventory: {
      options: { purchaseOrderFunctions: false },
      tables: {
        purchaseOrders: "public.purchase_orders",
        purchaseOrderLines: "public.purchase_order_lines",
        purchaseOrderTaxLines: null,
      },
      columns: {
        purchaseOrders: {
          tenant: "organization_id",
          location: null,
          supplierType: null,
          supplierId: null,
          number: null,
          expectedAt: null,
          note: null,
          placedAt: "sent_at",
          exchangeRate: null,
          shipTo: null,
          originType: null,
          originId: null,
        },
        purchaseOrderLines: {
          tenant: "organization_id",
          unitCost: "unit_cost_cents",
          taxCode: null,
          taxRateBps: null,
        },
      },
      values: {
        purchaseOrders: {
          status: {
            ordered: "sent",
            received: ["received", "closed"],
            cancelled: "canceled",
          },
        },
      },
    },
  },
  ownTables: {
    "public.purchase_orders": "app.sql",
    "public.purchase_order_lines": "app.sql",
  },
};

describe("purchase orders over the app's tables", () => {
  it("leaves out the purchase order functions with purchaseOrderFunctions false", () => {
    const sql = sqlOf(stock, "inventory", appOrders);

    for (const name of [
      "upsert_purchase_order",
      "place_purchase_order",
      "receive_purchase_order",
      "cancel_purchase_order",
      "purchase_order_from_requisitions",
      "request_purchase",
    ]) {
      expect(sql).not.toContain(`"better_supabase"."${name}"(`);
    }

    expect(sql).not.toContain('add column if not exists "location_id"');
    expect(sql).not.toContain('add column if not exists "supplier_type"');
    expect(sql).not.toContain('add column if not exists "number"');
  });

  it("leaves out the drop ship and the material purchase that write orders", () => {
    const orders = sqlOf([...stock, "orders"], "orders", appOrders);

    expect(orders).not.toContain('"purchase_order_from_order"(');
    expect(sqlOf([...stock, "orders"], "orders")).toContain(
      '"purchase_order_from_order"(',
    );
  });

  it("keeps the three-way match over the mapped lines", () => {
    const sql = sqlOf(
      [...stock, "contacts", "invoices"],
      "invoices",
      appOrders,
    );

    const match = bodyOf(sql, "invoice_match_result");

    expect(match).toContain('from "public"."purchase_order_lines" y');
    expect(match).toContain('y."unit_cost_cents"');
  });

  it("refuses to map a written column away while the functions are on", () => {
    expect(() =>
      sqlOf(stock, "inventory", {
        modules: {
          inventory: { columns: { purchaseOrders: { location: null } } },
        },
      }),
    ).toThrow(/maps location to null.*purchaseOrderFunctions to false/u);
  });

  it("adds the written columns to an adopted table that lacks them, as before", () => {
    const sql = sqlOf(stock, "inventory", {
      modules: {
        inventory: {
          tables: {
            purchaseOrders: "public.purchase_orders",
            purchaseOrderLines: "public.purchase_order_lines",
          },
        },
      },
      ownTables: {
        "public.purchase_orders": "app.sql",
        "public.purchase_order_lines": "app.sql",
      },
      ownColumns: {
        "public.purchase_orders": ["id", "tenant_id", "status", "currency"],
      },
    });

    for (const column of [
      "location_id",
      "supplier_type",
      "supplier_id",
      "expected_at",
      "note",
      "placed_at",
    ]) {
      expect(sql).toMatch(
        new RegExp(
          `alter table "public"\\."purchase_orders" add column if not exists "${column}"`,
          "u",
        ),
      );
    }

    expect(bodyOf(sql, "place_purchase_order")).toContain(
      '"placed_at" = now()',
    );
  });

  it("maps the app's status values both ways", () => {
    const sql = sqlOf(stock, "inventory", {
      modules: {
        inventory: {
          values: {
            purchaseOrders: {
              status: {
                ordered: "sent",
                received: ["received", "closed"],
                cancelled: "canceled",
              },
            },
          },
        },
      },
    });

    const place = bodyOf(sql, "place_purchase_order");

    expect(place).toContain(`"status" = 'sent'`);
    expect(place).toContain(`when 'closed' then 'received'`);
    expect(bodyOf(sql, "cancel_purchase_order")).toContain(`= 'canceled'`);
  });
});

describe("a variant on several lines of one order", () => {
  const repeat: BlockSqlLayout = {
    modules: { inventory: { options: { repeatPurchaseVariants: true } } },
  };

  it("drops the unique key and indexes the order instead", () => {
    const sql = sqlOf(stock, "inventory", repeat);

    const lines = sql.slice(
      sql.indexOf('create table "better_supabase"."purchase_order_lines"'),
    );

    const table = lines.slice(0, lines.indexOf(");"));

    expect(table).not.toMatch(/unique \("purchase_order_id", "variant_id"\)/u);
    expect(sql).toContain(
      'purchase_order_lines_order_idx on "better_supabase"."purchase_order_lines" ("purchase_order_id")',
    );
    expect(bodyOf(sql, "upsert_purchase_order")).not.toContain(
      "count(distinct e ->> 'variantId')",
    );
  });

  it("keeps the unique key by default and sums repeated variants when placing", () => {
    const sql = sqlOf(stock, "inventory");

    expect(sql).toMatch(/unique \("purchase_order_id", "variant_id"\)/u);
    expect(bodyOf(sql, "upsert_purchase_order")).toContain(
      "count(distinct e ->> 'variantId')",
    );
    expect(bodyOf(sql, "place_purchase_order")).toContain(
      'group by y."variant_id"',
    );
    expect(bodyOf(sql, "cancel_purchase_order")).toContain(
      'group by z."variant_id"',
    );
  });
});

const TENANT = "11111111-1111-4111-8111-111111111111";
const ORDER = "22222222-2222-4222-8222-222222222222";

// An app that keeps its own purchase orders: an enum status with values the
// block lacks, a bigint number, no location or supplier type, product and
// variant in separate columns, and a variant repeated on one order. Its bill
// lines keep the variant apart from the product too.
const APP = `
create type public.po_state as enum ('draft', 'sent', 'partially_received', 'received', 'closed', 'canceled');
create table public.purchase_orders (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  number bigint,
  supplier_id uuid,
  status public.po_state not null default 'draft',
  currency text not null default 'EUR',
  sent_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table public.purchase_order_lines (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  purchase_order_id uuid not null references public.purchase_orders (id) on delete cascade,
  product_id uuid not null,
  variant_id uuid not null,
  quantity_ordered numeric(12, 3) not null,
  quantity_received numeric(12, 3) not null default 0,
  quantity_canceled numeric(12, 3) not null default 0,
  unit_cost_cents bigint not null default 0
);
create table public.bill_lines (
  id uuid primary key default gen_random_uuid(),
  variant_id uuid
);
`;

describe("the three-way match over the app's purchase orders", BOOT, () => {
  const layout: BlockSqlLayout = {
    ...appOrders,
    modules: {
      ...appOrders.modules,
      invoices: {
        tables: { lines: "public.bill_lines" },
        options: { matchVariantColumn: "variant_id" },
      },
    },
    ownTables: { ...appOrders.ownTables, "public.bill_lines": "app.sql" },
  };

  const files = () => renderBlocks([...stock, "invoices"], layout);

  const app = database(
    () => [ROLES, APP, ...schemaOf(files())],
    () => dataOf(files()),
  );

  it("sums a repeated variant and keys bill lines by their variant column", async () => {
    const check = `do $$
declare
  v_product uuid;
  v_variant uuid;
  v_bill uuid;
  v_match jsonb;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  v_product := (better_supabase.upsert_product('${TENANT}', null, 'Tee', null, null, 'physical') ->> 'id')::uuid;
  v_variant := (better_supabase.upsert_variant(v_product, null, 'TEE', '{}'::uuid[], null, null, null, true, false) ->> 'id')::uuid;
  insert into public.purchase_orders (id, organization_id, status) values ('${ORDER}', '${TENANT}', 'sent');
  insert into public.purchase_order_lines (organization_id, purchase_order_id, product_id, variant_id, quantity_ordered, quantity_received, unit_cost_cents)
  values ('${TENANT}', '${ORDER}', v_product, v_variant, 4, 4, 500), ('${TENANT}', '${ORDER}', v_product, v_variant, 6, 6, 500);
  v_bill := (better_supabase.create_invoice('${TENANT}',
    jsonb_build_object('title', 'Tees', 'currency', 'EUR', 'direction', 'purchase', 'purchaseOrderId', '${ORDER}'),
    jsonb_build_array(jsonb_build_object('description', 'Tee', 'quantity', 10, 'unitAmount', '500',
      'product', jsonb_build_object('type', 'product', 'id', v_product)))) ->> 'id')::uuid;
  -- The app writes the variant of each bill line itself.
  update public.bill_lines set variant_id = v_variant where parent_id = v_bill;
  v_match := better_supabase.invoice_match_result(v_bill);
  if v_match ->> 'status' <> 'matched' or (v_match -> 'lines' -> 0 ->> 'orderedQuantity')::numeric <> 10
    or v_match -> 'lines' -> 0 ->> 'variantId' <> v_variant::text then
    raise exception 'match %', v_match;
  end if;
  update public.purchase_order_lines set quantity_received = 2 where quantity_ordered = 4;
  update public.purchase_orders set status = 'closed' where id = '${ORDER}';
  v_match := better_supabase.invoice_match_result(v_bill);
  if v_match ->> 'status' <> 'quantity_variance' then
    raise exception 'short receipt %', v_match;
  end if;
end $$;`;

    await expect(app.run(check)).resolves.toBeUndefined();
  });
});

describe("repeated variants through the block's functions", BOOT, () => {
  const files = () =>
    renderBlocks(stock, {
      modules: { inventory: { options: { repeatPurchaseVariants: true } } },
    });

  const blocks = database(
    () => [ROLES, ...schemaOf(files())],
    () => dataOf(files()),
  );

  it("counts every line as incoming and takes back what is still owed", async () => {
    const check = `do $$
declare
  v_product uuid;
  v_variant uuid;
  v_location uuid;
  v_order uuid;
  v_line uuid;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  v_product := (better_supabase.upsert_product('${TENANT}', null, 'Tee', null, null, 'physical') ->> 'id')::uuid;
  v_variant := (better_supabase.upsert_variant(v_product, null, 'TEE', '{}'::uuid[], null, null, null, true, false) ->> 'id')::uuid;
  v_location := (better_supabase.upsert_location('${TENANT}', null, 'WH', 'Warehouse', 'warehouse') ->> 'id')::uuid;
  v_order := (better_supabase.upsert_purchase_order('${TENANT}', null, v_location, null, null, 'EUR', null,
    jsonb_build_array(
      jsonb_build_object('variantId', v_variant, 'quantity', 4, 'unitCost', '500'),
      jsonb_build_object('variantId', v_variant, 'quantity', 6, 'unitCost', '450')), null) ->> 'id')::uuid;
  perform better_supabase.place_purchase_order(v_order);
  if (select incoming from better_supabase.stock_levels where variant_id = v_variant) <> 10 then
    raise exception 'incoming after place';
  end if;
  select id into v_line from better_supabase.purchase_order_lines where purchase_order_id = v_order and quantity_ordered = 4;
  perform better_supabase.receive_purchase_order(v_order, jsonb_build_array(jsonb_build_object('lineId', v_line, 'quantity', 4)));
  perform better_supabase.cancel_purchase_order(v_order);
  if (select incoming from better_supabase.stock_levels where variant_id = v_variant) <> 0
    or (select on_hand from better_supabase.stock_levels where variant_id = v_variant) <> 4 then
    raise exception 'after cancel %', (select to_jsonb(l) from better_supabase.stock_levels l where variant_id = v_variant);
  end if;
end $$;`;

    await expect(blocks.run(check)).resolves.toBeUndefined();
  });
});
