import type { BlockSqlContext } from "../context.ts";

import {
  loadRecordUnguarded,
  recordGuard,
  requireTouched,
} from "../record-guard.ts";
import {
  actorApprovalForbidden,
  fail,
  SERVICE_CALLER,
  userGrant,
} from "../shared.ts";
import { subscriptionSql } from "./subscriptions-functions.ts";

/** The SQLSTATE a pro forma run raises to roll its work back. */
const PRO_FORMA = "BS204";

/**
 * The period arithmetic, the billing run, the charge records, the dunning close
 * and the measures of the subscriptions module.
 */
export function subscriptionsBilling(ctx: BlockSqlContext): string {
  const k = subscriptionSql(ctx);
  const { subs, plans, lines, periods, changes } = k;
  const { s, p, l, d, c, fn, can, read, collect, subscriptionId } = k;
  const idType = ctx.idType;
  const invoices = ctx.of("invoices");
  const iv = (column: string): string => invoices.col("invoices", column);
  const ivTable = invoices.table("invoices");
  const maxCatchUp = Math.max(1, Math.trunc(ctx.number("maxCatchUp", 24)));
  const issueDefault = ctx.flag("issue", true);

  const periodMissing = fail(
    "SUBSCRIPTION_PERIOD_NOT_FOUND",
    "no such subscription period",
    "P0002",
  );

  const hooks = (
    name: string,
    ...args: readonly (readonly [string, string])[]
  ) => ctx.hook(name, args);

  // The columns the period window reads, from a subscription row.
  const window = (row: string, extra = ""): string =>
    `${fn("subscription_window")}(${row}.${s("anchorDate")}, ${row}.${s("startDate")}, ${row}.${s("intervalUnit")}, ${row}.${s("intervalCount")}, ${row}.${s("periodNo")}, ${row}.${s("resumeFrom")}, ${row}.${s("endDate")}, ${row}.${s("billingMode")})${extra}`;

  const chargeRecord = (
    type: string,
    row: string,
    period: string,
    reason: string,
    next: string,
    attempt: string,
  ): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${s("tenant")}, 'id', ${row}.${s("id")}, 'periodId', ${period}.${d("id")}, 'invoiceId', ${period}.${d("invoice")}, 'amount', ${period}.${d("amount")}::text, 'currency', ${period}.${d("currency")}, 'attempt', ${attempt}, 'reason', ${reason}, 'nextAttemptAt', ${next})`,
      subject: `'subscriptions/' || ${row}.${s("id")}::text`,
      tenant: `${row}.${s("tenant")}`,
      audit: {
        category: "billing",
        targetType: "subscription",
        recordId: `${row}.${s("id")}::text`,
        targetLabel: `${row}.${s("title")}`,
        summary: `'${type === "subscription.charged" ? "charged a subscription" : "a subscription charge failed"}'`,
      },
    });

  const closeRow = (
    row: string,
    reason: string,
  ): string => `update ${subs} x set ${s("status")} = 'closed', ${s("closedAt")} = now(),
      ${s("closeReason")} = coalesce(x.${s("closeReason")}, ${reason}), ${s("nextInvoiceDate")} = null, ${s("updatedAt")} = now()
    where x.${s("id")} = ${row}.${s("id")}
    returning * into ${row};
    ${k.log("closed", row, `jsonb_strip_nulls(jsonb_build_object('reason', ${row}.${s("closeReason")}))`, k.subRecord("subscription.closed", row, "closed a subscription"))}`;

  const periodRow = (period: string): string => k.periodJson(period);

  return `
-- The start of period n: the anchor plus n whole intervals. Each period counts
-- from the anchor, so a month that ends on the 31st does not drift.
create or replace function ${fn("subscription_boundary")}(a_anchor date, a_unit text, a_count integer, a_n integer)
returns date
language sql
immutable
set search_path = ''
as $$
  select case a_unit
    when 'week' then a_anchor + 7 * a_count * a_n
    when 'year' then (a_anchor + make_interval(months => 12 * a_count * a_n))::date
    else (a_anchor + make_interval(months => a_count * a_n))::date
  end
$$;

-- The day periods align to: the start itself, or with alignment the next
-- calendar boundary (the 1st of the month, Monday, 1 January).
create or replace function ${fn("subscription_anchor")}(a_start date, a_unit text, a_align boolean)
returns date
language sql
immutable
set search_path = ''
as $$
  select case
    when not coalesce(a_align, false) then a_start
    when a_unit = 'week' then case when extract(isodow from a_start) = 1 then a_start else (a_start + (8 - extract(isodow from a_start)::integer)) end
    when a_unit = 'year' then case when extract(doy from a_start) = 1 then a_start else (date_trunc('year', a_start) + interval '1 year')::date end
    else case when extract(day from a_start) = 1 then a_start else (date_trunc('month', a_start) + interval '1 month')::date end
  end
$$;

-- The window of the next period to bill: its nominal bounds (a whole interval),
-- the days actually served (after the start, a resume and before a dated end),
-- the days that count for proration and the day it is invoiced.
create or replace function ${fn("subscription_window")}(a_anchor date, a_start date, a_unit text, a_count integer, a_no integer, a_resume date, a_end date, a_mode text)
returns table (nominal_start date, nominal_end date, period_start date, period_end date, nominal_days integer, invoice_on date)
language sql
immutable
set search_path = ''
as $$
  select b.ns, b.ne, w.ps, w.pe, b.ne - b.ns,
    case when a_mode = 'prepaid' then w.ps else w.pe end
  from (select ${fn("subscription_boundary")}(a_anchor, a_unit, a_count, a_no) as ns,
      ${fn("subscription_boundary")}(a_anchor, a_unit, a_count, a_no + 1) as ne) b
  cross join lateral (select greatest(b.ns, a_start, coalesce(a_resume, b.ns)) as ps,
      least(b.ne, coalesce(a_end + 1, b.ne)) as pe) w
$$;
revoke execute on function ${fn("subscription_boundary")}(date, text, integer, integer) from public, anon, authenticated;
revoke execute on function ${fn("subscription_anchor")}(date, text, boolean) from public, anon, authenticated;
revoke execute on function ${fn("subscription_window")}(date, date, text, integer, integer, date, date, text) from public, anon, authenticated;

-- Sets period_no and next_invoice_date to the next period with something to
-- serve, and closes a subscription whose dated end has been billed through.
create or replace function ${fn("subscription_refresh")}(sub_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${subs}%rowtype;
  v_w record;
  v_next date;
  v_guard integer := 0;
begin
  ${loadRecordUnguarded(`select * into v_row from ${subs} x where x.${s("id")} = subscription_refresh.sub_id for update;`, "return;", "internal function")}
  if v_row.${s("status")} <> 'active' then
    update ${subs} x set ${s("nextInvoiceDate")} = null where x.${s("id")} = v_row.${s("id")};
    return;
  end if;
  loop
    select * into v_w from ${window("v_row")};
    if v_row.${s("endDate")} is not null and (v_w.nominal_start > v_row.${s("endDate")} or v_w.period_start > v_row.${s("endDate")}) then
      v_next := null;
      exit;
    end if;
    if v_w.period_end > v_w.period_start then
      v_next := v_w.invoice_on;
      exit;
    end if;
    v_row.${s("periodNo")} := v_row.${s("periodNo")} + 1;
    v_guard := v_guard + 1;
    if v_guard > 2000 then
      v_next := null;
      exit;
    end if;
  end loop;
  update ${subs} x set ${s("periodNo")} = v_row.${s("periodNo")}, ${s("nextInvoiceDate")} = v_next
    where x.${s("id")} = v_row.${s("id")}
    returning * into v_row;
  if v_next is null and v_row.${s("endDate")} is not null then
    ${closeRow("v_row", "'terminated'")}
  end if;
end;
$$;
revoke execute on function ${fn("subscription_refresh")}(uuid) from public, anon, authenticated;

-- The invoice lines of one period: each line for the days it overlaps the
-- period, its price in proportion when that is not the whole nominal period.
create or replace function ${fn("subscription_period_lines")}(sub_id uuid, a_start date, a_end date, a_days integer)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'description', y.${l("description")} || ' ' || a_start::text || ' to ' || (a_end - 1)::text
      || case when t.days < a_days then ' (' || t.days || ' of ' || a_days || ' days)' else '' end,
    'quantity', y.${l("quantity")}::text,
    'unitAmount', (case when t.days >= a_days then y.${l("unitPrice")} else round(y.${l("unitPrice")}::numeric * t.days / a_days)::bigint end)::text
  ) order by (y.${l("kind")} = 'plan') desc, y.${l("createdAt")}, y.${l("id")}), '[]'::jsonb)
  from ${lines} y
  cross join lateral (select greatest(0, least(a_end, coalesce(y.${l("endsOn")} + 1, a_end)) - greatest(a_start, y.${l("startsOn")})) as days) t
  where y.${l("subscription")} = subscription_period_lines.sub_id and t.days > 0 and y.${l("unitPrice")} > 0
$$;
revoke execute on function ${fn("subscription_period_lines")}(uuid, date, date, integer) from public, anon, authenticated;

-- Creates, and unless issue is false issues, an invoice for the subscription's
-- customer through the invoices block. Returns its id and total.
create or replace function ${fn("subscription_invoice")}(sub_id uuid, a_lines jsonb, a_title text, a_on date, a_issue boolean)
returns table (invoice_id uuid, total bigint)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_sub ${subs}%rowtype;
  v_terms integer;
  v_invoice jsonb;
  v_id uuid;
begin
  select * into v_sub from ${subs} x where x.${s("id")} = subscription_invoice.sub_id;
  select pl.${p("termsDays")} into v_terms from ${plans} pl where pl.${p("id")} = v_sub.${s("plan")};
  v_invoice := ${invoices.fn("create_invoice")}(v_sub.${s("tenant")},
    jsonb_strip_nulls(jsonb_build_object('title', subscription_invoice.a_title, 'currency', v_sub.${s("currency")}, 'termsDays', v_terms,
      v_sub.${s("partyRole")}, jsonb_build_object('type', v_sub.${s("partyType")}, 'id', v_sub.${s("partyId")}))),
    subscription_invoice.a_lines);
  v_id := (v_invoice ->> 'id')::uuid;
  if subscription_invoice.a_issue then
    perform ${invoices.fn("issue_invoice")}(v_id, least(subscription_invoice.a_on, current_date));
  end if;
  return query select v_id, (select i.${iv("total")} from ${ivTable} i where i.${iv("id")} = v_id);
end;
$$;
revoke execute on function ${fn("subscription_invoice")}(uuid, jsonb, text, date, boolean) from public, anon, authenticated;

-- Applies a change to the lines and the plan. An index correction raises the
-- price of every open line by percentBps and works out, for each invoiced
-- period from effectiveOn, the extra the new price would have cost; the next
-- invoice carries those as correction lines.
create or replace function ${fn("subscription_apply_change")}(change_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_change ${changes}%rowtype;
  v_sub ${subs}%rowtype;
  v_plan ${plans}%rowtype;
  v_payload jsonb;
  v_bps integer;
  v_line uuid;
  v_corrections jsonb;
  v_price bigint;
begin
  select * into v_change from ${changes} y where y.${c("id")} = subscription_apply_change.change_id for update;
  select * into v_sub from ${subs} x where x.${s("id")} = v_change.${c("subscription")};
  v_payload := v_change.${c("payload")};
  v_bps := (v_payload ->> 'percentBps')::integer;
  v_line := nullif(v_payload ->> 'lineId', '')::uuid;
  if v_change.${c("kind")} = 'price' then
    if v_payload ->> 'unitPrice' is null and v_bps is null then
      ${k.invalid("SUBSCRIPTION_CHANGE_INVALID", "a price change names a unitPrice or percentBps")}
    end if;
    update ${lines} y set ${l("unitPrice")} = coalesce((v_payload ->> 'unitPrice')::bigint, round(y.${l("unitPrice")}::numeric * (10000 + v_bps) / 10000)::bigint)
      where y.${l("subscription")} = v_sub.${s("id")} and y.${l("endsOn")} is null
        and (case when v_line is null then y.${l("kind")} = 'plan' else y.${l("id")} = v_line end);
  elsif v_change.${c("kind")} = 'quantity' then
    update ${lines} y set ${l("quantity")} = (v_payload ->> 'quantity')::numeric
      where y.${l("subscription")} = v_sub.${s("id")} and y.${l("endsOn")} is null
        and (case when v_line is null then y.${l("kind")} = 'plan' else y.${l("id")} = v_line end);
  elsif v_change.${c("kind")} = 'add_line' then
    insert into ${lines} (${l("tenant")}, ${l("subscription")}, ${l("kind")}, ${l("description")}, ${l("quantity")}, ${l("unitPrice")}, ${l("startsOn")})
    values (v_sub.${s("tenant")}, v_sub.${s("id")}, 'addon', trim(v_payload ->> 'description'), coalesce((v_payload ->> 'quantity')::numeric, 1), (v_payload ->> 'unitPrice')::bigint, v_change.${c("effectiveOn")});
  elsif v_change.${c("kind")} = 'remove_line' then
    ${requireTouched(
      `update ${lines} y set ${l("endsOn")} = greatest(y.${l("startsOn")}, v_change.${c("effectiveOn")} - 1)
      where y.${l("subscription")} = v_sub.${s("id")} and y.${l("id")} = v_line and (y.${l("endsOn")} is null or y.${l("endsOn")} > v_change.${c("effectiveOn")} - 1);`,
      k.invalid(
        "SUBSCRIPTION_CHANGE_INVALID",
        "the line is not an open line of this subscription",
      ),
      4,
    )}
  elsif v_change.${c("kind")} = 'plan' then
    select * into v_plan from ${plans} pl where pl.${p("id")} = (v_payload ->> 'planId')::uuid and pl.${p("tenant")} = v_sub.${s("tenant")} and pl.${p("active")};
    if not found or (v_plan.${p("intervalUnit")}, v_plan.${p("intervalCount")}) is distinct from (v_sub.${s("intervalUnit")}, v_sub.${s("intervalCount")}) then
      ${k.invalid("SUBSCRIPTION_PLAN_INVALID", "a plan change keeps the period length: the plan is unknown, inactive or bills in another interval")}
    end if;
    select coalesce((select z.${ctx.col("planPrices", "price")} from ${ctx.table("planPrices")} z where z.${ctx.col("planPrices", "plan")} = v_plan.${p("id")}
        and z.${ctx.col("planPrices", "pricelist")} = v_sub.${s("pricelist")} and z.${ctx.col("planPrices", "currency")} = v_sub.${s("currency")}),
      case when v_plan.${p("currency")} = v_sub.${s("currency")} then v_plan.${p("price")} end) into v_price;
    if v_price is null then
      ${k.invalid("SUBSCRIPTION_PRICE_MISSING", "the plan has no price in the subscription's currency")}
    end if;
    update ${lines} y set ${l("unitPrice")} = v_price, ${l("description")} = v_plan.${p("name")}
      where y.${l("subscription")} = v_sub.${s("id")} and y.${l("kind")} = 'plan' and y.${l("endsOn")} is null;
    update ${subs} x set ${s("plan")} = v_plan.${p("id")}, ${s("updatedAt")} = now() where x.${s("id")} = v_sub.${s("id")};
  elsif v_change.${c("kind")} = 'index_correction' then
    if v_bps is null or v_bps < -5000 or v_bps > 50000 then
      ${k.invalid("SUBSCRIPTION_CHANGE_INVALID", "an index correction names percentBps from -5000 to 50000 (basis points)")}
    end if;
    select coalesce(jsonb_agg(jsonb_build_object('description', 'Index correction ' || z.period_start::text || ' to ' || (z.period_end - 1)::text,
      'amount', z.amount::text, 'periodNo', z.period_no) order by z.period_no), '[]'::jsonb) into v_corrections
    from (
      select y.${d("periodNo")} as period_no, y.${d("periodStart")} as period_start, y.${d("periodEnd")} as period_end,
        round(y.${d("recurringAmount")}::numeric * v_bps / 10000
          * (y.${d("periodEnd")} - greatest(y.${d("periodStart")}, v_change.${c("effectiveOn")}))::numeric / (y.${d("periodEnd")} - y.${d("periodStart")}))::bigint as amount
      from ${periods} y
      where y.${d("subscription")} = v_sub.${s("id")} and y.${d("invoice")} is not null and y.${d("periodEnd")} > v_change.${c("effectiveOn")}
    ) z
    where z.amount <> 0;
    update ${lines} y set ${l("unitPrice")} = round(y.${l("unitPrice")}::numeric * (10000 + v_bps) / 10000)::bigint
      where y.${l("subscription")} = v_sub.${s("id")} and y.${l("endsOn")} is null;
    update ${changes} y set ${c("payload")} = y.${c("payload")} || jsonb_build_object('corrections', v_corrections)
      where y.${c("id")} = v_change.${c("id")};
  end if;
  update ${changes} y set ${c("status")} = 'applied', ${c("appliedAt")} = now() where y.${c("id")} = v_change.${c("id")};
end;
$$;
revoke execute on function ${fn("subscription_apply_change")}(uuid) from public, anon, authenticated;

-- The billing run: every active subscription whose next period falls due on or
-- before as_of, oldest first, at most ${maxCatchUp} periods each. A period bills once: the
-- (subscription, period) row is the key, so a second run finds it done. The
-- ids are null in a preview, whose work the caller rolls back.
create or replace function ${fn("subscription_bill_all")}(tenant ${idType}, as_of date, only_subscription uuid, do_issue boolean, preview boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_sub ${subs}%rowtype;
  v_w record;
  v_inv record;
  v_period ${periods}%rowtype;
  v_inserted uuid;
  v_lines jsonb;
  v_corrections jsonb;
  v_correction_ids uuid[];
  v_recurring bigint;
  v_billed jsonb := '[]'::jsonb;
  v_skipped jsonb;
  v_count integer;
begin
  select coalesce(jsonb_agg(jsonb_build_object(${subscriptionId}, x.${s("id")}, 'reason', 'in_exception') order by x.${s("id")}), '[]'::jsonb) into v_skipped
    from ${subs} x
    where x.${s("tenant")} = subscription_bill_all.tenant and x.${s("status")} = 'active' and x.${s("inException")}
      and x.${s("nextInvoiceDate")} <= subscription_bill_all.as_of
      and (subscription_bill_all.only_subscription is null or x.${s("id")} = subscription_bill_all.only_subscription);
  for v_sub in
    select * from ${subs} x
    where x.${s("tenant")} = subscription_bill_all.tenant and x.${s("status")} = 'active' and not x.${s("inException")}
      and x.${s("nextInvoiceDate")} <= subscription_bill_all.as_of
      and (subscription_bill_all.only_subscription is null or x.${s("id")} = subscription_bill_all.only_subscription)
    order by x.${s("nextInvoiceDate")}, x.${s("id")}
    for update skip locked
  loop
    v_count := 0;
    while v_count < ${maxCatchUp} loop
      select * into v_sub from ${subs} x where x.${s("id")} = v_sub.${s("id")};
      exit when v_sub.${s("status")} <> 'active' or v_sub.${s("nextInvoiceDate")} is null or v_sub.${s("nextInvoiceDate")} > subscription_bill_all.as_of;
      v_count := v_count + 1;
      select * into v_w from ${window("v_sub")};
      -- Scheduled changes that take effect by this period's first day.
      perform ${fn("subscription_apply_change")}(y.${c("id")}) from ${changes} y
        where y.${c("subscription")} = v_sub.${s("id")} and y.${c("status")} = 'scheduled' and y.${c("effectiveOn")} <= v_w.period_start
        order by y.${c("effectiveOn")}, y.${c("createdAt")};
      v_lines := ${fn("subscription_period_lines")}(v_sub.${s("id")}, v_w.period_start, v_w.period_end, v_w.nominal_days);
      select coalesce(sum(round((o.value ->> 'quantity')::numeric * (o.value ->> 'unitAmount')::bigint)), 0)::bigint into v_recurring
        from jsonb_array_elements(v_lines) o;
      select coalesce(jsonb_agg(jsonb_build_object('description', o.value ->> 'description', 'quantity', '1', 'unitAmount', o.value ->> 'amount') order by y.${c("createdAt")}, o.ord), '[]'::jsonb),
        coalesce(array_agg(distinct y.${c("id")}), '{}'::uuid[])
        into v_corrections, v_correction_ids
        from ${changes} y cross join lateral jsonb_array_elements(coalesce(y.${c("payload")} -> 'corrections', '[]'::jsonb)) with ordinality as o(value, ord)
        where y.${c("subscription")} = v_sub.${s("id")} and y.${c("kind")} = 'index_correction' and y.${c("status")} = 'applied' and y.${c("billedPeriod")} is null;
      ${hooks("before_subscription_bill", ["uuid", `v_sub.${s("id")}`])}
      insert into ${periods} (${d("tenant")}, ${d("subscription")}, ${d("periodNo")}, ${d("periodStart")}, ${d("periodEnd")}, ${d("nominalDays")}, ${d("recurringAmount")}, ${d("currency")}, ${d("invoicedOn")})
      values (v_sub.${s("tenant")}, v_sub.${s("id")}, v_sub.${s("periodNo")}, v_w.period_start, v_w.period_end, v_w.nominal_days, v_recurring, v_sub.${s("currency")}, least(v_w.invoice_on, subscription_bill_all.as_of))
      on conflict (${d("subscription")}, ${d("periodNo")}) do nothing
      returning ${d("id")} into v_inserted;
      if v_inserted is not null and jsonb_array_length(v_lines) + jsonb_array_length(v_corrections) > 0 then
        select * into v_inv from ${fn("subscription_invoice")}(v_sub.${s("id")}, v_lines || v_corrections,
          v_sub.${s("title")} || ' ' || v_w.period_start::text || ' to ' || (v_w.period_end - 1)::text, v_w.invoice_on, subscription_bill_all.do_issue);
        update ${periods} y set ${d("invoice")} = v_inv.invoice_id, ${d("amount")} = v_inv.total,
            ${d("chargeStatus")} = case when v_sub.${s("autopay")} and v_inv.total > 0 then 'pending' else 'none' end
          where y.${d("id")} = v_inserted
          returning * into v_period;
        update ${changes} y set ${c("billedPeriod")} = v_inserted where y.${c("id")} = any(v_correction_ids);
        ${k.log(
          "invoiced",
          "v_sub",
          `jsonb_build_object('periodId', v_inserted, 'invoiceId', v_inv.invoice_id, 'amount', v_inv.total::text)`,
          ctx.record({
            type: "subscription.invoiced",
            payload: `jsonb_build_object('organizationId', v_sub.${s("tenant")}, 'id', v_sub.${s("id")}, 'periodId', v_period.${d("id")}, 'periodStart', v_period.${d("periodStart")}, 'periodEnd', v_period.${d("periodEnd")}, 'invoiceId', v_period.${d("invoice")}, 'amount', v_period.${d("amount")}::text, 'currency', v_period.${d("currency")})`,
            subject: `'subscriptions/' || v_sub.${s("id")}::text`,
            tenant: `v_sub.${s("tenant")}`,
            audit: {
              category: "billing",
              targetType: "subscription",
              recordId: `v_sub.${s("id")}::text`,
              targetLabel: `v_sub.${s("title")}`,
              summary: "'invoiced a subscription period'",
            },
          }),
        )}
        v_billed := v_billed || jsonb_build_array(jsonb_build_object(${subscriptionId}, v_sub.${s("id")}, 'periodId', case when subscription_bill_all.preview then null else v_period.${d("id")} end,
          'periodStart', v_period.${d("periodStart")}, 'periodEnd', v_period.${d("periodEnd")}, 'invoiceId', case when subscription_bill_all.preview then null else v_period.${d("invoice")} end,
          'amount', v_period.${d("amount")}::text, 'currency', v_period.${d("currency")}, 'autopay', v_sub.${s("autopay")}));
        ${hooks("after_subscription_bill", ["uuid", "v_inserted"])}
      end if;
      update ${subs} x set ${s("periodNo")} = x.${s("periodNo")} + 1, ${s("resumeFrom")} = null where x.${s("id")} = v_sub.${s("id")};
      perform ${fn("subscription_refresh")}(v_sub.${s("id")});
    end loop;
  end loop;
  return jsonb_build_object('invoices', v_billed, 'skipped', v_skipped);
end;
$$;
revoke execute on function ${fn("subscription_bill_all")}(${idType}, date, uuid, boolean, boolean) from public, anon, authenticated;

-- Bills the subscriptions due on or before as_of (today by default) through
-- the invoices block. pro_forma runs the same steps and rolls them back, so it
-- shows what a run would invoice and creates nothing. Running a period again
-- finds it billed. only_subscription limits the run; issue says whether the
-- invoices are issued (the block option by default). Needs subscriptions.collect.
create or replace function ${fn("run_subscription_billing")}(tenant ${idType}, as_of date default null, pro_forma boolean default false, only_subscription uuid default null, issue boolean default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_as_of date := coalesce(run_subscription_billing.as_of, current_date);
  v_issue boolean := coalesce(run_subscription_billing.issue, ${issueDefault});
  v_result jsonb;
begin
  if not ${can("run_subscription_billing.tenant", collect)} then
    ${k.forbidden("not allowed to run subscription billing")}
  end if;
  if coalesce(run_subscription_billing.pro_forma, false) then
    begin
      v_result := ${fn("subscription_bill_all")}(run_subscription_billing.tenant, v_as_of, run_subscription_billing.only_subscription, v_issue, true);
      raise exception 'pro forma' using errcode = '${PRO_FORMA}';
    exception
      when sqlstate '${PRO_FORMA}' then
        null;
    end;
  else
    -- An agent may preview a run, never bill it.
    ${actorApprovalForbidden()}
    v_result := ${fn("subscription_bill_all")}(run_subscription_billing.tenant, v_as_of, run_subscription_billing.only_subscription, v_issue, false);
  end if;
  return jsonb_build_object('proForma', coalesce(run_subscription_billing.pro_forma, false), 'asOf', v_as_of) || v_result;
end;
$$;
${userGrant(`${fn("run_subscription_billing")}(${idType}, date, boolean, uuid, boolean)`)}

-- The charges a collect run takes: invoiced periods of subscriptions that pay
-- automatically, not in exception, with an open balance and no try waiting.
create or replace function ${fn("list_subscription_charges_due")}(tenant ${idType}, as_of timestamptz default null, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not ${can("list_subscription_charges_due.tenant", collect)} then
    ${k.forbidden("not allowed to run subscription billing")}
  end if;
  return (
    select coalesce(jsonb_agg(z.item order by z.invoiced_on, z.id), '[]'::jsonb) from (
      select y.${d("id")} as id, y.${d("invoicedOn")} as invoiced_on, jsonb_build_object('periodId', y.${d("id")}, ${subscriptionId}, x.${s("id")}, 'invoiceId', y.${d("invoice")},
        'amount', (i.${iv("total")} - i.${iv("paidTotal")} - i.${iv("creditedTotal")})::text, 'currency', y.${d("currency")}, 'attempt', y.${d("attempts")} + 1,
        'customerRef', x.${s("customerRef")}, 'paymentMethodRef', x.${s("paymentMethodRef")}, 'periodStart', y.${d("periodStart")}, 'periodEnd', y.${d("periodEnd")}, 'title', x.${s("title")}) as item
      from ${periods} y
      join ${subs} x on x.${s("id")} = y.${d("subscription")}
      join ${ivTable} i on i.${iv("id")} = y.${d("invoice")}
      where y.${d("tenant")} = list_subscription_charges_due.tenant and x.${s("autopay")} and not x.${s("inException")} and x.${s("status")} = 'active'
        and y.${d("chargeStatus")} in ('pending', 'retry')
        and (y.${d("nextAttemptAt")} is null or y.${d("nextAttemptAt")} <= coalesce(list_subscription_charges_due.as_of, now()))
        and ${invoices.is("invoices", "status", `i.${iv("status")}`, ["issued", "partially_paid"])} and i.${iv("total")} - i.${iv("paidTotal")} - i.${iv("creditedTotal")} > 0
      order by y.${d("invoicedOn")}, y.${d("id")}
      limit least(greatest(coalesce(list_subscription_charges_due.max_rows, 100), 1), 1000)
    ) z
  );
end;
$$;
${userGrant(`${fn("list_subscription_charges_due")}(${idType}, timestamptz, integer)`)}

-- Records what a charge came to. outcome: { status: succeeded | failed |
-- reversed, paymentId, amount, failure: { reason, retryable, message },
-- nextAttemptAt }. A success pays the invoice; a failure keeps the next try
-- (or, with none left, flags the subscription in exception so the run skips it,
-- for staff to clear); a reversal takes a payment back. Recording the same
-- success twice changes nothing.
create or replace function ${fn("record_subscription_charge")}(period_id uuid, outcome jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_outcome jsonb := coalesce(record_subscription_charge.outcome, '{}'::jsonb);
  v_status text := v_outcome ->> 'status';
  v_period ${periods}%rowtype;
  v_row ${subs}%rowtype;
  v_open bigint;
  v_next timestamptz := nullif(v_outcome ->> 'nextAttemptAt', '')::timestamptz;
  v_reason text := coalesce(v_outcome -> 'failure' ->> 'reason', v_outcome ->> 'reason', 'other');
  v_payment uuid;
begin
  ${loadRecordUnguarded(`select * into v_period from ${periods} y where y.${d("id")} = record_subscription_charge.period_id for update;`, periodMissing, "guard in function")}
  select * into v_row from ${subs} x where x.${s("id")} = v_period.${d("subscription")} for update;
  ${recordGuard({
    scope: ctx.scope,
    tenant: `v_row.${s("tenant")}`,
    read,
    write: collect,
    missing: periodMissing,
    forbidden: k.forbidden("not allowed to record subscription charges"),
    service: SERVICE_CALLER,
  })}
  if v_status is null or v_status not in ('succeeded', 'failed', 'reversed') or v_period.${d("invoice")} is null then
    ${k.invalid("SUBSCRIPTION_CHARGE_INVALID", "a charge came to succeeded, failed or reversed, on a period with an invoice")}
  end if;
  if v_status = 'succeeded' then
    if v_period.${d("chargeStatus")} = 'succeeded' then
      return ${periodRow("v_period")};
    end if;
    ${hooks("before_subscription_charge", ["uuid", `v_period.${d("id")}`])}
    select i.${iv("total")} - i.${iv("paidTotal")} - i.${iv("creditedTotal")} into v_open from ${ivTable} i where i.${iv("id")} = v_period.${d("invoice")};
    if coalesce(v_open, 0) > 0 then
      perform ${invoices.fn("record_invoice_payment")}(v_period.${d("invoice")}, coalesce((v_outcome ->> 'amount')::bigint, v_open), v_period.${d("currency")}::text,
        now(), 'saved_method', nullif(v_outcome ->> 'paymentId', ''), null, null, null);
    end if;
    update ${periods} y set ${d("chargeStatus")} = 'succeeded', ${d("attempts")} = y.${d("attempts")} + 1, ${d("nextAttemptAt")} = null, ${d("failureReason")} = null,
        ${d("paymentRef")} = nullif(v_outcome ->> 'paymentId', ''), ${d("paidAt")} = now()
      where y.${d("id")} = v_period.${d("id")}
      returning * into v_period;
    if v_row.${s("inException")} and not exists (
      select 1 from ${periods} y where y.${d("subscription")} = v_row.${s("id")} and y.${d("chargeStatus")} in ('failed', 'retry', 'reversed')
    ) then
      update ${subs} x set ${s("inException")} = false, ${s("exceptionReason")} = null, ${s("exceptionSince")} = null, ${s("updatedAt")} = now()
        where x.${s("id")} = v_row.${s("id")}
        returning * into v_row;
    end if;
    ${k.log("charged", "v_row", `jsonb_build_object('periodId', v_period.${d("id")}, 'amount', v_period.${d("amount")}::text)`, chargeRecord("subscription.charged", "v_row", "v_period", "null::text", "null::text", `v_period.${d("attempts")}`))}
    ${hooks("after_subscription_charge", ["uuid", `v_period.${d("id")}`])}
  elsif v_status = 'failed' then
    if v_period.${d("chargeStatus")} = 'succeeded' then
      ${k.statusInvalid("the charge already succeeded")}
    end if;
    update ${periods} y set ${d("chargeStatus")} = case when v_next is null then 'failed' else 'retry' end, ${d("attempts")} = y.${d("attempts")} + 1,
        ${d("nextAttemptAt")} = v_next, ${d("failureReason")} = v_reason
      where y.${d("id")} = v_period.${d("id")}
      returning * into v_period;
    if v_next is null then
      update ${subs} x set ${s("inException")} = true, ${s("exceptionReason")} = v_reason, ${s("exceptionSince")} = coalesce(x.${s("exceptionSince")}, now()), ${s("updatedAt")} = now()
        where x.${s("id")} = v_row.${s("id")}
        returning * into v_row;
    end if;
    ${k.log("charge_failed", "v_row", `jsonb_strip_nulls(jsonb_build_object('periodId', v_period.${d("id")}, 'reason', v_reason, 'attempt', v_period.${d("attempts")}, 'nextAttemptAt', v_next))`, chargeRecord("subscription.charge_failed", "v_row", "v_period", "v_reason", "v_next::text", `v_period.${d("attempts")}`))}
    ${hooks("after_subscription_charge_failed", ["uuid", `v_period.${d("id")}`], ["integer", `v_period.${d("attempts")}`])}
  else
    select (y.value ->> 'id')::uuid into v_payment
      from jsonb_array_elements(${invoices.fn("list_invoice_payments")}(v_period.${d("invoice")}) -> 'payments') y(value)
      where y.value ->> 'reference' = v_period.${d("paymentRef")} limit 1;
    if v_payment is not null then
      perform ${invoices.fn("reverse_invoice_payment")}(v_payment, v_reason, null);
    end if;
    update ${periods} y set ${d("chargeStatus")} = 'reversed', ${d("failureReason")} = v_reason, ${d("paidAt")} = null
      where y.${d("id")} = v_period.${d("id")}
      returning * into v_period;
    update ${subs} x set ${s("inException")} = true, ${s("exceptionReason")} = v_reason, ${s("exceptionSince")} = coalesce(x.${s("exceptionSince")}, now()), ${s("updatedAt")} = now()
      where x.${s("id")} = v_row.${s("id")}
      returning * into v_row;
    ${k.log("charge_failed", "v_row", `jsonb_build_object('periodId', v_period.${d("id")}, 'reason', v_reason, 'reversed', true)`, chargeRecord("subscription.charge_failed", "v_row", "v_period", "v_reason", "null::text", `v_period.${d("attempts")}`))}
    ${hooks("after_subscription_charge_failed", ["uuid", `v_period.${d("id")}`], ["integer", `v_period.${d("attempts")}`])}
  end if;
  return ${periodRow("v_period")};
exception
  when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
    ${k.invalid("SUBSCRIPTION_CHARGE_INVALID", "a charge outcome carries valid amounts and timestamps")}
end;
$$;
${userGrant(`${fn("record_subscription_charge")}(uuid, jsonb)`)}

-- Closes the subscriptions whose plan sets close_after_days and that have an
-- invoice unpaid for that many days (plus the plan's grace days) past its due
-- date. Returns the closed subscription ids.
create or replace function ${fn("close_overdue_subscriptions")}(tenant ${idType}, as_of date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${subs}%rowtype;
  v_closed jsonb := '[]'::jsonb;
  v_as_of date := coalesce(close_overdue_subscriptions.as_of, current_date);
begin
  if not ${can("close_overdue_subscriptions.tenant", collect)} then
    ${k.forbidden("not allowed to run subscription billing")}
  end if;
  for v_row in
    select x.* from ${subs} x
    join ${plans} pl on pl.${p("id")} = x.${s("plan")}
    where x.${s("tenant")} = close_overdue_subscriptions.tenant and x.${s("status")} in ('active', 'paused') and pl.${p("closeAfterDays")} is not null
      and exists (
        select 1 from ${periods} y join ${ivTable} i on i.${iv("id")} = y.${d("invoice")}
        where y.${d("subscription")} = x.${s("id")} and ${invoices.is("invoices", "status", `i.${iv("status")}`, ["issued", "partially_paid"])}
          and i.${iv("dueOn")} + pl.${p("graceDays")} + pl.${p("closeAfterDays")} < v_as_of)
    order by x.${s("id")}
    for update of x
  loop
    ${hooks("before_subscription_close", ["uuid", `v_row.${s("id")}`])}
    ${closeRow("v_row", "'unpaid'")}
    ${hooks("after_subscription_close", ["uuid", `v_row.${s("id")}`])}
    v_closed := v_closed || to_jsonb(v_row.${s("id")});
  end loop;
  return v_closed;
end;
$$;
${userGrant(`${fn("close_overdue_subscriptions")}(${idType}, date)`)}

-- The next periods a subscription would bill from its lines and dates as they
-- stand: the schedule a renewal regenerates. Scheduled changes are not applied.
create or replace function ${fn("preview_subscription_schedule")}(subscription_id uuid, periods integer default 6)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${subs}%rowtype;
  v_w record;
  v_out jsonb := '[]'::jsonb;
  v_lines jsonb;
  v_guard integer := 0;
  v_amount bigint;
begin
  select * into v_row from ${subs} x where x.${s("id")} = preview_subscription_schedule.subscription_id;
  if not found or not ${can(`v_row.${s("tenant")}`, read)} then
    ${k.notFound}
  end if;
  if v_row.${s("status")} = 'closed' then
    return v_out;
  end if;
  while jsonb_array_length(v_out) < least(greatest(coalesce(preview_subscription_schedule.periods, 6), 1), 120) and v_guard < 2000 loop
    v_guard := v_guard + 1;
    select * into v_w from ${window("v_row")};
    exit when v_row.${s("endDate")} is not null and (v_w.nominal_start > v_row.${s("endDate")} or v_w.period_start > v_row.${s("endDate")});
    if v_w.period_end > v_w.period_start then
      v_lines := ${fn("subscription_period_lines")}(v_row.${s("id")}, v_w.period_start, v_w.period_end, v_w.nominal_days);
      select coalesce(sum(round((o.value ->> 'quantity')::numeric * (o.value ->> 'unitAmount')::bigint)), 0)::bigint into v_amount from jsonb_array_elements(v_lines) o;
      v_out := v_out || jsonb_build_array(jsonb_build_object('periodNo', v_row.${s("periodNo")}, 'periodStart', v_w.period_start, 'periodEnd', v_w.period_end,
        'invoiceOn', v_w.invoice_on, 'amount', v_amount::text, 'currency', v_row.${s("currency")}));
    end if;
    v_row.${s("periodNo")} := v_row.${s("periodNo")} + 1;
    v_row.${s("resumeFrom")} := null;
  end loop;
  return v_out;
end;
$$;
${userGrant(`${fn("preview_subscription_schedule")}(uuid, integer)`)}

-- MRR and ARR per currency (each line's price normalized to a month), the
-- subscriptions by status, and over the 30 days to as_of the new and churned
-- ones and the retention of those that started before the window.
create or replace function ${fn("subscription_metrics")}(tenant ${idType}, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_as_of date := coalesce(subscription_metrics.as_of, current_date);
  v_opening integer;
  v_churned integer;
begin
  if not ${can("subscription_metrics.tenant", read)} then
    ${k.forbidden("not allowed to read subscriptions")}
  end if;
  select count(*) filter (where x.${s("startDate")} <= v_as_of - 30 and x.${s("status")} <> 'draft' and (x.${s("closedAt")} is null or x.${s("closedAt")}::date > v_as_of - 30)),
    count(*) filter (where x.${s("startDate")} <= v_as_of - 30 and x.${s("status")} <> 'draft' and x.${s("closedAt")}::date > v_as_of - 30 and x.${s("closedAt")}::date <= v_as_of)
    into v_opening, v_churned
    from ${subs} x where x.${s("tenant")} = subscription_metrics.tenant;
  return jsonb_build_object(
    'asOf', v_as_of,
    'currencies', coalesce((
      select jsonb_agg(jsonb_build_object('currency', z.currency, 'mrr', round(z.mrr)::bigint::text, 'arr', round(z.mrr * 12)::bigint::text, 'subscriptions', z.n) order by z.currency)
      from (
        select m.currency, sum(m.monthly) as mrr, count(*) as n from (
          select x.${s("id")}, x.${s("currency")} as currency,
            sum(round(y.${l("quantity")} * y.${l("unitPrice")})) * case x.${s("intervalUnit")} when 'week' then 52.0 / 12 when 'year' then 1.0 / 12 else 1 end / x.${s("intervalCount")} as monthly
          from ${subs} x join ${lines} y on y.${l("subscription")} = x.${s("id")}
          where x.${s("tenant")} = subscription_metrics.tenant and x.${s("status")} = 'active'
            and y.${l("startsOn")} <= v_as_of and (y.${l("endsOn")} is null or y.${l("endsOn")} >= v_as_of)
          group by x.${s("id")}, x.${s("currency")}, x.${s("intervalUnit")}, x.${s("intervalCount")}
        ) m group by m.currency
      ) z), '[]'::jsonb),
    'active', (select count(*) from ${subs} x where x.${s("tenant")} = subscription_metrics.tenant and x.${s("status")} = 'active'),
    'paused', (select count(*) from ${subs} x where x.${s("tenant")} = subscription_metrics.tenant and x.${s("status")} = 'paused'),
    'inException', (select count(*) from ${subs} x where x.${s("tenant")} = subscription_metrics.tenant and x.${s("inException")} and x.${s("status")} <> 'closed'),
    'new', (select count(*) from ${subs} x where x.${s("tenant")} = subscription_metrics.tenant and x.${s("status")} <> 'draft' and x.${s("startDate")} > v_as_of - 30 and x.${s("startDate")} <= v_as_of),
    'churned', (select count(*) from ${subs} x where x.${s("tenant")} = subscription_metrics.tenant and x.${s("closedAt")}::date > v_as_of - 30 and x.${s("closedAt")}::date <= v_as_of),
    'opening', v_opening,
    'retention', case when v_opening > 0 then round((v_opening - v_churned)::numeric / v_opening, 4) end
  );
end;
$$;
${userGrant(`${fn("subscription_metrics")}(${idType}, date)`)}
`;
}
