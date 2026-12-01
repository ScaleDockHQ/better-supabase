import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { SERVICE_CALLER, fail } from "../shared.ts";

export interface PlanLookup {
  readonly table: string;
  readonly key: string;
  readonly price: string;
}

/**
 * A Stripe Sync Engine row as one Stripe object. 1.x stores the object in
 * `_raw_data` and derives a column per field from it, so the columns hold only
 * the fields of the Stripe API version the tables were made for; 0.48 has no
 * `_raw_data`. The columns win, since they normalize expandable references to
 * ids. `quoted` doubles the quotes for use inside a SQL string literal.
 */
export const stripeRow = (alias: string, quoted = false): string => {
  const row = `(coalesce(to_jsonb(${alias}.*) -> '_raw_data', '{}'::jsonb) || (to_jsonb(${alias}.*) - '_raw_data'))`;

  return quoted ? row.replaceAll("'", "''") : row;
};

/** A Stripe price id from a subscription item row, stored as an id or object. */
export const itemPrice = (row: string): string =>
  `coalesce(${row} -> 'price' ->> 'id', ${row} ->> 'price')`;

/**
 * Whether a subscription item row is current: the Sync Engine marks an item
 * removed from its subscription `deleted` instead of deleting the row.
 */
export const liveItem = (row: string): string =>
  `not coalesce((${row} ->> 'deleted')::boolean, false)`;

const instant = (value: string): string =>
  `(case jsonb_typeof(${value}) when 'number' then to_timestamp((${value})::text::double precision) when 'string' then (${value} #>> '{}')::timestamptz end)`;

export function platformLists(
  ctx: BlockSqlContext,
  viewAll: string,
  plans: PlanLookup | undefined,
): string {
  const id = ctx.idType;
  const t = ctx.table("customers");
  const c = (logical: string): string => ctx.col("customers", logical);
  const fn = (name: string): string => ctx.fn(name);

  const plan = plans
    ? `(select p.${sqlIdent(plans.key)}::text from ${plans.table} p where p.${sqlIdent(plans.price)}::text = r.price limit 1)`
    : "null::text";

  const customers = `case when to_regclass('stripe.customers') is null
    then 'left join lateral (select null::jsonb as customer_row) cu on true'
    else 'left join lateral (select ${stripeRow("k", true)} as customer_row from stripe.customers k where k.id = b.${c("customer").replaceAll("'", "''")}::text) cu on true' end`;

  const guard = `if not (${SERVICE_CALLER} or ${viewAll}) then
    ${fail("BILLING_FORBIDDEN", "Not allowed to read every tenant's billing")}
  end if;`;

  return `
drop function if exists ${fn("billing_platform_subscriptions")}();
create or replace function ${fn("billing_platform_subscriptions")}()
returns table (
  tenant ${id},
  customer text,
  customer_email text,
  customer_name text,
  subscription text,
  status text,
  price text,
  price_metadata jsonb,
  plan text,
  quantity bigint,
  amount bigint,
  currency text,
  recurring_interval text,
  current_period_start timestamptz,
  current_period_end timestamptz,
  cancel_at_period_end boolean,
  created timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  items text := case when to_regclass('stripe.subscription_items') is null
    then 'left join lateral (select null::jsonb as item) it on true'
    else 'left join lateral (select r.item from stripe.subscription_items i cross join lateral (select ${stripeRow("i", true)} as item) r where i.subscription = s.id and ${liveItem("r.item").replaceAll("'", "''")} order by i.created nulls last limit 1) it on true' end;
  prices text := case when to_regclass('stripe.prices') is null
    then 'left join lateral (select null::jsonb as price_row) pr on true'
    else 'left join lateral (select ${stripeRow("p", true)} as price_row from stripe.prices p where p.id = ${itemPrice("it.item").replaceAll("'", "''")}) pr on true' end;
  customers text := ${customers};
begin
  ${guard}
  if to_regclass('stripe.subscriptions') is null then
    return;
  end if;
  return query execute format($q$
    select r.tenant, r.customer, r.customer_email, r.customer_name, r.subscription, r.status, r.price,
      r.price_metadata, ${plan}, r.quantity,
      r.unit_amount * coalesce(r.quantity, 1), r.currency, r.recurring_interval, r.current_period_start,
      r.current_period_end, r.cancel_at_period_end, r.created
    from (
      select distinct on (b.${c("tenant")}) b.${c("tenant")} as tenant, b.${c("customer")}::text as customer,
        cu.customer_row ->> 'email' as customer_email, cu.customer_row ->> 'name' as customer_name,
        s.id::text as subscription, x.row ->> 'status' as status,
        ${itemPrice("it.item")} as price,
        coalesce(pr.price_row -> 'metadata', it.item -> 'price' -> 'metadata') as price_metadata,
        (it.item ->> 'quantity')::bigint as quantity,
        coalesce((pr.price_row ->> 'unit_amount')::bigint, (it.item -> 'price' ->> 'unit_amount')::bigint) as unit_amount,
        coalesce(pr.price_row ->> 'currency', it.item -> 'price' ->> 'currency', x.row ->> 'currency') as currency,
        coalesce(pr.price_row -> 'recurring' ->> 'interval', it.item -> 'price' -> 'recurring' ->> 'interval') as recurring_interval,
        coalesce(${instant("x.row -> 'current_period_start'")}, ${instant("it.item -> 'current_period_start'")}) as current_period_start,
        coalesce(${instant("x.row -> 'current_period_end'")}, ${instant("it.item -> 'current_period_end'")}) as current_period_end,
        coalesce((x.row ->> 'cancel_at_period_end')::boolean, false) as cancel_at_period_end,
        ${instant("x.row -> 'created'")} as created
      from ${t} b
      join stripe.subscriptions s on s.customer = b.${c("customer")}
      cross join lateral (select ${stripeRow("s")} as row) x
      %s
      %s
      %s
      order by b.${c("tenant")}, (x.row ->> 'status' in ('active', 'trialing', 'past_due')) desc, ${instant("x.row -> 'created'")} desc nulls last
    ) r
  $q$, items, prices, customers);
end;
$$;

drop function if exists ${fn("billing_platform_invoices")}();
create or replace function ${fn("billing_platform_invoices")}()
returns table (
  tenant ${id},
  customer text,
  invoice text,
  subscription text,
  number text,
  status text,
  amount_due bigint,
  amount_paid bigint,
  amount_remaining bigint,
  total bigint,
  currency text,
  due_date timestamptz,
  finalized_at timestamptz,
  paid_at timestamptz,
  hosted_invoice_url text,
  invoice_pdf text,
  customer_email text,
  customer_name text,
  created timestamptz,
  updated_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  customers text := ${customers};
begin
  ${guard}
  if to_regclass('stripe.invoices') is null then
    return;
  end if;
  return query execute format($q$
    select b.${c("tenant")}, b.${c("customer")}::text, v.id::text,
      coalesce(x.row -> 'subscription' ->> 'id', x.row ->> 'subscription',
        x.row -> 'parent' -> 'subscription_details' ->> 'subscription'),
      x.row ->> 'number', x.row ->> 'status',
      (x.row ->> 'amount_due')::bigint, (x.row ->> 'amount_paid')::bigint,
      (x.row ->> 'amount_remaining')::bigint, (x.row ->> 'total')::bigint,
      x.row ->> 'currency',
      ${instant("x.row -> 'due_date'")},
      ${instant("x.row -> 'status_transitions' -> 'finalized_at'")},
      ${instant("x.row -> 'status_transitions' -> 'paid_at'")},
      x.row ->> 'hosted_invoice_url', x.row ->> 'invoice_pdf',
      coalesce(x.row ->> 'customer_email', cu.customer_row ->> 'email'),
      coalesce(x.row ->> 'customer_name', cu.customer_row ->> 'name'),
      ${instant("x.row -> 'created'")},
      coalesce(${instant("x.row -> 'updated_at'")}, ${instant("x.row -> '_updated_at'")})
    from ${t} b
    join stripe.invoices v on v.customer = b.${c("customer")}
    cross join lateral (select ${stripeRow("v")} as row) x
    %s
  $q$, customers);
end;
$$;
drop function if exists ${fn("billing_platform_customers")}();
-- Every linked customer, with or without a subscription or invoice, for
-- platform staff: the tenant, the Stripe customer and its contact from the
-- Sync Engine's stripe.customers (null without the table).
create or replace function ${fn("billing_platform_customers")}()
returns table (
  tenant ${id},
  customer text,
  email text,
  name text,
  created timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  customers text := ${customers};
begin
  ${guard}
  return query execute format($q$
    select b.${c("tenant")}, b.${c("customer")}::text,
      cu.customer_row ->> 'email', cu.customer_row ->> 'name',
      ${instant("cu.customer_row -> 'created'")}
    from ${t} b
    %s
    where b.${c("customer")} is not null
    order by b.${c("tenant")}
  $q$, customers);
end;
$$;

-- billing_platform_customers as jsonb, for createBilling().allCustomers().
create or replace function ${fn("billing_all_customers")}()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(c.*) order by c.tenant), '[]'::jsonb)
  from ${fn("billing_platform_customers")}() c
$$;
revoke execute on function ${fn("billing_platform_customers")}() from public, anon;
grant execute on function ${fn("billing_platform_customers")}() to authenticated, service_role;
revoke execute on function ${fn("billing_all_customers")}() from public, anon;
grant execute on function ${fn("billing_all_customers")}() to authenticated, service_role;
revoke execute on function ${fn("billing_platform_subscriptions")}() from public, anon;
grant execute on function ${fn("billing_platform_subscriptions")}() to authenticated, service_role;
revoke execute on function ${fn("billing_platform_invoices")}() from public, anon;
grant execute on function ${fn("billing_platform_invoices")}() to authenticated, service_role;
`;
}
