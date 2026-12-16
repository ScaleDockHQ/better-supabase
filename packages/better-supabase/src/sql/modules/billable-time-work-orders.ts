import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { tryColumnType } from "../column-type.ts";
import { documentType } from "../document-type.ts";
import { flowLink, flowStore } from "../links.ts";
import { SERVICE_CALLER, fail, userGrant } from "../shared.ts";
import { linked } from "./manufacturing-sql.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The dispatch block whose posted work orders turn into time and invoices. */
function dispatchOf(ctx: BlockSqlContext): BlockSqlContext | undefined {
  const dispatch = linked(ctx, "dispatch");

  return flowStore(ctx) !== undefined &&
    dispatch?.hasTable("postings") === true &&
    dispatch.hasTable("bookingJournals") &&
    dispatch.hasTable("workOrderBookings")
    ? dispatch
    : undefined;
}

/** The contract entries of the work order conversions, when they render. */
export const workOrderConversions = (
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] =>
  dispatchOf(ctx) === undefined
    ? []
    : [
        { name: "time_from_work_order", args: ["uuid"], returns: "jsonb" },
        {
          name: "invoice_from_work_order",
          args: ["uuid", "jsonb"],
          returns: "jsonb",
        },
      ];

/**
 * `time_from_work_order` and `invoice_from_work_order`: a posted work order's
 * journals as billable time, and that time with its parts as a draft invoice.
 */
export function workOrderConversionsSql(ctx: BlockSqlContext): string {
  const dispatch = dispatchOf(ctx);
  const store = flowStore(ctx);

  if (dispatch === undefined || store === undefined) {
    return "";
  }

  const invoices = ctx.of("invoices");
  const time = ctx.of("time-entries");
  const w = (column: string): string => dispatch.col("workOrders", column);

  const b = (column: string): string =>
    dispatch.col("workOrderBookings", column);

  const p = (column: string): string => dispatch.col("postings", column);

  const j = (column: string): string => dispatch.col("bookingJournals", column);

  const e = (column: string): string => time.col("entries", column);
  const l = (column: string): string => store.col("links", column);
  const links = store.table("links");

  const orderType = sqlString(
    documentType(dispatch, "workOrders", "work_order"),
  );

  const entryType = sqlString(documentType(time, "entries", "time_entry"));
  const invoiceType = sqlString(documentType(invoices, "invoices", "invoice"));

  const readOrder = dispatch.permission(
    "read",
    moduleOperations("dispatch").read,
  );

  const operations = moduleOperations("billable-time");
  const invoice = ctx.permission("invoice", operations.invoice);

  const can = (permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", `v_order.${w("tenant")}`, permission)})`;

  const load = (
    name: string,
    permissions: readonly string[],
  ): string => `select * into v_order from ${dispatch.table("workOrders")} x where x.${w("id")} = ${name}.work_order_id for update;
  if not found or not ${permissions.map(can).join(" or not ")} then
    ${fail("BILLABLE_TIME_WORK_ORDER_NOT_FOUND", "no such work order you can bill", "P0002")}
  end if;
  select * into v_posting from ${dispatch.table("postings")} x where x.${p("workOrder")} = v_order.${w("id")};
  if v_posting.${p("id")} is null then
    ${fail("BILLABLE_TIME_WORK_ORDER_NOT_POSTED", "post the work order before it is billed", "55000")}
  end if;`;

  const linkedTo = (target: string): string =>
    `${links} y where y.${l("tenant")} = v_order.${w("tenant")} and y.${l("sourceType")} = ${orderType} and y.${l("sourceId")} = v_order.${w("id")}::text
      and y.${l("targetType")} = ${target} and y.${l("releasedAt")} is null`;

  const customer = invoices.has("invoices", "companyId")
    ? `case when v_order.${w("subjectType")} = ${sqlString(invoices.text("company", "company"))} then jsonb_build_object('company', jsonb_build_object('type', v_order.${w("subjectType")}, 'id', v_order.${w("subjectId")})) else '{}'::jsonb end`
    : "'{}'::jsonb";

  return `
-- The billable time of a posted work order: one time entry per billable
-- journal line, on the work order, for the technician who worked it. Made
-- once; calling it again returns the entries that exist. An entry that
-- overlaps time the technician tracked by hand is refused, as log_time does.
-- Needs the dispatch read permission and the time entries permission to log
-- time for another member.
create or replace function ${ctx.fn("time_from_work_order")}(work_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order record;
  v_posting record;
  v_journal record;
  v_entry jsonb;
  v_entries jsonb;
begin
  ${load("time_from_work_order", [readOrder])}
  select jsonb_agg(x.${e("id")} order by x.${e("startedAt")}, x.${e("id")}) into v_entries
  from ${time.table("entries")} x where x.${e("id")} in (select ${tryColumnType(time.table("entries"), time.colName("entries", "id"), `y.${l("targetId")}`)} from ${linkedTo(entryType)});
  if v_entries is not null then
    return jsonb_build_object('workOrderId', v_order.${w("id")}, 'entryIds', v_entries, 'created', false);
  end if;
  v_entries := '[]'::jsonb;
  for v_journal in
    select x.${b("technician")} as technician, z.${j("startedAt")} as started_at, z.${j("endedAt")} as ended_at, z.${j("kind")} as kind
    from ${dispatch.table("bookingJournals")} z join ${dispatch.table("workOrderBookings")} x on x.${b("id")} = z.${j("booking")}
    where x.${b("workOrder")} = v_order.${w("id")} and z.${j("billable")} and z.${j("endedAt")} > z.${j("startedAt")}
    order by z.${j("startedAt")}, z.${j("id")}
  loop
    v_entry := ${time.fn("log_time")}(tenant => v_order.${w("tenant")}, started_at => v_journal.started_at, ended_at => v_journal.ended_at,
      subject_type => ${orderType}, subject_id => v_order.${w("id")}::text, billable => true,
      note => case v_journal.kind when 'working' then 'Labor' else initcap(v_journal.kind) end || ' on ' || left(v_order.${w("title")}, 200), user_id => v_journal.technician);
    ${flowLink(ctx, {
      tenant: `v_order.${w("tenant")}`,
      from: { type: orderType, id: `v_order.${w("id")}::text` },
      to: { type: entryType, id: "v_entry ->> 'id'" },
    })}
    v_entries := v_entries || jsonb_build_array(v_entry ->> 'id');
  end loop;
  return jsonb_build_object('workOrderId', v_order.${w("id")}, 'entryIds', v_entries, 'created', jsonb_array_length(v_entries) > 0);
end;
$$;
${userGrant(`${ctx.fn("time_from_work_order")}(uuid)`)}

-- The draft invoice of a posted work order: its billable time at the rate card
-- and its parts. attrs.partAmounts maps a part's id to its unit amount (minor
-- units as text); a part without one is refused, so nothing is billed for free
-- by accident, and 0 bills it for nothing. The rest of attrs goes to
-- create_invoice. Made once: a work order with a live invoice returns it, and
-- voiding or deleting that invoice frees the work order. Needs the billable
-- time invoice and the dispatch read permission.
create or replace function ${ctx.fn("invoice_from_work_order")}(work_order_id uuid, attrs jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order record;
  v_posting record;
  v_attrs jsonb := coalesce(invoice_from_work_order.attrs, '{}'::jsonb);
  v_amounts jsonb := coalesce(invoice_from_work_order.attrs -> 'partAmounts', '{}'::jsonb);
  v_entries jsonb;
  v_unbilled jsonb;
  v_time jsonb;
  v_parts jsonb;
  v_currency text;
  v_invoice jsonb;
  v_id text;
begin
  ${load("invoice_from_work_order", [readOrder, invoice])}
  select y.${l("targetId")} into v_id from ${linkedTo(invoiceType)} limit 1;
  if v_id is not null then
    return ${invoices.fn("get_invoice")}(v_id::uuid);
  end if;
  if jsonb_typeof(v_amounts) <> 'object' or exists (select 1 from jsonb_each_text(v_amounts) g where g.value !~ '^[0-9]{1,15}$') then
    ${fail("BILLABLE_TIME_PART_AMOUNT", "partAmounts maps a part id to its unit amount in minor units", "22023")}
  end if;
  if exists (select 1 from jsonb_array_elements(v_posting.${p("lines")}) g where g ->> 'type' = 'part' and v_amounts ->> (g ->> 'partId') is null) then
    ${fail("BILLABLE_TIME_PART_AMOUNT", "a part has no unit amount; pass it in attrs.partAmounts", "22023")}
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || v_order.${w("tenant")}::text, 0));
  v_entries := ${ctx.fn("time_from_work_order")}(v_order.${w("id")}) -> 'entryIds';
  select coalesce(jsonb_agg(g.id), '[]'::jsonb) into v_unbilled
  from jsonb_array_elements_text(v_entries) g(id)
  where not exists (select 1 from ${ctx.table("billed")} d where d.${ctx.col("billed", "entry")}::text = g.id);
  v_time := case when jsonb_array_length(v_unbilled) = 0 then '[]'::jsonb
    else ${ctx.fn("time_lines_for_invoice")}(v_order.${w("tenant")}, jsonb_build_object('entryIds', v_unbilled), 'member') end;
  if (select count(*) from jsonb_array_elements(v_time) g, jsonb_array_elements(g -> 'entryIds') x) <> jsonb_array_length(v_unbilled) then
    ${fail("TIME_RATE_MISSING", "some billable entries have no rate; set one on the entry or the rate card", "22023")}
  end if;
  if (select count(distinct g ->> 'currency') from jsonb_array_elements(v_time) g) > 1 then
    ${fail("BILLABLE_TIME_CURRENCIES", "the entries are billed in several currencies; name one", "22023")}
  end if;
  v_currency := coalesce(v_time -> 0 ->> 'currency', upper(v_attrs ->> 'currency'));
  if upper(v_attrs ->> 'currency') is distinct from v_currency and v_attrs ->> 'currency' is not null then
    ${fail("BILLABLE_TIME_CURRENCIES", "the time is rated in another currency than attrs.currency", "22023")}
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('description', g ->> 'name', 'quantity', (g ->> 'quantity')::numeric, 'unitAmount', v_amounts ->> (g ->> 'partId')) order by n), '[]'::jsonb) into v_parts
  from jsonb_array_elements(v_posting.${p("lines")}) with ordinality as x(g, n) where g ->> 'type' = 'part';
  if jsonb_array_length(v_time) + jsonb_array_length(v_parts) = 0 then
    ${fail("BILLABLE_TIME_EMPTY", "this work order has no billable time or parts", "P0002")}
  end if;
  v_invoice := ${invoices.fn("create_invoice")}(v_order.${w("tenant")},
    jsonb_build_object('title', v_order.${w("title")}) || ${customer} || (v_attrs - 'partAmounts' - 'origin') || jsonb_build_object('currency', v_currency),
    coalesce((select jsonb_agg(jsonb_build_object('description', g ->> 'description', 'quantity', (g ->> 'quantity')::numeric, 'unitAmount', g ->> 'unitAmount')) from jsonb_array_elements(v_time) g), '[]'::jsonb) || v_parts);
  if jsonb_array_length(v_unbilled) > 0 then
    perform ${ctx.fn("claim_time_for_invoice")}(v_order.${w("tenant")}, (v_invoice ->> ${sqlString(invoices.colName("invoices", "id"))})::uuid, v_unbilled);
  end if;
  ${flowLink(ctx, {
    tenant: `v_order.${w("tenant")}`,
    from: { type: orderType, id: `v_order.${w("id")}::text` },
    to: {
      type: invoiceType,
      id: `v_invoice ->> ${sqlString(invoices.colName("invoices", "id"))}`,
    },
    kind: "copy",
  })}
  return v_invoice;
end;
$$;
${userGrant(`${ctx.fn("invoice_from_work_order")}(uuid, jsonb)`)}
`;
}
