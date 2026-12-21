import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";
import type { InvoiceNames } from "./invoices-names.ts";

import { sqlString } from "../../core/template.ts";
import { tryColumnType } from "../column-type.ts";
import { documentType, isDocumentType, storedType } from "../document-type.ts";
import { lineColumn } from "../line-items-sql.ts";
import { flowLink, flowStore } from "../links.ts";
import { fail, userGrant } from "../shared.ts";
import { hasSources } from "./invoices-sources.ts";
import { linked } from "./manufacturing-sql.ts";
import { moduleOperations } from "./permissions-model.ts";
import { quoteParty, quotePartyType } from "./quotes-kit.ts";

/** The contracts an invoice can bill, with the columns that cap the amount. */
function contractsOf(ctx: BlockSqlContext): BlockSqlContext | undefined {
  const contracts = linked(ctx, "contracts");

  return flowStore(ctx) !== undefined &&
    contracts !== undefined &&
    contracts.has("contracts", "value") &&
    contracts.has("contracts", "currency")
    ? contracts
    : undefined;
}

/**
 * The inventory block's purchase orders, when a bill can refer to one and they
 * name their supplier.
 */
function purchasesOf(ctx: BlockSqlContext): BlockSqlContext | undefined {
  const inventory = linked(ctx, "inventory");

  return flowStore(ctx) !== undefined &&
    inventory !== undefined &&
    ctx.has("invoices", "direction") &&
    ctx.has("invoices", "purchaseOrder") &&
    inventory.hasTable("purchaseOrders") &&
    inventory.hasTable("purchaseOrderLines") &&
    inventory.has("purchaseOrders", "supplierType") &&
    inventory.has("purchaseOrders", "supplierId")
    ? inventory
    : undefined;
}

/** The contract entries of the conversions that render. */
export function invoiceConversions(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  const entry = (name: string): BlockSqlContractFunction => ({
    name,
    args: ["uuid", "jsonb"],
    returns: "jsonb",
  });

  return [
    ...(hasSources(ctx) ? [entry("invoice_from_order")] : []),
    ...(contractsOf(ctx) === undefined ? [] : [entry("invoice_from_contract")]),
    ...(purchasesOf(ctx) === undefined
      ? []
      : [entry("invoice_from_purchase_order")]),
  ];
}

/*
 * The source rows are `record` variables: the block that owns a source table
 * can render after this one, and a row type has to exist when the function is
 * created.
 */

/**
 * `invoice_from_order`, `invoice_from_contract` and
 * `invoice_from_purchase_order`: one source document, a draft invoice, and the
 * link with what was taken.
 */
export function invoiceConversionsSql(
  ctx: BlockSqlContext,
  n: InvoiceNames,
): string {
  return `${fromOrder(ctx, n)}${fromContract(ctx, n)}${fromPurchaseOrder(ctx, n)}`;
}

/** The company and contact of quote row `q`, as type and id. */
const partiesOf = (
  quotes: BlockSqlContext,
): readonly { readonly type: string; readonly id: string }[] =>
  (["company", "contact"] as const).flatMap((party) =>
    quoteParty(quotes, party) === undefined
      ? []
      : [
          {
            type: quotePartyType(quotes, party, "q."),
            id: `q.${quotes.col("quotes", `${party}Id`)}`,
          },
        ],
  );

const can = (
  ctx: BlockSqlContext,
  n: InvoiceNames,
  tenant: string,
  permission: string,
): string => `(${n.service} or ${ctx.can("tenant", tenant, permission)})`;

function fromOrder(ctx: BlockSqlContext, n: InvoiceNames): string {
  if (!hasSources(ctx)) {
    return "";
  }

  const orders = ctx.of("orders");
  const store = flowStore(ctx);
  const quotes = linked(ctx, "quotes");
  const o = (column: string): string => orders.col("orders", column);
  const i = (column: string): string => ctx.col("invoices", column);
  const name = "invoice_from_order";

  const buyer = orders.has("orders", "buyer")
    ? `case when v_order.${o("buyer")} ->> 'id' is not null and v_order.${o("buyer")} ->> 'type' is not null then v_order.${o("buyer")} - 'name' end`
    : "null::jsonb";

  // A quote billed on its own already covers the order made from it.
  const quoted =
    store === undefined || quotes === undefined
      ? ""
      : (() => {
          const l = (column: string): string => store.col("links", column);
          const links = store.table("links");
          const quoteType = sqlString(documentType(quotes, "quotes", "quote"));

          return `
  if exists (
    select 1 from ${links} a join ${links} b on b.${l("tenant")} = a.${l("tenant")} and b.${l("sourceType")} = a.${l("sourceType")} and b.${l("sourceId")} = a.${l("sourceId")}
    join ${ctx.table("invoices")} y on y.${i("id")} = ${tryColumnType(ctx.table("invoices"), ctx.colName("invoices", "id"), `b.${l("targetId")}`)}
    where a.${l("tenant")} = v_order.${o("tenant")} and a.${l("targetType")} = ${sqlString(documentType(orders, "orders", "order"))} and a.${l("targetId")} = v_order.${o("id")}::text
      and a.${l("sourceType")} = ${quoteType} and b.${l("targetType")} = ${sqlString(documentType(ctx, "invoices", "invoice"))}
      and a.${l("releasedAt")} is null and b.${l("releasedAt")} is null
      and ${ctx.is("invoices", "status", `y.${i("status")}`, ["void"], true)}
  ) then
    ${fail("INVOICE_SOURCE_BILLED", "the quote this order came from has its own invoice; bill the rest with invoice_from_quote", "55000")}
  end if;`;
        })();

  const parties = quotes === undefined ? [] : partiesOf(quotes);
  const q = (column: string): string => quotes?.col("quotes", column) ?? "";

  const keys =
    quotes === undefined
      ? []
      : [
          ...(orders.has("orders", "quote")
            ? [`v_order.${o("quote")}::text`]
            : []),
          ...(orders.has("orders", "originType") &&
          orders.has("orders", "originId")
            ? [
                `case when ${isDocumentType(`v_order.${o("originType")}`, storedType(quotes, "quotes", "quote"))} then v_order.${o("originId")} end`,
              ]
            : []),
        ];

  // An order made from a quote bills the quote's company, else its contact.
  const fromQuote =
    quotes === undefined || parties.length === 0 || keys.length === 0
      ? ""
      : `
  if v_party is null then
    select coalesce(${parties.map(({ type, id }) => `case when ${id} is not null then jsonb_build_object('type', ${type}, 'id', ${id}) end`).join(", ")}) into v_party
    from ${quotes.table("quotes")} q
    where q.${q("tenant")} = v_order.${o("tenant")} and q.${q("id")} = ${tryColumnType(quotes.table("quotes"), quotes.colName("quotes", "id"), `coalesce(${keys.join(", ")})`)};
  end if;`;

  return `
-- The draft invoice of one order: the delivered, unreturned quantity of its
-- lines that no live invoice has yet, through invoice_from_sources, with the
-- order's buyer as the party, else attrs.party ({ type, id }), else the company
-- or contact of the quote it came from. attrs: party, lines ([{ id, quantity }], a part of it), title and the keys of
-- create_invoice. An order whose quote was invoiced is refused. Needs the
-- invoices create and the orders read permission.
create or replace function ${n.fn(name)}(order_id uuid, attrs jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order record;
  v_attrs jsonb := coalesce(${name}.attrs, '{}'::jsonb);
  v_party jsonb;
begin
  select * into v_order from ${orders.table("orders")} x where x.${o("id")} = ${name}.order_id for update;
  if not found or not ${can(ctx, n, `v_order.${o("tenant")}`, orders.permission("read", moduleOperations("orders").read))} then
    ${fail("INVOICE_SOURCE_NOT_FOUND", "no such order you can invoice", "P0002")}
  end if;
  v_party := coalesce(${buyer}, v_attrs -> 'party');${fromQuote}
  if v_party is null then
    ${fail("INVOICE_SOURCE_PARTY", "this order names no buyer; pass attrs.party", "22023")}
  end if;${quoted}
  return ${n.fn("invoice_from_sources")}(v_order.${o("tenant")}, v_party,
    jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('type', 'order', 'id', v_order.${o("id")}, 'lines', v_attrs -> 'lines'))),
    jsonb_strip_nulls(jsonb_build_object('title', v_attrs ->> 'title', 'attrs', v_attrs - 'party' - 'lines' - 'title')));
end;
$$;
${userGrant(`${n.fn(name)}(uuid, jsonb)`)}
`;
}

function fromContract(ctx: BlockSqlContext, n: InvoiceNames): string {
  const contracts = contractsOf(ctx);
  const store = flowStore(ctx);

  if (contracts === undefined || store === undefined) {
    return "";
  }

  const c = (column: string): string => contracts.col("contracts", column);
  const l = (column: string): string => store.col("links", column);
  const name = "invoice_from_contract";
  const invoiceType = sqlString(documentType(ctx, "invoices", "invoice"));

  const contractType = sqlString(
    documentType(contracts, "contracts", "contract"),
  );

  const terms = contracts.has("contracts", "renewedCount")
    ? ` * (coalesce(v_contract.${c("renewedCount")}, 0) + 1)`
    : "";

  const company = ctx.has("invoices", "companyId");
  const contact = ctx.has("invoices", "contactId");
  const pair = `jsonb_build_object('type', v_contract.${c("counterpartyType")}, 'id', v_contract.${c("counterpartyId")})`;

  const party =
    contracts.has("contracts", "counterpartyType") &&
    contracts.has("contracts", "counterpartyId") &&
    (company || contact)
      ? ` || case when v_contract.${c("counterpartyId")} is null then '{}'::jsonb${company && contact ? ` when v_contract.${c("counterpartyType")} = ${sqlString(n.contact)} then jsonb_build_object('contact', ${pair})` : ""} else jsonb_build_object('${company ? "company" : "contact"}', ${pair}) end`
      : "";

  return `
-- A draft invoice for a part of an active contract's value. attrs.amount
-- (minor units as text) is what this invoice bills, before tax, and what is
-- left without it; description and taxRateBps shape the line, and the rest
-- goes to create_invoice. A contract is never billed for more than its value
-- per term, and a voided invoice hands its amount back. A contract without a
-- value has no cap and needs an amount. Needs the invoices create and the
-- contracts read permission.
create or replace function ${n.fn(name)}(contract uuid, attrs jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_contract record;
  v_attrs jsonb := coalesce(${name}.attrs, '{}'::jsonb);
  v_amount bigint;
  v_left bigint;
  v_invoice jsonb;
begin
  select * into v_contract from ${contracts.table("contracts")} x where x.${c("id")} = ${name}.contract for update;
  if not found or not ${can(ctx, n, `v_contract.${c("tenant")}`, contracts.permission("read", moduleOperations("contracts").read))}
    or not ${can(ctx, n, `v_contract.${c("tenant")}`, n.create)} then
    ${fail("INVOICE_ORIGIN_NOT_FOUND", "no such contract you can invoice", "P0002")}
  end if;
  if v_contract.${c("status")} <> 'active' then
    ${fail("INVOICE_CONTRACT_NOT_ACTIVE", "only an active contract is invoiced", "55000")}
  end if;
  if v_attrs ->> 'amount' is not null and v_attrs ->> 'amount' !~ '^[0-9]{1,18}$' then
    ${fail("INVOICE_CONTRACT_AMOUNT", "amount is a whole number of minor units", "22023")}
  end if;
  if upper(v_attrs ->> 'currency') is distinct from v_contract.${c("currency")} and v_attrs ->> 'currency' is not null and v_contract.${c("currency")} is not null then
    ${fail("INVOICE_CONTRACT_AMOUNT", "the amount is in another currency than the contract", "22023")}
  end if;
  v_left := v_contract.${c("value")}${terms} - coalesce((
    select sum(y.${l("amount")}) from ${store.table("links")} y
    where y.${l("tenant")} = v_contract.${c("tenant")} and y.${l("sourceType")} = ${contractType} and y.${l("sourceId")} = v_contract.${c("id")}::text
      and y.${l("targetType")} = ${invoiceType} and y.${l("releasedAt")} is null), 0);
  v_amount := coalesce((v_attrs ->> 'amount')::bigint, v_left);
  if v_amount is null then
    ${fail("INVOICE_CONTRACT_AMOUNT", "this contract has no value; pass attrs.amount", "22023")}
  end if;
  if v_amount <= 0 or v_amount > v_left then
    ${fail("INVOICE_CONTRACT_AMOUNT", "the amount is more than the contract has left to bill", "22023")}
  end if;
  v_invoice := ${n.fn("create_invoice")}(v_contract.${c("tenant")},
    jsonb_build_object('title', v_contract.${c("title")}, 'currency', coalesce(v_contract.${c("currency")}, v_attrs ->> 'currency'))${party}
      || (v_attrs - 'amount' - 'description' - 'taxRateBps' - 'currency' - 'origin'),
    jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('description', coalesce(nullif(trim(v_attrs ->> 'description'), ''), v_contract.${c("title")}),
      'quantity', 1, 'unitAmount', v_amount::text, 'taxRateBps', v_attrs -> 'taxRateBps'))));
  ${flowLink(ctx, {
    tenant: `v_contract.${c("tenant")}`,
    from: { type: contractType, id: `v_contract.${c("id")}::text` },
    to: {
      type: invoiceType,
      id: `v_invoice ->> ${sqlString(ctx.colName("invoices", "id"))}`,
    },
    kind: "copy",
    amount: "v_amount",
  })}
  return v_invoice;
end;
$$;
${userGrant(`${n.fn(name)}(uuid, jsonb)`)}
`;
}

function fromPurchaseOrder(ctx: BlockSqlContext, n: InvoiceNames): string {
  const inventory = purchasesOf(ctx);
  const store = flowStore(ctx);

  if (inventory === undefined || store === undefined) {
    return "";
  }

  const po = (column: string): string =>
    inventory.col("purchaseOrders", column);

  const pl = (column: string): string =>
    inventory.col("purchaseOrderLines", column);

  const l = (column: string): string => store.col("links", column);
  const i = (column: string): string => ctx.col("invoices", column);
  const il = (column: string): string => ctx.col("lines", column);
  const variants = ctx.of("catalog");
  const name = "invoice_from_purchase_order";
  const invoiceType = sqlString(documentType(ctx, "invoices", "invoice"));
  const variantType = sqlString(variants.naming.rename("product_variant"));

  const orderType = sqlString(
    documentType(inventory, "purchaseOrders", "purchase_order"),
  );

  const party = `jsonb_build_object('type', v_order.${po("supplierType")}, 'id', v_order.${po("supplierId")})`;

  const supplier = ctx.has("invoices", "companyId") ? "company" : "contact";

  const optional = (column: "taxCode" | "taxRateBps"): string =>
    inventory.has("purchaseOrderLines", column)
      ? `, '${column}', ${lineColumn(inventory, "purchaseOrderLines", "y", column)}`
      : "";

  return `
-- The draft purchase bill of a purchase order: what it received and no live
-- bill has yet, at the order's unit costs, or the quantities in attrs.lines
-- ([{ id, quantity }], never more than that). Bills that name the order but
-- were entered by hand count by product. attrs takes supplierReference,
-- termsDays and the other keys of create_invoice. Needs the invoices purchase
-- and the inventory read permission.
create or replace function ${n.fn(name)}(purchase_order uuid, attrs jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order record;
  v_attrs jsonb := coalesce(${name}.attrs, '{}'::jsonb);
  v_wanted jsonb := ${name}.attrs -> 'lines';
  v_open jsonb;
  v_lines jsonb;
  v_taken jsonb;
  v_invoice jsonb;
begin
  select * into v_order from ${inventory.table("purchaseOrders")} x where x.${po("id")} = ${name}.purchase_order for update;
  if not found or not ${can(ctx, n, `v_order.${po("tenant")}`, inventory.permission("read", moduleOperations("inventory").read))}
    or not ${can(ctx, n, `v_order.${po("tenant")}`, n.purchase)} then
    ${fail("INVOICE_PURCHASE_ORDER_NOT_FOUND", "no such purchase order you can bill", "P0002")}
  end if;
  if v_wanted is not null and (jsonb_typeof(v_wanted) <> 'array' or exists (
    select 1 from jsonb_array_elements(v_wanted) w where jsonb_typeof(w) is distinct from 'object' or (w ->> 'id') is null
      or coalesce(w ->> 'quantity', '') !~ '^[0-9]{1,12}([.][0-9]{1,6})?$' or (w ->> 'quantity')::numeric <= 0)) then
    ${fail("INVOICE_SOURCE_INVALID", "lines is a list of { id, quantity } with a positive quantity", "22023")}
  end if;
  -- Per line: received less billed. A bill entered by hand has no link, so its
  -- quantity is spread over the product's lines in their order.
  with billed as (
    select ${lineColumn(ctx, "lines", "z", "productId")}::text as variant, sum(z.${il("quantity")}) as quantity
    from ${ctx.table("lines")} z join ${ctx.table("invoices")} b on b.${i("id")} = z.${il("parent")}
    where b.${i("purchaseOrder")} = v_order.${po("id")} and ${ctx.is("invoices", "kind", `b.${i("kind")}`, ["invoice"])}
      and ${ctx.is("invoices", "status", `b.${i("status")}`, ["void"], true)}
    group by 1
  ), rows as (
    select y.${pl("id")} as id, y.${pl("variant")}::text as variant, least(y.${pl("received")}, y.${pl("quantity")})::numeric as received,
      coalesce(sum(least(y.${pl("received")}, y.${pl("quantity")})) over (partition by y.${pl("variant")} order by y.${pl("id")} rows between unbounded preceding and 1 preceding), 0)::numeric as earlier,
      coalesce((select sum(k.${l("quantity")}) from ${store.table("links")} k where k.${l("sourceType")} = ${orderType} and k.${l("sourceLine")} = y.${pl("id")}::text
        and k.${l("targetType")} = ${invoiceType} and k.${l("releasedAt")} is null), 0)::numeric as taken
    from ${inventory.table("purchaseOrderLines")} y where y.${pl("order")} = v_order.${po("id")}
  )
  select coalesce(jsonb_object_agg(r.id, r.received - greatest(r.taken, least(r.received, greatest(coalesce(b.quantity, 0) - r.earlier, 0)))), '{}'::jsonb)
    into v_open
  from rows r left join billed b on b.variant = r.variant;
  -- A line can be listed more than once; what counts is its sum.
  if exists (select 1 from jsonb_array_elements(coalesce(v_wanted, '[]'::jsonb)) w
    group by w ->> 'id' having sum((w ->> 'quantity')::numeric) > coalesce((v_open ->> (w ->> 'id'))::numeric, 0)) then
    ${fail("INVOICE_SOURCE_QUANTITY", "a line is billed for more than was received and not yet billed", "22023")}
  end if;
  select jsonb_agg(jsonb_build_object('description', coalesce((select v.${variants.col("variants", "sku")} from ${variants.table("variants")} v where v.${variants.col("variants", "id")} = y.${pl("variant")}), y.${pl("variant")}::text),
      'quantity', q.quantity, 'unitAmount', y.${pl("unitCost")}::text, 'product', jsonb_build_object('type', ${variantType}, 'id', y.${pl("variant")}::text)${optional("taxRateBps")}${optional("taxCode")}) order by y.${pl("id")}),
    jsonb_agg(jsonb_build_object('sourceLineId', y.${pl("id")}, 'quantity', q.quantity) order by y.${pl("id")})
    into v_lines, v_taken
  from ${inventory.table("purchaseOrderLines")} y
  cross join lateral (
    select case when v_wanted is null then (v_open ->> y.${pl("id")}::text)::numeric
      else (select sum((w ->> 'quantity')::numeric) from jsonb_array_elements(v_wanted) w where w ->> 'id' = y.${pl("id")}::text) end as quantity
  ) q
  where y.${pl("order")} = v_order.${po("id")} and q.quantity > 0;
  if v_lines is null then
    ${fail("INVOICE_SOURCE_NOT_READY", "nothing was received that is not billed yet", "55000")}
  end if;
  v_invoice := ${n.fn("create_invoice")}(v_order.${po("tenant")},
    jsonb_build_object('title', 'Purchase order' || coalesce(' ' || ${inventory.has("purchaseOrders", "number") ? `v_order.${po("number")}::text` : "null"}, ''), '${supplier}', ${party})
      || (v_attrs - 'lines' - 'origin')
      || jsonb_build_object('direction', 'purchase', 'purchaseOrderId', v_order.${po("id")}, 'currency', v_order.${po("currency")}),
    v_lines);
  ${flowLink(ctx, {
    tenant: `v_order.${po("tenant")}`,
    from: { type: orderType, id: `v_order.${po("id")}::text` },
    to: {
      type: invoiceType,
      id: `v_invoice ->> ${sqlString(ctx.colName("invoices", "id"))}`,
    },
    lines: "v_taken",
    kind: "copy",
  })}
  return v_invoice;
end;
$$;
${userGrant(`${n.fn(name)}(uuid, jsonb)`)}
`;
}
