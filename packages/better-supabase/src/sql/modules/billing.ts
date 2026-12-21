import type { BillingEvents } from "../../blocks/billing/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { PlanLookup } from "./billing-platform.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  addForeignKey,
  columnRef,
  quotedTable,
  schemaPreamble,
  SERVICE_CALLER,
  revokeTable,
  fail,
  raise,
} from "../shared.ts";
import { billingContractsSql } from "./billing-contracts.ts";
import {
  itemPrice,
  liveItem,
  platformLists,
  stripeRow,
} from "./billing-platform.ts";
import { BILLING_READS, billingReads } from "./billing-reads.ts";
import {
  NATIVE_TABLE,
  nativeSubscriptionsContract,
  nativeSubscriptionsSql,
} from "./billing-subscriptions.ts";
import {
  subscriptionSourceOf,
  webhookSubscriptions,
} from "./billing-webhook.ts";
import { moduleOperations, modulePermission } from "./permissions-model.ts";

const EVENTS: BlockSqlEvents<BillingEvents> = {
  "billing.customer_linked": {
    subject: "organizations",
    payload: ["organizationId", "customerId"],
    retries: true,
  },
  "billing.account_linked": {
    subject: "organizations",
    payload: ["organizationId", "accountId"],
    retries: true,
  },
};

const NAMES: BlockSqlNames = {
  events: EVENTS,
  reads: BILLING_READS,
  options: [
    "seatRoles",
    "plans",
    "tenantKey",
    "subscriptions",
    "contracts",
    "partnerCommission",
  ],
  tables: {
    native: NATIVE_TABLE,
    customers: {
      name: "billing_customers",
      app: {},
      lifecycle: { tenant: "tenant" },
      optional: ["account", "createdAt"],
      columns: {
        tenant: "tenant_id",
        customer: "stripe_customer_id",
        account: "stripe_customer_account_id",
        createdAt: "created_at",
      },
    },
    subscriptions: {
      name: "billing_subscriptions",
      app: {},
      lifecycle: { tenant: "tenant" },
      optional: ["price", "plan", "periodEnd", "cancelAt", "updatedAt"],
      typed: ["status"],
      columns: {
        tenant: "tenant_id",
        subscription: "subscription_id",
        status: "status",
        price: "price_id",
        plan: "plan",
        periodEnd: "period_ends_at",
        cancelAt: "cancel_at",
        eventAt: "event_at",
        updatedAt: "updated_at",
      },
    },
  },
};

/** `options.plans`: the app's plan catalog, so checkout takes a plan key. */
interface PlanCatalog {
  readonly table: string;
  /** The plan key column, default `key`. */
  readonly key: string;
  /** The Stripe price id column, default `stripe_price_id`. */
  readonly price: string;
  /**
   * A billing interval column (`month`, `year`), when plans have several
   * prices.
   */
  readonly interval?: string;
  /** A boolean column; only rows where it is true are offered. */
  readonly active?: string;
  /**
   * A variant column, when a plan key has several prices besides the interval,
   * such as credit packs (`1000`, `5000`) or seat tiers. The row without a
   * variant is the plan's default.
   */
  readonly variant?: string;
}

const IDENT = /^[a-z_][a-z0-9_$]{0,62}$/;

function plansOf(ctx: BlockSqlContext): PlanCatalog | undefined {
  const where = "blocks.billing.options.plans";
  const option = ctx.option("plans");

  if (option === undefined) {
    return undefined;
  }

  if (typeof option !== "object" || option === null || Array.isArray(option)) {
    throw new TypeError(
      `${where} must be { table, key?, price?, interval?, active?, variant? }`,
    );
  }

  const entries = new Map<string, unknown>(Object.entries(option));

  const text = (name: string, fallback?: string): string | undefined => {
    const value = entries.get(name) ?? fallback;

    if (value === undefined) {
      return undefined;
    }

    if (
      typeof value !== "string" ||
      !value.split(".").every((part) => IDENT.test(part))
    ) {
      throw new TypeError(`${where}.${name} must be a lowercase identifier`);
    }

    return value;
  };

  const table = text("table");

  if (table === undefined || table.split(".").length > 2) {
    throw new TypeError(`${where}.table must be "table" or "schema.table"`);
  }

  const interval = text("interval");
  const active = text("active");
  const variant = text("variant");

  return {
    table,
    key: text("key", "key") ?? "key",
    price: text("price", "stripe_price_id") ?? "stripe_price_id",
    ...(interval === undefined ? {} : { interval }),
    ...(active === undefined ? {} : { active }),
    ...(variant === undefined ? {} : { variant }),
  };
}

const qualified = (table: string): string => quotedTable(table);

const platformPlans = (
  plans: PlanCatalog | undefined,
): PlanLookup | undefined =>
  plans && {
    table: qualified(plans.table),
    key: plans.key,
    price: plans.price,
  };

function planPrice(
  ctx: BlockSqlContext,
  plans: PlanCatalog | undefined,
): string {
  const fn = ctx.fn("billing_plan_price");

  const body = plans
    ? `select p.${sqlIdent(plans.price)}::text from ${qualified(plans.table)} p
  where p.${sqlIdent(plans.key)}::text = billing_plan_price.plan${
    plans.interval
      ? `
    and (billing_plan_price.billing_interval is null or p.${sqlIdent(plans.interval)}::text = billing_plan_price.billing_interval)`
      : ""
  }${
    plans.variant
      ? `
    and (billing_plan_price.variant is null or p.${sqlIdent(plans.variant)}::text = billing_plan_price.variant)`
      : ""
  }${
    plans.active
      ? `
    and p.${sqlIdent(plans.active)}`
      : ""
  }
  order by ${plans.variant ? `(p.${sqlIdent(plans.variant)} is null) desc, ` : ""}${plans.interval ? `(p.${sqlIdent(plans.interval)}::text = 'month') desc, ` : ""}1
  limit 1`
    : "select null::text";

  return `-- The Stripe price of a plan key from options.plans (the app's plan
-- catalog), for checkout({ plan }); null without the option or the plan.
-- variant picks one of the plan's prices (a credit pack, a tier); without it,
-- the row without a variant.
drop function if exists ${fn}(text, text);
create or replace function ${fn}(plan text, billing_interval text default null, variant text default null)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  ${body}
$$;
revoke execute on function ${fn}(text, text, text) from public, anon;
grant execute on function ${fn}(text, text, text) to authenticated, service_role;
`;
}

/**
 * The tenant row `billing_customers` references: `options.tenantKey`
 * (`schema.table.column`, `false` for none), else the organizations module's
 * table when it is installed.
 */
function tenantReference(ctx: BlockSqlContext): string | undefined {
  const configured = ctx.option("tenantKey");

  if (configured === false) {
    return undefined;
  }

  if (configured !== undefined) {
    if (typeof configured !== "string") {
      throw new TypeError(
        'blocks.billing.options.tenantKey must be "schema.table.column" or false',
      );
    }

    const ref = columnRef("blocks.billing.options.tenantKey", configured);

    return `${ref.table} (${ref.column})`;
  }

  if (!ctx.installed("organizations")) {
    return undefined;
  }

  const organizations = ctx.of("organizations");

  return `${organizations.table("organizations")} (${organizations.col("organizations", "id")})`;
}

function build(ctx: BlockSqlContext): string {
  return `${billingBody(ctx)}\n${billingContractsSql(ctx)}`;
}

function billingBody(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const id = ctx.idType;
  const t = ctx.table("customers");
  const c = (logical: string): string => ctx.col("customers", logical);
  const fn = (name: string): string => ctx.fn(name);
  const tenant = ctx.of("memberships");
  const memberships = tenant.table("memberships");
  const mc = (logical: string): string => tenant.col("memberships", logical);
  const permissions = moduleOperations("billing");

  const can = (scope: string, action: "read" | "manage"): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", scope, ctx.permission(action, permissions[action]))})`;

  const viewAll = ctx.scope.platform(
    modulePermission(ctx, "readAll", permissions.readAll),
  );

  const webhook = subscriptionSourceOf(ctx) === "webhook";
  const seatRoles = ctx.list("seatRoles", []);
  const owns = ctx.owns("customers");
  const hasAccount = ctx.has("customers", "account");
  const references = ctx.manages && owns ? tenantReference(ctx) : undefined;

  const tenantKey =
    references === undefined
      ? ""
      : `${addForeignKey({
          table: t,
          name: "billing_customers_tenant_fkey",
          column: c("tenant"),
          references,
          onDelete: "cascade",
        })}\n`;

  // A synced subscription's current items, oldest first, for `s`.
  const subscriptionItems = `coalesce((
      select jsonb_agg(r.item order by i.created nulls last)
      from stripe.subscription_items i
      cross join lateral (select ${stripeRow("i")} as item) r
      where i.subscription = s.id and ${liveItem("r.item")}
    ), '[]'::jsonb)`;

  const subscriptionPrice = ctx.has("subscriptions", "price")
    ? `b.${ctx.col("subscriptions", "price")}`
    : "null::text";

  const seatFilter =
    seatRoles.length === 0
      ? ""
      : `\n    and m.${mc("role")}::text = any (${sqlString(`{${seatRoles.join(",")}}`)}::text[])`;

  return `${schemaPreamble(ctx)}
-- Each tenant's Stripe customer. The entitlements module reads it as its
-- customer source when config.entitlements.customer is unset. A tenant billed
-- as a Stripe Accounts v2 account has its acct_ id first; Stripe creates the
-- linked cus_ id at the first checkout, and the webhook records it.
create table if not exists ${t} (
  ${c("tenant")} ${id} primary key,
  ${c("customer")} text unique check (${c("customer")} ~ '^cus_')${hasAccount ? `,\n  ${c("account")} text unique check (${c("account")} ~ '^acct_')` : ""}${ctx.has("customers", "createdAt") ? `,\n  ${c("createdAt")} timestamptz not null default now()` : ""}
);
${
  owns
    ? `${hasAccount ? `alter table ${t} add column if not exists ${c("account")} text unique check (${c("account")} ~ '^acct_');\n` : ""}alter table ${t} alter column ${c("customer")} drop not null;
alter table ${t} drop constraint if exists bsb_billing_customers_party;
alter table ${t} add constraint bsb_billing_customers_party check (${c("customer")} is not null${hasAccount ? ` or ${c("account")} is not null` : ""});`
    : `create unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("customers").name}_tenant_key`)} on ${t} (${c("tenant")});`
}
alter table ${t} enable row level security;
${revokeTable(t)}
grant select on ${t} to authenticated;
grant all on ${t} to service_role;
${tenantKey}${renderPolicy(makePolicy({ table: t, name: "billing_customers_read", command: "select", roles: ["authenticated"], using: ctx.scope.check(c("tenant"), ctx.permission("read", permissions.read)) }), { target: t })}

create or replace function ${fn("billing_customer")}(tenant ${id})
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select b.${c("customer")} from ${t} b
  where b.${c("tenant")} = billing_customer.tenant and ${can("billing_customer.tenant", "read")}
$$;

-- The tenant's Stripe Accounts v2 account (acct_), when it is billed as one.
create or replace function ${fn("billing_account")}(tenant ${id})
returns text
language sql
stable
security definer
set search_path = ''
as $$
  ${
    hasAccount
      ? `select b.${c("account")} from ${t} b
  where b.${c("tenant")} = billing_account.tenant and ${can("billing_account.tenant", "read")}`
      : "select null::text"
  }
$$;

-- The tenant of a customer (cus_) or an account (acct_).
create or replace function ${fn("billing_customer_tenant")}(customer text)
returns ${id}
language sql
stable
security definer
set search_path = ''
as $$
  select b.${c("tenant")} from ${t} b
  where b.${c("customer")} = billing_customer_tenant.customer${
    hasAccount
      ? `
    or b.${c("account")} = billing_customer_tenant.customer`
      : ""
  }
$$;

-- Links tenant to customer once, or records the customer Stripe created for
-- the tenant's account. Returns the customer that is linked, which is the
-- earlier one when two checkouts raced.
create or replace function ${fn("link_billing_customer")}(tenant ${id}, customer text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  insert into ${t} as b (${c("tenant")}, ${c("customer")})
  values (link_billing_customer.tenant, link_billing_customer.customer)
  on conflict (${c("tenant")}) do update set ${c("customer")} = excluded.${c("customer")}
    where b.${c("customer")} is null;
  if found then
    ${ctx.record({
      type: "billing.customer_linked",
      payload:
        "jsonb_build_object('organizationId', link_billing_customer.tenant::text, 'customerId', link_billing_customer.customer)",
      subject: "'organizations/' || link_billing_customer.tenant::text",
      tenant: "link_billing_customer.tenant",
      key: "'billing.customer_linked:' || link_billing_customer.tenant::text",
      audit: {
        category: "billing",
        targetType: "billing_customer",
        recordId: "link_billing_customer.customer",
      },
    })}
  end if;
  return (select b.${c("customer")} from ${t} b where b.${c("tenant")} = link_billing_customer.tenant);
end;
$$;

create or replace function ${fn("replace_billing_customer")}(tenant ${id}, previous text, customer text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  update ${t} as b set ${c("customer")} = replace_billing_customer.customer
  where b.${c("tenant")} = replace_billing_customer.tenant
    and b.${c("customer")} = replace_billing_customer.previous;
  if found then
    ${ctx.record({
      type: "billing.customer_linked",
      payload:
        "jsonb_build_object('organizationId', replace_billing_customer.tenant::text, 'customerId', replace_billing_customer.customer)",
      subject: "'organizations/' || replace_billing_customer.tenant::text",
      tenant: "replace_billing_customer.tenant",
      key: "'billing.customer_linked:' || replace_billing_customer.tenant::text || ':' || replace_billing_customer.customer",
      audit: {
        category: "billing",
        targetType: "billing_customer",
        recordId: "replace_billing_customer.customer",
      },
    })}
  end if;
  return (select b.${c("customer")} from ${t} b where b.${c("tenant")} = replace_billing_customer.tenant);
end;
$$;

-- Links tenant to a Stripe Accounts v2 account once. Returns the account that
-- is linked, which is the earlier one when two calls raced.
create or replace function ${fn("link_billing_account")}(tenant ${id}, account text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
${
  hasAccount
    ? `  insert into ${t} as b (${c("tenant")}, ${c("account")})
  values (link_billing_account.tenant, link_billing_account.account)
  on conflict (${c("tenant")}) do update set ${c("account")} = excluded.${c("account")}
    where b.${c("account")} is null;
  if found then
    ${ctx.record({
      type: "billing.account_linked",
      payload:
        "jsonb_build_object('organizationId', link_billing_account.tenant::text, 'accountId', link_billing_account.account)",
      subject: "'organizations/' || link_billing_account.tenant::text",
      tenant: "link_billing_account.tenant",
      key: "'billing.account_linked:' || link_billing_account.tenant::text",
      audit: {
        category: "billing",
        targetType: "billing_customer",
        recordId: "link_billing_account.account",
      },
    })}
  end if;
  return (select b.${c("account")} from ${t} b where b.${c("tenant")} = link_billing_account.tenant);
`
    : "  return null;\n"
}end;
$$;

-- Members who take a seat${seatRoles.length === 0 ? "" : ` (roles ${seatRoles.join(", ")}, from options.seatRoles)`}.
create or replace function ${fn("billing_seat_count")}(tenant ${id})
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)::integer from ${memberships} m
  where m.${mc("tenant")} = billing_seat_count.tenant${seatFilter}
$$;

-- The tenant's active subscription item for price (or its first item), from
-- the Stripe Sync Engine's stripe schema: { subscription, item, price,
-- quantity, status }, or null.
create or replace function ${fn("billing_subscription_item")}(tenant ${id}, price text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  customer text := (select b.${c("customer")} from ${t} b where b.${c("tenant")} = billing_subscription_item.tenant);
  found jsonb;
begin${
    webhook
      ? `
  select jsonb_build_object(
    'subscription', b.${ctx.col("subscriptions", "subscription")}, 'item', null, 'price', ${subscriptionPrice},
    'quantity', null, 'status', b.${ctx.col("subscriptions", "status")}
  ) into found
  from ${ctx.table("subscriptions")} b
  where b.${ctx.col("subscriptions", "tenant")} = billing_subscription_item.tenant
    and b.${ctx.col("subscriptions", "status")} in ('active', 'trialing', 'past_due')
    and (billing_subscription_item.price is null or ${subscriptionPrice} = billing_subscription_item.price);
  return found;`
      : `
  if customer is null or to_regclass('stripe.subscription_items') is null then
    return null;
  end if;
  execute $q$
    select jsonb_build_object(
      'subscription', s.id, 'item', i.id, 'price', ${itemPrice("r.item")}, 'quantity', r.item -> 'quantity', 'status', s.status
    )
    from stripe.subscriptions s
    join stripe.subscription_items i on i.subscription = s.id
    cross join lateral (select ${stripeRow("i")} as item) r
    where s.customer = $1
      and s.status in ('active', 'trialing', 'past_due')
      and ${liveItem("r.item")}
      and ($2::text is null or ${itemPrice("r.item")} = $2)
    order by s.created desc nulls last, i.created nulls last
    limit 1
  $q$ into found using customer, price;
  return found;`
  }
end;
$$;

${planPrice(ctx, plansOf(ctx))}${platformLists(ctx, viewAll, platformPlans(plansOf(ctx)))}
-- Rows of a Stripe Sync Engine table for the tenant's customer, newest
-- first, or [] when the table doesn't exist. Reads need billing.read in the
-- tenant, or platform staff.
create or replace function ${fn("billing_stripe_rows")}(tenant ${id}, source text, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  customer text := (select b.${c("customer")} from ${t} b where b.${c("tenant")} = billing_stripe_rows.tenant);
  found jsonb;
begin
  if not (${can("tenant", "read")} or ${viewAll}) then
    ${fail("BILLING_FORBIDDEN", "Not allowed to read billing in this tenant")}
  end if;
  if billing_stripe_rows.source not in ('invoices', 'payment_methods', 'subscriptions', 'customers', 'tax_ids') then
    ${raise("Unknown Stripe table %", "22023", "BILLING_SOURCE", "billing_stripe_rows.source")}
  end if;
  if customer is null or to_regclass('stripe.' || billing_stripe_rows.source) is null then
    return '[]'::jsonb;
  end if;
  execute format(
    'select coalesce(jsonb_agg(r.row), ''[]''::jsonb) from (
       select ${stripeRow("x", true)} as row from stripe.%I x where %s = $1 order by x.created desc nulls last limit $2
     ) r',
    billing_stripe_rows.source,
    case when billing_stripe_rows.source = 'customers' then 'x.id' else 'x.customer' end
  ) into found using customer, greatest(1, least(coalesce(billing_stripe_rows.max_rows, 50), 500));
  return found;
end;
$$;

create or replace function ${fn("billing_invoices")}(tenant ${id}, max_rows integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${fn("billing_stripe_rows")}(billing_invoices.tenant, 'invoices', billing_invoices.max_rows)
$$;

create or replace function ${fn("billing_payment_methods")}(tenant ${id})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${fn("billing_stripe_rows")}(billing_payment_methods.tenant, 'payment_methods', 50)
$$;

-- The customer's contact details as Stripe holds them (email, name,
-- address, phone): Stripe is the record for the billing contact.
create or replace function ${fn("billing_customer_details")}(tenant ${id})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${fn("billing_stripe_rows")}(billing_customer_details.tenant, 'customers', 1) -> 0
$$;

-- The customer's tax ids from the Sync Engine's stripe.tax_ids, newest
-- first: [{ id, type, value, country, verification: { status } | null,
-- created }], the shape of Stripe's tax id objects; [] without the table.
create or replace function ${fn("billing_tax_ids")}(tenant ${id})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', t ->> 'id',
    'type', t ->> 'type',
    'value', t ->> 'value',
    'country', t ->> 'country',
    'verification', case
      when jsonb_typeof(t -> 'verification') = 'object'
        then jsonb_build_object('status', t -> 'verification' ->> 'status')
    end,
    'created', t -> 'created'
  ) order by ord), '[]'::jsonb)
  from jsonb_array_elements(${fn("billing_stripe_rows")}(billing_tax_ids.tenant, 'tax_ids', 100)) with ordinality as r(t, ord)
$$;

-- The tenant's newest subscription as the Sync Engine stores it, with its
-- items, or null, without checking the caller: for the app's own security
-- definer functions (resolving a member's plan), executable by its owner only.
create or replace function ${fn("billing_tenant_subscription")}(tenant ${id})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  customer text := (select b.${c("customer")} from ${t} b where b.${c("tenant")} = billing_tenant_subscription.tenant);
  found jsonb;
begin${
    webhook
      ? `
  select to_jsonb(b.*) into found
  from ${ctx.table("subscriptions")} b
  where b.${ctx.col("subscriptions", "tenant")} = billing_tenant_subscription.tenant;
  return found;`
      : `
  if customer is null or to_regclass('stripe.subscriptions') is null then
    return null;
  end if;
  execute $q$
    select ${stripeRow("s")} || jsonb_build_object('items', ${subscriptionItems})
    from stripe.subscriptions s
    where s.customer = $1
    order by (s.status in ('active', 'trialing', 'past_due')) desc, s.created desc nulls last
    limit 1
  $q$ into found using customer;
  return found;`
  }
end;
$$;

-- billing_tenant_subscription for billing.read in the tenant, or platform staff.
create or replace function ${fn("billing_subscription")}(tenant ${id})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${can("tenant", "read")} or ${viewAll}) then
    ${fail("BILLING_FORBIDDEN", "Not allowed to read billing in this tenant")}
  end if;
  return ${fn("billing_tenant_subscription")}(billing_subscription.tenant);
end;
$$;

-- Every tenant's newest subscription, for platform staff: [{ tenant,
-- customer, subscription }], newest first, of one status when given, and
-- after the cursor before_created (Stripe's epoch seconds) and before_id (the
-- last row's Stripe id) for the next page. Stripe ids break ties on a second.
drop function if exists ${fn("billing_all_subscriptions")}(text, integer, bigint);
create or replace function ${fn("billing_all_subscriptions")}(for_status text default null, max_rows integer default 100, before_created bigint default null, before_id text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  found jsonb;
begin
  if not (${SERVICE_CALLER} or ${viewAll}) then
    ${fail("BILLING_FORBIDDEN", "Not allowed to read every tenant's billing")}
  end if;
  if to_regclass('stripe.subscriptions') is null then
    return '[]'::jsonb;
  end if;
  execute $q$
    select coalesce(jsonb_agg(jsonb_build_object('tenant', p.tenant, 'customer', p.customer, 'subscription', p.subscription) order by p.created desc nulls last, p.id desc), '[]'::jsonb)
    from (
      select * from (
        select distinct on (b.${c("tenant")}) b.${c("tenant")}::text as tenant, b.${c("customer")} as customer, s.created, s.id,
          ${stripeRow("s")} || jsonb_build_object('items', ${subscriptionItems}) as subscription
        from ${t} b
        join stripe.subscriptions s on s.customer = b.${c("customer")}
        where ($1::text is null or s.status = $1)
        order by b.${c("tenant")}, s.created desc nulls last, s.id desc
      ) r
      where ($3::bigint is null or (r.created, r.id) < ($3, coalesce($4, '')))
      order by r.created desc nulls last, r.id desc
      limit greatest(1, least(coalesce($2, 100), 500))
    ) p
  $q$ into found using for_status, max_rows, before_created, before_id;
  return coalesce(found, '[]'::jsonb);
end;
$$;

-- Every tenant's invoices, for platform staff: [{ tenant, customer, invoice }],
-- newest first, of one status when given, after the cursor before_created and
-- before_id (the last row's Stripe id).
drop function if exists ${fn("billing_all_invoices")}(text, integer, bigint);
create or replace function ${fn("billing_all_invoices")}(for_status text default null, max_rows integer default 100, before_created bigint default null, before_id text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  found jsonb;
begin
  if not (${SERVICE_CALLER} or ${viewAll}) then
    ${fail("BILLING_FORBIDDEN", "Not allowed to read every tenant's billing")}
  end if;
  if to_regclass('stripe.invoices') is null then
    return '[]'::jsonb;
  end if;
  execute $q$
    select coalesce(jsonb_agg(jsonb_build_object('tenant', p.tenant, 'customer', p.customer, 'invoice', p.invoice) order by p.created desc nulls last, p.id desc), '[]'::jsonb)
    from (
      select b.${c("tenant")}::text as tenant, b.${c("customer")} as customer, x.created, x.id, ${stripeRow("x")} as invoice
      from ${t} b
      join stripe.invoices x on x.customer = b.${c("customer")}
      where ($1::text is null or x.status = $1)
        and ($3::bigint is null or (x.created, x.id) < ($3, coalesce($4, '')))
      order by x.created desc nulls last, x.id desc
      limit greatest(1, least(coalesce($2, 100), 500))
    ) p
  $q$ into found using for_status, max_rows, before_created, before_id;
  return coalesce(found, '[]'::jsonb);
end;
$$;

-- For the billing page: { customer, account, seats, subscription }.
create or replace function ${fn("billing_status")}(tenant ${id})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${can("tenant", "read")} then
    ${fail("BILLING_FORBIDDEN", "Not allowed to read billing in this tenant")}
  end if;
  return jsonb_build_object(
    'customer', (select b.${c("customer")} from ${t} b where b.${c("tenant")} = billing_status.tenant),
    'account', ${hasAccount ? `(select b.${c("account")} from ${t} b where b.${c("tenant")} = billing_status.tenant)` : "null"},
    'seats', ${fn("billing_seat_count")}(tenant),
    'subscription', ${fn("billing_subscription_item")}(tenant)
  );
end;
$$;

${webhook ? webhookSubscriptions(ctx, platformPlans(plansOf(ctx))) : ""}
revoke execute on function ${fn("billing_stripe_rows")}(${id}, text, integer) from public, anon;
revoke execute on function ${fn("billing_invoices")}(${id}, integer) from public, anon;
revoke execute on function ${fn("billing_payment_methods")}(${id}) from public, anon;
revoke execute on function ${fn("billing_customer_details")}(${id}) from public, anon;
revoke execute on function ${fn("billing_tax_ids")}(${id}) from public, anon;
grant execute on function ${fn("billing_stripe_rows")}(${id}, text, integer) to authenticated, service_role;
grant execute on function ${fn("billing_invoices")}(${id}, integer) to authenticated, service_role;
grant execute on function ${fn("billing_payment_methods")}(${id}) to authenticated, service_role;
grant execute on function ${fn("billing_customer_details")}(${id}) to authenticated, service_role;
grant execute on function ${fn("billing_tax_ids")}(${id}) to authenticated, service_role;
revoke execute on function ${fn("billing_customer")}(${id}) from public, anon;
revoke execute on function ${fn("billing_account")}(${id}) from public, anon;
revoke execute on function ${fn("link_billing_account")}(${id}, text) from public, anon, authenticated;
revoke execute on function ${fn("billing_customer_tenant")}(text) from public, anon, authenticated;
revoke execute on function ${fn("link_billing_customer")}(${id}, text) from public, anon, authenticated;
revoke execute on function ${fn("replace_billing_customer")}(${id}, text, text) from public, anon, authenticated;
revoke execute on function ${fn("billing_seat_count")}(${id}) from public, anon, authenticated;
revoke execute on function ${fn("billing_subscription_item")}(${id}, text) from public, anon, authenticated;
revoke execute on function ${fn("billing_status")}(${id}) from public, anon;
revoke execute on function ${fn("billing_subscription")}(${id}) from public, anon;
revoke execute on function ${fn("billing_tenant_subscription")}(${id}) from public, anon, authenticated, service_role;
revoke execute on function ${fn("billing_all_subscriptions")}(text, integer, bigint, text) from public, anon;
revoke execute on function ${fn("billing_all_invoices")}(text, integer, bigint, text) from public, anon;
grant execute on function ${fn("billing_all_invoices")}(text, integer, bigint, text) to authenticated, service_role;
grant execute on function ${fn("billing_subscription")}(${id}) to authenticated, service_role;
grant execute on function ${fn("billing_all_subscriptions")}(text, integer, bigint, text) to authenticated, service_role;
grant execute on function ${fn("billing_customer")}(${id}) to authenticated, service_role;
grant execute on function ${fn("billing_account")}(${id}) to authenticated, service_role;
grant execute on function ${fn("link_billing_account")}(${id}, text) to service_role;
grant execute on function ${fn("billing_customer_tenant")}(text) to service_role;
grant execute on function ${fn("link_billing_customer")}(${id}, text) to service_role;
grant execute on function ${fn("replace_billing_customer")}(${id}, text, text) to service_role;
grant execute on function ${fn("billing_seat_count")}(${id}) to service_role;
grant execute on function ${fn("billing_subscription_item")}(${id}, text) to service_role;
grant execute on function ${fn("billing_status")}(${id}) to authenticated, service_role;
${billingReads(ctx)}${nativeSubscriptionsSql(ctx)}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const webhook: readonly BlockSqlContractFunction[] =
    subscriptionSourceOf(ctx) === "webhook"
      ? [
          { name: "billing_plan_of_price", args: ["text"], returns: "text" },
          {
            name: "upsert_billing_subscription",
            args: [
              "{id}",
              "text",
              "text",
              "text",
              "timestamptz",
              "timestamptz",
              "timestamptz",
            ],
            returns: "boolean",
          },
          { name: "billing_checkout_block", args: ["{id}"], returns: "text" },
        ]
      : [];

  return [
    ...webhook,
    ...nativeSubscriptionsContract(ctx),
    { name: "billing_customer", args: ["{id}"], returns: "text" },
    { name: "billing_customer_tenant", args: ["text"], returns: "{id}" },
    { name: "link_billing_customer", args: ["{id}", "text"], returns: "text" },
    {
      name: "replace_billing_customer",
      args: ["{id}", "text", "text"],
      returns: "text",
    },
    { name: "billing_account", args: ["{id}"], returns: "text" },
    { name: "link_billing_account", args: ["{id}", "text"], returns: "text" },
    { name: "billing_seat_count", args: ["{id}"], returns: "integer" },
    {
      name: "billing_subscription_item",
      args: ["{id}", "text"],
      returns: "jsonb",
    },
    { name: "billing_status", args: ["{id}"], returns: "jsonb" },
    { name: "billing_overview", args: ["{id}", "integer"], returns: "jsonb" },
    { name: "billing_subscription", args: ["{id}"], returns: "jsonb" },
    {
      name: "billing_all_invoices",
      args: ["text", "integer", "bigint", "text"],
      returns: "jsonb",
    },
    {
      name: "billing_all_subscriptions",
      args: ["text", "integer", "bigint", "text"],
      returns: "jsonb",
    },
    {
      name: "billing_plan_price",
      args: ["text", "text", "text"],
      returns: "text",
    },
    { name: "billing_invoices", args: ["{id}", "integer"], returns: "jsonb" },
    { name: "billing_platform_subscriptions", args: [], returns: "record" },
    { name: "billing_platform_invoices", args: [], returns: "record" },
    { name: "billing_platform_customers", args: [], returns: "record" },
    { name: "billing_all_customers", args: [], returns: "jsonb" },
    { name: "billing_payment_methods", args: ["{id}"], returns: "jsonb" },
    { name: "billing_customer_details", args: ["{id}"], returns: "jsonb" },
    { name: "billing_tax_ids", args: ["{id}"], returns: "jsonb" },
  ];
}

export const BILLING: BlockSqlDefinition = {
  name: "billing",
  scopes: ["tenant"],
  title: "Stripe billing",
  description:
    "Each tenant's Stripe customer, seat counts (options.seatRoles) and the active subscription item from the Stripe Sync Engine, for createBilling(): checkout, the customer portal, seat sync and Stripe webhook handling.",
  requires: ["memberships", "permissions"],
  integrates: ["ledger", "organizations", "usage", "partners"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 6,
  names: NAMES,
  contract,
  build,
};
