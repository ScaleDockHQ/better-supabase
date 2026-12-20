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

/**
 * Purchase order tables an app made itself: an enum status with its own labels,
 * a uuid supplier without a type, a location that may be null, a date for the
 * expected day and required columns the block doesn't know.
 */
const APP = `
create type public.po_state as enum ('draft', 'sent', 'partially_received', 'received', 'closed', 'canceled');
create table public.purchase_orders (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  number bigint generated always as identity,
  supplier_id uuid not null,
  deliver_to_id uuid,
  status public.po_state not null default 'draft',
  currency text not null default 'EUR',
  exchange_rate numeric(14, 6) not null default 1,
  expected_on date,
  notes text,
  supplier_reference text,
  channel text not null default 'email',
  sent_at timestamptz,
  received_at timestamptz,
  closed_at timestamptz,
  canceled_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table public.purchase_order_lines (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  purchase_order_id uuid not null references public.purchase_orders (id) on delete cascade,
  product_id uuid not null,
  variant_id uuid not null,
  title text not null,
  position integer not null default 0,
  quantity_ordered numeric(12, 3) not null check (quantity_ordered > 0),
  quantity_received numeric(12, 3) not null default 0,
  quantity_canceled numeric(12, 3) not null default 0,
  unit_cost_cents bigint not null default 0
);
`;

const appOrders = (
  options: Readonly<Record<string, unknown>> = {},
): BlockSqlLayout => ({
  modules: {
    inventory: {
      options: {
        closedStatus: true,
        optionalPurchaseLocation: true,
        overReceipt: "confirm",
        purchaseOrderFunctions: "unchecked",
        purchaseSupplier: "company",
        repeatPurchaseVariants: true,
        ...options,
      },
      tables: {
        purchaseOrders: "public.purchase_orders",
        purchaseOrderLines: "public.purchase_order_lines",
        purchaseOrderTaxLines: null,
        requisitions: null,
        requisitionLines: null,
      },
      columns: {
        purchaseOrders: {
          tenant: "organization_id",
          location: "deliver_to_id",
          supplierType: null,
          number: null,
          expectedAt: "expected_on",
          note: "notes",
          placedAt: "sent_at",
          receivedAt: "received_at",
          closedAt: "closed_at",
          cancelledAt: "canceled_at",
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
        purchaseOrders: { status: { ordered: "sent", cancelled: "canceled" } },
      },
    },
  },
  ownTables: {
    "public.purchase_orders": "app.sql",
    "public.purchase_order_lines": "app.sql",
  },
  appColumns: {
    "public.purchase_orders": [
      { name: "supplier_reference", type: "text" },
      { name: "channel", type: "text not null" },
    ],
    "public.purchase_order_lines": [
      { name: "product_id", type: "uuid not null" },
      { name: "title", type: "text not null" },
      { name: "position", type: "integer not null" },
    ],
  },
});

const WRITES = [
  "upsert_purchase_order",
  "place_purchase_order",
  "receive_purchase_order",
  "cancel_purchase_order_quantity",
  "cancel_purchase_order",
  "close_purchase_order",
];

describe("purchaseOrderFunctions unchecked, rendered", () => {
  it("renders service-only functions and leaves out their checked twins", () => {
    const sql = sqlOf(stock, "inventory", appOrders());

    for (const name of WRITES) {
      expect(bodyOf(sql, name)).toBe("");
      expect(bodyOf(sql, `${name}_unchecked`)).not.toContain(
        "INVENTORY_FORBIDDEN",
      );
      expect(sql).toMatch(
        new RegExp(
          `grant execute on function "better_supabase"\\."${name}_unchecked"\\([^)]*\\) to service_role;`,
          "u",
        ),
      );
    }
  });

  it("gives them no entry point in an api schema", () => {
    const layout = appOrders();

    const sql = sqlOf(stock, "inventory", {
      ...layout,
      modules: { inventory: { ...layout.modules?.["inventory"], api: "api" } },
    });

    expect(sql).toContain('function "api"."adjust_stock"(');
    expect(sql).not.toMatch(/function "api"\."\w+_unchecked"/u);
  });

  it("leaves out what writes orders for a user", () => {
    const layout = {
      modules: {
        inventory: { options: { purchaseOrderFunctions: "unchecked" } },
      },
    };

    const sql = sqlOf([...stock, "orders"], "inventory", layout);

    expect(bodyOf(sql, "request_purchase")).toBe("");
    expect(bodyOf(sql, "purchase_order_from_requisitions")).toBe("");
    expect(bodyOf(sql, "receive_purchase_order_unchecked")).not.toContain(
      "receive_drop_ship",
    );
    expect(sqlOf([...stock, "orders"], "orders", layout)).not.toContain(
      '"purchase_order_from_order"(',
    );
  });

  it("refuses an unknown mode", () => {
    expect(() =>
      sqlOf(stock, "inventory", appOrders({ purchaseOrderFunctions: "some" })),
    ).toThrow(/purchaseOrderFunctions must be a boolean/u);
  });

  it("needs the one supplier type when the type column is mapped away", () => {
    expect(() =>
      sqlOf(stock, "inventory", {
        modules: {
          inventory: { columns: { purchaseOrders: { supplierType: null } } },
        },
      }),
    ).toThrow(/options\.purchaseSupplier/u);
  });
});

describe("a permission key per purchase order action, rendered", () => {
  it("checks the named keys and falls back to the purchase key", () => {
    const sql = sqlOf(stock, "inventory", {
      modules: {
        inventory: {
          permissions: {
            purchaseCreate: "orders.create",
            purchaseReceive: "orders.receive",
          },
        },
      },
    });

    const save = bodyOf(sql, "upsert_purchase_order");

    expect(save.indexOf("'orders.create'")).toBeGreaterThan(
      save.indexOf("if v_id is null then"),
    );
    expect(save).toContain("'inventory.purchase'");
    expect(bodyOf(sql, "receive_purchase_order")).toContain("'orders.receive'");
    expect(bodyOf(sql, "receive_purchase_order")).not.toContain(
      "'inventory.purchase'",
    );
    expect(bodyOf(sql, "place_purchase_order")).toContain(
      "'inventory.purchase'",
    );
  });
});

const SUPPLIER = "33333333-3333-4333-8333-333333333333";

/** Runs `body` as the service role over a product, two locations and helpers. */
const scene = (body: string): string => `do $$
declare
  v_product uuid;
  v_variant uuid;
  v_a uuid;
  v_b uuid;
  v_order uuid;
  v_line uuid;
  v_result jsonb;
  v_row record;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  v_product := (better_supabase.upsert_product('${TENANT}', null, 'Tee', null, null, 'physical') ->> 'id')::uuid;
  v_variant := (better_supabase.upsert_variant(v_product, null, 'TEE', '{}'::uuid[], null, null, null, true, false) ->> 'id')::uuid;
  v_a := (better_supabase.upsert_location('${TENANT}', null, 'A', 'A', 'warehouse') ->> 'id')::uuid;
  v_b := (better_supabase.upsert_location('${TENANT}', null, 'B', 'B', 'warehouse') ->> 'id')::uuid;
${body}
end $$;`;

/** Expects `call` to raise an error with `hint`. */
const refused = (call: string, hint: string): string => `  declare
    v_hint text;
  begin
    perform ${call};
    raise exception 'not refused: ${hint}';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then
      raise exception 'expected ${hint}, got % %', v_hint, sqlerrm;
    end if;
  end;`;

const appLine = (quantity: number, extra = ""): string =>
  `jsonb_build_object('variantId', v_variant, 'quantity', ${String(quantity)}, 'unitCost', '1000', 'fields', jsonb_build_object('product_id', v_product, 'title', 'Tee'${extra}))`;

const saveApp = (
  location: string,
  lines: string,
  rest = "",
  id = "null",
): string =>
  `better_supabase.upsert_purchase_order_unchecked('${TENANT}', ${id}, ${location}, null, '${SUPPLIER}', 'USD', '2030-02-03T00:00:00Z', ${lines}, 'Notes'${rest})`;

describe("the app's own tables behind its own function", BOOT, () => {
  const files = () => renderBlocks([...stock, "contacts"], appOrders());

  const app = database(
    () => [ROLES, APP, ...schemaOf(files())],
    () => dataOf(files()),
  );

  it("saves a uuid supplier, required columns, a date and an empty draft", async () => {
    await expect(
      app.run(
        scene(`  v_order := (${saveApp("null", "'[]'::jsonb")} ->> 'id')::uuid;
${refused("better_supabase.place_purchase_order_unchecked(v_order)", "INVENTORY_PURCHASE_ORDER_EMPTY")}
  perform ${saveApp("null", `jsonb_build_array(${appLine(4, ", 'position', 2")}, ${appLine(6)})`, `, 0.9, '{"supplier_reference":"REF-1"}'`, "v_order")};
  perform ${saveApp("null", `jsonb_build_array(${appLine(10, ", 'position', 1")})`, "", "v_order")};
  select * into v_row from public.purchase_orders where id = v_order;
  if v_row.supplier_id <> '${SUPPLIER}' or v_row.expected_on <> '2030-02-03' or v_row.exchange_rate <> 0.9
    or v_row.supplier_reference <> 'REF-1' or v_row.channel <> 'email' or v_row.deliver_to_id is not null then
    raise exception 'order %', to_jsonb(v_row);
  end if;
  select * into strict v_row from public.purchase_order_lines where purchase_order_id = v_order;
  if v_row.title <> 'Tee' or v_row.product_id <> v_product or v_row.position <> 1 then
    raise exception 'line %', to_jsonb(v_row);
  end if;
${refused(`better_supabase.upsert_purchase_order_unchecked('${TENANT}', null, null, null, 'acme', 'EUR', null, '[]', null)`, "INVENTORY_SUPPLIER_INVALID")}
${refused(`better_supabase.upsert_purchase_order_unchecked('${TENANT}', null, null, 'person', '${SUPPLIER}', 'EUR', null, '[]', null)`, "INVENTORY_SUPPLIER_INVALID")}`),
      ),
    ).resolves.toBeUndefined();
  });

  it("refuses a blocked supplier kept as a uuid", async () => {
    await expect(
      app.run(
        scene(`  insert into better_supabase.companies (id, tenant_id, name, lifecycle, supplier_status) values ('${SUPPLIER}', '${TENANT}', 'Acme', 'active', 'blocked');
${refused(saveApp("null", "'[]'::jsonb"), "PURCHASE_ORDER_SUPPLIER_BLOCKED")}`),
      ),
    ).resolves.toBeUndefined();
  });

  it("receives an order without a location at the places its lines name", async () => {
    await expect(
      app.run(
        scene(`  perform better_supabase.set_stock_item(v_variant, 'item', 0::smallint, 'lot', false, 'average', 'EUR');
  v_order := (${saveApp("null", `jsonb_build_array(${appLine(10)})`, ", 0.9")} ->> 'id')::uuid;
  perform better_supabase.place_purchase_order_unchecked(v_order);
  select id into v_line from public.purchase_order_lines where purchase_order_id = v_order;
  if exists (select 1 from better_supabase.stock_levels where incoming <> 0) then
    raise exception 'incoming without a location';
  end if;
${refused("better_supabase.receive_purchase_order_unchecked(v_order, jsonb_build_array(jsonb_build_object('lineId', v_line, 'quantity', 1)))", "INVENTORY_LOCATION_REQUIRED")}
${refused("better_supabase.receive_purchase_order_unchecked(v_order, jsonb_build_array(jsonb_build_object('lineId', v_line, 'quantity', 1, 'locationId', gen_random_uuid())))", "INVENTORY_LOCATION_NOT_FOUND")}
  -- One line in two lots at two locations, in one call.
  v_result := better_supabase.receive_purchase_order_unchecked(v_order, jsonb_build_array(
    jsonb_build_object('lineId', v_line, 'quantity', 3, 'locationId', v_a, 'lot', jsonb_build_object('code', 'L1')),
    jsonb_build_object('lineId', v_line, 'quantity', 5, 'locationId', v_b, 'lot', jsonb_build_object('code', 'L2'))));
  if v_result ->> 'status' <> 'partially_received' or (v_result ->> 'backordered')::numeric <> 2
    or (select on_hand from better_supabase.stock_levels where variant_id = v_variant and location_id = v_a) <> 3
    or (select on_hand from better_supabase.stock_levels where variant_id = v_variant and location_id = v_b) <> 5
    or (select count(*) from better_supabase.stock_lots) <> 2
    or (select count(distinct detail ->> 'locationId') from better_supabase.inventory_receipt_lines) <> 2 then
    raise exception 'receipt %', v_result;
  end if;
  -- 1000 US cents at 0.9 are 900 euro cents.
  if (select average_cost from better_supabase.stock_items where variant_id = v_variant) <> 900 then
    raise exception 'average cost %', (select average_cost from better_supabase.stock_items where variant_id = v_variant);
  end if;
  -- Two lines of one call can't pass the ordered quantity together either.
${refused("better_supabase.receive_purchase_order_unchecked(v_order, jsonb_build_array(jsonb_build_object('lineId', v_line, 'quantity', 2, 'locationId', v_a, 'lot', jsonb_build_object('code', 'L1')), jsonb_build_object('lineId', v_line, 'quantity', 1, 'locationId', v_a, 'lot', jsonb_build_object('code', 'L1'))))", "INVENTORY_OVER_RECEIPT")}`),
      ),
    ).resolves.toBeUndefined();
  });

  it("takes more than was ordered only when the receipt confirms it", async () => {
    await expect(
      app.run(
        scene(`  v_order := (${saveApp("v_a", `jsonb_build_array(${appLine(4)})`)} ->> 'id')::uuid;
  perform better_supabase.place_purchase_order_unchecked(v_order);
  select id into v_line from public.purchase_order_lines where purchase_order_id = v_order;
  v_result := better_supabase.receive_purchase_order_unchecked(v_order, jsonb_build_array(jsonb_build_object('lineId', v_line, 'quantity', 4, 'locationId', v_b)));
  if v_result ->> 'status' <> 'received' or (select received_at from public.purchase_orders where id = v_order) is null
    or (select incoming from better_supabase.stock_levels where variant_id = v_variant and location_id = v_a) <> 0 then
    raise exception 'received %', v_result;
  end if;
${refused("better_supabase.receive_purchase_order_unchecked(v_order, jsonb_build_array(jsonb_build_object('lineId', v_line, 'quantity', 1)))", "INVENTORY_OVER_RECEIPT")}
  v_result := better_supabase.receive_purchase_order_unchecked(v_order, jsonb_build_array(jsonb_build_object('lineId', v_line, 'quantity', 1, 'allowOverReceipt', true)));
  if v_result ->> 'status' <> 'received' or (select quantity_received from public.purchase_order_lines where id = v_line) <> 5 then
    raise exception 'over receipt %', v_result;
  end if;`),
      ),
    ).resolves.toBeUndefined();
  });

  it("closes and cancels with the times and the canceled quantity", async () => {
    await expect(
      app.run(
        scene(`  v_order := (${saveApp("v_a", `jsonb_build_array(${appLine(10)})`)} ->> 'id')::uuid;
  perform better_supabase.place_purchase_order_unchecked(v_order);
  select id into v_line from public.purchase_order_lines where purchase_order_id = v_order;
  perform better_supabase.receive_purchase_order_unchecked(v_order, jsonb_build_array(jsonb_build_object('lineId', v_line, 'quantity', 4)));
  perform better_supabase.close_purchase_order_unchecked(v_order);
  select o.status::text as status, o.closed_at, o.received_at, l.quantity_canceled into v_row
  from public.purchase_orders o join public.purchase_order_lines l on l.purchase_order_id = o.id where o.id = v_order;
  if v_row.status <> 'closed' or v_row.closed_at is null or v_row.received_at is not null or v_row.quantity_canceled <> 6
    or (select incoming from better_supabase.stock_levels where variant_id = v_variant) <> 0 then
    raise exception 'closed %', to_jsonb(v_row);
  end if;
  v_order := (${saveApp("v_a", `jsonb_build_array(${appLine(10)})`)} ->> 'id')::uuid;
  perform better_supabase.place_purchase_order_unchecked(v_order);
  perform better_supabase.cancel_purchase_order_unchecked(v_order);
  if (select canceled_at from public.purchase_orders where id = v_order and status = 'canceled') is null then
    raise exception 'canceled without a time';
  end if;`),
      ),
    ).resolves.toBeUndefined();
  });

  it("is reachable for a user only through the app's function", async () => {
    await expect(
      app.run(`create function public.send_order(p_order uuid) returns boolean
language plpgsql security definer set search_path = '' as $fn$
begin
  if auth.uid() is null then
    raise exception 'sign in' using errcode = '42501';
  end if;
  return better_supabase.place_purchase_order_unchecked(p_order);
end;
$fn$;
grant execute on function public.send_order(uuid) to authenticated;
${scene(`  v_order := (${saveApp("v_a", `jsonb_build_array(${appLine(1)})`)} ->> 'id')::uuid;
  perform set_config('test.order', v_order::text, true);`)}
set local role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', true), set_config('request.jwt.claim.sub', '44444444-4444-4444-8444-444444444444', true);
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"44444444-4444-4444-8444-444444444444"}', true);
do $$
begin
  begin
    perform better_supabase.place_purchase_order_unchecked(current_setting('test.order')::uuid);
    raise exception 'called the block function';
  exception when insufficient_privilege then
    null;
  end;
  if not public.send_order(current_setting('test.order')::uuid) then
    raise exception 'not sent';
  end if;
end $$;`),
    ).resolves.toBeUndefined();
  });
});

describe("the block's own tables with their defaults", BOOT, () => {
  const files = () => renderBlocks(stock);

  const blocks = database(
    () => [ROLES, ...schemaOf(files())],
    () => dataOf(files()),
  );

  const order = (rate: string): string =>
    `(better_supabase.upsert_purchase_order('${TENANT}', null, v_a, 'company', 'acme', 'JPY', null,
    jsonb_build_array(jsonb_build_object('variantId', v_variant, 'quantity', 2, 'unitCost', '1000')), null, null, ${rate}) ->> 'id')::uuid`;

  it("converts between currencies with other minor units and fails without a rate", async () => {
    await expect(
      blocks.run(
        scene(`  perform better_supabase.set_stock_item(v_variant, 'item', 0::smallint, 'none', false, 'average', 'EUR');
  v_order := ${order("0.006")};
  perform better_supabase.place_purchase_order(v_order);
  select id into v_line from better_supabase.purchase_order_lines where purchase_order_id = v_order;
  perform better_supabase.receive_purchase_order(v_order, jsonb_build_array(jsonb_build_object('lineId', v_line, 'quantity', 2, 'locationId', v_b)));
  -- 1000 yen at 0.006 are 6 euros, or 600 cents.
  if (select average_cost from better_supabase.stock_items where variant_id = v_variant) <> 600
    or (select location_id from better_supabase.inventory_receipts) <> v_b
    or (select incoming from better_supabase.stock_levels where location_id = v_a) <> 0 then
    raise exception 'average cost %', (select average_cost from better_supabase.stock_items where variant_id = v_variant);
  end if;
  v_order := ${order("null")};
  perform better_supabase.place_purchase_order(v_order);
  select id into v_line from better_supabase.purchase_order_lines where purchase_order_id = v_order;
${refused("better_supabase.receive_purchase_order(v_order, jsonb_build_array(jsonb_build_object('lineId', v_line, 'quantity', 2)))", "INVENTORY_COST_CURRENCY_MISMATCH")}
${refused(order("0"), "INVENTORY_EXCHANGE_RATE_INVALID")}
${refused(`better_supabase.upsert_purchase_order('${TENANT}', null, null, null, null, 'EUR', null, '[]', null)`, "INVENTORY_LOCATION_NOT_FOUND")}`),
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
      renderBlocks(stock, {
        modules: { inventory: { options: { optionalPurchaseLocation: true } } },
      });

    const blocks = database(
      () => [ROLES, ...schemaOf(before())],
      () => [...dataOf(before()), ...dataOf(after())],
    );

    it("lets the location of the block's own table be null", async () => {
      await expect(
        blocks.run(`do $$
begin
  insert into better_supabase.purchase_orders (tenant_id, currency) values ('${TENANT}', 'EUR');
end $$;`),
      ).resolves.toBeUndefined();
    });
  },
);
