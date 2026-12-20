-- better-supabase module: subscriptions
-- @bsb-block subscriptions@1 managed
-- @bsb-hash sha256:cf70f90d87b07e9b3abf35f1036112163dc5cbd90bf7d79a23f7a7a0db448b45
-- Subscriptions for a tenant's own customers: plans with a billing period of N weeks, months or years, recurring invoices issued once per period through the invoices block, charges to a saved payment method or mandate, proration for upsells, a dated termination with a prorated final period, pause and resume, index corrections, a pro forma run, a failed-charge exception flag with dunning hooks, and MRR and churn measures.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Subscriptions for a tenant's own customers: plans with a billing period of N
-- weeks, months or years, recurring invoices issued through the invoices
-- block once per period, proration for upsells, a dated termination and a
-- final prorated period, pause and resume, and a failed-charge exception flag
-- with dunning hooks. A billing run can be a pro forma that creates nothing.

-- What a customer subscribes to: a recurring price per period of N weeks,
-- months or years, billed in advance (prepaid) or in arrears (postpaid). With
-- align_to_period_start the first period is a prorated stub up to the next
-- calendar boundary. grace_days and close_after_days drive the dunning clock.
create table "better_supabase"."subscription_plans" (
  "id"                    uuid        primary key default gen_random_uuid(),
  "tenant_id"             uuid        not null,
  "code"                  text        not null constraint bsb_subscription_plans_code_check
    check ("code" ~ '^[a-z0-9][a-z0-9_.-]{0,60}$'),
  "name"                  text        not null constraint bsb_subscription_plans_name_check
    check (length("name") >= 1 and length("name") <= 200),
  "description"           text        constraint bsb_subscription_plans_description_check
    check ("description" is null or length("description") <= 2000),
  "currency"              char(3)     not null constraint bsb_subscription_plans_currency_check
    check ("currency" ~ '^[A-Z]{3}$'),
  -- Minor units per period (ADR 0037). A pricelist can override it per currency.
  "price" bigint not null default 0 constraint bsb_subscription_plans_price_check
    check ("price" >= 0),
  "interval_unit"         text        not null default 'month'
    constraint bsb_subscription_plans_interval_unit_check
    check ("interval_unit" in ('week', 'month', 'year')),
  "interval_count"        integer     not null default 1
    constraint bsb_subscription_plans_interval_count_check
    check ("interval_count" >= 1 and "interval_count" <= 120),
  "billing_mode"          text        not null default 'prepaid'
    constraint bsb_subscription_plans_billing_mode_check
    check ("billing_mode" in ('prepaid', 'postpaid')),
  "align_to_period_start" boolean     not null default false,
  -- Days past the invoice's due date before a charge failure counts as unpaid.
  "grace_days" integer not null default 0 constraint bsb_subscription_plans_grace_days_check
    check ("grace_days" >= 0),
  -- The subscription closes by itself this many days after an unpaid invoice's due date.
  "close_after_days" integer constraint bsb_subscription_plans_close_after_days_check
    check ("close_after_days" is null or "close_after_days" >= 0),
  "terms_days"            integer     constraint bsb_subscription_plans_terms_days_check
    check ("terms_days" is null or "terms_days" >= 0),
  "active"                boolean     not null default true,
  "metadata"              jsonb       not null default '{}'::jsonb,
  "created_at"            timestamptz not null default now(),
  "updated_at"            timestamptz not null default now(),
  unique ("tenant_id", "code"),
  unique ("tenant_id", "id")
);

alter table "better_supabase"."subscription_plans"
  enable row level security;

revoke all on "better_supabase"."subscription_plans" from public, anon, authenticated;

grant select on "better_supabase"."subscription_plans" to authenticated;

grant all on "better_supabase"."subscription_plans" to service_role;

create policy bsb_subscription_plans_read on "better_supabase"."subscription_plans"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('subscriptions.read'))));

-- A plan's recurring price in one pricelist and currency, for customers whose
-- subscription names that pricelist ('' is the plan's own price).
create table "better_supabase"."subscription_plan_prices" (
  "tenant_id"  uuid        not null,
  "plan_id"    uuid        not null references "better_supabase"."subscription_plans" ("id")
    on delete cascade,
  "pricelist"  text        not null default ''
    constraint bsb_subscription_plan_prices_pricelist_check check (length("pricelist") <= 100),
  "currency"   char(3)     not null constraint bsb_subscription_plan_prices_currency_check
    check ("currency" ~ '^[A-Z]{3}$'),
  "price"      bigint      not null default 0 constraint bsb_subscription_plan_prices_price_check
    check ("price" >= 0),
  "updated_at" timestamptz not null default now(),
  primary key ("plan_id", "pricelist", "currency")
);

create index "subscription_plan_prices_tenant_idx"
  on "better_supabase"."subscription_plan_prices" ("tenant_id");

alter table "better_supabase"."subscription_plan_prices"
  enable row level security;

revoke all on "better_supabase"."subscription_plan_prices" from public, anon, authenticated;

grant select on "better_supabase"."subscription_plan_prices" to authenticated;

grant all on "better_supabase"."subscription_plan_prices" to service_role;

create policy bsb_subscription_plan_prices_read on "better_supabase"."subscription_plan_prices"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('subscriptions.read'))));

-- A customer's subscription. Periods are numbered from the anchor date: period
-- n is [anchor + n intervals, anchor + n + 1 intervals), and -1 is the stub
-- before an aligned anchor. period_no is the next period to bill; next_invoice_date
-- is when it is due to be invoiced (its start when prepaid, its end when postpaid).
create table "better_supabase"."subscriptions" (
  "id"                    uuid        primary key default gen_random_uuid(),
  "tenant_id"             uuid        not null,
  "plan_id"               uuid        not null,
  -- The customer: a registered subject such as a company or contact.
  "party_type" text not null,
  "party_id"              text        not null,
  -- Which invoice party column the customer goes in.
  "party_role" text not null default 'company' constraint bsb_subscriptions_party_role_check
    check ("party_role" in ('company', 'contact')),
  "title"                 text        not null constraint bsb_subscriptions_title_check
    check (length("title") >= 1 and length("title") <= 200),
  "status"                text        not null default 'draft'
    constraint bsb_subscriptions_status_check
    check ("status" in ('draft', 'active', 'paused', 'closed')),
  "currency"              char(3)     not null constraint bsb_subscriptions_currency_check
    check ("currency" ~ '^[A-Z]{3}$'),
  "pricelist"             text        not null default ''
    constraint bsb_subscriptions_pricelist_check check (length("pricelist") <= 100),
  "billing_mode"          text        not null constraint bsb_subscriptions_billing_mode_check
    check ("billing_mode" in ('prepaid', 'postpaid')),
  "interval_unit"         text        not null constraint bsb_subscriptions_interval_unit_check
    check ("interval_unit" in ('week', 'month', 'year')),
  "interval_count"        integer     not null constraint bsb_subscriptions_interval_count_check
    check ("interval_count" >= 1 and "interval_count" <= 120),
  "align_to_period_start" boolean     not null default false,
  "start_date"            date        not null,
  "anchor_date"           date        not null,
  "period_no"             integer     not null default 0,
  -- Service resumes on this day: the next period starts no earlier.
  "resume_from" date,
  "next_invoice_date"     date,
  -- The last day of service, once a termination is dated.
  "end_date" date,
  "paused_at"             timestamptz,
  "resumes_on"            date,
  "closed_at"             timestamptz,
  "close_reason"          text        constraint bsb_subscriptions_close_reason_check
    check ("close_reason" is null or length("close_reason") <= 2000),
  -- A failed charge sets the flag and the run skips the subscription until it is cleared.
  "in_exception" boolean not null default false,
  "exception_reason"      text,
  "exception_at"          timestamptz,
  -- Charge a saved payment method for each invoice (see the TypeScript collect()).
  "autopay" boolean not null default false,
  "customer_ref"          text        constraint bsb_subscriptions_customer_ref_check
    check ("customer_ref" is null or length("customer_ref") <= 200),
  "payment_method_ref"    text        constraint bsb_subscriptions_payment_method_ref_check
    check ("payment_method_ref" is null or length("payment_method_ref") <= 200),
  "mandate_ref"           text        constraint bsb_subscriptions_mandate_ref_check
    check ("mandate_ref" is null or length("mandate_ref") <= 200),
  "metadata"              jsonb       not null default '{}'::jsonb,
  "created_by"            uuid,
  "created_at"            timestamptz not null default now(),
  "updated_at"            timestamptz not null default now(),
  foreign key ("tenant_id", "plan_id")
    references "better_supabase"."subscription_plans" ("tenant_id", "id") on delete restrict,
  unique ("tenant_id", "id"),
  constraint bsb_subscriptions_check check ("end_date" is null or "end_date" >= "start_date"),
  constraint bsb_subscriptions_check1 check ("status" <> 'closed' or "closed_at" is not null)
);

create index "subscriptions_due_idx"
  on "better_supabase"."subscriptions" ("tenant_id", "next_invoice_date")
  where "status" = 'active';

create index "subscriptions_party_idx"
  on "better_supabase"."subscriptions" ("tenant_id", "party_type", "party_id");

create index "subscriptions_plan_idx" on "better_supabase"."subscriptions" ("tenant_id", "plan_id");

alter table "better_supabase"."subscriptions"
  enable row level security;

revoke all on "better_supabase"."subscriptions" from public, anon, authenticated;

grant select on "better_supabase"."subscriptions" to authenticated;

grant all on "better_supabase"."subscriptions" to service_role;

create policy bsb_subscriptions_read on "better_supabase"."subscriptions"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('subscriptions.read'))));

-- What a subscription charges each period: the plan line and add-ons. A line
-- bills for the days it overlaps a period; the price is copied at the start.
create table "better_supabase"."subscription_lines" (
  "id"              uuid        primary key default gen_random_uuid(),
  "tenant_id"       uuid        not null,
  "subscription_id" uuid        not null references "better_supabase"."subscriptions" ("id")
    on delete cascade,
  "kind"            text        not null default 'addon'
    constraint bsb_subscription_lines_kind_check check ("kind" in ('plan', 'addon')),
  "description"     text        not null constraint bsb_subscription_lines_description_check
    check (length("description") >= 1 and length("description") <= 500),
  "quantity"        numeric     not null default 1 constraint bsb_subscription_lines_quantity_check
    check ("quantity" > 0),
  "unit_price"      bigint      not null default 0
    constraint bsb_subscription_lines_unit_price_check check ("unit_price" >= 0),
  "starts_on"       date        not null,
  "ends_on"         date,
  "created_at"      timestamptz not null default now(),
  constraint bsb_subscription_lines_check check ("ends_on" is null or "ends_on" >= "starts_on")
);

create index "subscription_lines_subscription_idx"
  on "better_supabase"."subscription_lines" ("subscription_id", "starts_on");

create index "subscription_lines_tenant_idx" on "better_supabase"."subscription_lines" ("tenant_id");

alter table "better_supabase"."subscription_lines"
  enable row level security;

revoke all on "better_supabase"."subscription_lines" from public, anon, authenticated;

grant select on "better_supabase"."subscription_lines" to authenticated;

grant all on "better_supabase"."subscription_lines" to service_role;

create policy bsb_subscription_lines_read on "better_supabase"."subscription_lines"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('subscriptions.read'))));

-- One row per billed period, so a period is invoiced once however often the
-- run repeats. amount is the invoice total; recurring_amount the price of the
-- subscription's lines alone, which an index correction works from.
create table "better_supabase"."subscription_periods" (
  "id"               uuid        primary key default gen_random_uuid(),
  "tenant_id"        uuid        not null,
  "subscription_id"  uuid        not null references "better_supabase"."subscriptions" ("id")
    on delete cascade,
  "period_no"        integer     not null,
  "period_start"     date        not null,
  "period_end"       date        not null,
  "nominal_days"     integer     not null constraint bsb_subscription_periods_nominal_days_check
    check ("nominal_days" > 0),
  -- Null for a period with nothing to charge.
  "invoice_id" uuid,
  "recurring_amount" bigint      not null default 0
    constraint bsb_subscription_periods_recurring_amount_check check ("recurring_amount" >= 0),
  "amount"           bigint      not null default 0 constraint bsb_subscription_periods_amount_check
    check ("amount" >= 0),
  "currency"         char(3)     not null,
  "invoiced_on"      date        not null,
  "charge_status"    text        not null default 'none'
    constraint bsb_subscription_periods_charge_status_check
    check ("charge_status" in ('none', 'pending', 'retry', 'succeeded', 'failed', 'reversed')),
  "attempts"         integer     not null default 0
    constraint bsb_subscription_periods_attempts_check check ("attempts" >= 0),
  "next_attempt_at"  timestamptz,
  "payment_ref"      text,
  "failure_reason"   text,
  "paid_at"          timestamptz,
  "created_at"       timestamptz not null default now(),
  unique ("subscription_id", "period_no"),
  constraint bsb_subscription_periods_check check ("period_end" > "period_start")
);

create index "subscription_periods_tenant_idx"
  on "better_supabase"."subscription_periods" ("tenant_id", "charge_status", "next_attempt_at");

create index "subscription_periods_invoice_idx"
  on "better_supabase"."subscription_periods" ("invoice_id")
  where "invoice_id" is not null;

alter table "better_supabase"."subscription_periods"
  enable row level security;

revoke all on "better_supabase"."subscription_periods" from public, anon, authenticated;

grant select on "better_supabase"."subscription_periods" to authenticated;

grant all on "better_supabase"."subscription_periods" to service_role;

create policy bsb_subscription_periods_read on "better_supabase"."subscription_periods"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('subscriptions.read'))));

-- The history of a subscription: created, renewed, expanded, paused, resumed,
-- closed, charge failed and the rest. Rows are only ever added.
create table "better_supabase"."subscription_events" (
  "id"              uuid        primary key default gen_random_uuid(),
  "tenant_id"       uuid        not null,
  "subscription_id" uuid        not null references "better_supabase"."subscriptions" ("id")
    on delete cascade,
  "type"            text        not null constraint bsb_subscription_events_type_check
    check ("type" ~ '^[a-z][a-z_]{0,60}$'),
  "data"            jsonb       not null default '{}'::jsonb,
  "actor_id"        uuid,
  "occurred_at"     timestamptz not null default clock_timestamp()
);

create index "subscription_events_subscription_idx"
  on "better_supabase"."subscription_events" ("subscription_id", "occurred_at");

create index "subscription_events_tenant_idx"
  on "better_supabase"."subscription_events" ("tenant_id", "type");

alter table "better_supabase"."subscription_events"
  enable row level security;

revoke all on "better_supabase"."subscription_events" from public, anon, authenticated;

grant select on "better_supabase"."subscription_events" to authenticated;

grant all on "better_supabase"."subscription_events" to service_role;

create policy bsb_subscription_events_read on "better_supabase"."subscription_events"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('subscriptions.read'))));

-- Every change to a live subscription, typed and dated: a price, a quantity, a
-- line added or removed, a plan switch, a termination, an upsell or an index
-- correction. A change effective later stays scheduled until a run reaches it.
create table "better_supabase"."subscription_changes" (
  "id"              uuid        primary key default gen_random_uuid(),
  "tenant_id"       uuid        not null,
  "subscription_id" uuid        not null references "better_supabase"."subscriptions" ("id")
    on delete cascade,
  "kind"            text        not null constraint bsb_subscription_changes_kind_check
    check
    ("kind" in ('price', 'quantity', 'add_line', 'remove_line', 'plan', 'termination', 'upsell',
    'index_correction')),
  "effective_on"    date        not null,
  "status"          text        not null default 'applied'
    constraint bsb_subscription_changes_status_check
    check ("status" in ('scheduled', 'applied', 'cancelled')),
  "payload"         jsonb       not null default '{}'::jsonb,
  -- What an upsell charged at once.
  "amount" bigint not null default 0 constraint bsb_subscription_changes_amount_check
    check ("amount" >= 0),
  "invoice_id"      uuid,
  -- The period whose invoice carries an index correction's lines.
  "billed_period_id" uuid references "better_supabase"."subscription_periods" ("id") on delete
    set null,
  "created_by"      uuid,
  "created_at"      timestamptz not null default now(),
  "applied_at"      timestamptz
);

create index "subscription_changes_subscription_idx"
  on "better_supabase"."subscription_changes" ("subscription_id", "effective_on");

create index "subscription_changes_tenant_idx"
  on "better_supabase"."subscription_changes" ("tenant_id", "status");

create index "subscription_changes_period_idx"
  on "better_supabase"."subscription_changes" ("billed_period_id")
  where "billed_period_id" is not null;

alter table "better_supabase"."subscription_changes"
  enable row level security;

revoke all on "better_supabase"."subscription_changes" from public, anon, authenticated;

grant select on "better_supabase"."subscription_changes" to authenticated;

grant all on "better_supabase"."subscription_changes" to service_role;

create policy bsb_subscription_changes_read on "better_supabase"."subscription_changes"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('subscriptions.read'))));

-- Creates or updates a plan. item: { id (to update), code, name, description,
-- currency, price (minor units per period), intervalUnit (week, month, year),
-- intervalCount, billingMode (prepaid, postpaid), alignToPeriodStart, graceDays,
-- closeAfterDays, termsDays, active, metadata, expectedVersion (the plan's
-- updatedAt as the caller read it, for an update) }. A plan change never touches
-- subscriptions that already run: their lines copied the price.
create or replace function "better_supabase"."save_subscription_plan" (
  tenant uuid,
  item   jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(save_subscription_plan.item, '{}'::jsonb);
  v_id uuid := nullif(v_item ->> 'id', '')::uuid;
  v_row "better_supabase"."subscription_plans"%rowtype;
  v_created boolean := false;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_subscription_plan.tenant, 'subscriptions.manage'), false)) then
    raise exception 'not allowed to manage subscriptions' using errcode = '42501', hint = 'SUBSCRIPTIONS_FORBIDDEN';
  end if;
  if v_id is null then
    insert into "better_supabase"."subscription_plans" ("tenant_id", "code", "name", "currency", "price")
    values (save_subscription_plan.tenant, lower(trim(v_item ->> 'code')), trim(v_item ->> 'name'), v_item ->> 'currency', coalesce((v_item ->> 'price')::bigint, 0))
    returning * into v_row;
    v_created := true;
  else
    select * into v_row from "better_supabase"."subscription_plans" x where x."id" = v_id and x."tenant_id" = save_subscription_plan.tenant for update;
    if not found then
      raise exception 'no such subscription plan' using errcode = 'P0002', hint = 'SUBSCRIPTION_PLAN_NOT_FOUND';
    end if;
    -- expectedVersion is the updatedAt the caller read.
    if v_item ? 'expectedVersion' and v_row."updated_at" is distinct from (v_item ->> 'expectedVersion')::timestamptz then
      raise exception 'the subscription plan changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
  end if;
  update "better_supabase"."subscription_plans" x set
      "code" = coalesce(lower(nullif(trim(v_item ->> 'code'), '')), x."code"),
      "name" = coalesce(nullif(trim(v_item ->> 'name'), ''), x."name"),
      "description" = case when v_item ? 'description' then nullif(v_item ->> 'description', '') else x."description" end,
      "currency" = coalesce(v_item ->> 'currency', x."currency"),
      "price" = coalesce((v_item ->> 'price')::bigint, x."price"),
      "interval_unit" = coalesce(v_item ->> 'intervalUnit', x."interval_unit"),
      "interval_count" = coalesce((v_item ->> 'intervalCount')::integer, x."interval_count"),
      "billing_mode" = coalesce(v_item ->> 'billingMode', x."billing_mode"),
      "align_to_period_start" = coalesce((v_item ->> 'alignToPeriodStart')::boolean, x."align_to_period_start"),
      "grace_days" = coalesce((v_item ->> 'graceDays')::integer, x."grace_days"),
      "close_after_days" = case when v_item ? 'closeAfterDays' then (v_item ->> 'closeAfterDays')::integer else x."close_after_days" end,
      "terms_days" = case when v_item ? 'termsDays' then (v_item ->> 'termsDays')::integer else x."terms_days" end,
      "active" = coalesce((v_item ->> 'active')::boolean, x."active"),
      "metadata" = coalesce(v_item -> 'metadata', x."metadata"),
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if v_created then
    perform "better_supabase".emit_event(
    'subscription_plan.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'code', v_row."code", 'intervalUnit', v_row."interval_unit", 'intervalCount', v_row."interval_count", 'billingMode', v_row."billing_mode", 'currency', v_row."currency", 'price', v_row."price"::text, 'active', v_row."active"),
    'subscription-plans/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription_plan.created',
    category => 'billing',
    target_type => 'subscription_plan',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'created a subscription plan',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'code', v_row."code", 'intervalUnit', v_row."interval_unit", 'intervalCount', v_row."interval_count", 'billingMode', v_row."billing_mode", 'currency', v_row."currency", 'price', v_row."price"::text, 'active', v_row."active")
  );
  else
    perform "better_supabase".emit_event(
    'subscription_plan.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'code', v_row."code", 'intervalUnit', v_row."interval_unit", 'intervalCount', v_row."interval_count", 'billingMode', v_row."billing_mode", 'currency', v_row."currency", 'price', v_row."price"::text, 'active', v_row."active"),
    'subscription-plans/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription_plan.updated',
    category => 'billing',
    target_type => 'subscription_plan',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'updated a subscription plan',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'code', v_row."code", 'intervalUnit', v_row."interval_unit", 'intervalCount', v_row."interval_count", 'billingMode', v_row."billing_mode", 'currency', v_row."currency", 'price', v_row."price"::text, 'active', v_row."active")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name",
      'description', v_row."description", 'currency', v_row."currency", 'price', v_row."price"::text, 'intervalUnit', v_row."interval_unit",
      'intervalCount', v_row."interval_count", 'billingMode', v_row."billing_mode", 'alignToPeriodStart', v_row."align_to_period_start",
      'graceDays', v_row."grace_days", 'closeAfterDays', v_row."close_after_days", 'termsDays', v_row."terms_days", 'active', v_row."active",
      'prices', coalesce((select jsonb_agg(jsonb_build_object('pricelist', y."pricelist", 'currency', y."currency", 'price', y."price"::text) order by y."pricelist", y."currency")
        from "better_supabase"."subscription_plan_prices" y where y."plan_id" = v_row."id"), '[]'::jsonb),
      'metadata', v_row."metadata", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when unique_violation then
    raise exception 'a plan code is used once per organization' using errcode = '22023', hint = 'SUBSCRIPTION_PLAN_INVALID';
  when invalid_text_representation or numeric_value_out_of_range or check_violation or not_null_violation then
    raise exception 'a plan needs a lowercase code, a name, a currency code, a price of zero or more and a period of weeks, months or years' using errcode = '22023', hint = 'SUBSCRIPTION_PLAN_INVALID';
end;
$$;

revoke execute on function "better_supabase"."save_subscription_plan"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."save_subscription_plan"(uuid, jsonb)
  to authenticated, service_role;

-- Sets a plan's recurring price in one pricelist and currency. The pricelist
-- '' is the plan's own price list for other currencies.
create or replace function "better_supabase"."set_subscription_plan_price" (
  plan_id   uuid,
  pricelist text,
  currency  text,
  price     bigint
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_plan "better_supabase"."subscription_plans"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_plan from "better_supabase"."subscription_plans" x where x."id" = set_subscription_plan_price.plan_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_plan."tenant_id", 'subscriptions.manage'), false)) then
    raise exception 'no such subscription plan you can manage' using errcode = 'P0002', hint = 'SUBSCRIPTION_PLAN_NOT_FOUND';
  end if;
  insert into "better_supabase"."subscription_plan_prices" ("tenant_id", "plan_id", "pricelist", "currency", "price")
  values (v_plan."tenant_id", v_plan."id", coalesce(trim(set_subscription_plan_price.pricelist), ''), upper(set_subscription_plan_price.currency), set_subscription_plan_price.price)
  on conflict ("plan_id", "pricelist", "currency") do update
    set "price" = excluded."price", "updated_at" = now();
  select * into v_plan from "better_supabase"."subscription_plans" x where x."id" = v_plan."id";
  return jsonb_build_object('id', v_plan."id", 'organizationId', v_plan."tenant_id", 'code', v_plan."code", 'name', v_plan."name",
      'description', v_plan."description", 'currency', v_plan."currency", 'price', v_plan."price"::text, 'intervalUnit', v_plan."interval_unit",
      'intervalCount', v_plan."interval_count", 'billingMode', v_plan."billing_mode", 'alignToPeriodStart', v_plan."align_to_period_start",
      'graceDays', v_plan."grace_days", 'closeAfterDays', v_plan."close_after_days", 'termsDays', v_plan."terms_days", 'active', v_plan."active",
      'prices', coalesce((select jsonb_agg(jsonb_build_object('pricelist', y."pricelist", 'currency', y."currency", 'price', y."price"::text) order by y."pricelist", y."currency")
        from "better_supabase"."subscription_plan_prices" y where y."plan_id" = v_plan."id"), '[]'::jsonb),
      'metadata', v_plan."metadata", 'createdAt', v_plan."created_at", 'updatedAt', v_plan."updated_at");
exception
  when check_violation or invalid_text_representation or numeric_value_out_of_range or not_null_violation then
    raise exception 'a price is zero or more, in a currency code' using errcode = '22023', hint = 'SUBSCRIPTION_PLAN_INVALID';
end;
$$;

revoke execute
  on function "better_supabase"."set_subscription_plan_price"(uuid, text, text, bigint)
  from public, anon;

grant execute
  on function "better_supabase"."set_subscription_plan_price"(uuid, text, text, bigint)
  to authenticated, service_role;

create or replace function "better_supabase"."list_subscription_plans" (
  tenant           uuid,
  include_inactive boolean default false
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_subscription_plans.tenant, 'subscriptions.read'), false)) then
    raise exception 'not allowed to read subscriptions' using errcode = '42501', hint = 'SUBSCRIPTIONS_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name",
      'description', x."description", 'currency', x."currency", 'price', x."price"::text, 'intervalUnit', x."interval_unit",
      'intervalCount', x."interval_count", 'billingMode', x."billing_mode", 'alignToPeriodStart', x."align_to_period_start",
      'graceDays', x."grace_days", 'closeAfterDays', x."close_after_days", 'termsDays', x."terms_days", 'active', x."active",
      'prices', coalesce((select jsonb_agg(jsonb_build_object('pricelist', y."pricelist", 'currency', y."currency", 'price', y."price"::text) order by y."pricelist", y."currency")
        from "better_supabase"."subscription_plan_prices" y where y."plan_id" = x."id"), '[]'::jsonb),
      'metadata', x."metadata", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."code"), '[]'::jsonb)
    from "better_supabase"."subscription_plans" x
    where x."tenant_id" = list_subscription_plans.tenant
      and (coalesce(list_subscription_plans.include_inactive, false) or x."active")
  );
end;
$$;

revoke execute
  on function "better_supabase"."list_subscription_plans"(uuid, boolean)
  from public, anon;

grant execute
  on function "better_supabase"."list_subscription_plans"(uuid, boolean)
  to authenticated, service_role;

-- Creates a draft subscription to a plan for a party and copies the plan's
-- price into its first line. options: title, startDate, quantity, pricelist,
-- currency, partyRole (company or contact, the invoice column the customer
-- goes in), autopay, customerRef, paymentMethodRef, mandateRef, metadata,
-- endDate and addons ([{ description, quantity, unitPrice }]).

create or replace function "better_supabase"."create_subscription" (
  tenant     uuid,
  plan_id    uuid,
  party_type text,
  party_id   text,
  options    jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_options jsonb := coalesce(create_subscription.options, '{}'::jsonb);
  v_plan "better_supabase"."subscription_plans"%rowtype;
  v_row "better_supabase"."subscriptions"%rowtype;
  v_start date := coalesce((v_options ->> 'startDate')::date, current_date);
  v_currency text;
  v_pricelist text := coalesce(trim(v_options ->> 'pricelist'), '');
  v_price bigint;
  v_anchor date;
  v_addon jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_subscription.tenant, 'subscriptions.manage'), false)) then
    raise exception 'not allowed to manage subscriptions' using errcode = '42501', hint = 'SUBSCRIPTIONS_FORBIDDEN';
  end if;
  select * into v_plan from "better_supabase"."subscription_plans" x
    where x."id" = create_subscription.plan_id and x."tenant_id" = create_subscription.tenant and x."active";
  if not found then
    raise exception 'the plan is unknown, inactive or not in this organization' using errcode = '22023', hint = 'SUBSCRIPTION_PLAN_INVALID';
  end if;
  if create_subscription.party_type is null or create_subscription.party_id is null
    or not (case create_subscription.party_type
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."custom_object_records")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (create_subscription.party_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (create_subscription.party_id)::uuid and s."id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (create_subscription.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (create_subscription.party_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = (create_subscription.party_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (create_subscription.party_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_subscription.tenant::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"(create_subscription.party_type, create_subscription.party_id, 'read')) then
    raise exception 'the customer is unknown or not in this organization' using errcode = '22023', hint = 'SUBSCRIPTION_PARTY_INVALID';
  end if;
  v_currency := upper(coalesce(v_options ->> 'currency', v_plan."currency"));
  select y."price" into v_price from "better_supabase"."subscription_plan_prices" y
    where y."plan_id" = v_plan."id" and y."pricelist" = v_pricelist and y."currency" = v_currency;
  if v_price is null then
    if v_currency <> v_plan."currency" then
      raise exception 'the plan has no price in this currency; set one with set_subscription_plan_price' using errcode = '22023', hint = 'SUBSCRIPTION_PRICE_MISSING';
    end if;
    v_price := v_plan."price";
  end if;
  v_anchor := "better_supabase"."subscription_anchor"(v_start, v_plan."interval_unit", v_plan."align_to_period_start");
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_subscription_create"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using create_subscription.tenant, create_subscription.plan_id;
    end if;
  end;
  insert into "better_supabase"."subscriptions" ("tenant_id", "plan_id", "party_type", "party_id", "party_role", "title", "currency", "pricelist",
    "billing_mode", "interval_unit", "interval_count", "align_to_period_start", "start_date", "anchor_date", "period_no", "end_date",
    "autopay", "customer_ref", "payment_method_ref", "mandate_ref", "metadata", "created_by")
  values (create_subscription.tenant, v_plan."id", create_subscription.party_type, create_subscription.party_id, coalesce(v_options ->> 'partyRole', 'company'),
    coalesce(nullif(trim(v_options ->> 'title'), ''), left(v_plan."name", 190)), v_currency, v_pricelist,
    v_plan."billing_mode", v_plan."interval_unit", v_plan."interval_count", v_plan."align_to_period_start", v_start, v_anchor,
    case when v_anchor > v_start then -1 else 0 end, (v_options ->> 'endDate')::date,
    coalesce((v_options ->> 'autopay')::boolean, false), nullif(v_options ->> 'customerRef', ''), nullif(v_options ->> 'paymentMethodRef', ''), nullif(v_options ->> 'mandateRef', ''),
    coalesce(v_options -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_row;
  insert into "better_supabase"."subscription_lines" ("tenant_id", "subscription_id", "kind", "description", "quantity", "unit_price", "starts_on")
  values (v_row."tenant_id", v_row."id", 'plan', v_plan."name", coalesce((v_options ->> 'quantity')::numeric, 1), v_price, v_start);
  for v_addon in select a.value from jsonb_array_elements(coalesce(v_options -> 'addons', '[]'::jsonb)) a loop
    insert into "better_supabase"."subscription_lines" ("tenant_id", "subscription_id", "kind", "description", "quantity", "unit_price", "starts_on")
    values (v_row."tenant_id", v_row."id", 'addon', trim(v_addon ->> 'description'), coalesce((v_addon ->> 'quantity')::numeric, 1), (v_addon ->> 'unitPrice')::bigint, v_start);
  end loop;
  insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_row."tenant_id", v_row."id", 'created', jsonb_build_object('planId', v_plan."id"), auth.uid());
    perform "better_supabase".emit_event(
    'subscription.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception"),
    'subscriptions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription.created',
    category => 'billing',
    target_type => 'subscription',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'created a subscription',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_subscription_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'partyType', v_row."party_type",
      'partyId', v_row."party_id", 'partyRole', v_row."party_role", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency",
      'pricelist', v_row."pricelist", 'billingMode', v_row."billing_mode", 'intervalUnit', v_row."interval_unit", 'intervalCount', v_row."interval_count",
      'alignToPeriodStart', v_row."align_to_period_start", 'startDate', v_row."start_date", 'anchorDate', v_row."anchor_date", 'periodNo', v_row."period_no",
      'nextInvoiceDate', v_row."next_invoice_date", 'endDate', v_row."end_date", 'pausedAt', v_row."paused_at", 'resumesOn', v_row."resumes_on",
      'closedAt', v_row."closed_at", 'closeReason', v_row."close_reason", 'inException', v_row."in_exception", 'exceptionReason', v_row."exception_reason",
      'exceptionSince', v_row."exception_at", 'autopay', v_row."autopay", 'customerRef', v_row."customer_ref", 'paymentMethodRef', v_row."payment_method_ref",
      'mandateRef', v_row."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = v_row."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format or check_violation or not_null_violation then
    raise exception 'a subscription needs a plan, a customer, valid dates, a quantity above zero and add-on prices of zero or more' using errcode = '22023', hint = 'SUBSCRIPTION_INVALID';
end;
$$;

revoke execute
  on function "better_supabase"."create_subscription"(uuid, uuid, text, text, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."create_subscription"(uuid, uuid, text, text, jsonb)
  to authenticated, service_role;

-- Starts a draft: its first period is due from start_date (or from on, which
-- moves the start).
create or replace function "better_supabase"."activate_subscription" (
  subscription_id uuid,
  on_date         date default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."subscriptions"%rowtype;
  v_start date;
  v_anchor date;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = activate_subscription.subscription_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.manage'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft subscription can be activated' using errcode = 'PT409', hint = 'SUBSCRIPTION_STATUS_INVALID';
  end if;
  v_start := coalesce(activate_subscription.on_date, v_row."start_date");
  v_anchor := "better_supabase"."subscription_anchor"(v_start, v_row."interval_unit", v_row."align_to_period_start");
  update "better_supabase"."subscriptions" x set "status" = 'active', "start_date" = v_start, "anchor_date" = v_anchor,
      "period_no" = case when v_anchor > v_start then -1 else 0 end, "updated_at" = now()
    where x."id" = v_row."id";
  update "better_supabase"."subscription_lines" y set "starts_on" = v_start
    where y."subscription_id" = v_row."id" and y."starts_on" = v_row."start_date";
  perform "better_supabase"."subscription_refresh"(v_row."id");
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = v_row."id";
  insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_row."tenant_id", v_row."id", 'activated', jsonb_build_object('startDate', v_row."start_date"), auth.uid());
    perform "better_supabase".emit_event(
    'subscription.activated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception"),
    'subscriptions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription.activated',
    category => 'billing',
    target_type => 'subscription',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'activated a subscription',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'partyType', v_row."party_type",
      'partyId', v_row."party_id", 'partyRole', v_row."party_role", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency",
      'pricelist', v_row."pricelist", 'billingMode', v_row."billing_mode", 'intervalUnit', v_row."interval_unit", 'intervalCount', v_row."interval_count",
      'alignToPeriodStart', v_row."align_to_period_start", 'startDate', v_row."start_date", 'anchorDate', v_row."anchor_date", 'periodNo', v_row."period_no",
      'nextInvoiceDate', v_row."next_invoice_date", 'endDate', v_row."end_date", 'pausedAt', v_row."paused_at", 'resumesOn', v_row."resumes_on",
      'closedAt', v_row."closed_at", 'closeReason', v_row."close_reason", 'inException', v_row."in_exception", 'exceptionReason', v_row."exception_reason",
      'exceptionSince', v_row."exception_at", 'autopay', v_row."autopay", 'customerRef', v_row."customer_ref", 'paymentMethodRef', v_row."payment_method_ref",
      'mandateRef', v_row."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = v_row."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute on function "better_supabase"."activate_subscription"(uuid, date) from public, anon;

grant execute
  on function "better_supabase"."activate_subscription"(uuid, date)
  to authenticated, service_role;

-- Stops the billing run for a subscription. It bills nothing while paused;
-- on_date says when it resumes, for the record.
create or replace function "better_supabase"."pause_subscription" (
  subscription_id uuid,
  resume_on       date default null,
  reason          text default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."subscriptions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = pause_subscription.subscription_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.manage'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active subscription can be paused' using errcode = 'PT409', hint = 'SUBSCRIPTION_STATUS_INVALID';
  end if;
  update "better_supabase"."subscriptions" x set "status" = 'paused', "paused_at" = now(), "resumes_on" = pause_subscription.resume_on, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_row."tenant_id", v_row."id", 'paused', jsonb_strip_nulls(jsonb_build_object('resumeOn', pause_subscription.resume_on, 'reason', nullif(trim(pause_subscription.reason), ''))), auth.uid());
    perform "better_supabase".emit_event(
    'subscription.paused',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception"),
    'subscriptions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription.paused',
    category => 'billing',
    target_type => 'subscription',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'paused a subscription',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'partyType', v_row."party_type",
      'partyId', v_row."party_id", 'partyRole', v_row."party_role", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency",
      'pricelist', v_row."pricelist", 'billingMode', v_row."billing_mode", 'intervalUnit', v_row."interval_unit", 'intervalCount', v_row."interval_count",
      'alignToPeriodStart', v_row."align_to_period_start", 'startDate', v_row."start_date", 'anchorDate', v_row."anchor_date", 'periodNo', v_row."period_no",
      'nextInvoiceDate', v_row."next_invoice_date", 'endDate', v_row."end_date", 'pausedAt', v_row."paused_at", 'resumesOn', v_row."resumes_on",
      'closedAt', v_row."closed_at", 'closeReason', v_row."close_reason", 'inException', v_row."in_exception", 'exceptionReason', v_row."exception_reason",
      'exceptionSince', v_row."exception_at", 'autopay', v_row."autopay", 'customerRef', v_row."customer_ref", 'paymentMethodRef', v_row."payment_method_ref",
      'mandateRef', v_row."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = v_row."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."pause_subscription"(uuid, date, text)
  from public, anon;

grant execute
  on function "better_supabase"."pause_subscription"(uuid, date, text)
  to authenticated, service_role;

-- Resumes a paused subscription: billing continues from on_date (today by
-- default). The days between the last billed period and then are not billed.
create or replace function "better_supabase"."resume_subscription" (
  subscription_id uuid,
  on_date         date default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."subscriptions"%rowtype;
  v_from date := coalesce(resume_subscription.on_date, current_date);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = resume_subscription.subscription_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.manage'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  if v_row."status" <> 'paused' then
    raise exception 'only a paused subscription can be resumed' using errcode = 'PT409', hint = 'SUBSCRIPTION_STATUS_INVALID';
  end if;
  update "better_supabase"."subscriptions" x set "status" = 'active', "paused_at" = null, "resumes_on" = null,
      "resume_from" = v_from, "updated_at" = now()
    where x."id" = v_row."id";
  perform "better_supabase"."subscription_refresh"(v_row."id");
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = v_row."id";
  insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_row."tenant_id", v_row."id", 'resumed', jsonb_build_object('resumeFrom', v_from), auth.uid());
    perform "better_supabase".emit_event(
    'subscription.resumed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception"),
    'subscriptions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription.resumed',
    category => 'billing',
    target_type => 'subscription',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'resumed a subscription',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'partyType', v_row."party_type",
      'partyId', v_row."party_id", 'partyRole', v_row."party_role", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency",
      'pricelist', v_row."pricelist", 'billingMode', v_row."billing_mode", 'intervalUnit', v_row."interval_unit", 'intervalCount', v_row."interval_count",
      'alignToPeriodStart', v_row."align_to_period_start", 'startDate', v_row."start_date", 'anchorDate', v_row."anchor_date", 'periodNo', v_row."period_no",
      'nextInvoiceDate', v_row."next_invoice_date", 'endDate', v_row."end_date", 'pausedAt', v_row."paused_at", 'resumesOn', v_row."resumes_on",
      'closedAt', v_row."closed_at", 'closeReason', v_row."close_reason", 'inException', v_row."in_exception", 'exceptionReason', v_row."exception_reason",
      'exceptionSince', v_row."exception_at", 'autopay', v_row."autopay", 'customerRef', v_row."customer_ref", 'paymentMethodRef', v_row."payment_method_ref",
      'mandateRef', v_row."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = v_row."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute on function "better_supabase"."resume_subscription"(uuid, date) from public, anon;

grant execute
  on function "better_supabase"."resume_subscription"(uuid, date)
  to authenticated, service_role;

-- Dates the end of the subscription: end_date is its last day of service. The
-- billing run invoices the full periods up to it and a prorated final period,
-- then closes it. A dated termination refuses later price and line changes.
create or replace function "better_supabase"."terminate_subscription" (
  subscription_id uuid,
  end_date        date,
  reason          text default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."subscriptions"%rowtype;
  v_change "better_supabase"."subscription_changes"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = terminate_subscription.subscription_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.manage'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  if v_row."status" not in ('active', 'paused') then
    raise exception 'only an active or paused subscription can be terminated' using errcode = 'PT409', hint = 'SUBSCRIPTION_STATUS_INVALID';
  end if;
  if terminate_subscription.end_date is null or terminate_subscription.end_date < v_row."start_date" then
    raise exception 'the last day of service is on or after the start date' using errcode = '22023', hint = 'SUBSCRIPTION_END_INVALID';
  end if;
  update "better_supabase"."subscription_changes" y set "status" = 'cancelled' where y."subscription_id" = v_row."id" and y."kind" = 'termination' and y."status" = 'applied';
  update "better_supabase"."subscriptions" x set "end_date" = terminate_subscription.end_date, "close_reason" = nullif(trim(terminate_subscription.reason), ''), "updated_at" = now()
    where x."id" = v_row."id";
  insert into "better_supabase"."subscription_changes" ("tenant_id", "subscription_id", "kind", "effective_on", "status", "payload", "created_by", "applied_at")
  values (v_row."tenant_id", v_row."id", 'termination', terminate_subscription.end_date, 'applied',
    jsonb_strip_nulls(jsonb_build_object('endDate', terminate_subscription.end_date, 'reason', nullif(trim(terminate_subscription.reason), ''))), auth.uid(), now())
  returning * into v_change;
  perform "better_supabase"."subscription_refresh"(v_row."id");
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = v_row."id";
  insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_row."tenant_id", v_row."id", 'end_scheduled', jsonb_build_object('endDate', terminate_subscription.end_date), auth.uid());
    perform "better_supabase".emit_event(
    'subscription.end_scheduled',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'changeId', v_change."id", 'kind', 'termination', 'effectiveOn', terminate_subscription.end_date, 'amount', '0', 'currency', v_row."currency"),
    'subscriptions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription.end_scheduled',
    category => 'billing',
    target_type => 'subscription',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'dated the end of a subscription',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'changeId', v_change."id", 'kind', 'termination', 'effectiveOn', terminate_subscription.end_date, 'amount', '0', 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'partyType', v_row."party_type",
      'partyId', v_row."party_id", 'partyRole', v_row."party_role", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency",
      'pricelist', v_row."pricelist", 'billingMode', v_row."billing_mode", 'intervalUnit', v_row."interval_unit", 'intervalCount', v_row."interval_count",
      'alignToPeriodStart', v_row."align_to_period_start", 'startDate', v_row."start_date", 'anchorDate', v_row."anchor_date", 'periodNo', v_row."period_no",
      'nextInvoiceDate', v_row."next_invoice_date", 'endDate', v_row."end_date", 'pausedAt', v_row."paused_at", 'resumesOn', v_row."resumes_on",
      'closedAt', v_row."closed_at", 'closeReason', v_row."close_reason", 'inException', v_row."in_exception", 'exceptionReason', v_row."exception_reason",
      'exceptionSince', v_row."exception_at", 'autopay', v_row."autopay", 'customerRef', v_row."customer_ref", 'paymentMethodRef', v_row."payment_method_ref",
      'mandateRef', v_row."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = v_row."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."terminate_subscription"(uuid, date, text)
  from public, anon;

grant execute
  on function "better_supabase"."terminate_subscription"(uuid, date, text)
  to authenticated, service_role;

-- Takes back a dated termination.
create or replace function "better_supabase"."cancel_subscription_termination" (
  subscription_id uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."subscriptions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = cancel_subscription_termination.subscription_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.manage'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  if v_row."status" = 'closed' or v_row."end_date" is null then
    raise exception 'only a subscription with a dated termination that has not closed can take it back' using errcode = 'PT409', hint = 'SUBSCRIPTION_STATUS_INVALID';
  end if;
  update "better_supabase"."subscription_changes" y set "status" = 'cancelled' where y."subscription_id" = v_row."id" and y."kind" = 'termination' and y."status" = 'applied';
  update "better_supabase"."subscriptions" x set "end_date" = null, "close_reason" = null, "updated_at" = now() where x."id" = v_row."id";
  perform "better_supabase"."subscription_refresh"(v_row."id");
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = v_row."id";
  insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_row."tenant_id", v_row."id", 'termination_cancelled', '{}'::jsonb, auth.uid());
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'partyType', v_row."party_type",
      'partyId', v_row."party_id", 'partyRole', v_row."party_role", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency",
      'pricelist', v_row."pricelist", 'billingMode', v_row."billing_mode", 'intervalUnit', v_row."interval_unit", 'intervalCount', v_row."interval_count",
      'alignToPeriodStart', v_row."align_to_period_start", 'startDate', v_row."start_date", 'anchorDate', v_row."anchor_date", 'periodNo', v_row."period_no",
      'nextInvoiceDate', v_row."next_invoice_date", 'endDate', v_row."end_date", 'pausedAt', v_row."paused_at", 'resumesOn', v_row."resumes_on",
      'closedAt', v_row."closed_at", 'closeReason', v_row."close_reason", 'inException', v_row."in_exception", 'exceptionReason', v_row."exception_reason",
      'exceptionSince', v_row."exception_at", 'autopay', v_row."autopay", 'customerRef', v_row."customer_ref", 'paymentMethodRef', v_row."payment_method_ref",
      'mandateRef', v_row."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = v_row."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."cancel_subscription_termination"(uuid)
  from public, anon;

grant execute
  on function "better_supabase"."cancel_subscription_termination"(uuid)
  to authenticated, service_role;

-- Closes a subscription now, with a reason. A subscription must be invoiced up
-- to today before it closes (SUBSCRIPTION_UNBILLED) unless force is set.
create or replace function "better_supabase"."close_subscription" (
  subscription_id uuid,
  reason          text    default null,
  force           boolean default false
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."subscriptions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = close_subscription.subscription_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.manage'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  if v_row."status" = 'closed' then
    raise exception 'the subscription is already closed' using errcode = 'PT409', hint = 'SUBSCRIPTION_STATUS_INVALID';
  end if;
  if v_row."status" = 'active' and v_row."next_invoice_date" is not null and v_row."next_invoice_date" <= current_date
    and not coalesce(close_subscription.force, false) then
    raise exception 'the subscription has periods to invoice; run the billing first or force the close' using errcode = 'PT409', hint = 'SUBSCRIPTION_UNBILLED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_subscription_close"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  update "better_supabase"."subscriptions" x set "status" = 'closed', "closed_at" = now(), "close_reason" = coalesce(nullif(trim(close_subscription.reason), ''), x."close_reason"),
      "next_invoice_date" = null, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_row."tenant_id", v_row."id", 'closed', jsonb_strip_nulls(jsonb_build_object('reason', v_row."close_reason")), auth.uid());
    perform "better_supabase".emit_event(
    'subscription.closed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception"),
    'subscriptions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription.closed',
    category => 'billing',
    target_type => 'subscription',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'closed a subscription',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_subscription_close"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'partyType', v_row."party_type",
      'partyId', v_row."party_id", 'partyRole', v_row."party_role", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency",
      'pricelist', v_row."pricelist", 'billingMode', v_row."billing_mode", 'intervalUnit', v_row."interval_unit", 'intervalCount', v_row."interval_count",
      'alignToPeriodStart', v_row."align_to_period_start", 'startDate', v_row."start_date", 'anchorDate', v_row."anchor_date", 'periodNo', v_row."period_no",
      'nextInvoiceDate', v_row."next_invoice_date", 'endDate', v_row."end_date", 'pausedAt', v_row."paused_at", 'resumesOn', v_row."resumes_on",
      'closedAt', v_row."closed_at", 'closeReason', v_row."close_reason", 'inException', v_row."in_exception", 'exceptionReason', v_row."exception_reason",
      'exceptionSince', v_row."exception_at", 'autopay', v_row."autopay", 'customerRef', v_row."customer_ref", 'paymentMethodRef', v_row."payment_method_ref",
      'mandateRef', v_row."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = v_row."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."close_subscription"(uuid, text, boolean)
  from public, anon;

grant execute
  on function "better_supabase"."close_subscription"(uuid, text, boolean)
  to authenticated, service_role;

-- Renews a running subscription: clears a dated termination or sets a new one
-- (options.endDate), switches to options.planId (the same period length) and,
-- with options.reprice, copies the plan's current price into the plan line.
-- Returns the subscription and the schedule of its next three periods.
create or replace function "better_supabase"."renew_subscription" (
  subscription_id uuid,
  options         jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_options jsonb := coalesce(renew_subscription.options, '{}'::jsonb);
  v_row "better_supabase"."subscriptions"%rowtype;
  v_plan "better_supabase"."subscription_plans"%rowtype;
  v_price bigint;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = renew_subscription.subscription_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.manage'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  if v_row."status" not in ('active', 'paused') then
    raise exception 'only an active or paused subscription can be renewed' using errcode = 'PT409', hint = 'SUBSCRIPTION_STATUS_INVALID';
  end if;
  select * into v_plan from "better_supabase"."subscription_plans" x where x."id" = coalesce(nullif(v_options ->> 'planId', '')::uuid, v_row."plan_id") and x."tenant_id" = v_row."tenant_id";
  if not found or (v_plan."interval_unit", v_plan."interval_count") is distinct from (v_row."interval_unit", v_row."interval_count") then
    raise exception 'a renewal keeps the period length: the plan is unknown or bills in another interval' using errcode = '22023', hint = 'SUBSCRIPTION_PLAN_INVALID';
  end if;
  if v_plan."id" <> v_row."plan_id" or coalesce((v_options ->> 'reprice')::boolean, false) then
    select coalesce((select y."price" from "better_supabase"."subscription_plan_prices" y where y."plan_id" = v_plan."id" and y."pricelist" = v_row."pricelist" and y."currency" = v_row."currency"),
      case when v_plan."currency" = v_row."currency" then v_plan."price" end) into v_price;
    if v_price is null then
      raise exception 'the plan has no price in the subscription''s currency' using errcode = '22023', hint = 'SUBSCRIPTION_PRICE_MISSING';
    end if;
    update "better_supabase"."subscription_lines" y set "unit_price" = v_price, "description" = v_plan."name"
      where y."subscription_id" = v_row."id" and y."kind" = 'plan' and y."ends_on" is null;
  end if;
  update "better_supabase"."subscription_changes" y set "status" = 'cancelled' where y."subscription_id" = v_row."id" and y."kind" = 'termination' and y."status" = 'applied';
  update "better_supabase"."subscriptions" x set "plan_id" = v_plan."id", "end_date" = (v_options ->> 'endDate')::date, "close_reason" = null,
      "billing_mode" = coalesce(v_options ->> 'billingMode', x."billing_mode"), "updated_at" = now()
    where x."id" = v_row."id";
  perform "better_supabase"."subscription_refresh"(v_row."id");
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = v_row."id";
  insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_row."tenant_id", v_row."id", 'renewed', jsonb_strip_nulls(jsonb_build_object('planId', v_row."plan_id", 'endDate', v_row."end_date")), auth.uid());
    perform "better_supabase".emit_event(
    'subscription.renewed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception"),
    'subscriptions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription.renewed',
    category => 'billing',
    target_type => 'subscription',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'renewed a subscription',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'partyType', v_row."party_type",
      'partyId', v_row."party_id", 'partyRole', v_row."party_role", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency",
      'pricelist', v_row."pricelist", 'billingMode', v_row."billing_mode", 'intervalUnit', v_row."interval_unit", 'intervalCount', v_row."interval_count",
      'alignToPeriodStart', v_row."align_to_period_start", 'startDate', v_row."start_date", 'anchorDate', v_row."anchor_date", 'periodNo', v_row."period_no",
      'nextInvoiceDate', v_row."next_invoice_date", 'endDate', v_row."end_date", 'pausedAt', v_row."paused_at", 'resumesOn', v_row."resumes_on",
      'closedAt', v_row."closed_at", 'closeReason', v_row."close_reason", 'inException', v_row."in_exception", 'exceptionReason', v_row."exception_reason",
      'exceptionSince', v_row."exception_at", 'autopay', v_row."autopay", 'customerRef', v_row."customer_ref", 'paymentMethodRef', v_row."payment_method_ref",
      'mandateRef', v_row."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = v_row."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('schedule', "better_supabase"."preview_subscription_schedule"(v_row."id", 3));
exception
  when invalid_text_representation or datetime_field_overflow or invalid_datetime_format or check_violation then
    raise exception 'a renewal takes a plan, an end date and a billing mode that are valid' using errcode = '22023', hint = 'SUBSCRIPTION_INVALID';
end;
$$;

revoke execute on function "better_supabase"."renew_subscription"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."renew_subscription"(uuid, jsonb)
  to authenticated, service_role;

-- Records a change to a live subscription. change: { kind, effectiveOn,
-- lineId, quantity, unitPrice, percentBps, description, planId }, with kind
-- price (a line's unitPrice, or percentBps on every line), quantity (a line's
-- quantity), add_line, remove_line, plan or index_correction (percentBps on
-- every line from effectiveOn, with correction lines for the periods already
-- invoiced since). A change effective later stays scheduled until a billing
-- run reaches it. A subscription with a dated termination refuses all but
-- remove_line (SUBSCRIPTION_TERMINATING).
create or replace function "better_supabase"."change_subscription" (
  subscription_id uuid,
  change          jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_change jsonb := coalesce(change_subscription.change, '{}'::jsonb);
  v_kind text := v_change ->> 'kind';
  v_on date := coalesce((v_change ->> 'effectiveOn')::date, current_date);
  v_row "better_supabase"."subscriptions"%rowtype;
  v_new "better_supabase"."subscription_changes"%rowtype;
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = change_subscription.subscription_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.manage'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  if v_kind is null or v_kind not in ('price', 'quantity', 'add_line', 'remove_line', 'plan', 'index_correction') then
    raise exception 'a change is a price, quantity, add_line, remove_line, plan or index_correction' using errcode = '22023', hint = 'SUBSCRIPTION_CHANGE_INVALID';
  end if;
  if v_row."status" = 'closed' then
    raise exception 'a closed subscription takes no change' using errcode = 'PT409', hint = 'SUBSCRIPTION_STATUS_INVALID';
  end if;
  if v_kind <> 'remove_line' then
  if v_row."end_date" is not null then
    raise exception 'a subscription with a dated termination takes no price or line change; cancel the termination first' using errcode = 'PT409', hint = 'SUBSCRIPTION_TERMINATING';
  end if;
  end if;
  v_status := case when v_on > current_date and v_kind <> 'index_correction' then 'scheduled' else 'applied' end;
  insert into "better_supabase"."subscription_changes" ("tenant_id", "subscription_id", "kind", "effective_on", "status", "payload", "created_by")
  values (v_row."tenant_id", v_row."id", v_kind, v_on, 'scheduled', v_change - 'kind' - 'effectiveOn', auth.uid())
  returning * into v_new;
  if v_status = 'applied' then
    perform "better_supabase"."subscription_apply_change"(v_new."id");
    select * into v_new from "better_supabase"."subscription_changes" y where y."id" = v_new."id";
  end if;
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = v_row."id";
  insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_row."tenant_id", v_row."id", 'changed', jsonb_build_object('changeId', v_new."id", 'kind', v_kind, 'effectiveOn', v_on), auth.uid());
    perform "better_supabase".emit_event(
    'subscription.changed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'changeId', v_new."id", 'kind', v_kind, 'effectiveOn', v_on, 'amount', v_new."amount"::text, 'currency', v_row."currency"),
    'subscriptions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription.changed',
    category => 'billing',
    target_type => 'subscription',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'changed a subscription',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'changeId', v_new."id", 'kind', v_kind, 'effectiveOn', v_on, 'amount', v_new."amount"::text, 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_new."id", 'organizationId', v_new."tenant_id", 'subscriptionId', v_new."subscription_id", 'kind', v_new."kind",
      'effectiveOn', v_new."effective_on", 'status', v_new."status", 'payload', v_new."payload", 'amount', v_new."amount"::text,
      'currency', (select q."currency" from "better_supabase"."subscriptions" q where q."id" = v_new."subscription_id"),
      'invoiceId', v_new."invoice_id", 'createdBy', v_new."created_by", 'createdAt', v_new."created_at", 'appliedAt', v_new."applied_at");
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format or check_violation or not_null_violation then
    raise exception 'a change names valid dates, prices of zero or more, quantities above zero and lines of this subscription' using errcode = '22023', hint = 'SUBSCRIPTION_CHANGE_INVALID';
end;
$$;

revoke execute on function "better_supabase"."change_subscription"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."change_subscription"(uuid, jsonb)
  to authenticated, service_role;

-- Adds a line to a running subscription from on_date (today by default). When
-- a period covering that day is already invoiced, the rest of it is charged
-- at once in proportion to its days; otherwise the next invoice carries it.
-- line: { description, quantity, unitPrice }.
create or replace function "better_supabase"."upsell_subscription" (
  subscription_id uuid,
  line            jsonb,
  on_date         date  default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_line jsonb := coalesce(upsell_subscription.line, '{}'::jsonb);
  v_on date := coalesce(upsell_subscription.on_date, current_date);
  v_row "better_supabase"."subscriptions"%rowtype;
  v_period "better_supabase"."subscription_periods"%rowtype;
  v_new "better_supabase"."subscription_changes"%rowtype;
  v_inserted "better_supabase"."subscription_lines"%rowtype;
  v_days integer;
  v_unit bigint;
  v_invoice record;
  v_invoice_id uuid;
  v_amount bigint := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = upsell_subscription.subscription_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.manage'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active subscription can be upsold' using errcode = 'PT409', hint = 'SUBSCRIPTION_STATUS_INVALID';
  end if;
  if v_row."end_date" is not null then
    raise exception 'a subscription with a dated termination takes no price or line change; cancel the termination first' using errcode = 'PT409', hint = 'SUBSCRIPTION_TERMINATING';
  end if;
  if nullif(trim(v_line ->> 'description'), '') is null or (v_line ->> 'unitPrice') is null then
    raise exception 'an upsell line needs a description and a unit price' using errcode = '22023', hint = 'SUBSCRIPTION_CHANGE_INVALID';
  end if;
  insert into "better_supabase"."subscription_lines" ("tenant_id", "subscription_id", "kind", "description", "quantity", "unit_price", "starts_on")
  values (v_row."tenant_id", v_row."id", 'addon', trim(v_line ->> 'description'), coalesce((v_line ->> 'quantity')::numeric, 1), (v_line ->> 'unitPrice')::bigint, v_on)
  returning * into v_inserted;
  select * into v_period from "better_supabase"."subscription_periods" y
    where y."subscription_id" = v_row."id" and y."invoice_id" is not null and y."period_start" <= v_on and y."period_end" > v_on
    order by y."period_no" desc limit 1;
  if found then
    v_days := v_period."period_end" - v_on;
    v_unit := case when v_days >= v_period."nominal_days" then v_inserted."unit_price"
      else round(v_inserted."unit_price"::numeric * v_days / v_period."nominal_days")::bigint end;
    if v_unit > 0 then
      select * into v_invoice from "better_supabase"."subscription_invoice"(v_row."id",
        jsonb_build_array(jsonb_build_object('description', v_inserted."description" || ' (' || v_days || ' of ' || v_period."nominal_days" || ' days)',
          'quantity', v_inserted."quantity"::text, 'unitAmount', v_unit::text)),
        'Upsell: ' || v_row."title", v_on, true);
      v_amount := v_invoice.total;
      v_invoice_id := v_invoice.invoice_id;
    end if;
  end if;
  insert into "better_supabase"."subscription_changes" ("tenant_id", "subscription_id", "kind", "effective_on", "status", "payload", "amount", "invoice_id", "created_by", "applied_at")
  values (v_row."tenant_id", v_row."id", 'upsell', v_on, 'applied', v_line || jsonb_build_object('lineId', v_inserted."id"), v_amount, v_invoice_id, auth.uid(), now())
  returning * into v_new;
  insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_row."tenant_id", v_row."id", 'expanded', jsonb_build_object('changeId', v_new."id", 'amount', v_amount::text), auth.uid());
    perform "better_supabase".emit_event(
    'subscription.expanded',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'changeId', v_new."id", 'kind', 'upsell', 'effectiveOn', v_on, 'amount', v_amount::text, 'currency', v_row."currency"),
    'subscriptions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription.expanded',
    category => 'billing',
    target_type => 'subscription',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'upsold a subscription',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'changeId', v_new."id", 'kind', 'upsell', 'effectiveOn', v_on, 'amount', v_amount::text, 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_new."id", 'organizationId', v_new."tenant_id", 'subscriptionId', v_new."subscription_id", 'kind', v_new."kind",
      'effectiveOn', v_new."effective_on", 'status', v_new."status", 'payload', v_new."payload", 'amount', v_new."amount"::text,
      'currency', (select q."currency" from "better_supabase"."subscriptions" q where q."id" = v_new."subscription_id"),
      'invoiceId', v_new."invoice_id", 'createdBy', v_new."created_by", 'createdAt', v_new."created_at", 'appliedAt', v_new."applied_at");
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format or check_violation or not_null_violation then
    raise exception 'an upsell line needs a description, a quantity above zero and a price of zero or more' using errcode = '22023', hint = 'SUBSCRIPTION_CHANGE_INVALID';
end;
$$;

revoke execute
  on function "better_supabase"."upsell_subscription"(uuid, jsonb, date)
  from public, anon;

grant execute
  on function "better_supabase"."upsell_subscription"(uuid, jsonb, date)
  to authenticated, service_role;

-- Saves how the customer pays: payment: { customerRef, paymentMethodRef,
-- mandateRef, autopay }. Only the keys present change.
create or replace function "better_supabase"."set_subscription_payment" (
  subscription_id uuid,
  payment         jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_pay jsonb := coalesce(set_subscription_payment.payment, '{}'::jsonb);
  v_row "better_supabase"."subscriptions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = set_subscription_payment.subscription_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.manage'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  update "better_supabase"."subscriptions" x set
      "customer_ref" = case when v_pay ? 'customerRef' then nullif(v_pay ->> 'customerRef', '') else x."customer_ref" end,
      "payment_method_ref" = case when v_pay ? 'paymentMethodRef' then nullif(v_pay ->> 'paymentMethodRef', '') else x."payment_method_ref" end,
      "mandate_ref" = case when v_pay ? 'mandateRef' then nullif(v_pay ->> 'mandateRef', '') else x."mandate_ref" end,
      "autopay" = coalesce((v_pay ->> 'autopay')::boolean, x."autopay"),
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if v_row."autopay" and v_row."customer_ref" is null then
    raise exception 'automatic payment needs the payments provider''s customer' using errcode = '22023', hint = 'SUBSCRIPTION_PAYMENT_INVALID';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'partyType', v_row."party_type",
      'partyId', v_row."party_id", 'partyRole', v_row."party_role", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency",
      'pricelist', v_row."pricelist", 'billingMode', v_row."billing_mode", 'intervalUnit', v_row."interval_unit", 'intervalCount', v_row."interval_count",
      'alignToPeriodStart', v_row."align_to_period_start", 'startDate', v_row."start_date", 'anchorDate', v_row."anchor_date", 'periodNo', v_row."period_no",
      'nextInvoiceDate', v_row."next_invoice_date", 'endDate', v_row."end_date", 'pausedAt', v_row."paused_at", 'resumesOn', v_row."resumes_on",
      'closedAt', v_row."closed_at", 'closeReason', v_row."close_reason", 'inException', v_row."in_exception", 'exceptionReason', v_row."exception_reason",
      'exceptionSince', v_row."exception_at", 'autopay', v_row."autopay", 'customerRef', v_row."customer_ref", 'paymentMethodRef', v_row."payment_method_ref",
      'mandateRef', v_row."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = v_row."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when invalid_text_representation or check_violation then
    raise exception 'payment references are short text and autopay is true or false' using errcode = '22023', hint = 'SUBSCRIPTION_PAYMENT_INVALID';
end;
$$;

revoke execute
  on function "better_supabase"."set_subscription_payment"(uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."set_subscription_payment"(uuid, jsonb)
  to authenticated, service_role;

-- Clears the exception a failed charge set, so the billing run bills the
-- subscription again, and puts its failed charges back in the queue.
create or replace function "better_supabase"."clear_subscription_exception" (
  subscription_id uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."subscriptions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = clear_subscription_exception.subscription_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.collect'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  if not v_row."in_exception" then
    raise exception 'the subscription is not in exception' using errcode = 'PT409', hint = 'SUBSCRIPTION_STATUS_INVALID';
  end if;
  update "better_supabase"."subscription_periods" y set "charge_status" = 'pending', "attempts" = 0, "next_attempt_at" = null, "failure_reason" = null
    where y."subscription_id" = v_row."id" and y."charge_status" in ('failed', 'reversed');
  update "better_supabase"."subscriptions" x set "in_exception" = false, "exception_reason" = null, "exception_at" = null, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_row."tenant_id", v_row."id", 'exception_cleared', '{}'::jsonb, auth.uid());
    perform "better_supabase".emit_event(
    'subscription.exception_cleared',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception"),
    'subscriptions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription.exception_cleared',
    category => 'billing',
    target_type => 'subscription',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'cleared a subscription exception',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'partyType', v_row."party_type",
      'partyId', v_row."party_id", 'partyRole', v_row."party_role", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency",
      'pricelist', v_row."pricelist", 'billingMode', v_row."billing_mode", 'intervalUnit', v_row."interval_unit", 'intervalCount', v_row."interval_count",
      'alignToPeriodStart', v_row."align_to_period_start", 'startDate', v_row."start_date", 'anchorDate', v_row."anchor_date", 'periodNo', v_row."period_no",
      'nextInvoiceDate', v_row."next_invoice_date", 'endDate', v_row."end_date", 'pausedAt', v_row."paused_at", 'resumesOn', v_row."resumes_on",
      'closedAt', v_row."closed_at", 'closeReason', v_row."close_reason", 'inException', v_row."in_exception", 'exceptionReason', v_row."exception_reason",
      'exceptionSince', v_row."exception_at", 'autopay', v_row."autopay", 'customerRef', v_row."customer_ref", 'paymentMethodRef', v_row."payment_method_ref",
      'mandateRef', v_row."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = v_row."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute on function "better_supabase"."clear_subscription_exception"(uuid) from public, anon;

grant execute
  on function "better_supabase"."clear_subscription_exception"(uuid)
  to authenticated, service_role;

create or replace function "better_supabase"."get_subscription" (
  subscription_id uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."subscriptions"%rowtype;
begin
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = get_subscription.subscription_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.read'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'partyType', v_row."party_type",
      'partyId', v_row."party_id", 'partyRole', v_row."party_role", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency",
      'pricelist', v_row."pricelist", 'billingMode', v_row."billing_mode", 'intervalUnit', v_row."interval_unit", 'intervalCount', v_row."interval_count",
      'alignToPeriodStart', v_row."align_to_period_start", 'startDate', v_row."start_date", 'anchorDate', v_row."anchor_date", 'periodNo', v_row."period_no",
      'nextInvoiceDate', v_row."next_invoice_date", 'endDate', v_row."end_date", 'pausedAt', v_row."paused_at", 'resumesOn', v_row."resumes_on",
      'closedAt', v_row."closed_at", 'closeReason', v_row."close_reason", 'inException', v_row."in_exception", 'exceptionReason', v_row."exception_reason",
      'exceptionSince', v_row."exception_at", 'autopay', v_row."autopay", 'customerRef', v_row."customer_ref", 'paymentMethodRef', v_row."payment_method_ref",
      'mandateRef', v_row."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = v_row."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute on function "better_supabase"."get_subscription"(uuid) from public, anon;

grant execute on function "better_supabase"."get_subscription"(uuid) to authenticated, service_role;

-- Subscriptions, newest first. filters is { status, planId, partyType,
-- partyId, inException (each a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_subscriptions" (
  tenant  uuid,
  filters jsonb default '{}'
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_subscriptions.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 1000);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_subscriptions.tenant, 'subscriptions.read'), false)) then
    raise exception 'not allowed to read subscriptions' using errcode = '42501', hint = 'SUBSCRIPTIONS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'SUBSCRIPTION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'planId', 'inException') then
      raise exception 'facet is one of status, planId, inException' using errcode = '22023', hint = 'SUBSCRIPTION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'planId' then (x."plan_id")::text when 'inException' then (x."in_exception")::text end) as v
      from "better_supabase"."subscriptions" x
      where x."tenant_id" = list_subscriptions.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'planId' is not null
        and jsonb_typeof(v_filters -> 'planId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'planId') = 'array'
          and jsonb_array_length(v_filters -> 'planId') = 0
        )
      )
      or x."plan_id" = any((case
        when jsonb_typeof(v_filters -> 'planId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'planId'))
        else array[v_filters ->> 'planId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'inException' is not null
        and jsonb_typeof(v_filters -> 'inException') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'inException') = 'array'
          and jsonb_array_length(v_filters -> 'inException') = 0
        )
      )
      or x."in_exception" = any((case
        when jsonb_typeof(v_filters -> 'inException') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'inException'))
        else array[v_filters ->> 'inException']
      end)::boolean[])
    )
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."subscriptions" x
      where x."tenant_id" = list_subscriptions.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'planId' is not null
        and jsonb_typeof(v_filters -> 'planId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'planId') = 'array'
          and jsonb_array_length(v_filters -> 'planId') = 0
        )
      )
      or x."plan_id" = any((case
        when jsonb_typeof(v_filters -> 'planId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'planId'))
        else array[v_filters ->> 'planId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'inException' is not null
        and jsonb_typeof(v_filters -> 'inException') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'inException') = 'array'
          and jsonb_array_length(v_filters -> 'inException') = 0
        )
      )
      or x."in_exception" = any((case
        when jsonb_typeof(v_filters -> 'inException') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'inException'))
        else array[v_filters ->> 'inException']
      end)::boolean[])
    )
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'nextInvoiceDate') then
    raise exception 'sort is one of createdAt, nextInvoiceDate' using errcode = '22023', hint = 'SUBSCRIPTION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'SUBSCRIPTION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SUBSCRIPTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'partyType', x."party_type",
      'partyId', x."party_id", 'partyRole', x."party_role", 'title', x."title", 'status', x."status", 'currency', x."currency",
      'pricelist', x."pricelist", 'billingMode', x."billing_mode", 'intervalUnit', x."interval_unit", 'intervalCount', x."interval_count",
      'alignToPeriodStart', x."align_to_period_start", 'startDate', x."start_date", 'anchorDate', x."anchor_date", 'periodNo', x."period_no",
      'nextInvoiceDate', x."next_invoice_date", 'endDate', x."end_date", 'pausedAt', x."paused_at", 'resumesOn', x."resumes_on",
      'closedAt', x."closed_at", 'closeReason', x."close_reason", 'inException', x."in_exception", 'exceptionReason', x."exception_reason",
      'exceptionSince', x."exception_at", 'autopay', x."autopay", 'customerRef', x."customer_ref", 'paymentMethodRef', x."payment_method_ref",
      'mandateRef', x."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = x."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subscriptions" x
      where x."tenant_id" = list_subscriptions.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'planId' is not null
        and jsonb_typeof(v_filters -> 'planId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'planId') = 'array'
          and jsonb_array_length(v_filters -> 'planId') = 0
        )
      )
      or x."plan_id" = any((case
        when jsonb_typeof(v_filters -> 'planId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'planId'))
        else array[v_filters ->> 'planId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'inException' is not null
        and jsonb_typeof(v_filters -> 'inException') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'inException') = 'array'
          and jsonb_array_length(v_filters -> 'inException') = 0
        )
      )
      or x."in_exception" = any((case
        when jsonb_typeof(v_filters -> 'inException') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'inException'))
        else array[v_filters ->> 'inException']
      end)::boolean[])
    )
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SUBSCRIPTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'partyType', x."party_type",
      'partyId', x."party_id", 'partyRole', x."party_role", 'title', x."title", 'status', x."status", 'currency', x."currency",
      'pricelist', x."pricelist", 'billingMode', x."billing_mode", 'intervalUnit', x."interval_unit", 'intervalCount', x."interval_count",
      'alignToPeriodStart', x."align_to_period_start", 'startDate', x."start_date", 'anchorDate', x."anchor_date", 'periodNo', x."period_no",
      'nextInvoiceDate', x."next_invoice_date", 'endDate', x."end_date", 'pausedAt', x."paused_at", 'resumesOn', x."resumes_on",
      'closedAt', x."closed_at", 'closeReason', x."close_reason", 'inException', x."in_exception", 'exceptionReason', x."exception_reason",
      'exceptionSince', x."exception_at", 'autopay', x."autopay", 'customerRef', x."customer_ref", 'paymentMethodRef', x."payment_method_ref",
      'mandateRef', x."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = x."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subscriptions" x
      where x."tenant_id" = list_subscriptions.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'planId' is not null
        and jsonb_typeof(v_filters -> 'planId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'planId') = 'array'
          and jsonb_array_length(v_filters -> 'planId') = 0
        )
      )
      or x."plan_id" = any((case
        when jsonb_typeof(v_filters -> 'planId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'planId'))
        else array[v_filters ->> 'planId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'inException' is not null
        and jsonb_typeof(v_filters -> 'inException') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'inException') = 'array'
          and jsonb_array_length(v_filters -> 'inException') = 0
        )
      )
      or x."in_exception" = any((case
        when jsonb_typeof(v_filters -> 'inException') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'inException'))
        else array[v_filters ->> 'inException']
      end)::boolean[])
    )
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SUBSCRIPTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'partyType', x."party_type",
      'partyId', x."party_id", 'partyRole', x."party_role", 'title', x."title", 'status', x."status", 'currency', x."currency",
      'pricelist', x."pricelist", 'billingMode', x."billing_mode", 'intervalUnit', x."interval_unit", 'intervalCount', x."interval_count",
      'alignToPeriodStart', x."align_to_period_start", 'startDate', x."start_date", 'anchorDate', x."anchor_date", 'periodNo', x."period_no",
      'nextInvoiceDate', x."next_invoice_date", 'endDate', x."end_date", 'pausedAt', x."paused_at", 'resumesOn', x."resumes_on",
      'closedAt', x."closed_at", 'closeReason', x."close_reason", 'inException', x."in_exception", 'exceptionReason', x."exception_reason",
      'exceptionSince', x."exception_at", 'autopay', x."autopay", 'customerRef', x."customer_ref", 'paymentMethodRef', x."payment_method_ref",
      'mandateRef', x."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = x."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subscriptions" x
      where x."tenant_id" = list_subscriptions.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'planId' is not null
        and jsonb_typeof(v_filters -> 'planId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'planId') = 'array'
          and jsonb_array_length(v_filters -> 'planId') = 0
        )
      )
      or x."plan_id" = any((case
        when jsonb_typeof(v_filters -> 'planId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'planId'))
        else array[v_filters ->> 'planId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'inException' is not null
        and jsonb_typeof(v_filters -> 'inException') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'inException') = 'array'
          and jsonb_array_length(v_filters -> 'inException') = 0
        )
      )
      or x."in_exception" = any((case
        when jsonb_typeof(v_filters -> 'inException') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'inException'))
        else array[v_filters ->> 'inException']
      end)::boolean[])
    )
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SUBSCRIPTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'partyType', x."party_type",
      'partyId', x."party_id", 'partyRole', x."party_role", 'title', x."title", 'status', x."status", 'currency', x."currency",
      'pricelist', x."pricelist", 'billingMode', x."billing_mode", 'intervalUnit', x."interval_unit", 'intervalCount', x."interval_count",
      'alignToPeriodStart', x."align_to_period_start", 'startDate', x."start_date", 'anchorDate', x."anchor_date", 'periodNo', x."period_no",
      'nextInvoiceDate', x."next_invoice_date", 'endDate', x."end_date", 'pausedAt', x."paused_at", 'resumesOn', x."resumes_on",
      'closedAt', x."closed_at", 'closeReason', x."close_reason", 'inException', x."in_exception", 'exceptionReason', x."exception_reason",
      'exceptionSince', x."exception_at", 'autopay', x."autopay", 'customerRef', x."customer_ref", 'paymentMethodRef', x."payment_method_ref",
      'mandateRef', x."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = x."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subscriptions" x
      where x."tenant_id" = list_subscriptions.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'planId' is not null
        and jsonb_typeof(v_filters -> 'planId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'planId') = 'array'
          and jsonb_array_length(v_filters -> 'planId') = 0
        )
      )
      or x."plan_id" = any((case
        when jsonb_typeof(v_filters -> 'planId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'planId'))
        else array[v_filters ->> 'planId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'inException' is not null
        and jsonb_typeof(v_filters -> 'inException') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'inException') = 'array'
          and jsonb_array_length(v_filters -> 'inException') = 0
        )
      )
      or x."in_exception" = any((case
        when jsonb_typeof(v_filters -> 'inException') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'inException'))
        else array[v_filters ->> 'inException']
      end)::boolean[])
    )
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'nextInvoiceDate' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SUBSCRIPTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'partyType', x."party_type",
      'partyId', x."party_id", 'partyRole', x."party_role", 'title', x."title", 'status', x."status", 'currency', x."currency",
      'pricelist', x."pricelist", 'billingMode', x."billing_mode", 'intervalUnit', x."interval_unit", 'intervalCount', x."interval_count",
      'alignToPeriodStart', x."align_to_period_start", 'startDate', x."start_date", 'anchorDate', x."anchor_date", 'periodNo', x."period_no",
      'nextInvoiceDate', x."next_invoice_date", 'endDate', x."end_date", 'pausedAt', x."paused_at", 'resumesOn', x."resumes_on",
      'closedAt', x."closed_at", 'closeReason', x."close_reason", 'inException', x."in_exception", 'exceptionReason', x."exception_reason",
      'exceptionSince', x."exception_at", 'autopay', x."autopay", 'customerRef', x."customer_ref", 'paymentMethodRef', x."payment_method_ref",
      'mandateRef', x."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = x."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."next_invoice_date")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subscriptions" x
      where x."tenant_id" = list_subscriptions.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'planId' is not null
        and jsonb_typeof(v_filters -> 'planId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'planId') = 'array'
          and jsonb_array_length(v_filters -> 'planId') = 0
        )
      )
      or x."plan_id" = any((case
        when jsonb_typeof(v_filters -> 'planId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'planId'))
        else array[v_filters ->> 'planId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'inException' is not null
        and jsonb_typeof(v_filters -> 'inException') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'inException') = 'array'
          and jsonb_array_length(v_filters -> 'inException') = 0
        )
      )
      or x."in_exception" = any((case
        when jsonb_typeof(v_filters -> 'inException') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'inException'))
        else array[v_filters ->> 'inException']
      end)::boolean[])
    )
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."next_invoice_date", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."next_invoice_date" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'nextInvoiceDate' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SUBSCRIPTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'partyType', x."party_type",
      'partyId', x."party_id", 'partyRole', x."party_role", 'title', x."title", 'status', x."status", 'currency', x."currency",
      'pricelist', x."pricelist", 'billingMode', x."billing_mode", 'intervalUnit', x."interval_unit", 'intervalCount', x."interval_count",
      'alignToPeriodStart', x."align_to_period_start", 'startDate', x."start_date", 'anchorDate', x."anchor_date", 'periodNo', x."period_no",
      'nextInvoiceDate', x."next_invoice_date", 'endDate', x."end_date", 'pausedAt', x."paused_at", 'resumesOn', x."resumes_on",
      'closedAt', x."closed_at", 'closeReason', x."close_reason", 'inException', x."in_exception", 'exceptionReason', x."exception_reason",
      'exceptionSince', x."exception_at", 'autopay', x."autopay", 'customerRef', x."customer_ref", 'paymentMethodRef', x."payment_method_ref",
      'mandateRef', x."mandate_ref", 'recurringAmount', (select coalesce(sum(round(y."quantity" * y."unit_price")), 0)::bigint from "better_supabase"."subscription_lines" y
        where y."subscription_id" = x."id" and y."starts_on" <= current_date and (y."ends_on" is null or y."ends_on" >= current_date))::text,
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."next_invoice_date")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subscriptions" x
      where x."tenant_id" = list_subscriptions.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'planId' is not null
        and jsonb_typeof(v_filters -> 'planId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'planId') = 'array'
          and jsonb_array_length(v_filters -> 'planId') = 0
        )
      )
      or x."plan_id" = any((case
        when jsonb_typeof(v_filters -> 'planId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'planId'))
        else array[v_filters ->> 'planId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'inException' is not null
        and jsonb_typeof(v_filters -> 'inException') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'inException') = 'array'
          and jsonb_array_length(v_filters -> 'inException') = 0
        )
      )
      or x."in_exception" = any((case
        when jsonb_typeof(v_filters -> 'inException') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'inException'))
        else array[v_filters ->> 'inException']
      end)::boolean[])
    )
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."next_invoice_date" <= (v_after ->> 0)::date
          and (
            (x."next_invoice_date" < (v_after ->> 0)::date)
            or (x."next_invoice_date" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."next_invoice_date" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."subscriptions" x
      where x."tenant_id" = list_subscriptions.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'planId' is not null
        and jsonb_typeof(v_filters -> 'planId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'planId') = 'array'
          and jsonb_array_length(v_filters -> 'planId') = 0
        )
      )
      or x."plan_id" = any((case
        when jsonb_typeof(v_filters -> 'planId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'planId'))
        else array[v_filters ->> 'planId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'inException' is not null
        and jsonb_typeof(v_filters -> 'inException') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'inException') = 'array'
          and jsonb_array_length(v_filters -> 'inException') = 0
        )
      )
      or x."in_exception" = any((case
        when jsonb_typeof(v_filters -> 'inException') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'inException'))
        else array[v_filters ->> 'inException']
      end)::boolean[])
    )
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;

revoke execute on function "better_supabase"."list_subscriptions"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."list_subscriptions"(uuid, jsonb)
  to authenticated, service_role;

create or replace function "better_supabase"."list_subscription_lines" (
  subscription_id uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."subscriptions"%rowtype;
begin
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = list_subscription_lines.subscription_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.read'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'subscriptionId', y."subscription_id", 'kind', y."kind",
      'description', y."description", 'quantity', y."quantity"::text, 'unitPrice', y."unit_price"::text,
      'startsOn', y."starts_on", 'endsOn', y."ends_on", 'createdAt', y."created_at") order by y."starts_on"), '[]'::jsonb)
    from "better_supabase"."subscription_lines" y where y."subscription_id" = v_row."id"
  );
end;
$$;

revoke execute on function "better_supabase"."list_subscription_lines"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_subscription_lines"(uuid)
  to authenticated, service_role;

create or replace function "better_supabase"."list_subscription_periods" (
  subscription_id uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."subscriptions"%rowtype;
begin
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = list_subscription_periods.subscription_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.read'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'subscriptionId', y."subscription_id", 'periodNo', y."period_no",
      'periodStart', y."period_start", 'periodEnd', y."period_end", 'nominalDays', y."nominal_days", 'invoiceId', y."invoice_id",
      'recurringAmount', y."recurring_amount"::text, 'amount', y."amount"::text, 'currency', y."currency", 'invoicedOn', y."invoiced_on",
      'chargeStatus', y."charge_status", 'attempts', y."attempts", 'nextAttemptAt', y."next_attempt_at", 'paymentRef', y."payment_ref",
      'failureReason', y."failure_reason", 'paidAt', y."paid_at", 'createdAt', y."created_at") order by y."period_no"), '[]'::jsonb)
    from "better_supabase"."subscription_periods" y where y."subscription_id" = v_row."id"
  );
end;
$$;

revoke execute on function "better_supabase"."list_subscription_periods"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_subscription_periods"(uuid)
  to authenticated, service_role;

create or replace function "better_supabase"."list_subscription_events" (
  subscription_id uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."subscriptions"%rowtype;
begin
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = list_subscription_events.subscription_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.read'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'subscriptionId', y."subscription_id", 'type', y."type",
      'data', y."data", 'actorId', y."actor_id", 'occurredAt', y."occurred_at") order by y."occurred_at"), '[]'::jsonb)
    from "better_supabase"."subscription_events" y where y."subscription_id" = v_row."id"
  );
end;
$$;

revoke execute on function "better_supabase"."list_subscription_events"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_subscription_events"(uuid)
  to authenticated, service_role;

create or replace function "better_supabase"."list_subscription_changes" (
  subscription_id uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."subscriptions"%rowtype;
begin
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = list_subscription_changes.subscription_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.read'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'subscriptionId', y."subscription_id", 'kind', y."kind",
      'effectiveOn', y."effective_on", 'status', y."status", 'payload', y."payload", 'amount', y."amount"::text,
      'currency', (select q."currency" from "better_supabase"."subscriptions" q where q."id" = y."subscription_id"),
      'invoiceId', y."invoice_id", 'createdBy', y."created_by", 'createdAt', y."created_at", 'appliedAt', y."applied_at") order by y."created_at"), '[]'::jsonb)
    from "better_supabase"."subscription_changes" y where y."subscription_id" = v_row."id"
  );
end;
$$;

revoke execute on function "better_supabase"."list_subscription_changes"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_subscription_changes"(uuid)
  to authenticated, service_role;

-- The start of period n: the anchor plus n whole intervals. Each period counts
-- from the anchor, so a month that ends on the 31st does not drift.
create or replace function "better_supabase"."subscription_boundary" (
  a_anchor date,
  a_unit   text,
  a_count  integer,
  a_n      integer
)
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
create or replace function "better_supabase"."subscription_anchor" (
  a_start date,
  a_unit  text,
  a_align boolean
)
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
create or replace function "better_supabase"."subscription_window" (
  a_anchor date,
  a_start  date,
  a_unit   text,
  a_count  integer,
  a_no     integer,
  a_resume date,
  a_end    date,
  a_mode   text
)
  RETURNS TABLE (
    nominal_start date,
    nominal_end   date,
    period_start  date,
    period_end    date,
    nominal_days  integer,
    invoice_on    date
  )
  language sql
  immutable
  set search_path = ''
  as $$
  select b.ns, b.ne, w.ps, w.pe, b.ne - b.ns,
    case when a_mode = 'prepaid' then w.ps else w.pe end
  from (select "better_supabase"."subscription_boundary"(a_anchor, a_unit, a_count, a_no) as ns,
      "better_supabase"."subscription_boundary"(a_anchor, a_unit, a_count, a_no + 1) as ne) b
  cross join lateral (select greatest(b.ns, a_start, coalesce(a_resume, b.ns)) as ps,
      least(b.ne, coalesce(a_end + 1, b.ne)) as pe) w
$$;

revoke execute
  on function "better_supabase"."subscription_boundary"(date, text, integer, integer)
  from public, anon, authenticated;

revoke execute
  on function "better_supabase"."subscription_anchor"(date, text, boolean)
  from public, anon, authenticated;

revoke execute
  on function
    "better_supabase"."subscription_window"(date, date, text, integer, integer, date, date, text)
  from public, anon, authenticated;

-- Sets period_no and next_invoice_date to the next period with something to
-- serve, and closes a subscription whose dated end has been billed through.
create or replace function "better_supabase"."subscription_refresh" (
  sub_id uuid
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."subscriptions"%rowtype;
  v_w record;
  v_next date;
  v_guard integer := 0;
begin
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = subscription_refresh.sub_id for update;
  if not found then
    return;
  end if;
  if v_row."status" <> 'active' then
    update "better_supabase"."subscriptions" x set "next_invoice_date" = null where x."id" = v_row."id";
    return;
  end if;
  loop
    select * into v_w from "better_supabase"."subscription_window"(v_row."anchor_date", v_row."start_date", v_row."interval_unit", v_row."interval_count", v_row."period_no", v_row."resume_from", v_row."end_date", v_row."billing_mode");
    if v_row."end_date" is not null and (v_w.nominal_start > v_row."end_date" or v_w.period_start > v_row."end_date") then
      v_next := null;
      exit;
    end if;
    if v_w.period_end > v_w.period_start then
      v_next := v_w.invoice_on;
      exit;
    end if;
    v_row."period_no" := v_row."period_no" + 1;
    v_guard := v_guard + 1;
    if v_guard > 2000 then
      v_next := null;
      exit;
    end if;
  end loop;
  update "better_supabase"."subscriptions" x set "period_no" = v_row."period_no", "next_invoice_date" = v_next
    where x."id" = v_row."id"
    returning * into v_row;
  if v_next is null and v_row."end_date" is not null then
    update "better_supabase"."subscriptions" x set "status" = 'closed', "closed_at" = now(),
      "close_reason" = coalesce(x."close_reason", 'terminated'), "next_invoice_date" = null, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_row."tenant_id", v_row."id", 'closed', jsonb_strip_nulls(jsonb_build_object('reason', v_row."close_reason")), auth.uid());
    perform "better_supabase".emit_event(
    'subscription.closed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception"),
    'subscriptions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription.closed',
    category => 'billing',
    target_type => 'subscription',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'closed a subscription',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception")
  );
  end if;
end;
$$;

revoke execute
  on function "better_supabase"."subscription_refresh"(uuid)
  from public, anon, authenticated;

-- The invoice lines of one period: each line for the days it overlaps the
-- period, its price in proportion when that is not the whole nominal period.
create or replace function "better_supabase"."subscription_period_lines" (
  sub_id  uuid,
  a_start date,
  a_end   date,
  a_days  integer
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'description', y."description" || ' ' || a_start::text || ' to ' || (a_end - 1)::text
      || case when t.days < a_days then ' (' || t.days || ' of ' || a_days || ' days)' else '' end,
    'quantity', y."quantity"::text,
    'unitAmount', (case when t.days >= a_days then y."unit_price" else round(y."unit_price"::numeric * t.days / a_days)::bigint end)::text
  ) order by (y."kind" = 'plan') desc, y."created_at", y."id"), '[]'::jsonb)
  from "better_supabase"."subscription_lines" y
  cross join lateral (select greatest(0, least(a_end, coalesce(y."ends_on" + 1, a_end)) - greatest(a_start, y."starts_on")) as days) t
  where y."subscription_id" = subscription_period_lines.sub_id and t.days > 0 and y."unit_price" > 0
$$;

revoke execute
  on function "better_supabase"."subscription_period_lines"(uuid, date, date, integer)
  from public, anon, authenticated;

-- Creates, and unless issue is false issues, an invoice for the subscription's
-- customer through the invoices block. Returns its id and total.
create or replace function "better_supabase"."subscription_invoice" (
  sub_id  uuid,
  a_lines jsonb,
  a_title text,
  a_on    date,
  a_issue boolean
)
  RETURNS TABLE (
    invoice_id uuid,
    total      bigint
  )
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_sub "better_supabase"."subscriptions"%rowtype;
  v_terms integer;
  v_invoice jsonb;
  v_id uuid;
begin
  select * into v_sub from "better_supabase"."subscriptions" x where x."id" = subscription_invoice.sub_id;
  select pl."terms_days" into v_terms from "better_supabase"."subscription_plans" pl where pl."id" = v_sub."plan_id";
  v_invoice := "better_supabase"."create_invoice"(v_sub."tenant_id",
    jsonb_strip_nulls(jsonb_build_object('title', subscription_invoice.a_title, 'currency', v_sub."currency", 'termsDays', v_terms,
      v_sub."party_role", jsonb_build_object('type', v_sub."party_type", 'id', v_sub."party_id"))),
    subscription_invoice.a_lines);
  v_id := (v_invoice ->> 'id')::uuid;
  if subscription_invoice.a_issue then
    perform "better_supabase"."issue_invoice"(v_id, least(subscription_invoice.a_on, current_date));
  end if;
  return query select v_id, (select i."total" from "better_supabase"."invoices" i where i."id" = v_id);
end;
$$;

revoke execute
  on function "better_supabase"."subscription_invoice"(uuid, jsonb, text, date, boolean)
  from public, anon, authenticated;

-- Applies a change to the lines and the plan. An index correction raises the
-- price of every open line by percentBps and works out, for each invoiced
-- period from effectiveOn, the extra the new price would have cost; the next
-- invoice carries those as correction lines.
create or replace function "better_supabase"."subscription_apply_change" (
  change_id uuid
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_change "better_supabase"."subscription_changes"%rowtype;
  v_sub "better_supabase"."subscriptions"%rowtype;
  v_plan "better_supabase"."subscription_plans"%rowtype;
  v_payload jsonb;
  v_bps integer;
  v_line uuid;
  v_corrections jsonb;
  v_price bigint;
begin
  select * into v_change from "better_supabase"."subscription_changes" y where y."id" = subscription_apply_change.change_id for update;
  select * into v_sub from "better_supabase"."subscriptions" x where x."id" = v_change."subscription_id";
  v_payload := v_change."payload";
  v_bps := (v_payload ->> 'percentBps')::integer;
  v_line := nullif(v_payload ->> 'lineId', '')::uuid;
  if v_change."kind" = 'price' then
    if v_payload ->> 'unitPrice' is null and v_bps is null then
      raise exception 'a price change names a unitPrice or percentBps' using errcode = '22023', hint = 'SUBSCRIPTION_CHANGE_INVALID';
    end if;
    update "better_supabase"."subscription_lines" y set "unit_price" = coalesce((v_payload ->> 'unitPrice')::bigint, round(y."unit_price"::numeric * (10000 + v_bps) / 10000)::bigint)
      where y."subscription_id" = v_sub."id" and y."ends_on" is null
        and (case when v_line is null then y."kind" = 'plan' else y."id" = v_line end);
  elsif v_change."kind" = 'quantity' then
    update "better_supabase"."subscription_lines" y set "quantity" = (v_payload ->> 'quantity')::numeric
      where y."subscription_id" = v_sub."id" and y."ends_on" is null
        and (case when v_line is null then y."kind" = 'plan' else y."id" = v_line end);
  elsif v_change."kind" = 'add_line' then
    insert into "better_supabase"."subscription_lines" ("tenant_id", "subscription_id", "kind", "description", "quantity", "unit_price", "starts_on")
    values (v_sub."tenant_id", v_sub."id", 'addon', trim(v_payload ->> 'description'), coalesce((v_payload ->> 'quantity')::numeric, 1), (v_payload ->> 'unitPrice')::bigint, v_change."effective_on");
  elsif v_change."kind" = 'remove_line' then
    update "better_supabase"."subscription_lines" y set "ends_on" = greatest(y."starts_on", v_change."effective_on" - 1)
      where y."subscription_id" = v_sub."id" and y."id" = v_line and (y."ends_on" is null or y."ends_on" > v_change."effective_on" - 1);
    if not found then
      raise exception 'the line is not an open line of this subscription' using errcode = '22023', hint = 'SUBSCRIPTION_CHANGE_INVALID';
    end if;
  elsif v_change."kind" = 'plan' then
    select * into v_plan from "better_supabase"."subscription_plans" pl where pl."id" = (v_payload ->> 'planId')::uuid and pl."tenant_id" = v_sub."tenant_id" and pl."active";
    if not found or (v_plan."interval_unit", v_plan."interval_count") is distinct from (v_sub."interval_unit", v_sub."interval_count") then
      raise exception 'a plan change keeps the period length: the plan is unknown, inactive or bills in another interval' using errcode = '22023', hint = 'SUBSCRIPTION_PLAN_INVALID';
    end if;
    select coalesce((select z."price" from "better_supabase"."subscription_plan_prices" z where z."plan_id" = v_plan."id"
        and z."pricelist" = v_sub."pricelist" and z."currency" = v_sub."currency"),
      case when v_plan."currency" = v_sub."currency" then v_plan."price" end) into v_price;
    if v_price is null then
      raise exception 'the plan has no price in the subscription''s currency' using errcode = '22023', hint = 'SUBSCRIPTION_PRICE_MISSING';
    end if;
    update "better_supabase"."subscription_lines" y set "unit_price" = v_price, "description" = v_plan."name"
      where y."subscription_id" = v_sub."id" and y."kind" = 'plan' and y."ends_on" is null;
    update "better_supabase"."subscriptions" x set "plan_id" = v_plan."id", "updated_at" = now() where x."id" = v_sub."id";
  elsif v_change."kind" = 'index_correction' then
    if v_bps is null or v_bps < -5000 or v_bps > 50000 then
      raise exception 'an index correction names percentBps from -5000 to 50000 (basis points)' using errcode = '22023', hint = 'SUBSCRIPTION_CHANGE_INVALID';
    end if;
    select coalesce(jsonb_agg(jsonb_build_object('description', 'Index correction ' || z.period_start::text || ' to ' || (z.period_end - 1)::text,
      'amount', z.amount::text, 'periodNo', z.period_no) order by z.period_no), '[]'::jsonb) into v_corrections
    from (
      select y."period_no" as period_no, y."period_start" as period_start, y."period_end" as period_end,
        round(y."recurring_amount"::numeric * v_bps / 10000
          * (y."period_end" - greatest(y."period_start", v_change."effective_on"))::numeric / (y."period_end" - y."period_start"))::bigint as amount
      from "better_supabase"."subscription_periods" y
      where y."subscription_id" = v_sub."id" and y."invoice_id" is not null and y."period_end" > v_change."effective_on"
    ) z
    where z.amount <> 0;
    update "better_supabase"."subscription_lines" y set "unit_price" = round(y."unit_price"::numeric * (10000 + v_bps) / 10000)::bigint
      where y."subscription_id" = v_sub."id" and y."ends_on" is null;
    update "better_supabase"."subscription_changes" y set "payload" = y."payload" || jsonb_build_object('corrections', v_corrections)
      where y."id" = v_change."id";
  end if;
  update "better_supabase"."subscription_changes" y set "status" = 'applied', "applied_at" = now() where y."id" = v_change."id";
end;
$$;

revoke execute
  on function "better_supabase"."subscription_apply_change"(uuid)
  from public, anon, authenticated;

-- The billing run: every active subscription whose next period falls due on or
-- before as_of, oldest first, at most 24 periods each. A period bills once: the
-- (subscription, period) row is the key, so a second run finds it done. The
-- ids are null in a preview, whose work the caller rolls back.
create or replace function "better_supabase"."subscription_bill_all" (
  tenant            uuid,
  as_of             date,
  only_subscription uuid,
  do_issue          boolean,
  preview           boolean
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_sub "better_supabase"."subscriptions"%rowtype;
  v_w record;
  v_inv record;
  v_period "better_supabase"."subscription_periods"%rowtype;
  v_inserted uuid;
  v_lines jsonb;
  v_corrections jsonb;
  v_correction_ids uuid[];
  v_recurring bigint;
  v_billed jsonb := '[]'::jsonb;
  v_skipped jsonb;
  v_count integer;
begin
  select coalesce(jsonb_agg(jsonb_build_object('subscriptionId', x."id", 'reason', 'in_exception') order by x."id"), '[]'::jsonb) into v_skipped
    from "better_supabase"."subscriptions" x
    where x."tenant_id" = subscription_bill_all.tenant and x."status" = 'active' and x."in_exception"
      and x."next_invoice_date" <= subscription_bill_all.as_of
      and (subscription_bill_all.only_subscription is null or x."id" = subscription_bill_all.only_subscription);
  for v_sub in
    select * from "better_supabase"."subscriptions" x
    where x."tenant_id" = subscription_bill_all.tenant and x."status" = 'active' and not x."in_exception"
      and x."next_invoice_date" <= subscription_bill_all.as_of
      and (subscription_bill_all.only_subscription is null or x."id" = subscription_bill_all.only_subscription)
    order by x."next_invoice_date", x."id"
    for update skip locked
  loop
    v_count := 0;
    while v_count < 24 loop
      select * into v_sub from "better_supabase"."subscriptions" x where x."id" = v_sub."id";
      exit when v_sub."status" <> 'active' or v_sub."next_invoice_date" is null or v_sub."next_invoice_date" > subscription_bill_all.as_of;
      v_count := v_count + 1;
      select * into v_w from "better_supabase"."subscription_window"(v_sub."anchor_date", v_sub."start_date", v_sub."interval_unit", v_sub."interval_count", v_sub."period_no", v_sub."resume_from", v_sub."end_date", v_sub."billing_mode");
      -- Scheduled changes that take effect by this period's first day.
      perform "better_supabase"."subscription_apply_change"(y."id") from "better_supabase"."subscription_changes" y
        where y."subscription_id" = v_sub."id" and y."status" = 'scheduled' and y."effective_on" <= v_w.period_start
        order by y."effective_on", y."created_at";
      v_lines := "better_supabase"."subscription_period_lines"(v_sub."id", v_w.period_start, v_w.period_end, v_w.nominal_days);
      select coalesce(sum(round((o.value ->> 'quantity')::numeric * (o.value ->> 'unitAmount')::bigint)), 0)::bigint into v_recurring
        from jsonb_array_elements(v_lines) o;
      select coalesce(jsonb_agg(jsonb_build_object('description', o.value ->> 'description', 'quantity', '1', 'unitAmount', o.value ->> 'amount') order by y."created_at", o.ord), '[]'::jsonb),
        coalesce(array_agg(distinct y."id"), '{}'::uuid[])
        into v_corrections, v_correction_ids
        from "better_supabase"."subscription_changes" y cross join lateral jsonb_array_elements(coalesce(y."payload" -> 'corrections', '[]'::jsonb)) with ordinality as o(value, ord)
        where y."subscription_id" = v_sub."id" and y."kind" = 'index_correction' and y."status" = 'applied' and y."billed_period_id" is null;
      declare
    v_hook regprocedure := to_regprocedure('"public"."before_subscription_bill"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_sub."id";
    end if;
  end;
      insert into "better_supabase"."subscription_periods" ("tenant_id", "subscription_id", "period_no", "period_start", "period_end", "nominal_days", "recurring_amount", "currency", "invoiced_on")
      values (v_sub."tenant_id", v_sub."id", v_sub."period_no", v_w.period_start, v_w.period_end, v_w.nominal_days, v_recurring, v_sub."currency", least(v_w.invoice_on, subscription_bill_all.as_of))
      on conflict ("subscription_id", "period_no") do nothing
      returning "id" into v_inserted;
      if v_inserted is not null and jsonb_array_length(v_lines) + jsonb_array_length(v_corrections) > 0 then
        select * into v_inv from "better_supabase"."subscription_invoice"(v_sub."id", v_lines || v_corrections,
          v_sub."title" || ' ' || v_w.period_start::text || ' to ' || (v_w.period_end - 1)::text, v_w.invoice_on, subscription_bill_all.do_issue);
        update "better_supabase"."subscription_periods" y set "invoice_id" = v_inv.invoice_id, "amount" = v_inv.total,
            "charge_status" = case when v_sub."autopay" and v_inv.total > 0 then 'pending' else 'none' end
          where y."id" = v_inserted
          returning * into v_period;
        update "better_supabase"."subscription_changes" y set "billed_period_id" = v_inserted where y."id" = any(v_correction_ids);
        insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_sub."tenant_id", v_sub."id", 'invoiced', jsonb_build_object('periodId', v_inserted, 'invoiceId', v_inv.invoice_id, 'amount', v_inv.total::text), auth.uid());
    perform "better_supabase".emit_event(
    'subscription.invoiced',
    jsonb_build_object('organizationId', v_sub."tenant_id", 'id', v_sub."id", 'periodId', v_period."id", 'periodStart', v_period."period_start", 'periodEnd', v_period."period_end", 'invoiceId', v_period."invoice_id", 'amount', v_period."amount"::text, 'currency', v_period."currency"),
    'subscriptions/' || v_sub."id"::text,
    (v_sub."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription.invoiced',
    category => 'billing',
    target_type => 'subscription',
    record_id => v_sub."id"::text,
    target_label => v_sub."title",
    summary => 'invoiced a subscription period',
    tenant => (v_sub."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_sub."tenant_id", 'id', v_sub."id", 'periodId', v_period."id", 'periodStart', v_period."period_start", 'periodEnd', v_period."period_end", 'invoiceId', v_period."invoice_id", 'amount', v_period."amount"::text, 'currency', v_period."currency")
  );
        v_billed := v_billed || jsonb_build_array(jsonb_build_object('subscriptionId', v_sub."id", 'periodId', case when subscription_bill_all.preview then null else v_period."id" end,
          'periodStart', v_period."period_start", 'periodEnd', v_period."period_end", 'invoiceId', case when subscription_bill_all.preview then null else v_period."invoice_id" end,
          'amount', v_period."amount"::text, 'currency', v_period."currency", 'autopay', v_sub."autopay"));
        declare
    v_hook regprocedure := to_regprocedure('"public"."after_subscription_bill"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_inserted;
    end if;
  end;
      end if;
      update "better_supabase"."subscriptions" x set "period_no" = x."period_no" + 1, "resume_from" = null where x."id" = v_sub."id";
      perform "better_supabase"."subscription_refresh"(v_sub."id");
    end loop;
  end loop;
  return jsonb_build_object('invoices', v_billed, 'skipped', v_skipped);
end;
$$;

revoke execute
  on function "better_supabase"."subscription_bill_all"(uuid, date, uuid, boolean, boolean)
  from public, anon, authenticated;

-- Bills the subscriptions due on or before as_of (today by default) through
-- the invoices block. pro_forma runs the same steps and rolls them back, so it
-- shows what a run would invoice and creates nothing. Running a period again
-- finds it billed. only_subscription limits the run; issue says whether the
-- invoices are issued (the block option by default). Needs subscriptions.collect.
create or replace function "better_supabase"."run_subscription_billing" (
  tenant            uuid,
  as_of             date    default null,
  pro_forma         boolean default false,
  only_subscription uuid    default null,
  issue             boolean default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_as_of date := coalesce(run_subscription_billing.as_of, current_date);
  v_issue boolean := coalesce(run_subscription_billing.issue, true);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_subscription_billing.tenant, 'subscriptions.collect'), false)) then
    raise exception 'not allowed to run subscription billing' using errcode = '42501', hint = 'SUBSCRIPTIONS_FORBIDDEN';
  end if;
  if coalesce(run_subscription_billing.pro_forma, false) then
    begin
      v_result := "better_supabase"."subscription_bill_all"(run_subscription_billing.tenant, v_as_of, run_subscription_billing.only_subscription, v_issue, true);
      raise exception 'pro forma' using errcode = 'BS204';
    exception
      when sqlstate 'BS204' then
        null;
    end;
  else
    -- An agent may preview a run, never bill it.
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
    v_result := "better_supabase"."subscription_bill_all"(run_subscription_billing.tenant, v_as_of, run_subscription_billing.only_subscription, v_issue, false);
  end if;
  return jsonb_build_object('proForma', coalesce(run_subscription_billing.pro_forma, false), 'asOf', v_as_of) || v_result;
end;
$$;

revoke execute
  on function "better_supabase"."run_subscription_billing"(uuid, date, boolean, uuid, boolean)
  from public, anon;

grant execute
  on function "better_supabase"."run_subscription_billing"(uuid, date, boolean, uuid, boolean)
  to authenticated, service_role;

-- The charges a collect run takes: invoiced periods of subscriptions that pay
-- automatically, not in exception, with an open balance and no try waiting.
create or replace function "better_supabase"."list_subscription_charges_due" (
  tenant   uuid,
  as_of    timestamptz default null,
  max_rows integer     default 100
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_subscription_charges_due.tenant, 'subscriptions.collect'), false)) then
    raise exception 'not allowed to run subscription billing' using errcode = '42501', hint = 'SUBSCRIPTIONS_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(z.item order by z.invoiced_on, z.id), '[]'::jsonb) from (
      select y."id" as id, y."invoiced_on" as invoiced_on, jsonb_build_object('periodId', y."id", 'subscriptionId', x."id", 'invoiceId', y."invoice_id",
        'amount', (i."total" - i."paid_total" - i."credited_total")::text, 'currency', y."currency", 'attempt', y."attempts" + 1,
        'customerRef', x."customer_ref", 'paymentMethodRef', x."payment_method_ref", 'periodStart', y."period_start", 'periodEnd', y."period_end", 'title', x."title") as item
      from "better_supabase"."subscription_periods" y
      join "better_supabase"."subscriptions" x on x."id" = y."subscription_id"
      join "better_supabase"."invoices" i on i."id" = y."invoice_id"
      where y."tenant_id" = list_subscription_charges_due.tenant and x."autopay" and not x."in_exception" and x."status" = 'active'
        and y."charge_status" in ('pending', 'retry')
        and (y."next_attempt_at" is null or y."next_attempt_at" <= coalesce(list_subscription_charges_due.as_of, now()))
        and i."status" in ('issued', 'partially_paid') and i."total" - i."paid_total" - i."credited_total" > 0
      order by y."invoiced_on", y."id"
      limit least(greatest(coalesce(list_subscription_charges_due.max_rows, 100), 1), 1000)
    ) z
  );
end;
$$;

revoke execute
  on function "better_supabase"."list_subscription_charges_due"(uuid, timestamptz, integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_subscription_charges_due"(uuid, timestamptz, integer)
  to authenticated, service_role;

-- Records what a charge came to. outcome: { status: succeeded | failed |
-- reversed, paymentId, amount, failure: { reason, retryable, message },
-- nextAttemptAt }. A success pays the invoice; a failure keeps the next try
-- (or, with none left, flags the subscription in exception so the run skips it,
-- for staff to clear); a reversal takes a payment back. Recording the same
-- success twice changes nothing.
create or replace function "better_supabase"."record_subscription_charge" (
  period_id uuid,
  outcome   jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_outcome jsonb := coalesce(record_subscription_charge.outcome, '{}'::jsonb);
  v_status text := v_outcome ->> 'status';
  v_period "better_supabase"."subscription_periods"%rowtype;
  v_row "better_supabase"."subscriptions"%rowtype;
  v_open bigint;
  v_next timestamptz := nullif(v_outcome ->> 'nextAttemptAt', '')::timestamptz;
  v_reason text := coalesce(v_outcome -> 'failure' ->> 'reason', v_outcome ->> 'reason', 'other');
  v_payment uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_period from "better_supabase"."subscription_periods" y where y."id" = record_subscription_charge.period_id for update;
  if not found then
    raise exception 'no such subscription period' using errcode = 'P0002', hint = 'SUBSCRIPTION_PERIOD_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = v_period."subscription_id" for update;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.read'), false)) then
    raise exception 'no such subscription period' using errcode = 'P0002', hint = 'SUBSCRIPTION_PERIOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.collect'), false)) then
    raise exception 'not allowed to record subscription charges' using errcode = '42501', hint = 'SUBSCRIPTIONS_FORBIDDEN';
  end if;
  if v_status is null or v_status not in ('succeeded', 'failed', 'reversed') or v_period."invoice_id" is null then
    raise exception 'a charge came to succeeded, failed or reversed, on a period with an invoice' using errcode = '22023', hint = 'SUBSCRIPTION_CHARGE_INVALID';
  end if;
  if v_status = 'succeeded' then
    if v_period."charge_status" = 'succeeded' then
      return jsonb_build_object('id', v_period."id", 'organizationId', v_period."tenant_id", 'subscriptionId', v_period."subscription_id", 'periodNo', v_period."period_no",
      'periodStart', v_period."period_start", 'periodEnd', v_period."period_end", 'nominalDays', v_period."nominal_days", 'invoiceId', v_period."invoice_id",
      'recurringAmount', v_period."recurring_amount"::text, 'amount', v_period."amount"::text, 'currency', v_period."currency", 'invoicedOn', v_period."invoiced_on",
      'chargeStatus', v_period."charge_status", 'attempts', v_period."attempts", 'nextAttemptAt', v_period."next_attempt_at", 'paymentRef', v_period."payment_ref",
      'failureReason', v_period."failure_reason", 'paidAt', v_period."paid_at", 'createdAt', v_period."created_at");
    end if;
    declare
    v_hook regprocedure := to_regprocedure('"public"."before_subscription_charge"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_period."id";
    end if;
  end;
    select i."total" - i."paid_total" - i."credited_total" into v_open from "better_supabase"."invoices" i where i."id" = v_period."invoice_id";
    if coalesce(v_open, 0) > 0 then
      perform "better_supabase"."record_invoice_payment"(v_period."invoice_id", coalesce((v_outcome ->> 'amount')::bigint, v_open), v_period."currency"::text,
        now(), 'saved_method', nullif(v_outcome ->> 'paymentId', ''), null, null, null);
    end if;
    update "better_supabase"."subscription_periods" y set "charge_status" = 'succeeded', "attempts" = y."attempts" + 1, "next_attempt_at" = null, "failure_reason" = null,
        "payment_ref" = nullif(v_outcome ->> 'paymentId', ''), "paid_at" = now()
      where y."id" = v_period."id"
      returning * into v_period;
    if v_row."in_exception" and not exists (
      select 1 from "better_supabase"."subscription_periods" y where y."subscription_id" = v_row."id" and y."charge_status" in ('failed', 'retry', 'reversed')
    ) then
      update "better_supabase"."subscriptions" x set "in_exception" = false, "exception_reason" = null, "exception_at" = null, "updated_at" = now()
        where x."id" = v_row."id"
        returning * into v_row;
    end if;
    insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_row."tenant_id", v_row."id", 'charged', jsonb_build_object('periodId', v_period."id", 'amount', v_period."amount"::text), auth.uid());
    perform "better_supabase".emit_event(
    'subscription.charged',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'periodId', v_period."id", 'invoiceId', v_period."invoice_id", 'amount', v_period."amount"::text, 'currency', v_period."currency", 'attempt', v_period."attempts", 'reason', null::text, 'nextAttemptAt', null::text),
    'subscriptions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription.charged',
    category => 'billing',
    target_type => 'subscription',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'charged a subscription',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'periodId', v_period."id", 'invoiceId', v_period."invoice_id", 'amount', v_period."amount"::text, 'currency', v_period."currency", 'attempt', v_period."attempts", 'reason', null::text, 'nextAttemptAt', null::text)
  );
    declare
    v_hook regprocedure := to_regprocedure('"public"."after_subscription_charge"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_period."id";
    end if;
  end;
  elsif v_status = 'failed' then
    if v_period."charge_status" = 'succeeded' then
      raise exception 'the charge already succeeded' using errcode = 'PT409', hint = 'SUBSCRIPTION_STATUS_INVALID';
    end if;
    update "better_supabase"."subscription_periods" y set "charge_status" = case when v_next is null then 'failed' else 'retry' end, "attempts" = y."attempts" + 1,
        "next_attempt_at" = v_next, "failure_reason" = v_reason
      where y."id" = v_period."id"
      returning * into v_period;
    if v_next is null then
      update "better_supabase"."subscriptions" x set "in_exception" = true, "exception_reason" = v_reason, "exception_at" = coalesce(x."exception_at", now()), "updated_at" = now()
        where x."id" = v_row."id"
        returning * into v_row;
    end if;
    insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_row."tenant_id", v_row."id", 'charge_failed', jsonb_strip_nulls(jsonb_build_object('periodId', v_period."id", 'reason', v_reason, 'attempt', v_period."attempts", 'nextAttemptAt', v_next)), auth.uid());
    perform "better_supabase".emit_event(
    'subscription.charge_failed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'periodId', v_period."id", 'invoiceId', v_period."invoice_id", 'amount', v_period."amount"::text, 'currency', v_period."currency", 'attempt', v_period."attempts", 'reason', v_reason, 'nextAttemptAt', v_next::text),
    'subscriptions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription.charge_failed',
    category => 'billing',
    target_type => 'subscription',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'a subscription charge failed',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'periodId', v_period."id", 'invoiceId', v_period."invoice_id", 'amount', v_period."amount"::text, 'currency', v_period."currency", 'attempt', v_period."attempts", 'reason', v_reason, 'nextAttemptAt', v_next::text)
  );
    declare
    v_hook regprocedure := to_regprocedure('"public"."after_subscription_charge_failed"(uuid, integer)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::integer)', v_hook::oid::regproc)
        using v_period."id", v_period."attempts";
    end if;
  end;
  else
    select (y.value ->> 'id')::uuid into v_payment
      from jsonb_array_elements("better_supabase"."list_invoice_payments"(v_period."invoice_id") -> 'payments') y(value)
      where y.value ->> 'reference' = v_period."payment_ref" limit 1;
    if v_payment is not null then
      perform "better_supabase"."reverse_invoice_payment"(v_payment, v_reason, null);
    end if;
    update "better_supabase"."subscription_periods" y set "charge_status" = 'reversed', "failure_reason" = v_reason, "paid_at" = null
      where y."id" = v_period."id"
      returning * into v_period;
    update "better_supabase"."subscriptions" x set "in_exception" = true, "exception_reason" = v_reason, "exception_at" = coalesce(x."exception_at", now()), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
    insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_row."tenant_id", v_row."id", 'charge_failed', jsonb_build_object('periodId', v_period."id", 'reason', v_reason, 'reversed', true), auth.uid());
    perform "better_supabase".emit_event(
    'subscription.charge_failed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'periodId', v_period."id", 'invoiceId', v_period."invoice_id", 'amount', v_period."amount"::text, 'currency', v_period."currency", 'attempt', v_period."attempts", 'reason', v_reason, 'nextAttemptAt', null::text),
    'subscriptions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription.charge_failed',
    category => 'billing',
    target_type => 'subscription',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'a subscription charge failed',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'periodId', v_period."id", 'invoiceId', v_period."invoice_id", 'amount', v_period."amount"::text, 'currency', v_period."currency", 'attempt', v_period."attempts", 'reason', v_reason, 'nextAttemptAt', null::text)
  );
    declare
    v_hook regprocedure := to_regprocedure('"public"."after_subscription_charge_failed"(uuid, integer)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::integer)', v_hook::oid::regproc)
        using v_period."id", v_period."attempts";
    end if;
  end;
  end if;
  return jsonb_build_object('id', v_period."id", 'organizationId', v_period."tenant_id", 'subscriptionId', v_period."subscription_id", 'periodNo', v_period."period_no",
      'periodStart', v_period."period_start", 'periodEnd', v_period."period_end", 'nominalDays', v_period."nominal_days", 'invoiceId', v_period."invoice_id",
      'recurringAmount', v_period."recurring_amount"::text, 'amount', v_period."amount"::text, 'currency', v_period."currency", 'invoicedOn', v_period."invoiced_on",
      'chargeStatus', v_period."charge_status", 'attempts', v_period."attempts", 'nextAttemptAt', v_period."next_attempt_at", 'paymentRef', v_period."payment_ref",
      'failureReason', v_period."failure_reason", 'paidAt', v_period."paid_at", 'createdAt', v_period."created_at");
exception
  when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a charge outcome carries valid amounts and timestamps' using errcode = '22023', hint = 'SUBSCRIPTION_CHARGE_INVALID';
end;
$$;

revoke execute
  on function "better_supabase"."record_subscription_charge"(uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."record_subscription_charge"(uuid, jsonb)
  to authenticated, service_role;

-- Closes the subscriptions whose plan sets close_after_days and that have an
-- invoice unpaid for that many days (plus the plan's grace days) past its due
-- date. Returns the closed subscription ids.
create or replace function "better_supabase"."close_overdue_subscriptions" (
  tenant uuid,
  as_of  date default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."subscriptions"%rowtype;
  v_closed jsonb := '[]'::jsonb;
  v_as_of date := coalesce(close_overdue_subscriptions.as_of, current_date);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', close_overdue_subscriptions.tenant, 'subscriptions.collect'), false)) then
    raise exception 'not allowed to run subscription billing' using errcode = '42501', hint = 'SUBSCRIPTIONS_FORBIDDEN';
  end if;
  for v_row in
    select x.* from "better_supabase"."subscriptions" x
    join "better_supabase"."subscription_plans" pl on pl."id" = x."plan_id"
    where x."tenant_id" = close_overdue_subscriptions.tenant and x."status" in ('active', 'paused') and pl."close_after_days" is not null
      and exists (
        select 1 from "better_supabase"."subscription_periods" y join "better_supabase"."invoices" i on i."id" = y."invoice_id"
        where y."subscription_id" = x."id" and i."status" in ('issued', 'partially_paid')
          and i."due_on" + pl."grace_days" + pl."close_after_days" < v_as_of)
    order by x."id"
    for update of x
  loop
    declare
    v_hook regprocedure := to_regprocedure('"public"."before_subscription_close"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
    update "better_supabase"."subscriptions" x set "status" = 'closed', "closed_at" = now(),
      "close_reason" = coalesce(x."close_reason", 'unpaid'), "next_invoice_date" = null, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    insert into "better_supabase"."subscription_events" ("tenant_id", "subscription_id", "type", "data", "actor_id")
    values (v_row."tenant_id", v_row."id", 'closed', jsonb_strip_nulls(jsonb_build_object('reason', v_row."close_reason")), auth.uid());
    perform "better_supabase".emit_event(
    'subscription.closed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception"),
    'subscriptions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/subscriptions'
  );
  perform better_supabase.audit_event(
    event_type => 'subscription.closed',
    category => 'billing',
    target_type => 'subscription',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'closed a subscription',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'planId', v_row."plan_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'currency', v_row."currency", 'inException', v_row."in_exception")
  );
    declare
    v_hook regprocedure := to_regprocedure('"public"."after_subscription_close"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
    v_closed := v_closed || to_jsonb(v_row."id");
  end loop;
  return v_closed;
end;
$$;

revoke execute
  on function "better_supabase"."close_overdue_subscriptions"(uuid, date)
  from public, anon;

grant execute
  on function "better_supabase"."close_overdue_subscriptions"(uuid, date)
  to authenticated, service_role;

-- The next periods a subscription would bill from its lines and dates as they
-- stand: the schedule a renewal regenerates. Scheduled changes are not applied.
create or replace function "better_supabase"."preview_subscription_schedule" (
  subscription_id uuid,
  periods         integer default 6
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."subscriptions"%rowtype;
  v_w record;
  v_out jsonb := '[]'::jsonb;
  v_lines jsonb;
  v_guard integer := 0;
  v_amount bigint;
begin
  select * into v_row from "better_supabase"."subscriptions" x where x."id" = preview_subscription_schedule.subscription_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'subscriptions.read'), false)) then
    raise exception 'no such subscription you can read' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  if v_row."status" = 'closed' then
    return v_out;
  end if;
  while jsonb_array_length(v_out) < least(greatest(coalesce(preview_subscription_schedule.periods, 6), 1), 120) and v_guard < 2000 loop
    v_guard := v_guard + 1;
    select * into v_w from "better_supabase"."subscription_window"(v_row."anchor_date", v_row."start_date", v_row."interval_unit", v_row."interval_count", v_row."period_no", v_row."resume_from", v_row."end_date", v_row."billing_mode");
    exit when v_row."end_date" is not null and (v_w.nominal_start > v_row."end_date" or v_w.period_start > v_row."end_date");
    if v_w.period_end > v_w.period_start then
      v_lines := "better_supabase"."subscription_period_lines"(v_row."id", v_w.period_start, v_w.period_end, v_w.nominal_days);
      select coalesce(sum(round((o.value ->> 'quantity')::numeric * (o.value ->> 'unitAmount')::bigint)), 0)::bigint into v_amount from jsonb_array_elements(v_lines) o;
      v_out := v_out || jsonb_build_array(jsonb_build_object('periodNo', v_row."period_no", 'periodStart', v_w.period_start, 'periodEnd', v_w.period_end,
        'invoiceOn', v_w.invoice_on, 'amount', v_amount::text, 'currency', v_row."currency"));
    end if;
    v_row."period_no" := v_row."period_no" + 1;
    v_row."resume_from" := null;
  end loop;
  return v_out;
end;
$$;

revoke execute
  on function "better_supabase"."preview_subscription_schedule"(uuid, integer)
  from public, anon;

grant execute
  on function "better_supabase"."preview_subscription_schedule"(uuid, integer)
  to authenticated, service_role;

-- MRR and ARR per currency (each line's price normalized to a month), the
-- subscriptions by status, and over the 30 days to as_of the new and churned
-- ones and the retention of those that started before the window.
create or replace function "better_supabase"."subscription_metrics" (
  tenant uuid,
  as_of  date default null
)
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', subscription_metrics.tenant, 'subscriptions.read'), false)) then
    raise exception 'not allowed to read subscriptions' using errcode = '42501', hint = 'SUBSCRIPTIONS_FORBIDDEN';
  end if;
  select count(*) filter (where x."start_date" <= v_as_of - 30 and x."status" <> 'draft' and (x."closed_at" is null or x."closed_at"::date > v_as_of - 30)),
    count(*) filter (where x."start_date" <= v_as_of - 30 and x."status" <> 'draft' and x."closed_at"::date > v_as_of - 30 and x."closed_at"::date <= v_as_of)
    into v_opening, v_churned
    from "better_supabase"."subscriptions" x where x."tenant_id" = subscription_metrics.tenant;
  return jsonb_build_object(
    'asOf', v_as_of,
    'currencies', coalesce((
      select jsonb_agg(jsonb_build_object('currency', z.currency, 'mrr', round(z.mrr)::bigint::text, 'arr', round(z.mrr * 12)::bigint::text, 'subscriptions', z.n) order by z.currency)
      from (
        select m.currency, sum(m.monthly) as mrr, count(*) as n from (
          select x."id", x."currency" as currency,
            sum(round(y."quantity" * y."unit_price")) * case x."interval_unit" when 'week' then 52.0 / 12 when 'year' then 1.0 / 12 else 1 end / x."interval_count" as monthly
          from "better_supabase"."subscriptions" x join "better_supabase"."subscription_lines" y on y."subscription_id" = x."id"
          where x."tenant_id" = subscription_metrics.tenant and x."status" = 'active'
            and y."starts_on" <= v_as_of and (y."ends_on" is null or y."ends_on" >= v_as_of)
          group by x."id", x."currency", x."interval_unit", x."interval_count"
        ) m group by m.currency
      ) z), '[]'::jsonb),
    'active', (select count(*) from "better_supabase"."subscriptions" x where x."tenant_id" = subscription_metrics.tenant and x."status" = 'active'),
    'paused', (select count(*) from "better_supabase"."subscriptions" x where x."tenant_id" = subscription_metrics.tenant and x."status" = 'paused'),
    'inException', (select count(*) from "better_supabase"."subscriptions" x where x."tenant_id" = subscription_metrics.tenant and x."in_exception" and x."status" <> 'closed'),
    'new', (select count(*) from "better_supabase"."subscriptions" x where x."tenant_id" = subscription_metrics.tenant and x."status" <> 'draft' and x."start_date" > v_as_of - 30 and x."start_date" <= v_as_of),
    'churned', (select count(*) from "better_supabase"."subscriptions" x where x."tenant_id" = subscription_metrics.tenant and x."closed_at"::date > v_as_of - 30 and x."closed_at"::date <= v_as_of),
    'opening', v_opening,
    'retention', case when v_opening > 0 then round((v_opening - v_churned)::numeric / v_opening, 4) end
  );
end;
$$;

revoke execute on function "better_supabase"."subscription_metrics"(uuid, date) from public, anon;

grant execute
  on function "better_supabase"."subscription_metrics"(uuid, date)
  to authenticated, service_role;

-- Moves this module's rows from one subject record to another when
-- better_supabase.merge_subject_refs merges them.
create or replace function "better_supabase"."subscriptions_subject_merge" (
  subject_table text,
  keep          text,
  drop          text
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_type text;
  v_keep text := keep;
  v_drop text := drop;
begin
  for v_type in select unnest(case subject_table when 'better_supabase.messages' then array['message'] when 'better_supabase.conversations' then array['conversation'] when 'better_supabase.channels' then array['channel'] when 'better_supabase.companies' then array['company'] when 'better_supabase.people' then array['person'] when 'better_supabase.deals' then array['deal'] when 'better_supabase.courses' then array['course'] when 'better_supabase.posts' then array['post'] when 'better_supabase.activities' then array['activity'] when 'better_supabase.quotes' then array['quote'] when 'better_supabase.work_items' then array['work_item'] when 'better_supabase.work_projects' then array['work_project'] when 'better_supabase.employees' then array['employee'] when 'better_supabase.ledger_accounts' then array['ledger_account'] when 'better_supabase.invoices' then array['invoice'] when 'better_supabase.products' then array['product'] when 'better_supabase.product_variants' then array['product_variant'] when 'better_supabase.rfqs' then array['rfq'] when 'better_supabase.tills' then array['till'] when 'better_supabase.orders' then array['order'] when 'better_supabase.calendar_events' then array['calendar_event'] when 'better_supabase.bookings' then array['booking'] when 'better_supabase.assets' then array['asset'] when 'better_supabase.asset_locations' then array['asset_location'] when 'better_supabase.leases' then array['lease'] when 'better_supabase.rentals' then array['rental'] when 'better_supabase.financing_agreements' then array['financing_agreement'] when 'better_supabase.subscriptions' then array['subscription'] when 'better_supabase.value_wallets' then array['value_wallet'] when 'better_supabase.custom_object_records' then array['custom_object_record'] when 'better_supabase.expense_reports' then array['expense_report'] when 'better_supabase.expense_lines' then array['expense_line'] when 'better_supabase.donation_funds' then array['donation_fund'] when 'better_supabase.warranty_claims' then array['warranty_claim'] when 'better_supabase.work_orders' then array['work_order'] when 'better_supabase.shipments' then array['shipment'] when 'better_supabase.contracts' then array['contract'] when 'better_supabase.controls' then array['control'] when 'better_supabase.compliance_policies' then array['compliance_policy'] when 'better_supabase.qualification_types' then array['qualification_type'] when 'better_supabase.risks' then array['risk'] when 'better_supabase.cases' then array['case'] when 'better_supabase.inspections' then array['inspection'] when 'better_supabase.inspection_programs' then array['inspection_program'] when 'better_supabase.inspection_findings' then array['inspection_finding'] when 'better_supabase.forms' then array['form'] when 'better_supabase.meetings' then array['meeting'] when 'better_supabase.meeting_decisions' then array['meeting_decision'] when 'better_supabase.maintenance_plans' then array['maintenance_plan'] when 'better_supabase.dam_usage_rights' then array['dam_usage_right'] when 'better_supabase.lims_samples' then array['lims_sample'] when 'better_supabase.tax_codes' then array['tax_code'] when 'better_supabase.production_orders' then array['production_order'] when 'better_supabase.work_centers' then array['work_center'] when 'better_supabase.bank_accounts' then array['bank_account'] when 'better_supabase.care_plans' then array['care_plan'] when 'better_supabase.incidents' then array['incident'] when 'better_supabase.advisories' then array['advisory'] when 'better_supabase.advisory_products' then array['advisory_product'] when 'better_supabase.vulnerabilities' then array['vulnerability'] when 'better_supabase.content_entries' then array['content_entry'] when 'better_supabase.documents' then array['document'] when 'public.customers' then array['customer'] when 'better_supabase.drive_nodes' then array['drive_node'] when 'public.organizations' then array['organization'] when 'better_supabase.applications' then array['application'] when 'public.change_requests' then array['change_request'] when 'public.projects' then array['project'] when 'public.tasks' then array['task'] else '{}'::text[] end) loop
    update "better_supabase"."subscriptions" x set "party_id" = v_keep where x."party_type" = v_type and x."party_id" = v_drop;
  end loop;
end;
$$;

revoke execute
  on function "better_supabase"."subscriptions_subject_merge"(text, text, text)
  from public, anon, authenticated;

comment on function "better_supabase"."subscriptions_subject_merge"(text, text, text) is
  'better-supabase:subject-merge';

-- B14: subscription origin columns, start_subscription_for, change_subscription_quantity
alter table "better_supabase"."subscriptions"
  add column origin_document text,
  add column origin_id uuid,
  add column origin_line_id uuid,
  add column quantity numeric not null default 1 constraint bsb_subscriptions_quantity_check
    check (quantity > 0);

create unique index bsb_subscriptions_origin_idx
  on "better_supabase"."subscriptions"
    ("tenant_id", origin_document, origin_id, coalesce(origin_line_id,
    '00000000-0000-0000-0000-000000000000'::uuid))
  where origin_document is not null and origin_id is not null;

create or replace function "better_supabase"."start_subscription_for" (
  origin_type text,
  origin_id   uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  _row "better_supabase"."subscriptions"%rowtype;
  _started integer := 0;
begin
  for _row in
    select * from "better_supabase"."subscriptions"
    where origin_document = start_subscription_for.origin_type
      and origin_id = start_subscription_for.origin_id
      and status = 'draft'
  loop
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'subscriptions.manage'), false)) then
      raise exception 'not allowed to manage subscriptions' using errcode = '42501', hint = 'SUBSCRIPTION_FORBIDDEN';
    end if;
    update "better_supabase"."subscriptions" set status = 'active', updated_at = now() where id = _row.id;
    _started := _started + 1;
  end loop;
  return jsonb_build_object('started', _started);
end;
$$;

create or replace function "better_supabase"."change_subscription_quantity" (
  subscription_id uuid,
  new_quantity    numeric,
  on_date         date    default current_date,
  prorate         boolean default true
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  _row "better_supabase"."subscriptions"%rowtype;
  _prev numeric;
begin
  select * into _row from "better_supabase"."subscriptions" where id = subscription_id;
  if not found then
    raise exception 'Subscription not found' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'subscriptions.read'), false)) then
    raise exception 'Subscription not found' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'subscriptions.manage'), false)) then
    raise exception 'not allowed to manage subscriptions' using errcode = '42501', hint = 'SUBSCRIPTION_FORBIDDEN';
  end if;
  _prev := _row.quantity;
  update "better_supabase"."subscriptions" set quantity = new_quantity, updated_at = now() where id = subscription_id;
  return jsonb_build_object(
    'id', subscription_id,
    'previousQuantity', _prev,
    'quantity', new_quantity,
    'onDate', on_date,
    'prorate', prorate
  );
end;
$$;

create trigger bsb_transition_subscription
  before insert or update of "status" on "better_supabase"."subscriptions"
  for each row
  execute function better_supabase.bsb_transition_subscription();

create trigger bsb_insert_status_subscription
  before insert on "better_supabase"."subscriptions"
  for each row
  execute function better_supabase.bsb_insert_status_subscription();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."subscription_plans"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('subscriptions.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."subscription_plans"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."subscription_plans"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."subscription_plans"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."subscription_plan_prices"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('subscriptions.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."subscription_plan_prices"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."subscription_plan_prices"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."subscription_plan_prices"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."subscriptions"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('subscriptions.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."subscriptions"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."subscriptions"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."subscriptions"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."subscription_lines"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('subscriptions.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."subscription_lines"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."subscription_lines"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."subscription_lines"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."subscription_periods"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('subscriptions.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."subscription_periods"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."subscription_periods"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."subscription_periods"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."subscription_events"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('subscriptions.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."subscription_events"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."subscription_events"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."subscription_events"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."subscription_changes"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('subscriptions.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."subscription_changes"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."subscription_changes"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."subscription_changes"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at
  before update on "better_supabase"."subscription_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."subscription_plan_prices"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."subscriptions"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger "bsb_search_subscription_index"
  after insert or delete on "better_supabase"."subscriptions"
  for each row
  execute function "better_supabase"."search_index_row"('subscription', 'id');

create trigger "bsb_search_subscription_index_u"
  after update of "id", "tenant_id", "title" on "better_supabase"."subscriptions"
  for each row
  when
    (old."id" is distinct from new."id" or old."tenant_id" is distinct from new."tenant_id" or
    old."title" is distinct from new."title")
  execute function "better_supabase"."search_index_row"('subscription', 'id');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.subscriptions deferrable initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"subscription","event_prefix":"subscription"}');

create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.subscription_plans deferrable
    initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"subscription_plan","event_prefix":"subscription_plan"}');

-- blocks.subscriptions.api: entry points for the Data API.
create schema if not exists "api";

grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."save_subscription_plan" (
  tenant uuid,
  item   jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."save_subscription_plan"($1, $2) $$;

revoke execute on function "api"."save_subscription_plan"(uuid, jsonb) from public, anon;

grant execute on function "api"."save_subscription_plan"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."set_subscription_plan_price" (
  plan_id   uuid,
  pricelist text,
  currency  text,
  price     bigint
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_subscription_plan_price"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."set_subscription_plan_price"(uuid, text, text, bigint)
  from public, anon;

grant execute
  on function "api"."set_subscription_plan_price"(uuid, text, text, bigint)
  to authenticated, service_role;

create or replace function "api"."list_subscription_plans" (
  tenant           uuid,
  include_inactive boolean default false
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_subscription_plans"($1, $2) $$;

revoke execute on function "api"."list_subscription_plans"(uuid, boolean) from public, anon;

grant execute
  on function "api"."list_subscription_plans"(uuid, boolean)
  to authenticated, service_role;

create or replace function "api"."create_subscription" (
  tenant     uuid,
  plan_id    uuid,
  party_type text,
  party_id   text,
  options    jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."create_subscription"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."create_subscription"(uuid, uuid, text, text, jsonb)
  from public, anon;

grant execute
  on function "api"."create_subscription"(uuid, uuid, text, text, jsonb)
  to authenticated, service_role;

create or replace function "api"."activate_subscription" (
  subscription_id uuid,
  on_date         date default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."activate_subscription"($1, $2) $$;

revoke execute on function "api"."activate_subscription"(uuid, date) from public, anon;

grant execute on function "api"."activate_subscription"(uuid, date) to authenticated, service_role;

create or replace function "api"."pause_subscription" (
  subscription_id uuid,
  resume_on       date default null,
  reason          text default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."pause_subscription"($1, $2, $3) $$;

revoke execute on function "api"."pause_subscription"(uuid, date, text) from public, anon;

grant execute
  on function "api"."pause_subscription"(uuid, date, text)
  to authenticated, service_role;

create or replace function "api"."resume_subscription" (
  subscription_id uuid,
  on_date         date default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."resume_subscription"($1, $2) $$;

revoke execute on function "api"."resume_subscription"(uuid, date) from public, anon;

grant execute on function "api"."resume_subscription"(uuid, date) to authenticated, service_role;

create or replace function "api"."terminate_subscription" (
  subscription_id uuid,
  end_date        date,
  reason          text default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."terminate_subscription"($1, $2, $3) $$;

revoke execute on function "api"."terminate_subscription"(uuid, date, text) from public, anon;

grant execute
  on function "api"."terminate_subscription"(uuid, date, text)
  to authenticated, service_role;

create or replace function "api"."cancel_subscription_termination" (
  subscription_id uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."cancel_subscription_termination"($1) $$;

revoke execute on function "api"."cancel_subscription_termination"(uuid) from public, anon;

grant execute
  on function "api"."cancel_subscription_termination"(uuid)
  to authenticated, service_role;

create or replace function "api"."close_subscription" (
  subscription_id uuid,
  reason          text    default null,
  force           boolean default false
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."close_subscription"($1, $2, $3) $$;

revoke execute on function "api"."close_subscription"(uuid, text, boolean) from public, anon;

grant execute
  on function "api"."close_subscription"(uuid, text, boolean)
  to authenticated, service_role;

create or replace function "api"."renew_subscription" (
  subscription_id uuid,
  options         jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."renew_subscription"($1, $2) $$;

revoke execute on function "api"."renew_subscription"(uuid, jsonb) from public, anon;

grant execute on function "api"."renew_subscription"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."change_subscription" (
  subscription_id uuid,
  change          jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."change_subscription"($1, $2) $$;

revoke execute on function "api"."change_subscription"(uuid, jsonb) from public, anon;

grant execute on function "api"."change_subscription"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."upsell_subscription" (
  subscription_id uuid,
  line            jsonb,
  on_date         date  default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsell_subscription"($1, $2, $3) $$;

revoke execute on function "api"."upsell_subscription"(uuid, jsonb, date) from public, anon;

grant execute
  on function "api"."upsell_subscription"(uuid, jsonb, date)
  to authenticated, service_role;

create or replace function "api"."set_subscription_payment" (
  subscription_id uuid,
  payment         jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_subscription_payment"($1, $2) $$;

revoke execute on function "api"."set_subscription_payment"(uuid, jsonb) from public, anon;

grant execute
  on function "api"."set_subscription_payment"(uuid, jsonb)
  to authenticated, service_role;

create or replace function "api"."clear_subscription_exception" (
  subscription_id uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."clear_subscription_exception"($1) $$;

revoke execute on function "api"."clear_subscription_exception"(uuid) from public, anon;

grant execute on function "api"."clear_subscription_exception"(uuid) to authenticated, service_role;

create or replace function "api"."get_subscription" (
  subscription_id uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."get_subscription"($1) $$;

revoke execute on function "api"."get_subscription"(uuid) from public, anon;

grant execute on function "api"."get_subscription"(uuid) to authenticated, service_role;

create or replace function "api"."list_subscriptions" (
  tenant  uuid,
  filters jsonb default '{}'
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_subscriptions"($1, $2) $$;

revoke execute on function "api"."list_subscriptions"(uuid, jsonb) from public, anon;

grant execute on function "api"."list_subscriptions"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."list_subscription_lines" (
  subscription_id uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_subscription_lines"($1) $$;

revoke execute on function "api"."list_subscription_lines"(uuid) from public, anon;

grant execute on function "api"."list_subscription_lines"(uuid) to authenticated, service_role;

create or replace function "api"."list_subscription_periods" (
  subscription_id uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_subscription_periods"($1) $$;

revoke execute on function "api"."list_subscription_periods"(uuid) from public, anon;

grant execute on function "api"."list_subscription_periods"(uuid) to authenticated, service_role;

create or replace function "api"."list_subscription_events" (
  subscription_id uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_subscription_events"($1) $$;

revoke execute on function "api"."list_subscription_events"(uuid) from public, anon;

grant execute on function "api"."list_subscription_events"(uuid) to authenticated, service_role;

create or replace function "api"."list_subscription_changes" (
  subscription_id uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_subscription_changes"($1) $$;

revoke execute on function "api"."list_subscription_changes"(uuid) from public, anon;

grant execute on function "api"."list_subscription_changes"(uuid) to authenticated, service_role;

create or replace function "api"."run_subscription_billing" (
  tenant            uuid,
  as_of             date    default null,
  pro_forma         boolean default false,
  only_subscription uuid    default null,
  issue             boolean default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."run_subscription_billing"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."run_subscription_billing"(uuid, date, boolean, uuid, boolean)
  from public, anon;

grant execute
  on function "api"."run_subscription_billing"(uuid, date, boolean, uuid, boolean)
  to authenticated, service_role;

create or replace function "api"."list_subscription_charges_due" (
  tenant   uuid,
  as_of    timestamptz default null,
  max_rows integer     default 100
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_subscription_charges_due"($1, $2, $3) $$;

revoke execute
  on function "api"."list_subscription_charges_due"(uuid, timestamptz, integer)
  from public, anon;

grant execute
  on function "api"."list_subscription_charges_due"(uuid, timestamptz, integer)
  to authenticated, service_role;

create or replace function "api"."record_subscription_charge" (
  period_id uuid,
  outcome   jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."record_subscription_charge"($1, $2) $$;

revoke execute on function "api"."record_subscription_charge"(uuid, jsonb) from public, anon;

grant execute
  on function "api"."record_subscription_charge"(uuid, jsonb)
  to authenticated, service_role;

create or replace function "api"."close_overdue_subscriptions" (
  tenant uuid,
  as_of  date default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."close_overdue_subscriptions"($1, $2) $$;

revoke execute on function "api"."close_overdue_subscriptions"(uuid, date) from public, anon;

grant execute
  on function "api"."close_overdue_subscriptions"(uuid, date)
  to authenticated, service_role;

create or replace function "api"."preview_subscription_schedule" (
  subscription_id uuid,
  periods         integer default 6
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."preview_subscription_schedule"($1, $2) $$;

revoke execute on function "api"."preview_subscription_schedule"(uuid, integer) from public, anon;

grant execute
  on function "api"."preview_subscription_schedule"(uuid, integer)
  to authenticated, service_role;

create or replace function "api"."subscription_metrics" (
  tenant uuid,
  as_of  date default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."subscription_metrics"($1, $2) $$;

revoke execute on function "api"."subscription_metrics"(uuid, date) from public, anon;

grant execute on function "api"."subscription_metrics"(uuid, date) to authenticated, service_role;
