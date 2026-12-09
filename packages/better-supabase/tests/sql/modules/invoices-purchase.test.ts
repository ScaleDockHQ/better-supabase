import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";
import type { LiteLayout } from "../../support/lite-layouts.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { declaredTableColumnsOf } from "../../helpers/facts.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
const ORDER = "33333333-3333-4333-8333-333333333333";
const FOREIGN = "44444444-4444-4444-8444-444444444444";
const RECEIVED = "55555555-5555-4555-8555-555555555555";
const PRICED = "66666666-6666-4666-8666-666666666666";
const WAITING = "77777777-7777-4777-8777-777777777777";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

// The app's own purchase orders, under its own names: no inventory block.
const APP = `
create table public.app_purchase_orders (
  id uuid primary key,
  org_id uuid not null
);

create table public.app_purchase_order_lines (
  id uuid primary key default gen_random_uuid(),
  po_id uuid not null references public.app_purchase_orders (id),
  variant_id uuid not null,
  qty numeric not null,
  qty_received numeric not null default 0,
  unit_price_cents bigint not null
);
`;

const OWN_TABLES = {
  "public.app_purchase_orders": "app.sql",
  "public.app_purchase_order_lines": "app.sql",
};

const BLOCKS: AnyBlocksConfig = {
  invoices: {
    tables: {
      purchaseOrders: "public.app_purchase_orders",
      purchaseOrderLines: "public.app_purchase_order_lines",
    },
    columns: {
      purchaseOrders: { tenant: "org_id" },
      purchaseOrderLines: {
        order: "po_id",
        variant: "variant_id",
        quantity: "qty",
        received: "qty_received",
        unitCost: "unit_price_cents",
      },
    },
  },
};

const DATA = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into public.app_purchase_orders (id, org_id) values ('${ORDER}', '${TENANT}'), ('${FOREIGN}', '${OTHER}');
insert into public.app_purchase_order_lines (po_id, variant_id, qty, qty_received, unit_price_cents) values
  ('${ORDER}', '${RECEIVED}', 2, 2, 10000),
  ('${ORDER}', '${PRICED}', 1, 1, 10000),
  ('${ORDER}', '${WAITING}', 1, 0, 10000);
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

/** A purchase bill on `order` for one line of `variant`, as PL/pgSQL. */
const bill = (order: string, variant: string, quantity: number, unit: number) =>
  `better_supabase.create_invoice('${TENANT}', '{"title": "Steel", "direction": "purchase", "purchaseOrderId": "${order}", "currency": "EUR"}',
    '[{"description": "Steel", "quantity": ${quantity}, "unitAmount": ${unit}, "product": {"type": "product_variant", "id": "${variant}"}}]')`;

const BOOT = { timeout: 120_000 };

const ownColumns = Object.fromEntries(
  [...(await declaredTableColumnsOf([{ text: APP }], ["public"]))].map(
    ([table, columns]) => [table, [...columns]],
  ),
);

const files = renderBlocks(["invoices"], {
  modules: BLOCKS,
  ownTables: OWN_TABLES,
  ownColumns,
});

const of = (kind: string) =>
  files.filter((file) => file.kind === kind).map((file) => file.contents);

const LAYOUT: LiteLayout = {
  migrations: [ROLES, APP, ...of("schema")],
  seed: [...of("data"), DATA],
};

// One database for the file; each check runs in a transaction that is rolled back.
const db = liteLayouts([LAYOUT]);

const run = (check: string): Promise<void> => db.run(LAYOUT, check);

describe("purchase bills against the app's purchase orders", BOOT, () => {
  it("links a bill to an app purchase order and runs the three-way match", async () => {
    await expect(
      run(`do $$
declare
  v_bill jsonb;
  v_match jsonb;
begin
  ${SERVICE}
  v_bill := ${bill(ORDER, RECEIVED, 2, 10_000)};
  if (v_bill ->> 'purchase_order_id') is distinct from '${ORDER}' then
    raise exception 'bill %', v_bill;
  end if;
  v_match := better_supabase.invoice_match_result((v_bill ->> 'id')::uuid);
  if v_match ->> 'status' is distinct from 'matched' or v_match #>> '{lines,0,receivedQuantity}' is distinct from '2' then
    raise exception 'received line %', v_match;
  end if;

  v_bill := ${bill(ORDER, PRICED, 1, 12_000)};
  v_match := better_supabase.invoice_match_result((v_bill ->> 'id')::uuid);
  if v_match ->> 'status' is distinct from 'price_variance' or v_match #>> '{lines,0,expectedAmount}' is distinct from '10000' then
    raise exception 'priced line %', v_match;
  end if;

  v_bill := ${bill(ORDER, WAITING, 1, 10_000)};
  v_match := better_supabase.invoice_match_result((v_bill ->> 'id')::uuid);
  if v_match ->> 'status' is distinct from 'not_received' then
    raise exception 'waiting line %', v_match;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refuses a purchase order of another organization", async () => {
    await expect(
      run(`do $$
begin
  ${SERVICE}
  begin
    perform ${bill(FOREIGN, RECEIVED, 1, 10_000)};
    raise exception 'created a bill on another organization''s order';
  exception when others then
    if sqlerrm not like '%no such purchase order%' then
      raise;
    end if;
  end;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refuses a lines table mapped without its orders table", () => {
    expect(() =>
      renderBlocks(["invoices"], {
        modules: {
          invoices: {
            tables: { purchaseOrderLines: "public.app_purchase_order_lines" },
          },
        },
        ownTables: OWN_TABLES,
      }),
    ).toThrow(
      /purchaseOrders and blocks\.invoices\.tables\.purchaseOrderLines/u,
    );
  });
});
