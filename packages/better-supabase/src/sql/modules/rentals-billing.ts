import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import {
  actorApprovalForbidden,
  fail,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
} from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";
import { BILLING_INTERVALS, rentalTimeZone } from "./rentals-units.ts";

/** The SQLSTATE a pro forma run raises to roll its work back. */
const PRO_FORMA = "BS204";

/** How many periods one rental bills in one call, at most. */
const MAX_PERIODS = 1000;

/**
 * PL/pgSQL that refuses a billing interval (a text expression) the module can't
 * bill: a rate or rental billed every period drafts invoices, so it needs the
 * invoices block.
 */
export function billingIntervalCheck(
  ctx: BlockSqlContext,
): (value: string) => string {
  const values = BILLING_INTERVALS.map((value) => `'${value}'`).join(", ");

  return (value) =>
    ctx.installed("invoices")
      ? `if ${value} is not null and ${value} not in (${values}) then
    ${fail("RENTAL_TERMS_INVALID", "billingInterval is on_close, day, week or month", "22023")}
  end if;`
      : `if ${value} is not null and ${value} <> 'on_close' then
    ${fail("RENTAL_BILLING_UNSUPPORTED", "billing every period needs the invoices block", "22023")}
  end if;`;
}

/**
 * The periodic billing of the rentals module: the period arithmetic, the bill
 * of one rental through the invoices block, the run per organization and the
 * job across organizations. Without the invoices block only the reads render,
 * and the run returns no invoices.
 */
export function rentalsBilling(ctx: BlockSqlContext): string {
  const rentals = ctx.table("rentals");
  const lines = ctx.table("lines");
  const periods = ctx.table("periods");
  const r = (column: string): string => ctx.col("rentals", column);
  const n = (column: string): string => ctx.col("lines", column);
  const d = (column: string): string => ctx.col("periods", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const zone = sqlString(rentalTimeZone(ctx));
  const ops = moduleOperations("rentals");
  const read = ctx.permission("read", ops.read);
  const manage = ctx.permission("manage", ops.manage);
  const e = (name: string): string => ctx.resolved.entityNaming.rename(name);
  const rentalKey = sqlString(e("rentalId"));

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const forbidden = (message: string): string =>
    fail("RENTALS_FORBIDDEN", message);

  const periodJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${d("id")}, 'organizationId', ${row}.${d("tenant")}, 'rentalId', ${row}.${d("rental")},
      'periodStart', ${row}.${d("periodStart")}, 'periodEnd', ${row}.${d("periodEnd")}, 'days', ${row}.${d("days")}, 'nominalDays', ${row}.${d("nominalDays")},
      'amount', ${row}.${d("amount")}::text, 'currency', ${row}.${d("currency")}, 'invoiceId', ${row}.${d("invoice")},
      'createdBy', ${row}.${d("createdBy")}, 'createdAt', ${row}.${d("createdAt")})`;

  const getRental = `
  select * into v_row from ${rentals} x where x.${r("id")} = list_rental_periods.rental_id;
  if not found or not ${can(`v_row.${r("tenant")}`, read)} then
    ${fail("RENTAL_NOT_FOUND", "no such rental you can read", "P0002")}
  end if;`;

  const reads = `
-- The periods a rental billed every day, week or month has invoiced, oldest
-- first.
create or replace function ${fn("list_rental_periods")}(rental_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${rentals}%rowtype;
begin${getRental}
  return (
    select coalesce(jsonb_agg(${periodJson("p")} order by p.${d("periodStart")}), '[]'::jsonb)
    from ${periods} p where p.${d("rental")} = v_row.${r("id")}
  );
end;
$$;
${userGrant(`${fn("list_rental_periods")}(uuid)`)}
`;

  if (!ctx.installed("invoices")) {
    return `${reads}
-- Without the invoices block no rental bills every period, so a run invoices
-- nothing.
create or replace function ${fn("run_rental_billing")}(tenant ${idType}, as_of date default null, pro_forma boolean default false, only_rental uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${can("run_rental_billing.tenant", manage)} then
    ${forbidden("not allowed to manage rentals")}
  end if;
  return jsonb_build_object('proForma', coalesce(run_rental_billing.pro_forma, false),
    'asOf', coalesce(run_rental_billing.as_of, current_date), 'invoices', '[]'::jsonb);
end;
$$;
${userGrant(`${fn("run_rental_billing")}(${idType}, date, boolean, uuid)`)}
`;
  }

  const invoices = ctx.of("invoices");
  const contactType = sqlString(invoices.text("contact", "person"));

  // The price of the days a rental held the asset in one period, from its
  // rate's unit and price: a whole period at a rate of the same unit costs
  // the price, and part of one the share of its days. Day and night rates
  // charge the days, hour rates 24 hours a day, week rates a seventh a day and
  // month rates billed by the day or week 12/365 a day.
  const periodPrice = (
    row: string,
    days: string,
    nominal: string,
  ): string => `round(case
      when ${row}.${r("unit")} = ${row}.${r("billingInterval")} then ${row}.${r("unitPrice")}::numeric * ${days} / ${nominal}
      when ${row}.${r("unit")} in ('day', 'night') then ${row}.${r("unitPrice")}::numeric * ${days}
      when ${row}.${r("unit")} = 'hour' then ${row}.${r("unitPrice")}::numeric * ${days} * 24
      when ${row}.${r("unit")} = 'week' then ${row}.${r("unitPrice")}::numeric * ${days} / 7
      else ${row}.${r("unitPrice")}::numeric * ${days} * 12 / 365 end)::bigint`;

  const localDay = (at: string): string => `(${at} at time zone ${zone})::date`;

  return `${reads}
-- The billing periods of a rental from a_from to a_to that end by a_until: the
-- periods count from a_anchor in whole days, weeks (7 days) or calendar months
-- of the block's time zone, and the first and last are cut to the rental. days
-- is the started days the rental held the asset in the period, nominal_days
-- the period's own days.
create or replace function ${fn("rental_billing_periods")}(a_anchor date, a_unit text, a_from timestamptz, a_to timestamptz, a_until timestamptz)
returns table (period_start timestamptz, period_end timestamptz, days integer, nominal_days integer)
language plpgsql
stable
set search_path = ''
as $$
declare
  v_day date := ${localDay("a_from")};
  v_n integer;
  v_ns date;
  v_ne date;
  v_ps timestamptz;
  v_pe timestamptz;
  v_count integer := 0;
begin
  v_n := case a_unit
    when 'day' then v_day - a_anchor
    when 'week' then floor((v_day - a_anchor) / 7.0)::integer
    else (extract(year from age(v_day, a_anchor)) * 12 + extract(month from age(v_day, a_anchor)))::integer end;
  v_n := greatest(v_n, 0);
  loop
    v_ns := case a_unit when 'day' then a_anchor + v_n when 'week' then a_anchor + 7 * v_n
      else (a_anchor + make_interval(months => v_n))::date end;
    v_ne := case a_unit when 'day' then a_anchor + v_n + 1 when 'week' then a_anchor + 7 * (v_n + 1)
      else (a_anchor + make_interval(months => v_n + 1))::date end;
    v_ps := greatest((v_ns::timestamp at time zone ${zone}), a_from);
    v_pe := least((v_ne::timestamp at time zone ${zone}), a_to);
    exit when v_ps >= a_to or v_pe > a_until or v_count >= ${MAX_PERIODS};
    if v_pe > v_ps then
      period_start := v_ps;
      period_end := v_pe;
      days := ceil(extract(epoch from ((v_pe at time zone ${zone}) - (v_ps at time zone ${zone}))) / 86400.0)::integer;
      nominal_days := v_ne - v_ns;
      v_count := v_count + 1;
      return next;
    end if;
    v_n := v_n + 1;
  end loop;
end;
$$;
revoke execute on function ${fn("rental_billing_periods")}(date, text, timestamptz, timestamptz, timestamptz) from public, anon, authenticated;

-- Bills one rental billed every period: each period that ends by a_until and
-- after billed_until, and the charges added since its last invoice, on one
-- draft invoice of the invoices block for the renter. A period's price is the
-- share of its days, capped so the periods never bill more than the base
-- charge; the period that ends with the rental bills what the base charge has
-- left. a_final also bills the charges when no period is due, for
-- close_rental. Returns null when there was nothing to bill.
create or replace function ${fn("rental_bill")}(rental_id uuid, a_until timestamptz, a_final boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${rentals}%rowtype;
  v_p record;
  v_base bigint;
  v_billed bigint;
  v_amount bigint;
  v_lines jsonb := '[]'::jsonb;
  v_extras jsonb;
  v_extra_ids uuid[];
  v_ids uuid[] := '{}'::uuid[];
  v_inserted uuid;
  v_first timestamptz;
  v_last timestamptz;
  v_invoice jsonb;
  v_invoice_id uuid;
  v_total bigint;
begin
  select * into v_row from ${rentals} x where x.${r("id")} = rental_bill.rental_id for update;
  if not found or v_row.${r("kind")} <> 'rental' or v_row.${r("billingInterval")} = 'on_close' then
    return null;
  end if;
  ${ctx.hook("before_rental_bill", [["uuid", `v_row.${r("id")}`]])}
  select coalesce(sum(y.${n("amount")}), 0) into v_base from ${lines} y
    where y.${n("rental")} = v_row.${r("id")} and y.${n("kind")} = 'base';
  select coalesce(sum(p.${d("amount")}), 0) into v_billed from ${periods} p where p.${d("rental")} = v_row.${r("id")};
  for v_p in
    select * from ${fn("rental_billing_periods")}(coalesce(v_row.${r("billingAnchor")}, ${localDay(`v_row.${r("startsAt")}`)}), v_row.${r("billingInterval")},
      coalesce(v_row.${r("billedThrough")}, v_row.${r("startsAt")}), v_row.${r("endsAt")}, rental_bill.a_until)
  loop
    v_amount := greatest(0, case when v_p.period_end >= v_row.${r("endsAt")} then v_base - v_billed
      else least(${periodPrice("v_row", "v_p.days", "v_p.nominal_days")}, v_base - v_billed) end);
    insert into ${periods} (${d("tenant")}, ${d("rental")}, ${d("periodStart")}, ${d("periodEnd")}, ${d("days")}, ${d("nominalDays")}, ${d("amount")}, ${d("currency")}, ${d("createdBy")})
    values (v_row.${r("tenant")}, v_row.${r("id")}, v_p.period_start, v_p.period_end, v_p.days, v_p.nominal_days, v_amount, v_row.${r("currency")}, auth.uid())
    on conflict (${d("rental")}, ${d("periodStart")}) do nothing
    returning ${d("id")} into v_inserted;
    continue when v_inserted is null;
    v_billed := v_billed + v_amount;
    v_ids := v_ids || v_inserted;
    v_first := coalesce(v_first, v_p.period_start);
    v_last := v_p.period_end;
    if v_amount > 0 then
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'description', v_row.${r("title")} || ' ' || ${localDay("v_p.period_start")}::text || ' to ' || ((v_p.period_end at time zone ${zone}) - interval '1 second')::date::text
          || case when v_p.days < v_p.nominal_days then ' (' || v_p.days || ' of ' || v_p.nominal_days || ' days)' else '' end,
        'quantity', '1', 'unitAmount', v_amount::text));
    end if;
  end loop;
  if v_last is not null or coalesce(rental_bill.a_final, false) then
    select jsonb_agg(jsonb_build_object('description', y.${n("description")}, 'quantity', y.${n("quantity")}::text, 'unitAmount', y.${n("unitPrice")}::text)
        order by y.${n("createdAt")}, y.${n("id")}),
      array_agg(y.${n("id")})
      into v_extras, v_extra_ids
      from ${lines} y
      where y.${n("rental")} = v_row.${r("id")} and y.${n("kind")} <> 'base' and y.${n("transaction")} is null and y.${n("invoice")} is null;
    v_lines := v_lines || coalesce(v_extras, '[]'::jsonb);
  end if;
  if jsonb_array_length(v_lines) > 0 then
    v_invoice := ${invoices.fn("create_invoice")}(v_row.${r("tenant")},
      jsonb_build_object('title', left(v_row.${r("title")}, 180) || ' ' || coalesce(${localDay("v_first")}::text || ' to ' || ((v_last at time zone ${zone}) - interval '1 second')::date::text, 'charges'),
        'currency', v_row.${r("currency")},
        case when v_row.${r("partyType")} = ${contactType} then 'contact' else 'company' end,
        jsonb_build_object('type', v_row.${r("partyType")}, 'id', v_row.${r("partyId")})),
      v_lines);
    v_invoice_id := (v_invoice ->> 'id')::uuid;
    update ${periods} p set ${d("invoice")} = v_invoice_id where p.${d("id")} = any(v_ids) and p.${d("amount")} > 0;
    update ${lines} y set ${n("invoice")} = v_invoice_id where y.${n("id")} = any(coalesce(v_extra_ids, '{}'::uuid[]));
  end if;
  if v_last is not null then
    update ${rentals} x set ${r("billedThrough")} = v_last, ${r("updatedAt")} = now()
      where x.${r("id")} = v_row.${r("id")}
      returning * into v_row;
  end if;
  if v_last is null and v_invoice_id is null then
    return null;
  end if;
  select coalesce(sum(round((o.value ->> 'quantity')::numeric * (o.value ->> 'unitAmount')::bigint)), 0)::bigint into v_total
    from jsonb_array_elements(v_lines) o;
  if v_invoice_id is not null then
    ${ctx.record({
      type: "rental.invoiced",
      payload: `jsonb_build_object('organizationId', v_row.${r("tenant")}, 'id', v_row.${r("id")}, 'invoiceId', v_invoice_id, 'periodStart', v_first, 'periodEnd', v_last, 'billedThrough', v_row.${r("billedThrough")}, 'amount', v_total::text, 'currency', v_row.${r("currency")})`,
      subject: `'rentals/' || v_row.${r("id")}::text`,
      tenant: `v_row.${r("tenant")}`,
      audit: {
        category: "billing",
        targetType: "rental",
        recordId: `v_row.${r("id")}::text`,
        targetLabel: `v_row.${r("title")}`,
        summary: "'invoiced a rental'",
      },
    })}
  end if;
  ${ctx.hook("after_rental_bill", [
    ["uuid", `v_row.${r("id")}`],
    ["uuid", "v_invoice_id"],
  ])}
  return jsonb_build_object(${rentalKey}, v_row.${r("id")}, 'invoiceId', v_invoice_id, 'amount', v_total::text, 'currency', v_row.${r("currency")},
    'billedThrough', v_row.${r("billedThrough")},
    'periods', (select coalesce(jsonb_agg(jsonb_build_object('periodStart', p.${d("periodStart")}, 'periodEnd', p.${d("periodEnd")}, 'days', p.${d("days")},
        'nominalDays', p.${d("nominalDays")}, 'amount', p.${d("amount")}::text) order by p.${d("periodStart")}), '[]'::jsonb)
      from ${periods} p where p.${d("id")} = any(v_ids)));
end;
$$;
revoke execute on function ${fn("rental_bill")}(uuid, timestamptz, boolean) from public, anon, authenticated;

-- Bills every rental on the road or returned whose next period ends by the
-- start of as_of in the block's time zone, in one organization or (tenant
-- null) in all of them. Returns the bills, one per rental that billed.
create or replace function ${fn("rental_bill_due")}(tenant ${idType}, as_of date, only_rental uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_until timestamptz := (rental_bill_due.as_of::timestamp at time zone ${zone});
  v_id uuid;
  v_bill jsonb;
  v_out jsonb := '[]'::jsonb;
begin
  for v_id in
    select x.${r("id")} from ${rentals} x
    where (rental_bill_due.tenant is null or x.${r("tenant")} = rental_bill_due.tenant)
      and x.${r("billingInterval")} <> 'on_close' and x.${r("status")} in ('checked_out', 'returned')
      and coalesce(x.${r("billedThrough")}, x.${r("startsAt")}) < least(x.${r("endsAt")}, v_until)
      and (rental_bill_due.only_rental is null or x.${r("id")} = rental_bill_due.only_rental)
    order by x.${r("tenant")}, x.${r("id")}
  loop
    v_bill := ${fn("rental_bill")}(v_id, v_until, false);
    if v_bill is not null then
      v_out := v_out || jsonb_build_array(v_bill);
    end if;
  end loop;
  return v_out;
end;
$$;
revoke execute on function ${fn("rental_bill_due")}(${idType}, date, uuid) from public, anon, authenticated;

-- Bills the organization's rentals billed every day, week or month: each one on
-- the road or returned gets a draft invoice for the periods that ended by the
-- start of as_of (today by default) and the charges added since its last
-- invoice. A period bills once, so a second run finds nothing. pro_forma runs
-- the same steps and rolls them back, so it shows what a run would invoice.
-- only_rental limits the run to one rental. Needs rentals.manage and the
-- invoices block's permission to create an invoice.
create or replace function ${fn("run_rental_billing")}(tenant ${idType}, as_of date default null, pro_forma boolean default false, only_rental uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_as_of date := coalesce(run_rental_billing.as_of, current_date);
  v_result jsonb;
begin
  if not ${can("run_rental_billing.tenant", manage)} then
    ${forbidden("not allowed to manage rentals")}
  end if;
  if coalesce(run_rental_billing.pro_forma, false) then
    begin
      v_result := ${fn("rental_bill_due")}(run_rental_billing.tenant, v_as_of, run_rental_billing.only_rental);
      raise exception 'pro forma' using errcode = '${PRO_FORMA}';
    exception
      when sqlstate '${PRO_FORMA}' then
        null;
    end;
    select coalesce(jsonb_agg(b.value || jsonb_build_object('invoiceId', null) order by b.ordinality), '[]'::jsonb) into v_result
      from jsonb_array_elements(v_result) with ordinality b;
  else
    -- An agent may preview a run, never bill it.
    ${actorApprovalForbidden()}
    v_result := ${fn("rental_bill_due")}(run_rental_billing.tenant, v_as_of, run_rental_billing.only_rental);
  end if;
  return jsonb_build_object('proForma', coalesce(run_rental_billing.pro_forma, false), 'asOf', v_as_of, 'invoices', v_result);
end;
$$;
${userGrant(`${fn("run_rental_billing")}(${idType}, date, boolean, uuid)`)}

-- The billing job: runs rental_bill_due for every organization as of today.
-- The housekeeping dispatcher calls it every hour; without housekeeping,
-- schedule it with pg_cron:
--   select cron.schedule('bill-due-rentals', '15 * * * *', 'select ${fn("bill_due_rentals")}()');
create or replace function ${fn("bill_due_rentals")}()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_bills jsonb;
begin
  v_bills := ${fn("rental_bill_due")}(null, current_date, null);
  return jsonb_build_object('rentals', jsonb_array_length(v_bills));
end;
$$;
${serviceGrant(`${fn("bill_due_rentals")}()`)}
`;
}
