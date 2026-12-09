import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const STAFF = "22222222-2222-4222-8222-222222222222";
const BUYER = "33333333-3333-4333-8333-333333333333";
const COMPANY = "44444444-4444-4444-8444-444444444444";
const PRODUCT = "55555555-5555-4555-8555-555555555555";
const VARIANT = "66666666-6666-4666-8666-666666666666";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

// Everyone may do everything in the tenant except override a credit limit:
// a caller holds orders.override_credit while test.override is on, and a user
// while test.override_user names them.
const ACCESS = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$
  select permission <> 'orders.override_credit' or coalesce(current_setting('test.override', true), '') = 'on'
$$;
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$
  select permission <> 'orders.override_credit' or member::text = coalesce(current_setting('test.override_user', true), '')
$$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into auth.users (id) values ('${STAFF}'), ('${BUYER}');
insert into better_supabase.memberships (organization_id, user_id, role)
  values ('${TENANT}', '${STAFF}', 'owner'), ('${TENANT}', '${BUYER}', 'member');
insert into better_supabase.products (id, tenant_id, slug, title, kind, status)
  values ('${PRODUCT}', '${TENANT}', 'mug', 'Mug', 'digital', 'active');
insert into better_supabase.product_variants (id, tenant_id, product_id, sku, track_inventory)
  values ('${VARIANT}', '${TENANT}', '${PRODUCT}', 'MUG-1', false);
insert into better_supabase.product_prices (tenant_id, variant_id, currency, amount)
  values ('${TENANT}', '${VARIANT}', 'EUR', 1250);
insert into better_supabase.people (tenant_id, name, lifecycle, mode, user_id)
  values ('${TENANT}', 'Staff', 'customer', 'tenant', '${STAFF}');
insert into better_supabase.people (tenant_id, name, lifecycle, mode, user_id, credit_limit, credit_currency, credit_block)
  values ('${TENANT}', 'Buyer', 'customer', 'tenant', '${BUYER}', 5000, 'EUR', 'hard');
insert into better_supabase.companies (id, tenant_id, name, lifecycle, credit_limit, credit_currency, credit_block)
  values ('${COMPANY}', '${TENANT}', 'Customer Co', 'customer', 5000, 'EUR', 'hard');
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const as = (user: string): string =>
  `perform set_config('request.jwt.claims', '{"sub":"${user}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);`;

const override = (on: boolean): string =>
  `perform set_config('test.override', '${on ? "on" : "off"}', true);`;

/** Five mugs: 6250, over the limit of 5000. */
const staffOrder = (attrs: string): string =>
  `better_supabase.order_from_lines('${TENANT}', '[{"variantId": "${VARIANT}", "quantity": 5}]'::jsonb, '${attrs}'::jsonb)`;

/** Runs `call` and raises unless it fails with ORDER_CREDIT_LIMIT_EXCEEDED. */
const refused = (call: string, what: string): string => `
  begin
    perform ${call};
    raise exception 'not refused: ${what}';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'ORDER_CREDIT_LIMIT_EXCEEDED' then
      raise;
    end if;
  end;`;

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 60_000 };

/**
 * One database per describe: the blocks' schema, their data and the access
 * stubs are applied once, and each test runs its block in a transaction that is
 * rolled back, so the tests share the boot and not their rows.
 */
function database(blocks: readonly string[]): {
  readonly run: (check: string) => Promise<void>;
} {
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

    const files = renderBlocks(blocks, {});

    await migrateLite(connection, [
      ROLES,
      // PGlite has no btree_gist; the inventory tables here don't need it.
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) =>
          file.contents.replaceAll(
            /^create extension[^;]*btree_gist[^;]*;$/gimu,
            "",
          ),
        ),
    ]);

    for (const file of files.filter((each) => each.kind === "data")) {
      await connection.driver.exec(file.contents);
    }

    await connection.driver.exec(ACCESS);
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

describe("order credit limits", BOOT, () => {
  const { run } = database(["contacts", "orders"]);

  it("checks a staff order against the customer it is for, not the staff member", async () => {
    await expect(
      run(`do $$
declare
  v_hint text;
  v_draft uuid;
begin
  ${as(STAFF)}
  ${override(false)}
  ${refused(staffOrder(`{"currency": "EUR", "customerId": "${BUYER}"}`), "a staff order for the buyer")}
  ${refused(staffOrder(`{"currency": "EUR", "party": {"type": "company", "id": "${COMPANY}"}}`), "a staff order for the company")}
  v_draft := (${staffOrder(`{"currency": "EUR", "customerId": "${BUYER}", "draft": true}`)} ->> 'id')::uuid;
  ${refused(`better_supabase.confirm_draft_order(v_draft)`, "confirming a draft for the buyer")}
  if (select status from better_supabase.orders where id = v_draft) is distinct from 'draft' then
    raise exception 'the refused draft moved';
  end if;
  if (select count(*) from better_supabase.orders where status <> 'draft') <> 0 then
    raise exception 'a refused order was saved';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("accepts the same staff order from a caller who holds the override", async () => {
    await expect(
      run(`do $$
declare
  v_draft uuid;
  v_order jsonb;
begin
  ${as(STAFF)}
  ${override(true)}
  v_order := ${staffOrder(`{"currency": "EUR", "customerId": "${BUYER}"}`)};
  if v_order ->> 'status' is distinct from 'confirmed' or v_order ->> 'total' is distinct from '6250' then
    raise exception 'buyer order %', v_order;
  end if;
  v_order := ${staffOrder(`{"currency": "EUR", "party": {"type": "company", "id": "${COMPANY}"}}`)};
  if v_order ->> 'status' is distinct from 'confirmed' then
    raise exception 'company order %', v_order;
  end if;
  v_draft := (${staffOrder(`{"currency": "EUR", "customerId": "${BUYER}", "draft": true}`)} ->> 'id')::uuid;
  v_order := better_supabase.confirm_draft_order(v_draft);
  if v_order ->> 'status' is distinct from 'confirmed' then
    raise exception 'confirmed draft %', v_order;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("returns a soft block's overage as a warning on a staff order", async () => {
    await expect(
      run(`do $$
declare
  v_order jsonb;
begin
  update better_supabase.companies set credit_block = 'soft' where id = '${COMPANY}';
  ${as(STAFF)}
  ${override(false)}
  v_order := ${staffOrder(`{"currency": "EUR", "party": {"type": "company", "id": "${COMPANY}"}}`)};
  if v_order ->> 'status' is distinct from 'confirmed' or v_order #>> '{warnings,0,code}' is distinct from 'ORDER_CREDIT_LIMIT_EXCEEDED' then
    raise exception 'soft %', v_order;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("checks a self-service order against the buyer, with the buyer's override", async () => {
    await expect(
      run(`do $$
declare
  v_hint text;
  v_cart uuid;
  v_order jsonb;
begin
  ${as(BUYER)}
  v_cart := (better_supabase.create_cart('${TENANT}', 'EUR') ->> 'id')::uuid;
  perform better_supabase.add_to_cart(v_cart, '${VARIANT}', 3);
  ${SERVICE}
  v_order := better_supabase.place_order(v_cart);
  if v_order ->> 'total' is distinct from '3750' then
    raise exception 'first order %', v_order;
  end if;
  ${as(BUYER)}
  v_cart := (better_supabase.create_cart('${TENANT}', 'EUR') ->> 'id')::uuid;
  perform better_supabase.add_to_cart(v_cart, '${VARIANT}', 2);
  ${SERVICE}
  ${refused("better_supabase.place_order(v_cart)", "a second order over what the buyer still owes")}
  perform set_config('test.override_user', '${STAFF}', true);
  ${refused("better_supabase.place_order(v_cart)", "an override held by someone else")}
  perform set_config('test.override_user', '${BUYER}', true);
  v_order := better_supabase.place_order(v_cart);
  if v_order ->> 'total' is distinct from '2500' then
    raise exception 'override %', v_order;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});

const TRACKED = "77777777-7777-4777-8777-777777777777";
const SUPPLIER = "88888888-8888-4888-8888-888888888888";

/** One line of drop-ship purchase order `v_po` received, as PL/pgSQL. */
const receive = (quantity: number): string =>
  `perform better_supabase.receive_purchase_order(v_po, jsonb_build_array(jsonb_build_object('lineId',
    (select y.id from better_supabase.purchase_order_lines y where y.purchase_order_id = v_po), 'quantity', ${quantity})));`;

describe("drop-ship receipts", BOOT, () => {
  const { run } = database(["contacts", "orders", "inventory"]);

  it("fulfills the order a drop-ship purchase order came from, without moving stock", async () => {
    await expect(
      run(
        `do $$
declare
  v_here uuid;
  v_order uuid;
  v_po uuid;
  v_plain uuid;
begin
  ${SERVICE}
  insert into better_supabase.product_variants (id, tenant_id, product_id, sku, track_inventory, allow_backorder)
    values ('${TRACKED}', '${TENANT}', '${PRODUCT}', 'MUG-2', true, true);
  insert into better_supabase.product_prices (tenant_id, variant_id, currency, amount)
    values ('${TENANT}', '${TRACKED}', 'EUR', 100);
  insert into better_supabase.companies (id, tenant_id, name, lifecycle) values ('${SUPPLIER}', '${TENANT}', 'Supplier', 'customer');
  v_here := (better_supabase.upsert_location('${TENANT}', null, 'WH', 'Warehouse', 'warehouse') ->> 'id')::uuid;
  v_order := (better_supabase.order_from_lines('${TENANT}', '[{"variantId": "${TRACKED}", "quantity": 3}]'::jsonb, '{"currency": "EUR"}'::jsonb) ->> 'id')::uuid;
  v_po := (better_supabase.purchase_order_from_order(v_order, '${SUPPLIER}', 'company', v_here) ->> 'id')::uuid;
  perform better_supabase.place_purchase_order(v_po);

  ${receive(2)}
  if (select l.quantity_fulfilled from better_supabase.order_lines l where l.order_id = v_order) <> 2 then
    raise exception 'fulfilled %', (select to_jsonb(l) from better_supabase.order_lines l where l.order_id = v_order);
  end if;
  if (select f.status from better_supabase.order_fulfillments f where f.order_id = v_order) is distinct from 'shipped' then
    raise exception 'fulfillment %', (select jsonb_agg(f) from better_supabase.order_fulfillments f where f.order_id = v_order);
  end if;
  if coalesce((select s.on_hand from better_supabase.stock_levels s where s.variant_id = '${TRACKED}' and s.location_id = v_here), 0) <> 0 then
    raise exception 'stock moved %', (select jsonb_agg(s) from better_supabase.stock_levels s where s.variant_id = '${TRACKED}');
  end if;
  if (select a.quantity::text || ':' || a.status from better_supabase.stock_allocations a where a.document_id = v_order::text) is distinct from '1.000000:open' then
    raise exception 'allocation %', (select jsonb_agg(a) from better_supabase.stock_allocations a where a.document_id = v_order::text);
  end if;
  if (select o.status from better_supabase.orders o where o.id = v_order) is distinct from 'confirmed' then
    raise exception 'order moved early';
  end if;

  ${receive(1)}
  if (select o.status from better_supabase.orders o where o.id = v_order) is distinct from 'fulfilled' then
    raise exception 'order %', (select o.status from better_supabase.orders o where o.id = v_order);
  end if;
  if (select a.status from better_supabase.stock_allocations a where a.document_id = v_order::text) is distinct from 'released' then
    raise exception 'allocation left open';
  end if;

  -- A purchase order of the organization's own still receives into stock.
  v_plain := (better_supabase.upsert_purchase_order('${TENANT}', null, v_here, null, null, 'EUR', null,
    '[{"variantId": "${TRACKED}", "quantity": 4, "unitCost": "50"}]'::jsonb, null) ->> 'id')::uuid;
  perform better_supabase.place_purchase_order(v_plain);
  perform better_supabase.receive_purchase_order(v_plain, jsonb_build_array(jsonb_build_object('lineId',
    (select y.id from better_supabase.purchase_order_lines y where y.purchase_order_id = v_plain), 'quantity', 4)));
  if (select s.on_hand from better_supabase.stock_levels s where s.variant_id = '${TRACKED}' and s.location_id = v_here) <> 4 then
    raise exception 'plain receipt %', (select jsonb_agg(s) from better_supabase.stock_levels s where s.variant_id = '${TRACKED}');
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });
});
