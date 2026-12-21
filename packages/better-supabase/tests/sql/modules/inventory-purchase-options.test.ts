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

  it("writes taxRateBps independently of purchaseOrderTaxLines and skips it when disabled", () => {
    const disabled = sqlOf(stock, "inventory", appOrders());

    expect(bodyOf(disabled, "upsert_purchase_order_unchecked")).not.toContain(
      "taxRateBps",
    );
    expect(bodyOf(disabled, "purchase_order_tax_lines")).toBe("");

    const bpsNoSummary = sqlOf(stock, "inventory", {
      modules: { inventory: { tables: { purchaseOrderTaxLines: null } } },
    });

    const bpsSave = bodyOf(bpsNoSummary, "upsert_purchase_order");

    expect(bpsSave).toContain('"tax_rate_bps"');
    expect(bpsSave).toContain('"tax_code"');
    expect(bpsSave).toContain("e ? 'taxRateBps'");
    expect(bpsSave).not.toContain("purchase_order_tax_lines");
    expect(bodyOf(bpsNoSummary, "purchase_order_tax_lines")).toBe("");

    const base = appOrders({ lineRates: "percent" });
    const inv = base.modules?.["inventory"];

    const percentNoSummary = sqlOf([...stock, "invoices"], "inventory", {
      ...base,
      modules: {
        inventory: {
          ...inv,
          columns: {
            ...inv?.columns,
            purchaseOrderLines: {
              ...inv?.columns?.["purchaseOrderLines"],
              taxRateBps: "vat_rate",
            },
          },
        },
      },
    });

    const percentSave = bodyOf(
      percentNoSummary,
      "upsert_purchase_order_unchecked",
    );

    expect(percentSave).toContain('"vat_rate"');
    expect(percentSave).toContain("((e ->> 'taxRateBps')::integer / 100.0)");
    expect(percentSave).toContain("better_supabase.column_default");
    expect(bodyOf(percentNoSummary, "purchase_order_tax_lines")).toBe("");

    const invoicesSql = sqlOf(
      [...stock, "document-links", "invoices"],
      "invoices",
      {
        ...base,
        modules: {
          inventory: {
            ...inv,
            options: {
              ...inv?.options,
              purchaseOrderFunctions: true,
              purchaseSupplier: undefined,
            },
            columns: {
              ...inv?.columns,
              purchaseOrders: {
                ...inv?.columns?.["purchaseOrders"],
                supplierType: undefined,
              },
              purchaseOrderLines: {
                ...inv?.columns?.["purchaseOrderLines"],
                taxRateBps: "vat_rate",
              },
            },
          },
        },
      },
    );

    expect(bodyOf(invoicesSql, "invoice_from_purchase_order")).toContain(
      'round(y."vat_rate" * 100)::integer',
    );
  });

  it("uses mapped purchase order statuses in reconcile_incoming and available_to_promise", () => {
    const mapped = sqlOf(stock, "inventory", appOrders());

    expect(bodyOf(mapped, "reconcile_incoming")).toContain(
      `o."status" in ('sent', 'partially_received')`,
    );
    expect(bodyOf(mapped, "available_to_promise")).toContain(
      `o."status" in ('sent', 'partially_received')`,
    );
    expect(bodyOf(mapped, "available_to_promise")).toContain(
      'l."quantity_canceled"',
    );

    const defaults = sqlOf(stock, "inventory");

    expect(bodyOf(defaults, "reconcile_incoming")).toContain(
      `o."status" in ('ordered', 'partially_received')`,
    );
    expect(bodyOf(defaults, "available_to_promise")).toContain(
      `o."status" in ('ordered', 'partially_received')`,
    );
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

const OTHER_TENANT = "22222222-2222-4222-8222-222222222222";

const APP_WITH_VAT = `${APP}
alter table public.purchase_order_lines
  add column vat_rate numeric(5, 2) not null default 0 check (vat_rate >= 0 and vat_rate <= 100);
`;

const appOrdersWithVat = (): BlockSqlLayout => {
  const base = appOrders({ lineRates: "percent" });
  const inv = base.modules?.["inventory"];

  return {
    ...base,
    modules: {
      inventory: {
        ...inv,
        columns: {
          ...inv?.columns,
          purchaseOrderLines: {
            ...inv?.columns?.["purchaseOrderLines"],
            taxRateBps: "vat_rate",
          },
        },
      },
    },
  };
};

describe(
  "mapped percent tax, reconcile_incoming and available_to_promise",
  BOOT,
  () => {
    const files = () =>
      renderBlocks([...stock, "contacts"], appOrdersWithVat());

    const app = database(
      () => [ROLES, APP_WITH_VAT, ...schemaOf(files())],
      () => dataOf(files()),
    );

    it("stores fractional percent rates without tax summary tables and validates invalid rates", async () => {
      await expect(
        app.run(
          scene(`  v_order := (${saveApp(
            "v_a",
            `jsonb_build_array(
              jsonb_build_object('variantId', v_variant, 'quantity', 2, 'unitCost', '1000', 'taxRateBps', 725, 'fields', jsonb_build_object('product_id', v_product, 'title', 'Reduced', 'position', 0)),
              jsonb_build_object('variantId', v_variant, 'quantity', 1, 'unitCost', '500', 'taxRateBps', 2100, 'fields', jsonb_build_object('product_id', v_product, 'title', 'Standard', 'position', 1)),
              jsonb_build_object('variantId', v_variant, 'quantity', 3, 'unitCost', '100', 'fields', jsonb_build_object('product_id', v_product, 'title', 'Defaulted', 'position', 2))
            )`,
          )} ->> 'id')::uuid;
  if (select string_agg(position || ':' || vat_rate::text, ',' order by position) from public.purchase_order_lines where purchase_order_id = v_order) <> '0:7.25,1:21.00,2:0.00' then
    raise exception 'rates %', (select string_agg(position || ':' || vat_rate::text, ',' order by position) from public.purchase_order_lines where purchase_order_id = v_order);
  end if;
${refused(saveApp("v_a", `jsonb_build_array(jsonb_build_object('variantId', v_variant, 'quantity', 1, 'unitCost', '100', 'taxRateBps', -1, 'fields', jsonb_build_object('product_id', v_product, 'title', 'Neg')))`), "INVENTORY_LINES_INVALID")}
${refused(saveApp("v_a", `jsonb_build_array(jsonb_build_object('variantId', v_variant, 'quantity', 1, 'unitCost', '100', 'taxRateBps', 100001, 'fields', jsonb_build_object('product_id', v_product, 'title', 'High')))`), "INVENTORY_LINES_INVALID")}
${refused(saveApp("v_a", `jsonb_build_array(jsonb_build_object('variantId', v_variant, 'quantity', 1, 'unitCost', '100', 'taxRateBps', null, 'fields', jsonb_build_object('product_id', v_product, 'title', 'Null')))`), "INVENTORY_LINES_INVALID")}
${refused(saveApp("v_a", `jsonb_build_array(jsonb_build_object('variantId', v_variant, 'quantity', 1, 'unitCost', '100', 'taxRateBps', 'abc', 'fields', jsonb_build_object('product_id', v_product, 'title', 'Bad')))`), "INVENTORY_LINES_INVALID")}`),
        ),
      ).resolves.toBeUndefined();
    });

    it("reconciles mapped incoming stock, inserts missing levels, clears stale values and respects filters", async () => {
      await expect(
        app.run(
          scene(`  declare
    v_product2 uuid;
    v_variant2 uuid;
    v_other_product uuid;
    v_other_variant uuid;
    v_other_loc uuid;
    v_po_missing uuid;
    v_po_partial uuid;
    v_po_over uuid;
    v_po_noloc uuid;
    v_po_draft uuid;
    v_po_other uuid;
    v_changed integer;
  begin
    v_product2 := (better_supabase.upsert_product('${TENANT}', null, 'Tee 2', null, null, 'physical') ->> 'id')::uuid;
    v_variant2 := (better_supabase.upsert_variant(v_product2, null, 'TEE-2', '{}'::uuid[], null, null, null, true, false) ->> 'id')::uuid;
    v_other_product := (better_supabase.upsert_product('${OTHER_TENANT}', null, 'Other', null, null, 'physical') ->> 'id')::uuid;
    v_other_variant := (better_supabase.upsert_variant(v_other_product, null, 'OTH', '{}'::uuid[], null, null, null, true, false) ->> 'id')::uuid;
    v_other_loc := (better_supabase.upsert_location('${OTHER_TENANT}', null, 'O1', 'Other', 'warehouse') ->> 'id')::uuid;

    -- Sent order inserted directly (no stock_levels row exists yet for v_variant at v_a): 10 - 3 canceled - 1 received = 6 open.
    insert into public.purchase_orders (organization_id, supplier_id, deliver_to_id, status, currency, expected_on)
    values ('${TENANT}', '${SUPPLIER}', v_a, 'sent', 'EUR', '2030-05-01') returning id into v_po_missing;
    insert into public.purchase_order_lines (organization_id, purchase_order_id, product_id, variant_id, title, quantity_ordered, quantity_canceled, quantity_received, unit_cost_cents)
    values ('${TENANT}', v_po_missing, v_product, v_variant, 'Tee', 10, 3, 1, 1000);

    -- Partially received order at v_a: 5 open -> total 11 at (v_variant, v_a).
    insert into public.purchase_orders (organization_id, supplier_id, deliver_to_id, status, currency, expected_on)
    values ('${TENANT}', '${SUPPLIER}', v_a, 'partially_received', 'EUR', '2030-05-10') returning id into v_po_partial;
    insert into public.purchase_order_lines (organization_id, purchase_order_id, product_id, variant_id, title, quantity_ordered, quantity_canceled, quantity_received, unit_cost_cents)
    values ('${TENANT}', v_po_partial, v_product, v_variant, 'Tee', 7, 0, 2, 1000);

    -- Over-received line at v_b: must clamp to 0 and not create a stock_levels row.
    insert into public.purchase_orders (organization_id, supplier_id, deliver_to_id, status, currency)
    values ('${TENANT}', '${SUPPLIER}', v_b, 'partially_received', 'EUR') returning id into v_po_over;
    insert into public.purchase_order_lines (organization_id, purchase_order_id, product_id, variant_id, title, quantity_ordered, quantity_canceled, quantity_received, unit_cost_cents)
    values ('${TENANT}', v_po_over, v_product, v_variant, 'Tee', 2, 0, 5, 1000);

    -- Sent order without a location: adds nothing to stock_levels.incoming.
    insert into public.purchase_orders (organization_id, supplier_id, deliver_to_id, status, currency, expected_on)
    values ('${TENANT}', '${SUPPLIER}', null, 'sent', 'EUR', '2030-05-15') returning id into v_po_noloc;
    insert into public.purchase_order_lines (organization_id, purchase_order_id, product_id, variant_id, title, quantity_ordered, quantity_canceled, quantity_received, unit_cost_cents)
    values ('${TENANT}', v_po_noloc, v_product, v_variant, 'Tee', 4, 0, 0, 1000);

    -- Draft order: ignored.
    insert into public.purchase_orders (organization_id, supplier_id, deliver_to_id, status, currency)
    values ('${TENANT}', '${SUPPLIER}', v_a, 'draft', 'EUR') returning id into v_po_draft;
    insert into public.purchase_order_lines (organization_id, purchase_order_id, product_id, variant_id, title, quantity_ordered, quantity_canceled, quantity_received, unit_cost_cents)
    values ('${TENANT}', v_po_draft, v_product, v_variant, 'Tee', 9, 0, 0, 1000);

    -- Stale incoming on v_variant2 at v_a, and another tenant's sent order.
    insert into better_supabase.stock_levels (tenant_id, variant_id, location_id, incoming)
    values ('${TENANT}', v_variant2, v_a, 8), ('${OTHER_TENANT}', v_other_variant, v_other_loc, 99);
    insert into public.purchase_orders (organization_id, supplier_id, deliver_to_id, status, currency)
    values ('${OTHER_TENANT}', '${SUPPLIER}', v_other_loc, 'sent', 'EUR') returning id into v_po_other;
    insert into public.purchase_order_lines (organization_id, purchase_order_id, product_id, variant_id, title, quantity_ordered, quantity_canceled, quantity_received, unit_cost_cents)
    values ('${OTHER_TENANT}', v_po_other, v_other_product, v_other_variant, 'Other', 12, 0, 0, 1000);

    -- Variant-scoped reconcile updates only v_variant, leaving v_variant2 stale.
    v_changed := better_supabase.reconcile_incoming('${TENANT}', v_variant);
    if v_changed <> 1
      or (select incoming from better_supabase.stock_levels where variant_id = v_variant and location_id = v_a) <> 11
      or exists (select 1 from better_supabase.stock_levels where variant_id = v_variant and location_id = v_b)
      or (select incoming from better_supabase.stock_levels where variant_id = v_variant2 and location_id = v_a) <> 8
      or (select incoming from better_supabase.stock_levels where variant_id = v_other_variant and location_id = v_other_loc) <> 99 then
      raise exception 'scoped reconcile %', v_changed;
    end if;

    -- Full tenant reconcile clears v_variant2 stale incoming and leaves v_variant and other tenant untouched.
    v_changed := better_supabase.reconcile_incoming('${TENANT}');
    if v_changed <> 1
      or (select incoming from better_supabase.stock_levels where variant_id = v_variant2 and location_id = v_a) <> 0
      or (select incoming from better_supabase.stock_levels where variant_id = v_other_variant and location_id = v_other_loc) <> 99 then
      raise exception 'full reconcile %', v_changed;
    end if;

    -- Second run changes nothing.
    if better_supabase.reconcile_incoming('${TENANT}') <> 0 then
      raise exception 'second reconcile changed rows';
    end if;

    -- Receiving against the reconciled order decrements incoming accurately.
    select id into v_line from public.purchase_order_lines where purchase_order_id = v_po_missing;
    perform better_supabase.receive_purchase_order_unchecked(v_po_missing, jsonb_build_array(jsonb_build_object('lineId', v_line, 'quantity', 2)));
    if (select incoming from better_supabase.stock_levels where variant_id = v_variant and location_id = v_a) <> 9
      or better_supabase.reconcile_incoming('${TENANT}', v_variant) <> 0 then
      raise exception 'post-receipt incoming mismatch';
    end if;

    -- available_to_promise sees mapped sent/partially_received orders, subtracts canceled/received and honors location and until.
    v_result := better_supabase.available_to_promise('${TENANT}', v_variant, v_a, '2030-05-10');
    if (v_result ->> 'onHand')::numeric <> 2
      or jsonb_array_length(v_result -> 'buckets') <> 2
      or (v_result -> 'buckets' -> 0 ->> 'date') <> '2030-05-01'
      or (v_result -> 'buckets' -> 0 ->> 'incoming')::numeric <> 4
      or (v_result -> 'buckets' -> 0 ->> 'available')::numeric <> 6
      or (v_result -> 'buckets' -> 1 ->> 'date') <> '2030-05-10'
      or (v_result -> 'buckets' -> 1 ->> 'incoming')::numeric <> 5
      or (v_result -> 'buckets' -> 1 ->> 'available')::numeric <> 11 then
      raise exception 'atp filtered %', v_result;
    end if;

    -- With location null and no until, includes the null-location sent order on 2030-05-15 (4 more -> 15 available).
    v_result := better_supabase.available_to_promise('${TENANT}', v_variant);
    if jsonb_array_length(v_result -> 'buckets') <> 3
      or (v_result -> 'buckets' -> 2 ->> 'date') <> '2030-05-15'
      or (v_result -> 'buckets' -> 2 ->> 'incoming')::numeric <> 4
      or (v_result -> 'buckets' -> 2 ->> 'available')::numeric <> 15 then
      raise exception 'atp unfiltered %', v_result;
    end if;

    -- With until before the second order, excludes later buckets.
    v_result := better_supabase.available_to_promise('${TENANT}', v_variant, v_a, '2030-05-05');
    if jsonb_array_length(v_result -> 'buckets') <> 1 then
      raise exception 'atp until %', v_result;
    end if;
  end;`),
        ),
      ).resolves.toBeUndefined();
    });
  },
);

describe("default basis points without purchaseOrderTaxLines", BOOT, () => {
  const files = () =>
    renderBlocks(stock, {
      modules: { inventory: { tables: { purchaseOrderTaxLines: null } } },
    });

  const blocks = database(
    () => [ROLES, ...schemaOf(files())],
    () => dataOf(files()),
  );

  it("writes taxRateBps and taxCode on lines and reconciles default statuses", async () => {
    await expect(
      blocks.run(
        scene(`  v_order := (better_supabase.upsert_purchase_order('${TENANT}', null, v_a, 'company', 'acme', 'EUR', '2030-06-01T00:00:00Z',
    jsonb_build_array(
      jsonb_build_object('variantId', v_variant, 'quantity', 5, 'unitCost', '1000', 'taxRateBps', 725, 'taxCode', 'NL-R')
    ), null) ->> 'id')::uuid;
  select tax_rate_bps, tax_code into v_row from better_supabase.purchase_order_lines where purchase_order_id = v_order;
  if v_row.tax_rate_bps <> 725 or v_row.tax_code <> 'NL-R' then
    raise exception 'bps line %', to_jsonb(v_row);
  end if;
  ${refused(`better_supabase.upsert_purchase_order('${TENANT}', v_order, v_a, 'company', 'acme', 'EUR', null, jsonb_build_array(jsonb_build_object('variantId', v_variant, 'quantity', 1, 'unitCost', '100', 'taxRateBps', 100001)), null)`, "INVENTORY_LINES_INVALID")}
  update better_supabase.purchase_orders set status = 'ordered' where id = v_order;
  if better_supabase.reconcile_incoming('${TENANT}') <> 1
    or (select incoming from better_supabase.stock_levels where variant_id = v_variant and location_id = v_a) <> 5
    or better_supabase.reconcile_incoming('${TENANT}') <> 0 then
    raise exception 'default reconcile failed';
  end if;
  v_result := better_supabase.available_to_promise('${TENANT}', v_variant, v_a);
  if (v_result -> 'buckets' -> 0 ->> 'incoming')::numeric <> 5 then
    raise exception 'default atp %', v_result;
  end if;`),
      ),
    ).resolves.toBeUndefined();
  });
});
