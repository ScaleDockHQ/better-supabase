-- The stripe tables are empty stubs of the Sync Engine schema (ADR 1282): they move to the 1.x
-- shape, so their columns, constraints and keys change on tables without rows.
-- squawk-ignore-file adding-field-with-default, adding-required-field, adding-serial-primary-key-field, ban-drop-column, ban-drop-constraint

SET local check_function_bodies = off;

ALTER TABLE "stripe"."customers"
  DROP CONSTRAINT "customers_pkey";

ALTER TABLE "stripe"."invoices"
  DROP CONSTRAINT "invoices_pkey";

ALTER TABLE "stripe"."payment_methods"
  DROP CONSTRAINT "payment_methods_pkey";

ALTER TABLE "stripe"."prices"
  DROP CONSTRAINT "prices_pkey";

ALTER TABLE "stripe"."subscription_items"
  DROP CONSTRAINT "subscription_items_pkey";

ALTER TABLE "stripe"."subscriptions"
  DROP CONSTRAINT "subscriptions_pkey";

ALTER TABLE "stripe"."tax_ids"
  DROP CONSTRAINT "tax_ids_pkey";

ALTER TABLE "stripe"."customers"
  DROP COLUMN "created";

ALTER TABLE "stripe"."customers"
  DROP COLUMN "email";

ALTER TABLE "stripe"."customers"
  DROP COLUMN "id";

ALTER TABLE "stripe"."customers"
  DROP COLUMN "name";

ALTER TABLE "stripe"."invoices"
  DROP COLUMN "created";

ALTER TABLE "stripe"."invoices"
  DROP COLUMN "currency";

ALTER TABLE "stripe"."invoices"
  DROP COLUMN "customer";

ALTER TABLE "stripe"."invoices"
  DROP COLUMN "hosted_invoice_url";

ALTER TABLE "stripe"."invoices"
  DROP COLUMN "id";

ALTER TABLE "stripe"."invoices"
  DROP COLUMN "number";

ALTER TABLE "stripe"."invoices"
  DROP COLUMN "status";

ALTER TABLE "stripe"."invoices"
  DROP COLUMN "total";

ALTER TABLE "stripe"."payment_methods"
  DROP COLUMN "created";

ALTER TABLE "stripe"."payment_methods"
  DROP COLUMN "customer";

ALTER TABLE "stripe"."payment_methods"
  DROP COLUMN "id";

ALTER TABLE "stripe"."payment_methods"
  DROP COLUMN "type";

ALTER TABLE "stripe"."prices"
  DROP COLUMN "created";

ALTER TABLE "stripe"."prices"
  DROP COLUMN "currency";

ALTER TABLE "stripe"."prices"
  DROP COLUMN "id";

ALTER TABLE "stripe"."prices"
  DROP COLUMN "product";

ALTER TABLE "stripe"."prices"
  DROP COLUMN "unit_amount";

ALTER TABLE "stripe"."subscription_items"
  DROP COLUMN "created";

ALTER TABLE "stripe"."subscription_items"
  DROP COLUMN "id";

ALTER TABLE "stripe"."subscription_items"
  DROP COLUMN "price";

ALTER TABLE "stripe"."subscription_items"
  DROP COLUMN "quantity";

ALTER TABLE "stripe"."subscription_items"
  DROP COLUMN "subscription";

ALTER TABLE "stripe"."subscriptions"
  DROP COLUMN "cancel_at_period_end";

ALTER TABLE "stripe"."subscriptions"
  DROP COLUMN "created";

ALTER TABLE "stripe"."subscriptions"
  DROP COLUMN "current_period_end";

ALTER TABLE "stripe"."subscriptions"
  DROP COLUMN "customer";

ALTER TABLE "stripe"."subscriptions"
  DROP COLUMN "id";

ALTER TABLE "stripe"."subscriptions"
  DROP COLUMN "status";

ALTER TABLE "stripe"."tax_ids"
  DROP COLUMN "country";

ALTER TABLE "stripe"."tax_ids"
  DROP COLUMN "created";

ALTER TABLE "stripe"."tax_ids"
  DROP COLUMN "customer";

ALTER TABLE "stripe"."tax_ids"
  DROP COLUMN "id";

ALTER TABLE "stripe"."tax_ids"
  DROP COLUMN "type";

ALTER TABLE "stripe"."tax_ids"
  DROP COLUMN "value";

ALTER TABLE "stripe"."tax_ids"
  DROP COLUMN "verification";

ALTER TABLE "stripe"."customers"
  ADD COLUMN "_raw_data" jsonb NOT NULL;

ALTER TABLE "stripe"."customers"
  ADD COLUMN "_last_synced_at" timestamp WITH time zone;

ALTER TABLE "stripe"."customers"
  ADD COLUMN "_updated_at" timestamp WITH time zone NOT NULL DEFAULT now();

ALTER TABLE "stripe"."customers"
  ADD COLUMN "_account_id" text NOT NULL;

ALTER TABLE "stripe"."customers"
  ADD COLUMN "id" text GENERATED ALWAYS AS ((_raw_data ->> 'id'::text)) STORED NOT NULL;

ALTER TABLE "stripe"."customers"
  ADD COLUMN "email" text GENERATED ALWAYS AS ((_raw_data ->> 'email'::text)) STORED;

ALTER TABLE "stripe"."customers"
  ADD COLUMN "name" text GENERATED ALWAYS AS ((_raw_data ->> 'name'::text)) STORED;

ALTER TABLE "stripe"."customers"
  ADD COLUMN "created" bigint GENERATED ALWAYS AS (((_raw_data ->> 'created'::text))::bigint) STORED;

ALTER TABLE "stripe"."invoices"
  ADD COLUMN "_raw_data" jsonb NOT NULL;

ALTER TABLE "stripe"."invoices"
  ADD COLUMN "_last_synced_at" timestamp WITH time zone;

ALTER TABLE "stripe"."invoices"
  ADD COLUMN "_updated_at" timestamp WITH time zone NOT NULL DEFAULT now();

ALTER TABLE "stripe"."invoices"
  ADD COLUMN "_account_id" text NOT NULL;

ALTER TABLE "stripe"."invoices"
  ADD COLUMN "id" text GENERATED ALWAYS AS ((_raw_data ->> 'id'::text)) STORED NOT NULL;

ALTER TABLE "stripe"."invoices"
  ADD COLUMN "customer" text GENERATED ALWAYS AS (
CASE
    WHEN (jsonb_typeof((_raw_data -> 'customer'::text)) = 'object'::text) THEN ((_raw_data -> 'customer'::text) ->> 'id'::text)
    ELSE (_raw_data ->> 'customer'::text)
END) STORED;

ALTER TABLE "stripe"."invoices"
  ADD COLUMN "number" text GENERATED ALWAYS AS ((_raw_data ->> 'number'::text)) STORED;

ALTER TABLE "stripe"."invoices"
  ADD COLUMN "status" text GENERATED ALWAYS AS ((_raw_data ->> 'status'::text)) STORED;

ALTER TABLE "stripe"."invoices"
  ADD COLUMN "currency" text GENERATED ALWAYS AS ((_raw_data ->> 'currency'::text)) STORED;

ALTER TABLE "stripe"."invoices"
  ADD COLUMN "total" bigint GENERATED ALWAYS AS (((_raw_data ->> 'total'::text))::bigint) STORED;

ALTER TABLE "stripe"."invoices"
  ADD COLUMN "created" bigint GENERATED ALWAYS AS (((_raw_data ->> 'created'::text))::bigint) STORED;

ALTER TABLE "stripe"."invoices"
  ADD COLUMN "hosted_invoice_url" text GENERATED ALWAYS AS ((_raw_data ->> 'hosted_invoice_url'::text)) STORED;

ALTER TABLE "stripe"."payment_methods"
  ADD COLUMN "_raw_data" jsonb NOT NULL;

ALTER TABLE "stripe"."payment_methods"
  ADD COLUMN "_last_synced_at" timestamp WITH time zone;

ALTER TABLE "stripe"."payment_methods"
  ADD COLUMN "_updated_at" timestamp WITH time zone NOT NULL DEFAULT now();

ALTER TABLE "stripe"."payment_methods"
  ADD COLUMN "_account_id" text NOT NULL;

ALTER TABLE "stripe"."payment_methods"
  ADD COLUMN "id" text GENERATED ALWAYS AS ((_raw_data ->> 'id'::text)) STORED NOT NULL;

ALTER TABLE "stripe"."payment_methods"
  ADD COLUMN "customer" text GENERATED ALWAYS AS (
CASE
    WHEN (jsonb_typeof((_raw_data -> 'customer'::text)) = 'object'::text) THEN ((_raw_data -> 'customer'::text) ->> 'id'::text)
    ELSE (_raw_data ->> 'customer'::text)
END) STORED;

ALTER TABLE "stripe"."payment_methods"
  ADD COLUMN "type" text GENERATED ALWAYS AS ((_raw_data ->> 'type'::text)) STORED;

ALTER TABLE "stripe"."payment_methods"
  ADD COLUMN "created" bigint GENERATED ALWAYS AS (((_raw_data ->> 'created'::text))::bigint) STORED;

ALTER TABLE "stripe"."prices"
  ADD COLUMN "_raw_data" jsonb NOT NULL;

ALTER TABLE "stripe"."prices"
  ADD COLUMN "_last_synced_at" timestamp WITH time zone;

ALTER TABLE "stripe"."prices"
  ADD COLUMN "_updated_at" timestamp WITH time zone NOT NULL DEFAULT now();

ALTER TABLE "stripe"."prices"
  ADD COLUMN "_account_id" text NOT NULL;

ALTER TABLE "stripe"."prices"
  ADD COLUMN "id" text GENERATED ALWAYS AS ((_raw_data ->> 'id'::text)) STORED NOT NULL;

ALTER TABLE "stripe"."prices"
  ADD COLUMN "product" text GENERATED ALWAYS AS (
CASE
    WHEN (jsonb_typeof((_raw_data -> 'product'::text)) = 'object'::text) THEN ((_raw_data -> 'product'::text) ->> 'id'::text)
    ELSE (_raw_data ->> 'product'::text)
END) STORED;

ALTER TABLE "stripe"."prices"
  ADD COLUMN "currency" text GENERATED ALWAYS AS ((_raw_data ->> 'currency'::text)) STORED;

ALTER TABLE "stripe"."prices"
  ADD COLUMN "unit_amount" bigint GENERATED ALWAYS AS (((_raw_data ->> 'unit_amount'::text))::bigint) STORED;

ALTER TABLE "stripe"."prices"
  ADD COLUMN "created" bigint GENERATED ALWAYS AS (((_raw_data ->> 'created'::text))::bigint) STORED;

ALTER TABLE "stripe"."subscription_items"
  ADD COLUMN "_raw_data" jsonb NOT NULL;

ALTER TABLE "stripe"."subscription_items"
  ADD COLUMN "_last_synced_at" timestamp WITH time zone;

ALTER TABLE "stripe"."subscription_items"
  ADD COLUMN "_updated_at" timestamp WITH time zone NOT NULL DEFAULT now();

ALTER TABLE "stripe"."subscription_items"
  ADD COLUMN "_account_id" text NOT NULL;

ALTER TABLE "stripe"."subscription_items"
  ADD COLUMN "id" text GENERATED ALWAYS AS ((_raw_data ->> 'id'::text)) STORED NOT NULL;

ALTER TABLE "stripe"."subscription_items"
  ADD COLUMN "subscription" text GENERATED ALWAYS AS ((_raw_data ->> 'subscription'::text)) STORED;

ALTER TABLE "stripe"."subscription_items"
  ADD COLUMN "price" jsonb GENERATED ALWAYS AS ((_raw_data -> 'price'::text)) STORED;

ALTER TABLE "stripe"."subscription_items"
  ADD COLUMN "quantity" bigint GENERATED ALWAYS AS (((_raw_data ->> 'quantity'::text))::bigint) STORED;

ALTER TABLE "stripe"."subscription_items"
  ADD COLUMN "created" bigint GENERATED ALWAYS AS (((_raw_data ->> 'created'::text))::bigint) STORED;

ALTER TABLE "stripe"."subscription_items"
  ADD COLUMN "deleted" boolean GENERATED ALWAYS AS (((_raw_data ->> 'deleted'::text))::boolean) STORED;

ALTER TABLE "stripe"."subscriptions"
  ADD COLUMN "_raw_data" jsonb NOT NULL;

ALTER TABLE "stripe"."subscriptions"
  ADD COLUMN "_last_synced_at" timestamp WITH time zone;

ALTER TABLE "stripe"."subscriptions"
  ADD COLUMN "_updated_at" timestamp WITH time zone NOT NULL DEFAULT now();

ALTER TABLE "stripe"."subscriptions"
  ADD COLUMN "_account_id" text NOT NULL;

ALTER TABLE "stripe"."subscriptions"
  ADD COLUMN "id" text GENERATED ALWAYS AS ((_raw_data ->> 'id'::text)) STORED NOT NULL;

ALTER TABLE "stripe"."subscriptions"
  ADD COLUMN "customer" text GENERATED ALWAYS AS (
CASE
    WHEN (jsonb_typeof((_raw_data -> 'customer'::text)) = 'object'::text) THEN ((_raw_data -> 'customer'::text) ->> 'id'::text)
    ELSE (_raw_data ->> 'customer'::text)
END) STORED;

ALTER TABLE "stripe"."subscriptions"
  ADD COLUMN "status" text GENERATED ALWAYS AS ((_raw_data ->> 'status'::text)) STORED;

ALTER TABLE "stripe"."subscriptions"
  ADD COLUMN "created" bigint GENERATED ALWAYS AS (((_raw_data ->> 'created'::text))::bigint) STORED;

ALTER TABLE "stripe"."subscriptions"
  ADD COLUMN "cancel_at_period_end" boolean GENERATED ALWAYS AS (((_raw_data ->> 'cancel_at_period_end'::text))::boolean) STORED;

ALTER TABLE "stripe"."tax_ids"
  ADD COLUMN "_raw_data" jsonb NOT NULL;

ALTER TABLE "stripe"."tax_ids"
  ADD COLUMN "_last_synced_at" timestamp WITH time zone;

ALTER TABLE "stripe"."tax_ids"
  ADD COLUMN "_updated_at" timestamp WITH time zone NOT NULL DEFAULT now();

ALTER TABLE "stripe"."tax_ids"
  ADD COLUMN "_account_id" text NOT NULL;

ALTER TABLE "stripe"."tax_ids"
  ADD COLUMN "id" text GENERATED ALWAYS AS ((_raw_data ->> 'id'::text)) STORED NOT NULL;

ALTER TABLE "stripe"."tax_ids"
  ADD COLUMN "customer" text GENERATED ALWAYS AS (
CASE
    WHEN (jsonb_typeof((_raw_data -> 'customer'::text)) = 'object'::text) THEN ((_raw_data -> 'customer'::text) ->> 'id'::text)
    ELSE (_raw_data ->> 'customer'::text)
END) STORED;

ALTER TABLE "stripe"."tax_ids"
  ADD COLUMN "type" text GENERATED ALWAYS AS ((_raw_data ->> 'type'::text)) STORED;

ALTER TABLE "stripe"."tax_ids"
  ADD COLUMN "value" text GENERATED ALWAYS AS ((_raw_data ->> 'value'::text)) STORED;

ALTER TABLE "stripe"."tax_ids"
  ADD COLUMN "country" text GENERATED ALWAYS AS ((_raw_data ->> 'country'::text)) STORED;

ALTER TABLE "stripe"."tax_ids"
  ADD COLUMN "verification" jsonb GENERATED ALWAYS AS ((_raw_data -> 'verification'::text)) STORED;

ALTER TABLE "stripe"."tax_ids"
  ADD COLUMN "created" bigint GENERATED ALWAYS AS (((_raw_data ->> 'created'::text))::bigint) STORED;

CREATE OR REPLACE FUNCTION better_supabase.billing_all_invoices (
  for_status     text    DEFAULT NULL::text,
  max_rows       integer DEFAULT 100,
  before_created bigint  DEFAULT NULL::bigint
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  found jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('billing.read'), false))) then
    raise exception 'Not allowed to read every tenant''s billing' using errcode = '42501', hint = 'BILLING_FORBIDDEN';
  end if;
  if to_regclass('stripe.invoices') is null then
    return '[]'::jsonb;
  end if;
  execute $q$
    select coalesce(jsonb_agg(jsonb_build_object('tenant', p.tenant, 'customer', p.customer, 'invoice', p.invoice) order by p.created desc nulls last), '[]'::jsonb)
    from (
      select b."tenant_id"::text as tenant, b."stripe_customer_id" as customer, x.created, (x._raw_data || (to_jsonb(x.*) - '_raw_data')) as invoice
      from "better_supabase"."billing_customers" b
      join stripe.invoices x on x.customer = b."stripe_customer_id"
      where ($1::text is null or x.status = $1)
        and ($3::bigint is null or x.created < $3)
      order by x.created desc nulls last
      limit greatest(1, least(coalesce($2, 100), 500))
    ) p
  $q$ into found using for_status, max_rows, before_created;
  return coalesce(found, '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.billing_all_subscriptions (
  for_status     text    DEFAULT NULL::text,
  max_rows       integer DEFAULT 100,
  before_created bigint  DEFAULT NULL::bigint
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  found jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('billing.read'), false))) then
    raise exception 'Not allowed to read every tenant''s billing' using errcode = '42501', hint = 'BILLING_FORBIDDEN';
  end if;
  if to_regclass('stripe.subscriptions') is null then
    return '[]'::jsonb;
  end if;
  execute $q$
    select coalesce(jsonb_agg(jsonb_build_object('tenant', p.tenant, 'customer', p.customer, 'subscription', p.subscription) order by p.created desc nulls last), '[]'::jsonb)
    from (
      select * from (
        select distinct on (b."tenant_id") b."tenant_id"::text as tenant, b."stripe_customer_id" as customer, s.created,
          (s._raw_data || (to_jsonb(s.*) - '_raw_data')) || jsonb_build_object('items', coalesce((
      select jsonb_agg(r.item order by i.created nulls last)
      from stripe.subscription_items i
      cross join lateral (select (i._raw_data || (to_jsonb(i.*) - '_raw_data')) as item) r
      where i.subscription = s.id and not coalesce((r.item ->> 'deleted')::boolean, false)
    ), '[]'::jsonb)) as subscription
        from "better_supabase"."billing_customers" b
        join stripe.subscriptions s on s.customer = b."stripe_customer_id"
        where ($1::text is null or s.status = $1)
          and ($3::bigint is null or s.created < $3)
        order by b."tenant_id", s.created desc nulls last
      ) r
      order by r.created desc nulls last
      limit greatest(1, least(coalesce($2, 100), 500))
    ) p
  $q$ into found using for_status, max_rows, before_created;
  return coalesce(found, '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.billing_platform_customers()
  RETURNS TABLE (
    tenant   uuid,
    customer text,
    email    text,
    name     text,
    created  timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  customers text := case when to_regclass('stripe.customers') is null
    then 'left join lateral (select null::jsonb as customer_row) cu on true'
    else 'left join lateral (select (k._raw_data || (to_jsonb(k.*) - ''_raw_data'')) as customer_row from stripe.customers k where k.id = b."stripe_customer_id"::text) cu on true' end;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('billing.read'), false))) then
    raise exception 'Not allowed to read every tenant''s billing' using errcode = '42501', hint = 'BILLING_FORBIDDEN';
  end if;
  return query execute format($q$
    select b."tenant_id", b."stripe_customer_id"::text,
      cu.customer_row ->> 'email', cu.customer_row ->> 'name',
      (case jsonb_typeof(cu.customer_row -> 'created') when 'number' then to_timestamp((cu.customer_row -> 'created')::text::double precision) when 'string' then (cu.customer_row -> 'created' #>> '{}')::timestamptz end)
    from "better_supabase"."billing_customers" b
    %s
    where b."stripe_customer_id" is not null
    order by b."tenant_id"
  $q$, customers);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.billing_platform_invoices()
  RETURNS TABLE (
    tenant             uuid,
    customer           text,
    invoice            text,
    subscription       text,
    number             text,
    status             text,
    amount_due         bigint,
    amount_paid        bigint,
    amount_remaining   bigint,
    total              bigint,
    currency           text,
    due_date           timestamp with time zone,
    finalized_at       timestamp with time zone,
    paid_at            timestamp with time zone,
    hosted_invoice_url text,
    invoice_pdf        text,
    customer_email     text,
    customer_name      text,
    created            timestamp with time zone,
    updated_at         timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  customers text := case when to_regclass('stripe.customers') is null
    then 'left join lateral (select null::jsonb as customer_row) cu on true'
    else 'left join lateral (select (k._raw_data || (to_jsonb(k.*) - ''_raw_data'')) as customer_row from stripe.customers k where k.id = b."stripe_customer_id"::text) cu on true' end;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('billing.read'), false))) then
    raise exception 'Not allowed to read every tenant''s billing' using errcode = '42501', hint = 'BILLING_FORBIDDEN';
  end if;
  if to_regclass('stripe.invoices') is null then
    return;
  end if;
  return query execute format($q$
    select b."tenant_id", b."stripe_customer_id"::text, v.id::text,
      coalesce(x.row -> 'subscription' ->> 'id', x.row ->> 'subscription',
        x.row -> 'parent' -> 'subscription_details' ->> 'subscription'),
      x.row ->> 'number', x.row ->> 'status',
      (x.row ->> 'amount_due')::bigint, (x.row ->> 'amount_paid')::bigint,
      (x.row ->> 'amount_remaining')::bigint, (x.row ->> 'total')::bigint,
      x.row ->> 'currency',
      (case jsonb_typeof(x.row -> 'due_date') when 'number' then to_timestamp((x.row -> 'due_date')::text::double precision) when 'string' then (x.row -> 'due_date' #>> '{}')::timestamptz end),
      (case jsonb_typeof(x.row -> 'status_transitions' -> 'finalized_at') when 'number' then to_timestamp((x.row -> 'status_transitions' -> 'finalized_at')::text::double precision) when 'string' then (x.row -> 'status_transitions' -> 'finalized_at' #>> '{}')::timestamptz end),
      (case jsonb_typeof(x.row -> 'status_transitions' -> 'paid_at') when 'number' then to_timestamp((x.row -> 'status_transitions' -> 'paid_at')::text::double precision) when 'string' then (x.row -> 'status_transitions' -> 'paid_at' #>> '{}')::timestamptz end),
      x.row ->> 'hosted_invoice_url', x.row ->> 'invoice_pdf',
      coalesce(x.row ->> 'customer_email', cu.customer_row ->> 'email'),
      coalesce(x.row ->> 'customer_name', cu.customer_row ->> 'name'),
      (case jsonb_typeof(x.row -> 'created') when 'number' then to_timestamp((x.row -> 'created')::text::double precision) when 'string' then (x.row -> 'created' #>> '{}')::timestamptz end),
      (case jsonb_typeof(x.row -> '_updated_at') when 'number' then to_timestamp((x.row -> '_updated_at')::text::double precision) when 'string' then (x.row -> '_updated_at' #>> '{}')::timestamptz end)
    from "better_supabase"."billing_customers" b
    join stripe.invoices v on v.customer = b."stripe_customer_id"
    cross join lateral (select (v._raw_data || (to_jsonb(v.*) - '_raw_data')) as row) x
    %s
  $q$, customers);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.billing_platform_subscriptions()
  RETURNS TABLE (
    tenant               uuid,
    customer             text,
    customer_email       text,
    customer_name        text,
    subscription         text,
    status               text,
    price                text,
    price_metadata       jsonb,
    plan                 text,
    quantity             bigint,
    amount               bigint,
    currency             text,
    recurring_interval   text,
    current_period_start timestamp with time zone,
    current_period_end   timestamp with time zone,
    cancel_at_period_end boolean,
    created              timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  items text := case when to_regclass('stripe.subscription_items') is null
    then 'left join lateral (select null::jsonb as item) it on true'
    else 'left join lateral (select r.item from stripe.subscription_items i cross join lateral (select (i._raw_data || (to_jsonb(i.*) - ''_raw_data'')) as item) r where i.subscription = s.id and not coalesce((r.item ->> ''deleted'')::boolean, false) order by i.created nulls last limit 1) it on true' end;
  prices text := case when to_regclass('stripe.prices') is null
    then 'left join lateral (select null::jsonb as price_row) pr on true'
    else 'left join lateral (select (p._raw_data || (to_jsonb(p.*) - ''_raw_data'')) as price_row from stripe.prices p where p.id = coalesce(it.item -> ''price'' ->> ''id'', it.item ->> ''price'')) pr on true' end;
  customers text := case when to_regclass('stripe.customers') is null
    then 'left join lateral (select null::jsonb as customer_row) cu on true'
    else 'left join lateral (select (k._raw_data || (to_jsonb(k.*) - ''_raw_data'')) as customer_row from stripe.customers k where k.id = b."stripe_customer_id"::text) cu on true' end;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('billing.read'), false))) then
    raise exception 'Not allowed to read every tenant''s billing' using errcode = '42501', hint = 'BILLING_FORBIDDEN';
  end if;
  if to_regclass('stripe.subscriptions') is null then
    return;
  end if;
  return query execute format($q$
    select r.tenant, r.customer, r.customer_email, r.customer_name, r.subscription, r.status, r.price,
      r.price_metadata, null::text, r.quantity,
      r.unit_amount * coalesce(r.quantity, 1), r.currency, r.recurring_interval, r.current_period_start,
      r.current_period_end, r.cancel_at_period_end, r.created
    from (
      select distinct on (b."tenant_id") b."tenant_id" as tenant, b."stripe_customer_id"::text as customer,
        cu.customer_row ->> 'email' as customer_email, cu.customer_row ->> 'name' as customer_name,
        s.id::text as subscription, x.row ->> 'status' as status,
        coalesce(it.item -> 'price' ->> 'id', it.item ->> 'price') as price,
        coalesce(pr.price_row -> 'metadata', it.item -> 'price' -> 'metadata') as price_metadata,
        (it.item ->> 'quantity')::bigint as quantity,
        coalesce((pr.price_row ->> 'unit_amount')::bigint, (it.item -> 'price' ->> 'unit_amount')::bigint) as unit_amount,
        coalesce(pr.price_row ->> 'currency', it.item -> 'price' ->> 'currency', x.row ->> 'currency') as currency,
        coalesce(pr.price_row -> 'recurring' ->> 'interval', it.item -> 'price' -> 'recurring' ->> 'interval') as recurring_interval,
        coalesce((case jsonb_typeof(x.row -> 'current_period_start') when 'number' then to_timestamp((x.row -> 'current_period_start')::text::double precision) when 'string' then (x.row -> 'current_period_start' #>> '{}')::timestamptz end), (case jsonb_typeof(it.item -> 'current_period_start') when 'number' then to_timestamp((it.item -> 'current_period_start')::text::double precision) when 'string' then (it.item -> 'current_period_start' #>> '{}')::timestamptz end)) as current_period_start,
        coalesce((case jsonb_typeof(x.row -> 'current_period_end') when 'number' then to_timestamp((x.row -> 'current_period_end')::text::double precision) when 'string' then (x.row -> 'current_period_end' #>> '{}')::timestamptz end), (case jsonb_typeof(it.item -> 'current_period_end') when 'number' then to_timestamp((it.item -> 'current_period_end')::text::double precision) when 'string' then (it.item -> 'current_period_end' #>> '{}')::timestamptz end)) as current_period_end,
        coalesce((x.row ->> 'cancel_at_period_end')::boolean, false) as cancel_at_period_end,
        (case jsonb_typeof(x.row -> 'created') when 'number' then to_timestamp((x.row -> 'created')::text::double precision) when 'string' then (x.row -> 'created' #>> '{}')::timestamptz end) as created
      from "better_supabase"."billing_customers" b
      join stripe.subscriptions s on s.customer = b."stripe_customer_id"
      cross join lateral (select (s._raw_data || (to_jsonb(s.*) - '_raw_data')) as row) x
      %s
      %s
      %s
      order by b."tenant_id", (x.row ->> 'status' in ('active', 'trialing', 'past_due')) desc, (case jsonb_typeof(x.row -> 'created') when 'number' then to_timestamp((x.row -> 'created')::text::double precision) when 'string' then (x.row -> 'created' #>> '{}')::timestamptz end) desc nulls last
    ) r
  $q$, items, prices, customers);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.billing_stripe_rows (
  tenant   uuid,
  source   text,
  max_rows integer DEFAULT 50
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  customer text := (select b."stripe_customer_id" from "better_supabase"."billing_customers" b where b."tenant_id" = billing_stripe_rows.tenant);
  found jsonb;
begin
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', tenant, 'billing.read'), false)) or (select coalesce(better_supabase.is_platform('billing.read'), false))) then
    raise exception 'Not allowed to read billing in this tenant' using errcode = '42501', hint = 'BILLING_FORBIDDEN';
  end if;
  if billing_stripe_rows.source not in ('invoices', 'payment_methods', 'subscriptions', 'customers', 'tax_ids') then
    raise exception 'Unknown Stripe table %', billing_stripe_rows.source using errcode = '22023', hint = 'BILLING_SOURCE';
  end if;
  if customer is null or to_regclass('stripe.' || billing_stripe_rows.source) is null then
    return '[]'::jsonb;
  end if;
  execute format(
    'select coalesce(jsonb_agg(r.row), ''[]''::jsonb) from (
       select (x._raw_data || (to_jsonb(x.*) - ''_raw_data'')) as row from stripe.%I x where %s = $1 order by x.created desc nulls last limit $2
     ) r',
    billing_stripe_rows.source,
    case when billing_stripe_rows.source = 'customers' then 'x.id' else 'x.customer' end
  ) into found using customer, greatest(1, least(coalesce(billing_stripe_rows.max_rows, 50), 500));
  return found;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.billing_subscription_item (
  tenant uuid,
  price  text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  customer text := (select b."stripe_customer_id" from "better_supabase"."billing_customers" b where b."tenant_id" = billing_subscription_item.tenant);
  found jsonb;
begin
  if customer is null or to_regclass('stripe.subscription_items') is null then
    return null;
  end if;
  execute $q$
    select jsonb_build_object(
      'subscription', s.id, 'item', i.id, 'price', coalesce(r.item -> 'price' ->> 'id', r.item ->> 'price'), 'quantity', r.item -> 'quantity', 'status', s.status
    )
    from stripe.subscriptions s
    join stripe.subscription_items i on i.subscription = s.id
    cross join lateral (select (i._raw_data || (to_jsonb(i.*) - '_raw_data')) as item) r
    where s.customer = $1
      and s.status in ('active', 'trialing', 'past_due')
      and not coalesce((r.item ->> 'deleted')::boolean, false)
      and ($2::text is null or coalesce(r.item -> 'price' ->> 'id', r.item ->> 'price') = $2)
    order by s.created desc nulls last, i.created nulls last
    limit 1
  $q$ into found using customer, price;
  return found;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.billing_tenant_subscription (
  tenant uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  customer text := (select b."stripe_customer_id" from "better_supabase"."billing_customers" b where b."tenant_id" = billing_tenant_subscription.tenant);
  found jsonb;
begin
  if customer is null or to_regclass('stripe.subscriptions') is null then
    return null;
  end if;
  execute $q$
    select (s._raw_data || (to_jsonb(s.*) - '_raw_data')) || jsonb_build_object('items', coalesce((
      select jsonb_agg(r.item order by i.created nulls last)
      from stripe.subscription_items i
      cross join lateral (select (i._raw_data || (to_jsonb(i.*) - '_raw_data')) as item) r
      where i.subscription = s.id and not coalesce((r.item ->> 'deleted')::boolean, false)
    ), '[]'::jsonb))
    from stripe.subscriptions s
    where s.customer = $1
    order by (s.status in ('active', 'trialing', 'past_due')) desc, s.created desc nulls last
    limit 1
  $q$ into found using customer;
  return found;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.cap_allows (
  permission text
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select case
    when jwt is null then true
    when better_supabase.interactive_only(cap_allows.permission)
      and not better_supabase.interactive_session() then false
    when jsonb_typeof(cap) = 'array'
      and not exists (
        select 1 from jsonb_array_elements_text(cap) c(key)
        where better_supabase.permission_matches(c.key, cap_allows.permission)
      ) then false
    when jsonb_typeof(jwt -> 'api_key') = 'object' then exists (
      select 1
      from jsonb_array_elements_text(case jsonb_typeof(jwt -> 'api_key' -> 'scopes')
          when 'array' then jwt -> 'api_key' -> 'scopes'
          else '[]'::jsonb
        end) s(scope)
      cross join lateral unnest(better_supabase.scope_permissions(s.scope)) k(key)
      where better_supabase.permission_matches(k.key, cap_allows.permission)
    )
    when coalesce(jwt ->> 'client_id', '') = ''
      and (jwt -> 'act' is null
        or (jsonb_typeof(jwt -> 'act') = 'object'
          and jwt -> 'act' ->> 'kind' in ('support', 'impersonation'))) then true
    else exists (
      select 1
      from unnest(case jsonb_typeof(jwt -> 'scope')
          when 'string' then regexp_split_to_array(btrim(jwt ->> 'scope'), '\s+')
          when 'array' then array(select jsonb_array_elements_text(jwt -> 'scope'))
          else '{}'::text[]
        end) s(scope)
      cross join lateral unnest(better_supabase.scope_permissions(s.scope)) k(key)
      where s.scope <> ''
        and better_supabase.permission_matches(k.key, cap_allows.permission)
    )
  end
  from (select auth.jwt() as jwt) as token
  cross join lateral (
    select jwt -> 'bsb_permission_cap' as cap
  ) as capped
$function$;

ALTER TABLE "stripe"."customers"
  ADD CONSTRAINT "customers_pkey" PRIMARY KEY (id);

ALTER TABLE "stripe"."invoices"
  ADD CONSTRAINT "invoices_pkey" PRIMARY KEY (id);

ALTER TABLE "stripe"."payment_methods"
  ADD CONSTRAINT "payment_methods_pkey" PRIMARY KEY (id);

ALTER TABLE "stripe"."prices"
  ADD CONSTRAINT "prices_pkey" PRIMARY KEY (id);

ALTER TABLE "stripe"."subscription_items"
  ADD CONSTRAINT "subscription_items_pkey" PRIMARY KEY (id);

ALTER TABLE "stripe"."subscriptions"
  ADD CONSTRAINT "subscriptions_pkey" PRIMARY KEY (id);

ALTER TABLE "stripe"."tax_ids"
  ADD CONSTRAINT "tax_ids_pkey" PRIMARY KEY (id);
