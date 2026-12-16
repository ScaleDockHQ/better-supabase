import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";
import type { LiteStack } from "../../../src/testing/lite.ts";

import { moduleContext } from "../../../src/sql/module-context.ts";
import { SQL_MODULES, resolveBlocks } from "../../../src/sql/registry.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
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

// Everyone may do everything in the tenant: these tests are about the flow.
const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into auth.users (id) values ('${ALICE}');
insert into better_supabase.memberships (organization_id, user_id, role) values ('${TENANT}', '${ALICE}', 'owner');
insert into public.companies (id, organization_id) values ('${COMPANY}', '${TENANT}');
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

const SUBJECTS: BlockSqlLayout["subjects"] = {
  company: { table: "public.companies", tenant: "organization_id" },
  invoice: { table: "better_supabase.invoices", tenant: "tenant_id" },
};

const SALES = [
  "deals",
  "quotes",
  "orders",
  "invoices",
  "payments",
  "contracts",
  "relations",
];

const LAYOUT: BlockSqlLayout = {
  subjects: SUBJECTS,
  // PGlite has neither pgmq nor btree_gist.
  modules: {
    queue: { options: { backend: "table" } },
    "time-entries": { options: { overlap: "allow" } },
  },
};

const GIST = /create extension if not exists "?btree_gist"?[^;]*;/g;

/** Lite migrates and seeds PGlite in process; a full sales stack takes longer. */
const BOOT = { timeout: 180_000 };

interface Run {
  readonly modules?: readonly string[];
  readonly layout?: BlockSqlLayout;
}

/** Boots a database with `modules`, then runs the `seed` statements on it. */
function boot(
  seed: readonly string[],
  { modules = [...SALES, "document-links"], layout = LAYOUT }: Run = {},
): Promise<LiteStack> {
  const names = resolveBlocks(modules, layout).map((module) => module.name);
  const files = renderBlocks(names, layout);

  return liteStack({
    driver: "pglite",
    migrations: [
      ROLES,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents.replaceAll(GIST, "")),
    ],
    seed: [
      ...files
        .filter((file) => file.kind === "data")
        .map((file) => file.contents.replaceAll(GIST, "")),
      ALLOW,
      ...seed,
    ],
  });
}

/** Runs `check` as the service role on a fresh database. */
async function run(check: string, options?: Run): Promise<void> {
  await using stack = await boot([check], options);

  expect(stack.url).not.toBe("");
}

/**
 * Runs a check as the owner and undoes its rows, so the sales tests share one
 * database.
 */
const UNDONE = `
create function public.run_undone(body text) returns void language plpgsql security definer as $$
begin
  begin
    execute body;
    raise exception using errcode = 'UNDON';
  exception when sqlstate 'UNDON' then
    null;
  end;
end;
$$;`;

/** PL/pgSQL that runs `call` and fails unless it raises with hint `hint`. */
const refuses = (call: string, hint: string): string => `
  v_hint := null;
  begin
    perform ${call};
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
  end;
  if v_hint is distinct from '${hint}' then
    raise exception '% gave hint %', $q$${call}$q$, v_hint;
  end if;`;

const DECLARE = `
  v_deal jsonb;
  v_quote jsonb;
  v_order jsonb;
  v_made jsonb;
  v_invoice uuid;
  v_payment jsonb;
  v_contract jsonb;
  v_trace jsonb;
  v_list text;
  v_hint text;
  v_line uuid;
  v_count integer;`;

/** A won deal of two lines, its accepted quote and the order of the quote. */
const SETUP = `
  ${SERVICE}
  v_deal := better_supabase.create_deal('${TENANT}', '{"name":"Big deal","currency":"EUR","closeOn":"2099-01-01"}'::jsonb, null);
  v_quote := better_supabase.create_quote('${TENANT}', jsonb_build_object('title', 'Offer', 'currency', 'EUR',
      'company', jsonb_build_object('type', 'company', 'id', '${COMPANY}'), 'origin', jsonb_build_object('type', 'deal', 'id', v_deal ->> 'id')),
    '[{"description":"Chairs","quantity":4,"unitAmount":"1000"},{"description":"Setup","quantity":1,"unitAmount":"500"}]'::jsonb);
  update better_supabase.quotes set status = 'accepted' where id = (v_quote ->> 'id')::uuid;`;

/** The document-links upgrade step from version 1, for `SALES`. */
const UPGRADE = (() => {
  const installed = resolveBlocks([...SALES, "document-links"], LAYOUT).map(
    (module) => module.name,
  );

  const step = SQL_MODULES["document-links"]?.upgrades?.find(
    (upgrade) => upgrade.from === 1,
  );

  return step?.sql(moduleContext("document-links", LAYOUT, installed)) ?? "";
})();

/** The trace as "type>type" in the order it walks. */
const traced = (type: string, id: string, direction: string): string =>
  `(select string_agg(e ->> 'type', '>') from jsonb_array_elements(better_supabase.trace_document('${TENANT}', '${type}', ${id}, '${direction}') -> 'documents') e)`;

describe("document flow in Postgres", BOOT, () => {
  let sales: LiteStack;

  beforeAll(async () => {
    sales = await boot([UNDONE]);
  }, BOOT.timeout);

  afterAll(() => sales.close());

  const onSales = async (body: string): Promise<void> => {
    const { error } = await sales.admin.rpc("run_undone", { body });

    expect(error).toBeNull();
  };

  it("traces a payment back to the deal", async () => {
    await onSales(`do $$
declare${DECLARE}
begin${SETUP}
  v_order := better_supabase.order_from_quote((v_quote ->> 'id')::uuid, null);
  -- The order took every line of the quote in full.
  select count(*) into v_count from better_supabase.document_links x
  where x.target_type = 'order' and x.kind = 'copy' and x.target_line_id is not null and x.quantity in (4, 1);
  if v_count <> 2 then raise exception 'order lines linked: %', v_count; end if;
  update better_supabase.order_lines set quantity_fulfilled = quantity;
  v_made := better_supabase.invoice_from_order((v_order ->> 'id')::uuid);
  v_invoice := (v_made -> 'invoices' -> 0 ->> 'id')::uuid;
  v_payment := better_supabase.open_payment('${TENANT}', 'invoice', v_invoice::text, 4500, 'EUR', 'stripe', 'key-1');
  v_list := ${traced("payment", "v_payment ->> 'id'", "sources")};
  if v_list is distinct from 'invoice>order>quote>deal' then raise exception 'sources: %', v_list; end if;
  v_list := ${traced("deal", "v_deal ->> 'id'", "targets")};
  if v_list is distinct from 'quote>order>invoice>payment' then raise exception 'targets: %', v_list; end if;
  v_list := ${traced("order", "v_order ->> 'id'", "both")};
  if v_list is distinct from 'quote>deal>invoice>payment' then raise exception 'both: %', v_list; end if;
  ${refuses(`better_supabase.trace_document('${TENANT}', 'order', gen_random_uuid()::text)`, "DOCUMENT_LINKS_NOT_FOUND")}
  ${refuses(`better_supabase.trace_document('${TENANT}', 'nonsense', '1')`, "DOCUMENT_LINKS_NOT_FOUND")}
end;
$$;`);
  });

  it("invoices an order once and hands the quantity back on void", async () => {
    await onSales(`do $$
declare${DECLARE}
begin${SETUP}
  v_order := better_supabase.order_from_quote((v_quote ->> 'id')::uuid, null);
  update better_supabase.order_lines set quantity_fulfilled = quantity;
  select id into v_line from better_supabase.order_lines where quantity = 4;
  v_made := better_supabase.invoice_from_order((v_order ->> 'id')::uuid, jsonb_build_object('party', '{"type":"company","id":"${COMPANY}"}'::jsonb,
    'lines', jsonb_build_array(jsonb_build_object('id', v_line, 'quantity', 3))));
  v_invoice := (v_made -> 'invoices' -> 0 ->> 'id')::uuid;
  ${refuses(
    `better_supabase.invoice_from_order((v_order ->> 'id')::uuid, jsonb_build_object('party', '{"type":"company","id":"${COMPANY}"}'::jsonb, 'lines', jsonb_build_array(jsonb_build_object('id', v_line, 'quantity', 2))))`,
    "INVOICE_SOURCE_QUANTITY",
  )}
  -- A link by hand is held to the same line.
  ${refuses(
    `better_supabase.link_documents('${TENANT}', 'order', v_order ->> 'id', 'invoice', gen_random_uuid()::text, jsonb_build_array(jsonb_build_object('sourceLineId', v_line, 'quantity', 2)))`,
    "DOCUMENT_LINKS_OVER_QUANTITY",
  )}
  -- Another type of document takes from its own share.
  perform better_supabase.link_documents('${TENANT}', 'order', v_order ->> 'id', 'shipment', gen_random_uuid()::text, jsonb_build_array(jsonb_build_object('sourceLineId', v_line, 'quantity', 4)));
  begin
    update better_supabase.orders set status = 'cancelled' where id = (v_order ->> 'id')::uuid;
    raise exception 'an order with a live invoice was cancelled';
  exception when sqlstate 'PT409' then null; end;
  update better_supabase.invoices set status = 'void' where id = v_invoice;
  v_made := better_supabase.get_document_lines('${TENANT}', 'order', v_order ->> 'id', 'invoice');
  if (select (e ->> 'open')::numeric from jsonb_array_elements(v_made) e where e ->> 'sourceLineId' = v_line::text) <> 4 then
    raise exception 'not handed back: %', v_made;
  end if;
end;
$$;`);
  });

  it("makes a contract from a quote and bills it up to its value", async () => {
    await onSales(`do $$
declare${DECLARE}
begin${SETUP}
  v_contract := better_supabase.contract_from_quote((v_quote ->> 'id')::uuid, null);
  if v_contract ->> 'value' <> '4500' or v_contract ->> 'counterpartyId' <> '${COMPANY}' then raise exception 'contract: %', v_contract; end if;
  if better_supabase.contract_from_quote((v_quote ->> 'id')::uuid, null) ->> 'id' <> v_contract ->> 'id' then raise exception 'made twice'; end if;
  ${refuses("better_supabase.invoice_from_contract((v_contract ->> 'id')::uuid, null)", "INVOICE_CONTRACT_NOT_ACTIVE")}
  update better_supabase.contracts set status = 'active', starts_on = current_date;
  v_made := better_supabase.invoice_from_contract((v_contract ->> 'id')::uuid, '{"amount":"4000"}'::jsonb);
  v_invoice := (v_made ->> 'id')::uuid;
  ${refuses(`better_supabase.invoice_from_contract((v_contract ->> 'id')::uuid, '{"amount":"501"}'::jsonb)`, "INVOICE_CONTRACT_AMOUNT")}
  update better_supabase.invoices set status = 'void' where id = v_invoice;
  v_made := better_supabase.invoice_from_contract((v_contract ->> 'id')::uuid, null);
  if v_made ->> 'subtotal' <> '4500' then raise exception 'rest: %', v_made; end if;
  v_list := ${traced("invoice", "v_made ->> 'id'", "sources")};
  if v_list is distinct from 'contract>quote>deal' then raise exception 'sources: %', v_list; end if;
end;
$$;`);
  });

  it("refuses to bill an order whose quote was billed", async () => {
    await onSales(`do $$
declare${DECLARE}
begin${SETUP}
  v_order := better_supabase.order_from_quote((v_quote ->> 'id')::uuid, null);
  update better_supabase.order_lines set quantity_fulfilled = quantity;
  v_made := better_supabase.invoice_from_quote((v_quote ->> 'id')::uuid, null);
  ${refuses(`better_supabase.invoice_from_order((v_order ->> 'id')::uuid)`, "INVOICE_SOURCE_BILLED")}
  -- Deleting the draft frees the order.
  perform better_supabase.delete_invoice((v_made ->> 'id')::uuid);
  v_made := better_supabase.invoice_from_order((v_order ->> 'id')::uuid);
  if jsonb_array_length(v_made -> 'invoices') <> 1 then raise exception 'not freed: %', v_made; end if;
end;
$$;`);
  });

  it("bills a purchase order for what came in and is not billed", async () => {
    await expect(
      run(
        `do $$
declare${DECLARE}
  v_product uuid;
  v_variant uuid;
  v_location uuid;
  v_po uuid;
begin
  ${SERVICE}
  v_product := (better_supabase.upsert_product('${TENANT}', null, 'Bolts', 'bolts', null, 'physical', null) ->> 'id')::uuid;
  v_variant := (better_supabase.upsert_variant(v_product, null, 'BOLT', null, 'Bolts', null, null, true, false, null) ->> 'id')::uuid;
  v_location := (better_supabase.upsert_location('${TENANT}', null, 'L', 'Dock', null, null) ->> 'id')::uuid;
  v_po := (better_supabase.upsert_purchase_order('${TENANT}', null, v_location, 'company', '${COMPANY}', 'EUR', null,
    jsonb_build_array(jsonb_build_object('variantId', v_variant, 'quantity', 10, 'unitCost', '200')), null) ->> 'id')::uuid;
  perform better_supabase.place_purchase_order(v_po);
  ${refuses("better_supabase.invoice_from_purchase_order(v_po)", "INVOICE_SOURCE_NOT_READY")}
  select id into v_line from better_supabase.purchase_order_lines where purchase_order_id = v_po;
  perform better_supabase.receive_purchase_order(v_po, jsonb_build_array(jsonb_build_object('lineId', v_line, 'quantity', 6)));
  -- A bill entered by hand counts by product and is linked too.
  v_made := better_supabase.create_invoice('${TENANT}',
    jsonb_build_object('direction', 'purchase', 'title', 'By hand', 'currency', 'EUR', 'company', '{"type":"company","id":"${COMPANY}"}'::jsonb, 'purchaseOrderId', v_po),
    jsonb_build_array(jsonb_build_object('description', 'Bolts', 'quantity', 1, 'unitAmount', 200, 'product', jsonb_build_object('type', 'product_variant', 'id', v_variant))));
  v_list := ${traced("purchase_order", "v_po::text", "targets")};
  if v_list is distinct from 'invoice' then raise exception 'by hand: %', v_list; end if;
  ${refuses(
    `better_supabase.invoice_from_purchase_order(v_po, jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('id', v_line, 'quantity', 6))))`,
    "INVOICE_SOURCE_QUANTITY",
  )}
  v_made := better_supabase.invoice_from_purchase_order(v_po, jsonb_build_object('supplierReference', 'S-1', 'lines', jsonb_build_array(jsonb_build_object('id', v_line, 'quantity', 2))));
  if v_made ->> 'direction' <> 'purchase' or v_made ->> 'subtotal' <> '400' then raise exception 'bill: %', v_made; end if;
  v_made := better_supabase.invoice_from_purchase_order(v_po);
  if v_made ->> 'subtotal' <> '600' then raise exception 'rest: %', v_made; end if;
  ${refuses("better_supabase.invoice_from_purchase_order(v_po)", "INVOICE_SOURCE_NOT_READY")}
  update better_supabase.invoices set status = 'void' where id = (v_made ->> 'id')::uuid;
  v_made := better_supabase.invoice_from_purchase_order(v_po);
  if v_made ->> 'subtotal' <> '600' then raise exception 'handed back: %', v_made; end if;
end;
$$;`,
        { modules: ["inventory", "invoices", "document-links"] },
      ),
    ).resolves.toBeUndefined();
  });

  it("turns a posted work order into time and one invoice", async () => {
    await expect(
      run(
        `do $$
declare${DECLARE}
  v_work uuid;
  v_booking uuid;
  v_part text;
begin
  ${SERVICE}
  v_work := (better_supabase.create_work_order('${TENANT}', 'Install the heat pump') ->> 'id')::uuid;
  v_booking := (better_supabase.create_dispatch_booking(v_work, '${ALICE}', '2030-02-04 09:00:00+00', '2030-02-04 11:00:00+00') ->> 'id')::uuid;
  perform better_supabase.set_dispatch_booking_status(v_booking, 'on_site');
  perform better_supabase.record_booking_journal(v_booking, 'travel', '2030-02-04 08:30:00+00', '2030-02-04 09:00:00+00');
  perform better_supabase.record_booking_journal(v_booking, 'working', '2030-02-04 09:00:00+00', '2030-02-04 10:30:00+00');
  v_part := better_supabase.record_work_order_part(v_work, 'Heat pump', 1) ->> 'id';
  ${refuses("better_supabase.time_from_work_order(v_work)", "BILLABLE_TIME_WORK_ORDER_NOT_POSTED")}
  perform better_supabase.set_dispatch_booking_status(v_booking, 'completed', 'Done', true);
  perform better_supabase.post_work_order(v_work);
  perform better_supabase.set_time_rate('${TENANT}', 6000, 'EUR', effective_from => '2029-01-01');
  v_made := better_supabase.time_from_work_order(v_work);
  if jsonb_array_length(v_made -> 'entryIds') <> 2 then raise exception 'entries: %', v_made; end if;
  if better_supabase.time_from_work_order(v_work) -> 'entryIds' <> v_made -> 'entryIds' then raise exception 'logged twice'; end if;
  ${refuses("better_supabase.invoice_from_work_order(v_work)", "BILLABLE_TIME_PART_AMOUNT")}
  v_made := better_supabase.invoice_from_work_order(v_work, jsonb_build_object('partAmounts', jsonb_build_object(v_part, '250000')));
  v_invoice := (v_made ->> 'id')::uuid;
  if v_made ->> 'subtotal' <> '262000' then raise exception 'invoice: %', v_made; end if;
  if better_supabase.invoice_from_work_order(v_work) ->> 'id' <> v_invoice::text then raise exception 'billed twice'; end if;
  v_list := ${traced("invoice", "v_invoice::text", "sources")};
  if v_list not in ('work_order>time_entry>time_entry', 'time_entry>time_entry>work_order', 'time_entry>work_order>time_entry') then raise exception 'sources: %', v_list; end if;
  -- A draft that goes away frees the work order and its time.
  perform better_supabase.delete_invoice(v_invoice);
  v_made := better_supabase.invoice_from_work_order(v_work, jsonb_build_object('partAmounts', jsonb_build_object(v_part, '0')));
  if v_made ->> 'subtotal' <> '12000' then raise exception 'again: %', v_made; end if;
end;
$$;`,
        {
          modules: [
            "dispatch",
            "time-entries",
            "invoices",
            "billable-time",
            "document-links",
          ],
        },
      ),
    ).resolves.toBeUndefined();
  });

  it("copies the lineage of an older install without loss", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
  v_task uuid := gen_random_uuid();
  v_links integer;
begin${SETUP}
  v_order := better_supabase.order_from_quote((v_quote ->> 'id')::uuid, null);
  update better_supabase.order_lines set quantity_fulfilled = quantity;
  select id into v_line from better_supabase.order_lines where quantity = 4;
  -- A voided invoice, then a live one for a part of the line.
  v_made := better_supabase.invoice_from_order((v_order ->> 'id')::uuid);
  update better_supabase.invoices set status = 'void' where id = (v_made -> 'invoices' -> 0 ->> 'id')::uuid;
  v_made := better_supabase.invoice_from_order((v_order ->> 'id')::uuid, jsonb_build_object('party', '{"type":"company","id":"${COMPANY}"}'::jsonb,
    'lines', jsonb_build_array(jsonb_build_object('id', v_line, 'quantity', 3))));
  v_invoice := (v_made -> 'invoices' -> 0 ->> 'id')::uuid;
  v_payment := better_supabase.open_payment('${TENANT}', 'invoice', v_invoice::text, 4500, 'EUR', 'stripe', 'key-1');
  v_contract := better_supabase.create_contract('${TENANT}', '{"title":"Care plan"}'::jsonb);
  insert into better_supabase.relations (tenant_id, kind, source_type, source_id, target_type, target_id)
    values ('${TENANT}', 'created_from', 'task', v_task::text, 'contract', v_contract ->> 'id');
  -- Free text in an origin column is no document, and the upgrade passes it by.
  v_quote := better_supabase.create_quote('${TENANT}', '{"title":"Phoned in","currency":"EUR"}'::jsonb, '[]'::jsonb);
  update better_supabase.quotes set origin_type = 'Phone call', origin_id = '12 May' where id = (v_quote ->> 'id')::uuid;

  -- The shape of version 1, with no link written yet.
  alter table better_supabase.document_links disable trigger user;
  delete from better_supabase.document_links;
  alter table better_supabase.document_links enable trigger user;
  alter table better_supabase.document_links drop column kind;
end;
$$;
${UPGRADE}
${UPGRADE}
do $$
declare${DECLARE}
begin
  ${SERVICE}
  select count(*) into v_count from better_supabase.document_links;
  v_list := (select ${traced("payment", "x.id::text", "sources")} from better_supabase.payments x);
  if v_list is distinct from 'invoice>order>quote>deal' then raise exception 'sources: %', v_list; end if;
  -- The billed quantity counts against the line, the voided bill does not.
  select (e ->> 'open')::numeric into v_count
  from better_supabase.orders o, jsonb_array_elements(better_supabase.get_document_lines('${TENANT}', 'order', o.id::text, 'invoice')) e
  where (e ->> 'quantity')::numeric = 4;
  if v_count is distinct from 1 then raise exception 'open: %', v_count; end if;
  select count(*) into v_count from better_supabase.document_links x where x.kind = 'copy';
  if v_count <> 3 then raise exception 'copies: %', v_count; end if;
  select count(*) into v_count from better_supabase.document_links x where x.source_type = 'contract' and x.target_type = 'task' and x.kind = 'lineage';
  if v_count <> 1 then raise exception 'relations: %', v_count; end if;
  select count(*) into v_count from (select 1 from better_supabase.document_links x group by x.source_type, x.source_id, x.source_line_id, x.target_type, x.target_id having count(*) > 1) d;
  if v_count <> 0 then raise exception 'copied twice: %', v_count; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("keeps the chain when the quote entity has another name", async () => {
    await expect(
      run(
        `do $$
declare${DECLARE}
begin
  ${SERVICE}
  v_deal := better_supabase.create_deal('${TENANT}', '{"name":"Big deal","currency":"EUR","closeOn":"2099-01-01"}'::jsonb, null);
  v_quote := better_supabase.create_estimate('${TENANT}', jsonb_build_object('title', 'Offer', 'currency', 'EUR', 'origin', jsonb_build_object('type', 'deal', 'id', v_deal ->> 'id')),
    '[{"description":"Chairs","quantity":4,"unitAmount":"1000"}]'::jsonb);
  update better_supabase.estimates set status = 'accepted';
  v_order := better_supabase.order_from_quote((v_quote ->> 'id')::uuid, null);
  v_list := ${traced("order", "v_order ->> 'id'", "sources")};
  if v_list is distinct from 'estimate>deal' then raise exception 'sources: %', v_list; end if;
  if better_supabase.order_from_quote((v_quote ->> 'id')::uuid, null) ->> 'id' <> v_order ->> 'id' then raise exception 'ordered twice'; end if;
end;
$$;`,
        {
          modules: ["deals", "quotes", "orders", "invoices", "document-links"],
          layout: {
            ...LAYOUT,
            modules: {
              ...LAYOUT.modules,
              quotes: { entities: { quote: "estimate" } },
            },
          },
        },
      ),
    ).resolves.toBeUndefined();
  });
});
