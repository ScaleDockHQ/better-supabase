import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";
import type { LiteStack } from "../../../src/testing/lite.ts";

import { resolveBlocks } from "../../../src/sql/registry.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const COMPANY = "44444444-4444-4444-8444-444444444444";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists extensions;
create function extensions.digest(data bytea, type text) returns bytea
language sql immutable as $$ select sha256(data) $$;
create table public.companies (id uuid primary key, organization_id uuid not null, name text not null default 'Acme');
`;

const LAYOUT: BlockSqlLayout = {
  subjects: {
    company: { table: "public.companies", tenant: "organization_id" },
    invoice: { table: "better_supabase.invoices", tenant: "tenant_id" },
  },
  // PGlite has no pgmq.
  modules: { queue: { options: { backend: "table" } } },
};

const ADDRESS = `'{"line1":"Dam 1","city":"Amsterdam","country":"NL"}'::jsonb`;

/**
 * One product, and what a case does with it: `ordered` makes an order of lines
 * of it, `allocated` keeps stock for each line, `fulfilled` ships a line with a
 * fulfillment, `shipped` delivers a shipment that names no line and
 * `shipped_for` one that takes the stock of a line. `bill` returns the units
 * each invoice call billed and what it skipped.
 */
const HELPERS = `
insert into public.companies (id, organization_id) values ('${COMPANY}', '${TENANT}');
create table public.item (variant uuid, location uuid);
create function public.ordered(lines jsonb) returns uuid language plpgsql as $$
declare
  v_order uuid;
begin
  insert into better_supabase.orders (tenant_id, number, sequence, currency, status, total)
  values ('${TENANT}', gen_random_uuid()::text, (select count(*) + 1 from better_supabase.orders), 'EUR', 'confirmed', 0) returning id into v_order;
  insert into better_supabase.order_lines (tenant_id, order_id, position, sku, title, quantity, quantity_fulfilled, quantity_returned, unit_amount, discount, tax, total, requires_shipping, variant_id)
  select '${TENANT}', v_order, n, 'CHAIR', 'Line ' || n, (x ->> 'quantity')::int, coalesce((x ->> 'fulfilled')::int, 0), coalesce((x ->> 'returned')::int, 0), 1000,
    coalesce((x ->> 'discount')::int, 0), 0, (x ->> 'quantity')::int * 1000 - coalesce((x ->> 'discount')::int, 0), true, (select variant from public.item)
  from jsonb_array_elements(lines) with ordinality t(x, n);
  return v_order;
end;
$$;
create function public.line_of(p_order uuid, p_line int) returns uuid language sql as $$
  select id from better_supabase.order_lines where order_id = p_order and position = p_line $$;
create function public.allocated(p_order uuid) returns void language plpgsql as $$
begin
  perform better_supabase.move_stock('${TENANT}', (select variant from public.item), (select location from public.item), 100, 'receipt', null, null, null, null);
  perform better_supabase.allocate_stock('${TENANT}', x.variant_id, (select location from public.item), x.quantity, 'order', p_order::text, x.id::text, true)
  from better_supabase.order_lines x where x.order_id = p_order;
end;
$$;
create function public.fulfilled(p_order uuid, p_line int, p_quantity int) returns void language plpgsql as $$
begin
  perform better_supabase.ship_fulfillment((better_supabase.create_fulfillment(p_order,
    jsonb_build_array(jsonb_build_object('lineId', public.line_of(p_order, p_line), 'quantity', p_quantity))) ->> 'id')::uuid);
end;
$$;
create function public.shipped_for(p_order uuid, p_line int, p_quantity int) returns uuid language plpgsql as $$
declare
  v_shipment uuid;
begin
  insert into better_supabase.shipments (tenant_id, reference, subject_type, subject_id, status, from_address, to_address)
  values ('${TENANT}', gen_random_uuid()::text, 'order', p_order::text, 'draft', ${ADDRESS}, ${ADDRESS}) returning id into v_shipment;
  insert into better_supabase.shipment_lines (tenant_id, shipment_id, position, direction, variant_id, location_id, quantity, allocation_id)
  select '${TENANT}', v_shipment, 1, 'outbound', i.variant, i.location, p_quantity,
    (select a.id from better_supabase.stock_allocations a where a.line_id = public.line_of(p_order, p_line)::text) from public.item i;
  if p_line is null then
    update better_supabase.shipments set status = 'delivered', carrier = 'Post', tracking_number = v_shipment::text where id = v_shipment;
  else
    perform better_supabase.set_shipment_label(v_shipment, 'Post', 'std', v_shipment::text, v_shipment::text, 0, 'EUR');
    update better_supabase.shipments set status = 'delivered' where id = v_shipment;
  end if;
  return v_shipment;
end;
$$;
create function public.shipped(p_order uuid, p_quantity int) returns uuid language sql as $$
  select public.shipped_for(p_order, null, p_quantity) $$;
create function public.bill(variadic refs text[]) returns text language plpgsql as $$
declare
  v_made jsonb := better_supabase.invoice_from_sources('${TENANT}', '{"type":"company","id":"${COMPANY}"}'::jsonb,
    (select jsonb_agg(jsonb_build_object('type', split_part(x, ' ', 1), 'id', split_part(x, ' ', 2)) order by n) from unnest(refs) with ordinality t(x, n)));
begin
  return coalesce((select sum(z.quantity)::int::text from better_supabase.invoice_line_sources z
      where z.invoice_id in (select (e ->> 'id')::uuid from jsonb_array_elements(v_made -> 'invoices') e)), '0')
    || coalesce(' skipped ' || (select string_agg(concat_ws(' ', e ->> 'type', e ->> 'reason', (e ->> 'quantity')::numeric::int), ', ') from jsonb_array_elements(v_made -> 'skipped') e), '');
end;
$$;
create function public.per_line(p_order uuid) returns text language sql as $$
  select string_agg(coalesce((select sum(z.quantity)::int from better_supabase.invoice_line_sources z join better_supabase.invoices i on i.id = z.invoice_id and i.status <> 'void'
    where z.order_line_id = l.id), 0)::text, '+' order by l.position) from better_supabase.order_lines l where l.order_id = p_order $$;
create function public.run_case(body text) returns jsonb language plpgsql security definer as $$
declare
  v_said jsonb;
begin
  create temp table said (n serial, line text);
  begin
    perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
    perform set_config('request.jwt.claim.role', 'service_role', true);
    insert into public.item select
      (better_supabase.upsert_variant((better_supabase.upsert_product('${TENANT}', null, 'Chair', 'chair', null, 'physical', null) ->> 'id')::uuid, null, 'CHAIR', null, 'Chair', null, null, true, false, null) ->> 'id')::uuid,
      (better_supabase.upsert_location('${TENANT}', null, 'L', 'Dock', null, null) ->> 'id')::uuid;
    execute body;
    select jsonb_agg(s.line order by s.n) into v_said from said s;
    raise exception using errcode = 'UNDON';
  exception when sqlstate 'UNDON' then
    null;
  end;
  drop table said;
  return v_said;
end;
$$;`;

interface Case {
  readonly name: string;
  readonly lines: readonly Readonly<
    Partial<Record<"quantity" | "fulfilled" | "returned" | "discount", number>>
  >[];
  /** Statements, with the order in `o` and shipments in `s` and `t`. */
  readonly run: readonly string[];
  readonly says: readonly string[];
}

const ALLOCATED = "perform public.allocated(o);";
const ORDER = "'order ' || o";
const SHIPMENT = "'shipment ' || s";
const SECOND = "'shipment ' || t";

const say = (text: string): string =>
  `insert into said (line) values (${text});`;

const bill = (...refs: readonly string[]): string =>
  say(`public.bill(${refs.join(", ")})`);

const PER_LINE = say("public.per_line(o)");

/**
 * 2 of 5 left with a fulfillment and 3 others with a shipment of the line's
 * stock.
 */
const FIVE = [
  ALLOCATED,
  "perform public.fulfilled(o, 1, 2);",
  "s := public.shipped_for(o, 1, 3);",
];

const CASES: readonly Case[] = [
  {
    name: "bills what stock shows was delivered, the order first",
    lines: [{ quantity: 5 }],
    run: [...FIVE, bill(ORDER), bill(SHIPMENT), PER_LINE],
    says: ["5", "0 skipped shipment invoiced", "5"],
  },
  {
    name: "bills what stock shows was delivered, the shipment first",
    lines: [{ quantity: 5 }],
    run: [...FIVE, bill(SHIPMENT), bill(ORDER), PER_LINE],
    says: ["3", "2", "5"],
  },
  {
    name: "bills what stock shows was delivered, both at once",
    lines: [{ quantity: 5 }],
    run: [...FIVE, bill(ORDER, SHIPMENT), PER_LINE],
    says: ["5 skipped shipment invoiced", "5"],
  },
  {
    name: "bills the lower amount when nothing tells the units apart",
    lines: [{ quantity: 5, fulfilled: 2 }],
    run: ["s := public.shipped(o, 3);", bill(ORDER), bill(SHIPMENT), PER_LINE],
    says: ["3 skipped order overlap 2", "0 skipped shipment overlap 2", "3"],
  },
  {
    name: "bills one shipment of two lines of a product to both",
    lines: [{ quantity: 3 }, { quantity: 3 }],
    run: ["s := public.shipped(o, 4);", bill(SHIPMENT), PER_LINE],
    says: ["4", "3+1"],
  },
  {
    name: "bills two shipments of two lines of a product, one at a time",
    lines: [{ quantity: 3 }, { quantity: 3 }],
    run: [
      "s := public.shipped(o, 3);",
      "t := public.shipped(o, 3);",
      bill(SHIPMENT),
      bill(SECOND),
      PER_LINE,
    ],
    says: ["3", "3", "3+3"],
  },
  {
    name: "bills a shipment to the line whose stock it took",
    lines: [{ quantity: 3 }, { quantity: 3 }],
    run: [
      ALLOCATED,
      "s := public.shipped_for(o, 2, 3);",
      bill(SHIPMENT),
      PER_LINE,
    ],
    says: ["3", "0+3"],
  },
  {
    name: "bills the units of a product once when another line is fulfilled for them",
    lines: [{ quantity: 3 }, { quantity: 3 }],
    run: [
      "s := public.shipped(o, 3);",
      bill(SHIPMENT),
      "update better_supabase.order_lines set quantity_fulfilled = 3 where order_id = o and position = 2;",
      bill(ORDER),
      PER_LINE,
    ],
    says: ["3", "0 skipped order overlap 3", "3+0"],
  },
  {
    name: "leaves out units nobody ordered",
    lines: [{ quantity: 5 }],
    run: ["s := public.shipped(o, 6);", bill(SHIPMENT), PER_LINE],
    says: ["5 skipped shipment not_ordered 1", "5"],
  },
  {
    name: "leaves out units that came back",
    lines: [{ quantity: 5, returned: 2 }],
    run: ["s := public.shipped(o, 5);", bill(SHIPMENT), PER_LINE],
    says: ["3", "3"],
  },
  {
    name: "splits a discount without a cent lost over shipments and lines",
    lines: [
      { quantity: 3, discount: 100 },
      { quantity: 4, discount: 50 },
    ],
    run: [
      "s := public.shipped(o, 4);",
      bill(SHIPMENT),
      "t := public.shipped(o, 2);",
      bill(ORDER),
      "t := public.shipped(o, 1);",
      bill(SECOND),
      say(
        "(select sum(i.discount_total)::text from better_supabase.invoices i)",
      ),
    ],
    says: ["4", "2", "1", "150"],
  },
];

describe(
  "the units an order and its shipments bill",
  { timeout: 120_000 },
  () => {
    let stack: LiteStack;

    beforeAll(async () => {
      const names = resolveBlocks(
        ["orders", "invoices", "inventory", "shipments"],
        LAYOUT,
      ).map(({ name }) => name);

      const files = renderBlocks(names, LAYOUT);

      const sql = (kind: string): string[] =>
        files.filter((file) => file.kind === kind).map((file) => file.contents);

      stack = await liteStack({
        driver: "pglite",
        migrations: [ROLES, ...sql("schema")],
        seed: [...sql("data"), HELPERS],
      });
    }, 120_000);

    afterAll(() => stack.close());

    it.each(CASES)("$name", async ({ lines, run, says }) => {
      const { data, error } = await stack.admin.rpc("run_case", {
        body: `do $$
declare
  o uuid := public.ordered('${JSON.stringify(lines)}');
  s uuid;
  t uuid;
begin
  ${run.join("\n  ")}
end;
$$;`,
      });

      expect(error).toBeNull();
      expect(data).toEqual(says);
    });
  },
);
