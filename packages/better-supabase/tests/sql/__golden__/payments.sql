-- ==== alone: schema supabase/schemas/900_better_supabase_193_payments.sql
-- better-supabase module: payments
-- @bsb-block payments@1 managed
-- @bsb-hash sha256:afe583570d3e9f2aff52cebb33dafc54b8b3858cdf055db1d1fdaa3ef8e28327
-- Provider payments over any payable record (an invoice, an order, a booking): each tenant's provider accounts such as Stripe Connect, payments with an idempotency key in bigint minor units mirroring the provider's status, refunds, disputes, saved methods and provider mandates as references only, SEPA mandates kept per payer with their sequence, revocation and a retry policy after a reversal, and provider webhooks applied once per event id. A payment that succeeds on an invoice or an order is recorded by that block.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Payments: provider payments over any payable record. A tenant's provider
-- accounts (Stripe Connect), payments bound to a record with an idempotency
-- key and a mirror of the provider's status, refunds, disputes, saved methods
-- and mandates as provider references, and provider webhooks applied once.
-- A payment that succeeds on an invoice or an order is recorded there.

-- A tenant's account with a payment provider, such as a Stripe Connect
-- account. reference is the provider's account id, never a key: a tenant's
-- own API key lives in the credentials block and credential_ref names it.
create table "better_supabase"."payment_accounts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "provider" text not null constraint bsb_payment_accounts_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "reference" text not null constraint bsb_payment_accounts_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "status" text not null default 'pending' constraint bsb_payment_accounts_status_check check ("status" in ('pending', 'active', 'restricted', 'disabled')),
  -- The provider's capabilities, such as { "card_payments": "active" }.
  "capabilities" jsonb not null default '{}'::jsonb,
  "is_default" boolean not null default false,
  "credential_ref" text,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("provider", "reference")
);
create index "payment_accounts_tenant_idx" on "better_supabase"."payment_accounts" ("tenant_id", "provider");
create unique index "payment_accounts_default_idx" on "better_supabase"."payment_accounts" ("tenant_id", "provider") where "is_default";
alter table "better_supabase"."payment_accounts" enable row level security;
revoke all on "better_supabase"."payment_accounts" from public, anon, authenticated;
grant select on "better_supabase"."payment_accounts" to authenticated;
grant all on "better_supabase"."payment_accounts" to service_role;
create policy bsb_payment_accounts_read on "better_supabase"."payment_accounts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A payment for a payable record (subject_type, subject_id): an invoice, an
-- order, a booking or any registered subject. A mirror of the provider's
-- payment: reference is its id, and status, captured and refunded follow its
-- webhooks. Money is minor units (ADR 0037). The client secret is never
-- stored.
create table "better_supabase"."payments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "account_id" uuid references "better_supabase"."payment_accounts" ("id") on delete restrict,
  "provider" text not null constraint bsb_payments_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "reference" text constraint bsb_payments_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 255),
  "idempotency_key" text not null constraint bsb_payments_idempotency_key_check check (length("idempotency_key") >= 1 and length("idempotency_key") <= 255),
  "amount" bigint not null constraint bsb_payments_amount_check check ("amount" > 0),
  "currency" char(3) not null constraint bsb_payments_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "captured" bigint not null default 0 constraint bsb_payments_captured_check check ("captured" >= 0),
  "refunded" bigint not null default 0 constraint bsb_payments_refunded_check check ("refunded" >= 0),
  "status" text not null default 'requires_action' constraint bsb_payments_status_check check ("status" in ('requires_action', 'processing', 'authorized', 'succeeded', 'failed', 'cancelled')),
  "capture_method" text not null default 'automatic' constraint bsb_payments_capture_method_check check ("capture_method" in ('automatic', 'manual')),
  "customer" text constraint bsb_payments_customer_check check ("customer" is null or length("customer") <= 255),
  "failure_code" text constraint bsb_payments_failure_code_check check ("failure_code" is null or length("failure_code") <= 100),
  "failure_reason" text constraint bsb_payments_failure_reason_check check ("failure_reason" is null or length("failure_reason") <= 100),
  "description" text constraint bsb_payments_description_check check ("description" is null or length("description") <= 1000),
  "metadata" jsonb not null default '{}'::jsonb,
  -- When the payable's own block recorded the payment (an invoice payment,
  -- an order's paid total).
  "settled_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "idempotency_key"),
  constraint bsb_payments_check check ("refunded" <= "captured")
);
create unique index "payments_reference_idx" on "better_supabase"."payments" ("provider", "reference") where "reference" is not null;
create index "payments_subject_idx" on "better_supabase"."payments" ("tenant_id", "subject_type", "subject_id");
create index "payments_tenant_idx" on "better_supabase"."payments" ("tenant_id", "status", "created_at" desc);
create index "payments_account_idx" on "better_supabase"."payments" ("account_id") where "account_id" is not null;
alter table "better_supabase"."payments" enable row level security;
revoke all on "better_supabase"."payments" from public, anon, authenticated;
grant select on "better_supabase"."payments" to authenticated;
grant all on "better_supabase"."payments" to service_role;
create policy bsb_payments_read on "better_supabase"."payments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A refund of a payment. reference is the provider's refund id.
create table "better_supabase"."payment_refunds" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "payment_id" uuid not null references "better_supabase"."payments" ("id") on delete cascade,
  "reference" text constraint bsb_payment_refunds_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 255),
  "idempotency_key" text not null constraint bsb_payment_refunds_idempotency_key_check check (length("idempotency_key") >= 1 and length("idempotency_key") <= 255),
  "amount" bigint not null constraint bsb_payment_refunds_amount_check check ("amount" > 0),
  "currency" char(3) not null constraint bsb_payment_refunds_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'pending' constraint bsb_payment_refunds_status_check check ("status" in ('pending', 'succeeded', 'failed', 'cancelled')),
  "reason" text constraint bsb_payment_refunds_reason_check check ("reason" is null or length("reason") <= 1000),
  "settled_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "idempotency_key")
);
create unique index "payment_refunds_reference_idx" on "better_supabase"."payment_refunds" ("payment_id", "reference") where "reference" is not null;
create index "payment_refunds_parent_idx" on "better_supabase"."payment_refunds" ("payment_id");
alter table "better_supabase"."payment_refunds" enable row level security;
revoke all on "better_supabase"."payment_refunds" from public, anon, authenticated;
grant select on "better_supabase"."payment_refunds" to authenticated;
grant all on "better_supabase"."payment_refunds" to service_role;
create policy bsb_payment_refunds_read on "better_supabase"."payment_refunds"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A dispute (chargeback) the payer opened with their bank. reference is the
-- provider's dispute id.
create table "better_supabase"."payment_disputes" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "payment_id" uuid not null references "better_supabase"."payments" ("id") on delete cascade,
  "reference" text not null constraint bsb_payment_disputes_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "amount" bigint not null constraint bsb_payment_disputes_amount_check check ("amount" >= 0),
  "currency" char(3) not null constraint bsb_payment_disputes_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'needs_response' constraint bsb_payment_disputes_status_check check ("status" in ('needs_response', 'under_review', 'won', 'lost')),
  "reason" text constraint bsb_payment_disputes_reason_check check ("reason" is null or length("reason") <= 100),
  "evidence_due_at" timestamptz,
  "closed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("payment_id", "reference")
);
create index "payment_disputes_tenant_idx" on "better_supabase"."payment_disputes" ("tenant_id", "status");
alter table "better_supabase"."payment_disputes" enable row level security;
revoke all on "better_supabase"."payment_disputes" from public, anon, authenticated;
grant select on "better_supabase"."payment_disputes" to authenticated;
grant all on "better_supabase"."payment_disputes" to service_role;
create policy bsb_payment_disputes_read on "better_supabase"."payment_disputes"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A payment method saved with the provider for a payer (a registered
-- subject): only the provider's reference and what a list shows (brand, last
-- four digits, expiry) and, for a debit, its mandate. Never card data.
create table "better_supabase"."payment_methods" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "payer_type" text not null,
  "payer_id" text not null,
  "provider" text not null constraint bsb_payment_methods_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "customer" text constraint bsb_payment_methods_customer_check check ("customer" is null or length("customer") <= 255),
  "reference" text not null constraint bsb_payment_methods_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "type" text not null constraint bsb_payment_methods_type_check check ("type" ~ '^[a-z][a-z0-9_]{0,39}$'),
  "brand" text constraint bsb_payment_methods_brand_check check ("brand" is null or length("brand") <= 40),
  "last4" text constraint bsb_payment_methods_last4_check check ("last4" is null or "last4" ~ '^[0-9A-Za-z]{4}$'),
  "expires" text constraint bsb_payment_methods_expires_check check ("expires" is null or "expires" ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  "mandate_reference" text constraint bsb_payment_methods_mandate_reference_check check ("mandate_reference" is null or length("mandate_reference") <= 255),
  "mandate_status" text constraint bsb_payment_methods_mandate_status_check check ("mandate_status" is null or "mandate_status" in ('pending', 'active', 'inactive')),
  "is_default" boolean not null default false,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("provider", "reference")
);
create index "payment_methods_payer_idx" on "better_supabase"."payment_methods" ("tenant_id", "payer_type", "payer_id");
create unique index "payment_methods_default_idx" on "better_supabase"."payment_methods" ("tenant_id", "payer_type", "payer_id") where "is_default";
alter table "better_supabase"."payment_methods" enable row level security;
revoke all on "better_supabase"."payment_methods" from public, anon, authenticated;
grant select on "better_supabase"."payment_methods" to authenticated;
grant all on "better_supabase"."payment_methods" to service_role;
create policy bsb_payment_methods_read on "better_supabase"."payment_methods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- Provider webhook events applied once: a redelivered event id changes
-- nothing. Only the service role reads it.
create table "better_supabase"."payment_provider_events" (
  "provider" text not null,
  "event_id" text not null constraint bsb_payment_provider_events_event_id_check check (length("event_id") >= 1 and length("event_id") <= 255),
  "type" text not null,
  "payment_id" uuid references "better_supabase"."payments" ("id") on delete cascade,
  "outcome" text not null constraint bsb_payment_provider_events_outcome_check check ("outcome" in ('applied', 'ignored')),
  "received_at" timestamptz not null default now(),
  primary key ("provider", "event_id")
);
create index "payment_provider_events_target_idx" on "better_supabase"."payment_provider_events" ("payment_id") where "payment_id" is not null;
alter table "better_supabase"."payment_provider_events" enable row level security;
revoke all on "better_supabase"."payment_provider_events" from public, anon, authenticated;
grant all on "better_supabase"."payment_provider_events" to service_role;

-- Provider payouts to a tenant's bank account (stored from payout.* webhooks;
-- bank-feed matching is handled separately by the outbound/banking layer).
create table "better_supabase"."payment_payouts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid references "better_supabase"."payment_accounts" ("id") on delete set null,
  "provider" text not null constraint bsb_payment_payouts_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "reference" text not null constraint bsb_payment_payouts_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "amount" bigint not null,
  "currency" char(3) not null constraint bsb_payment_payouts_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'pending' constraint bsb_payment_payouts_status_check check ("status" in ('pending', 'in_transit', 'paid', 'failed', 'cancelled')),
  "arrival_date" date,
  "failure_code" text constraint bsb_payment_payouts_failure_code_check check ("failure_code" is null or length("failure_code") <= 100),
  "failure_reason" text constraint bsb_payment_payouts_failure_reason_check check ("failure_reason" is null or length("failure_reason") <= 1000),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("provider", "reference")
);
create index "payment_payouts_tenant_idx" on "better_supabase"."payment_payouts" ("tenant_id", "status", "created_at" desc);
create index "payment_payouts_account_idx" on "better_supabase"."payment_payouts" ("account_id");
alter table "better_supabase"."payment_payouts" enable row level security;
revoke all on "better_supabase"."payment_payouts" from public, anon, authenticated;
grant select on "better_supabase"."payment_payouts" to authenticated;
grant all on "better_supabase"."payment_payouts" to service_role;
create policy bsb_payment_payouts_read on "better_supabase"."payment_payouts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A SEPA direct debit mandate the tenant keeps for a payer (a registered
-- subject): the unique mandate reference (MndtId), the day the debtor signed,
-- the debtor's account, how many collections were made under it, and its
-- revocation. capture_id is the small online payment that captured it:
-- the mandate is pending until that payment succeeds. The retry columns hold
-- the policy after a reversal (storno): retry_after_days days after it, at
-- most retry_max_attempts times, then request_due asks for a payment request.
create table "better_supabase"."payment_mandates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "payer_type" text not null,
  "payer_id" text not null,
  "provider" text constraint bsb_payment_mandates_provider_check check ("provider" is null or length("provider") >= 1 and length("provider") <= 40),
  "reference" text not null constraint bsb_payment_mandates_reference_check check (length("reference") >= 1 and length("reference") <= 35
    and "reference" ~ '^[A-Za-z0-9/?:().,''+-]+$' and "reference" !~ '^/|/$|//'),
  "scheme" text not null default 'sepa_core' constraint bsb_payment_mandates_scheme_check check ("scheme" in ('sepa_core', 'sepa_b2b')),
  "signed_on" date not null,
  "debtor_name" text not null constraint bsb_payment_mandates_debtor_name_check check (length("debtor_name") >= 1 and length("debtor_name") <= 70),
  "debtor_iban" text not null constraint bsb_payment_mandates_debtor_iban_check check ("debtor_iban" ~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'),
  "debtor_bic" text constraint bsb_payment_mandates_debtor_bic_check check ("debtor_bic" is null or "debtor_bic" ~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$'),
  "one_off" boolean not null default false,
  "status" text not null default 'pending' constraint bsb_payment_mandates_status_check check ("status" in ('pending', 'active', 'revoked', 'completed')),
  "collections" integer not null default 0 constraint bsb_payment_mandates_collections_check check ("collections" >= 0),
  "last_collected_on" date,
  "final" boolean not null default false,
  "capture_id" uuid references "better_supabase"."payments" ("id") on delete set null,
  "activated_at" timestamptz,
  "revoked_on" date,
  "revoked_reason" text constraint bsb_payment_mandates_revoked_reason_check check ("revoked_reason" is null or length("revoked_reason") <= 1000),
  "retry_after_days" integer not null default 3 constraint bsb_payment_mandates_retry_after_days_check check ("retry_after_days" >= 1 and "retry_after_days" <= 60),
  "retry_max_attempts" integer not null default 3 constraint bsb_payment_mandates_retry_max_attempts_check check ("retry_max_attempts" >= 0 and "retry_max_attempts" <= 10),
  "retry_attempts" integer not null default 0 constraint bsb_payment_mandates_retry_attempts_check check ("retry_attempts" >= 0),
  "reversed_on" date,
  "next_retry_on" date,
  "request_due" boolean not null default false,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "reference")
);
create index "payment_mandates_payer_idx" on "better_supabase"."payment_mandates" ("tenant_id", "payer_type", "payer_id");
create index "payment_mandates_retry_idx" on "better_supabase"."payment_mandates" ("tenant_id", "next_retry_on") where "next_retry_on" is not null;
create index "payment_mandates_capture_idx" on "better_supabase"."payment_mandates" ("capture_id") where "capture_id" is not null;
alter table "better_supabase"."payment_mandates" enable row level security;
revoke all on "better_supabase"."payment_mandates" from public, anon, authenticated;
grant select on "better_supabase"."payment_mandates" to authenticated;
grant all on "better_supabase"."payment_mandates" to service_role;
create policy bsb_payment_mandates_read on "better_supabase"."payment_mandates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- Connects or updates a tenant's provider account, such as a Stripe Connect
-- account: reference is the provider's account id, credential_ref names a
-- key in the credentials block for a tenant that brings its own. The first
-- account of a provider, or one with is_default, is the one payments use.
create or replace function "better_supabase"."save_payment_account"(tenant uuid, provider text, reference text, status text default 'pending',
  capabilities jsonb default null, is_default boolean default null, credential_ref text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_accounts"%rowtype;
  v_old "better_supabase"."payment_accounts"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_payment_account.tenant, 'payments.manage'), false)) then
    raise exception 'not allowed to manage payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if coalesce(trim(save_payment_account.provider), '') = '' or coalesce(trim(save_payment_account.reference), '') = '' then
    raise exception 'an account has a provider and the provider''s account id' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  if coalesce(save_payment_account.status, 'pending') not in ('pending', 'active', 'restricted', 'disabled') then
    raise exception 'status is pending, active, restricted or disabled' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  if save_payment_account.capabilities is not null and jsonb_typeof(save_payment_account.capabilities) <> 'object' then
    raise exception 'capabilities is an object' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  select * into v_old from "better_supabase"."payment_accounts" x
    where x."provider" = save_payment_account.provider and x."reference" = save_payment_account.reference
    for update;
  if found and v_old."tenant_id" is distinct from save_payment_account.tenant then
    raise exception 'this provider account belongs to another organization' using errcode = 'PT409', hint = 'PAYMENT_ACCOUNT_TAKEN';
  end if;
  v_default := coalesce(save_payment_account.is_default, v_old."is_default", not exists (
    select 1 from "better_supabase"."payment_accounts" y where y."tenant_id" = save_payment_account.tenant and y."provider" = save_payment_account.provider and y."is_default"));
  if v_default then
    update "better_supabase"."payment_accounts" x set "is_default" = false, "updated_at" = now()
      where x."tenant_id" = save_payment_account.tenant and x."provider" = save_payment_account.provider
        and x."is_default" and x."reference" <> save_payment_account.reference;
  end if;
  insert into "better_supabase"."payment_accounts" as x ("tenant_id", "provider", "reference", "status", "capabilities", "is_default", "credential_ref")
  values (save_payment_account.tenant, save_payment_account.provider, save_payment_account.reference, coalesce(save_payment_account.status, 'pending'),
    coalesce(save_payment_account.capabilities, '{}'::jsonb), v_default, nullif(trim(save_payment_account.credential_ref), ''))
  on conflict ("provider", "reference") do update set
    "status" = excluded."status",
    "capabilities" = coalesce(save_payment_account.capabilities, x."capabilities"),
    "is_default" = excluded."is_default",
    "credential_ref" = coalesce(excluded."credential_ref", x."credential_ref"),
    "updated_at" = now()
  returning * into v_row;
  if v_old."id" is null then
    null;
  elsif v_old."status" is distinct from v_row."status" or v_old."capabilities" is distinct from v_row."capabilities"
    or v_old."is_default" is distinct from v_row."is_default" or v_old."credential_ref" is distinct from v_row."credential_ref" then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'provider', v_row."provider",
      'reference', v_row."reference", 'status', v_row."status", 'capabilities', v_row."capabilities",
      'isDefault', v_row."is_default", 'credentialRef', v_row."credential_ref",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."save_payment_account"(uuid, text, text, text, jsonb, boolean, text) from public, anon;
grant execute on function "better_supabase"."save_payment_account"(uuid, text, text, text, jsonb, boolean, text) to authenticated, service_role;

-- The tenant's provider accounts, the default ones first.
create or replace function "better_supabase"."list_payment_accounts"(tenant uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_accounts.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'provider', x."provider",
      'reference', x."reference", 'status', x."status", 'capabilities', x."capabilities",
      'isDefault', x."is_default", 'credentialRef', x."credential_ref",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."is_default" desc, x."created_at")
    from "better_supabase"."payment_accounts" x where x."tenant_id" = list_payment_accounts.tenant), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_accounts"(uuid) from public, anon;
grant execute on function "better_supabase"."list_payment_accounts"(uuid) to authenticated, service_role;

-- Opens a payment of amount (minor units) in currency for the payable record
-- subject_type/subject_id. The same idempotency_key returns the payment it
-- opened first, and refuses one for another record or amount. The account is
-- account_id, else the tenant's default account of the provider, else none
-- (the platform's own account). The TypeScript client then creates the
-- provider's payment and calls sync_payment.

create or replace function "better_supabase"."open_payment"(tenant uuid, subject_type text, subject_id text, amount bigint, currency text,
  idempotency_key text, provider text, account_id uuid default null, capture_method text default 'automatic',
  customer text default null, description text default null, metadata jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payments"%rowtype;
  v_account uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_payment.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if open_payment.amount is null or open_payment.amount <= 0 then
    raise exception 'an amount is more than zero minor units' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if open_payment.currency is null or open_payment.currency !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if coalesce(trim(open_payment.idempotency_key), '') = '' or length(open_payment.idempotency_key) > 255 then
    raise exception 'a payment has an idempotency key of 1 to 255 characters' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if coalesce(trim(open_payment.provider), '') = '' then
    raise exception 'a payment names its provider' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if coalesce(open_payment.capture_method, 'automatic') not in ('automatic', 'manual') then
    raise exception 'capture_method is automatic or manual' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if open_payment.metadata is not null and jsonb_typeof(open_payment.metadata) <> 'object' then
    raise exception 'metadata is an object' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select * into v_row from "better_supabase"."payments" x
    where x."tenant_id" = open_payment.tenant and x."idempotency_key" = open_payment.idempotency_key;
  if found then
    if v_row."subject_type" is distinct from open_payment.subject_type or v_row."subject_id" is distinct from open_payment.subject_id
      or v_row."amount" is distinct from open_payment.amount or v_row."currency" is distinct from open_payment.currency
      or v_row."provider" is distinct from open_payment.provider then
      raise exception 'this idempotency key opened a payment for another record or amount' using errcode = 'PT409', hint = 'PAYMENT_IDEMPOTENCY_CONFLICT';
    end if;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  if open_payment.subject_type is null or open_payment.subject_id is null
    or not false then
    raise exception 'the payable record is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  if open_payment.account_id is not null then
    select x."id" into v_account from "better_supabase"."payment_accounts" x
      where x."id" = open_payment.account_id and x."tenant_id" = open_payment.tenant
        and x."provider" = open_payment.provider and x."status" <> 'disabled';
    if v_account is null then
      raise exception 'the account is unknown, disabled or of another provider' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
    end if;
  else
    select x."id" into v_account from "better_supabase"."payment_accounts" x
      where x."tenant_id" = open_payment.tenant and x."provider" = open_payment.provider
        and x."is_default" and x."status" <> 'disabled';
  end if;
  insert into "better_supabase"."payments" ("tenant_id", "subject_type", "subject_id", "account_id", "provider", "idempotency_key",
    "amount", "currency", "capture_method", "customer", "description", "metadata", "created_by")
  values (open_payment.tenant, open_payment.subject_type, open_payment.subject_id, v_account, open_payment.provider, open_payment.idempotency_key,
    open_payment.amount, open_payment.currency, coalesce(open_payment.capture_method, 'automatic'), nullif(trim(open_payment.customer), ''),
    nullif(trim(open_payment.description), ''), coalesce(open_payment.metadata, '{}'::jsonb), auth.uid())
  returning * into v_row;
  
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."open_payment"(uuid, text, text, bigint, text, text, text, uuid, text, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."open_payment"(uuid, text, text, bigint, text, text, text, uuid, text, text, text, jsonb) to authenticated, service_role;

-- Mirrors what the provider reports for payment_id: its reference (set once),
-- status, captured and refunded amounts and why it failed. A succeeded or
-- cancelled payment keeps its status against a late event, and amounts only
-- grow. A succeeded payment on an invoice or an order is recorded there, once,
-- when the service role applies it. Internal: sync_payment and
-- apply_payment_event call it.
create or replace function "better_supabase"."payment_apply"(payment_id uuid, reference text, status text, captured bigint,
  refunded bigint, failure_code text, failure_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payments"%rowtype;
  v_old "better_supabase"."payments"%rowtype;
  v_status text := case payment_apply.status when 'canceled' then 'cancelled' else payment_apply.status end;
  v_captured bigint;
  v_refunded bigint;
  v_settle boolean;
  v_mandate "better_supabase"."payment_mandates"%rowtype;
begin
  select * into v_old from "better_supabase"."payments" x where x."id" = payment_apply.payment_id for update;
  if not found then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if v_status is not null and v_status not in ('requires_action', 'processing', 'authorized', 'succeeded', 'failed', 'cancelled') then
    raise exception 'unknown payment status' using errcode = '22023', hint = 'PAYMENT_STATUS_INVALID';
  end if;
  if payment_apply.reference is not null and v_old."reference" is not null and v_old."reference" <> payment_apply.reference then
    raise exception 'the payment already has another provider reference' using errcode = 'PT409', hint = 'PAYMENT_REFERENCE_CONFLICT';
  end if;
  if coalesce(payment_apply.captured, 0) < 0 or coalesce(payment_apply.refunded, 0) < 0 or payment_apply.captured > v_old."amount" then
    raise exception 'captured is zero up to the amount, and refunded zero or more' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if v_old."status" in ('succeeded', 'cancelled') or v_status is null then
    v_status := v_old."status";
  end if;
  -- Amounts only grow. A succeeded payment without a captured amount
  -- captured all of it.
  v_captured := greatest(v_old."captured", coalesce(payment_apply.captured,
    case when v_status = 'succeeded' then v_old."amount" else 0 end));
  v_refunded := least(v_captured, greatest(v_old."refunded", coalesce(payment_apply.refunded, 0)));
  update "better_supabase"."payments" x set
    "reference" = coalesce(x."reference", nullif(trim(payment_apply.reference), '')),
    "status" = v_status,
    "captured" = v_captured,
    "refunded" = v_refunded,
    "failure_code" = case when v_status = 'failed' then left(payment_apply.failure_code, 100) when v_status = 'succeeded' then null else x."failure_code" end,
    "failure_reason" = case when v_status = 'failed' then left(payment_apply.failure_reason, 100) when v_status = 'succeeded' then null else x."failure_reason" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  if v_row."status" is distinct from v_old."status" then
    case v_row."status"
      when 'authorized' then
        null;
      when 'succeeded' then
        null;
      when 'failed' then
        null;
      when 'cancelled' then
        null;
      else
        null;
    end case;
  end if;
  if v_row."status" = 'succeeded' and v_old."status" is distinct from 'succeeded' then
    select * into v_mandate from "better_supabase"."payment_mandates" m
      where m."capture_id" = v_row."id" and m."status" = 'pending' for update;
    if found then
      update "better_supabase"."payment_mandates" m set "status" = 'active', "activated_at" = now(), "updated_at" = now()
        where m."id" = v_mandate."id"
        returning * into v_mandate;
      null;
    end if;
  end if;
  if v_row."status" = 'succeeded' and v_row."settled_at" is null and v_row."captured" > 0 and coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_settle := false;
    if v_settle then
      update "better_supabase"."payments" x set "settled_at" = now() where x."id" = v_row."id" returning * into v_row;
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('changed', v_row."status" is distinct from v_old."status");
end;
$$;
revoke execute on function "better_supabase"."payment_apply"(uuid, text, text, bigint, bigint, text, text) from public, anon, authenticated;

-- What the provider answered for a payment the caller opened: its reference,
-- status and amounts. Takes payments.write.
create or replace function "better_supabase"."sync_payment"(payment_id uuid, reference text, status text, captured bigint default null,
  refunded bigint default null, failure_code text default null, failure_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."payments" x where x."id" = sync_payment.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'payments.write'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return "better_supabase"."payment_apply"(sync_payment.payment_id, sync_payment.reference, sync_payment.status, sync_payment.captured,
    sync_payment.refunded, sync_payment.failure_code, sync_payment.failure_reason);
end;
$$;
revoke execute on function "better_supabase"."sync_payment"(uuid, text, text, bigint, bigint, text, text) from public, anon;
grant execute on function "better_supabase"."sync_payment"(uuid, text, text, bigint, bigint, text, text) to authenticated, service_role;

create or replace function "better_supabase"."get_payment"(payment_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."payments"%rowtype;
begin
  select * into v_row from "better_supabase"."payments" x where x."id" = get_payment.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.read'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_payment"(uuid) from public, anon;
grant execute on function "better_supabase"."get_payment"(uuid) to authenticated, service_role;

-- Payments, latest first. filters is { status, provider, subjectType,
-- subjectId (each a value or a list), search (the provider reference or the
-- description), sort, direction, facet, count, limit, after, paged, total,
-- totalCap } (ADR 0749).
create or replace function "better_supabase"."list_payments"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_payments.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payments.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'provider') then
      raise exception 'facet is one of status, provider' using errcode = '22023', hint = 'PAYMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'provider' then (x."provider")::text end) as v
      from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_payments"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_payments"(uuid, jsonb) to authenticated, service_role;

-- Opens a refund of a succeeded payment: amount null refunds what is left
-- after the refunds so far and those still pending. The same
-- idempotency_key returns the refund it opened first. The TypeScript client
-- then asks the provider and calls sync_payment_refund.
-- @bsb-human-only
create or replace function "better_supabase"."open_payment_refund"(payment_id uuid, amount bigint default null, reason text default null,
  idempotency_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payments"%rowtype;
  v_refund "better_supabase"."payment_refunds"%rowtype;
  v_left bigint;
  v_amount bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payments" x where x."id" = open_payment_refund.payment_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if open_payment_refund.idempotency_key is not null then
    select * into v_refund from "better_supabase"."payment_refunds" x
      where x."tenant_id" = v_row."tenant_id" and x."idempotency_key" = open_payment_refund.idempotency_key;
    if found then
      if v_refund."payment_id" <> v_row."id" or (open_payment_refund.amount is not null and open_payment_refund.amount <> v_refund."amount") then
        raise exception 'this idempotency key opened a refund of another payment or amount' using errcode = 'PT409', hint = 'PAYMENT_IDEMPOTENCY_CONFLICT';
      end if;
      return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."tenant_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at") || jsonb_build_object('provider', v_row."provider", 'paymentReference', v_row."reference");
    end if;
  end if;
  if v_row."status" <> 'succeeded' or v_row."reference" is null then
    raise exception 'only a succeeded payment can be refunded' using errcode = 'PT409', hint = 'PAYMENT_NOT_REFUNDABLE';
  end if;
  v_left := v_row."captured" - v_row."refunded" - coalesce((select sum(y."amount") from "better_supabase"."payment_refunds" y
    where y."payment_id" = v_row."id" and y."status" = 'pending'), 0);
  v_amount := coalesce(open_payment_refund.amount, v_left);
  if v_amount <= 0 or v_amount > v_left then
    raise exception 'a refund is more than zero and at most what is left to refund' using errcode = '22023', hint = 'PAYMENT_REFUND_INVALID';
  end if;
  insert into "better_supabase"."payment_refunds" ("tenant_id", "payment_id", "idempotency_key", "amount", "currency", "reason", "created_by")
  values (v_row."tenant_id", v_row."id", coalesce(open_payment_refund.idempotency_key, gen_random_uuid()::text), v_amount,
    v_row."currency", left(nullif(trim(open_payment_refund.reason), ''), 1000), auth.uid())
  returning * into v_refund;
  null;
  return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."tenant_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at") || jsonb_build_object('provider', v_row."provider", 'paymentReference', v_row."reference");
end;
$$;
revoke execute on function "better_supabase"."open_payment_refund"(uuid, bigint, text, text) from public, anon;
grant execute on function "better_supabase"."open_payment_refund"(uuid, bigint, text, text) to authenticated, service_role;

-- Mirrors the provider's answer for a refund: its reference (set once) and
-- status. A finished refund keeps its status. A succeeded refund adds to the
-- payment's refunded amount and, when the payment was recorded on an invoice
-- or an order, is recorded there too. Internal.
create or replace function "better_supabase"."payment_refund_apply"(refund_id uuid, reference text, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_refund "better_supabase"."payment_refunds"%rowtype;
  v_old "better_supabase"."payment_refunds"%rowtype;
  v_row "better_supabase"."payments"%rowtype;
  v_status text := case payment_refund_apply.status when 'canceled' then 'cancelled' else payment_refund_apply.status end;
  v_settle boolean;
begin
  select * into v_old from "better_supabase"."payment_refunds" x where x."id" = payment_refund_apply.refund_id for update;
  if not found then
    raise exception 'no such refund' using errcode = 'P0002', hint = 'PAYMENT_REFUND_NOT_FOUND';
  end if;
  if v_status not in ('pending', 'succeeded', 'failed', 'cancelled') then
    raise exception 'unknown refund status' using errcode = '22023', hint = 'PAYMENT_STATUS_INVALID';
  end if;
  if payment_refund_apply.reference is not null and v_old."reference" is not null and v_old."reference" <> payment_refund_apply.reference then
    raise exception 'the refund already has another provider reference' using errcode = 'PT409', hint = 'PAYMENT_REFERENCE_CONFLICT';
  end if;
  if v_old."status" <> 'pending' then
    v_status := v_old."status";
  end if;
  update "better_supabase"."payment_refunds" x set "reference" = coalesce(x."reference", nullif(trim(payment_refund_apply.reference), '')),
    "status" = v_status, "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_refund;
  select * into v_row from "better_supabase"."payments" x where x."id" = v_refund."payment_id" for update;
  if v_refund."status" = 'succeeded' then
    update "better_supabase"."payments" x set "refunded" = least(x."captured", greatest(x."refunded", (select coalesce(sum(y."amount"), 0)
      from "better_supabase"."payment_refunds" y where y."payment_id" = x."id" and y."status" = 'succeeded'))), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  if v_refund."status" is distinct from v_old."status" then
    if v_refund."status" = 'succeeded' then
      null;
    elsif v_refund."status" in ('failed', 'cancelled') then
      null;
    end if;
  end if;
  if v_refund."status" = 'succeeded' and v_refund."settled_at" is null and v_row."settled_at" is not null and coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_settle := false;
    if v_settle then
      update "better_supabase"."payment_refunds" x set "settled_at" = now() where x."id" = v_refund."id" returning * into v_refund;
    end if;
  end if;
  return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."tenant_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at");
end;
$$;
revoke execute on function "better_supabase"."payment_refund_apply"(uuid, text, text) from public, anon, authenticated;

create or replace function "better_supabase"."sync_payment_refund"(refund_id uuid, reference text, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."payment_refunds" x where x."id" = sync_payment_refund.refund_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'payments.write'), false)) then
    raise exception 'no such refund' using errcode = 'P0002', hint = 'PAYMENT_REFUND_NOT_FOUND';
  end if;
  return "better_supabase"."payment_refund_apply"(sync_payment_refund.refund_id, sync_payment_refund.reference, sync_payment_refund.status);
end;
$$;
revoke execute on function "better_supabase"."sync_payment_refund"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."sync_payment_refund"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."list_payment_refunds"(payment_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."payments"%rowtype;
begin
  select * into v_row from "better_supabase"."payments" x where x."id" = list_payment_refunds.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.read'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'paymentId', x."payment_id",
      'reference', x."reference", 'idempotencyKey', x."idempotency_key", 'amount', x."amount"::text,
      'currency', x."currency", 'status', x."status", 'reason', x."reason",
      'settledAt', x."settled_at", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") order by x."created_at", x."id")
    from "better_supabase"."payment_refunds" x where x."payment_id" = v_row."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_refunds"(uuid) from public, anon;
grant execute on function "better_supabase"."list_payment_refunds"(uuid) to authenticated, service_role;

-- The tenant's disputes, newest first, optionally of one status.
create or replace function "better_supabase"."list_payment_disputes"(tenant uuid, status text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_disputes.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'paymentId', x."payment_id",
      'reference', x."reference", 'amount', x."amount"::text, 'currency', x."currency",
      'status', x."status", 'reason', x."reason", 'evidenceDueAt', x."evidence_due_at",
      'closedAt', x."closed_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id")
    from "better_supabase"."payment_disputes" x where x."tenant_id" = list_payment_disputes.tenant
      and (list_payment_disputes.status is null or x."status" = list_payment_disputes.status)), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_disputes"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_payment_disputes"(uuid, text) to authenticated, service_role;

-- The tenant's payouts, newest first, optionally of one status.
create or replace function "better_supabase"."list_payment_payouts"(tenant uuid, status text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_payouts.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'tenantId', x."tenant_id", 'accountId', x."account_id", 'provider', x."provider", 'reference', x."reference", 'amount', x."amount", 'currency', x."currency", 'status', x."status", 'arrivalDate', x."arrival_date", 'failureCode', x."failure_code", 'failureReason', x."failure_reason", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id")
    from "better_supabase"."payment_payouts" x where x."tenant_id" = list_payment_payouts.tenant
      and (list_payment_payouts.status is null or x."status" = list_payment_payouts.status)), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_payouts"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_payment_payouts"(uuid, text) to authenticated, service_role;

-- Saves a payment method the provider holds for a payer (a registered
-- subject). method: { reference, type, customer, brand, last4, expires
-- (YYYY-MM), mandateReference, mandateStatus, isDefault }. Only references and
-- display fields: never a card number. The same provider reference updates.
create or replace function "better_supabase"."save_payment_method"(tenant uuid, payer_type text, payer_id text, provider text, method jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_method jsonb := coalesce(save_payment_method.method, '{}'::jsonb);
  v_row "better_supabase"."payment_methods"%rowtype;
  v_old "better_supabase"."payment_methods"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_payment_method.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if save_payment_method.payer_type is null or save_payment_method.payer_id is null
    or not false then
    raise exception 'the payer is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  if coalesce(trim(save_payment_method.provider), '') = '' or coalesce(trim(v_method ->> 'reference'), '') = ''
    or coalesce(v_method ->> 'type', '') !~ '^[a-z][a-z0-9_]{0,39}$' then
    raise exception 'a method has a provider, the provider''s reference and a type' using errcode = '22023', hint = 'PAYMENT_METHOD_INVALID';
  end if;
  if coalesce(v_method ->> 'last4', '0000') !~ '^[0-9A-Za-z]{4}$' or coalesce(v_method ->> 'expires', '2000-01') !~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
    or coalesce(v_method ->> 'mandateStatus', 'active') not in ('pending', 'active', 'inactive') then
    raise exception 'last4 is four characters, expires is YYYY-MM and a mandate is pending, active or inactive' using errcode = '22023', hint = 'PAYMENT_METHOD_INVALID';
  end if;
  select * into v_old from "better_supabase"."payment_methods" x
    where x."provider" = save_payment_method.provider and x."reference" = v_method ->> 'reference' for update;
  if found and (v_old."tenant_id" is distinct from save_payment_method.tenant or v_old."payer_type" is distinct from save_payment_method.payer_type
    or v_old."payer_id" is distinct from save_payment_method.payer_id) then
    raise exception 'this payment method is saved for another payer' using errcode = 'PT409', hint = 'PAYMENT_METHOD_TAKEN';
  end if;
  v_default := coalesce((v_method ->> 'isDefault')::boolean, v_old."is_default", false);
  if v_default then
    update "better_supabase"."payment_methods" x set "is_default" = false, "updated_at" = now()
      where x."tenant_id" = save_payment_method.tenant and x."payer_type" = save_payment_method.payer_type
        and x."payer_id" = save_payment_method.payer_id and x."is_default" and x."reference" <> v_method ->> 'reference';
  end if;
  insert into "better_supabase"."payment_methods" as x ("tenant_id", "payer_type", "payer_id", "provider", "customer", "reference", "type",
    "brand", "last4", "expires", "mandate_reference", "mandate_status", "is_default", "created_by")
  values (save_payment_method.tenant, save_payment_method.payer_type, save_payment_method.payer_id, save_payment_method.provider,
    nullif(trim(v_method ->> 'customer'), ''), v_method ->> 'reference', v_method ->> 'type', nullif(trim(v_method ->> 'brand'), ''),
    v_method ->> 'last4', v_method ->> 'expires', nullif(trim(v_method ->> 'mandateReference'), ''), v_method ->> 'mandateStatus', v_default, auth.uid())
  on conflict ("provider", "reference") do update set
    "customer" = excluded."customer", "type" = excluded."type", "brand" = excluded."brand",
    "last4" = excluded."last4", "expires" = excluded."expires",
    "mandate_reference" = excluded."mandate_reference", "mandate_status" = excluded."mandate_status",
    "is_default" = excluded."is_default", "updated_at" = now()
  returning * into v_row;
  if v_old."id" is null then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'customer', v_row."customer",
      'reference', v_row."reference", 'type', v_row."type", 'brand', v_row."brand", 'last4', v_row."last4",
      'expires', v_row."expires", 'mandateReference', v_row."mandate_reference", 'mandateStatus', v_row."mandate_status",
      'isDefault', v_row."is_default", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."save_payment_method"(uuid, text, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."save_payment_method"(uuid, text, text, text, jsonb) to authenticated, service_role;

-- A tenant's saved methods, of one payer when payer_type and payer_id are set.
create or replace function "better_supabase"."list_payment_methods"(tenant uuid, payer_type text default null, payer_id text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_methods.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'payerType', x."payer_type",
      'payerId', x."payer_id", 'provider', x."provider", 'customer', x."customer",
      'reference', x."reference", 'type', x."type", 'brand', x."brand", 'last4', x."last4",
      'expires', x."expires", 'mandateReference', x."mandate_reference", 'mandateStatus', x."mandate_status",
      'isDefault', x."is_default", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."is_default" desc, x."created_at", x."id")
    from "better_supabase"."payment_methods" x where x."tenant_id" = list_payment_methods.tenant
      and (list_payment_methods.payer_type is null or x."payer_type" = list_payment_methods.payer_type)
      and (list_payment_methods.payer_id is null or x."payer_id" = list_payment_methods.payer_id)), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_methods"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_payment_methods"(uuid, text, text) to authenticated, service_role;

-- Forgets a saved method. Detaching it at the provider is the caller's step.
create or replace function "better_supabase"."delete_payment_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_methods"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_methods" x where x."id" = delete_payment_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment method you can change' using errcode = 'P0002', hint = 'PAYMENT_METHOD_NOT_FOUND';
  end if;
  delete from "better_supabase"."payment_methods" x where x."id" = v_row."id";
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'customer', v_row."customer",
      'reference', v_row."reference", 'type', v_row."type", 'brand', v_row."brand", 'last4', v_row."last4",
      'expires', v_row."expires", 'mandateReference', v_row."mandate_reference", 'mandateStatus', v_row."mandate_status",
      'isDefault', v_row."is_default", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."delete_payment_method"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_payment_method"(uuid) to authenticated, service_role;

-- Applies one provider webhook event, once per provider and event id: a
-- redelivery returns outcome duplicate and changes nothing. event: { id,
-- type, paymentId (the provider's), reference (the payment's id, which the
-- provider carries back), amount (minor units), refundId, failureCode,
-- failureReason, dispute: { id, status, reason, amount, evidenceDueAt },
-- account: { id, status, capabilities } }. Types: payment.requires_action,
-- payment.processing, payment.authorized, payment.succeeded,
-- payment.failed, payment.canceled, refund.succeeded, refund.failed,
-- dispute.created, dispute.updated, dispute.closed and account.updated;
-- others are ignored. Service role only: the webhook inbox worker calls it.
create or replace function "better_supabase"."apply_payment_event"(provider text, event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id text := apply_payment_event.event ->> 'id';
  v_type text := apply_payment_event.event ->> 'type';
  v_row "better_supabase"."payments"%rowtype;
  v_refund "better_supabase"."payment_refunds"%rowtype;
  v_dispute "better_supabase"."payment_disputes"%rowtype;
  v_old_dispute "better_supabase"."payment_disputes"%rowtype;
  v_account "better_supabase"."payment_accounts"%rowtype;
  v_old_account "better_supabase"."payment_accounts"%rowtype;
  v_method "better_supabase"."payment_methods"%rowtype;
  v_payout "better_supabase"."payment_payouts"%rowtype;
  v_account_ref text := nullif(trim(apply_payment_event.event ->> 'accountId'), '');
  v_amount bigint;
  v_outcome text := 'applied';
  v_result jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role applies provider events' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if coalesce(trim(apply_payment_event.provider), '') = '' or coalesce(v_id, '') = '' or coalesce(v_type, '') = '' then
    raise exception 'an event has a provider, an id and a type' using errcode = '22023', hint = 'PAYMENT_EVENT_INVALID';
  end if;
  begin
    v_amount := (apply_payment_event.event ->> 'amount')::bigint;
  exception
    when invalid_text_representation or numeric_value_out_of_range then
      raise exception 'amount is whole minor units' using errcode = '22023', hint = 'PAYMENT_EVENT_INVALID';
  end;
  insert into "better_supabase"."payment_provider_events" ("provider", "event_id", "type", "outcome")
  values (apply_payment_event.provider, v_id, v_type, 'applied')
  on conflict do nothing;
  if not found then
    return jsonb_build_object('outcome', 'duplicate', 'eventId', v_id, 'type', v_type);
  end if;

  if v_type = 'account.updated' then
    select * into v_old_account from "better_supabase"."payment_accounts" x
      where x."provider" = apply_payment_event.provider and x."reference" = apply_payment_event.event -> 'account' ->> 'id' for update;
    if not found then
      v_outcome := 'ignored';
    else
      update "better_supabase"."payment_accounts" x set
        "status" = case when apply_payment_event.event -> 'account' ->> 'status' in ('pending', 'active', 'restricted', 'disabled')
          then apply_payment_event.event -> 'account' ->> 'status' else x."status" end,
        "capabilities" = case when jsonb_typeof(apply_payment_event.event -> 'account' -> 'capabilities') = 'object'
          then apply_payment_event.event -> 'account' -> 'capabilities' else x."capabilities" end,
        "updated_at" = now()
      where x."id" = v_old_account."id"
      returning * into v_account;
      if v_account."status" is distinct from v_old_account."status" or v_account."capabilities" is distinct from v_old_account."capabilities" then
        null;
      end if;
      v_result := jsonb_build_object('id', v_account."id", 'organizationId', v_account."tenant_id", 'provider', v_account."provider",
      'reference', v_account."reference", 'status', v_account."status", 'capabilities', v_account."capabilities",
      'isDefault', v_account."is_default", 'credentialRef', v_account."credential_ref",
      'createdAt', v_account."created_at", 'updatedAt', v_account."updated_at");
    end if;
  elsif v_type = 'mandate.updated' and coalesce(apply_payment_event.event -> 'mandate' ->> 'status', '') in ('pending', 'active', 'inactive') then
    if v_account_ref is not null then
      select * into v_account from "better_supabase"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."reference" = v_account_ref;
    end if;
    update "better_supabase"."payment_methods" x set
      "mandate_reference" = coalesce(nullif(trim(apply_payment_event.event -> 'mandate' ->> 'reference'), ''), x."mandate_reference"),
      "mandate_status" = apply_payment_event.event -> 'mandate' ->> 'status',
      "updated_at" = now()
    where x."provider" = apply_payment_event.provider
      and (v_account_ref is null or x."tenant_id" = v_account."tenant_id")
      and (
        (coalesce(apply_payment_event.event -> 'mandate' ->> 'reference', '') <> '' and x."mandate_reference" = apply_payment_event.event -> 'mandate' ->> 'reference')
        or (coalesce(apply_payment_event.event -> 'mandate' ->> 'paymentMethodId', '') <> '' and x."reference" = apply_payment_event.event -> 'mandate' ->> 'paymentMethodId')
      )
    returning * into v_method;
    if found then
      v_result := jsonb_build_object('id', v_method."id", 'organizationId', v_method."tenant_id", 'payerType', v_method."payer_type",
      'payerId', v_method."payer_id", 'provider', v_method."provider", 'customer', v_method."customer",
      'reference', v_method."reference", 'type', v_method."type", 'brand', v_method."brand", 'last4', v_method."last4",
      'expires', v_method."expires", 'mandateReference', v_method."mandate_reference", 'mandateStatus', v_method."mandate_status",
      'isDefault', v_method."is_default", 'createdAt', v_method."created_at", 'updatedAt', v_method."updated_at");
    else
      v_outcome := 'ignored';
    end if;
  elsif v_type in ('payout.created', 'payout.updated', 'payout.paid', 'payout.failed', 'payout.canceled')
    and coalesce(apply_payment_event.event -> 'payout' ->> 'id', '') <> '' then
    if v_account_ref is not null then
      select * into v_account from "better_supabase"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."reference" = v_account_ref;
    else
      select * into v_account from "better_supabase"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."is_default"
        order by x."created_at" limit 1;
    end if;
    if v_account."id" is null then
      v_outcome := 'ignored';
    else
      insert into "better_supabase"."payment_payouts" as x ("tenant_id", "account_id", "provider", "reference", "amount", "currency", "status", "arrival_date", "failure_code", "failure_reason")
      values (
        v_account."tenant_id",
        v_account."id",
        apply_payment_event.provider,
        apply_payment_event.event -> 'payout' ->> 'id',
        coalesce((apply_payment_event.event -> 'payout' ->> 'amount')::bigint, v_amount, 0),
        coalesce(nullif(upper(trim(apply_payment_event.event -> 'payout' ->> 'currency')), ''), 'EUR'),
        case apply_payment_event.event -> 'payout' ->> 'status'
          when 'canceled' then 'cancelled'
          when 'cancelled' then 'cancelled'
          when 'in_transit' then 'in_transit'
          when 'paid' then 'paid'
          when 'failed' then 'failed'
          else 'pending' end,
        (apply_payment_event.event -> 'payout' ->> 'arrivalDate')::date,
        left(nullif(trim(apply_payment_event.event -> 'payout' ->> 'failureCode'), ''), 100),
        left(nullif(trim(apply_payment_event.event -> 'payout' ->> 'failureReason'), ''), 1000)
      )
      on conflict ("provider", "reference") do update set
        "amount" = excluded."amount",
        "currency" = excluded."currency",
        "status" = case when x."status" in ('paid', 'failed', 'cancelled') then x."status" else excluded."status" end,
        "arrival_date" = coalesce(excluded."arrival_date", x."arrival_date"),
        "failure_code" = coalesce(excluded."failure_code", x."failure_code"),
        "failure_reason" = coalesce(excluded."failure_reason", x."failure_reason"),
        "updated_at" = now()
      returning * into v_payout;
      if v_type = 'payout.created' then
        null;
      elsif v_type = 'payout.updated' then
        null;
      elsif v_type = 'payout.paid' then
        null;
      elsif v_type = 'payout.failed' then
        null;
      elsif v_type = 'payout.canceled' then
        null;
      end if;
      v_result := jsonb_build_object('id', v_payout."id", 'tenantId', v_payout."tenant_id", 'accountId', v_payout."account_id", 'provider', v_payout."provider", 'reference', v_payout."reference", 'amount', v_payout."amount", 'currency', v_payout."currency", 'status', v_payout."status", 'arrivalDate', v_payout."arrival_date", 'failureCode', v_payout."failure_code", 'failureReason', v_payout."failure_reason", 'createdAt', v_payout."created_at", 'updatedAt', v_payout."updated_at");
    end if;
  else
    select * into v_row from "better_supabase"."payments" x
      where x."provider" = apply_payment_event.provider and x."reference" = apply_payment_event.event ->> 'paymentId'
        and (v_account_ref is null or exists (select 1 from "better_supabase"."payment_accounts" a where a."id" = x."account_id" and a."reference" = v_account_ref));
    if not found and coalesce(apply_payment_event.event ->> 'reference', '') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      select * into v_row from "better_supabase"."payments" x
        where x."id" = (apply_payment_event.event ->> 'reference')::uuid and x."provider" = apply_payment_event.provider
          and (x."reference" is null or x."reference" = apply_payment_event.event ->> 'paymentId')
          and (v_account_ref is null or exists (select 1 from "better_supabase"."payment_accounts" a where a."id" = x."account_id" and a."reference" = v_account_ref));
    end if;
    if v_row."id" is null then
      v_outcome := 'ignored';
    elsif v_type in ('payment.requires_action', 'payment.processing', 'payment.authorized', 'payment.succeeded', 'payment.failed', 'payment.canceled') then
      v_result := "better_supabase"."payment_apply"(v_row."id", apply_payment_event.event ->> 'paymentId', substr(v_type, 9),
        case when v_type = 'payment.succeeded' then v_amount end, null,
        apply_payment_event.event ->> 'failureCode', apply_payment_event.event ->> 'failureReason');
    elsif v_type in ('refund.pending', 'refund.succeeded', 'refund.failed', 'refund.canceled') and coalesce(apply_payment_event.event ->> 'refundId', '') <> '' then
      v_refund := null;
      select * into v_refund from "better_supabase"."payment_refunds" x
        where x."payment_id" = v_row."id" and x."reference" = apply_payment_event.event ->> 'refundId' for update;
      if v_refund."id" is null then
        -- Reconcile webhook-before-response races: bind an open pending refund
        -- row that has not stored its provider reference yet.
        select * into v_refund from "better_supabase"."payment_refunds" x
          where x."payment_id" = v_row."id" and x."reference" is null
            and x."status" = 'pending' and (v_amount is null or x."amount" = v_amount)
          order by x."created_at", x."id" limit 1 for update;
      end if;
      if v_refund."id" is null then
        -- A refund made at the provider, such as from its dashboard.
        if coalesce(v_amount, 0) <= 0 then
          v_outcome := 'ignored';
        else
          insert into "better_supabase"."payment_refunds" ("tenant_id", "payment_id", "reference", "idempotency_key", "amount", "currency")
          values (v_row."tenant_id", v_row."id", apply_payment_event.event ->> 'refundId',
            left(apply_payment_event.provider || ':' || (apply_payment_event.event ->> 'refundId'), 255), v_amount, v_row."currency")
          returning * into v_refund;
          null;
        end if;
      end if;
      if v_outcome = 'applied' then
        v_result := "better_supabase"."payment_refund_apply"(v_refund."id", apply_payment_event.event ->> 'refundId', substr(v_type, 8));
      end if;
    elsif v_type in ('dispute.created', 'dispute.updated', 'dispute.closed') and coalesce(apply_payment_event.event -> 'dispute' ->> 'id', '') <> '' then
      select * into v_old_dispute from "better_supabase"."payment_disputes" x
        where x."payment_id" = v_row."id" and x."reference" = apply_payment_event.event -> 'dispute' ->> 'id' for update;
      insert into "better_supabase"."payment_disputes" as x ("tenant_id", "payment_id", "reference", "amount", "currency", "status", "reason", "evidence_due_at", "closed_at")
      values (v_row."tenant_id", v_row."id", apply_payment_event.event -> 'dispute' ->> 'id',
        coalesce(v_amount, v_row."captured"), v_row."currency",
        case when apply_payment_event.event -> 'dispute' ->> 'status' in ('needs_response', 'under_review', 'won', 'lost')
          then apply_payment_event.event -> 'dispute' ->> 'status' else 'needs_response' end,
        left(apply_payment_event.event -> 'dispute' ->> 'reason', 100),
        (apply_payment_event.event -> 'dispute' ->> 'evidenceDueAt')::timestamptz,
        case when apply_payment_event.event -> 'dispute' ->> 'status' in ('won', 'lost') then now() end)
      on conflict ("payment_id", "reference") do update set
        "status" = case when x."status" in ('won', 'lost') then x."status" else excluded."status" end,
        "amount" = excluded."amount",
        "reason" = coalesce(excluded."reason", x."reason"),
        "evidence_due_at" = coalesce(excluded."evidence_due_at", x."evidence_due_at"),
        "closed_at" = coalesce(x."closed_at", excluded."closed_at"),
        "updated_at" = now()
      returning * into v_dispute;
      if v_old_dispute."id" is null then
        null;
      end if;
      if v_dispute."status" in ('won', 'lost') and v_old_dispute."status" is distinct from v_dispute."status" then
        null;
      elsif v_old_dispute."id" is not null and v_old_dispute."status" is distinct from v_dispute."status" then
        null;
      end if;
      v_result := jsonb_build_object('id', v_dispute."id", 'organizationId', v_dispute."tenant_id", 'paymentId', v_dispute."payment_id",
      'reference', v_dispute."reference", 'amount', v_dispute."amount"::text, 'currency', v_dispute."currency",
      'status', v_dispute."status", 'reason', v_dispute."reason", 'evidenceDueAt', v_dispute."evidence_due_at",
      'closedAt', v_dispute."closed_at", 'createdAt', v_dispute."created_at", 'updatedAt', v_dispute."updated_at");
    else
      v_outcome := 'ignored';
    end if;
  end if;
  update "better_supabase"."payment_provider_events" x set "outcome" = v_outcome, "payment_id" = v_row."id"
  where x."provider" = apply_payment_event.provider and x."event_id" = v_id;
  return jsonb_build_object('outcome', v_outcome, 'eventId', v_id, 'type', v_type, 'paymentId', v_row."id", 'result', v_result);
end;
$$;
revoke execute on function "better_supabase"."apply_payment_event"(text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."apply_payment_event"(text, jsonb) to service_role;

-- Saves a SEPA mandate for a payer (a registered subject). mandate:
-- { reference (default MND- and 16 characters), scheme (sepa_core, the
-- default, or sepa_b2b), signedOn (default today), debtorName, debtorIban,
-- debtorBic, oneOff, provider, activated (default false: the mandate waits for
-- its first online payment, see link_payment_mandate), retryAfterDays (3),
-- retryMaxAttempts (3) }. The reference is unique per tenant; saving the same
-- reference again for the same payer and account returns the mandate saved first.
-- @bsb-human-only
create or replace function "better_supabase"."create_payment_mandate"(tenant uuid, payer_type text, payer_id text, mandate jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_mandate jsonb := coalesce(create_payment_mandate.mandate, '{}'::jsonb);
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_reference text := coalesce(nullif(trim(v_mandate ->> 'reference'), ''), 'MND-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16)));
  v_iban text := upper(regexp_replace(coalesce(v_mandate ->> 'debtorIban', ''), '\s', '', 'g'));
  v_bic text := nullif(upper(trim(v_mandate ->> 'debtorBic')), '');
  v_signed date;
  v_after integer;
  v_max integer;
  v_active boolean := coalesce((v_mandate ->> 'activated')::boolean, false);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_payment_mandate.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if create_payment_mandate.payer_type is null or create_payment_mandate.payer_id is null
    or not false then
    raise exception 'the payer is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  begin
    v_signed := coalesce((v_mandate ->> 'signedOn')::date, current_date);
    v_after := coalesce((v_mandate ->> 'retryAfterDays')::integer, 3);
    v_max := coalesce((v_mandate ->> 'retryMaxAttempts')::integer, 3);
  exception
    when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
      raise exception 'signedOn is a date and the retry numbers are whole numbers' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end;
  if v_signed > current_date then
    raise exception 'a mandate is signed on or before today' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  if v_after < 1 or v_after > 60 or v_max < 0 or v_max > 10 then
    raise exception 'retryAfterDays is 1 to 60 and retryMaxAttempts 0 to 10' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  if coalesce(v_mandate ->> 'scheme', 'sepa_core') not in ('sepa_core', 'sepa_b2b')
    or v_iban !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$' or coalesce(trim(v_mandate ->> 'debtorName'), '') = ''
    or length(trim(v_mandate ->> 'debtorName')) > 70
    or (v_bic is not null and v_bic !~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$')
    or length(v_reference) > 35 or v_reference !~ '^[A-Za-z0-9/?:().,''+-]+$' or v_reference ~ '^/|/$|//' then
    raise exception 'a mandate has a scheme, a reference of at most 35 SEPA characters, the debtor''s name and a valid IBAN' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  begin
    insert into "better_supabase"."payment_mandates" ("tenant_id", "payer_type", "payer_id", "provider", "reference", "scheme",
      "signed_on", "debtor_name", "debtor_iban", "debtor_bic", "one_off", "status", "activated_at",
      "retry_after_days", "retry_max_attempts", "created_by")
    values (create_payment_mandate.tenant, create_payment_mandate.payer_type, create_payment_mandate.payer_id,
      nullif(trim(v_mandate ->> 'provider'), ''), v_reference, coalesce(v_mandate ->> 'scheme', 'sepa_core'),
      v_signed, trim(v_mandate ->> 'debtorName'), v_iban, v_bic, coalesce((v_mandate ->> 'oneOff')::boolean, false),
      case when v_active then 'active' else 'pending' end, case when v_active then now() end,
      v_after, v_max, auth.uid())
    returning * into v_row;
  exception
    when unique_violation then
      -- The same reference for the same payer and account is the same mandate.
      select * into v_row from "better_supabase"."payment_mandates" y
        where y."tenant_id" = create_payment_mandate.tenant and y."reference" = v_reference
          and y."payer_type" = create_payment_mandate.payer_type and y."payer_id" = create_payment_mandate.payer_id
          and y."debtor_iban" = v_iban;
      if found then
        return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
      end if;
      raise exception 'this mandate reference is already used' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_TAKEN';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_payment_mandate"(uuid, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_payment_mandate"(uuid, text, text, jsonb) to authenticated, service_role;

-- Names the online payment that captures a pending mandate. The mandate turns
-- active when that payment succeeds, or at once when it already has.
create or replace function "better_supabase"."link_payment_mandate"(mandate_id uuid, payment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_payment "better_supabase"."payments"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = link_payment_mandate.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  select * into v_payment from "better_supabase"."payments" y where y."id" = link_payment_mandate.payment_id and y."tenant_id" = v_row."tenant_id";
  if not found then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'pending' then
    raise exception 'only a pending mandate waits for its first payment' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_PENDING';
  end if;
  if v_payment."status" in ('failed', 'cancelled') then
    raise exception 'the payment failed or was cancelled' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_PAYMENT_ENDED';
  end if;
  update "better_supabase"."payment_mandates" x set "capture_id" = v_payment."id",
    "provider" = coalesce(x."provider", v_payment."provider"),
    "status" = case when v_payment."status" = 'succeeded' then 'active' else x."status" end,
    "activated_at" = case when v_payment."status" = 'succeeded' then now() else x."activated_at" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'active' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."link_payment_mandate"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."link_payment_mandate"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_payment_mandate"(mandate_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
begin
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = get_payment_mandate.mandate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.read'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_payment_mandate"(uuid) from public, anon;
grant execute on function "better_supabase"."get_payment_mandate"(uuid) to authenticated, service_role;

-- A tenant's mandates, newest first. filters is { payerType, payerId, status,
-- retryDueOn (a date: the mandates whose retry is due on or before it),
-- requestDue (true: those that wait for a payment request), limit }.
create or replace function "better_supabase"."list_payment_mandates"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_payment_mandates.filters, '{}'::jsonb);
  v_due date;
  v_limit integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_mandates.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  begin
    v_due := (v_filters ->> 'retryDueOn')::date;
    v_limit := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  exception
    when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
      raise exception 'retryDueOn is a date and limit a whole number' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s."id", 'organizationId', s."tenant_id", 'payerType', s."payer_type",
      'payerId', s."payer_id", 'provider', s."provider", 'reference', s."reference",
      'scheme', s."scheme", 'signedOn', s."signed_on", 'debtorName', s."debtor_name",
      'debtorIban', s."debtor_iban", 'debtorBic', s."debtor_bic", 'oneOff', s."one_off",
      'status', s."status",
      'sequence', case when s."one_off" then 'OOFF' when s."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', s."collections", 'lastCollectedOn', s."last_collected_on", 'final', s."final",
      'firstPaymentId', s."capture_id", 'activatedAt', s."activated_at",
      'revokedOn', s."revoked_on", 'revokedReason', s."revoked_reason",
      'retryAfterDays', s."retry_after_days", 'retryMaxAttempts', s."retry_max_attempts",
      'retryAttempts', s."retry_attempts", 'reversedOn', s."reversed_on",
      'nextRetryOn', s."next_retry_on", 'requestDue', s."request_due",
      'createdBy', s."created_by", 'createdAt', s."created_at", 'updatedAt', s."updated_at") order by s."created_at" desc, s."id")
    from (select * from "better_supabase"."payment_mandates" x
      where x."tenant_id" = list_payment_mandates.tenant
        and (v_filters ->> 'payerType' is null or x."payer_type" = v_filters ->> 'payerType')
        and (v_filters ->> 'payerId' is null or x."payer_id" = v_filters ->> 'payerId')
        and (v_filters ->> 'status' is null or x."status" = v_filters ->> 'status')
        and (v_due is null or (x."next_retry_on" is not null and x."next_retry_on" <= v_due))
        and (coalesce((v_filters ->> 'requestDue')::boolean, false) = false or x."request_due")
      order by x."created_at" desc, x."id"
      limit v_limit) s), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_mandates"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_payment_mandates"(uuid, jsonb) to authenticated, service_role;

-- Revokes a mandate from a day on (default today): no collection on or after
-- it, and no retry. A revoked or completed mandate is a conflict.
create or replace function "better_supabase"."revoke_payment_mandate"(mandate_id uuid, revoked_on date default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = revoke_payment_mandate.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."status" in ('revoked', 'completed') then
    raise exception 'the mandate is already revoked or completed' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_ENDED';
  end if;
  update "better_supabase"."payment_mandates" x set "status" = 'revoked', "revoked_on" = coalesce(revoke_payment_mandate.revoked_on, current_date),
    "revoked_reason" = left(nullif(trim(revoke_payment_mandate.reason), ''), 1000),
    "next_retry_on" = null, "request_due" = false, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."revoke_payment_mandate"(uuid, date, text) from public, anon;
grant execute on function "better_supabase"."revoke_payment_mandate"(uuid, date, text) to authenticated, service_role;

-- Counts a collection under an active mandate, as directDebitBatch does once
-- the bank accepts the file: the next sequence is RCUR, or the mandate
-- completes on a one-off or a final collection. A collection made while a
-- retry waits is that retry; any other collection starts the retry count over.
create or replace function "better_supabase"."record_payment_mandate_collection"(mandate_id uuid, collected_on date default null, final boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_on date := coalesce(record_payment_mandate_collection.collected_on, current_date);
  v_retry boolean;
  v_end boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = record_payment_mandate_collection.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' or (v_row."revoked_on" is not null and v_row."revoked_on" <= v_on) then
    raise exception 'only an active mandate can be collected' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_ACTIVE';
  end if;
  v_retry := v_row."next_retry_on" is not null or v_row."request_due";
  v_end := v_row."one_off" or coalesce(record_payment_mandate_collection.final, false);
  update "better_supabase"."payment_mandates" x set "collections" = x."collections" + 1, "last_collected_on" = v_on,
    "final" = v_end and not x."one_off", "status" = case when v_end then 'completed' else x."status" end,
    "retry_attempts" = case when v_retry then x."retry_attempts" else 0 end,
    "next_retry_on" = null, "request_due" = false, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."record_payment_mandate_collection"(uuid, date, boolean) from public, anon;
grant execute on function "better_supabase"."record_payment_mandate_collection"(uuid, date, boolean) to authenticated, service_role;

-- A collection came back (a storno). While retryable is true, the mandate is
-- active and fewer than retry_max_attempts retries were made, the next try is
-- retry_after_days after reversed_on (next_retry_on). Past that, or for a
-- reason a retry can't fix (retryable false: no mandate, closed account),
-- request_due is set: the payer is asked to pay online instead.
create or replace function "better_supabase"."reverse_payment_mandate_collection"(mandate_id uuid, reversed_on date default null, retryable boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_on date := coalesce(reverse_payment_mandate_collection.reversed_on, current_date);
  v_retry boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = reverse_payment_mandate_collection.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."collections" = 0 then
    raise exception 'nothing was collected under this mandate' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_COLLECTED';
  end if;
  v_retry := coalesce(reverse_payment_mandate_collection.retryable, true) and v_row."status" = 'active'
    and v_row."retry_attempts" < v_row."retry_max_attempts";
  update "better_supabase"."payment_mandates" x set "reversed_on" = v_on,
    "retry_attempts" = case when v_retry then x."retry_attempts" + 1 else x."retry_attempts" end,
    "next_retry_on" = case when v_retry then v_on + x."retry_after_days" end,
    "request_due" = not v_retry, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."reverse_payment_mandate_collection"(uuid, date, boolean) from public, anon;
grant execute on function "better_supabase"."reverse_payment_mandate_collection"(uuid, date, boolean) to authenticated, service_role;

-- The payment status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'processing>requires_action' then 'require_action'
        when 'authorized>requires_action' then 'require_action'
        when 'failed>requires_action' then 'require_action'
        when 'requires_action>processing' then 'process'
        when 'authorized>processing' then 'process'
        when 'failed>processing' then 'process'
        when 'requires_action>authorized' then 'authorize'
        when 'processing>authorized' then 'authorize'
        when 'failed>authorized' then 'authorize'
        when 'requires_action>succeeded' then 'succeed'
        when 'processing>succeeded' then 'succeed'
        when 'authorized>succeeded' then 'succeed'
        when 'failed>succeeded' then 'succeed'
        when 'requires_action>failed' then 'fail'
        when 'processing>failed' then 'fail'
        when 'authorized>failed' then 'fail'
        when 'requires_action>cancelled' then 'cancel'
        when 'processing>cancelled' then 'cancel'
        when 'authorized>cancelled' then 'cancel'
        when 'failed>cancelled' then 'cancel'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_status"() from public, anon, authenticated;
create trigger "bsb_payment_status_guard" after update on "better_supabase"."payments"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_status"();

-- The payment_refund status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_refund_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'pending>succeeded' then 'succeed'
        when 'pending>failed' then 'fail'
        when 'pending>cancelled' then 'cancel'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment refund can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_refund_status"() from public, anon, authenticated;
create trigger "bsb_payment_refund_status_guard" after update on "better_supabase"."payment_refunds"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_refund_status"();

-- The payment_dispute status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_dispute_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'needs_response>under_review' then 'review'
        when 'under_review>needs_response' then 'ask'
        when 'needs_response>won' then 'win'
        when 'under_review>won' then 'win'
        when 'needs_response>lost' then 'lose'
        when 'under_review>lost' then 'lose'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment dispute can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_dispute_status"() from public, anon, authenticated;
create trigger "bsb_payment_dispute_status_guard" after update on "better_supabase"."payment_disputes"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_dispute_status"();

-- The payment_mandate status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_mandate_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'pending>active' then 'activate'
        when 'pending>revoked' then 'revoke'
        when 'active>revoked' then 'revoke'
        when 'active>completed' then 'complete'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment mandate can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('revoke') then coalesce(better_supabase.can('tenant', new."tenant_id", 'payments.write'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_mandate_status"() from public, anon, authenticated;
create trigger "bsb_payment_mandate_status_guard" after update on "better_supabase"."payment_mandates"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_mandate_status"();

-- The payment_payout status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_payout_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'pending>in_transit' then 'transit'
        when 'pending>paid' then 'pay'
        when 'in_transit>paid' then 'pay'
        when 'pending>failed' then 'fail'
        when 'in_transit>failed' then 'fail'
        when 'pending>cancelled' then 'cancel'
        when 'in_transit>cancelled' then 'cancel'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment payout can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_payout_status"() from public, anon, authenticated;
create trigger "bsb_payment_payout_status_guard" after update on "better_supabase"."payment_payouts"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_payout_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."payment_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_refunds" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_refunds" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_refunds" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_refunds" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_disputes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_disputes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_disputes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_disputes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_payouts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_payouts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_payouts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_payouts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_methods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_methods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_methods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_methods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_mandates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_mandates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_mandates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_mandates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."payment_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_refunds"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_disputes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_payouts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_mandates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_193_payments.sql
-- better-supabase module: payments
-- @bsb-block-data payments
-- @bsb-hash sha256:c0d648cddf98b9fb8583b47f4b3623eb0479d7d58bb7c2b9083c38089ce573d5
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('payments', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_193_payments.sql
-- better-supabase module: payments
-- @bsb-block payments@1 managed
-- @bsb-hash sha256:3cabea22820c436dfbc200a092512b9c7a0366eb28127df7428dfcf20a6486ed
-- Provider payments over any payable record (an invoice, an order, a booking): each tenant's provider accounts such as Stripe Connect, payments with an idempotency key in bigint minor units mirroring the provider's status, refunds, disputes, saved methods and provider mandates as references only, SEPA mandates kept per payer with their sequence, revocation and a retry policy after a reversal, and provider webhooks applied once per event id. A payment that succeeds on an invoice or an order is recorded by that block.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Payments: provider payments over any payable record. A tenant's provider
-- accounts (Stripe Connect), payments bound to a record with an idempotency
-- key and a mirror of the provider's status, refunds, disputes, saved methods
-- and mandates as provider references, and provider webhooks applied once.
-- A payment that succeeds on an invoice or an order is recorded there.

-- A tenant's account with a payment provider, such as a Stripe Connect
-- account. reference is the provider's account id, never a key: a tenant's
-- own API key lives in the credentials block and credential_ref names it.
create table "better_supabase"."payment_accounts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "provider" text not null constraint bsb_payment_accounts_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "reference" text not null constraint bsb_payment_accounts_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "status" text not null default 'pending' constraint bsb_payment_accounts_status_check check ("status" in ('pending', 'active', 'restricted', 'disabled')),
  -- The provider's capabilities, such as { "card_payments": "active" }.
  "capabilities" jsonb not null default '{}'::jsonb,
  "is_default" boolean not null default false,
  "credential_ref" text,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("provider", "reference")
);
create index "payment_accounts_tenant_idx" on "better_supabase"."payment_accounts" ("tenant_id", "provider");
create unique index "payment_accounts_default_idx" on "better_supabase"."payment_accounts" ("tenant_id", "provider") where "is_default";
alter table "better_supabase"."payment_accounts" enable row level security;
revoke all on "better_supabase"."payment_accounts" from public, anon, authenticated;
grant select on "better_supabase"."payment_accounts" to authenticated;
grant all on "better_supabase"."payment_accounts" to service_role;
create policy bsb_payment_accounts_read on "better_supabase"."payment_accounts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A payment for a payable record (subject_type, subject_id): an invoice, an
-- order, a booking or any registered subject. A mirror of the provider's
-- payment: reference is its id, and status, captured and refunded follow its
-- webhooks. Money is minor units (ADR 0037). The client secret is never
-- stored.
create table "better_supabase"."payments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "account_id" uuid references "better_supabase"."payment_accounts" ("id") on delete restrict,
  "provider" text not null constraint bsb_payments_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "reference" text constraint bsb_payments_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 255),
  "idempotency_key" text not null constraint bsb_payments_idempotency_key_check check (length("idempotency_key") >= 1 and length("idempotency_key") <= 255),
  "amount" bigint not null constraint bsb_payments_amount_check check ("amount" > 0),
  "currency" char(3) not null constraint bsb_payments_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "captured" bigint not null default 0 constraint bsb_payments_captured_check check ("captured" >= 0),
  "refunded" bigint not null default 0 constraint bsb_payments_refunded_check check ("refunded" >= 0),
  "status" text not null default 'requires_action' constraint bsb_payments_status_check check ("status" in ('requires_action', 'processing', 'authorized', 'succeeded', 'failed', 'cancelled')),
  "capture_method" text not null default 'automatic' constraint bsb_payments_capture_method_check check ("capture_method" in ('automatic', 'manual')),
  "customer" text constraint bsb_payments_customer_check check ("customer" is null or length("customer") <= 255),
  "failure_code" text constraint bsb_payments_failure_code_check check ("failure_code" is null or length("failure_code") <= 100),
  "failure_reason" text constraint bsb_payments_failure_reason_check check ("failure_reason" is null or length("failure_reason") <= 100),
  "description" text constraint bsb_payments_description_check check ("description" is null or length("description") <= 1000),
  "metadata" jsonb not null default '{}'::jsonb,
  -- When the payable's own block recorded the payment (an invoice payment,
  -- an order's paid total).
  "settled_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "idempotency_key"),
  constraint bsb_payments_check check ("refunded" <= "captured")
);
create unique index "payments_reference_idx" on "better_supabase"."payments" ("provider", "reference") where "reference" is not null;
create index "payments_subject_idx" on "better_supabase"."payments" ("tenant_id", "subject_type", "subject_id");
create index "payments_tenant_idx" on "better_supabase"."payments" ("tenant_id", "status", "created_at" desc);
create index "payments_account_idx" on "better_supabase"."payments" ("account_id") where "account_id" is not null;
alter table "better_supabase"."payments" enable row level security;
revoke all on "better_supabase"."payments" from public, anon, authenticated;
grant select on "better_supabase"."payments" to authenticated;
grant all on "better_supabase"."payments" to service_role;
create policy bsb_payments_read on "better_supabase"."payments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A refund of a payment. reference is the provider's refund id.
create table "better_supabase"."payment_refunds" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "payment_id" uuid not null references "better_supabase"."payments" ("id") on delete cascade,
  "reference" text constraint bsb_payment_refunds_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 255),
  "idempotency_key" text not null constraint bsb_payment_refunds_idempotency_key_check check (length("idempotency_key") >= 1 and length("idempotency_key") <= 255),
  "amount" bigint not null constraint bsb_payment_refunds_amount_check check ("amount" > 0),
  "currency" char(3) not null constraint bsb_payment_refunds_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'pending' constraint bsb_payment_refunds_status_check check ("status" in ('pending', 'succeeded', 'failed', 'cancelled')),
  "reason" text constraint bsb_payment_refunds_reason_check check ("reason" is null or length("reason") <= 1000),
  "settled_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "idempotency_key")
);
create unique index "payment_refunds_reference_idx" on "better_supabase"."payment_refunds" ("payment_id", "reference") where "reference" is not null;
create index "payment_refunds_parent_idx" on "better_supabase"."payment_refunds" ("payment_id");
alter table "better_supabase"."payment_refunds" enable row level security;
revoke all on "better_supabase"."payment_refunds" from public, anon, authenticated;
grant select on "better_supabase"."payment_refunds" to authenticated;
grant all on "better_supabase"."payment_refunds" to service_role;
create policy bsb_payment_refunds_read on "better_supabase"."payment_refunds"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A dispute (chargeback) the payer opened with their bank. reference is the
-- provider's dispute id.
create table "better_supabase"."payment_disputes" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "payment_id" uuid not null references "better_supabase"."payments" ("id") on delete cascade,
  "reference" text not null constraint bsb_payment_disputes_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "amount" bigint not null constraint bsb_payment_disputes_amount_check check ("amount" >= 0),
  "currency" char(3) not null constraint bsb_payment_disputes_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'needs_response' constraint bsb_payment_disputes_status_check check ("status" in ('needs_response', 'under_review', 'won', 'lost')),
  "reason" text constraint bsb_payment_disputes_reason_check check ("reason" is null or length("reason") <= 100),
  "evidence_due_at" timestamptz,
  "closed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("payment_id", "reference")
);
create index "payment_disputes_tenant_idx" on "better_supabase"."payment_disputes" ("tenant_id", "status");
alter table "better_supabase"."payment_disputes" enable row level security;
revoke all on "better_supabase"."payment_disputes" from public, anon, authenticated;
grant select on "better_supabase"."payment_disputes" to authenticated;
grant all on "better_supabase"."payment_disputes" to service_role;
create policy bsb_payment_disputes_read on "better_supabase"."payment_disputes"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A payment method saved with the provider for a payer (a registered
-- subject): only the provider's reference and what a list shows (brand, last
-- four digits, expiry) and, for a debit, its mandate. Never card data.
create table "better_supabase"."payment_methods" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "payer_type" text not null,
  "payer_id" text not null,
  "provider" text not null constraint bsb_payment_methods_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "customer" text constraint bsb_payment_methods_customer_check check ("customer" is null or length("customer") <= 255),
  "reference" text not null constraint bsb_payment_methods_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "type" text not null constraint bsb_payment_methods_type_check check ("type" ~ '^[a-z][a-z0-9_]{0,39}$'),
  "brand" text constraint bsb_payment_methods_brand_check check ("brand" is null or length("brand") <= 40),
  "last4" text constraint bsb_payment_methods_last4_check check ("last4" is null or "last4" ~ '^[0-9A-Za-z]{4}$'),
  "expires" text constraint bsb_payment_methods_expires_check check ("expires" is null or "expires" ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  "mandate_reference" text constraint bsb_payment_methods_mandate_reference_check check ("mandate_reference" is null or length("mandate_reference") <= 255),
  "mandate_status" text constraint bsb_payment_methods_mandate_status_check check ("mandate_status" is null or "mandate_status" in ('pending', 'active', 'inactive')),
  "is_default" boolean not null default false,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("provider", "reference")
);
create index "payment_methods_payer_idx" on "better_supabase"."payment_methods" ("tenant_id", "payer_type", "payer_id");
create unique index "payment_methods_default_idx" on "better_supabase"."payment_methods" ("tenant_id", "payer_type", "payer_id") where "is_default";
alter table "better_supabase"."payment_methods" enable row level security;
revoke all on "better_supabase"."payment_methods" from public, anon, authenticated;
grant select on "better_supabase"."payment_methods" to authenticated;
grant all on "better_supabase"."payment_methods" to service_role;
create policy bsb_payment_methods_read on "better_supabase"."payment_methods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- Provider webhook events applied once: a redelivered event id changes
-- nothing. Only the service role reads it.
create table "better_supabase"."payment_provider_events" (
  "provider" text not null,
  "event_id" text not null constraint bsb_payment_provider_events_event_id_check check (length("event_id") >= 1 and length("event_id") <= 255),
  "type" text not null,
  "payment_id" uuid references "better_supabase"."payments" ("id") on delete cascade,
  "outcome" text not null constraint bsb_payment_provider_events_outcome_check check ("outcome" in ('applied', 'ignored')),
  "received_at" timestamptz not null default now(),
  primary key ("provider", "event_id")
);
create index "payment_provider_events_target_idx" on "better_supabase"."payment_provider_events" ("payment_id") where "payment_id" is not null;
alter table "better_supabase"."payment_provider_events" enable row level security;
revoke all on "better_supabase"."payment_provider_events" from public, anon, authenticated;
grant all on "better_supabase"."payment_provider_events" to service_role;

-- Provider payouts to a tenant's bank account (stored from payout.* webhooks;
-- bank-feed matching is handled separately by the outbound/banking layer).
create table "better_supabase"."payment_payouts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid references "better_supabase"."payment_accounts" ("id") on delete set null,
  "provider" text not null constraint bsb_payment_payouts_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "reference" text not null constraint bsb_payment_payouts_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "amount" bigint not null,
  "currency" char(3) not null constraint bsb_payment_payouts_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'pending' constraint bsb_payment_payouts_status_check check ("status" in ('pending', 'in_transit', 'paid', 'failed', 'cancelled')),
  "arrival_date" date,
  "failure_code" text constraint bsb_payment_payouts_failure_code_check check ("failure_code" is null or length("failure_code") <= 100),
  "failure_reason" text constraint bsb_payment_payouts_failure_reason_check check ("failure_reason" is null or length("failure_reason") <= 1000),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("provider", "reference")
);
create index "payment_payouts_tenant_idx" on "better_supabase"."payment_payouts" ("tenant_id", "status", "created_at" desc);
create index "payment_payouts_account_idx" on "better_supabase"."payment_payouts" ("account_id");
alter table "better_supabase"."payment_payouts" enable row level security;
revoke all on "better_supabase"."payment_payouts" from public, anon, authenticated;
grant select on "better_supabase"."payment_payouts" to authenticated;
grant all on "better_supabase"."payment_payouts" to service_role;
create policy bsb_payment_payouts_read on "better_supabase"."payment_payouts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A SEPA direct debit mandate the tenant keeps for a payer (a registered
-- subject): the unique mandate reference (MndtId), the day the debtor signed,
-- the debtor's account, how many collections were made under it, and its
-- revocation. capture_id is the small online payment that captured it:
-- the mandate is pending until that payment succeeds. The retry columns hold
-- the policy after a reversal (storno): retry_after_days days after it, at
-- most retry_max_attempts times, then request_due asks for a payment request.
create table "better_supabase"."payment_mandates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "payer_type" text not null,
  "payer_id" text not null,
  "provider" text constraint bsb_payment_mandates_provider_check check ("provider" is null or length("provider") >= 1 and length("provider") <= 40),
  "reference" text not null constraint bsb_payment_mandates_reference_check check (length("reference") >= 1 and length("reference") <= 35
    and "reference" ~ '^[A-Za-z0-9/?:().,''+-]+$' and "reference" !~ '^/|/$|//'),
  "scheme" text not null default 'sepa_core' constraint bsb_payment_mandates_scheme_check check ("scheme" in ('sepa_core', 'sepa_b2b')),
  "signed_on" date not null,
  "debtor_name" text not null constraint bsb_payment_mandates_debtor_name_check check (length("debtor_name") >= 1 and length("debtor_name") <= 70),
  "debtor_iban" text not null constraint bsb_payment_mandates_debtor_iban_check check ("debtor_iban" ~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'),
  "debtor_bic" text constraint bsb_payment_mandates_debtor_bic_check check ("debtor_bic" is null or "debtor_bic" ~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$'),
  "one_off" boolean not null default false,
  "status" text not null default 'pending' constraint bsb_payment_mandates_status_check check ("status" in ('pending', 'active', 'revoked', 'completed')),
  "collections" integer not null default 0 constraint bsb_payment_mandates_collections_check check ("collections" >= 0),
  "last_collected_on" date,
  "final" boolean not null default false,
  "capture_id" uuid references "better_supabase"."payments" ("id") on delete set null,
  "activated_at" timestamptz,
  "revoked_on" date,
  "revoked_reason" text constraint bsb_payment_mandates_revoked_reason_check check ("revoked_reason" is null or length("revoked_reason") <= 1000),
  "retry_after_days" integer not null default 3 constraint bsb_payment_mandates_retry_after_days_check check ("retry_after_days" >= 1 and "retry_after_days" <= 60),
  "retry_max_attempts" integer not null default 3 constraint bsb_payment_mandates_retry_max_attempts_check check ("retry_max_attempts" >= 0 and "retry_max_attempts" <= 10),
  "retry_attempts" integer not null default 0 constraint bsb_payment_mandates_retry_attempts_check check ("retry_attempts" >= 0),
  "reversed_on" date,
  "next_retry_on" date,
  "request_due" boolean not null default false,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "reference")
);
create index "payment_mandates_payer_idx" on "better_supabase"."payment_mandates" ("tenant_id", "payer_type", "payer_id");
create index "payment_mandates_retry_idx" on "better_supabase"."payment_mandates" ("tenant_id", "next_retry_on") where "next_retry_on" is not null;
create index "payment_mandates_capture_idx" on "better_supabase"."payment_mandates" ("capture_id") where "capture_id" is not null;
alter table "better_supabase"."payment_mandates" enable row level security;
revoke all on "better_supabase"."payment_mandates" from public, anon, authenticated;
grant select on "better_supabase"."payment_mandates" to authenticated;
grant all on "better_supabase"."payment_mandates" to service_role;
create policy bsb_payment_mandates_read on "better_supabase"."payment_mandates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- Connects or updates a tenant's provider account, such as a Stripe Connect
-- account: reference is the provider's account id, credential_ref names a
-- key in the credentials block for a tenant that brings its own. The first
-- account of a provider, or one with is_default, is the one payments use.
create or replace function "better_supabase"."save_payment_account"(tenant uuid, provider text, reference text, status text default 'pending',
  capabilities jsonb default null, is_default boolean default null, credential_ref text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_accounts"%rowtype;
  v_old "better_supabase"."payment_accounts"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_payment_account.tenant, 'payments.manage'), false)) then
    raise exception 'not allowed to manage payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if coalesce(trim(save_payment_account.provider), '') = '' or coalesce(trim(save_payment_account.reference), '') = '' then
    raise exception 'an account has a provider and the provider''s account id' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  if coalesce(save_payment_account.status, 'pending') not in ('pending', 'active', 'restricted', 'disabled') then
    raise exception 'status is pending, active, restricted or disabled' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  if save_payment_account.capabilities is not null and jsonb_typeof(save_payment_account.capabilities) <> 'object' then
    raise exception 'capabilities is an object' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  select * into v_old from "better_supabase"."payment_accounts" x
    where x."provider" = save_payment_account.provider and x."reference" = save_payment_account.reference
    for update;
  if found and v_old."tenant_id" is distinct from save_payment_account.tenant then
    raise exception 'this provider account belongs to another organization' using errcode = 'PT409', hint = 'PAYMENT_ACCOUNT_TAKEN';
  end if;
  v_default := coalesce(save_payment_account.is_default, v_old."is_default", not exists (
    select 1 from "better_supabase"."payment_accounts" y where y."tenant_id" = save_payment_account.tenant and y."provider" = save_payment_account.provider and y."is_default"));
  if v_default then
    update "better_supabase"."payment_accounts" x set "is_default" = false, "updated_at" = now()
      where x."tenant_id" = save_payment_account.tenant and x."provider" = save_payment_account.provider
        and x."is_default" and x."reference" <> save_payment_account.reference;
  end if;
  insert into "better_supabase"."payment_accounts" as x ("tenant_id", "provider", "reference", "status", "capabilities", "is_default", "credential_ref")
  values (save_payment_account.tenant, save_payment_account.provider, save_payment_account.reference, coalesce(save_payment_account.status, 'pending'),
    coalesce(save_payment_account.capabilities, '{}'::jsonb), v_default, nullif(trim(save_payment_account.credential_ref), ''))
  on conflict ("provider", "reference") do update set
    "status" = excluded."status",
    "capabilities" = coalesce(save_payment_account.capabilities, x."capabilities"),
    "is_default" = excluded."is_default",
    "credential_ref" = coalesce(excluded."credential_ref", x."credential_ref"),
    "updated_at" = now()
  returning * into v_row;
  if v_old."id" is null then
    perform "better_supabase".emit_event(
    'payment_account.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'provider', v_row."provider", 'reference', v_row."reference", 'status', v_row."status"),
    'payment-accounts/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  perform better_supabase.audit_event(
    event_type => 'payment_account.created',
    category => 'configuration',
    target_type => 'payment_account',
    record_id => v_row."id"::text,
    target_label => v_row."reference",
    summary => 'connected a payment account',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'provider', v_row."provider", 'reference', v_row."reference", 'status', v_row."status")
  );
  elsif v_old."status" is distinct from v_row."status" or v_old."capabilities" is distinct from v_row."capabilities"
    or v_old."is_default" is distinct from v_row."is_default" or v_old."credential_ref" is distinct from v_row."credential_ref" then
    perform "better_supabase".emit_event(
    'payment_account.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'provider', v_row."provider", 'reference', v_row."reference", 'status', v_row."status"),
    'payment-accounts/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  perform better_supabase.audit_event(
    event_type => 'payment_account.updated',
    category => 'configuration',
    target_type => 'payment_account',
    record_id => v_row."id"::text,
    target_label => v_row."reference",
    summary => 'updated a payment account',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'provider', v_row."provider", 'reference', v_row."reference", 'status', v_row."status")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'provider', v_row."provider",
      'reference', v_row."reference", 'status', v_row."status", 'capabilities', v_row."capabilities",
      'isDefault', v_row."is_default", 'credentialRef', v_row."credential_ref",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."save_payment_account"(uuid, text, text, text, jsonb, boolean, text) from public, anon;
grant execute on function "better_supabase"."save_payment_account"(uuid, text, text, text, jsonb, boolean, text) to authenticated, service_role;

-- The tenant's provider accounts, the default ones first.
create or replace function "better_supabase"."list_payment_accounts"(tenant uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_accounts.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'provider', x."provider",
      'reference', x."reference", 'status', x."status", 'capabilities', x."capabilities",
      'isDefault', x."is_default", 'credentialRef', x."credential_ref",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."is_default" desc, x."created_at")
    from "better_supabase"."payment_accounts" x where x."tenant_id" = list_payment_accounts.tenant), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_accounts"(uuid) from public, anon;
grant execute on function "better_supabase"."list_payment_accounts"(uuid) to authenticated, service_role;

-- Opens a payment of amount (minor units) in currency for the payable record
-- subject_type/subject_id. The same idempotency_key returns the payment it
-- opened first, and refuses one for another record or amount. The account is
-- account_id, else the tenant's default account of the provider, else none
-- (the platform's own account). The TypeScript client then creates the
-- provider's payment and calls sync_payment.

create or replace function "better_supabase"."open_payment"(tenant uuid, subject_type text, subject_id text, amount bigint, currency text,
  idempotency_key text, provider text, account_id uuid default null, capture_method text default 'automatic',
  customer text default null, description text default null, metadata jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payments"%rowtype;
  v_account uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_payment.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if open_payment.amount is null or open_payment.amount <= 0 then
    raise exception 'an amount is more than zero minor units' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if open_payment.currency is null or open_payment.currency !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if coalesce(trim(open_payment.idempotency_key), '') = '' or length(open_payment.idempotency_key) > 255 then
    raise exception 'a payment has an idempotency key of 1 to 255 characters' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if coalesce(trim(open_payment.provider), '') = '' then
    raise exception 'a payment names its provider' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if coalesce(open_payment.capture_method, 'automatic') not in ('automatic', 'manual') then
    raise exception 'capture_method is automatic or manual' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if open_payment.metadata is not null and jsonb_typeof(open_payment.metadata) <> 'object' then
    raise exception 'metadata is an object' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select * into v_row from "better_supabase"."payments" x
    where x."tenant_id" = open_payment.tenant and x."idempotency_key" = open_payment.idempotency_key;
  if found then
    if v_row."subject_type" is distinct from open_payment.subject_type or v_row."subject_id" is distinct from open_payment.subject_id
      or v_row."amount" is distinct from open_payment.amount or v_row."currency" is distinct from open_payment.currency
      or v_row."provider" is distinct from open_payment.provider then
      raise exception 'this idempotency key opened a payment for another record or amount' using errcode = 'PT409', hint = 'PAYMENT_IDEMPOTENCY_CONFLICT';
    end if;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  if open_payment.subject_type is null or open_payment.subject_id is null
    or not false then
    raise exception 'the payable record is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  if open_payment.account_id is not null then
    select x."id" into v_account from "better_supabase"."payment_accounts" x
      where x."id" = open_payment.account_id and x."tenant_id" = open_payment.tenant
        and x."provider" = open_payment.provider and x."status" <> 'disabled';
    if v_account is null then
      raise exception 'the account is unknown, disabled or of another provider' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
    end if;
  else
    select x."id" into v_account from "better_supabase"."payment_accounts" x
      where x."tenant_id" = open_payment.tenant and x."provider" = open_payment.provider
        and x."is_default" and x."status" <> 'disabled';
  end if;
  insert into "better_supabase"."payments" ("tenant_id", "subject_type", "subject_id", "account_id", "provider", "idempotency_key",
    "amount", "currency", "capture_method", "customer", "description", "metadata", "created_by")
  values (open_payment.tenant, open_payment.subject_type, open_payment.subject_id, v_account, open_payment.provider, open_payment.idempotency_key,
    open_payment.amount, open_payment.currency, coalesce(open_payment.capture_method, 'automatic'), nullif(trim(open_payment.customer), ''),
    nullif(trim(open_payment.description), ''), coalesce(open_payment.metadata, '{}'::jsonb), auth.uid())
  returning * into v_row;
  perform "better_supabase"."record_document_flow"(v_row."tenant_id", v_row."subject_type", v_row."subject_id", 'payment', v_row."id"::text, null, 'lineage', null);
  perform "better_supabase".emit_event(
    'payment.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'provider', v_row."provider", 'reference', v_row."reference", 'amount', v_row."amount"::text, 'captured', v_row."captured"::text, 'currency', v_row."currency", 'status', v_row."status"),
    'payments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  perform better_supabase.audit_event(
    event_type => 'payment.created',
    category => 'billing',
    target_type => 'payment',
    record_id => v_row."id"::text,
    summary => 'opened a payment',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'provider', v_row."provider", 'reference', v_row."reference", 'amount', v_row."amount"::text, 'captured', v_row."captured"::text, 'currency', v_row."currency", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."open_payment"(uuid, text, text, bigint, text, text, text, uuid, text, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."open_payment"(uuid, text, text, bigint, text, text, text, uuid, text, text, text, jsonb) to authenticated, service_role;

-- Mirrors what the provider reports for payment_id: its reference (set once),
-- status, captured and refunded amounts and why it failed. A succeeded or
-- cancelled payment keeps its status against a late event, and amounts only
-- grow. A succeeded payment on an invoice or an order is recorded there, once,
-- when the service role applies it. Internal: sync_payment and
-- apply_payment_event call it.
create or replace function "better_supabase"."payment_apply"(payment_id uuid, reference text, status text, captured bigint,
  refunded bigint, failure_code text, failure_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payments"%rowtype;
  v_old "better_supabase"."payments"%rowtype;
  v_status text := case payment_apply.status when 'canceled' then 'cancelled' else payment_apply.status end;
  v_captured bigint;
  v_refunded bigint;
  v_settle boolean;
  v_mandate "better_supabase"."payment_mandates"%rowtype;
begin
  select * into v_old from "better_supabase"."payments" x where x."id" = payment_apply.payment_id for update;
  if not found then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if v_status is not null and v_status not in ('requires_action', 'processing', 'authorized', 'succeeded', 'failed', 'cancelled') then
    raise exception 'unknown payment status' using errcode = '22023', hint = 'PAYMENT_STATUS_INVALID';
  end if;
  if payment_apply.reference is not null and v_old."reference" is not null and v_old."reference" <> payment_apply.reference then
    raise exception 'the payment already has another provider reference' using errcode = 'PT409', hint = 'PAYMENT_REFERENCE_CONFLICT';
  end if;
  if coalesce(payment_apply.captured, 0) < 0 or coalesce(payment_apply.refunded, 0) < 0 or payment_apply.captured > v_old."amount" then
    raise exception 'captured is zero up to the amount, and refunded zero or more' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if v_old."status" in ('succeeded', 'cancelled') or v_status is null then
    v_status := v_old."status";
  end if;
  -- Amounts only grow. A succeeded payment without a captured amount
  -- captured all of it.
  v_captured := greatest(v_old."captured", coalesce(payment_apply.captured,
    case when v_status = 'succeeded' then v_old."amount" else 0 end));
  v_refunded := least(v_captured, greatest(v_old."refunded", coalesce(payment_apply.refunded, 0)));
  update "better_supabase"."payments" x set
    "reference" = coalesce(x."reference", nullif(trim(payment_apply.reference), '')),
    "status" = v_status,
    "captured" = v_captured,
    "refunded" = v_refunded,
    "failure_code" = case when v_status = 'failed' then left(payment_apply.failure_code, 100) when v_status = 'succeeded' then null else x."failure_code" end,
    "failure_reason" = case when v_status = 'failed' then left(payment_apply.failure_reason, 100) when v_status = 'succeeded' then null else x."failure_reason" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  if v_row."status" is distinct from v_old."status" then
    case v_row."status"
      when 'authorized' then
        perform "better_supabase".emit_event(
    'payment.authorized',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'provider', v_row."provider", 'reference', v_row."reference", 'amount', v_row."amount"::text, 'captured', v_row."captured"::text, 'currency', v_row."currency", 'status', v_row."status"),
    'payments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    'payment.authorized:' || v_row."id"::text,
    'better-supabase/payments'
  );
      when 'succeeded' then
        perform "better_supabase".emit_event(
    'payment.succeeded',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'provider', v_row."provider", 'reference', v_row."reference", 'amount', v_row."amount"::text, 'captured', v_row."captured"::text, 'currency', v_row."currency", 'status', v_row."status"),
    'payments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    'payment.succeeded:' || v_row."id"::text,
    'better-supabase/payments'
  );
      when 'failed' then
        perform "better_supabase".emit_event(
    'payment.failed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'provider', v_row."provider", 'reference', v_row."reference", 'amount', v_row."amount"::text, 'captured', v_row."captured"::text, 'currency', v_row."currency", 'status', v_row."status"),
    'payments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
      when 'cancelled' then
        perform "better_supabase".emit_event(
    'payment.cancelled',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'provider', v_row."provider", 'reference', v_row."reference", 'amount', v_row."amount"::text, 'captured', v_row."captured"::text, 'currency', v_row."currency", 'status', v_row."status"),
    'payments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    'payment.cancelled:' || v_row."id"::text,
    'better-supabase/payments'
  );
      else
        null;
    end case;
  end if;
  if v_row."status" = 'succeeded' and v_old."status" is distinct from 'succeeded' then
    select * into v_mandate from "better_supabase"."payment_mandates" m
      where m."capture_id" = v_row."id" and m."status" = 'pending' for update;
    if found then
      update "better_supabase"."payment_mandates" m set "status" = 'active', "activated_at" = now(), "updated_at" = now()
        where m."id" = v_mandate."id"
        returning * into v_mandate;
      perform "better_supabase".emit_event(
    'payment_mandate.activated',
    jsonb_build_object('organizationId', v_mandate."tenant_id", 'id', v_mandate."id", 'payerType', v_mandate."payer_type", 'payerId', v_mandate."payer_id", 'reference', v_mandate."reference", 'status', v_mandate."status", 'collections', v_mandate."collections", 'retryAttempts', v_mandate."retry_attempts", 'nextRetryOn', v_mandate."next_retry_on", 'requestDue', v_mandate."request_due"),
    'payment-mandates/' || v_mandate."id"::text,
    (v_mandate."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  perform better_supabase.audit_event(
    event_type => 'payment_mandate.activated',
    category => 'billing',
    target_type => 'payment_mandate',
    record_id => v_mandate."id"::text,
    target_label => v_mandate."reference",
    summary => 'activated a payment mandate',
    tenant => (v_mandate."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_mandate."tenant_id", 'id', v_mandate."id", 'payerType', v_mandate."payer_type", 'payerId', v_mandate."payer_id", 'reference', v_mandate."reference", 'status', v_mandate."status", 'collections', v_mandate."collections", 'retryAttempts', v_mandate."retry_attempts", 'nextRetryOn', v_mandate."next_retry_on", 'requestDue', v_mandate."request_due")
  );
    end if;
  end if;
  if v_row."status" = 'succeeded' and v_row."settled_at" is null and v_row."captured" > 0 and coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_settle := false;
    if v_row."subject_type" = 'invoice' and v_row."subject_id" ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      perform "better_supabase"."record_invoice_payment"(v_row."subject_id"::uuid, v_row."captured", v_row."currency"::text, now(),
        v_row."provider", coalesce(v_row."reference", v_row."id"::text));
      v_settle := true;
    end if;
    if v_row."subject_type" = 'order' and v_row."subject_id" ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      perform "better_supabase"."record_payment"(v_row."subject_id"::uuid, v_row."provider", coalesce(v_row."reference", v_row."id"::text),
        'succeeded', v_row."currency"::text, v_row."amount", v_row."captured", v_row."refunded");
      v_settle := true;
    end if;
    if v_settle then
      update "better_supabase"."payments" x set "settled_at" = now() where x."id" = v_row."id" returning * into v_row;
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('changed', v_row."status" is distinct from v_old."status");
end;
$$;
revoke execute on function "better_supabase"."payment_apply"(uuid, text, text, bigint, bigint, text, text) from public, anon, authenticated;

-- What the provider answered for a payment the caller opened: its reference,
-- status and amounts. Takes payments.write.
create or replace function "better_supabase"."sync_payment"(payment_id uuid, reference text, status text, captured bigint default null,
  refunded bigint default null, failure_code text default null, failure_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."payments" x where x."id" = sync_payment.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'payments.write'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return "better_supabase"."payment_apply"(sync_payment.payment_id, sync_payment.reference, sync_payment.status, sync_payment.captured,
    sync_payment.refunded, sync_payment.failure_code, sync_payment.failure_reason);
end;
$$;
revoke execute on function "better_supabase"."sync_payment"(uuid, text, text, bigint, bigint, text, text) from public, anon;
grant execute on function "better_supabase"."sync_payment"(uuid, text, text, bigint, bigint, text, text) to authenticated, service_role;

create or replace function "better_supabase"."get_payment"(payment_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."payments"%rowtype;
begin
  select * into v_row from "better_supabase"."payments" x where x."id" = get_payment.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.read'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_payment"(uuid) from public, anon;
grant execute on function "better_supabase"."get_payment"(uuid) to authenticated, service_role;

-- Payments, latest first. filters is { status, provider, subjectType,
-- subjectId (each a value or a list), search (the provider reference or the
-- description), sort, direction, facet, count, limit, after, paged, total,
-- totalCap } (ADR 0749).
create or replace function "better_supabase"."list_payments"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_payments.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payments.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'provider') then
      raise exception 'facet is one of status, provider' using errcode = '22023', hint = 'PAYMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'provider' then (x."provider")::text end) as v
      from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_payments"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_payments"(uuid, jsonb) to authenticated, service_role;

-- Opens a refund of a succeeded payment: amount null refunds what is left
-- after the refunds so far and those still pending. The same
-- idempotency_key returns the refund it opened first. The TypeScript client
-- then asks the provider and calls sync_payment_refund.
-- @bsb-human-only
create or replace function "better_supabase"."open_payment_refund"(payment_id uuid, amount bigint default null, reason text default null,
  idempotency_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payments"%rowtype;
  v_refund "better_supabase"."payment_refunds"%rowtype;
  v_left bigint;
  v_amount bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payments" x where x."id" = open_payment_refund.payment_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if open_payment_refund.idempotency_key is not null then
    select * into v_refund from "better_supabase"."payment_refunds" x
      where x."tenant_id" = v_row."tenant_id" and x."idempotency_key" = open_payment_refund.idempotency_key;
    if found then
      if v_refund."payment_id" <> v_row."id" or (open_payment_refund.amount is not null and open_payment_refund.amount <> v_refund."amount") then
        raise exception 'this idempotency key opened a refund of another payment or amount' using errcode = 'PT409', hint = 'PAYMENT_IDEMPOTENCY_CONFLICT';
      end if;
      return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."tenant_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at") || jsonb_build_object('provider', v_row."provider", 'paymentReference', v_row."reference");
    end if;
  end if;
  if v_row."status" <> 'succeeded' or v_row."reference" is null then
    raise exception 'only a succeeded payment can be refunded' using errcode = 'PT409', hint = 'PAYMENT_NOT_REFUNDABLE';
  end if;
  v_left := v_row."captured" - v_row."refunded" - coalesce((select sum(y."amount") from "better_supabase"."payment_refunds" y
    where y."payment_id" = v_row."id" and y."status" = 'pending'), 0);
  v_amount := coalesce(open_payment_refund.amount, v_left);
  if v_amount <= 0 or v_amount > v_left then
    raise exception 'a refund is more than zero and at most what is left to refund' using errcode = '22023', hint = 'PAYMENT_REFUND_INVALID';
  end if;
  insert into "better_supabase"."payment_refunds" ("tenant_id", "payment_id", "idempotency_key", "amount", "currency", "reason", "created_by")
  values (v_row."tenant_id", v_row."id", coalesce(open_payment_refund.idempotency_key, gen_random_uuid()::text), v_amount,
    v_row."currency", left(nullif(trim(open_payment_refund.reason), ''), 1000), auth.uid())
  returning * into v_refund;
  perform "better_supabase".emit_event(
    'payment_refund.created',
    jsonb_build_object('organizationId', v_refund."tenant_id", 'id', v_refund."id", 'paymentId', v_refund."payment_id", 'amount', v_refund."amount"::text, 'currency', v_refund."currency", 'status', v_refund."status"),
    'payment-refunds/' || v_refund."id"::text,
    (v_refund."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  perform better_supabase.audit_event(
    event_type => 'payment_refund.created',
    category => 'billing',
    target_type => 'payment_refund',
    record_id => v_refund."id"::text,
    summary => 'opened a refund',
    tenant => (v_refund."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_refund."tenant_id", 'id', v_refund."id", 'paymentId', v_refund."payment_id", 'amount', v_refund."amount"::text, 'currency', v_refund."currency", 'status', v_refund."status")
  );
  return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."tenant_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at") || jsonb_build_object('provider', v_row."provider", 'paymentReference', v_row."reference");
end;
$$;
revoke execute on function "better_supabase"."open_payment_refund"(uuid, bigint, text, text) from public, anon;
grant execute on function "better_supabase"."open_payment_refund"(uuid, bigint, text, text) to authenticated, service_role;

-- Mirrors the provider's answer for a refund: its reference (set once) and
-- status. A finished refund keeps its status. A succeeded refund adds to the
-- payment's refunded amount and, when the payment was recorded on an invoice
-- or an order, is recorded there too. Internal.
create or replace function "better_supabase"."payment_refund_apply"(refund_id uuid, reference text, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_refund "better_supabase"."payment_refunds"%rowtype;
  v_old "better_supabase"."payment_refunds"%rowtype;
  v_row "better_supabase"."payments"%rowtype;
  v_status text := case payment_refund_apply.status when 'canceled' then 'cancelled' else payment_refund_apply.status end;
  v_settle boolean;
begin
  select * into v_old from "better_supabase"."payment_refunds" x where x."id" = payment_refund_apply.refund_id for update;
  if not found then
    raise exception 'no such refund' using errcode = 'P0002', hint = 'PAYMENT_REFUND_NOT_FOUND';
  end if;
  if v_status not in ('pending', 'succeeded', 'failed', 'cancelled') then
    raise exception 'unknown refund status' using errcode = '22023', hint = 'PAYMENT_STATUS_INVALID';
  end if;
  if payment_refund_apply.reference is not null and v_old."reference" is not null and v_old."reference" <> payment_refund_apply.reference then
    raise exception 'the refund already has another provider reference' using errcode = 'PT409', hint = 'PAYMENT_REFERENCE_CONFLICT';
  end if;
  if v_old."status" <> 'pending' then
    v_status := v_old."status";
  end if;
  update "better_supabase"."payment_refunds" x set "reference" = coalesce(x."reference", nullif(trim(payment_refund_apply.reference), '')),
    "status" = v_status, "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_refund;
  select * into v_row from "better_supabase"."payments" x where x."id" = v_refund."payment_id" for update;
  if v_refund."status" = 'succeeded' then
    update "better_supabase"."payments" x set "refunded" = least(x."captured", greatest(x."refunded", (select coalesce(sum(y."amount"), 0)
      from "better_supabase"."payment_refunds" y where y."payment_id" = x."id" and y."status" = 'succeeded'))), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  if v_refund."status" is distinct from v_old."status" then
    if v_refund."status" = 'succeeded' then
      perform "better_supabase".emit_event(
    'payment_refund.succeeded',
    jsonb_build_object('organizationId', v_refund."tenant_id", 'id', v_refund."id", 'paymentId', v_refund."payment_id", 'amount', v_refund."amount"::text, 'currency', v_refund."currency", 'status', v_refund."status"),
    'payment-refunds/' || v_refund."id"::text,
    (v_refund."tenant_id")::text,
    'payment_refund.succeeded:' || v_refund."id"::text,
    'better-supabase/payments'
  );
    elsif v_refund."status" in ('failed', 'cancelled') then
      perform "better_supabase".emit_event(
    'payment_refund.failed',
    jsonb_build_object('organizationId', v_refund."tenant_id", 'id', v_refund."id", 'paymentId', v_refund."payment_id", 'amount', v_refund."amount"::text, 'currency', v_refund."currency", 'status', v_refund."status"),
    'payment-refunds/' || v_refund."id"::text,
    (v_refund."tenant_id")::text,
    'payment_refund.failed:' || v_refund."id"::text,
    'better-supabase/payments'
  );
    end if;
  end if;
  if v_refund."status" = 'succeeded' and v_refund."settled_at" is null and v_row."settled_at" is not null and coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_settle := false;
    if v_row."subject_type" = 'invoice' then
      perform "better_supabase"."record_invoice_payment"(v_row."subject_id"::uuid, -v_refund."amount", v_row."currency"::text, now(),
        v_row."provider", 'refund:' || coalesce(v_refund."reference", v_refund."id"::text));
      v_settle := true;
    end if;
    if v_row."subject_type" = 'order' then
      perform "better_supabase"."record_payment"(v_row."subject_id"::uuid, v_row."provider", coalesce(v_row."reference", v_row."id"::text),
        'succeeded', v_row."currency"::text, v_row."amount", v_row."captured", v_row."refunded");
      v_settle := true;
    end if;
    if v_settle then
      update "better_supabase"."payment_refunds" x set "settled_at" = now() where x."id" = v_refund."id" returning * into v_refund;
    end if;
  end if;
  return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."tenant_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at");
end;
$$;
revoke execute on function "better_supabase"."payment_refund_apply"(uuid, text, text) from public, anon, authenticated;

create or replace function "better_supabase"."sync_payment_refund"(refund_id uuid, reference text, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."payment_refunds" x where x."id" = sync_payment_refund.refund_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'payments.write'), false)) then
    raise exception 'no such refund' using errcode = 'P0002', hint = 'PAYMENT_REFUND_NOT_FOUND';
  end if;
  return "better_supabase"."payment_refund_apply"(sync_payment_refund.refund_id, sync_payment_refund.reference, sync_payment_refund.status);
end;
$$;
revoke execute on function "better_supabase"."sync_payment_refund"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."sync_payment_refund"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."list_payment_refunds"(payment_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."payments"%rowtype;
begin
  select * into v_row from "better_supabase"."payments" x where x."id" = list_payment_refunds.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.read'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'paymentId', x."payment_id",
      'reference', x."reference", 'idempotencyKey', x."idempotency_key", 'amount', x."amount"::text,
      'currency', x."currency", 'status', x."status", 'reason', x."reason",
      'settledAt', x."settled_at", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") order by x."created_at", x."id")
    from "better_supabase"."payment_refunds" x where x."payment_id" = v_row."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_refunds"(uuid) from public, anon;
grant execute on function "better_supabase"."list_payment_refunds"(uuid) to authenticated, service_role;

-- The tenant's disputes, newest first, optionally of one status.
create or replace function "better_supabase"."list_payment_disputes"(tenant uuid, status text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_disputes.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'paymentId', x."payment_id",
      'reference', x."reference", 'amount', x."amount"::text, 'currency', x."currency",
      'status', x."status", 'reason', x."reason", 'evidenceDueAt', x."evidence_due_at",
      'closedAt', x."closed_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id")
    from "better_supabase"."payment_disputes" x where x."tenant_id" = list_payment_disputes.tenant
      and (list_payment_disputes.status is null or x."status" = list_payment_disputes.status)), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_disputes"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_payment_disputes"(uuid, text) to authenticated, service_role;

-- The tenant's payouts, newest first, optionally of one status.
create or replace function "better_supabase"."list_payment_payouts"(tenant uuid, status text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_payouts.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'tenantId', x."tenant_id", 'accountId', x."account_id", 'provider', x."provider", 'reference', x."reference", 'amount', x."amount", 'currency', x."currency", 'status', x."status", 'arrivalDate', x."arrival_date", 'failureCode', x."failure_code", 'failureReason', x."failure_reason", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id")
    from "better_supabase"."payment_payouts" x where x."tenant_id" = list_payment_payouts.tenant
      and (list_payment_payouts.status is null or x."status" = list_payment_payouts.status)), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_payouts"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_payment_payouts"(uuid, text) to authenticated, service_role;

-- Saves a payment method the provider holds for a payer (a registered
-- subject). method: { reference, type, customer, brand, last4, expires
-- (YYYY-MM), mandateReference, mandateStatus, isDefault }. Only references and
-- display fields: never a card number. The same provider reference updates.
create or replace function "better_supabase"."save_payment_method"(tenant uuid, payer_type text, payer_id text, provider text, method jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_method jsonb := coalesce(save_payment_method.method, '{}'::jsonb);
  v_row "better_supabase"."payment_methods"%rowtype;
  v_old "better_supabase"."payment_methods"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_payment_method.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if save_payment_method.payer_type is null or save_payment_method.payer_id is null
    or not false then
    raise exception 'the payer is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  if coalesce(trim(save_payment_method.provider), '') = '' or coalesce(trim(v_method ->> 'reference'), '') = ''
    or coalesce(v_method ->> 'type', '') !~ '^[a-z][a-z0-9_]{0,39}$' then
    raise exception 'a method has a provider, the provider''s reference and a type' using errcode = '22023', hint = 'PAYMENT_METHOD_INVALID';
  end if;
  if coalesce(v_method ->> 'last4', '0000') !~ '^[0-9A-Za-z]{4}$' or coalesce(v_method ->> 'expires', '2000-01') !~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
    or coalesce(v_method ->> 'mandateStatus', 'active') not in ('pending', 'active', 'inactive') then
    raise exception 'last4 is four characters, expires is YYYY-MM and a mandate is pending, active or inactive' using errcode = '22023', hint = 'PAYMENT_METHOD_INVALID';
  end if;
  select * into v_old from "better_supabase"."payment_methods" x
    where x."provider" = save_payment_method.provider and x."reference" = v_method ->> 'reference' for update;
  if found and (v_old."tenant_id" is distinct from save_payment_method.tenant or v_old."payer_type" is distinct from save_payment_method.payer_type
    or v_old."payer_id" is distinct from save_payment_method.payer_id) then
    raise exception 'this payment method is saved for another payer' using errcode = 'PT409', hint = 'PAYMENT_METHOD_TAKEN';
  end if;
  v_default := coalesce((v_method ->> 'isDefault')::boolean, v_old."is_default", false);
  if v_default then
    update "better_supabase"."payment_methods" x set "is_default" = false, "updated_at" = now()
      where x."tenant_id" = save_payment_method.tenant and x."payer_type" = save_payment_method.payer_type
        and x."payer_id" = save_payment_method.payer_id and x."is_default" and x."reference" <> v_method ->> 'reference';
  end if;
  insert into "better_supabase"."payment_methods" as x ("tenant_id", "payer_type", "payer_id", "provider", "customer", "reference", "type",
    "brand", "last4", "expires", "mandate_reference", "mandate_status", "is_default", "created_by")
  values (save_payment_method.tenant, save_payment_method.payer_type, save_payment_method.payer_id, save_payment_method.provider,
    nullif(trim(v_method ->> 'customer'), ''), v_method ->> 'reference', v_method ->> 'type', nullif(trim(v_method ->> 'brand'), ''),
    v_method ->> 'last4', v_method ->> 'expires', nullif(trim(v_method ->> 'mandateReference'), ''), v_method ->> 'mandateStatus', v_default, auth.uid())
  on conflict ("provider", "reference") do update set
    "customer" = excluded."customer", "type" = excluded."type", "brand" = excluded."brand",
    "last4" = excluded."last4", "expires" = excluded."expires",
    "mandate_reference" = excluded."mandate_reference", "mandate_status" = excluded."mandate_status",
    "is_default" = excluded."is_default", "updated_at" = now()
  returning * into v_row;
  if v_old."id" is null then
    perform "better_supabase".emit_event(
    'payment_method.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'payerType', v_row."payer_type", 'payerId', v_row."payer_id", 'provider', v_row."provider", 'type', v_row."type"),
    'payment-methods/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  perform better_supabase.audit_event(
    event_type => 'payment_method.created',
    category => 'billing',
    target_type => 'payment_method',
    record_id => v_row."id"::text,
    summary => 'saved a payment method',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'payerType', v_row."payer_type", 'payerId', v_row."payer_id", 'provider', v_row."provider", 'type', v_row."type")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'customer', v_row."customer",
      'reference', v_row."reference", 'type', v_row."type", 'brand', v_row."brand", 'last4', v_row."last4",
      'expires', v_row."expires", 'mandateReference', v_row."mandate_reference", 'mandateStatus', v_row."mandate_status",
      'isDefault', v_row."is_default", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."save_payment_method"(uuid, text, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."save_payment_method"(uuid, text, text, text, jsonb) to authenticated, service_role;

-- A tenant's saved methods, of one payer when payer_type and payer_id are set.
create or replace function "better_supabase"."list_payment_methods"(tenant uuid, payer_type text default null, payer_id text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_methods.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'payerType', x."payer_type",
      'payerId', x."payer_id", 'provider', x."provider", 'customer', x."customer",
      'reference', x."reference", 'type', x."type", 'brand', x."brand", 'last4', x."last4",
      'expires', x."expires", 'mandateReference', x."mandate_reference", 'mandateStatus', x."mandate_status",
      'isDefault', x."is_default", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."is_default" desc, x."created_at", x."id")
    from "better_supabase"."payment_methods" x where x."tenant_id" = list_payment_methods.tenant
      and (list_payment_methods.payer_type is null or x."payer_type" = list_payment_methods.payer_type)
      and (list_payment_methods.payer_id is null or x."payer_id" = list_payment_methods.payer_id)), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_methods"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_payment_methods"(uuid, text, text) to authenticated, service_role;

-- Forgets a saved method. Detaching it at the provider is the caller's step.
create or replace function "better_supabase"."delete_payment_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_methods"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_methods" x where x."id" = delete_payment_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment method you can change' using errcode = 'P0002', hint = 'PAYMENT_METHOD_NOT_FOUND';
  end if;
  delete from "better_supabase"."payment_methods" x where x."id" = v_row."id";
  perform "better_supabase".emit_event(
    'payment_method.deleted',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'payerType', v_row."payer_type", 'payerId', v_row."payer_id", 'provider', v_row."provider", 'type', v_row."type"),
    'payment-methods/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  perform better_supabase.audit_event(
    event_type => 'payment_method.deleted',
    category => 'billing',
    target_type => 'payment_method',
    record_id => v_row."id"::text,
    summary => 'deleted a payment method',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'payerType', v_row."payer_type", 'payerId', v_row."payer_id", 'provider', v_row."provider", 'type', v_row."type")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'customer', v_row."customer",
      'reference', v_row."reference", 'type', v_row."type", 'brand', v_row."brand", 'last4', v_row."last4",
      'expires', v_row."expires", 'mandateReference', v_row."mandate_reference", 'mandateStatus', v_row."mandate_status",
      'isDefault', v_row."is_default", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."delete_payment_method"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_payment_method"(uuid) to authenticated, service_role;

-- Applies one provider webhook event, once per provider and event id: a
-- redelivery returns outcome duplicate and changes nothing. event: { id,
-- type, paymentId (the provider's), reference (the payment's id, which the
-- provider carries back), amount (minor units), refundId, failureCode,
-- failureReason, dispute: { id, status, reason, amount, evidenceDueAt },
-- account: { id, status, capabilities } }. Types: payment.requires_action,
-- payment.processing, payment.authorized, payment.succeeded,
-- payment.failed, payment.canceled, refund.succeeded, refund.failed,
-- dispute.created, dispute.updated, dispute.closed and account.updated;
-- others are ignored. Service role only: the webhook inbox worker calls it.
create or replace function "better_supabase"."apply_payment_event"(provider text, event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id text := apply_payment_event.event ->> 'id';
  v_type text := apply_payment_event.event ->> 'type';
  v_row "better_supabase"."payments"%rowtype;
  v_refund "better_supabase"."payment_refunds"%rowtype;
  v_dispute "better_supabase"."payment_disputes"%rowtype;
  v_old_dispute "better_supabase"."payment_disputes"%rowtype;
  v_account "better_supabase"."payment_accounts"%rowtype;
  v_old_account "better_supabase"."payment_accounts"%rowtype;
  v_method "better_supabase"."payment_methods"%rowtype;
  v_payout "better_supabase"."payment_payouts"%rowtype;
  v_account_ref text := nullif(trim(apply_payment_event.event ->> 'accountId'), '');
  v_amount bigint;
  v_outcome text := 'applied';
  v_result jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role applies provider events' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if coalesce(trim(apply_payment_event.provider), '') = '' or coalesce(v_id, '') = '' or coalesce(v_type, '') = '' then
    raise exception 'an event has a provider, an id and a type' using errcode = '22023', hint = 'PAYMENT_EVENT_INVALID';
  end if;
  begin
    v_amount := (apply_payment_event.event ->> 'amount')::bigint;
  exception
    when invalid_text_representation or numeric_value_out_of_range then
      raise exception 'amount is whole minor units' using errcode = '22023', hint = 'PAYMENT_EVENT_INVALID';
  end;
  insert into "better_supabase"."payment_provider_events" ("provider", "event_id", "type", "outcome")
  values (apply_payment_event.provider, v_id, v_type, 'applied')
  on conflict do nothing;
  if not found then
    return jsonb_build_object('outcome', 'duplicate', 'eventId', v_id, 'type', v_type);
  end if;

  if v_type = 'account.updated' then
    select * into v_old_account from "better_supabase"."payment_accounts" x
      where x."provider" = apply_payment_event.provider and x."reference" = apply_payment_event.event -> 'account' ->> 'id' for update;
    if not found then
      v_outcome := 'ignored';
    else
      update "better_supabase"."payment_accounts" x set
        "status" = case when apply_payment_event.event -> 'account' ->> 'status' in ('pending', 'active', 'restricted', 'disabled')
          then apply_payment_event.event -> 'account' ->> 'status' else x."status" end,
        "capabilities" = case when jsonb_typeof(apply_payment_event.event -> 'account' -> 'capabilities') = 'object'
          then apply_payment_event.event -> 'account' -> 'capabilities' else x."capabilities" end,
        "updated_at" = now()
      where x."id" = v_old_account."id"
      returning * into v_account;
      if v_account."status" is distinct from v_old_account."status" or v_account."capabilities" is distinct from v_old_account."capabilities" then
        perform "better_supabase".emit_event(
    'payment_account.updated',
    jsonb_build_object('organizationId', v_account."tenant_id", 'id', v_account."id", 'provider', v_account."provider", 'reference', v_account."reference", 'status', v_account."status"),
    'payment-accounts/' || v_account."id"::text,
    (v_account."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  perform better_supabase.audit_event(
    event_type => 'payment_account.updated',
    category => 'configuration',
    target_type => 'payment_account',
    record_id => v_account."id"::text,
    target_label => v_account."reference",
    summary => 'updated a payment account',
    tenant => (v_account."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_account."tenant_id", 'id', v_account."id", 'provider', v_account."provider", 'reference', v_account."reference", 'status', v_account."status")
  );
      end if;
      v_result := jsonb_build_object('id', v_account."id", 'organizationId', v_account."tenant_id", 'provider', v_account."provider",
      'reference', v_account."reference", 'status', v_account."status", 'capabilities', v_account."capabilities",
      'isDefault', v_account."is_default", 'credentialRef', v_account."credential_ref",
      'createdAt', v_account."created_at", 'updatedAt', v_account."updated_at");
    end if;
  elsif v_type = 'mandate.updated' and coalesce(apply_payment_event.event -> 'mandate' ->> 'status', '') in ('pending', 'active', 'inactive') then
    if v_account_ref is not null then
      select * into v_account from "better_supabase"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."reference" = v_account_ref;
    end if;
    update "better_supabase"."payment_methods" x set
      "mandate_reference" = coalesce(nullif(trim(apply_payment_event.event -> 'mandate' ->> 'reference'), ''), x."mandate_reference"),
      "mandate_status" = apply_payment_event.event -> 'mandate' ->> 'status',
      "updated_at" = now()
    where x."provider" = apply_payment_event.provider
      and (v_account_ref is null or x."tenant_id" = v_account."tenant_id")
      and (
        (coalesce(apply_payment_event.event -> 'mandate' ->> 'reference', '') <> '' and x."mandate_reference" = apply_payment_event.event -> 'mandate' ->> 'reference')
        or (coalesce(apply_payment_event.event -> 'mandate' ->> 'paymentMethodId', '') <> '' and x."reference" = apply_payment_event.event -> 'mandate' ->> 'paymentMethodId')
      )
    returning * into v_method;
    if found then
      v_result := jsonb_build_object('id', v_method."id", 'organizationId', v_method."tenant_id", 'payerType', v_method."payer_type",
      'payerId', v_method."payer_id", 'provider', v_method."provider", 'customer', v_method."customer",
      'reference', v_method."reference", 'type', v_method."type", 'brand', v_method."brand", 'last4', v_method."last4",
      'expires', v_method."expires", 'mandateReference', v_method."mandate_reference", 'mandateStatus', v_method."mandate_status",
      'isDefault', v_method."is_default", 'createdAt', v_method."created_at", 'updatedAt', v_method."updated_at");
    else
      v_outcome := 'ignored';
    end if;
  elsif v_type in ('payout.created', 'payout.updated', 'payout.paid', 'payout.failed', 'payout.canceled')
    and coalesce(apply_payment_event.event -> 'payout' ->> 'id', '') <> '' then
    if v_account_ref is not null then
      select * into v_account from "better_supabase"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."reference" = v_account_ref;
    else
      select * into v_account from "better_supabase"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."is_default"
        order by x."created_at" limit 1;
    end if;
    if v_account."id" is null then
      v_outcome := 'ignored';
    else
      insert into "better_supabase"."payment_payouts" as x ("tenant_id", "account_id", "provider", "reference", "amount", "currency", "status", "arrival_date", "failure_code", "failure_reason")
      values (
        v_account."tenant_id",
        v_account."id",
        apply_payment_event.provider,
        apply_payment_event.event -> 'payout' ->> 'id',
        coalesce((apply_payment_event.event -> 'payout' ->> 'amount')::bigint, v_amount, 0),
        coalesce(nullif(upper(trim(apply_payment_event.event -> 'payout' ->> 'currency')), ''), 'EUR'),
        case apply_payment_event.event -> 'payout' ->> 'status'
          when 'canceled' then 'cancelled'
          when 'cancelled' then 'cancelled'
          when 'in_transit' then 'in_transit'
          when 'paid' then 'paid'
          when 'failed' then 'failed'
          else 'pending' end,
        (apply_payment_event.event -> 'payout' ->> 'arrivalDate')::date,
        left(nullif(trim(apply_payment_event.event -> 'payout' ->> 'failureCode'), ''), 100),
        left(nullif(trim(apply_payment_event.event -> 'payout' ->> 'failureReason'), ''), 1000)
      )
      on conflict ("provider", "reference") do update set
        "amount" = excluded."amount",
        "currency" = excluded."currency",
        "status" = case when x."status" in ('paid', 'failed', 'cancelled') then x."status" else excluded."status" end,
        "arrival_date" = coalesce(excluded."arrival_date", x."arrival_date"),
        "failure_code" = coalesce(excluded."failure_code", x."failure_code"),
        "failure_reason" = coalesce(excluded."failure_reason", x."failure_reason"),
        "updated_at" = now()
      returning * into v_payout;
      if v_type = 'payout.created' then
        perform "better_supabase".emit_event(
    'payment_payout.created',
    jsonb_build_object('organizationId', v_payout."tenant_id", 'id', v_payout."id", 'accountId', v_payout."account_id", 'provider', v_payout."provider", 'reference', v_payout."reference", 'amount', v_payout."amount"::text, 'currency', v_payout."currency", 'status', v_payout."status"),
    'payment-payouts/' || v_payout."id"::text,
    (v_payout."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
      elsif v_type = 'payout.updated' then
        perform "better_supabase".emit_event(
    'payment_payout.updated',
    jsonb_build_object('organizationId', v_payout."tenant_id", 'id', v_payout."id", 'accountId', v_payout."account_id", 'provider', v_payout."provider", 'reference', v_payout."reference", 'amount', v_payout."amount"::text, 'currency', v_payout."currency", 'status', v_payout."status"),
    'payment-payouts/' || v_payout."id"::text,
    (v_payout."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
      elsif v_type = 'payout.paid' then
        perform "better_supabase".emit_event(
    'payment_payout.paid',
    jsonb_build_object('organizationId', v_payout."tenant_id", 'id', v_payout."id", 'accountId', v_payout."account_id", 'provider', v_payout."provider", 'reference', v_payout."reference", 'amount', v_payout."amount"::text, 'currency', v_payout."currency", 'status', v_payout."status"),
    'payment-payouts/' || v_payout."id"::text,
    (v_payout."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
      elsif v_type = 'payout.failed' then
        perform "better_supabase".emit_event(
    'payment_payout.failed',
    jsonb_build_object('organizationId', v_payout."tenant_id", 'id', v_payout."id", 'accountId', v_payout."account_id", 'provider', v_payout."provider", 'reference', v_payout."reference", 'amount', v_payout."amount"::text, 'currency', v_payout."currency", 'status', v_payout."status"),
    'payment-payouts/' || v_payout."id"::text,
    (v_payout."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
      elsif v_type = 'payout.canceled' then
        perform "better_supabase".emit_event(
    'payment_payout.cancelled',
    jsonb_build_object('organizationId', v_payout."tenant_id", 'id', v_payout."id", 'accountId', v_payout."account_id", 'provider', v_payout."provider", 'reference', v_payout."reference", 'amount', v_payout."amount"::text, 'currency', v_payout."currency", 'status', v_payout."status"),
    'payment-payouts/' || v_payout."id"::text,
    (v_payout."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
      end if;
      v_result := jsonb_build_object('id', v_payout."id", 'tenantId', v_payout."tenant_id", 'accountId', v_payout."account_id", 'provider', v_payout."provider", 'reference', v_payout."reference", 'amount', v_payout."amount", 'currency', v_payout."currency", 'status', v_payout."status", 'arrivalDate', v_payout."arrival_date", 'failureCode', v_payout."failure_code", 'failureReason', v_payout."failure_reason", 'createdAt', v_payout."created_at", 'updatedAt', v_payout."updated_at");
    end if;
  else
    select * into v_row from "better_supabase"."payments" x
      where x."provider" = apply_payment_event.provider and x."reference" = apply_payment_event.event ->> 'paymentId'
        and (v_account_ref is null or exists (select 1 from "better_supabase"."payment_accounts" a where a."id" = x."account_id" and a."reference" = v_account_ref));
    if not found and coalesce(apply_payment_event.event ->> 'reference', '') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      select * into v_row from "better_supabase"."payments" x
        where x."id" = (apply_payment_event.event ->> 'reference')::uuid and x."provider" = apply_payment_event.provider
          and (x."reference" is null or x."reference" = apply_payment_event.event ->> 'paymentId')
          and (v_account_ref is null or exists (select 1 from "better_supabase"."payment_accounts" a where a."id" = x."account_id" and a."reference" = v_account_ref));
    end if;
    if v_row."id" is null then
      v_outcome := 'ignored';
    elsif v_type in ('payment.requires_action', 'payment.processing', 'payment.authorized', 'payment.succeeded', 'payment.failed', 'payment.canceled') then
      v_result := "better_supabase"."payment_apply"(v_row."id", apply_payment_event.event ->> 'paymentId', substr(v_type, 9),
        case when v_type = 'payment.succeeded' then v_amount end, null,
        apply_payment_event.event ->> 'failureCode', apply_payment_event.event ->> 'failureReason');
    elsif v_type in ('refund.pending', 'refund.succeeded', 'refund.failed', 'refund.canceled') and coalesce(apply_payment_event.event ->> 'refundId', '') <> '' then
      v_refund := null;
      select * into v_refund from "better_supabase"."payment_refunds" x
        where x."payment_id" = v_row."id" and x."reference" = apply_payment_event.event ->> 'refundId' for update;
      if v_refund."id" is null then
        -- Reconcile webhook-before-response races: bind an open pending refund
        -- row that has not stored its provider reference yet.
        select * into v_refund from "better_supabase"."payment_refunds" x
          where x."payment_id" = v_row."id" and x."reference" is null
            and x."status" = 'pending' and (v_amount is null or x."amount" = v_amount)
          order by x."created_at", x."id" limit 1 for update;
      end if;
      if v_refund."id" is null then
        -- A refund made at the provider, such as from its dashboard.
        if coalesce(v_amount, 0) <= 0 then
          v_outcome := 'ignored';
        else
          insert into "better_supabase"."payment_refunds" ("tenant_id", "payment_id", "reference", "idempotency_key", "amount", "currency")
          values (v_row."tenant_id", v_row."id", apply_payment_event.event ->> 'refundId',
            left(apply_payment_event.provider || ':' || (apply_payment_event.event ->> 'refundId'), 255), v_amount, v_row."currency")
          returning * into v_refund;
          perform "better_supabase".emit_event(
    'payment_refund.created',
    jsonb_build_object('organizationId', v_refund."tenant_id", 'id', v_refund."id", 'paymentId', v_refund."payment_id", 'amount', v_refund."amount"::text, 'currency', v_refund."currency", 'status', v_refund."status"),
    'payment-refunds/' || v_refund."id"::text,
    (v_refund."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  perform better_supabase.audit_event(
    event_type => 'payment_refund.created',
    category => 'billing',
    target_type => 'payment_refund',
    record_id => v_refund."id"::text,
    summary => 'opened a refund',
    tenant => (v_refund."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_refund."tenant_id", 'id', v_refund."id", 'paymentId', v_refund."payment_id", 'amount', v_refund."amount"::text, 'currency', v_refund."currency", 'status', v_refund."status")
  );
        end if;
      end if;
      if v_outcome = 'applied' then
        v_result := "better_supabase"."payment_refund_apply"(v_refund."id", apply_payment_event.event ->> 'refundId', substr(v_type, 8));
      end if;
    elsif v_type in ('dispute.created', 'dispute.updated', 'dispute.closed') and coalesce(apply_payment_event.event -> 'dispute' ->> 'id', '') <> '' then
      select * into v_old_dispute from "better_supabase"."payment_disputes" x
        where x."payment_id" = v_row."id" and x."reference" = apply_payment_event.event -> 'dispute' ->> 'id' for update;
      insert into "better_supabase"."payment_disputes" as x ("tenant_id", "payment_id", "reference", "amount", "currency", "status", "reason", "evidence_due_at", "closed_at")
      values (v_row."tenant_id", v_row."id", apply_payment_event.event -> 'dispute' ->> 'id',
        coalesce(v_amount, v_row."captured"), v_row."currency",
        case when apply_payment_event.event -> 'dispute' ->> 'status' in ('needs_response', 'under_review', 'won', 'lost')
          then apply_payment_event.event -> 'dispute' ->> 'status' else 'needs_response' end,
        left(apply_payment_event.event -> 'dispute' ->> 'reason', 100),
        (apply_payment_event.event -> 'dispute' ->> 'evidenceDueAt')::timestamptz,
        case when apply_payment_event.event -> 'dispute' ->> 'status' in ('won', 'lost') then now() end)
      on conflict ("payment_id", "reference") do update set
        "status" = case when x."status" in ('won', 'lost') then x."status" else excluded."status" end,
        "amount" = excluded."amount",
        "reason" = coalesce(excluded."reason", x."reason"),
        "evidence_due_at" = coalesce(excluded."evidence_due_at", x."evidence_due_at"),
        "closed_at" = coalesce(x."closed_at", excluded."closed_at"),
        "updated_at" = now()
      returning * into v_dispute;
      if v_old_dispute."id" is null then
        perform "better_supabase".emit_event(
    'payment_dispute.created',
    jsonb_build_object('organizationId', v_dispute."tenant_id", 'id', v_dispute."id", 'paymentId', v_dispute."payment_id", 'amount', v_dispute."amount"::text, 'currency', v_dispute."currency", 'status', v_dispute."status", 'reason', v_dispute."reason"),
    'payment-disputes/' || v_dispute."id"::text,
    (v_dispute."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
      end if;
      if v_dispute."status" in ('won', 'lost') and v_old_dispute."status" is distinct from v_dispute."status" then
        perform "better_supabase".emit_event(
    'payment_dispute.closed',
    jsonb_build_object('organizationId', v_dispute."tenant_id", 'id', v_dispute."id", 'paymentId', v_dispute."payment_id", 'amount', v_dispute."amount"::text, 'currency', v_dispute."currency", 'status', v_dispute."status", 'reason', v_dispute."reason"),
    'payment-disputes/' || v_dispute."id"::text,
    (v_dispute."tenant_id")::text,
    'payment_dispute.closed:' || v_dispute."id"::text,
    'better-supabase/payments'
  );
      elsif v_old_dispute."id" is not null and v_old_dispute."status" is distinct from v_dispute."status" then
        perform "better_supabase".emit_event(
    'payment_dispute.updated',
    jsonb_build_object('organizationId', v_dispute."tenant_id", 'id', v_dispute."id", 'paymentId', v_dispute."payment_id", 'amount', v_dispute."amount"::text, 'currency', v_dispute."currency", 'status', v_dispute."status", 'reason', v_dispute."reason"),
    'payment-disputes/' || v_dispute."id"::text,
    (v_dispute."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
      end if;
      v_result := jsonb_build_object('id', v_dispute."id", 'organizationId', v_dispute."tenant_id", 'paymentId', v_dispute."payment_id",
      'reference', v_dispute."reference", 'amount', v_dispute."amount"::text, 'currency', v_dispute."currency",
      'status', v_dispute."status", 'reason', v_dispute."reason", 'evidenceDueAt', v_dispute."evidence_due_at",
      'closedAt', v_dispute."closed_at", 'createdAt', v_dispute."created_at", 'updatedAt', v_dispute."updated_at");
    else
      v_outcome := 'ignored';
    end if;
  end if;
  update "better_supabase"."payment_provider_events" x set "outcome" = v_outcome, "payment_id" = v_row."id"
  where x."provider" = apply_payment_event.provider and x."event_id" = v_id;
  return jsonb_build_object('outcome', v_outcome, 'eventId', v_id, 'type', v_type, 'paymentId', v_row."id", 'result', v_result);
end;
$$;
revoke execute on function "better_supabase"."apply_payment_event"(text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."apply_payment_event"(text, jsonb) to service_role;

-- Saves a SEPA mandate for a payer (a registered subject). mandate:
-- { reference (default MND- and 16 characters), scheme (sepa_core, the
-- default, or sepa_b2b), signedOn (default today), debtorName, debtorIban,
-- debtorBic, oneOff, provider, activated (default false: the mandate waits for
-- its first online payment, see link_payment_mandate), retryAfterDays (3),
-- retryMaxAttempts (3) }. The reference is unique per tenant; saving the same
-- reference again for the same payer and account returns the mandate saved first.
-- @bsb-human-only
create or replace function "better_supabase"."create_payment_mandate"(tenant uuid, payer_type text, payer_id text, mandate jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_mandate jsonb := coalesce(create_payment_mandate.mandate, '{}'::jsonb);
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_reference text := coalesce(nullif(trim(v_mandate ->> 'reference'), ''), 'MND-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16)));
  v_iban text := upper(regexp_replace(coalesce(v_mandate ->> 'debtorIban', ''), '\s', '', 'g'));
  v_bic text := nullif(upper(trim(v_mandate ->> 'debtorBic')), '');
  v_signed date;
  v_after integer;
  v_max integer;
  v_active boolean := coalesce((v_mandate ->> 'activated')::boolean, false);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_payment_mandate.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if create_payment_mandate.payer_type is null or create_payment_mandate.payer_id is null
    or not false then
    raise exception 'the payer is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  begin
    v_signed := coalesce((v_mandate ->> 'signedOn')::date, current_date);
    v_after := coalesce((v_mandate ->> 'retryAfterDays')::integer, 3);
    v_max := coalesce((v_mandate ->> 'retryMaxAttempts')::integer, 3);
  exception
    when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
      raise exception 'signedOn is a date and the retry numbers are whole numbers' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end;
  if v_signed > current_date then
    raise exception 'a mandate is signed on or before today' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  if v_after < 1 or v_after > 60 or v_max < 0 or v_max > 10 then
    raise exception 'retryAfterDays is 1 to 60 and retryMaxAttempts 0 to 10' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  if coalesce(v_mandate ->> 'scheme', 'sepa_core') not in ('sepa_core', 'sepa_b2b')
    or v_iban !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$' or coalesce(trim(v_mandate ->> 'debtorName'), '') = ''
    or length(trim(v_mandate ->> 'debtorName')) > 70
    or (v_bic is not null and v_bic !~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$')
    or length(v_reference) > 35 or v_reference !~ '^[A-Za-z0-9/?:().,''+-]+$' or v_reference ~ '^/|/$|//' then
    raise exception 'a mandate has a scheme, a reference of at most 35 SEPA characters, the debtor''s name and a valid IBAN' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  begin
    insert into "better_supabase"."payment_mandates" ("tenant_id", "payer_type", "payer_id", "provider", "reference", "scheme",
      "signed_on", "debtor_name", "debtor_iban", "debtor_bic", "one_off", "status", "activated_at",
      "retry_after_days", "retry_max_attempts", "created_by")
    values (create_payment_mandate.tenant, create_payment_mandate.payer_type, create_payment_mandate.payer_id,
      nullif(trim(v_mandate ->> 'provider'), ''), v_reference, coalesce(v_mandate ->> 'scheme', 'sepa_core'),
      v_signed, trim(v_mandate ->> 'debtorName'), v_iban, v_bic, coalesce((v_mandate ->> 'oneOff')::boolean, false),
      case when v_active then 'active' else 'pending' end, case when v_active then now() end,
      v_after, v_max, auth.uid())
    returning * into v_row;
  exception
    when unique_violation then
      -- The same reference for the same payer and account is the same mandate.
      select * into v_row from "better_supabase"."payment_mandates" y
        where y."tenant_id" = create_payment_mandate.tenant and y."reference" = v_reference
          and y."payer_type" = create_payment_mandate.payer_type and y."payer_id" = create_payment_mandate.payer_id
          and y."debtor_iban" = v_iban;
      if found then
        return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
      end if;
      raise exception 'this mandate reference is already used' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_TAKEN';
  end;
  perform "better_supabase".emit_event(
    'payment_mandate.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'payerType', v_row."payer_type", 'payerId', v_row."payer_id", 'reference', v_row."reference", 'status', v_row."status", 'collections', v_row."collections", 'retryAttempts', v_row."retry_attempts", 'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due"),
    'payment-mandates/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  perform better_supabase.audit_event(
    event_type => 'payment_mandate.created',
    category => 'billing',
    target_type => 'payment_mandate',
    record_id => v_row."id"::text,
    target_label => v_row."reference",
    summary => 'created a payment mandate',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'payerType', v_row."payer_type", 'payerId', v_row."payer_id", 'reference', v_row."reference", 'status', v_row."status", 'collections', v_row."collections", 'retryAttempts', v_row."retry_attempts", 'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_payment_mandate"(uuid, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_payment_mandate"(uuid, text, text, jsonb) to authenticated, service_role;

-- Names the online payment that captures a pending mandate. The mandate turns
-- active when that payment succeeds, or at once when it already has.
create or replace function "better_supabase"."link_payment_mandate"(mandate_id uuid, payment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_payment "better_supabase"."payments"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = link_payment_mandate.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  select * into v_payment from "better_supabase"."payments" y where y."id" = link_payment_mandate.payment_id and y."tenant_id" = v_row."tenant_id";
  if not found then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'pending' then
    raise exception 'only a pending mandate waits for its first payment' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_PENDING';
  end if;
  if v_payment."status" in ('failed', 'cancelled') then
    raise exception 'the payment failed or was cancelled' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_PAYMENT_ENDED';
  end if;
  update "better_supabase"."payment_mandates" x set "capture_id" = v_payment."id",
    "provider" = coalesce(x."provider", v_payment."provider"),
    "status" = case when v_payment."status" = 'succeeded' then 'active' else x."status" end,
    "activated_at" = case when v_payment."status" = 'succeeded' then now() else x."activated_at" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'active' then
    perform "better_supabase".emit_event(
    'payment_mandate.activated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'payerType', v_row."payer_type", 'payerId', v_row."payer_id", 'reference', v_row."reference", 'status', v_row."status", 'collections', v_row."collections", 'retryAttempts', v_row."retry_attempts", 'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due"),
    'payment-mandates/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  perform better_supabase.audit_event(
    event_type => 'payment_mandate.activated',
    category => 'billing',
    target_type => 'payment_mandate',
    record_id => v_row."id"::text,
    target_label => v_row."reference",
    summary => 'activated a payment mandate',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'payerType', v_row."payer_type", 'payerId', v_row."payer_id", 'reference', v_row."reference", 'status', v_row."status", 'collections', v_row."collections", 'retryAttempts', v_row."retry_attempts", 'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."link_payment_mandate"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."link_payment_mandate"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_payment_mandate"(mandate_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
begin
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = get_payment_mandate.mandate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.read'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_payment_mandate"(uuid) from public, anon;
grant execute on function "better_supabase"."get_payment_mandate"(uuid) to authenticated, service_role;

-- A tenant's mandates, newest first. filters is { payerType, payerId, status,
-- retryDueOn (a date: the mandates whose retry is due on or before it),
-- requestDue (true: those that wait for a payment request), limit }.
create or replace function "better_supabase"."list_payment_mandates"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_payment_mandates.filters, '{}'::jsonb);
  v_due date;
  v_limit integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_mandates.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  begin
    v_due := (v_filters ->> 'retryDueOn')::date;
    v_limit := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  exception
    when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
      raise exception 'retryDueOn is a date and limit a whole number' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s."id", 'organizationId', s."tenant_id", 'payerType', s."payer_type",
      'payerId', s."payer_id", 'provider', s."provider", 'reference', s."reference",
      'scheme', s."scheme", 'signedOn', s."signed_on", 'debtorName', s."debtor_name",
      'debtorIban', s."debtor_iban", 'debtorBic', s."debtor_bic", 'oneOff', s."one_off",
      'status', s."status",
      'sequence', case when s."one_off" then 'OOFF' when s."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', s."collections", 'lastCollectedOn', s."last_collected_on", 'final', s."final",
      'firstPaymentId', s."capture_id", 'activatedAt', s."activated_at",
      'revokedOn', s."revoked_on", 'revokedReason', s."revoked_reason",
      'retryAfterDays', s."retry_after_days", 'retryMaxAttempts', s."retry_max_attempts",
      'retryAttempts', s."retry_attempts", 'reversedOn', s."reversed_on",
      'nextRetryOn', s."next_retry_on", 'requestDue', s."request_due",
      'createdBy', s."created_by", 'createdAt', s."created_at", 'updatedAt', s."updated_at") order by s."created_at" desc, s."id")
    from (select * from "better_supabase"."payment_mandates" x
      where x."tenant_id" = list_payment_mandates.tenant
        and (v_filters ->> 'payerType' is null or x."payer_type" = v_filters ->> 'payerType')
        and (v_filters ->> 'payerId' is null or x."payer_id" = v_filters ->> 'payerId')
        and (v_filters ->> 'status' is null or x."status" = v_filters ->> 'status')
        and (v_due is null or (x."next_retry_on" is not null and x."next_retry_on" <= v_due))
        and (coalesce((v_filters ->> 'requestDue')::boolean, false) = false or x."request_due")
      order by x."created_at" desc, x."id"
      limit v_limit) s), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_mandates"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_payment_mandates"(uuid, jsonb) to authenticated, service_role;

-- Revokes a mandate from a day on (default today): no collection on or after
-- it, and no retry. A revoked or completed mandate is a conflict.
create or replace function "better_supabase"."revoke_payment_mandate"(mandate_id uuid, revoked_on date default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = revoke_payment_mandate.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."status" in ('revoked', 'completed') then
    raise exception 'the mandate is already revoked or completed' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_ENDED';
  end if;
  update "better_supabase"."payment_mandates" x set "status" = 'revoked', "revoked_on" = coalesce(revoke_payment_mandate.revoked_on, current_date),
    "revoked_reason" = left(nullif(trim(revoke_payment_mandate.reason), ''), 1000),
    "next_retry_on" = null, "request_due" = false, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'payment_mandate.revoked',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'payerType', v_row."payer_type", 'payerId', v_row."payer_id", 'reference', v_row."reference", 'status', v_row."status", 'collections', v_row."collections", 'retryAttempts', v_row."retry_attempts", 'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due"),
    'payment-mandates/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  perform better_supabase.audit_event(
    event_type => 'payment_mandate.revoked',
    category => 'billing',
    target_type => 'payment_mandate',
    record_id => v_row."id"::text,
    target_label => v_row."reference",
    summary => 'revoked a payment mandate',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'payerType', v_row."payer_type", 'payerId', v_row."payer_id", 'reference', v_row."reference", 'status', v_row."status", 'collections', v_row."collections", 'retryAttempts', v_row."retry_attempts", 'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."revoke_payment_mandate"(uuid, date, text) from public, anon;
grant execute on function "better_supabase"."revoke_payment_mandate"(uuid, date, text) to authenticated, service_role;

-- Counts a collection under an active mandate, as directDebitBatch does once
-- the bank accepts the file: the next sequence is RCUR, or the mandate
-- completes on a one-off or a final collection. A collection made while a
-- retry waits is that retry; any other collection starts the retry count over.
create or replace function "better_supabase"."record_payment_mandate_collection"(mandate_id uuid, collected_on date default null, final boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_on date := coalesce(record_payment_mandate_collection.collected_on, current_date);
  v_retry boolean;
  v_end boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = record_payment_mandate_collection.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' or (v_row."revoked_on" is not null and v_row."revoked_on" <= v_on) then
    raise exception 'only an active mandate can be collected' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_ACTIVE';
  end if;
  v_retry := v_row."next_retry_on" is not null or v_row."request_due";
  v_end := v_row."one_off" or coalesce(record_payment_mandate_collection.final, false);
  update "better_supabase"."payment_mandates" x set "collections" = x."collections" + 1, "last_collected_on" = v_on,
    "final" = v_end and not x."one_off", "status" = case when v_end then 'completed' else x."status" end,
    "retry_attempts" = case when v_retry then x."retry_attempts" else 0 end,
    "next_retry_on" = null, "request_due" = false, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'payment_mandate.collected',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'payerType', v_row."payer_type", 'payerId', v_row."payer_id", 'reference', v_row."reference", 'status', v_row."status", 'collections', v_row."collections", 'retryAttempts', v_row."retry_attempts", 'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due"),
    'payment-mandates/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."record_payment_mandate_collection"(uuid, date, boolean) from public, anon;
grant execute on function "better_supabase"."record_payment_mandate_collection"(uuid, date, boolean) to authenticated, service_role;

-- A collection came back (a storno). While retryable is true, the mandate is
-- active and fewer than retry_max_attempts retries were made, the next try is
-- retry_after_days after reversed_on (next_retry_on). Past that, or for a
-- reason a retry can't fix (retryable false: no mandate, closed account),
-- request_due is set: the payer is asked to pay online instead.
create or replace function "better_supabase"."reverse_payment_mandate_collection"(mandate_id uuid, reversed_on date default null, retryable boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_on date := coalesce(reverse_payment_mandate_collection.reversed_on, current_date);
  v_retry boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = reverse_payment_mandate_collection.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."collections" = 0 then
    raise exception 'nothing was collected under this mandate' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_COLLECTED';
  end if;
  v_retry := coalesce(reverse_payment_mandate_collection.retryable, true) and v_row."status" = 'active'
    and v_row."retry_attempts" < v_row."retry_max_attempts";
  update "better_supabase"."payment_mandates" x set "reversed_on" = v_on,
    "retry_attempts" = case when v_retry then x."retry_attempts" + 1 else x."retry_attempts" end,
    "next_retry_on" = case when v_retry then v_on + x."retry_after_days" end,
    "request_due" = not v_retry, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'payment_mandate.reversed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'payerType', v_row."payer_type", 'payerId', v_row."payer_id", 'reference', v_row."reference", 'status', v_row."status", 'collections', v_row."collections", 'retryAttempts', v_row."retry_attempts", 'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due"),
    'payment-mandates/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  perform better_supabase.audit_event(
    event_type => 'payment_mandate.reversed',
    category => 'billing',
    target_type => 'payment_mandate',
    record_id => v_row."id"::text,
    target_label => v_row."reference",
    summary => 'recorded a payment mandate reversal',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'payerType', v_row."payer_type", 'payerId', v_row."payer_id", 'reference', v_row."reference", 'status', v_row."status", 'collections', v_row."collections", 'retryAttempts', v_row."retry_attempts", 'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."reverse_payment_mandate_collection"(uuid, date, boolean) from public, anon;
grant execute on function "better_supabase"."reverse_payment_mandate_collection"(uuid, date, boolean) to authenticated, service_role;

-- The payment status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'processing>requires_action' then 'require_action'
        when 'authorized>requires_action' then 'require_action'
        when 'failed>requires_action' then 'require_action'
        when 'requires_action>processing' then 'process'
        when 'authorized>processing' then 'process'
        when 'failed>processing' then 'process'
        when 'requires_action>authorized' then 'authorize'
        when 'processing>authorized' then 'authorize'
        when 'failed>authorized' then 'authorize'
        when 'requires_action>succeeded' then 'succeed'
        when 'processing>succeeded' then 'succeed'
        when 'authorized>succeeded' then 'succeed'
        when 'failed>succeeded' then 'succeed'
        when 'requires_action>failed' then 'fail'
        when 'processing>failed' then 'fail'
        when 'authorized>failed' then 'fail'
        when 'requires_action>cancelled' then 'cancel'
        when 'processing>cancelled' then 'cancel'
        when 'authorized>cancelled' then 'cancel'
        when 'failed>cancelled' then 'cancel'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_status"() from public, anon, authenticated;
create trigger "bsb_payment_status_guard" after update on "better_supabase"."payments"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_status"();
-- Records each payment status change. An import records none.
create or replace function "better_supabase"."record_payment_status"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event(
    'payment.status_changed',
    jsonb_build_object(
      'organizationId', new."tenant_id"::text,
      'subjectType', 'payment',
      'subjectId', new."id"::text,
      'id', new."id"::text,
      'from', v_from,
      'to', v_to,
      'transition', (
      case v_from || '>' || v_to
        when 'processing>requires_action' then 'require_action'
        when 'authorized>requires_action' then 'require_action'
        when 'failed>requires_action' then 'require_action'
        when 'requires_action>processing' then 'process'
        when 'authorized>processing' then 'process'
        when 'failed>processing' then 'process'
        when 'requires_action>authorized' then 'authorize'
        when 'processing>authorized' then 'authorize'
        when 'failed>authorized' then 'authorize'
        when 'requires_action>succeeded' then 'succeed'
        when 'processing>succeeded' then 'succeed'
        when 'authorized>succeeded' then 'succeed'
        when 'failed>succeeded' then 'succeed'
        when 'requires_action>failed' then 'fail'
        when 'processing>failed' then 'fail'
        when 'authorized>failed' then 'fail'
        when 'requires_action>cancelled' then 'cancel'
        when 'processing>cancelled' then 'cancel'
        when 'authorized>cancelled' then 'cancel'
        when 'failed>cancelled' then 'cancel'
      end
    ),
      'reason', nullif(current_setting('better_supabase.transition_reason', true), '')
    ),
    'payments/' || new."id"::text,
    (new."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'payment', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$$;
revoke execute on function "better_supabase"."record_payment_status"() from public, anon, authenticated;
create trigger "bsb_payment_status_record" after update on "better_supabase"."payments"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."record_payment_status"();

-- The payment_refund status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_refund_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'pending>succeeded' then 'succeed'
        when 'pending>failed' then 'fail'
        when 'pending>cancelled' then 'cancel'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment refund can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_refund_status"() from public, anon, authenticated;
create trigger "bsb_payment_refund_status_guard" after update on "better_supabase"."payment_refunds"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_refund_status"();
-- Records each payment_refund status change. An import records none.
create or replace function "better_supabase"."record_payment_refund_status"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event(
    'payment_refund.status_changed',
    jsonb_build_object(
      'organizationId', new."tenant_id"::text,
      'subjectType', 'payment_refund',
      'subjectId', new."id"::text,
      'id', new."id"::text,
      'from', v_from,
      'to', v_to,
      'transition', (
      case v_from || '>' || v_to
        when 'pending>succeeded' then 'succeed'
        when 'pending>failed' then 'fail'
        when 'pending>cancelled' then 'cancel'
      end
    ),
      'reason', nullif(current_setting('better_supabase.transition_reason', true), '')
    ),
    'payment-refunds/' || new."id"::text,
    (new."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'payment_refund', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$$;
revoke execute on function "better_supabase"."record_payment_refund_status"() from public, anon, authenticated;
create trigger "bsb_payment_refund_status_record" after update on "better_supabase"."payment_refunds"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."record_payment_refund_status"();

-- The payment_dispute status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_dispute_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'needs_response>under_review' then 'review'
        when 'under_review>needs_response' then 'ask'
        when 'needs_response>won' then 'win'
        when 'under_review>won' then 'win'
        when 'needs_response>lost' then 'lose'
        when 'under_review>lost' then 'lose'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment dispute can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_dispute_status"() from public, anon, authenticated;
create trigger "bsb_payment_dispute_status_guard" after update on "better_supabase"."payment_disputes"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_dispute_status"();
-- Records each payment_dispute status change. An import records none.
create or replace function "better_supabase"."record_payment_dispute_status"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event(
    'payment_dispute.status_changed',
    jsonb_build_object(
      'organizationId', new."tenant_id"::text,
      'subjectType', 'payment_dispute',
      'subjectId', new."id"::text,
      'id', new."id"::text,
      'from', v_from,
      'to', v_to,
      'transition', (
      case v_from || '>' || v_to
        when 'needs_response>under_review' then 'review'
        when 'under_review>needs_response' then 'ask'
        when 'needs_response>won' then 'win'
        when 'under_review>won' then 'win'
        when 'needs_response>lost' then 'lose'
        when 'under_review>lost' then 'lose'
      end
    ),
      'reason', nullif(current_setting('better_supabase.transition_reason', true), '')
    ),
    'payment-disputes/' || new."id"::text,
    (new."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'payment_dispute', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$$;
revoke execute on function "better_supabase"."record_payment_dispute_status"() from public, anon, authenticated;
create trigger "bsb_payment_dispute_status_record" after update on "better_supabase"."payment_disputes"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."record_payment_dispute_status"();

-- The payment_mandate status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_mandate_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'pending>active' then 'activate'
        when 'pending>revoked' then 'revoke'
        when 'active>revoked' then 'revoke'
        when 'active>completed' then 'complete'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment mandate can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('revoke') then coalesce(better_supabase.can('tenant', new."tenant_id", 'payments.write'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_mandate_status"() from public, anon, authenticated;
create trigger "bsb_payment_mandate_status_guard" after update on "better_supabase"."payment_mandates"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_mandate_status"();
-- Records each payment_mandate status change. An import records none.
create or replace function "better_supabase"."record_payment_mandate_status"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event(
    'payment_mandate.status_changed',
    jsonb_build_object(
      'organizationId', new."tenant_id"::text,
      'subjectType', 'payment_mandate',
      'subjectId', new."id"::text,
      'id', new."id"::text,
      'from', v_from,
      'to', v_to,
      'transition', (
      case v_from || '>' || v_to
        when 'pending>active' then 'activate'
        when 'pending>revoked' then 'revoke'
        when 'active>revoked' then 'revoke'
        when 'active>completed' then 'complete'
      end
    ),
      'reason', nullif(current_setting('better_supabase.transition_reason', true), '')
    ),
    'payment-mandates/' || new."id"::text,
    (new."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'payment_mandate', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$$;
revoke execute on function "better_supabase"."record_payment_mandate_status"() from public, anon, authenticated;
create trigger "bsb_payment_mandate_status_record" after update on "better_supabase"."payment_mandates"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."record_payment_mandate_status"();

-- The payment_payout status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_payout_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'pending>in_transit' then 'transit'
        when 'pending>paid' then 'pay'
        when 'in_transit>paid' then 'pay'
        when 'pending>failed' then 'fail'
        when 'in_transit>failed' then 'fail'
        when 'pending>cancelled' then 'cancel'
        when 'in_transit>cancelled' then 'cancel'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment payout can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_payout_status"() from public, anon, authenticated;
create trigger "bsb_payment_payout_status_guard" after update on "better_supabase"."payment_payouts"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_payout_status"();
-- Records each payment_payout status change. An import records none.
create or replace function "better_supabase"."record_payment_payout_status"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event(
    'payment_payout.status_changed',
    jsonb_build_object(
      'organizationId', new."tenant_id"::text,
      'subjectType', 'payment_payout',
      'subjectId', new."id"::text,
      'id', new."id"::text,
      'from', v_from,
      'to', v_to,
      'transition', (
      case v_from || '>' || v_to
        when 'pending>in_transit' then 'transit'
        when 'pending>paid' then 'pay'
        when 'in_transit>paid' then 'pay'
        when 'pending>failed' then 'fail'
        when 'in_transit>failed' then 'fail'
        when 'pending>cancelled' then 'cancel'
        when 'in_transit>cancelled' then 'cancel'
      end
    ),
      'reason', nullif(current_setting('better_supabase.transition_reason', true), '')
    ),
    'payment-payouts/' || new."id"::text,
    (new."tenant_id")::text,
    null,
    'better-supabase/payments'
  );
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'payment_payout', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$$;
revoke execute on function "better_supabase"."record_payment_payout_status"() from public, anon, authenticated;
create trigger "bsb_payment_payout_status_record" after update on "better_supabase"."payment_payouts"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."record_payment_payout_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."payment_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_refunds" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_refunds" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_refunds" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_refunds" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_disputes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_disputes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_disputes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_disputes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_payouts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_payouts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_payouts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_payouts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_methods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_methods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_methods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_methods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_mandates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_mandates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_mandates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_mandates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."payment_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_refunds"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_disputes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_payouts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_mandates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.payments deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"payment","event_prefix":"payment"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.payment_refunds deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"payment_refund","event_prefix":"payment_refund"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.payment_disputes deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"payment_dispute","event_prefix":"payment_dispute"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.payment_accounts deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"payment_account","event_prefix":"payment_account"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.payment_methods deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"payment_method","event_prefix":"payment_method"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.payment_mandates deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"payment_mandate","event_prefix":"payment_mandate"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.payment_payouts deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"payment_payout","event_prefix":"payment_payout"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_193_payments.sql
-- better-supabase module: payments
-- @bsb-block-data payments
-- @bsb-hash sha256:c0d648cddf98b9fb8583b47f4b3623eb0479d7d58bb7c2b9083c38089ce573d5
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('payments', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_193_payments.sql
-- better-supabase module: payments
-- @bsb-block payments@1 managed
-- @bsb-hash sha256:3411d64e70e8d823a28407701cf189755c4c9b1b29750e5f5a0abcc64d120ec4
-- Provider payments over any payable record (an invoice, an order, a booking): each tenant's provider accounts such as Stripe Connect, payments with an idempotency key in bigint minor units mirroring the provider's status, refunds, disputes, saved methods and provider mandates as references only, SEPA mandates kept per payer with their sequence, revocation and a retry policy after a reversal, and provider webhooks applied once per event id. A payment that succeeds on an invoice or an order is recorded by that block.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Payments: provider payments over any payable record. A tenant's provider
-- accounts (Stripe Connect), payments bound to a record with an idempotency
-- key and a mirror of the provider's status, refunds, disputes, saved methods
-- and mandates as provider references, and provider webhooks applied once.
-- A payment that succeeds on an invoice or an order is recorded there.

-- A tenant's account with a payment provider, such as a Stripe Connect
-- account. reference is the provider's account id, never a key: a tenant's
-- own API key lives in the credentials block and credential_ref names it.
create table "app_private"."payment_accounts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "provider" text not null constraint bsb_payment_accounts_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "reference" text not null constraint bsb_payment_accounts_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "status" text not null default 'pending' constraint bsb_payment_accounts_status_check check ("status" in ('pending', 'active', 'restricted', 'disabled')),
  -- The provider's capabilities, such as { "card_payments": "active" }.
  "capabilities" jsonb not null default '{}'::jsonb,
  "is_default" boolean not null default false,
  "credential_ref" text,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("provider", "reference")
);
create index "payment_accounts_tenant_idx" on "app_private"."payment_accounts" ("tenant_id", "provider");
create unique index "payment_accounts_default_idx" on "app_private"."payment_accounts" ("tenant_id", "provider") where "is_default";
alter table "app_private"."payment_accounts" enable row level security;
revoke all on "app_private"."payment_accounts" from public, anon, authenticated;
grant select on "app_private"."payment_accounts" to authenticated;
grant all on "app_private"."payment_accounts" to service_role;
create policy bsb_payment_accounts_read on "app_private"."payment_accounts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A payment for a payable record (subject_type, subject_id): an invoice, an
-- order, a booking or any registered subject. A mirror of the provider's
-- payment: reference is its id, and status, captured and refunded follow its
-- webhooks. Money is minor units (ADR 0037). The client secret is never
-- stored.
create table "app_private"."payments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "account_id" uuid references "app_private"."payment_accounts" ("id") on delete restrict,
  "provider" text not null constraint bsb_payments_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "reference" text constraint bsb_payments_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 255),
  "idempotency_key" text not null constraint bsb_payments_idempotency_key_check check (length("idempotency_key") >= 1 and length("idempotency_key") <= 255),
  "amount" bigint not null constraint bsb_payments_amount_check check ("amount" > 0),
  "currency" char(3) not null constraint bsb_payments_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "captured" bigint not null default 0 constraint bsb_payments_captured_check check ("captured" >= 0),
  "refunded" bigint not null default 0 constraint bsb_payments_refunded_check check ("refunded" >= 0),
  "status" text not null default 'requires_action' constraint bsb_payments_status_check check ("status" in ('requires_action', 'processing', 'authorized', 'succeeded', 'failed', 'cancelled')),
  "capture_method" text not null default 'automatic' constraint bsb_payments_capture_method_check check ("capture_method" in ('automatic', 'manual')),
  "customer" text constraint bsb_payments_customer_check check ("customer" is null or length("customer") <= 255),
  "failure_code" text constraint bsb_payments_failure_code_check check ("failure_code" is null or length("failure_code") <= 100),
  "failure_reason" text constraint bsb_payments_failure_reason_check check ("failure_reason" is null or length("failure_reason") <= 100),
  "description" text constraint bsb_payments_description_check check ("description" is null or length("description") <= 1000),
  "metadata" jsonb not null default '{}'::jsonb,
  -- When the payable's own block recorded the payment (an invoice payment,
  -- an order's paid total).
  "settled_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "idempotency_key"),
  constraint bsb_payments_check check ("refunded" <= "captured")
);
create unique index "payments_reference_idx" on "app_private"."payments" ("provider", "reference") where "reference" is not null;
create index "payments_subject_idx" on "app_private"."payments" ("tenant_id", "subject_type", "subject_id");
create index "payments_tenant_idx" on "app_private"."payments" ("tenant_id", "status", "created_at" desc);
create index "payments_account_idx" on "app_private"."payments" ("account_id") where "account_id" is not null;
alter table "app_private"."payments" enable row level security;
revoke all on "app_private"."payments" from public, anon, authenticated;
grant select on "app_private"."payments" to authenticated;
grant all on "app_private"."payments" to service_role;
create policy bsb_payments_read on "app_private"."payments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A refund of a payment. reference is the provider's refund id.
create table "app_private"."payment_refunds" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "payment_id" uuid not null references "app_private"."payments" ("id") on delete cascade,
  "reference" text constraint bsb_payment_refunds_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 255),
  "idempotency_key" text not null constraint bsb_payment_refunds_idempotency_key_check check (length("idempotency_key") >= 1 and length("idempotency_key") <= 255),
  "amount" bigint not null constraint bsb_payment_refunds_amount_check check ("amount" > 0),
  "currency" char(3) not null constraint bsb_payment_refunds_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'pending' constraint bsb_payment_refunds_status_check check ("status" in ('pending', 'succeeded', 'failed', 'cancelled')),
  "reason" text constraint bsb_payment_refunds_reason_check check ("reason" is null or length("reason") <= 1000),
  "settled_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "idempotency_key")
);
create unique index "payment_refunds_reference_idx" on "app_private"."payment_refunds" ("payment_id", "reference") where "reference" is not null;
create index "payment_refunds_parent_idx" on "app_private"."payment_refunds" ("payment_id");
alter table "app_private"."payment_refunds" enable row level security;
revoke all on "app_private"."payment_refunds" from public, anon, authenticated;
grant select on "app_private"."payment_refunds" to authenticated;
grant all on "app_private"."payment_refunds" to service_role;
create policy bsb_payment_refunds_read on "app_private"."payment_refunds"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A dispute (chargeback) the payer opened with their bank. reference is the
-- provider's dispute id.
create table "app_private"."payment_disputes" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "payment_id" uuid not null references "app_private"."payments" ("id") on delete cascade,
  "reference" text not null constraint bsb_payment_disputes_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "amount" bigint not null constraint bsb_payment_disputes_amount_check check ("amount" >= 0),
  "currency" char(3) not null constraint bsb_payment_disputes_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'needs_response' constraint bsb_payment_disputes_status_check check ("status" in ('needs_response', 'under_review', 'won', 'lost')),
  "reason" text constraint bsb_payment_disputes_reason_check check ("reason" is null or length("reason") <= 100),
  "evidence_due_at" timestamptz,
  "closed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("payment_id", "reference")
);
create index "payment_disputes_tenant_idx" on "app_private"."payment_disputes" ("tenant_id", "status");
alter table "app_private"."payment_disputes" enable row level security;
revoke all on "app_private"."payment_disputes" from public, anon, authenticated;
grant select on "app_private"."payment_disputes" to authenticated;
grant all on "app_private"."payment_disputes" to service_role;
create policy bsb_payment_disputes_read on "app_private"."payment_disputes"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A payment method saved with the provider for a payer (a registered
-- subject): only the provider's reference and what a list shows (brand, last
-- four digits, expiry) and, for a debit, its mandate. Never card data.
create table "app_private"."payment_methods" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "payer_type" text not null,
  "payer_id" text not null,
  "provider" text not null constraint bsb_payment_methods_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "customer" text constraint bsb_payment_methods_customer_check check ("customer" is null or length("customer") <= 255),
  "reference" text not null constraint bsb_payment_methods_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "type" text not null constraint bsb_payment_methods_type_check check ("type" ~ '^[a-z][a-z0-9_]{0,39}$'),
  "brand" text constraint bsb_payment_methods_brand_check check ("brand" is null or length("brand") <= 40),
  "last4" text constraint bsb_payment_methods_last4_check check ("last4" is null or "last4" ~ '^[0-9A-Za-z]{4}$'),
  "expires" text constraint bsb_payment_methods_expires_check check ("expires" is null or "expires" ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  "mandate_reference" text constraint bsb_payment_methods_mandate_reference_check check ("mandate_reference" is null or length("mandate_reference") <= 255),
  "mandate_status" text constraint bsb_payment_methods_mandate_status_check check ("mandate_status" is null or "mandate_status" in ('pending', 'active', 'inactive')),
  "is_default" boolean not null default false,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("provider", "reference")
);
create index "payment_methods_payer_idx" on "app_private"."payment_methods" ("tenant_id", "payer_type", "payer_id");
create unique index "payment_methods_default_idx" on "app_private"."payment_methods" ("tenant_id", "payer_type", "payer_id") where "is_default";
alter table "app_private"."payment_methods" enable row level security;
revoke all on "app_private"."payment_methods" from public, anon, authenticated;
grant select on "app_private"."payment_methods" to authenticated;
grant all on "app_private"."payment_methods" to service_role;
create policy bsb_payment_methods_read on "app_private"."payment_methods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- Provider webhook events applied once: a redelivered event id changes
-- nothing. Only the service role reads it.
create table "app_private"."payment_provider_events" (
  "provider" text not null,
  "event_id" text not null constraint bsb_payment_provider_events_event_id_check check (length("event_id") >= 1 and length("event_id") <= 255),
  "type" text not null,
  "payment_id" uuid references "app_private"."payments" ("id") on delete cascade,
  "outcome" text not null constraint bsb_payment_provider_events_outcome_check check ("outcome" in ('applied', 'ignored')),
  "received_at" timestamptz not null default now(),
  primary key ("provider", "event_id")
);
create index "payment_provider_events_target_idx" on "app_private"."payment_provider_events" ("payment_id") where "payment_id" is not null;
alter table "app_private"."payment_provider_events" enable row level security;
revoke all on "app_private"."payment_provider_events" from public, anon, authenticated;
grant all on "app_private"."payment_provider_events" to service_role;

-- Provider payouts to a tenant's bank account (stored from payout.* webhooks;
-- bank-feed matching is handled separately by the outbound/banking layer).
create table "app_private"."payment_payouts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid references "app_private"."payment_accounts" ("id") on delete set null,
  "provider" text not null constraint bsb_payment_payouts_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "reference" text not null constraint bsb_payment_payouts_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "amount" bigint not null,
  "currency" char(3) not null constraint bsb_payment_payouts_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'pending' constraint bsb_payment_payouts_status_check check ("status" in ('pending', 'in_transit', 'paid', 'failed', 'cancelled')),
  "arrival_date" date,
  "failure_code" text constraint bsb_payment_payouts_failure_code_check check ("failure_code" is null or length("failure_code") <= 100),
  "failure_reason" text constraint bsb_payment_payouts_failure_reason_check check ("failure_reason" is null or length("failure_reason") <= 1000),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("provider", "reference")
);
create index "payment_payouts_tenant_idx" on "app_private"."payment_payouts" ("tenant_id", "status", "created_at" desc);
create index "payment_payouts_account_idx" on "app_private"."payment_payouts" ("account_id");
alter table "app_private"."payment_payouts" enable row level security;
revoke all on "app_private"."payment_payouts" from public, anon, authenticated;
grant select on "app_private"."payment_payouts" to authenticated;
grant all on "app_private"."payment_payouts" to service_role;
create policy bsb_payment_payouts_read on "app_private"."payment_payouts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A SEPA direct debit mandate the tenant keeps for a payer (a registered
-- subject): the unique mandate reference (MndtId), the day the debtor signed,
-- the debtor's account, how many collections were made under it, and its
-- revocation. capture_id is the small online payment that captured it:
-- the mandate is pending until that payment succeeds. The retry columns hold
-- the policy after a reversal (storno): retry_after_days days after it, at
-- most retry_max_attempts times, then request_due asks for a payment request.
create table "app_private"."payment_mandates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "payer_type" text not null,
  "payer_id" text not null,
  "provider" text constraint bsb_payment_mandates_provider_check check ("provider" is null or length("provider") >= 1 and length("provider") <= 40),
  "reference" text not null constraint bsb_payment_mandates_reference_check check (length("reference") >= 1 and length("reference") <= 35
    and "reference" ~ '^[A-Za-z0-9/?:().,''+-]+$' and "reference" !~ '^/|/$|//'),
  "scheme" text not null default 'sepa_core' constraint bsb_payment_mandates_scheme_check check ("scheme" in ('sepa_core', 'sepa_b2b')),
  "signed_on" date not null,
  "debtor_name" text not null constraint bsb_payment_mandates_debtor_name_check check (length("debtor_name") >= 1 and length("debtor_name") <= 70),
  "debtor_iban" text not null constraint bsb_payment_mandates_debtor_iban_check check ("debtor_iban" ~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'),
  "debtor_bic" text constraint bsb_payment_mandates_debtor_bic_check check ("debtor_bic" is null or "debtor_bic" ~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$'),
  "one_off" boolean not null default false,
  "status" text not null default 'pending' constraint bsb_payment_mandates_status_check check ("status" in ('pending', 'active', 'revoked', 'completed')),
  "collections" integer not null default 0 constraint bsb_payment_mandates_collections_check check ("collections" >= 0),
  "last_collected_on" date,
  "final" boolean not null default false,
  "capture_id" uuid references "app_private"."payments" ("id") on delete set null,
  "activated_at" timestamptz,
  "revoked_on" date,
  "revoked_reason" text constraint bsb_payment_mandates_revoked_reason_check check ("revoked_reason" is null or length("revoked_reason") <= 1000),
  "retry_after_days" integer not null default 3 constraint bsb_payment_mandates_retry_after_days_check check ("retry_after_days" >= 1 and "retry_after_days" <= 60),
  "retry_max_attempts" integer not null default 3 constraint bsb_payment_mandates_retry_max_attempts_check check ("retry_max_attempts" >= 0 and "retry_max_attempts" <= 10),
  "retry_attempts" integer not null default 0 constraint bsb_payment_mandates_retry_attempts_check check ("retry_attempts" >= 0),
  "reversed_on" date,
  "next_retry_on" date,
  "request_due" boolean not null default false,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "reference")
);
create index "payment_mandates_payer_idx" on "app_private"."payment_mandates" ("tenant_id", "payer_type", "payer_id");
create index "payment_mandates_retry_idx" on "app_private"."payment_mandates" ("tenant_id", "next_retry_on") where "next_retry_on" is not null;
create index "payment_mandates_capture_idx" on "app_private"."payment_mandates" ("capture_id") where "capture_id" is not null;
alter table "app_private"."payment_mandates" enable row level security;
revoke all on "app_private"."payment_mandates" from public, anon, authenticated;
grant select on "app_private"."payment_mandates" to authenticated;
grant all on "app_private"."payment_mandates" to service_role;
create policy bsb_payment_mandates_read on "app_private"."payment_mandates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- Connects or updates a tenant's provider account, such as a Stripe Connect
-- account: reference is the provider's account id, credential_ref names a
-- key in the credentials block for a tenant that brings its own. The first
-- account of a provider, or one with is_default, is the one payments use.
create or replace function "app_private"."save_payment_account"(tenant uuid, provider text, reference text, status text default 'pending',
  capabilities jsonb default null, is_default boolean default null, credential_ref text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."payment_accounts"%rowtype;
  v_old "app_private"."payment_accounts"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_payment_account.tenant, 'payments.manage'), false)) then
    raise exception 'not allowed to manage payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if coalesce(trim(save_payment_account.provider), '') = '' or coalesce(trim(save_payment_account.reference), '') = '' then
    raise exception 'an account has a provider and the provider''s account id' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  if coalesce(save_payment_account.status, 'pending') not in ('pending', 'active', 'restricted', 'disabled') then
    raise exception 'status is pending, active, restricted or disabled' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  if save_payment_account.capabilities is not null and jsonb_typeof(save_payment_account.capabilities) <> 'object' then
    raise exception 'capabilities is an object' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  select * into v_old from "app_private"."payment_accounts" x
    where x."provider" = save_payment_account.provider and x."reference" = save_payment_account.reference
    for update;
  if found and v_old."tenant_id" is distinct from save_payment_account.tenant then
    raise exception 'this provider account belongs to another organization' using errcode = 'PT409', hint = 'PAYMENT_ACCOUNT_TAKEN';
  end if;
  v_default := coalesce(save_payment_account.is_default, v_old."is_default", not exists (
    select 1 from "app_private"."payment_accounts" y where y."tenant_id" = save_payment_account.tenant and y."provider" = save_payment_account.provider and y."is_default"));
  if v_default then
    update "app_private"."payment_accounts" x set "is_default" = false, "updated_at" = now()
      where x."tenant_id" = save_payment_account.tenant and x."provider" = save_payment_account.provider
        and x."is_default" and x."reference" <> save_payment_account.reference;
  end if;
  insert into "app_private"."payment_accounts" as x ("tenant_id", "provider", "reference", "status", "capabilities", "is_default", "credential_ref")
  values (save_payment_account.tenant, save_payment_account.provider, save_payment_account.reference, coalesce(save_payment_account.status, 'pending'),
    coalesce(save_payment_account.capabilities, '{}'::jsonb), v_default, nullif(trim(save_payment_account.credential_ref), ''))
  on conflict ("provider", "reference") do update set
    "status" = excluded."status",
    "capabilities" = coalesce(save_payment_account.capabilities, x."capabilities"),
    "is_default" = excluded."is_default",
    "credential_ref" = coalesce(excluded."credential_ref", x."credential_ref"),
    "updated_at" = now()
  returning * into v_row;
  if v_old."id" is null then
    null;
  elsif v_old."status" is distinct from v_row."status" or v_old."capabilities" is distinct from v_row."capabilities"
    or v_old."is_default" is distinct from v_row."is_default" or v_old."credential_ref" is distinct from v_row."credential_ref" then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'provider', v_row."provider",
      'reference', v_row."reference", 'status', v_row."status", 'capabilities', v_row."capabilities",
      'isDefault', v_row."is_default", 'credentialRef', v_row."credential_ref",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."save_payment_account"(uuid, text, text, text, jsonb, boolean, text) from public, anon;
grant execute on function "app_private"."save_payment_account"(uuid, text, text, text, jsonb, boolean, text) to authenticated, service_role;

-- The tenant's provider accounts, the default ones first.
create or replace function "app_private"."list_payment_accounts"(tenant uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_accounts.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'provider', x."provider",
      'reference', x."reference", 'status', x."status", 'capabilities', x."capabilities",
      'isDefault', x."is_default", 'credentialRef', x."credential_ref",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."is_default" desc, x."created_at")
    from "app_private"."payment_accounts" x where x."tenant_id" = list_payment_accounts.tenant), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_payment_accounts"(uuid) from public, anon;
grant execute on function "app_private"."list_payment_accounts"(uuid) to authenticated, service_role;

-- Opens a payment of amount (minor units) in currency for the payable record
-- subject_type/subject_id. The same idempotency_key returns the payment it
-- opened first, and refuses one for another record or amount. The account is
-- account_id, else the tenant's default account of the provider, else none
-- (the platform's own account). The TypeScript client then creates the
-- provider's payment and calls sync_payment.

create or replace function "app_private"."open_payment"(tenant uuid, subject_type text, subject_id text, amount bigint, currency text,
  idempotency_key text, provider text, account_id uuid default null, capture_method text default 'automatic',
  customer text default null, description text default null, metadata jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."payments"%rowtype;
  v_account uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_payment.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if open_payment.amount is null or open_payment.amount <= 0 then
    raise exception 'an amount is more than zero minor units' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if open_payment.currency is null or open_payment.currency !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if coalesce(trim(open_payment.idempotency_key), '') = '' or length(open_payment.idempotency_key) > 255 then
    raise exception 'a payment has an idempotency key of 1 to 255 characters' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if coalesce(trim(open_payment.provider), '') = '' then
    raise exception 'a payment names its provider' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if coalesce(open_payment.capture_method, 'automatic') not in ('automatic', 'manual') then
    raise exception 'capture_method is automatic or manual' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if open_payment.metadata is not null and jsonb_typeof(open_payment.metadata) <> 'object' then
    raise exception 'metadata is an object' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select * into v_row from "app_private"."payments" x
    where x."tenant_id" = open_payment.tenant and x."idempotency_key" = open_payment.idempotency_key;
  if found then
    if v_row."subject_type" is distinct from open_payment.subject_type or v_row."subject_id" is distinct from open_payment.subject_id
      or v_row."amount" is distinct from open_payment.amount or v_row."currency" is distinct from open_payment.currency
      or v_row."provider" is distinct from open_payment.provider then
      raise exception 'this idempotency key opened a payment for another record or amount' using errcode = 'PT409', hint = 'PAYMENT_IDEMPOTENCY_CONFLICT';
    end if;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "app_private"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  if open_payment.subject_type is null or open_payment.subject_id is null
    or not false then
    raise exception 'the payable record is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  if open_payment.account_id is not null then
    select x."id" into v_account from "app_private"."payment_accounts" x
      where x."id" = open_payment.account_id and x."tenant_id" = open_payment.tenant
        and x."provider" = open_payment.provider and x."status" <> 'disabled';
    if v_account is null then
      raise exception 'the account is unknown, disabled or of another provider' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
    end if;
  else
    select x."id" into v_account from "app_private"."payment_accounts" x
      where x."tenant_id" = open_payment.tenant and x."provider" = open_payment.provider
        and x."is_default" and x."status" <> 'disabled';
  end if;
  insert into "app_private"."payments" ("tenant_id", "subject_type", "subject_id", "account_id", "provider", "idempotency_key",
    "amount", "currency", "capture_method", "customer", "description", "metadata", "created_by")
  values (open_payment.tenant, open_payment.subject_type, open_payment.subject_id, v_account, open_payment.provider, open_payment.idempotency_key,
    open_payment.amount, open_payment.currency, coalesce(open_payment.capture_method, 'automatic'), nullif(trim(open_payment.customer), ''),
    nullif(trim(open_payment.description), ''), coalesce(open_payment.metadata, '{}'::jsonb), auth.uid())
  returning * into v_row;
  
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "app_private"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."open_payment"(uuid, text, text, bigint, text, text, text, uuid, text, text, text, jsonb) from public, anon;
grant execute on function "app_private"."open_payment"(uuid, text, text, bigint, text, text, text, uuid, text, text, text, jsonb) to authenticated, service_role;

-- Mirrors what the provider reports for payment_id: its reference (set once),
-- status, captured and refunded amounts and why it failed. A succeeded or
-- cancelled payment keeps its status against a late event, and amounts only
-- grow. A succeeded payment on an invoice or an order is recorded there, once,
-- when the service role applies it. Internal: sync_payment and
-- apply_payment_event call it.
create or replace function "app_private"."payment_apply"(payment_id uuid, reference text, status text, captured bigint,
  refunded bigint, failure_code text, failure_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."payments"%rowtype;
  v_old "app_private"."payments"%rowtype;
  v_status text := case payment_apply.status when 'canceled' then 'cancelled' else payment_apply.status end;
  v_captured bigint;
  v_refunded bigint;
  v_settle boolean;
  v_mandate "app_private"."payment_mandates"%rowtype;
begin
  select * into v_old from "app_private"."payments" x where x."id" = payment_apply.payment_id for update;
  if not found then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if v_status is not null and v_status not in ('requires_action', 'processing', 'authorized', 'succeeded', 'failed', 'cancelled') then
    raise exception 'unknown payment status' using errcode = '22023', hint = 'PAYMENT_STATUS_INVALID';
  end if;
  if payment_apply.reference is not null and v_old."reference" is not null and v_old."reference" <> payment_apply.reference then
    raise exception 'the payment already has another provider reference' using errcode = 'PT409', hint = 'PAYMENT_REFERENCE_CONFLICT';
  end if;
  if coalesce(payment_apply.captured, 0) < 0 or coalesce(payment_apply.refunded, 0) < 0 or payment_apply.captured > v_old."amount" then
    raise exception 'captured is zero up to the amount, and refunded zero or more' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if v_old."status" in ('succeeded', 'cancelled') or v_status is null then
    v_status := v_old."status";
  end if;
  -- Amounts only grow. A succeeded payment without a captured amount
  -- captured all of it.
  v_captured := greatest(v_old."captured", coalesce(payment_apply.captured,
    case when v_status = 'succeeded' then v_old."amount" else 0 end));
  v_refunded := least(v_captured, greatest(v_old."refunded", coalesce(payment_apply.refunded, 0)));
  update "app_private"."payments" x set
    "reference" = coalesce(x."reference", nullif(trim(payment_apply.reference), '')),
    "status" = v_status,
    "captured" = v_captured,
    "refunded" = v_refunded,
    "failure_code" = case when v_status = 'failed' then left(payment_apply.failure_code, 100) when v_status = 'succeeded' then null else x."failure_code" end,
    "failure_reason" = case when v_status = 'failed' then left(payment_apply.failure_reason, 100) when v_status = 'succeeded' then null else x."failure_reason" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  if v_row."status" is distinct from v_old."status" then
    case v_row."status"
      when 'authorized' then
        null;
      when 'succeeded' then
        null;
      when 'failed' then
        null;
      when 'cancelled' then
        null;
      else
        null;
    end case;
  end if;
  if v_row."status" = 'succeeded' and v_old."status" is distinct from 'succeeded' then
    select * into v_mandate from "app_private"."payment_mandates" m
      where m."capture_id" = v_row."id" and m."status" = 'pending' for update;
    if found then
      update "app_private"."payment_mandates" m set "status" = 'active', "activated_at" = now(), "updated_at" = now()
        where m."id" = v_mandate."id"
        returning * into v_mandate;
      null;
    end if;
  end if;
  if v_row."status" = 'succeeded' and v_row."settled_at" is null and v_row."captured" > 0 and coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_settle := false;
    if v_settle then
      update "app_private"."payments" x set "settled_at" = now() where x."id" = v_row."id" returning * into v_row;
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "app_private"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('changed', v_row."status" is distinct from v_old."status");
end;
$$;
revoke execute on function "app_private"."payment_apply"(uuid, text, text, bigint, bigint, text, text) from public, anon, authenticated;

-- What the provider answered for a payment the caller opened: its reference,
-- status and amounts. Takes payments.write.
create or replace function "app_private"."sync_payment"(payment_id uuid, reference text, status text, captured bigint default null,
  refunded bigint default null, failure_code text default null, failure_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "app_private"."payments" x where x."id" = sync_payment.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'payments.write'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return "app_private"."payment_apply"(sync_payment.payment_id, sync_payment.reference, sync_payment.status, sync_payment.captured,
    sync_payment.refunded, sync_payment.failure_code, sync_payment.failure_reason);
end;
$$;
revoke execute on function "app_private"."sync_payment"(uuid, text, text, bigint, bigint, text, text) from public, anon;
grant execute on function "app_private"."sync_payment"(uuid, text, text, bigint, bigint, text, text) to authenticated, service_role;

create or replace function "app_private"."get_payment"(payment_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "app_private"."payments"%rowtype;
begin
  select * into v_row from "app_private"."payments" x where x."id" = get_payment.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.read'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "app_private"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."get_payment"(uuid) from public, anon;
grant execute on function "app_private"."get_payment"(uuid) to authenticated, service_role;

-- Payments, latest first. filters is { status, provider, subjectType,
-- subjectId (each a value or a list), search (the provider reference or the
-- description), sort, direction, facet, count, limit, after, paged, total,
-- totalCap } (ADR 0749).
create or replace function "app_private"."list_payments"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_payments.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payments.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'provider') then
      raise exception 'facet is one of status, provider' using errcode = '22023', hint = 'PAYMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'provider' then (x."provider")::text end) as v
      from "app_private"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
      select 1 from "app_private"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "app_private"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "app_private"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "app_private"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "app_private"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."list_payments"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_payments"(uuid, jsonb) to authenticated, service_role;

-- Opens a refund of a succeeded payment: amount null refunds what is left
-- after the refunds so far and those still pending. The same
-- idempotency_key returns the refund it opened first. The TypeScript client
-- then asks the provider and calls sync_payment_refund.
-- @bsb-human-only
create or replace function "app_private"."open_payment_refund"(payment_id uuid, amount bigint default null, reason text default null,
  idempotency_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."payments"%rowtype;
  v_refund "app_private"."payment_refunds"%rowtype;
  v_left bigint;
  v_amount bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."payments" x where x."id" = open_payment_refund.payment_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if open_payment_refund.idempotency_key is not null then
    select * into v_refund from "app_private"."payment_refunds" x
      where x."tenant_id" = v_row."tenant_id" and x."idempotency_key" = open_payment_refund.idempotency_key;
    if found then
      if v_refund."payment_id" <> v_row."id" or (open_payment_refund.amount is not null and open_payment_refund.amount <> v_refund."amount") then
        raise exception 'this idempotency key opened a refund of another payment or amount' using errcode = 'PT409', hint = 'PAYMENT_IDEMPOTENCY_CONFLICT';
      end if;
      return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."tenant_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at") || jsonb_build_object('provider', v_row."provider", 'paymentReference', v_row."reference");
    end if;
  end if;
  if v_row."status" <> 'succeeded' or v_row."reference" is null then
    raise exception 'only a succeeded payment can be refunded' using errcode = 'PT409', hint = 'PAYMENT_NOT_REFUNDABLE';
  end if;
  v_left := v_row."captured" - v_row."refunded" - coalesce((select sum(y."amount") from "app_private"."payment_refunds" y
    where y."payment_id" = v_row."id" and y."status" = 'pending'), 0);
  v_amount := coalesce(open_payment_refund.amount, v_left);
  if v_amount <= 0 or v_amount > v_left then
    raise exception 'a refund is more than zero and at most what is left to refund' using errcode = '22023', hint = 'PAYMENT_REFUND_INVALID';
  end if;
  insert into "app_private"."payment_refunds" ("tenant_id", "payment_id", "idempotency_key", "amount", "currency", "reason", "created_by")
  values (v_row."tenant_id", v_row."id", coalesce(open_payment_refund.idempotency_key, gen_random_uuid()::text), v_amount,
    v_row."currency", left(nullif(trim(open_payment_refund.reason), ''), 1000), auth.uid())
  returning * into v_refund;
  null;
  return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."tenant_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at") || jsonb_build_object('provider', v_row."provider", 'paymentReference', v_row."reference");
end;
$$;
revoke execute on function "app_private"."open_payment_refund"(uuid, bigint, text, text) from public, anon;
grant execute on function "app_private"."open_payment_refund"(uuid, bigint, text, text) to authenticated, service_role;

-- Mirrors the provider's answer for a refund: its reference (set once) and
-- status. A finished refund keeps its status. A succeeded refund adds to the
-- payment's refunded amount and, when the payment was recorded on an invoice
-- or an order, is recorded there too. Internal.
create or replace function "app_private"."payment_refund_apply"(refund_id uuid, reference text, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_refund "app_private"."payment_refunds"%rowtype;
  v_old "app_private"."payment_refunds"%rowtype;
  v_row "app_private"."payments"%rowtype;
  v_status text := case payment_refund_apply.status when 'canceled' then 'cancelled' else payment_refund_apply.status end;
  v_settle boolean;
begin
  select * into v_old from "app_private"."payment_refunds" x where x."id" = payment_refund_apply.refund_id for update;
  if not found then
    raise exception 'no such refund' using errcode = 'P0002', hint = 'PAYMENT_REFUND_NOT_FOUND';
  end if;
  if v_status not in ('pending', 'succeeded', 'failed', 'cancelled') then
    raise exception 'unknown refund status' using errcode = '22023', hint = 'PAYMENT_STATUS_INVALID';
  end if;
  if payment_refund_apply.reference is not null and v_old."reference" is not null and v_old."reference" <> payment_refund_apply.reference then
    raise exception 'the refund already has another provider reference' using errcode = 'PT409', hint = 'PAYMENT_REFERENCE_CONFLICT';
  end if;
  if v_old."status" <> 'pending' then
    v_status := v_old."status";
  end if;
  update "app_private"."payment_refunds" x set "reference" = coalesce(x."reference", nullif(trim(payment_refund_apply.reference), '')),
    "status" = v_status, "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_refund;
  select * into v_row from "app_private"."payments" x where x."id" = v_refund."payment_id" for update;
  if v_refund."status" = 'succeeded' then
    update "app_private"."payments" x set "refunded" = least(x."captured", greatest(x."refunded", (select coalesce(sum(y."amount"), 0)
      from "app_private"."payment_refunds" y where y."payment_id" = x."id" and y."status" = 'succeeded'))), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  if v_refund."status" is distinct from v_old."status" then
    if v_refund."status" = 'succeeded' then
      null;
    elsif v_refund."status" in ('failed', 'cancelled') then
      null;
    end if;
  end if;
  if v_refund."status" = 'succeeded' and v_refund."settled_at" is null and v_row."settled_at" is not null and coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_settle := false;
    if v_settle then
      update "app_private"."payment_refunds" x set "settled_at" = now() where x."id" = v_refund."id" returning * into v_refund;
    end if;
  end if;
  return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."tenant_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at");
end;
$$;
revoke execute on function "app_private"."payment_refund_apply"(uuid, text, text) from public, anon, authenticated;

create or replace function "app_private"."sync_payment_refund"(refund_id uuid, reference text, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "app_private"."payment_refunds" x where x."id" = sync_payment_refund.refund_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'payments.write'), false)) then
    raise exception 'no such refund' using errcode = 'P0002', hint = 'PAYMENT_REFUND_NOT_FOUND';
  end if;
  return "app_private"."payment_refund_apply"(sync_payment_refund.refund_id, sync_payment_refund.reference, sync_payment_refund.status);
end;
$$;
revoke execute on function "app_private"."sync_payment_refund"(uuid, text, text) from public, anon;
grant execute on function "app_private"."sync_payment_refund"(uuid, text, text) to authenticated, service_role;

create or replace function "app_private"."list_payment_refunds"(payment_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "app_private"."payments"%rowtype;
begin
  select * into v_row from "app_private"."payments" x where x."id" = list_payment_refunds.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.read'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'paymentId', x."payment_id",
      'reference', x."reference", 'idempotencyKey', x."idempotency_key", 'amount', x."amount"::text,
      'currency', x."currency", 'status', x."status", 'reason', x."reason",
      'settledAt', x."settled_at", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") order by x."created_at", x."id")
    from "app_private"."payment_refunds" x where x."payment_id" = v_row."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_payment_refunds"(uuid) from public, anon;
grant execute on function "app_private"."list_payment_refunds"(uuid) to authenticated, service_role;

-- The tenant's disputes, newest first, optionally of one status.
create or replace function "app_private"."list_payment_disputes"(tenant uuid, status text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_disputes.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'paymentId', x."payment_id",
      'reference', x."reference", 'amount', x."amount"::text, 'currency', x."currency",
      'status', x."status", 'reason', x."reason", 'evidenceDueAt', x."evidence_due_at",
      'closedAt', x."closed_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id")
    from "app_private"."payment_disputes" x where x."tenant_id" = list_payment_disputes.tenant
      and (list_payment_disputes.status is null or x."status" = list_payment_disputes.status)), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_payment_disputes"(uuid, text) from public, anon;
grant execute on function "app_private"."list_payment_disputes"(uuid, text) to authenticated, service_role;

-- The tenant's payouts, newest first, optionally of one status.
create or replace function "app_private"."list_payment_payouts"(tenant uuid, status text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_payouts.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'tenantId', x."tenant_id", 'accountId', x."account_id", 'provider', x."provider", 'reference', x."reference", 'amount', x."amount", 'currency', x."currency", 'status', x."status", 'arrivalDate', x."arrival_date", 'failureCode', x."failure_code", 'failureReason', x."failure_reason", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id")
    from "app_private"."payment_payouts" x where x."tenant_id" = list_payment_payouts.tenant
      and (list_payment_payouts.status is null or x."status" = list_payment_payouts.status)), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_payment_payouts"(uuid, text) from public, anon;
grant execute on function "app_private"."list_payment_payouts"(uuid, text) to authenticated, service_role;

-- Saves a payment method the provider holds for a payer (a registered
-- subject). method: { reference, type, customer, brand, last4, expires
-- (YYYY-MM), mandateReference, mandateStatus, isDefault }. Only references and
-- display fields: never a card number. The same provider reference updates.
create or replace function "app_private"."save_payment_method"(tenant uuid, payer_type text, payer_id text, provider text, method jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_method jsonb := coalesce(save_payment_method.method, '{}'::jsonb);
  v_row "app_private"."payment_methods"%rowtype;
  v_old "app_private"."payment_methods"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_payment_method.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if save_payment_method.payer_type is null or save_payment_method.payer_id is null
    or not false then
    raise exception 'the payer is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  if coalesce(trim(save_payment_method.provider), '') = '' or coalesce(trim(v_method ->> 'reference'), '') = ''
    or coalesce(v_method ->> 'type', '') !~ '^[a-z][a-z0-9_]{0,39}$' then
    raise exception 'a method has a provider, the provider''s reference and a type' using errcode = '22023', hint = 'PAYMENT_METHOD_INVALID';
  end if;
  if coalesce(v_method ->> 'last4', '0000') !~ '^[0-9A-Za-z]{4}$' or coalesce(v_method ->> 'expires', '2000-01') !~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
    or coalesce(v_method ->> 'mandateStatus', 'active') not in ('pending', 'active', 'inactive') then
    raise exception 'last4 is four characters, expires is YYYY-MM and a mandate is pending, active or inactive' using errcode = '22023', hint = 'PAYMENT_METHOD_INVALID';
  end if;
  select * into v_old from "app_private"."payment_methods" x
    where x."provider" = save_payment_method.provider and x."reference" = v_method ->> 'reference' for update;
  if found and (v_old."tenant_id" is distinct from save_payment_method.tenant or v_old."payer_type" is distinct from save_payment_method.payer_type
    or v_old."payer_id" is distinct from save_payment_method.payer_id) then
    raise exception 'this payment method is saved for another payer' using errcode = 'PT409', hint = 'PAYMENT_METHOD_TAKEN';
  end if;
  v_default := coalesce((v_method ->> 'isDefault')::boolean, v_old."is_default", false);
  if v_default then
    update "app_private"."payment_methods" x set "is_default" = false, "updated_at" = now()
      where x."tenant_id" = save_payment_method.tenant and x."payer_type" = save_payment_method.payer_type
        and x."payer_id" = save_payment_method.payer_id and x."is_default" and x."reference" <> v_method ->> 'reference';
  end if;
  insert into "app_private"."payment_methods" as x ("tenant_id", "payer_type", "payer_id", "provider", "customer", "reference", "type",
    "brand", "last4", "expires", "mandate_reference", "mandate_status", "is_default", "created_by")
  values (save_payment_method.tenant, save_payment_method.payer_type, save_payment_method.payer_id, save_payment_method.provider,
    nullif(trim(v_method ->> 'customer'), ''), v_method ->> 'reference', v_method ->> 'type', nullif(trim(v_method ->> 'brand'), ''),
    v_method ->> 'last4', v_method ->> 'expires', nullif(trim(v_method ->> 'mandateReference'), ''), v_method ->> 'mandateStatus', v_default, auth.uid())
  on conflict ("provider", "reference") do update set
    "customer" = excluded."customer", "type" = excluded."type", "brand" = excluded."brand",
    "last4" = excluded."last4", "expires" = excluded."expires",
    "mandate_reference" = excluded."mandate_reference", "mandate_status" = excluded."mandate_status",
    "is_default" = excluded."is_default", "updated_at" = now()
  returning * into v_row;
  if v_old."id" is null then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'customer', v_row."customer",
      'reference', v_row."reference", 'type', v_row."type", 'brand', v_row."brand", 'last4', v_row."last4",
      'expires', v_row."expires", 'mandateReference', v_row."mandate_reference", 'mandateStatus', v_row."mandate_status",
      'isDefault', v_row."is_default", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."save_payment_method"(uuid, text, text, text, jsonb) from public, anon;
grant execute on function "app_private"."save_payment_method"(uuid, text, text, text, jsonb) to authenticated, service_role;

-- A tenant's saved methods, of one payer when payer_type and payer_id are set.
create or replace function "app_private"."list_payment_methods"(tenant uuid, payer_type text default null, payer_id text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_methods.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'payerType', x."payer_type",
      'payerId', x."payer_id", 'provider', x."provider", 'customer', x."customer",
      'reference', x."reference", 'type', x."type", 'brand', x."brand", 'last4', x."last4",
      'expires', x."expires", 'mandateReference', x."mandate_reference", 'mandateStatus', x."mandate_status",
      'isDefault', x."is_default", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."is_default" desc, x."created_at", x."id")
    from "app_private"."payment_methods" x where x."tenant_id" = list_payment_methods.tenant
      and (list_payment_methods.payer_type is null or x."payer_type" = list_payment_methods.payer_type)
      and (list_payment_methods.payer_id is null or x."payer_id" = list_payment_methods.payer_id)), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_payment_methods"(uuid, text, text) from public, anon;
grant execute on function "app_private"."list_payment_methods"(uuid, text, text) to authenticated, service_role;

-- Forgets a saved method. Detaching it at the provider is the caller's step.
create or replace function "app_private"."delete_payment_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."payment_methods"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."payment_methods" x where x."id" = delete_payment_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment method you can change' using errcode = 'P0002', hint = 'PAYMENT_METHOD_NOT_FOUND';
  end if;
  delete from "app_private"."payment_methods" x where x."id" = v_row."id";
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'customer', v_row."customer",
      'reference', v_row."reference", 'type', v_row."type", 'brand', v_row."brand", 'last4', v_row."last4",
      'expires', v_row."expires", 'mandateReference', v_row."mandate_reference", 'mandateStatus', v_row."mandate_status",
      'isDefault', v_row."is_default", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."delete_payment_method"(uuid) from public, anon;
grant execute on function "app_private"."delete_payment_method"(uuid) to authenticated, service_role;

-- Applies one provider webhook event, once per provider and event id: a
-- redelivery returns outcome duplicate and changes nothing. event: { id,
-- type, paymentId (the provider's), reference (the payment's id, which the
-- provider carries back), amount (minor units), refundId, failureCode,
-- failureReason, dispute: { id, status, reason, amount, evidenceDueAt },
-- account: { id, status, capabilities } }. Types: payment.requires_action,
-- payment.processing, payment.authorized, payment.succeeded,
-- payment.failed, payment.canceled, refund.succeeded, refund.failed,
-- dispute.created, dispute.updated, dispute.closed and account.updated;
-- others are ignored. Service role only: the webhook inbox worker calls it.
create or replace function "app_private"."apply_payment_event"(provider text, event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id text := apply_payment_event.event ->> 'id';
  v_type text := apply_payment_event.event ->> 'type';
  v_row "app_private"."payments"%rowtype;
  v_refund "app_private"."payment_refunds"%rowtype;
  v_dispute "app_private"."payment_disputes"%rowtype;
  v_old_dispute "app_private"."payment_disputes"%rowtype;
  v_account "app_private"."payment_accounts"%rowtype;
  v_old_account "app_private"."payment_accounts"%rowtype;
  v_method "app_private"."payment_methods"%rowtype;
  v_payout "app_private"."payment_payouts"%rowtype;
  v_account_ref text := nullif(trim(apply_payment_event.event ->> 'accountId'), '');
  v_amount bigint;
  v_outcome text := 'applied';
  v_result jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role applies provider events' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if coalesce(trim(apply_payment_event.provider), '') = '' or coalesce(v_id, '') = '' or coalesce(v_type, '') = '' then
    raise exception 'an event has a provider, an id and a type' using errcode = '22023', hint = 'PAYMENT_EVENT_INVALID';
  end if;
  begin
    v_amount := (apply_payment_event.event ->> 'amount')::bigint;
  exception
    when invalid_text_representation or numeric_value_out_of_range then
      raise exception 'amount is whole minor units' using errcode = '22023', hint = 'PAYMENT_EVENT_INVALID';
  end;
  insert into "app_private"."payment_provider_events" ("provider", "event_id", "type", "outcome")
  values (apply_payment_event.provider, v_id, v_type, 'applied')
  on conflict do nothing;
  if not found then
    return jsonb_build_object('outcome', 'duplicate', 'eventId', v_id, 'type', v_type);
  end if;

  if v_type = 'account.updated' then
    select * into v_old_account from "app_private"."payment_accounts" x
      where x."provider" = apply_payment_event.provider and x."reference" = apply_payment_event.event -> 'account' ->> 'id' for update;
    if not found then
      v_outcome := 'ignored';
    else
      update "app_private"."payment_accounts" x set
        "status" = case when apply_payment_event.event -> 'account' ->> 'status' in ('pending', 'active', 'restricted', 'disabled')
          then apply_payment_event.event -> 'account' ->> 'status' else x."status" end,
        "capabilities" = case when jsonb_typeof(apply_payment_event.event -> 'account' -> 'capabilities') = 'object'
          then apply_payment_event.event -> 'account' -> 'capabilities' else x."capabilities" end,
        "updated_at" = now()
      where x."id" = v_old_account."id"
      returning * into v_account;
      if v_account."status" is distinct from v_old_account."status" or v_account."capabilities" is distinct from v_old_account."capabilities" then
        null;
      end if;
      v_result := jsonb_build_object('id', v_account."id", 'organizationId', v_account."tenant_id", 'provider', v_account."provider",
      'reference', v_account."reference", 'status', v_account."status", 'capabilities', v_account."capabilities",
      'isDefault', v_account."is_default", 'credentialRef', v_account."credential_ref",
      'createdAt', v_account."created_at", 'updatedAt', v_account."updated_at");
    end if;
  elsif v_type = 'mandate.updated' and coalesce(apply_payment_event.event -> 'mandate' ->> 'status', '') in ('pending', 'active', 'inactive') then
    if v_account_ref is not null then
      select * into v_account from "app_private"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."reference" = v_account_ref;
    end if;
    update "app_private"."payment_methods" x set
      "mandate_reference" = coalesce(nullif(trim(apply_payment_event.event -> 'mandate' ->> 'reference'), ''), x."mandate_reference"),
      "mandate_status" = apply_payment_event.event -> 'mandate' ->> 'status',
      "updated_at" = now()
    where x."provider" = apply_payment_event.provider
      and (v_account_ref is null or x."tenant_id" = v_account."tenant_id")
      and (
        (coalesce(apply_payment_event.event -> 'mandate' ->> 'reference', '') <> '' and x."mandate_reference" = apply_payment_event.event -> 'mandate' ->> 'reference')
        or (coalesce(apply_payment_event.event -> 'mandate' ->> 'paymentMethodId', '') <> '' and x."reference" = apply_payment_event.event -> 'mandate' ->> 'paymentMethodId')
      )
    returning * into v_method;
    if found then
      v_result := jsonb_build_object('id', v_method."id", 'organizationId', v_method."tenant_id", 'payerType', v_method."payer_type",
      'payerId', v_method."payer_id", 'provider', v_method."provider", 'customer', v_method."customer",
      'reference', v_method."reference", 'type', v_method."type", 'brand', v_method."brand", 'last4', v_method."last4",
      'expires', v_method."expires", 'mandateReference', v_method."mandate_reference", 'mandateStatus', v_method."mandate_status",
      'isDefault', v_method."is_default", 'createdAt', v_method."created_at", 'updatedAt', v_method."updated_at");
    else
      v_outcome := 'ignored';
    end if;
  elsif v_type in ('payout.created', 'payout.updated', 'payout.paid', 'payout.failed', 'payout.canceled')
    and coalesce(apply_payment_event.event -> 'payout' ->> 'id', '') <> '' then
    if v_account_ref is not null then
      select * into v_account from "app_private"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."reference" = v_account_ref;
    else
      select * into v_account from "app_private"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."is_default"
        order by x."created_at" limit 1;
    end if;
    if v_account."id" is null then
      v_outcome := 'ignored';
    else
      insert into "app_private"."payment_payouts" as x ("tenant_id", "account_id", "provider", "reference", "amount", "currency", "status", "arrival_date", "failure_code", "failure_reason")
      values (
        v_account."tenant_id",
        v_account."id",
        apply_payment_event.provider,
        apply_payment_event.event -> 'payout' ->> 'id',
        coalesce((apply_payment_event.event -> 'payout' ->> 'amount')::bigint, v_amount, 0),
        coalesce(nullif(upper(trim(apply_payment_event.event -> 'payout' ->> 'currency')), ''), 'EUR'),
        case apply_payment_event.event -> 'payout' ->> 'status'
          when 'canceled' then 'cancelled'
          when 'cancelled' then 'cancelled'
          when 'in_transit' then 'in_transit'
          when 'paid' then 'paid'
          when 'failed' then 'failed'
          else 'pending' end,
        (apply_payment_event.event -> 'payout' ->> 'arrivalDate')::date,
        left(nullif(trim(apply_payment_event.event -> 'payout' ->> 'failureCode'), ''), 100),
        left(nullif(trim(apply_payment_event.event -> 'payout' ->> 'failureReason'), ''), 1000)
      )
      on conflict ("provider", "reference") do update set
        "amount" = excluded."amount",
        "currency" = excluded."currency",
        "status" = case when x."status" in ('paid', 'failed', 'cancelled') then x."status" else excluded."status" end,
        "arrival_date" = coalesce(excluded."arrival_date", x."arrival_date"),
        "failure_code" = coalesce(excluded."failure_code", x."failure_code"),
        "failure_reason" = coalesce(excluded."failure_reason", x."failure_reason"),
        "updated_at" = now()
      returning * into v_payout;
      if v_type = 'payout.created' then
        null;
      elsif v_type = 'payout.updated' then
        null;
      elsif v_type = 'payout.paid' then
        null;
      elsif v_type = 'payout.failed' then
        null;
      elsif v_type = 'payout.canceled' then
        null;
      end if;
      v_result := jsonb_build_object('id', v_payout."id", 'tenantId', v_payout."tenant_id", 'accountId', v_payout."account_id", 'provider', v_payout."provider", 'reference', v_payout."reference", 'amount', v_payout."amount", 'currency', v_payout."currency", 'status', v_payout."status", 'arrivalDate', v_payout."arrival_date", 'failureCode', v_payout."failure_code", 'failureReason', v_payout."failure_reason", 'createdAt', v_payout."created_at", 'updatedAt', v_payout."updated_at");
    end if;
  else
    select * into v_row from "app_private"."payments" x
      where x."provider" = apply_payment_event.provider and x."reference" = apply_payment_event.event ->> 'paymentId'
        and (v_account_ref is null or exists (select 1 from "app_private"."payment_accounts" a where a."id" = x."account_id" and a."reference" = v_account_ref));
    if not found and coalesce(apply_payment_event.event ->> 'reference', '') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      select * into v_row from "app_private"."payments" x
        where x."id" = (apply_payment_event.event ->> 'reference')::uuid and x."provider" = apply_payment_event.provider
          and (x."reference" is null or x."reference" = apply_payment_event.event ->> 'paymentId')
          and (v_account_ref is null or exists (select 1 from "app_private"."payment_accounts" a where a."id" = x."account_id" and a."reference" = v_account_ref));
    end if;
    if v_row."id" is null then
      v_outcome := 'ignored';
    elsif v_type in ('payment.requires_action', 'payment.processing', 'payment.authorized', 'payment.succeeded', 'payment.failed', 'payment.canceled') then
      v_result := "app_private"."payment_apply"(v_row."id", apply_payment_event.event ->> 'paymentId', substr(v_type, 9),
        case when v_type = 'payment.succeeded' then v_amount end, null,
        apply_payment_event.event ->> 'failureCode', apply_payment_event.event ->> 'failureReason');
    elsif v_type in ('refund.pending', 'refund.succeeded', 'refund.failed', 'refund.canceled') and coalesce(apply_payment_event.event ->> 'refundId', '') <> '' then
      v_refund := null;
      select * into v_refund from "app_private"."payment_refunds" x
        where x."payment_id" = v_row."id" and x."reference" = apply_payment_event.event ->> 'refundId' for update;
      if v_refund."id" is null then
        -- Reconcile webhook-before-response races: bind an open pending refund
        -- row that has not stored its provider reference yet.
        select * into v_refund from "app_private"."payment_refunds" x
          where x."payment_id" = v_row."id" and x."reference" is null
            and x."status" = 'pending' and (v_amount is null or x."amount" = v_amount)
          order by x."created_at", x."id" limit 1 for update;
      end if;
      if v_refund."id" is null then
        -- A refund made at the provider, such as from its dashboard.
        if coalesce(v_amount, 0) <= 0 then
          v_outcome := 'ignored';
        else
          insert into "app_private"."payment_refunds" ("tenant_id", "payment_id", "reference", "idempotency_key", "amount", "currency")
          values (v_row."tenant_id", v_row."id", apply_payment_event.event ->> 'refundId',
            left(apply_payment_event.provider || ':' || (apply_payment_event.event ->> 'refundId'), 255), v_amount, v_row."currency")
          returning * into v_refund;
          null;
        end if;
      end if;
      if v_outcome = 'applied' then
        v_result := "app_private"."payment_refund_apply"(v_refund."id", apply_payment_event.event ->> 'refundId', substr(v_type, 8));
      end if;
    elsif v_type in ('dispute.created', 'dispute.updated', 'dispute.closed') and coalesce(apply_payment_event.event -> 'dispute' ->> 'id', '') <> '' then
      select * into v_old_dispute from "app_private"."payment_disputes" x
        where x."payment_id" = v_row."id" and x."reference" = apply_payment_event.event -> 'dispute' ->> 'id' for update;
      insert into "app_private"."payment_disputes" as x ("tenant_id", "payment_id", "reference", "amount", "currency", "status", "reason", "evidence_due_at", "closed_at")
      values (v_row."tenant_id", v_row."id", apply_payment_event.event -> 'dispute' ->> 'id',
        coalesce(v_amount, v_row."captured"), v_row."currency",
        case when apply_payment_event.event -> 'dispute' ->> 'status' in ('needs_response', 'under_review', 'won', 'lost')
          then apply_payment_event.event -> 'dispute' ->> 'status' else 'needs_response' end,
        left(apply_payment_event.event -> 'dispute' ->> 'reason', 100),
        (apply_payment_event.event -> 'dispute' ->> 'evidenceDueAt')::timestamptz,
        case when apply_payment_event.event -> 'dispute' ->> 'status' in ('won', 'lost') then now() end)
      on conflict ("payment_id", "reference") do update set
        "status" = case when x."status" in ('won', 'lost') then x."status" else excluded."status" end,
        "amount" = excluded."amount",
        "reason" = coalesce(excluded."reason", x."reason"),
        "evidence_due_at" = coalesce(excluded."evidence_due_at", x."evidence_due_at"),
        "closed_at" = coalesce(x."closed_at", excluded."closed_at"),
        "updated_at" = now()
      returning * into v_dispute;
      if v_old_dispute."id" is null then
        null;
      end if;
      if v_dispute."status" in ('won', 'lost') and v_old_dispute."status" is distinct from v_dispute."status" then
        null;
      elsif v_old_dispute."id" is not null and v_old_dispute."status" is distinct from v_dispute."status" then
        null;
      end if;
      v_result := jsonb_build_object('id', v_dispute."id", 'organizationId', v_dispute."tenant_id", 'paymentId', v_dispute."payment_id",
      'reference', v_dispute."reference", 'amount', v_dispute."amount"::text, 'currency', v_dispute."currency",
      'status', v_dispute."status", 'reason', v_dispute."reason", 'evidenceDueAt', v_dispute."evidence_due_at",
      'closedAt', v_dispute."closed_at", 'createdAt', v_dispute."created_at", 'updatedAt', v_dispute."updated_at");
    else
      v_outcome := 'ignored';
    end if;
  end if;
  update "app_private"."payment_provider_events" x set "outcome" = v_outcome, "payment_id" = v_row."id"
  where x."provider" = apply_payment_event.provider and x."event_id" = v_id;
  return jsonb_build_object('outcome', v_outcome, 'eventId', v_id, 'type', v_type, 'paymentId', v_row."id", 'result', v_result);
end;
$$;
revoke execute on function "app_private"."apply_payment_event"(text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."apply_payment_event"(text, jsonb) to service_role;

-- Saves a SEPA mandate for a payer (a registered subject). mandate:
-- { reference (default MND- and 16 characters), scheme (sepa_core, the
-- default, or sepa_b2b), signedOn (default today), debtorName, debtorIban,
-- debtorBic, oneOff, provider, activated (default false: the mandate waits for
-- its first online payment, see link_payment_mandate), retryAfterDays (3),
-- retryMaxAttempts (3) }. The reference is unique per tenant; saving the same
-- reference again for the same payer and account returns the mandate saved first.
-- @bsb-human-only
create or replace function "app_private"."create_payment_mandate"(tenant uuid, payer_type text, payer_id text, mandate jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_mandate jsonb := coalesce(create_payment_mandate.mandate, '{}'::jsonb);
  v_row "app_private"."payment_mandates"%rowtype;
  v_reference text := coalesce(nullif(trim(v_mandate ->> 'reference'), ''), 'MND-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16)));
  v_iban text := upper(regexp_replace(coalesce(v_mandate ->> 'debtorIban', ''), '\s', '', 'g'));
  v_bic text := nullif(upper(trim(v_mandate ->> 'debtorBic')), '');
  v_signed date;
  v_after integer;
  v_max integer;
  v_active boolean := coalesce((v_mandate ->> 'activated')::boolean, false);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_payment_mandate.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if create_payment_mandate.payer_type is null or create_payment_mandate.payer_id is null
    or not false then
    raise exception 'the payer is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  begin
    v_signed := coalesce((v_mandate ->> 'signedOn')::date, current_date);
    v_after := coalesce((v_mandate ->> 'retryAfterDays')::integer, 3);
    v_max := coalesce((v_mandate ->> 'retryMaxAttempts')::integer, 3);
  exception
    when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
      raise exception 'signedOn is a date and the retry numbers are whole numbers' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end;
  if v_signed > current_date then
    raise exception 'a mandate is signed on or before today' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  if v_after < 1 or v_after > 60 or v_max < 0 or v_max > 10 then
    raise exception 'retryAfterDays is 1 to 60 and retryMaxAttempts 0 to 10' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  if coalesce(v_mandate ->> 'scheme', 'sepa_core') not in ('sepa_core', 'sepa_b2b')
    or v_iban !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$' or coalesce(trim(v_mandate ->> 'debtorName'), '') = ''
    or length(trim(v_mandate ->> 'debtorName')) > 70
    or (v_bic is not null and v_bic !~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$')
    or length(v_reference) > 35 or v_reference !~ '^[A-Za-z0-9/?:().,''+-]+$' or v_reference ~ '^/|/$|//' then
    raise exception 'a mandate has a scheme, a reference of at most 35 SEPA characters, the debtor''s name and a valid IBAN' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  begin
    insert into "app_private"."payment_mandates" ("tenant_id", "payer_type", "payer_id", "provider", "reference", "scheme",
      "signed_on", "debtor_name", "debtor_iban", "debtor_bic", "one_off", "status", "activated_at",
      "retry_after_days", "retry_max_attempts", "created_by")
    values (create_payment_mandate.tenant, create_payment_mandate.payer_type, create_payment_mandate.payer_id,
      nullif(trim(v_mandate ->> 'provider'), ''), v_reference, coalesce(v_mandate ->> 'scheme', 'sepa_core'),
      v_signed, trim(v_mandate ->> 'debtorName'), v_iban, v_bic, coalesce((v_mandate ->> 'oneOff')::boolean, false),
      case when v_active then 'active' else 'pending' end, case when v_active then now() end,
      v_after, v_max, auth.uid())
    returning * into v_row;
  exception
    when unique_violation then
      -- The same reference for the same payer and account is the same mandate.
      select * into v_row from "app_private"."payment_mandates" y
        where y."tenant_id" = create_payment_mandate.tenant and y."reference" = v_reference
          and y."payer_type" = create_payment_mandate.payer_type and y."payer_id" = create_payment_mandate.payer_id
          and y."debtor_iban" = v_iban;
      if found then
        return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
      end if;
      raise exception 'this mandate reference is already used' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_TAKEN';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."create_payment_mandate"(uuid, text, text, jsonb) from public, anon;
grant execute on function "app_private"."create_payment_mandate"(uuid, text, text, jsonb) to authenticated, service_role;

-- Names the online payment that captures a pending mandate. The mandate turns
-- active when that payment succeeds, or at once when it already has.
create or replace function "app_private"."link_payment_mandate"(mandate_id uuid, payment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."payment_mandates"%rowtype;
  v_payment "app_private"."payments"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."payment_mandates" x where x."id" = link_payment_mandate.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  select * into v_payment from "app_private"."payments" y where y."id" = link_payment_mandate.payment_id and y."tenant_id" = v_row."tenant_id";
  if not found then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'pending' then
    raise exception 'only a pending mandate waits for its first payment' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_PENDING';
  end if;
  if v_payment."status" in ('failed', 'cancelled') then
    raise exception 'the payment failed or was cancelled' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_PAYMENT_ENDED';
  end if;
  update "app_private"."payment_mandates" x set "capture_id" = v_payment."id",
    "provider" = coalesce(x."provider", v_payment."provider"),
    "status" = case when v_payment."status" = 'succeeded' then 'active' else x."status" end,
    "activated_at" = case when v_payment."status" = 'succeeded' then now() else x."activated_at" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'active' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."link_payment_mandate"(uuid, uuid) from public, anon;
grant execute on function "app_private"."link_payment_mandate"(uuid, uuid) to authenticated, service_role;

create or replace function "app_private"."get_payment_mandate"(mandate_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "app_private"."payment_mandates"%rowtype;
begin
  select * into v_row from "app_private"."payment_mandates" x where x."id" = get_payment_mandate.mandate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.read'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."get_payment_mandate"(uuid) from public, anon;
grant execute on function "app_private"."get_payment_mandate"(uuid) to authenticated, service_role;

-- A tenant's mandates, newest first. filters is { payerType, payerId, status,
-- retryDueOn (a date: the mandates whose retry is due on or before it),
-- requestDue (true: those that wait for a payment request), limit }.
create or replace function "app_private"."list_payment_mandates"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_payment_mandates.filters, '{}'::jsonb);
  v_due date;
  v_limit integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_mandates.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  begin
    v_due := (v_filters ->> 'retryDueOn')::date;
    v_limit := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  exception
    when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
      raise exception 'retryDueOn is a date and limit a whole number' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s."id", 'organizationId', s."tenant_id", 'payerType', s."payer_type",
      'payerId', s."payer_id", 'provider', s."provider", 'reference', s."reference",
      'scheme', s."scheme", 'signedOn', s."signed_on", 'debtorName', s."debtor_name",
      'debtorIban', s."debtor_iban", 'debtorBic', s."debtor_bic", 'oneOff', s."one_off",
      'status', s."status",
      'sequence', case when s."one_off" then 'OOFF' when s."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', s."collections", 'lastCollectedOn', s."last_collected_on", 'final', s."final",
      'firstPaymentId', s."capture_id", 'activatedAt', s."activated_at",
      'revokedOn', s."revoked_on", 'revokedReason', s."revoked_reason",
      'retryAfterDays', s."retry_after_days", 'retryMaxAttempts', s."retry_max_attempts",
      'retryAttempts', s."retry_attempts", 'reversedOn', s."reversed_on",
      'nextRetryOn', s."next_retry_on", 'requestDue', s."request_due",
      'createdBy', s."created_by", 'createdAt', s."created_at", 'updatedAt', s."updated_at") order by s."created_at" desc, s."id")
    from (select * from "app_private"."payment_mandates" x
      where x."tenant_id" = list_payment_mandates.tenant
        and (v_filters ->> 'payerType' is null or x."payer_type" = v_filters ->> 'payerType')
        and (v_filters ->> 'payerId' is null or x."payer_id" = v_filters ->> 'payerId')
        and (v_filters ->> 'status' is null or x."status" = v_filters ->> 'status')
        and (v_due is null or (x."next_retry_on" is not null and x."next_retry_on" <= v_due))
        and (coalesce((v_filters ->> 'requestDue')::boolean, false) = false or x."request_due")
      order by x."created_at" desc, x."id"
      limit v_limit) s), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_payment_mandates"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_payment_mandates"(uuid, jsonb) to authenticated, service_role;

-- Revokes a mandate from a day on (default today): no collection on or after
-- it, and no retry. A revoked or completed mandate is a conflict.
create or replace function "app_private"."revoke_payment_mandate"(mandate_id uuid, revoked_on date default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."payment_mandates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."payment_mandates" x where x."id" = revoke_payment_mandate.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."status" in ('revoked', 'completed') then
    raise exception 'the mandate is already revoked or completed' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_ENDED';
  end if;
  update "app_private"."payment_mandates" x set "status" = 'revoked', "revoked_on" = coalesce(revoke_payment_mandate.revoked_on, current_date),
    "revoked_reason" = left(nullif(trim(revoke_payment_mandate.reason), ''), 1000),
    "next_retry_on" = null, "request_due" = false, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."revoke_payment_mandate"(uuid, date, text) from public, anon;
grant execute on function "app_private"."revoke_payment_mandate"(uuid, date, text) to authenticated, service_role;

-- Counts a collection under an active mandate, as directDebitBatch does once
-- the bank accepts the file: the next sequence is RCUR, or the mandate
-- completes on a one-off or a final collection. A collection made while a
-- retry waits is that retry; any other collection starts the retry count over.
create or replace function "app_private"."record_payment_mandate_collection"(mandate_id uuid, collected_on date default null, final boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."payment_mandates"%rowtype;
  v_on date := coalesce(record_payment_mandate_collection.collected_on, current_date);
  v_retry boolean;
  v_end boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."payment_mandates" x where x."id" = record_payment_mandate_collection.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' or (v_row."revoked_on" is not null and v_row."revoked_on" <= v_on) then
    raise exception 'only an active mandate can be collected' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_ACTIVE';
  end if;
  v_retry := v_row."next_retry_on" is not null or v_row."request_due";
  v_end := v_row."one_off" or coalesce(record_payment_mandate_collection.final, false);
  update "app_private"."payment_mandates" x set "collections" = x."collections" + 1, "last_collected_on" = v_on,
    "final" = v_end and not x."one_off", "status" = case when v_end then 'completed' else x."status" end,
    "retry_attempts" = case when v_retry then x."retry_attempts" else 0 end,
    "next_retry_on" = null, "request_due" = false, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."record_payment_mandate_collection"(uuid, date, boolean) from public, anon;
grant execute on function "app_private"."record_payment_mandate_collection"(uuid, date, boolean) to authenticated, service_role;

-- A collection came back (a storno). While retryable is true, the mandate is
-- active and fewer than retry_max_attempts retries were made, the next try is
-- retry_after_days after reversed_on (next_retry_on). Past that, or for a
-- reason a retry can't fix (retryable false: no mandate, closed account),
-- request_due is set: the payer is asked to pay online instead.
create or replace function "app_private"."reverse_payment_mandate_collection"(mandate_id uuid, reversed_on date default null, retryable boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."payment_mandates"%rowtype;
  v_on date := coalesce(reverse_payment_mandate_collection.reversed_on, current_date);
  v_retry boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."payment_mandates" x where x."id" = reverse_payment_mandate_collection.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."collections" = 0 then
    raise exception 'nothing was collected under this mandate' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_COLLECTED';
  end if;
  v_retry := coalesce(reverse_payment_mandate_collection.retryable, true) and v_row."status" = 'active'
    and v_row."retry_attempts" < v_row."retry_max_attempts";
  update "app_private"."payment_mandates" x set "reversed_on" = v_on,
    "retry_attempts" = case when v_retry then x."retry_attempts" + 1 else x."retry_attempts" end,
    "next_retry_on" = case when v_retry then v_on + x."retry_after_days" end,
    "request_due" = not v_retry, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."reverse_payment_mandate_collection"(uuid, date, boolean) from public, anon;
grant execute on function "app_private"."reverse_payment_mandate_collection"(uuid, date, boolean) to authenticated, service_role;

-- The payment status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "app_private"."guard_payment_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'processing>requires_action' then 'require_action'
        when 'authorized>requires_action' then 'require_action'
        when 'failed>requires_action' then 'require_action'
        when 'requires_action>processing' then 'process'
        when 'authorized>processing' then 'process'
        when 'failed>processing' then 'process'
        when 'requires_action>authorized' then 'authorize'
        when 'processing>authorized' then 'authorize'
        when 'failed>authorized' then 'authorize'
        when 'requires_action>succeeded' then 'succeed'
        when 'processing>succeeded' then 'succeed'
        when 'authorized>succeeded' then 'succeed'
        when 'failed>succeeded' then 'succeed'
        when 'requires_action>failed' then 'fail'
        when 'processing>failed' then 'fail'
        when 'authorized>failed' then 'fail'
        when 'requires_action>cancelled' then 'cancel'
        when 'processing>cancelled' then 'cancel'
        when 'authorized>cancelled' then 'cancel'
        when 'failed>cancelled' then 'cancel'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "app_private"."guard_payment_status"() from public, anon, authenticated;
create trigger "bsb_payment_status_guard" after update on "app_private"."payments"
for each row when (old."status" is distinct from new."status")
execute function "app_private"."guard_payment_status"();

-- The payment_refund status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "app_private"."guard_payment_refund_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'pending>succeeded' then 'succeed'
        when 'pending>failed' then 'fail'
        when 'pending>cancelled' then 'cancel'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment refund can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "app_private"."guard_payment_refund_status"() from public, anon, authenticated;
create trigger "bsb_payment_refund_status_guard" after update on "app_private"."payment_refunds"
for each row when (old."status" is distinct from new."status")
execute function "app_private"."guard_payment_refund_status"();

-- The payment_dispute status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "app_private"."guard_payment_dispute_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'needs_response>under_review' then 'review'
        when 'under_review>needs_response' then 'ask'
        when 'needs_response>won' then 'win'
        when 'under_review>won' then 'win'
        when 'needs_response>lost' then 'lose'
        when 'under_review>lost' then 'lose'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment dispute can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "app_private"."guard_payment_dispute_status"() from public, anon, authenticated;
create trigger "bsb_payment_dispute_status_guard" after update on "app_private"."payment_disputes"
for each row when (old."status" is distinct from new."status")
execute function "app_private"."guard_payment_dispute_status"();

-- The payment_mandate status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "app_private"."guard_payment_mandate_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'pending>active' then 'activate'
        when 'pending>revoked' then 'revoke'
        when 'active>revoked' then 'revoke'
        when 'active>completed' then 'complete'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment mandate can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('revoke') then coalesce(better_supabase.can('tenant', new."tenant_id", 'payments.write'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "app_private"."guard_payment_mandate_status"() from public, anon, authenticated;
create trigger "bsb_payment_mandate_status_guard" after update on "app_private"."payment_mandates"
for each row when (old."status" is distinct from new."status")
execute function "app_private"."guard_payment_mandate_status"();

-- The payment_payout status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "app_private"."guard_payment_payout_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'pending>in_transit' then 'transit'
        when 'pending>paid' then 'pay'
        when 'in_transit>paid' then 'pay'
        when 'pending>failed' then 'fail'
        when 'in_transit>failed' then 'fail'
        when 'pending>cancelled' then 'cancel'
        when 'in_transit>cancelled' then 'cancel'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment payout can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "app_private"."guard_payment_payout_status"() from public, anon, authenticated;
create trigger "bsb_payment_payout_status_guard" after update on "app_private"."payment_payouts"
for each row when (old."status" is distinct from new."status")
execute function "app_private"."guard_payment_payout_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."payment_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."payment_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."payment_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."payment_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."payments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."payments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."payments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."payments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."payment_refunds" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."payment_refunds" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."payment_refunds" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."payment_refunds" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."payment_disputes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."payment_disputes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."payment_disputes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."payment_disputes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."payment_payouts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."payment_payouts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."payment_payouts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."payment_payouts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."payment_methods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."payment_methods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."payment_methods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."payment_methods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."payment_mandates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."payment_mandates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."payment_mandates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."payment_mandates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."payment_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."payments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."payment_refunds"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."payment_disputes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."payment_payouts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."payment_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."payment_mandates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_193_payments.sql
-- better-supabase module: payments
-- @bsb-block-data payments
-- @bsb-hash sha256:c0d648cddf98b9fb8583b47f4b3623eb0479d7d58bb7c2b9083c38089ce573d5
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('payments', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_193_payments.sql
-- better-supabase module: payments
-- @bsb-block payments@1 managed
-- @bsb-hash sha256:5644ef59faf84e2e341aaf283df72a2f2c4117179a7de70b7854ca56cbba21be
-- Provider payments over any payable record (an invoice, an order, a booking): each tenant's provider accounts such as Stripe Connect, payments with an idempotency key in bigint minor units mirroring the provider's status, refunds, disputes, saved methods and provider mandates as references only, SEPA mandates kept per payer with their sequence, revocation and a retry policy after a reversal, and provider webhooks applied once per event id. A payment that succeeds on an invoice or an order is recorded by that block.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Payments: provider payments over any payable record. A tenant's provider
-- accounts (Stripe Connect), payments bound to a record with an idempotency
-- key and a mirror of the provider's status, refunds, disputes, saved methods
-- and mandates as provider references, and provider webhooks applied once.
-- A payment that succeeds on an invoice or an order is recorded there.

-- A tenant's account with a payment provider, such as a Stripe Connect
-- account. reference is the provider's account id, never a key: a tenant's
-- own API key lives in the credentials block and credential_ref names it.
create table "better_supabase"."payment_accounts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "provider" text not null constraint bsb_payment_accounts_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "reference" text not null constraint bsb_payment_accounts_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "status" text not null default 'pending' constraint bsb_payment_accounts_status_check check ("status" in ('pending', 'active', 'restricted', 'disabled')),
  -- The provider's capabilities, such as { "card_payments": "active" }.
  "capabilities" jsonb not null default '{}'::jsonb,
  "is_default" boolean not null default false,
  "credential_ref" text,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("provider", "reference")
);
create index "payment_accounts_tenant_idx" on "better_supabase"."payment_accounts" ("tenant_id", "provider");
create unique index "payment_accounts_default_idx" on "better_supabase"."payment_accounts" ("tenant_id", "provider") where "is_default";
alter table "better_supabase"."payment_accounts" enable row level security;
revoke all on "better_supabase"."payment_accounts" from public, anon, authenticated;
grant select on "better_supabase"."payment_accounts" to authenticated;
grant all on "better_supabase"."payment_accounts" to service_role;
create policy bsb_payment_accounts_read on "better_supabase"."payment_accounts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A payment for a payable record (subject_type, subject_id): an invoice, an
-- order, a booking or any registered subject. A mirror of the provider's
-- payment: reference is its id, and status, captured and refunded follow its
-- webhooks. Money is minor units (ADR 0037). The client secret is never
-- stored.
create table "better_supabase"."payments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "account_id" uuid references "better_supabase"."payment_accounts" ("id") on delete restrict,
  "provider" text not null constraint bsb_payments_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "reference" text constraint bsb_payments_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 255),
  "idempotency_key" text not null constraint bsb_payments_idempotency_key_check check (length("idempotency_key") >= 1 and length("idempotency_key") <= 255),
  "amount" bigint not null constraint bsb_payments_amount_check check ("amount" > 0),
  "currency" char(3) not null constraint bsb_payments_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "captured" bigint not null default 0 constraint bsb_payments_captured_check check ("captured" >= 0),
  "refunded" bigint not null default 0 constraint bsb_payments_refunded_check check ("refunded" >= 0),
  "status" text not null default 'requires_action' constraint bsb_payments_status_check check ("status" in ('requires_action', 'processing', 'authorized', 'succeeded', 'failed', 'cancelled')),
  "capture_method" text not null default 'automatic' constraint bsb_payments_capture_method_check check ("capture_method" in ('automatic', 'manual')),
  "customer" text constraint bsb_payments_customer_check check ("customer" is null or length("customer") <= 255),
  "failure_code" text constraint bsb_payments_failure_code_check check ("failure_code" is null or length("failure_code") <= 100),
  "failure_reason" text constraint bsb_payments_failure_reason_check check ("failure_reason" is null or length("failure_reason") <= 100),
  "description" text constraint bsb_payments_description_check check ("description" is null or length("description") <= 1000),
  "metadata" jsonb not null default '{}'::jsonb,
  -- When the payable's own block recorded the payment (an invoice payment,
  -- an order's paid total).
  "settled_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "idempotency_key"),
  constraint bsb_payments_check check ("refunded" <= "captured")
);
create unique index "payments_reference_idx" on "better_supabase"."payments" ("provider", "reference") where "reference" is not null;
create index "payments_subject_idx" on "better_supabase"."payments" ("tenant_id", "subject_type", "subject_id");
create index "payments_tenant_idx" on "better_supabase"."payments" ("tenant_id", "status", "created_at" desc);
create index "payments_account_idx" on "better_supabase"."payments" ("account_id") where "account_id" is not null;
alter table "better_supabase"."payments" enable row level security;
revoke all on "better_supabase"."payments" from public, anon, authenticated;
grant select on "better_supabase"."payments" to authenticated;
grant all on "better_supabase"."payments" to service_role;
create policy bsb_payments_read on "better_supabase"."payments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A refund of a payment. reference is the provider's refund id.
create table "better_supabase"."payment_refunds" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "payment_id" uuid not null references "better_supabase"."payments" ("id") on delete cascade,
  "reference" text constraint bsb_payment_refunds_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 255),
  "idempotency_key" text not null constraint bsb_payment_refunds_idempotency_key_check check (length("idempotency_key") >= 1 and length("idempotency_key") <= 255),
  "amount" bigint not null constraint bsb_payment_refunds_amount_check check ("amount" > 0),
  "currency" char(3) not null constraint bsb_payment_refunds_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'pending' constraint bsb_payment_refunds_status_check check ("status" in ('pending', 'succeeded', 'failed', 'cancelled')),
  "reason" text constraint bsb_payment_refunds_reason_check check ("reason" is null or length("reason") <= 1000),
  "settled_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "idempotency_key")
);
create unique index "payment_refunds_reference_idx" on "better_supabase"."payment_refunds" ("payment_id", "reference") where "reference" is not null;
create index "payment_refunds_parent_idx" on "better_supabase"."payment_refunds" ("payment_id");
alter table "better_supabase"."payment_refunds" enable row level security;
revoke all on "better_supabase"."payment_refunds" from public, anon, authenticated;
grant select on "better_supabase"."payment_refunds" to authenticated;
grant all on "better_supabase"."payment_refunds" to service_role;
create policy bsb_payment_refunds_read on "better_supabase"."payment_refunds"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A dispute (chargeback) the payer opened with their bank. reference is the
-- provider's dispute id.
create table "better_supabase"."payment_disputes" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "payment_id" uuid not null references "better_supabase"."payments" ("id") on delete cascade,
  "reference" text not null constraint bsb_payment_disputes_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "amount" bigint not null constraint bsb_payment_disputes_amount_check check ("amount" >= 0),
  "currency" char(3) not null constraint bsb_payment_disputes_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'needs_response' constraint bsb_payment_disputes_status_check check ("status" in ('needs_response', 'under_review', 'won', 'lost')),
  "reason" text constraint bsb_payment_disputes_reason_check check ("reason" is null or length("reason") <= 100),
  "evidence_due_at" timestamptz,
  "closed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("payment_id", "reference")
);
create index "payment_disputes_tenant_idx" on "better_supabase"."payment_disputes" ("tenant_id", "status");
alter table "better_supabase"."payment_disputes" enable row level security;
revoke all on "better_supabase"."payment_disputes" from public, anon, authenticated;
grant select on "better_supabase"."payment_disputes" to authenticated;
grant all on "better_supabase"."payment_disputes" to service_role;
create policy bsb_payment_disputes_read on "better_supabase"."payment_disputes"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A payment method saved with the provider for a payer (a registered
-- subject): only the provider's reference and what a list shows (brand, last
-- four digits, expiry) and, for a debit, its mandate. Never card data.
create table "better_supabase"."payment_methods" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "payer_type" text not null,
  "payer_id" text not null,
  "provider" text not null constraint bsb_payment_methods_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "customer" text constraint bsb_payment_methods_customer_check check ("customer" is null or length("customer") <= 255),
  "reference" text not null constraint bsb_payment_methods_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "type" text not null constraint bsb_payment_methods_type_check check ("type" ~ '^[a-z][a-z0-9_]{0,39}$'),
  "brand" text constraint bsb_payment_methods_brand_check check ("brand" is null or length("brand") <= 40),
  "last4" text constraint bsb_payment_methods_last4_check check ("last4" is null or "last4" ~ '^[0-9A-Za-z]{4}$'),
  "expires" text constraint bsb_payment_methods_expires_check check ("expires" is null or "expires" ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  "mandate_reference" text constraint bsb_payment_methods_mandate_reference_check check ("mandate_reference" is null or length("mandate_reference") <= 255),
  "mandate_status" text constraint bsb_payment_methods_mandate_status_check check ("mandate_status" is null or "mandate_status" in ('pending', 'active', 'inactive')),
  "is_default" boolean not null default false,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("provider", "reference")
);
create index "payment_methods_payer_idx" on "better_supabase"."payment_methods" ("tenant_id", "payer_type", "payer_id");
create unique index "payment_methods_default_idx" on "better_supabase"."payment_methods" ("tenant_id", "payer_type", "payer_id") where "is_default";
alter table "better_supabase"."payment_methods" enable row level security;
revoke all on "better_supabase"."payment_methods" from public, anon, authenticated;
grant select on "better_supabase"."payment_methods" to authenticated;
grant all on "better_supabase"."payment_methods" to service_role;
create policy bsb_payment_methods_read on "better_supabase"."payment_methods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- Provider webhook events applied once: a redelivered event id changes
-- nothing. Only the service role reads it.
create table "better_supabase"."payment_provider_events" (
  "provider" text not null,
  "event_id" text not null constraint bsb_payment_provider_events_event_id_check check (length("event_id") >= 1 and length("event_id") <= 255),
  "type" text not null,
  "payment_id" uuid references "better_supabase"."payments" ("id") on delete cascade,
  "outcome" text not null constraint bsb_payment_provider_events_outcome_check check ("outcome" in ('applied', 'ignored')),
  "received_at" timestamptz not null default now(),
  primary key ("provider", "event_id")
);
create index "payment_provider_events_target_idx" on "better_supabase"."payment_provider_events" ("payment_id") where "payment_id" is not null;
alter table "better_supabase"."payment_provider_events" enable row level security;
revoke all on "better_supabase"."payment_provider_events" from public, anon, authenticated;
grant all on "better_supabase"."payment_provider_events" to service_role;

-- Provider payouts to a tenant's bank account (stored from payout.* webhooks;
-- bank-feed matching is handled separately by the outbound/banking layer).
create table "better_supabase"."payment_payouts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid references "better_supabase"."payment_accounts" ("id") on delete set null,
  "provider" text not null constraint bsb_payment_payouts_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "reference" text not null constraint bsb_payment_payouts_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "amount" bigint not null,
  "currency" char(3) not null constraint bsb_payment_payouts_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'pending' constraint bsb_payment_payouts_status_check check ("status" in ('pending', 'in_transit', 'paid', 'failed', 'cancelled')),
  "arrival_date" date,
  "failure_code" text constraint bsb_payment_payouts_failure_code_check check ("failure_code" is null or length("failure_code") <= 100),
  "failure_reason" text constraint bsb_payment_payouts_failure_reason_check check ("failure_reason" is null or length("failure_reason") <= 1000),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("provider", "reference")
);
create index "payment_payouts_tenant_idx" on "better_supabase"."payment_payouts" ("tenant_id", "status", "created_at" desc);
create index "payment_payouts_account_idx" on "better_supabase"."payment_payouts" ("account_id");
alter table "better_supabase"."payment_payouts" enable row level security;
revoke all on "better_supabase"."payment_payouts" from public, anon, authenticated;
grant select on "better_supabase"."payment_payouts" to authenticated;
grant all on "better_supabase"."payment_payouts" to service_role;
create policy bsb_payment_payouts_read on "better_supabase"."payment_payouts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A SEPA direct debit mandate the tenant keeps for a payer (a registered
-- subject): the unique mandate reference (MndtId), the day the debtor signed,
-- the debtor's account, how many collections were made under it, and its
-- revocation. capture_id is the small online payment that captured it:
-- the mandate is pending until that payment succeeds. The retry columns hold
-- the policy after a reversal (storno): retry_after_days days after it, at
-- most retry_max_attempts times, then request_due asks for a payment request.
create table "better_supabase"."payment_mandates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "payer_type" text not null,
  "payer_id" text not null,
  "provider" text constraint bsb_payment_mandates_provider_check check ("provider" is null or length("provider") >= 1 and length("provider") <= 40),
  "reference" text not null constraint bsb_payment_mandates_reference_check check (length("reference") >= 1 and length("reference") <= 35
    and "reference" ~ '^[A-Za-z0-9/?:().,''+-]+$' and "reference" !~ '^/|/$|//'),
  "scheme" text not null default 'sepa_core' constraint bsb_payment_mandates_scheme_check check ("scheme" in ('sepa_core', 'sepa_b2b')),
  "signed_on" date not null,
  "debtor_name" text not null constraint bsb_payment_mandates_debtor_name_check check (length("debtor_name") >= 1 and length("debtor_name") <= 70),
  "debtor_iban" text not null constraint bsb_payment_mandates_debtor_iban_check check ("debtor_iban" ~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'),
  "debtor_bic" text constraint bsb_payment_mandates_debtor_bic_check check ("debtor_bic" is null or "debtor_bic" ~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$'),
  "one_off" boolean not null default false,
  "status" text not null default 'pending' constraint bsb_payment_mandates_status_check check ("status" in ('pending', 'active', 'revoked', 'completed')),
  "collections" integer not null default 0 constraint bsb_payment_mandates_collections_check check ("collections" >= 0),
  "last_collected_on" date,
  "final" boolean not null default false,
  "capture_id" uuid references "better_supabase"."payments" ("id") on delete set null,
  "activated_at" timestamptz,
  "revoked_on" date,
  "revoked_reason" text constraint bsb_payment_mandates_revoked_reason_check check ("revoked_reason" is null or length("revoked_reason") <= 1000),
  "retry_after_days" integer not null default 3 constraint bsb_payment_mandates_retry_after_days_check check ("retry_after_days" >= 1 and "retry_after_days" <= 60),
  "retry_max_attempts" integer not null default 3 constraint bsb_payment_mandates_retry_max_attempts_check check ("retry_max_attempts" >= 0 and "retry_max_attempts" <= 10),
  "retry_attempts" integer not null default 0 constraint bsb_payment_mandates_retry_attempts_check check ("retry_attempts" >= 0),
  "reversed_on" date,
  "next_retry_on" date,
  "request_due" boolean not null default false,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "reference")
);
create index "payment_mandates_payer_idx" on "better_supabase"."payment_mandates" ("tenant_id", "payer_type", "payer_id");
create index "payment_mandates_retry_idx" on "better_supabase"."payment_mandates" ("tenant_id", "next_retry_on") where "next_retry_on" is not null;
create index "payment_mandates_capture_idx" on "better_supabase"."payment_mandates" ("capture_id") where "capture_id" is not null;
alter table "better_supabase"."payment_mandates" enable row level security;
revoke all on "better_supabase"."payment_mandates" from public, anon, authenticated;
grant select on "better_supabase"."payment_mandates" to authenticated;
grant all on "better_supabase"."payment_mandates" to service_role;
create policy bsb_payment_mandates_read on "better_supabase"."payment_mandates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- Connects or updates a tenant's provider account, such as a Stripe Connect
-- account: reference is the provider's account id, credential_ref names a
-- key in the credentials block for a tenant that brings its own. The first
-- account of a provider, or one with is_default, is the one payments use.
create or replace function "better_supabase"."save_payment_account"(tenant uuid, provider text, reference text, status text default 'pending',
  capabilities jsonb default null, is_default boolean default null, credential_ref text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_accounts"%rowtype;
  v_old "better_supabase"."payment_accounts"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_payment_account.tenant, 'payments.manage'), false)) then
    raise exception 'not allowed to manage payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if coalesce(trim(save_payment_account.provider), '') = '' or coalesce(trim(save_payment_account.reference), '') = '' then
    raise exception 'an account has a provider and the provider''s account id' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  if coalesce(save_payment_account.status, 'pending') not in ('pending', 'active', 'restricted', 'disabled') then
    raise exception 'status is pending, active, restricted or disabled' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  if save_payment_account.capabilities is not null and jsonb_typeof(save_payment_account.capabilities) <> 'object' then
    raise exception 'capabilities is an object' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  select * into v_old from "better_supabase"."payment_accounts" x
    where x."provider" = save_payment_account.provider and x."reference" = save_payment_account.reference
    for update;
  if found and v_old."tenant_id" is distinct from save_payment_account.tenant then
    raise exception 'this provider account belongs to another organization' using errcode = 'PT409', hint = 'PAYMENT_ACCOUNT_TAKEN';
  end if;
  v_default := coalesce(save_payment_account.is_default, v_old."is_default", not exists (
    select 1 from "better_supabase"."payment_accounts" y where y."tenant_id" = save_payment_account.tenant and y."provider" = save_payment_account.provider and y."is_default"));
  if v_default then
    update "better_supabase"."payment_accounts" x set "is_default" = false, "updated_at" = now()
      where x."tenant_id" = save_payment_account.tenant and x."provider" = save_payment_account.provider
        and x."is_default" and x."reference" <> save_payment_account.reference;
  end if;
  insert into "better_supabase"."payment_accounts" as x ("tenant_id", "provider", "reference", "status", "capabilities", "is_default", "credential_ref")
  values (save_payment_account.tenant, save_payment_account.provider, save_payment_account.reference, coalesce(save_payment_account.status, 'pending'),
    coalesce(save_payment_account.capabilities, '{}'::jsonb), v_default, nullif(trim(save_payment_account.credential_ref), ''))
  on conflict ("provider", "reference") do update set
    "status" = excluded."status",
    "capabilities" = coalesce(save_payment_account.capabilities, x."capabilities"),
    "is_default" = excluded."is_default",
    "credential_ref" = coalesce(excluded."credential_ref", x."credential_ref"),
    "updated_at" = now()
  returning * into v_row;
  if v_old."id" is null then
    null;
  elsif v_old."status" is distinct from v_row."status" or v_old."capabilities" is distinct from v_row."capabilities"
    or v_old."is_default" is distinct from v_row."is_default" or v_old."credential_ref" is distinct from v_row."credential_ref" then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'provider', v_row."provider",
      'reference', v_row."reference", 'status', v_row."status", 'capabilities', v_row."capabilities",
      'isDefault', v_row."is_default", 'credentialRef', v_row."credential_ref",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."save_payment_account"(uuid, text, text, text, jsonb, boolean, text) from public, anon;
grant execute on function "better_supabase"."save_payment_account"(uuid, text, text, text, jsonb, boolean, text) to authenticated, service_role;

-- The tenant's provider accounts, the default ones first.
create or replace function "better_supabase"."list_payment_accounts"(tenant uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_accounts.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'provider', x."provider",
      'reference', x."reference", 'status', x."status", 'capabilities', x."capabilities",
      'isDefault', x."is_default", 'credentialRef', x."credential_ref",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."is_default" desc, x."created_at")
    from "better_supabase"."payment_accounts" x where x."tenant_id" = list_payment_accounts.tenant), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_accounts"(uuid) from public, anon;
grant execute on function "better_supabase"."list_payment_accounts"(uuid) to authenticated, service_role;

-- Opens a payment of amount (minor units) in currency for the payable record
-- subject_type/subject_id. The same idempotency_key returns the payment it
-- opened first, and refuses one for another record or amount. The account is
-- account_id, else the tenant's default account of the provider, else none
-- (the platform's own account). The TypeScript client then creates the
-- provider's payment and calls sync_payment.

create or replace function "better_supabase"."open_payment"(tenant uuid, subject_type text, subject_id text, amount bigint, currency text,
  idempotency_key text, provider text, account_id uuid default null, capture_method text default 'automatic',
  customer text default null, description text default null, metadata jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payments"%rowtype;
  v_account uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_payment.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if open_payment.amount is null or open_payment.amount <= 0 then
    raise exception 'an amount is more than zero minor units' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if open_payment.currency is null or open_payment.currency !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if coalesce(trim(open_payment.idempotency_key), '') = '' or length(open_payment.idempotency_key) > 255 then
    raise exception 'a payment has an idempotency key of 1 to 255 characters' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if coalesce(trim(open_payment.provider), '') = '' then
    raise exception 'a payment names its provider' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if coalesce(open_payment.capture_method, 'automatic') not in ('automatic', 'manual') then
    raise exception 'capture_method is automatic or manual' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if open_payment.metadata is not null and jsonb_typeof(open_payment.metadata) <> 'object' then
    raise exception 'metadata is an object' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select * into v_row from "better_supabase"."payments" x
    where x."tenant_id" = open_payment.tenant and x."idempotency_key" = open_payment.idempotency_key;
  if found then
    if v_row."subject_type" is distinct from open_payment.subject_type or v_row."subject_id" is distinct from open_payment.subject_id
      or v_row."amount" is distinct from open_payment.amount or v_row."currency" is distinct from open_payment.currency
      or v_row."provider" is distinct from open_payment.provider then
      raise exception 'this idempotency key opened a payment for another record or amount' using errcode = 'PT409', hint = 'PAYMENT_IDEMPOTENCY_CONFLICT';
    end if;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  if open_payment.subject_type is null or open_payment.subject_id is null
    or not false then
    raise exception 'the payable record is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  if open_payment.account_id is not null then
    select x."id" into v_account from "better_supabase"."payment_accounts" x
      where x."id" = open_payment.account_id and x."tenant_id" = open_payment.tenant
        and x."provider" = open_payment.provider and x."status" <> 'disabled';
    if v_account is null then
      raise exception 'the account is unknown, disabled or of another provider' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
    end if;
  else
    select x."id" into v_account from "better_supabase"."payment_accounts" x
      where x."tenant_id" = open_payment.tenant and x."provider" = open_payment.provider
        and x."is_default" and x."status" <> 'disabled';
  end if;
  insert into "better_supabase"."payments" ("tenant_id", "subject_type", "subject_id", "account_id", "provider", "idempotency_key",
    "amount", "currency", "capture_method", "customer", "description", "metadata", "created_by")
  values (open_payment.tenant, open_payment.subject_type, open_payment.subject_id, v_account, open_payment.provider, open_payment.idempotency_key,
    open_payment.amount, open_payment.currency, coalesce(open_payment.capture_method, 'automatic'), nullif(trim(open_payment.customer), ''),
    nullif(trim(open_payment.description), ''), coalesce(open_payment.metadata, '{}'::jsonb), auth.uid())
  returning * into v_row;
  
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."open_payment"(uuid, text, text, bigint, text, text, text, uuid, text, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."open_payment"(uuid, text, text, bigint, text, text, text, uuid, text, text, text, jsonb) to authenticated, service_role;

-- Mirrors what the provider reports for payment_id: its reference (set once),
-- status, captured and refunded amounts and why it failed. A succeeded or
-- cancelled payment keeps its status against a late event, and amounts only
-- grow. A succeeded payment on an invoice or an order is recorded there, once,
-- when the service role applies it. Internal: sync_payment and
-- apply_payment_event call it.
create or replace function "better_supabase"."payment_apply"(payment_id uuid, reference text, status text, captured bigint,
  refunded bigint, failure_code text, failure_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payments"%rowtype;
  v_old "better_supabase"."payments"%rowtype;
  v_status text := case payment_apply.status when 'canceled' then 'cancelled' else payment_apply.status end;
  v_captured bigint;
  v_refunded bigint;
  v_settle boolean;
  v_mandate "better_supabase"."payment_mandates"%rowtype;
begin
  select * into v_old from "better_supabase"."payments" x where x."id" = payment_apply.payment_id for update;
  if not found then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if v_status is not null and v_status not in ('requires_action', 'processing', 'authorized', 'succeeded', 'failed', 'cancelled') then
    raise exception 'unknown payment status' using errcode = '22023', hint = 'PAYMENT_STATUS_INVALID';
  end if;
  if payment_apply.reference is not null and v_old."reference" is not null and v_old."reference" <> payment_apply.reference then
    raise exception 'the payment already has another provider reference' using errcode = 'PT409', hint = 'PAYMENT_REFERENCE_CONFLICT';
  end if;
  if coalesce(payment_apply.captured, 0) < 0 or coalesce(payment_apply.refunded, 0) < 0 or payment_apply.captured > v_old."amount" then
    raise exception 'captured is zero up to the amount, and refunded zero or more' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if v_old."status" in ('succeeded', 'cancelled') or v_status is null then
    v_status := v_old."status";
  end if;
  -- Amounts only grow. A succeeded payment without a captured amount
  -- captured all of it.
  v_captured := greatest(v_old."captured", coalesce(payment_apply.captured,
    case when v_status = 'succeeded' then v_old."amount" else 0 end));
  v_refunded := least(v_captured, greatest(v_old."refunded", coalesce(payment_apply.refunded, 0)));
  update "better_supabase"."payments" x set
    "reference" = coalesce(x."reference", nullif(trim(payment_apply.reference), '')),
    "status" = v_status,
    "captured" = v_captured,
    "refunded" = v_refunded,
    "failure_code" = case when v_status = 'failed' then left(payment_apply.failure_code, 100) when v_status = 'succeeded' then null else x."failure_code" end,
    "failure_reason" = case when v_status = 'failed' then left(payment_apply.failure_reason, 100) when v_status = 'succeeded' then null else x."failure_reason" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  if v_row."status" is distinct from v_old."status" then
    case v_row."status"
      when 'authorized' then
        null;
      when 'succeeded' then
        null;
      when 'failed' then
        null;
      when 'cancelled' then
        null;
      else
        null;
    end case;
  end if;
  if v_row."status" = 'succeeded' and v_old."status" is distinct from 'succeeded' then
    select * into v_mandate from "better_supabase"."payment_mandates" m
      where m."capture_id" = v_row."id" and m."status" = 'pending' for update;
    if found then
      update "better_supabase"."payment_mandates" m set "status" = 'active', "activated_at" = now(), "updated_at" = now()
        where m."id" = v_mandate."id"
        returning * into v_mandate;
      null;
    end if;
  end if;
  if v_row."status" = 'succeeded' and v_row."settled_at" is null and v_row."captured" > 0 and coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_settle := false;
    if v_settle then
      update "better_supabase"."payments" x set "settled_at" = now() where x."id" = v_row."id" returning * into v_row;
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('changed', v_row."status" is distinct from v_old."status");
end;
$$;
revoke execute on function "better_supabase"."payment_apply"(uuid, text, text, bigint, bigint, text, text) from public, anon, authenticated;

-- What the provider answered for a payment the caller opened: its reference,
-- status and amounts. Takes payments.write.
create or replace function "better_supabase"."sync_payment"(payment_id uuid, reference text, status text, captured bigint default null,
  refunded bigint default null, failure_code text default null, failure_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."payments" x where x."id" = sync_payment.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'payments.write'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return "better_supabase"."payment_apply"(sync_payment.payment_id, sync_payment.reference, sync_payment.status, sync_payment.captured,
    sync_payment.refunded, sync_payment.failure_code, sync_payment.failure_reason);
end;
$$;
revoke execute on function "better_supabase"."sync_payment"(uuid, text, text, bigint, bigint, text, text) from public, anon;
grant execute on function "better_supabase"."sync_payment"(uuid, text, text, bigint, bigint, text, text) to authenticated, service_role;

create or replace function "better_supabase"."get_payment"(payment_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."payments"%rowtype;
begin
  select * into v_row from "better_supabase"."payments" x where x."id" = get_payment.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.read'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_payment"(uuid) from public, anon;
grant execute on function "better_supabase"."get_payment"(uuid) to authenticated, service_role;

-- Payments, latest first. filters is { status, provider, subjectType,
-- subjectId (each a value or a list), search (the provider reference or the
-- description), sort, direction, facet, count, limit, after, paged, total,
-- totalCap } (ADR 0749).
create or replace function "better_supabase"."list_payments"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_payments.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payments.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'provider') then
      raise exception 'facet is one of status, provider' using errcode = '22023', hint = 'PAYMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'provider' then (x."provider")::text end) as v
      from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_payments"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_payments"(uuid, jsonb) to authenticated, service_role;

-- Opens a refund of a succeeded payment: amount null refunds what is left
-- after the refunds so far and those still pending. The same
-- idempotency_key returns the refund it opened first. The TypeScript client
-- then asks the provider and calls sync_payment_refund.
-- @bsb-human-only
create or replace function "better_supabase"."open_payment_refund"(payment_id uuid, amount bigint default null, reason text default null,
  idempotency_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payments"%rowtype;
  v_refund "better_supabase"."payment_refunds"%rowtype;
  v_left bigint;
  v_amount bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payments" x where x."id" = open_payment_refund.payment_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if open_payment_refund.idempotency_key is not null then
    select * into v_refund from "better_supabase"."payment_refunds" x
      where x."tenant_id" = v_row."tenant_id" and x."idempotency_key" = open_payment_refund.idempotency_key;
    if found then
      if v_refund."payment_id" <> v_row."id" or (open_payment_refund.amount is not null and open_payment_refund.amount <> v_refund."amount") then
        raise exception 'this idempotency key opened a refund of another payment or amount' using errcode = 'PT409', hint = 'PAYMENT_IDEMPOTENCY_CONFLICT';
      end if;
      return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."tenant_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at") || jsonb_build_object('provider', v_row."provider", 'paymentReference', v_row."reference");
    end if;
  end if;
  if v_row."status" <> 'succeeded' or v_row."reference" is null then
    raise exception 'only a succeeded payment can be refunded' using errcode = 'PT409', hint = 'PAYMENT_NOT_REFUNDABLE';
  end if;
  v_left := v_row."captured" - v_row."refunded" - coalesce((select sum(y."amount") from "better_supabase"."payment_refunds" y
    where y."payment_id" = v_row."id" and y."status" = 'pending'), 0);
  v_amount := coalesce(open_payment_refund.amount, v_left);
  if v_amount <= 0 or v_amount > v_left then
    raise exception 'a refund is more than zero and at most what is left to refund' using errcode = '22023', hint = 'PAYMENT_REFUND_INVALID';
  end if;
  insert into "better_supabase"."payment_refunds" ("tenant_id", "payment_id", "idempotency_key", "amount", "currency", "reason", "created_by")
  values (v_row."tenant_id", v_row."id", coalesce(open_payment_refund.idempotency_key, gen_random_uuid()::text), v_amount,
    v_row."currency", left(nullif(trim(open_payment_refund.reason), ''), 1000), auth.uid())
  returning * into v_refund;
  null;
  return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."tenant_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at") || jsonb_build_object('provider', v_row."provider", 'paymentReference', v_row."reference");
end;
$$;
revoke execute on function "better_supabase"."open_payment_refund"(uuid, bigint, text, text) from public, anon;
grant execute on function "better_supabase"."open_payment_refund"(uuid, bigint, text, text) to authenticated, service_role;

-- Mirrors the provider's answer for a refund: its reference (set once) and
-- status. A finished refund keeps its status. A succeeded refund adds to the
-- payment's refunded amount and, when the payment was recorded on an invoice
-- or an order, is recorded there too. Internal.
create or replace function "better_supabase"."payment_refund_apply"(refund_id uuid, reference text, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_refund "better_supabase"."payment_refunds"%rowtype;
  v_old "better_supabase"."payment_refunds"%rowtype;
  v_row "better_supabase"."payments"%rowtype;
  v_status text := case payment_refund_apply.status when 'canceled' then 'cancelled' else payment_refund_apply.status end;
  v_settle boolean;
begin
  select * into v_old from "better_supabase"."payment_refunds" x where x."id" = payment_refund_apply.refund_id for update;
  if not found then
    raise exception 'no such refund' using errcode = 'P0002', hint = 'PAYMENT_REFUND_NOT_FOUND';
  end if;
  if v_status not in ('pending', 'succeeded', 'failed', 'cancelled') then
    raise exception 'unknown refund status' using errcode = '22023', hint = 'PAYMENT_STATUS_INVALID';
  end if;
  if payment_refund_apply.reference is not null and v_old."reference" is not null and v_old."reference" <> payment_refund_apply.reference then
    raise exception 'the refund already has another provider reference' using errcode = 'PT409', hint = 'PAYMENT_REFERENCE_CONFLICT';
  end if;
  if v_old."status" <> 'pending' then
    v_status := v_old."status";
  end if;
  update "better_supabase"."payment_refunds" x set "reference" = coalesce(x."reference", nullif(trim(payment_refund_apply.reference), '')),
    "status" = v_status, "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_refund;
  select * into v_row from "better_supabase"."payments" x where x."id" = v_refund."payment_id" for update;
  if v_refund."status" = 'succeeded' then
    update "better_supabase"."payments" x set "refunded" = least(x."captured", greatest(x."refunded", (select coalesce(sum(y."amount"), 0)
      from "better_supabase"."payment_refunds" y where y."payment_id" = x."id" and y."status" = 'succeeded'))), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  if v_refund."status" is distinct from v_old."status" then
    if v_refund."status" = 'succeeded' then
      null;
    elsif v_refund."status" in ('failed', 'cancelled') then
      null;
    end if;
  end if;
  if v_refund."status" = 'succeeded' and v_refund."settled_at" is null and v_row."settled_at" is not null and coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_settle := false;
    if v_settle then
      update "better_supabase"."payment_refunds" x set "settled_at" = now() where x."id" = v_refund."id" returning * into v_refund;
    end if;
  end if;
  return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."tenant_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at");
end;
$$;
revoke execute on function "better_supabase"."payment_refund_apply"(uuid, text, text) from public, anon, authenticated;

create or replace function "better_supabase"."sync_payment_refund"(refund_id uuid, reference text, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."payment_refunds" x where x."id" = sync_payment_refund.refund_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'payments.write'), false)) then
    raise exception 'no such refund' using errcode = 'P0002', hint = 'PAYMENT_REFUND_NOT_FOUND';
  end if;
  return "better_supabase"."payment_refund_apply"(sync_payment_refund.refund_id, sync_payment_refund.reference, sync_payment_refund.status);
end;
$$;
revoke execute on function "better_supabase"."sync_payment_refund"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."sync_payment_refund"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."list_payment_refunds"(payment_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."payments"%rowtype;
begin
  select * into v_row from "better_supabase"."payments" x where x."id" = list_payment_refunds.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.read'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'paymentId', x."payment_id",
      'reference', x."reference", 'idempotencyKey', x."idempotency_key", 'amount', x."amount"::text,
      'currency', x."currency", 'status', x."status", 'reason', x."reason",
      'settledAt', x."settled_at", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") order by x."created_at", x."id")
    from "better_supabase"."payment_refunds" x where x."payment_id" = v_row."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_refunds"(uuid) from public, anon;
grant execute on function "better_supabase"."list_payment_refunds"(uuid) to authenticated, service_role;

-- The tenant's disputes, newest first, optionally of one status.
create or replace function "better_supabase"."list_payment_disputes"(tenant uuid, status text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_disputes.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'paymentId', x."payment_id",
      'reference', x."reference", 'amount', x."amount"::text, 'currency', x."currency",
      'status', x."status", 'reason', x."reason", 'evidenceDueAt', x."evidence_due_at",
      'closedAt', x."closed_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id")
    from "better_supabase"."payment_disputes" x where x."tenant_id" = list_payment_disputes.tenant
      and (list_payment_disputes.status is null or x."status" = list_payment_disputes.status)), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_disputes"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_payment_disputes"(uuid, text) to authenticated, service_role;

-- The tenant's payouts, newest first, optionally of one status.
create or replace function "better_supabase"."list_payment_payouts"(tenant uuid, status text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_payouts.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'tenantId', x."tenant_id", 'accountId', x."account_id", 'provider', x."provider", 'reference', x."reference", 'amount', x."amount", 'currency', x."currency", 'status', x."status", 'arrivalDate', x."arrival_date", 'failureCode', x."failure_code", 'failureReason', x."failure_reason", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id")
    from "better_supabase"."payment_payouts" x where x."tenant_id" = list_payment_payouts.tenant
      and (list_payment_payouts.status is null or x."status" = list_payment_payouts.status)), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_payouts"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_payment_payouts"(uuid, text) to authenticated, service_role;

-- Saves a payment method the provider holds for a payer (a registered
-- subject). method: { reference, type, customer, brand, last4, expires
-- (YYYY-MM), mandateReference, mandateStatus, isDefault }. Only references and
-- display fields: never a card number. The same provider reference updates.
create or replace function "better_supabase"."save_payment_method"(tenant uuid, payer_type text, payer_id text, provider text, method jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_method jsonb := coalesce(save_payment_method.method, '{}'::jsonb);
  v_row "better_supabase"."payment_methods"%rowtype;
  v_old "better_supabase"."payment_methods"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_payment_method.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if save_payment_method.payer_type is null or save_payment_method.payer_id is null
    or not false then
    raise exception 'the payer is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  if coalesce(trim(save_payment_method.provider), '') = '' or coalesce(trim(v_method ->> 'reference'), '') = ''
    or coalesce(v_method ->> 'type', '') !~ '^[a-z][a-z0-9_]{0,39}$' then
    raise exception 'a method has a provider, the provider''s reference and a type' using errcode = '22023', hint = 'PAYMENT_METHOD_INVALID';
  end if;
  if coalesce(v_method ->> 'last4', '0000') !~ '^[0-9A-Za-z]{4}$' or coalesce(v_method ->> 'expires', '2000-01') !~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
    or coalesce(v_method ->> 'mandateStatus', 'active') not in ('pending', 'active', 'inactive') then
    raise exception 'last4 is four characters, expires is YYYY-MM and a mandate is pending, active or inactive' using errcode = '22023', hint = 'PAYMENT_METHOD_INVALID';
  end if;
  select * into v_old from "better_supabase"."payment_methods" x
    where x."provider" = save_payment_method.provider and x."reference" = v_method ->> 'reference' for update;
  if found and (v_old."tenant_id" is distinct from save_payment_method.tenant or v_old."payer_type" is distinct from save_payment_method.payer_type
    or v_old."payer_id" is distinct from save_payment_method.payer_id) then
    raise exception 'this payment method is saved for another payer' using errcode = 'PT409', hint = 'PAYMENT_METHOD_TAKEN';
  end if;
  v_default := coalesce((v_method ->> 'isDefault')::boolean, v_old."is_default", false);
  if v_default then
    update "better_supabase"."payment_methods" x set "is_default" = false, "updated_at" = now()
      where x."tenant_id" = save_payment_method.tenant and x."payer_type" = save_payment_method.payer_type
        and x."payer_id" = save_payment_method.payer_id and x."is_default" and x."reference" <> v_method ->> 'reference';
  end if;
  insert into "better_supabase"."payment_methods" as x ("tenant_id", "payer_type", "payer_id", "provider", "customer", "reference", "type",
    "brand", "last4", "expires", "mandate_reference", "mandate_status", "is_default", "created_by")
  values (save_payment_method.tenant, save_payment_method.payer_type, save_payment_method.payer_id, save_payment_method.provider,
    nullif(trim(v_method ->> 'customer'), ''), v_method ->> 'reference', v_method ->> 'type', nullif(trim(v_method ->> 'brand'), ''),
    v_method ->> 'last4', v_method ->> 'expires', nullif(trim(v_method ->> 'mandateReference'), ''), v_method ->> 'mandateStatus', v_default, auth.uid())
  on conflict ("provider", "reference") do update set
    "customer" = excluded."customer", "type" = excluded."type", "brand" = excluded."brand",
    "last4" = excluded."last4", "expires" = excluded."expires",
    "mandate_reference" = excluded."mandate_reference", "mandate_status" = excluded."mandate_status",
    "is_default" = excluded."is_default", "updated_at" = now()
  returning * into v_row;
  if v_old."id" is null then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'customer', v_row."customer",
      'reference', v_row."reference", 'type', v_row."type", 'brand', v_row."brand", 'last4', v_row."last4",
      'expires', v_row."expires", 'mandateReference', v_row."mandate_reference", 'mandateStatus', v_row."mandate_status",
      'isDefault', v_row."is_default", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."save_payment_method"(uuid, text, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."save_payment_method"(uuid, text, text, text, jsonb) to authenticated, service_role;

-- A tenant's saved methods, of one payer when payer_type and payer_id are set.
create or replace function "better_supabase"."list_payment_methods"(tenant uuid, payer_type text default null, payer_id text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_methods.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'payerType', x."payer_type",
      'payerId', x."payer_id", 'provider', x."provider", 'customer', x."customer",
      'reference', x."reference", 'type', x."type", 'brand', x."brand", 'last4', x."last4",
      'expires', x."expires", 'mandateReference', x."mandate_reference", 'mandateStatus', x."mandate_status",
      'isDefault', x."is_default", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."is_default" desc, x."created_at", x."id")
    from "better_supabase"."payment_methods" x where x."tenant_id" = list_payment_methods.tenant
      and (list_payment_methods.payer_type is null or x."payer_type" = list_payment_methods.payer_type)
      and (list_payment_methods.payer_id is null or x."payer_id" = list_payment_methods.payer_id)), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_methods"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_payment_methods"(uuid, text, text) to authenticated, service_role;

-- Forgets a saved method. Detaching it at the provider is the caller's step.
create or replace function "better_supabase"."delete_payment_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_methods"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_methods" x where x."id" = delete_payment_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment method you can change' using errcode = 'P0002', hint = 'PAYMENT_METHOD_NOT_FOUND';
  end if;
  delete from "better_supabase"."payment_methods" x where x."id" = v_row."id";
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'customer', v_row."customer",
      'reference', v_row."reference", 'type', v_row."type", 'brand', v_row."brand", 'last4', v_row."last4",
      'expires', v_row."expires", 'mandateReference', v_row."mandate_reference", 'mandateStatus', v_row."mandate_status",
      'isDefault', v_row."is_default", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."delete_payment_method"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_payment_method"(uuid) to authenticated, service_role;

-- Applies one provider webhook event, once per provider and event id: a
-- redelivery returns outcome duplicate and changes nothing. event: { id,
-- type, paymentId (the provider's), reference (the payment's id, which the
-- provider carries back), amount (minor units), refundId, failureCode,
-- failureReason, dispute: { id, status, reason, amount, evidenceDueAt },
-- account: { id, status, capabilities } }. Types: payment.requires_action,
-- payment.processing, payment.authorized, payment.succeeded,
-- payment.failed, payment.canceled, refund.succeeded, refund.failed,
-- dispute.created, dispute.updated, dispute.closed and account.updated;
-- others are ignored. Service role only: the webhook inbox worker calls it.
create or replace function "better_supabase"."apply_payment_event"(provider text, event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id text := apply_payment_event.event ->> 'id';
  v_type text := apply_payment_event.event ->> 'type';
  v_row "better_supabase"."payments"%rowtype;
  v_refund "better_supabase"."payment_refunds"%rowtype;
  v_dispute "better_supabase"."payment_disputes"%rowtype;
  v_old_dispute "better_supabase"."payment_disputes"%rowtype;
  v_account "better_supabase"."payment_accounts"%rowtype;
  v_old_account "better_supabase"."payment_accounts"%rowtype;
  v_method "better_supabase"."payment_methods"%rowtype;
  v_payout "better_supabase"."payment_payouts"%rowtype;
  v_account_ref text := nullif(trim(apply_payment_event.event ->> 'accountId'), '');
  v_amount bigint;
  v_outcome text := 'applied';
  v_result jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role applies provider events' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if coalesce(trim(apply_payment_event.provider), '') = '' or coalesce(v_id, '') = '' or coalesce(v_type, '') = '' then
    raise exception 'an event has a provider, an id and a type' using errcode = '22023', hint = 'PAYMENT_EVENT_INVALID';
  end if;
  begin
    v_amount := (apply_payment_event.event ->> 'amount')::bigint;
  exception
    when invalid_text_representation or numeric_value_out_of_range then
      raise exception 'amount is whole minor units' using errcode = '22023', hint = 'PAYMENT_EVENT_INVALID';
  end;
  insert into "better_supabase"."payment_provider_events" ("provider", "event_id", "type", "outcome")
  values (apply_payment_event.provider, v_id, v_type, 'applied')
  on conflict do nothing;
  if not found then
    return jsonb_build_object('outcome', 'duplicate', 'eventId', v_id, 'type', v_type);
  end if;

  if v_type = 'account.updated' then
    select * into v_old_account from "better_supabase"."payment_accounts" x
      where x."provider" = apply_payment_event.provider and x."reference" = apply_payment_event.event -> 'account' ->> 'id' for update;
    if not found then
      v_outcome := 'ignored';
    else
      update "better_supabase"."payment_accounts" x set
        "status" = case when apply_payment_event.event -> 'account' ->> 'status' in ('pending', 'active', 'restricted', 'disabled')
          then apply_payment_event.event -> 'account' ->> 'status' else x."status" end,
        "capabilities" = case when jsonb_typeof(apply_payment_event.event -> 'account' -> 'capabilities') = 'object'
          then apply_payment_event.event -> 'account' -> 'capabilities' else x."capabilities" end,
        "updated_at" = now()
      where x."id" = v_old_account."id"
      returning * into v_account;
      if v_account."status" is distinct from v_old_account."status" or v_account."capabilities" is distinct from v_old_account."capabilities" then
        null;
      end if;
      v_result := jsonb_build_object('id', v_account."id", 'organizationId', v_account."tenant_id", 'provider', v_account."provider",
      'reference', v_account."reference", 'status', v_account."status", 'capabilities', v_account."capabilities",
      'isDefault', v_account."is_default", 'credentialRef', v_account."credential_ref",
      'createdAt', v_account."created_at", 'updatedAt', v_account."updated_at");
    end if;
  elsif v_type = 'mandate.updated' and coalesce(apply_payment_event.event -> 'mandate' ->> 'status', '') in ('pending', 'active', 'inactive') then
    if v_account_ref is not null then
      select * into v_account from "better_supabase"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."reference" = v_account_ref;
    end if;
    update "better_supabase"."payment_methods" x set
      "mandate_reference" = coalesce(nullif(trim(apply_payment_event.event -> 'mandate' ->> 'reference'), ''), x."mandate_reference"),
      "mandate_status" = apply_payment_event.event -> 'mandate' ->> 'status',
      "updated_at" = now()
    where x."provider" = apply_payment_event.provider
      and (v_account_ref is null or x."tenant_id" = v_account."tenant_id")
      and (
        (coalesce(apply_payment_event.event -> 'mandate' ->> 'reference', '') <> '' and x."mandate_reference" = apply_payment_event.event -> 'mandate' ->> 'reference')
        or (coalesce(apply_payment_event.event -> 'mandate' ->> 'paymentMethodId', '') <> '' and x."reference" = apply_payment_event.event -> 'mandate' ->> 'paymentMethodId')
      )
    returning * into v_method;
    if found then
      v_result := jsonb_build_object('id', v_method."id", 'organizationId', v_method."tenant_id", 'payerType', v_method."payer_type",
      'payerId', v_method."payer_id", 'provider', v_method."provider", 'customer', v_method."customer",
      'reference', v_method."reference", 'type', v_method."type", 'brand', v_method."brand", 'last4', v_method."last4",
      'expires', v_method."expires", 'mandateReference', v_method."mandate_reference", 'mandateStatus', v_method."mandate_status",
      'isDefault', v_method."is_default", 'createdAt', v_method."created_at", 'updatedAt', v_method."updated_at");
    else
      v_outcome := 'ignored';
    end if;
  elsif v_type in ('payout.created', 'payout.updated', 'payout.paid', 'payout.failed', 'payout.canceled')
    and coalesce(apply_payment_event.event -> 'payout' ->> 'id', '') <> '' then
    if v_account_ref is not null then
      select * into v_account from "better_supabase"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."reference" = v_account_ref;
    else
      select * into v_account from "better_supabase"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."is_default"
        order by x."created_at" limit 1;
    end if;
    if v_account."id" is null then
      v_outcome := 'ignored';
    else
      insert into "better_supabase"."payment_payouts" as x ("tenant_id", "account_id", "provider", "reference", "amount", "currency", "status", "arrival_date", "failure_code", "failure_reason")
      values (
        v_account."tenant_id",
        v_account."id",
        apply_payment_event.provider,
        apply_payment_event.event -> 'payout' ->> 'id',
        coalesce((apply_payment_event.event -> 'payout' ->> 'amount')::bigint, v_amount, 0),
        coalesce(nullif(upper(trim(apply_payment_event.event -> 'payout' ->> 'currency')), ''), 'EUR'),
        case apply_payment_event.event -> 'payout' ->> 'status'
          when 'canceled' then 'cancelled'
          when 'cancelled' then 'cancelled'
          when 'in_transit' then 'in_transit'
          when 'paid' then 'paid'
          when 'failed' then 'failed'
          else 'pending' end,
        (apply_payment_event.event -> 'payout' ->> 'arrivalDate')::date,
        left(nullif(trim(apply_payment_event.event -> 'payout' ->> 'failureCode'), ''), 100),
        left(nullif(trim(apply_payment_event.event -> 'payout' ->> 'failureReason'), ''), 1000)
      )
      on conflict ("provider", "reference") do update set
        "amount" = excluded."amount",
        "currency" = excluded."currency",
        "status" = case when x."status" in ('paid', 'failed', 'cancelled') then x."status" else excluded."status" end,
        "arrival_date" = coalesce(excluded."arrival_date", x."arrival_date"),
        "failure_code" = coalesce(excluded."failure_code", x."failure_code"),
        "failure_reason" = coalesce(excluded."failure_reason", x."failure_reason"),
        "updated_at" = now()
      returning * into v_payout;
      if v_type = 'payout.created' then
        null;
      elsif v_type = 'payout.updated' then
        null;
      elsif v_type = 'payout.paid' then
        null;
      elsif v_type = 'payout.failed' then
        null;
      elsif v_type = 'payout.canceled' then
        null;
      end if;
      v_result := jsonb_build_object('id', v_payout."id", 'tenantId', v_payout."tenant_id", 'accountId', v_payout."account_id", 'provider', v_payout."provider", 'reference', v_payout."reference", 'amount', v_payout."amount", 'currency', v_payout."currency", 'status', v_payout."status", 'arrivalDate', v_payout."arrival_date", 'failureCode', v_payout."failure_code", 'failureReason', v_payout."failure_reason", 'createdAt', v_payout."created_at", 'updatedAt', v_payout."updated_at");
    end if;
  else
    select * into v_row from "better_supabase"."payments" x
      where x."provider" = apply_payment_event.provider and x."reference" = apply_payment_event.event ->> 'paymentId'
        and (v_account_ref is null or exists (select 1 from "better_supabase"."payment_accounts" a where a."id" = x."account_id" and a."reference" = v_account_ref));
    if not found and coalesce(apply_payment_event.event ->> 'reference', '') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      select * into v_row from "better_supabase"."payments" x
        where x."id" = (apply_payment_event.event ->> 'reference')::uuid and x."provider" = apply_payment_event.provider
          and (x."reference" is null or x."reference" = apply_payment_event.event ->> 'paymentId')
          and (v_account_ref is null or exists (select 1 from "better_supabase"."payment_accounts" a where a."id" = x."account_id" and a."reference" = v_account_ref));
    end if;
    if v_row."id" is null then
      v_outcome := 'ignored';
    elsif v_type in ('payment.requires_action', 'payment.processing', 'payment.authorized', 'payment.succeeded', 'payment.failed', 'payment.canceled') then
      v_result := "better_supabase"."payment_apply"(v_row."id", apply_payment_event.event ->> 'paymentId', substr(v_type, 9),
        case when v_type = 'payment.succeeded' then v_amount end, null,
        apply_payment_event.event ->> 'failureCode', apply_payment_event.event ->> 'failureReason');
    elsif v_type in ('refund.pending', 'refund.succeeded', 'refund.failed', 'refund.canceled') and coalesce(apply_payment_event.event ->> 'refundId', '') <> '' then
      v_refund := null;
      select * into v_refund from "better_supabase"."payment_refunds" x
        where x."payment_id" = v_row."id" and x."reference" = apply_payment_event.event ->> 'refundId' for update;
      if v_refund."id" is null then
        -- Reconcile webhook-before-response races: bind an open pending refund
        -- row that has not stored its provider reference yet.
        select * into v_refund from "better_supabase"."payment_refunds" x
          where x."payment_id" = v_row."id" and x."reference" is null
            and x."status" = 'pending' and (v_amount is null or x."amount" = v_amount)
          order by x."created_at", x."id" limit 1 for update;
      end if;
      if v_refund."id" is null then
        -- A refund made at the provider, such as from its dashboard.
        if coalesce(v_amount, 0) <= 0 then
          v_outcome := 'ignored';
        else
          insert into "better_supabase"."payment_refunds" ("tenant_id", "payment_id", "reference", "idempotency_key", "amount", "currency")
          values (v_row."tenant_id", v_row."id", apply_payment_event.event ->> 'refundId',
            left(apply_payment_event.provider || ':' || (apply_payment_event.event ->> 'refundId'), 255), v_amount, v_row."currency")
          returning * into v_refund;
          null;
        end if;
      end if;
      if v_outcome = 'applied' then
        v_result := "better_supabase"."payment_refund_apply"(v_refund."id", apply_payment_event.event ->> 'refundId', substr(v_type, 8));
      end if;
    elsif v_type in ('dispute.created', 'dispute.updated', 'dispute.closed') and coalesce(apply_payment_event.event -> 'dispute' ->> 'id', '') <> '' then
      select * into v_old_dispute from "better_supabase"."payment_disputes" x
        where x."payment_id" = v_row."id" and x."reference" = apply_payment_event.event -> 'dispute' ->> 'id' for update;
      insert into "better_supabase"."payment_disputes" as x ("tenant_id", "payment_id", "reference", "amount", "currency", "status", "reason", "evidence_due_at", "closed_at")
      values (v_row."tenant_id", v_row."id", apply_payment_event.event -> 'dispute' ->> 'id',
        coalesce(v_amount, v_row."captured"), v_row."currency",
        case when apply_payment_event.event -> 'dispute' ->> 'status' in ('needs_response', 'under_review', 'won', 'lost')
          then apply_payment_event.event -> 'dispute' ->> 'status' else 'needs_response' end,
        left(apply_payment_event.event -> 'dispute' ->> 'reason', 100),
        (apply_payment_event.event -> 'dispute' ->> 'evidenceDueAt')::timestamptz,
        case when apply_payment_event.event -> 'dispute' ->> 'status' in ('won', 'lost') then now() end)
      on conflict ("payment_id", "reference") do update set
        "status" = case when x."status" in ('won', 'lost') then x."status" else excluded."status" end,
        "amount" = excluded."amount",
        "reason" = coalesce(excluded."reason", x."reason"),
        "evidence_due_at" = coalesce(excluded."evidence_due_at", x."evidence_due_at"),
        "closed_at" = coalesce(x."closed_at", excluded."closed_at"),
        "updated_at" = now()
      returning * into v_dispute;
      if v_old_dispute."id" is null then
        null;
      end if;
      if v_dispute."status" in ('won', 'lost') and v_old_dispute."status" is distinct from v_dispute."status" then
        null;
      elsif v_old_dispute."id" is not null and v_old_dispute."status" is distinct from v_dispute."status" then
        null;
      end if;
      v_result := jsonb_build_object('id', v_dispute."id", 'organizationId', v_dispute."tenant_id", 'paymentId', v_dispute."payment_id",
      'reference', v_dispute."reference", 'amount', v_dispute."amount"::text, 'currency', v_dispute."currency",
      'status', v_dispute."status", 'reason', v_dispute."reason", 'evidenceDueAt', v_dispute."evidence_due_at",
      'closedAt', v_dispute."closed_at", 'createdAt', v_dispute."created_at", 'updatedAt', v_dispute."updated_at");
    else
      v_outcome := 'ignored';
    end if;
  end if;
  update "better_supabase"."payment_provider_events" x set "outcome" = v_outcome, "payment_id" = v_row."id"
  where x."provider" = apply_payment_event.provider and x."event_id" = v_id;
  return jsonb_build_object('outcome', v_outcome, 'eventId', v_id, 'type', v_type, 'paymentId', v_row."id", 'result', v_result);
end;
$$;
revoke execute on function "better_supabase"."apply_payment_event"(text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."apply_payment_event"(text, jsonb) to service_role;

-- Saves a SEPA mandate for a payer (a registered subject). mandate:
-- { reference (default MND- and 16 characters), scheme (sepa_core, the
-- default, or sepa_b2b), signedOn (default today), debtorName, debtorIban,
-- debtorBic, oneOff, provider, activated (default false: the mandate waits for
-- its first online payment, see link_payment_mandate), retryAfterDays (3),
-- retryMaxAttempts (3) }. The reference is unique per tenant; saving the same
-- reference again for the same payer and account returns the mandate saved first.
-- @bsb-human-only
create or replace function "better_supabase"."create_payment_mandate"(tenant uuid, payer_type text, payer_id text, mandate jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_mandate jsonb := coalesce(create_payment_mandate.mandate, '{}'::jsonb);
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_reference text := coalesce(nullif(trim(v_mandate ->> 'reference'), ''), 'MND-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16)));
  v_iban text := upper(regexp_replace(coalesce(v_mandate ->> 'debtorIban', ''), '\s', '', 'g'));
  v_bic text := nullif(upper(trim(v_mandate ->> 'debtorBic')), '');
  v_signed date;
  v_after integer;
  v_max integer;
  v_active boolean := coalesce((v_mandate ->> 'activated')::boolean, false);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_payment_mandate.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if create_payment_mandate.payer_type is null or create_payment_mandate.payer_id is null
    or not false then
    raise exception 'the payer is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  begin
    v_signed := coalesce((v_mandate ->> 'signedOn')::date, current_date);
    v_after := coalesce((v_mandate ->> 'retryAfterDays')::integer, 3);
    v_max := coalesce((v_mandate ->> 'retryMaxAttempts')::integer, 3);
  exception
    when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
      raise exception 'signedOn is a date and the retry numbers are whole numbers' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end;
  if v_signed > current_date then
    raise exception 'a mandate is signed on or before today' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  if v_after < 1 or v_after > 60 or v_max < 0 or v_max > 10 then
    raise exception 'retryAfterDays is 1 to 60 and retryMaxAttempts 0 to 10' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  if coalesce(v_mandate ->> 'scheme', 'sepa_core') not in ('sepa_core', 'sepa_b2b')
    or v_iban !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$' or coalesce(trim(v_mandate ->> 'debtorName'), '') = ''
    or length(trim(v_mandate ->> 'debtorName')) > 70
    or (v_bic is not null and v_bic !~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$')
    or length(v_reference) > 35 or v_reference !~ '^[A-Za-z0-9/?:().,''+-]+$' or v_reference ~ '^/|/$|//' then
    raise exception 'a mandate has a scheme, a reference of at most 35 SEPA characters, the debtor''s name and a valid IBAN' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  begin
    insert into "better_supabase"."payment_mandates" ("tenant_id", "payer_type", "payer_id", "provider", "reference", "scheme",
      "signed_on", "debtor_name", "debtor_iban", "debtor_bic", "one_off", "status", "activated_at",
      "retry_after_days", "retry_max_attempts", "created_by")
    values (create_payment_mandate.tenant, create_payment_mandate.payer_type, create_payment_mandate.payer_id,
      nullif(trim(v_mandate ->> 'provider'), ''), v_reference, coalesce(v_mandate ->> 'scheme', 'sepa_core'),
      v_signed, trim(v_mandate ->> 'debtorName'), v_iban, v_bic, coalesce((v_mandate ->> 'oneOff')::boolean, false),
      case when v_active then 'active' else 'pending' end, case when v_active then now() end,
      v_after, v_max, auth.uid())
    returning * into v_row;
  exception
    when unique_violation then
      -- The same reference for the same payer and account is the same mandate.
      select * into v_row from "better_supabase"."payment_mandates" y
        where y."tenant_id" = create_payment_mandate.tenant and y."reference" = v_reference
          and y."payer_type" = create_payment_mandate.payer_type and y."payer_id" = create_payment_mandate.payer_id
          and y."debtor_iban" = v_iban;
      if found then
        return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
      end if;
      raise exception 'this mandate reference is already used' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_TAKEN';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_payment_mandate"(uuid, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_payment_mandate"(uuid, text, text, jsonb) to authenticated, service_role;

-- Names the online payment that captures a pending mandate. The mandate turns
-- active when that payment succeeds, or at once when it already has.
create or replace function "better_supabase"."link_payment_mandate"(mandate_id uuid, payment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_payment "better_supabase"."payments"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = link_payment_mandate.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  select * into v_payment from "better_supabase"."payments" y where y."id" = link_payment_mandate.payment_id and y."tenant_id" = v_row."tenant_id";
  if not found then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'pending' then
    raise exception 'only a pending mandate waits for its first payment' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_PENDING';
  end if;
  if v_payment."status" in ('failed', 'cancelled') then
    raise exception 'the payment failed or was cancelled' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_PAYMENT_ENDED';
  end if;
  update "better_supabase"."payment_mandates" x set "capture_id" = v_payment."id",
    "provider" = coalesce(x."provider", v_payment."provider"),
    "status" = case when v_payment."status" = 'succeeded' then 'active' else x."status" end,
    "activated_at" = case when v_payment."status" = 'succeeded' then now() else x."activated_at" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'active' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."link_payment_mandate"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."link_payment_mandate"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_payment_mandate"(mandate_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
begin
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = get_payment_mandate.mandate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.read'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_payment_mandate"(uuid) from public, anon;
grant execute on function "better_supabase"."get_payment_mandate"(uuid) to authenticated, service_role;

-- A tenant's mandates, newest first. filters is { payerType, payerId, status,
-- retryDueOn (a date: the mandates whose retry is due on or before it),
-- requestDue (true: those that wait for a payment request), limit }.
create or replace function "better_supabase"."list_payment_mandates"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_payment_mandates.filters, '{}'::jsonb);
  v_due date;
  v_limit integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_mandates.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  begin
    v_due := (v_filters ->> 'retryDueOn')::date;
    v_limit := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  exception
    when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
      raise exception 'retryDueOn is a date and limit a whole number' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s."id", 'organizationId', s."tenant_id", 'payerType', s."payer_type",
      'payerId', s."payer_id", 'provider', s."provider", 'reference', s."reference",
      'scheme', s."scheme", 'signedOn', s."signed_on", 'debtorName', s."debtor_name",
      'debtorIban', s."debtor_iban", 'debtorBic', s."debtor_bic", 'oneOff', s."one_off",
      'status', s."status",
      'sequence', case when s."one_off" then 'OOFF' when s."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', s."collections", 'lastCollectedOn', s."last_collected_on", 'final', s."final",
      'firstPaymentId', s."capture_id", 'activatedAt', s."activated_at",
      'revokedOn', s."revoked_on", 'revokedReason', s."revoked_reason",
      'retryAfterDays', s."retry_after_days", 'retryMaxAttempts', s."retry_max_attempts",
      'retryAttempts', s."retry_attempts", 'reversedOn', s."reversed_on",
      'nextRetryOn', s."next_retry_on", 'requestDue', s."request_due",
      'createdBy', s."created_by", 'createdAt', s."created_at", 'updatedAt', s."updated_at") order by s."created_at" desc, s."id")
    from (select * from "better_supabase"."payment_mandates" x
      where x."tenant_id" = list_payment_mandates.tenant
        and (v_filters ->> 'payerType' is null or x."payer_type" = v_filters ->> 'payerType')
        and (v_filters ->> 'payerId' is null or x."payer_id" = v_filters ->> 'payerId')
        and (v_filters ->> 'status' is null or x."status" = v_filters ->> 'status')
        and (v_due is null or (x."next_retry_on" is not null and x."next_retry_on" <= v_due))
        and (coalesce((v_filters ->> 'requestDue')::boolean, false) = false or x."request_due")
      order by x."created_at" desc, x."id"
      limit v_limit) s), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_mandates"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_payment_mandates"(uuid, jsonb) to authenticated, service_role;

-- Revokes a mandate from a day on (default today): no collection on or after
-- it, and no retry. A revoked or completed mandate is a conflict.
create or replace function "better_supabase"."revoke_payment_mandate"(mandate_id uuid, revoked_on date default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = revoke_payment_mandate.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."status" in ('revoked', 'completed') then
    raise exception 'the mandate is already revoked or completed' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_ENDED';
  end if;
  update "better_supabase"."payment_mandates" x set "status" = 'revoked', "revoked_on" = coalesce(revoke_payment_mandate.revoked_on, current_date),
    "revoked_reason" = left(nullif(trim(revoke_payment_mandate.reason), ''), 1000),
    "next_retry_on" = null, "request_due" = false, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."revoke_payment_mandate"(uuid, date, text) from public, anon;
grant execute on function "better_supabase"."revoke_payment_mandate"(uuid, date, text) to authenticated, service_role;

-- Counts a collection under an active mandate, as directDebitBatch does once
-- the bank accepts the file: the next sequence is RCUR, or the mandate
-- completes on a one-off or a final collection. A collection made while a
-- retry waits is that retry; any other collection starts the retry count over.
create or replace function "better_supabase"."record_payment_mandate_collection"(mandate_id uuid, collected_on date default null, final boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_on date := coalesce(record_payment_mandate_collection.collected_on, current_date);
  v_retry boolean;
  v_end boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = record_payment_mandate_collection.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' or (v_row."revoked_on" is not null and v_row."revoked_on" <= v_on) then
    raise exception 'only an active mandate can be collected' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_ACTIVE';
  end if;
  v_retry := v_row."next_retry_on" is not null or v_row."request_due";
  v_end := v_row."one_off" or coalesce(record_payment_mandate_collection.final, false);
  update "better_supabase"."payment_mandates" x set "collections" = x."collections" + 1, "last_collected_on" = v_on,
    "final" = v_end and not x."one_off", "status" = case when v_end then 'completed' else x."status" end,
    "retry_attempts" = case when v_retry then x."retry_attempts" else 0 end,
    "next_retry_on" = null, "request_due" = false, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."record_payment_mandate_collection"(uuid, date, boolean) from public, anon;
grant execute on function "better_supabase"."record_payment_mandate_collection"(uuid, date, boolean) to authenticated, service_role;

-- A collection came back (a storno). While retryable is true, the mandate is
-- active and fewer than retry_max_attempts retries were made, the next try is
-- retry_after_days after reversed_on (next_retry_on). Past that, or for a
-- reason a retry can't fix (retryable false: no mandate, closed account),
-- request_due is set: the payer is asked to pay online instead.
create or replace function "better_supabase"."reverse_payment_mandate_collection"(mandate_id uuid, reversed_on date default null, retryable boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_on date := coalesce(reverse_payment_mandate_collection.reversed_on, current_date);
  v_retry boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = reverse_payment_mandate_collection.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."collections" = 0 then
    raise exception 'nothing was collected under this mandate' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_COLLECTED';
  end if;
  v_retry := coalesce(reverse_payment_mandate_collection.retryable, true) and v_row."status" = 'active'
    and v_row."retry_attempts" < v_row."retry_max_attempts";
  update "better_supabase"."payment_mandates" x set "reversed_on" = v_on,
    "retry_attempts" = case when v_retry then x."retry_attempts" + 1 else x."retry_attempts" end,
    "next_retry_on" = case when v_retry then v_on + x."retry_after_days" end,
    "request_due" = not v_retry, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."reverse_payment_mandate_collection"(uuid, date, boolean) from public, anon;
grant execute on function "better_supabase"."reverse_payment_mandate_collection"(uuid, date, boolean) to authenticated, service_role;

-- The payment status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'processing>requires_action' then 'require_action'
        when 'authorized>requires_action' then 'require_action'
        when 'failed>requires_action' then 'require_action'
        when 'requires_action>processing' then 'process'
        when 'authorized>processing' then 'process'
        when 'failed>processing' then 'process'
        when 'requires_action>authorized' then 'authorize'
        when 'processing>authorized' then 'authorize'
        when 'failed>authorized' then 'authorize'
        when 'requires_action>succeeded' then 'succeed'
        when 'processing>succeeded' then 'succeed'
        when 'authorized>succeeded' then 'succeed'
        when 'failed>succeeded' then 'succeed'
        when 'requires_action>failed' then 'fail'
        when 'processing>failed' then 'fail'
        when 'authorized>failed' then 'fail'
        when 'requires_action>cancelled' then 'cancel'
        when 'processing>cancelled' then 'cancel'
        when 'authorized>cancelled' then 'cancel'
        when 'failed>cancelled' then 'cancel'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_status"() from public, anon, authenticated;
create trigger "bsb_payment_status_guard" after update on "better_supabase"."payments"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_status"();

-- The payment_refund status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_refund_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'pending>succeeded' then 'succeed'
        when 'pending>failed' then 'fail'
        when 'pending>cancelled' then 'cancel'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment refund can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_refund_status"() from public, anon, authenticated;
create trigger "bsb_payment_refund_status_guard" after update on "better_supabase"."payment_refunds"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_refund_status"();

-- The payment_dispute status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_dispute_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'needs_response>under_review' then 'review'
        when 'under_review>needs_response' then 'ask'
        when 'needs_response>won' then 'win'
        when 'under_review>won' then 'win'
        when 'needs_response>lost' then 'lose'
        when 'under_review>lost' then 'lose'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment dispute can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_dispute_status"() from public, anon, authenticated;
create trigger "bsb_payment_dispute_status_guard" after update on "better_supabase"."payment_disputes"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_dispute_status"();

-- The payment_mandate status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_mandate_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'pending>active' then 'activate'
        when 'pending>revoked' then 'revoke'
        when 'active>revoked' then 'revoke'
        when 'active>completed' then 'complete'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment mandate can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('revoke') then coalesce(better_supabase.can('tenant', new."tenant_id", 'payments.write'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_mandate_status"() from public, anon, authenticated;
create trigger "bsb_payment_mandate_status_guard" after update on "better_supabase"."payment_mandates"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_mandate_status"();

-- The payment_payout status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_payout_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'pending>in_transit' then 'transit'
        when 'pending>paid' then 'pay'
        when 'in_transit>paid' then 'pay'
        when 'pending>failed' then 'fail'
        when 'in_transit>failed' then 'fail'
        when 'pending>cancelled' then 'cancel'
        when 'in_transit>cancelled' then 'cancel'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment payout can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_payout_status"() from public, anon, authenticated;
create trigger "bsb_payment_payout_status_guard" after update on "better_supabase"."payment_payouts"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_payout_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."payment_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_refunds" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_refunds" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_refunds" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_refunds" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_disputes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_disputes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_disputes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_disputes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_payouts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_payouts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_payouts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_payouts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_methods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_methods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_methods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_methods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_mandates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_mandates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_mandates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_mandates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."payment_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_refunds"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_disputes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_payouts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_mandates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.payments.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."save_payment_account"(tenant uuid, provider text, reference text, status text default 'pending', capabilities jsonb default null, is_default boolean default null, credential_ref text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."save_payment_account"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."save_payment_account"(uuid, text, text, text, jsonb, boolean, text) from public, anon;
grant execute on function "api"."save_payment_account"(uuid, text, text, text, jsonb, boolean, text) to authenticated, service_role;

create or replace function "api"."list_payment_accounts"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_payment_accounts"($1) $$;
revoke execute on function "api"."list_payment_accounts"(uuid) from public, anon;
grant execute on function "api"."list_payment_accounts"(uuid) to authenticated, service_role;

create or replace function "api"."open_payment"(tenant uuid, subject_type text, subject_id text, amount bigint, currency text, idempotency_key text, provider text, account_id uuid default null, capture_method text default 'automatic', customer text default null, description text default null, metadata jsonb default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."open_payment"($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12) $$;
revoke execute on function "api"."open_payment"(uuid, text, text, bigint, text, text, text, uuid, text, text, text, jsonb) from public, anon;
grant execute on function "api"."open_payment"(uuid, text, text, bigint, text, text, text, uuid, text, text, text, jsonb) to authenticated, service_role;

create or replace function "api"."sync_payment"(payment_id uuid, reference text, status text, captured bigint default null, refunded bigint default null, failure_code text default null, failure_reason text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."sync_payment"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."sync_payment"(uuid, text, text, bigint, bigint, text, text) from public, anon;
grant execute on function "api"."sync_payment"(uuid, text, text, bigint, bigint, text, text) to authenticated, service_role;

create or replace function "api"."get_payment"(payment_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_payment"($1) $$;
revoke execute on function "api"."get_payment"(uuid) from public, anon;
grant execute on function "api"."get_payment"(uuid) to authenticated, service_role;

create or replace function "api"."list_payments"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_payments"($1, $2) $$;
revoke execute on function "api"."list_payments"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_payments"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."open_payment_refund"(payment_id uuid, amount bigint default null, reason text default null, idempotency_key text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."open_payment_refund"($1, $2, $3, $4) $$;
revoke execute on function "api"."open_payment_refund"(uuid, bigint, text, text) from public, anon;
grant execute on function "api"."open_payment_refund"(uuid, bigint, text, text) to authenticated, service_role;

create or replace function "api"."sync_payment_refund"(refund_id uuid, reference text, status text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."sync_payment_refund"($1, $2, $3) $$;
revoke execute on function "api"."sync_payment_refund"(uuid, text, text) from public, anon;
grant execute on function "api"."sync_payment_refund"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."list_payment_refunds"(payment_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_payment_refunds"($1) $$;
revoke execute on function "api"."list_payment_refunds"(uuid) from public, anon;
grant execute on function "api"."list_payment_refunds"(uuid) to authenticated, service_role;

create or replace function "api"."list_payment_disputes"(tenant uuid, status text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_payment_disputes"($1, $2) $$;
revoke execute on function "api"."list_payment_disputes"(uuid, text) from public, anon;
grant execute on function "api"."list_payment_disputes"(uuid, text) to authenticated, service_role;

create or replace function "api"."list_payment_payouts"(tenant uuid, status text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_payment_payouts"($1, $2) $$;
revoke execute on function "api"."list_payment_payouts"(uuid, text) from public, anon;
grant execute on function "api"."list_payment_payouts"(uuid, text) to authenticated, service_role;

create or replace function "api"."save_payment_method"(tenant uuid, payer_type text, payer_id text, provider text, method jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."save_payment_method"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."save_payment_method"(uuid, text, text, text, jsonb) from public, anon;
grant execute on function "api"."save_payment_method"(uuid, text, text, text, jsonb) to authenticated, service_role;

create or replace function "api"."list_payment_methods"(tenant uuid, payer_type text default null, payer_id text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_payment_methods"($1, $2, $3) $$;
revoke execute on function "api"."list_payment_methods"(uuid, text, text) from public, anon;
grant execute on function "api"."list_payment_methods"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."delete_payment_method"(method_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_payment_method"($1) $$;
revoke execute on function "api"."delete_payment_method"(uuid) from public, anon;
grant execute on function "api"."delete_payment_method"(uuid) to authenticated, service_role;

create or replace function "api"."apply_payment_event"(provider text, event jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."apply_payment_event"($1, $2) $$;
revoke execute on function "api"."apply_payment_event"(text, jsonb) from public, anon, authenticated;
grant execute on function "api"."apply_payment_event"(text, jsonb) to service_role;

create or replace function "api"."create_payment_mandate"(tenant uuid, payer_type text, payer_id text, mandate jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_payment_mandate"($1, $2, $3, $4) $$;
revoke execute on function "api"."create_payment_mandate"(uuid, text, text, jsonb) from public, anon;
grant execute on function "api"."create_payment_mandate"(uuid, text, text, jsonb) to authenticated, service_role;

create or replace function "api"."link_payment_mandate"(mandate_id uuid, payment_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."link_payment_mandate"($1, $2) $$;
revoke execute on function "api"."link_payment_mandate"(uuid, uuid) from public, anon;
grant execute on function "api"."link_payment_mandate"(uuid, uuid) to authenticated, service_role;

create or replace function "api"."get_payment_mandate"(mandate_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_payment_mandate"($1) $$;
revoke execute on function "api"."get_payment_mandate"(uuid) from public, anon;
grant execute on function "api"."get_payment_mandate"(uuid) to authenticated, service_role;

create or replace function "api"."list_payment_mandates"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_payment_mandates"($1, $2) $$;
revoke execute on function "api"."list_payment_mandates"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_payment_mandates"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."revoke_payment_mandate"(mandate_id uuid, revoked_on date default null, reason text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."revoke_payment_mandate"($1, $2, $3) $$;
revoke execute on function "api"."revoke_payment_mandate"(uuid, date, text) from public, anon;
grant execute on function "api"."revoke_payment_mandate"(uuid, date, text) to authenticated, service_role;

create or replace function "api"."record_payment_mandate_collection"(mandate_id uuid, collected_on date default null, final boolean default false)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_payment_mandate_collection"($1, $2, $3) $$;
revoke execute on function "api"."record_payment_mandate_collection"(uuid, date, boolean) from public, anon;
grant execute on function "api"."record_payment_mandate_collection"(uuid, date, boolean) to authenticated, service_role;

create or replace function "api"."reverse_payment_mandate_collection"(mandate_id uuid, reversed_on date default null, retryable boolean default true)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."reverse_payment_mandate_collection"($1, $2, $3) $$;
revoke execute on function "api"."reverse_payment_mandate_collection"(uuid, date, boolean) from public, anon;
grant execute on function "api"."reverse_payment_mandate_collection"(uuid, date, boolean) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_193_payments.sql
-- better-supabase module: payments
-- @bsb-block-data payments
-- @bsb-hash sha256:c0d648cddf98b9fb8583b47f4b3623eb0479d7d58bb7c2b9083c38089ce573d5
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('payments', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_193_payments.sql
-- better-supabase module: payments
-- @bsb-block payments@1 managed
-- @bsb-hash sha256:098fe470ab2be90e8e3f61806a01eff7abdf2e6c51dea805cbaf28f1cd8a8296
-- Provider payments over any payable record (an invoice, an order, a booking): each tenant's provider accounts such as Stripe Connect, payments with an idempotency key in bigint minor units mirroring the provider's status, refunds, disputes, saved methods and provider mandates as references only, SEPA mandates kept per payer with their sequence, revocation and a retry policy after a reversal, and provider webhooks applied once per event id. A payment that succeeds on an invoice or an order is recorded by that block.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Payments: provider payments over any payable record. A tenant's provider
-- accounts (Stripe Connect), payments bound to a record with an idempotency
-- key and a mirror of the provider's status, refunds, disputes, saved methods
-- and mandates as provider references, and provider webhooks applied once.
-- A payment that succeeds on an invoice or an order is recorded there.

-- A tenant's account with a payment provider, such as a Stripe Connect
-- account. reference is the provider's account id, never a key: a tenant's
-- own API key lives in the credentials block and credential_ref names it.
-- better_supabase.payment_accounts is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."payment_accounts" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."payment_accounts" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."payment_accounts" add column if not exists "provider" text constraint bsb_payment_accounts_provider_check check (length("provider") >= 1 and length("provider") <= 40);
alter table "better_supabase"."payment_accounts" add column if not exists "reference" text constraint bsb_payment_accounts_reference_check check (length("reference") >= 1 and length("reference") <= 255);
alter table "better_supabase"."payment_accounts" add column if not exists "status" text not null default 'pending' constraint bsb_payment_accounts_status_check check ("status" in ('pending', 'active', 'restricted', 'disabled'));
alter table "better_supabase"."payment_accounts" add column if not exists "capabilities" jsonb not null default '{}'::jsonb;
alter table "better_supabase"."payment_accounts" add column if not exists "is_default" boolean not null default false;
alter table "better_supabase"."payment_accounts" add column if not exists "credential_ref" text;
alter table "better_supabase"."payment_accounts" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."payment_accounts" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "payment_accounts_id_idx" on "better_supabase"."payment_accounts" ("id");
create index if not exists "payment_accounts_tenant_idx" on "better_supabase"."payment_accounts" ("tenant_id", "provider");
create unique index if not exists "payment_accounts_default_idx" on "better_supabase"."payment_accounts" ("tenant_id", "provider") where "is_default";
alter table "better_supabase"."payment_accounts" enable row level security;
grant select on "better_supabase"."payment_accounts" to authenticated;
grant all on "better_supabase"."payment_accounts" to service_role;
create policy bsb_payment_accounts_select on "better_supabase"."payment_accounts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A payment for a payable record (subject_type, subject_id): an invoice, an
-- order, a booking or any registered subject. A mirror of the provider's
-- payment: reference is its id, and status, captured and refunded follow its
-- webhooks. Money is minor units (ADR 0037). The client secret is never
-- stored.
-- better_supabase.payments is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."payments" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."payments" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."payments" add column if not exists "subject_type" text;
alter table "better_supabase"."payments" add column if not exists "subject_id" text;
alter table "better_supabase"."payments" add column if not exists "account_id" uuid references "better_supabase"."payment_accounts" ("id") on delete restrict;
alter table "better_supabase"."payments" add column if not exists "provider" text constraint bsb_payments_provider_check check (length("provider") >= 1 and length("provider") <= 40);
alter table "better_supabase"."payments" add column if not exists "reference" text constraint bsb_payments_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 255);
alter table "better_supabase"."payments" add column if not exists "idempotency_key" text constraint bsb_payments_idempotency_key_check check (length("idempotency_key") >= 1 and length("idempotency_key") <= 255);
alter table "better_supabase"."payments" add column if not exists "amount" bigint constraint bsb_payments_amount_check check ("amount" > 0);
alter table "better_supabase"."payments" add column if not exists "currency" char(3) constraint bsb_payments_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."payments" add column if not exists "captured" bigint not null default 0 constraint bsb_payments_captured_check check ("captured" >= 0);
alter table "better_supabase"."payments" add column if not exists "refunded" bigint not null default 0 constraint bsb_payments_refunded_check check ("refunded" >= 0);
alter table "better_supabase"."payments" add column if not exists "status" text not null default 'requires_action' constraint bsb_payments_status_check check ("status" in ('requires_action', 'processing', 'authorized', 'succeeded', 'failed', 'cancelled'));
alter table "better_supabase"."payments" add column if not exists "capture_method" text not null default 'automatic' constraint bsb_payments_capture_method_check check ("capture_method" in ('automatic', 'manual'));
alter table "better_supabase"."payments" add column if not exists "customer" text constraint bsb_payments_customer_check check ("customer" is null or length("customer") <= 255);
alter table "better_supabase"."payments" add column if not exists "failure_code" text constraint bsb_payments_failure_code_check check ("failure_code" is null or length("failure_code") <= 100);
alter table "better_supabase"."payments" add column if not exists "failure_reason" text constraint bsb_payments_failure_reason_check check ("failure_reason" is null or length("failure_reason") <= 100);
alter table "better_supabase"."payments" add column if not exists "description" text constraint bsb_payments_description_check check ("description" is null or length("description") <= 1000);
alter table "better_supabase"."payments" add column if not exists "metadata" jsonb not null default '{}'::jsonb;
alter table "better_supabase"."payments" add column if not exists "settled_at" timestamptz;
alter table "better_supabase"."payments" add column if not exists "created_by" uuid;
alter table "better_supabase"."payments" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."payments" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "payments_id_idx" on "better_supabase"."payments" ("id");
create unique index if not exists "payments_reference_idx" on "better_supabase"."payments" ("provider", "reference") where "reference" is not null;
create index if not exists "payments_subject_idx" on "better_supabase"."payments" ("tenant_id", "subject_type", "subject_id");
create index if not exists "payments_tenant_idx" on "better_supabase"."payments" ("tenant_id", "status", "created_at" desc);
create index if not exists "payments_account_idx" on "better_supabase"."payments" ("account_id") where "account_id" is not null;
alter table "better_supabase"."payments" enable row level security;
grant select on "better_supabase"."payments" to authenticated;
grant all on "better_supabase"."payments" to service_role;
create policy bsb_payments_select on "better_supabase"."payments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A refund of a payment. reference is the provider's refund id.
-- better_supabase.payment_refunds is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."payment_refunds" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."payment_refunds" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."payment_refunds" add column if not exists "payment_id" uuid references "better_supabase"."payments" ("id") on delete cascade;
alter table "better_supabase"."payment_refunds" add column if not exists "reference" text constraint bsb_payment_refunds_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 255);
alter table "better_supabase"."payment_refunds" add column if not exists "idempotency_key" text constraint bsb_payment_refunds_idempotency_key_check check (length("idempotency_key") >= 1 and length("idempotency_key") <= 255);
alter table "better_supabase"."payment_refunds" add column if not exists "amount" bigint constraint bsb_payment_refunds_amount_check check ("amount" > 0);
alter table "better_supabase"."payment_refunds" add column if not exists "currency" char(3) constraint bsb_payment_refunds_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."payment_refunds" add column if not exists "status" text not null default 'pending' constraint bsb_payment_refunds_status_check check ("status" in ('pending', 'succeeded', 'failed', 'cancelled'));
alter table "better_supabase"."payment_refunds" add column if not exists "reason" text constraint bsb_payment_refunds_reason_check check ("reason" is null or length("reason") <= 1000);
alter table "better_supabase"."payment_refunds" add column if not exists "settled_at" timestamptz;
alter table "better_supabase"."payment_refunds" add column if not exists "created_by" uuid;
alter table "better_supabase"."payment_refunds" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."payment_refunds" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "payment_refunds_id_idx" on "better_supabase"."payment_refunds" ("id");
create unique index if not exists "payment_refunds_reference_idx" on "better_supabase"."payment_refunds" ("payment_id", "reference") where "reference" is not null;
create index if not exists "payment_refunds_parent_idx" on "better_supabase"."payment_refunds" ("payment_id");
alter table "better_supabase"."payment_refunds" enable row level security;
grant select on "better_supabase"."payment_refunds" to authenticated;
grant all on "better_supabase"."payment_refunds" to service_role;
create policy bsb_payment_refunds_select on "better_supabase"."payment_refunds"
  for select to authenticated
  using ("tenant_id" in (select better_supabase.tenant_ids_with('payments.read')));

-- A dispute (chargeback) the payer opened with their bank. reference is the
-- provider's dispute id.
-- better_supabase.payment_disputes is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."payment_disputes" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."payment_disputes" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."payment_disputes" add column if not exists "payment_id" uuid references "better_supabase"."payments" ("id") on delete cascade;
alter table "better_supabase"."payment_disputes" add column if not exists "reference" text constraint bsb_payment_disputes_reference_check check (length("reference") >= 1 and length("reference") <= 255);
alter table "better_supabase"."payment_disputes" add column if not exists "amount" bigint constraint bsb_payment_disputes_amount_check check ("amount" >= 0);
alter table "better_supabase"."payment_disputes" add column if not exists "currency" char(3) constraint bsb_payment_disputes_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."payment_disputes" add column if not exists "status" text not null default 'needs_response' constraint bsb_payment_disputes_status_check check ("status" in ('needs_response', 'under_review', 'won', 'lost'));
alter table "better_supabase"."payment_disputes" add column if not exists "reason" text constraint bsb_payment_disputes_reason_check check ("reason" is null or length("reason") <= 100);
alter table "better_supabase"."payment_disputes" add column if not exists "evidence_due_at" timestamptz;
alter table "better_supabase"."payment_disputes" add column if not exists "closed_at" timestamptz;
alter table "better_supabase"."payment_disputes" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."payment_disputes" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "payment_disputes_id_idx" on "better_supabase"."payment_disputes" ("id");
create index if not exists "payment_disputes_payment_id_idx" on "better_supabase"."payment_disputes" ("payment_id");
create index if not exists "payment_disputes_tenant_idx" on "better_supabase"."payment_disputes" ("tenant_id", "status");
alter table "better_supabase"."payment_disputes" enable row level security;
grant select on "better_supabase"."payment_disputes" to authenticated;
grant all on "better_supabase"."payment_disputes" to service_role;
create policy bsb_payment_disputes_select on "better_supabase"."payment_disputes"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A payment method saved with the provider for a payer (a registered
-- subject): only the provider's reference and what a list shows (brand, last
-- four digits, expiry) and, for a debit, its mandate. Never card data.
-- better_supabase.payment_methods is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."payment_methods" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."payment_methods" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."payment_methods" add column if not exists "payer_type" text;
alter table "better_supabase"."payment_methods" add column if not exists "payer_id" text;
alter table "better_supabase"."payment_methods" add column if not exists "provider" text constraint bsb_payment_methods_provider_check check (length("provider") >= 1 and length("provider") <= 40);
alter table "better_supabase"."payment_methods" add column if not exists "customer" text constraint bsb_payment_methods_customer_check check ("customer" is null or length("customer") <= 255);
alter table "better_supabase"."payment_methods" add column if not exists "reference" text constraint bsb_payment_methods_reference_check check (length("reference") >= 1 and length("reference") <= 255);
alter table "better_supabase"."payment_methods" add column if not exists "type" text constraint bsb_payment_methods_type_check check ("type" ~ '^[a-z][a-z0-9_]{0,39}$');
alter table "better_supabase"."payment_methods" add column if not exists "brand" text constraint bsb_payment_methods_brand_check check ("brand" is null or length("brand") <= 40);
alter table "better_supabase"."payment_methods" add column if not exists "last4" text constraint bsb_payment_methods_last4_check check ("last4" is null or "last4" ~ '^[0-9A-Za-z]{4}$');
alter table "better_supabase"."payment_methods" add column if not exists "expires" text constraint bsb_payment_methods_expires_check check ("expires" is null or "expires" ~ '^[0-9]{4}-(0[1-9]|1[0-2])$');
alter table "better_supabase"."payment_methods" add column if not exists "mandate_reference" text constraint bsb_payment_methods_mandate_reference_check check ("mandate_reference" is null or length("mandate_reference") <= 255);
alter table "better_supabase"."payment_methods" add column if not exists "mandate_status" text constraint bsb_payment_methods_mandate_status_check check ("mandate_status" is null or "mandate_status" in ('pending', 'active', 'inactive'));
alter table "better_supabase"."payment_methods" add column if not exists "is_default" boolean not null default false;
alter table "better_supabase"."payment_methods" add column if not exists "created_by" uuid;
alter table "better_supabase"."payment_methods" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."payment_methods" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "payment_methods_id_idx" on "better_supabase"."payment_methods" ("id");
create index if not exists "payment_methods_payer_idx" on "better_supabase"."payment_methods" ("tenant_id", "payer_type", "payer_id");
create unique index if not exists "payment_methods_default_idx" on "better_supabase"."payment_methods" ("tenant_id", "payer_type", "payer_id") where "is_default";
alter table "better_supabase"."payment_methods" enable row level security;
grant select on "better_supabase"."payment_methods" to authenticated;
grant all on "better_supabase"."payment_methods" to service_role;
create policy bsb_payment_methods_select on "better_supabase"."payment_methods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- Provider webhook events applied once: a redelivered event id changes
-- nothing. Only the service role reads it.
-- better_supabase.payment_provider_events is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."payment_provider_events" add column if not exists "provider" text;
alter table "better_supabase"."payment_provider_events" add column if not exists "event_id" text constraint bsb_payment_provider_events_event_id_check check (length("event_id") >= 1 and length("event_id") <= 255);
alter table "better_supabase"."payment_provider_events" add column if not exists "type" text;
alter table "better_supabase"."payment_provider_events" add column if not exists "payment_id" uuid references "better_supabase"."payments" ("id") on delete cascade;
alter table "better_supabase"."payment_provider_events" add column if not exists "outcome" text constraint bsb_payment_provider_events_outcome_check check ("outcome" in ('applied', 'ignored'));
alter table "better_supabase"."payment_provider_events" add column if not exists "received_at" timestamptz not null default now();
create index if not exists "payment_provider_events_target_idx" on "better_supabase"."payment_provider_events" ("payment_id") where "payment_id" is not null;
alter table "better_supabase"."payment_provider_events" enable row level security;
grant all on "better_supabase"."payment_provider_events" to service_role;

-- Provider payouts to a tenant's bank account (stored from payout.* webhooks;
-- bank-feed matching is handled separately by the outbound/banking layer).
-- better_supabase.payment_payouts is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."payment_payouts" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."payment_payouts" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."payment_payouts" add column if not exists "account_id" uuid references "better_supabase"."payment_accounts" ("id") on delete set null;
alter table "better_supabase"."payment_payouts" add column if not exists "provider" text constraint bsb_payment_payouts_provider_check check (length("provider") >= 1 and length("provider") <= 40);
alter table "better_supabase"."payment_payouts" add column if not exists "reference" text constraint bsb_payment_payouts_reference_check check (length("reference") >= 1 and length("reference") <= 255);
alter table "better_supabase"."payment_payouts" add column if not exists "amount" bigint;
alter table "better_supabase"."payment_payouts" add column if not exists "currency" char(3) constraint bsb_payment_payouts_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."payment_payouts" add column if not exists "status" text not null default 'pending' constraint bsb_payment_payouts_status_check check ("status" in ('pending', 'in_transit', 'paid', 'failed', 'cancelled'));
alter table "better_supabase"."payment_payouts" add column if not exists "arrival_date" date;
alter table "better_supabase"."payment_payouts" add column if not exists "failure_code" text constraint bsb_payment_payouts_failure_code_check check ("failure_code" is null or length("failure_code") <= 100);
alter table "better_supabase"."payment_payouts" add column if not exists "failure_reason" text constraint bsb_payment_payouts_failure_reason_check check ("failure_reason" is null or length("failure_reason") <= 1000);
alter table "better_supabase"."payment_payouts" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."payment_payouts" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "payment_payouts_id_idx" on "better_supabase"."payment_payouts" ("id");
create index if not exists "payment_payouts_tenant_idx" on "better_supabase"."payment_payouts" ("tenant_id", "status", "created_at" desc);
create index if not exists "payment_payouts_account_idx" on "better_supabase"."payment_payouts" ("account_id");
alter table "better_supabase"."payment_payouts" enable row level security;
grant select on "better_supabase"."payment_payouts" to authenticated;
grant all on "better_supabase"."payment_payouts" to service_role;
create policy bsb_payment_payouts_select on "better_supabase"."payment_payouts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A SEPA direct debit mandate the tenant keeps for a payer (a registered
-- subject): the unique mandate reference (MndtId), the day the debtor signed,
-- the debtor's account, how many collections were made under it, and its
-- revocation. capture_id is the small online payment that captured it:
-- the mandate is pending until that payment succeeds. The retry columns hold
-- the policy after a reversal (storno): retry_after_days days after it, at
-- most retry_max_attempts times, then request_due asks for a payment request.
-- better_supabase.payment_mandates is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."payment_mandates" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."payment_mandates" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."payment_mandates" add column if not exists "payer_type" text;
alter table "better_supabase"."payment_mandates" add column if not exists "payer_id" text;
alter table "better_supabase"."payment_mandates" add column if not exists "provider" text constraint bsb_payment_mandates_provider_check check ("provider" is null or length("provider") >= 1 and length("provider") <= 40);
alter table "better_supabase"."payment_mandates" add column if not exists "reference" text constraint bsb_payment_mandates_reference_check check (length("reference") >= 1 and length("reference") <= 35 and "reference" ~ '^[A-Za-z0-9/?:().,''+-]+$' and "reference" !~ '^/|/$|//');
alter table "better_supabase"."payment_mandates" add column if not exists "scheme" text not null default 'sepa_core' constraint bsb_payment_mandates_scheme_check check ("scheme" in ('sepa_core', 'sepa_b2b'));
alter table "better_supabase"."payment_mandates" add column if not exists "signed_on" date;
alter table "better_supabase"."payment_mandates" add column if not exists "debtor_name" text constraint bsb_payment_mandates_debtor_name_check check (length("debtor_name") >= 1 and length("debtor_name") <= 70);
alter table "better_supabase"."payment_mandates" add column if not exists "debtor_iban" text constraint bsb_payment_mandates_debtor_iban_check check ("debtor_iban" ~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$');
alter table "better_supabase"."payment_mandates" add column if not exists "debtor_bic" text constraint bsb_payment_mandates_debtor_bic_check check ("debtor_bic" is null or "debtor_bic" ~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$');
alter table "better_supabase"."payment_mandates" add column if not exists "one_off" boolean not null default false;
alter table "better_supabase"."payment_mandates" add column if not exists "status" text not null default 'pending' constraint bsb_payment_mandates_status_check check ("status" in ('pending', 'active', 'revoked', 'completed'));
alter table "better_supabase"."payment_mandates" add column if not exists "collections" integer not null default 0 constraint bsb_payment_mandates_collections_check check ("collections" >= 0);
alter table "better_supabase"."payment_mandates" add column if not exists "last_collected_on" date;
alter table "better_supabase"."payment_mandates" add column if not exists "final" boolean not null default false;
alter table "better_supabase"."payment_mandates" add column if not exists "capture_id" uuid references "better_supabase"."payments" ("id") on delete set null;
alter table "better_supabase"."payment_mandates" add column if not exists "activated_at" timestamptz;
alter table "better_supabase"."payment_mandates" add column if not exists "revoked_on" date;
alter table "better_supabase"."payment_mandates" add column if not exists "revoked_reason" text constraint bsb_payment_mandates_revoked_reason_check check ("revoked_reason" is null or length("revoked_reason") <= 1000);
alter table "better_supabase"."payment_mandates" add column if not exists "retry_after_days" integer not null default 3 constraint bsb_payment_mandates_retry_after_days_check check ("retry_after_days" >= 1 and "retry_after_days" <= 60);
alter table "better_supabase"."payment_mandates" add column if not exists "retry_max_attempts" integer not null default 3 constraint bsb_payment_mandates_retry_max_attempts_check check ("retry_max_attempts" >= 0 and "retry_max_attempts" <= 10);
alter table "better_supabase"."payment_mandates" add column if not exists "retry_attempts" integer not null default 0 constraint bsb_payment_mandates_retry_attempts_check check ("retry_attempts" >= 0);
alter table "better_supabase"."payment_mandates" add column if not exists "reversed_on" date;
alter table "better_supabase"."payment_mandates" add column if not exists "next_retry_on" date;
alter table "better_supabase"."payment_mandates" add column if not exists "request_due" boolean not null default false;
alter table "better_supabase"."payment_mandates" add column if not exists "created_by" uuid;
alter table "better_supabase"."payment_mandates" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."payment_mandates" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "payment_mandates_id_idx" on "better_supabase"."payment_mandates" ("id");
create index if not exists "payment_mandates_payer_idx" on "better_supabase"."payment_mandates" ("tenant_id", "payer_type", "payer_id");
create index if not exists "payment_mandates_retry_idx" on "better_supabase"."payment_mandates" ("tenant_id", "next_retry_on") where "next_retry_on" is not null;
create index if not exists "payment_mandates_capture_idx" on "better_supabase"."payment_mandates" ("capture_id") where "capture_id" is not null;
alter table "better_supabase"."payment_mandates" enable row level security;
grant select on "better_supabase"."payment_mandates" to authenticated;
grant all on "better_supabase"."payment_mandates" to service_role;
create policy bsb_payment_mandates_select on "better_supabase"."payment_mandates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- Connects or updates a tenant's provider account, such as a Stripe Connect
-- account: reference is the provider's account id, credential_ref names a
-- key in the credentials block for a tenant that brings its own. The first
-- account of a provider, or one with is_default, is the one payments use.
create or replace function "better_supabase"."save_payment_account"(tenant uuid, provider text, reference text, status text default 'pending',
  capabilities jsonb default null, is_default boolean default null, credential_ref text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_accounts"%rowtype;
  v_old "better_supabase"."payment_accounts"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_payment_account.tenant, 'payments.manage'), false)) then
    raise exception 'not allowed to manage payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if coalesce(trim(save_payment_account.provider), '') = '' or coalesce(trim(save_payment_account.reference), '') = '' then
    raise exception 'an account has a provider and the provider''s account id' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  if coalesce(save_payment_account.status, 'pending') not in ('pending', 'active', 'restricted', 'disabled') then
    raise exception 'status is pending, active, restricted or disabled' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  if save_payment_account.capabilities is not null and jsonb_typeof(save_payment_account.capabilities) <> 'object' then
    raise exception 'capabilities is an object' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  select * into v_old from "better_supabase"."payment_accounts" x
    where x."provider" = save_payment_account.provider and x."reference" = save_payment_account.reference
    for update;
  if found and v_old."tenant_id" is distinct from save_payment_account.tenant then
    raise exception 'this provider account belongs to another organization' using errcode = 'PT409', hint = 'PAYMENT_ACCOUNT_TAKEN';
  end if;
  v_default := coalesce(save_payment_account.is_default, v_old."is_default", not exists (
    select 1 from "better_supabase"."payment_accounts" y where y."tenant_id" = save_payment_account.tenant and y."provider" = save_payment_account.provider and y."is_default"));
  if v_default then
    update "better_supabase"."payment_accounts" x set "is_default" = false, "updated_at" = now()
      where x."tenant_id" = save_payment_account.tenant and x."provider" = save_payment_account.provider
        and x."is_default" and x."reference" <> save_payment_account.reference;
  end if;
  insert into "better_supabase"."payment_accounts" as x ("tenant_id", "provider", "reference", "status", "capabilities", "is_default", "credential_ref")
  values (save_payment_account.tenant, save_payment_account.provider, save_payment_account.reference, coalesce(save_payment_account.status, 'pending'),
    coalesce(save_payment_account.capabilities, '{}'::jsonb), v_default, nullif(trim(save_payment_account.credential_ref), ''))
  on conflict ("provider", "reference") do update set
    "status" = excluded."status",
    "capabilities" = coalesce(save_payment_account.capabilities, x."capabilities"),
    "is_default" = excluded."is_default",
    "credential_ref" = coalesce(excluded."credential_ref", x."credential_ref"),
    "updated_at" = now()
  returning * into v_row;
  if v_old."id" is null then
    null;
  elsif v_old."status" is distinct from v_row."status" or v_old."capabilities" is distinct from v_row."capabilities"
    or v_old."is_default" is distinct from v_row."is_default" or v_old."credential_ref" is distinct from v_row."credential_ref" then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'provider', v_row."provider",
      'reference', v_row."reference", 'status', v_row."status", 'capabilities', v_row."capabilities",
      'isDefault', v_row."is_default", 'credentialRef', v_row."credential_ref",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."save_payment_account"(uuid, text, text, text, jsonb, boolean, text) from public, anon;
grant execute on function "better_supabase"."save_payment_account"(uuid, text, text, text, jsonb, boolean, text) to authenticated, service_role;

-- The tenant's provider accounts, the default ones first.
create or replace function "better_supabase"."list_payment_accounts"(tenant uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_accounts.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'provider', x."provider",
      'reference', x."reference", 'status', x."status", 'capabilities', x."capabilities",
      'isDefault', x."is_default", 'credentialRef', x."credential_ref",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."is_default" desc, x."created_at")
    from "better_supabase"."payment_accounts" x where x."tenant_id" = list_payment_accounts.tenant), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_accounts"(uuid) from public, anon;
grant execute on function "better_supabase"."list_payment_accounts"(uuid) to authenticated, service_role;

-- Opens a payment of amount (minor units) in currency for the payable record
-- subject_type/subject_id. The same idempotency_key returns the payment it
-- opened first, and refuses one for another record or amount. The account is
-- account_id, else the tenant's default account of the provider, else none
-- (the platform's own account). The TypeScript client then creates the
-- provider's payment and calls sync_payment.

create or replace function "better_supabase"."open_payment"(tenant uuid, subject_type text, subject_id text, amount bigint, currency text,
  idempotency_key text, provider text, account_id uuid default null, capture_method text default 'automatic',
  customer text default null, description text default null, metadata jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payments"%rowtype;
  v_account uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_payment.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if open_payment.amount is null or open_payment.amount <= 0 then
    raise exception 'an amount is more than zero minor units' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if open_payment.currency is null or open_payment.currency !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if coalesce(trim(open_payment.idempotency_key), '') = '' or length(open_payment.idempotency_key) > 255 then
    raise exception 'a payment has an idempotency key of 1 to 255 characters' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if coalesce(trim(open_payment.provider), '') = '' then
    raise exception 'a payment names its provider' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if coalesce(open_payment.capture_method, 'automatic') not in ('automatic', 'manual') then
    raise exception 'capture_method is automatic or manual' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if open_payment.metadata is not null and jsonb_typeof(open_payment.metadata) <> 'object' then
    raise exception 'metadata is an object' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select * into v_row from "better_supabase"."payments" x
    where x."tenant_id" = open_payment.tenant and x."idempotency_key" = open_payment.idempotency_key;
  if found then
    if v_row."subject_type" is distinct from open_payment.subject_type or v_row."subject_id" is distinct from open_payment.subject_id
      or v_row."amount" is distinct from open_payment.amount or v_row."currency" is distinct from open_payment.currency
      or v_row."provider" is distinct from open_payment.provider then
      raise exception 'this idempotency key opened a payment for another record or amount' using errcode = 'PT409', hint = 'PAYMENT_IDEMPOTENCY_CONFLICT';
    end if;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  if open_payment.subject_type is null or open_payment.subject_id is null
    or not false then
    raise exception 'the payable record is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  if open_payment.account_id is not null then
    select x."id" into v_account from "better_supabase"."payment_accounts" x
      where x."id" = open_payment.account_id and x."tenant_id" = open_payment.tenant
        and x."provider" = open_payment.provider and x."status" <> 'disabled';
    if v_account is null then
      raise exception 'the account is unknown, disabled or of another provider' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
    end if;
  else
    select x."id" into v_account from "better_supabase"."payment_accounts" x
      where x."tenant_id" = open_payment.tenant and x."provider" = open_payment.provider
        and x."is_default" and x."status" <> 'disabled';
  end if;
  insert into "better_supabase"."payments" ("tenant_id", "subject_type", "subject_id", "account_id", "provider", "idempotency_key",
    "amount", "currency", "capture_method", "customer", "description", "metadata", "created_by")
  values (open_payment.tenant, open_payment.subject_type, open_payment.subject_id, v_account, open_payment.provider, open_payment.idempotency_key,
    open_payment.amount, open_payment.currency, coalesce(open_payment.capture_method, 'automatic'), nullif(trim(open_payment.customer), ''),
    nullif(trim(open_payment.description), ''), coalesce(open_payment.metadata, '{}'::jsonb), auth.uid())
  returning * into v_row;
  
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."open_payment"(uuid, text, text, bigint, text, text, text, uuid, text, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."open_payment"(uuid, text, text, bigint, text, text, text, uuid, text, text, text, jsonb) to authenticated, service_role;

-- Mirrors what the provider reports for payment_id: its reference (set once),
-- status, captured and refunded amounts and why it failed. A succeeded or
-- cancelled payment keeps its status against a late event, and amounts only
-- grow. A succeeded payment on an invoice or an order is recorded there, once,
-- when the service role applies it. Internal: sync_payment and
-- apply_payment_event call it.
create or replace function "better_supabase"."payment_apply"(payment_id uuid, reference text, status text, captured bigint,
  refunded bigint, failure_code text, failure_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payments"%rowtype;
  v_old "better_supabase"."payments"%rowtype;
  v_status text := case payment_apply.status when 'canceled' then 'cancelled' else payment_apply.status end;
  v_captured bigint;
  v_refunded bigint;
  v_settle boolean;
  v_mandate "better_supabase"."payment_mandates"%rowtype;
begin
  select * into v_old from "better_supabase"."payments" x where x."id" = payment_apply.payment_id for update;
  if not found then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if v_status is not null and v_status not in ('requires_action', 'processing', 'authorized', 'succeeded', 'failed', 'cancelled') then
    raise exception 'unknown payment status' using errcode = '22023', hint = 'PAYMENT_STATUS_INVALID';
  end if;
  if payment_apply.reference is not null and v_old."reference" is not null and v_old."reference" <> payment_apply.reference then
    raise exception 'the payment already has another provider reference' using errcode = 'PT409', hint = 'PAYMENT_REFERENCE_CONFLICT';
  end if;
  if coalesce(payment_apply.captured, 0) < 0 or coalesce(payment_apply.refunded, 0) < 0 or payment_apply.captured > v_old."amount" then
    raise exception 'captured is zero up to the amount, and refunded zero or more' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if v_old."status" in ('succeeded', 'cancelled') or v_status is null then
    v_status := v_old."status";
  end if;
  -- Amounts only grow. A succeeded payment without a captured amount
  -- captured all of it.
  v_captured := greatest(v_old."captured", coalesce(payment_apply.captured,
    case when v_status = 'succeeded' then v_old."amount" else 0 end));
  v_refunded := least(v_captured, greatest(v_old."refunded", coalesce(payment_apply.refunded, 0)));
  update "better_supabase"."payments" x set
    "reference" = coalesce(x."reference", nullif(trim(payment_apply.reference), '')),
    "status" = v_status,
    "captured" = v_captured,
    "refunded" = v_refunded,
    "failure_code" = case when v_status = 'failed' then left(payment_apply.failure_code, 100) when v_status = 'succeeded' then null else x."failure_code" end,
    "failure_reason" = case when v_status = 'failed' then left(payment_apply.failure_reason, 100) when v_status = 'succeeded' then null else x."failure_reason" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  if v_row."status" is distinct from v_old."status" then
    case v_row."status"
      when 'authorized' then
        null;
      when 'succeeded' then
        null;
      when 'failed' then
        null;
      when 'cancelled' then
        null;
      else
        null;
    end case;
  end if;
  if v_row."status" = 'succeeded' and v_old."status" is distinct from 'succeeded' then
    select * into v_mandate from "better_supabase"."payment_mandates" m
      where m."capture_id" = v_row."id" and m."status" = 'pending' for update;
    if found then
      update "better_supabase"."payment_mandates" m set "status" = 'active', "activated_at" = now(), "updated_at" = now()
        where m."id" = v_mandate."id"
        returning * into v_mandate;
      null;
    end if;
  end if;
  if v_row."status" = 'succeeded' and v_row."settled_at" is null and v_row."captured" > 0 and coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_settle := false;
    if v_settle then
      update "better_supabase"."payments" x set "settled_at" = now() where x."id" = v_row."id" returning * into v_row;
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('changed', v_row."status" is distinct from v_old."status");
end;
$$;
revoke execute on function "better_supabase"."payment_apply"(uuid, text, text, bigint, bigint, text, text) from public, anon, authenticated;

-- What the provider answered for a payment the caller opened: its reference,
-- status and amounts. Takes payments.write.
create or replace function "better_supabase"."sync_payment"(payment_id uuid, reference text, status text, captured bigint default null,
  refunded bigint default null, failure_code text default null, failure_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."payments" x where x."id" = sync_payment.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'payments.write'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return "better_supabase"."payment_apply"(sync_payment.payment_id, sync_payment.reference, sync_payment.status, sync_payment.captured,
    sync_payment.refunded, sync_payment.failure_code, sync_payment.failure_reason);
end;
$$;
revoke execute on function "better_supabase"."sync_payment"(uuid, text, text, bigint, bigint, text, text) from public, anon;
grant execute on function "better_supabase"."sync_payment"(uuid, text, text, bigint, bigint, text, text) to authenticated, service_role;

create or replace function "better_supabase"."get_payment"(payment_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."payments"%rowtype;
begin
  select * into v_row from "better_supabase"."payments" x where x."id" = get_payment.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.read'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_payment"(uuid) from public, anon;
grant execute on function "better_supabase"."get_payment"(uuid) to authenticated, service_role;

-- Payments, latest first. filters is { status, provider, subjectType,
-- subjectId (each a value or a list), search (the provider reference or the
-- description), sort, direction, facet, count, limit, after, paged, total,
-- totalCap } (ADR 0749).
create or replace function "better_supabase"."list_payments"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_payments.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payments.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'provider') then
      raise exception 'facet is one of status, provider' using errcode = '22023', hint = 'PAYMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'provider' then (x."provider")::text end) as v
      from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."payments" x
      where x."tenant_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_payments"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_payments"(uuid, jsonb) to authenticated, service_role;

-- Opens a refund of a succeeded payment: amount null refunds what is left
-- after the refunds so far and those still pending. The same
-- idempotency_key returns the refund it opened first. The TypeScript client
-- then asks the provider and calls sync_payment_refund.
-- @bsb-human-only
create or replace function "better_supabase"."open_payment_refund"(payment_id uuid, amount bigint default null, reason text default null,
  idempotency_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payments"%rowtype;
  v_refund "better_supabase"."payment_refunds"%rowtype;
  v_left bigint;
  v_amount bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payments" x where x."id" = open_payment_refund.payment_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if open_payment_refund.idempotency_key is not null then
    select * into v_refund from "better_supabase"."payment_refunds" x
      where x."tenant_id" = v_row."tenant_id" and x."idempotency_key" = open_payment_refund.idempotency_key;
    if found then
      if v_refund."payment_id" <> v_row."id" or (open_payment_refund.amount is not null and open_payment_refund.amount <> v_refund."amount") then
        raise exception 'this idempotency key opened a refund of another payment or amount' using errcode = 'PT409', hint = 'PAYMENT_IDEMPOTENCY_CONFLICT';
      end if;
      return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."tenant_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at") || jsonb_build_object('provider', v_row."provider", 'paymentReference', v_row."reference");
    end if;
  end if;
  if v_row."status" <> 'succeeded' or v_row."reference" is null then
    raise exception 'only a succeeded payment can be refunded' using errcode = 'PT409', hint = 'PAYMENT_NOT_REFUNDABLE';
  end if;
  v_left := v_row."captured" - v_row."refunded" - coalesce((select sum(y."amount") from "better_supabase"."payment_refunds" y
    where y."payment_id" = v_row."id" and y."status" = 'pending'), 0);
  v_amount := coalesce(open_payment_refund.amount, v_left);
  if v_amount <= 0 or v_amount > v_left then
    raise exception 'a refund is more than zero and at most what is left to refund' using errcode = '22023', hint = 'PAYMENT_REFUND_INVALID';
  end if;
  insert into "better_supabase"."payment_refunds" ("tenant_id", "payment_id", "idempotency_key", "amount", "currency", "reason", "created_by")
  values (v_row."tenant_id", v_row."id", coalesce(open_payment_refund.idempotency_key, gen_random_uuid()::text), v_amount,
    v_row."currency", left(nullif(trim(open_payment_refund.reason), ''), 1000), auth.uid())
  returning * into v_refund;
  null;
  return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."tenant_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at") || jsonb_build_object('provider', v_row."provider", 'paymentReference', v_row."reference");
end;
$$;
revoke execute on function "better_supabase"."open_payment_refund"(uuid, bigint, text, text) from public, anon;
grant execute on function "better_supabase"."open_payment_refund"(uuid, bigint, text, text) to authenticated, service_role;

-- Mirrors the provider's answer for a refund: its reference (set once) and
-- status. A finished refund keeps its status. A succeeded refund adds to the
-- payment's refunded amount and, when the payment was recorded on an invoice
-- or an order, is recorded there too. Internal.
create or replace function "better_supabase"."payment_refund_apply"(refund_id uuid, reference text, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_refund "better_supabase"."payment_refunds"%rowtype;
  v_old "better_supabase"."payment_refunds"%rowtype;
  v_row "better_supabase"."payments"%rowtype;
  v_status text := case payment_refund_apply.status when 'canceled' then 'cancelled' else payment_refund_apply.status end;
  v_settle boolean;
begin
  select * into v_old from "better_supabase"."payment_refunds" x where x."id" = payment_refund_apply.refund_id for update;
  if not found then
    raise exception 'no such refund' using errcode = 'P0002', hint = 'PAYMENT_REFUND_NOT_FOUND';
  end if;
  if v_status not in ('pending', 'succeeded', 'failed', 'cancelled') then
    raise exception 'unknown refund status' using errcode = '22023', hint = 'PAYMENT_STATUS_INVALID';
  end if;
  if payment_refund_apply.reference is not null and v_old."reference" is not null and v_old."reference" <> payment_refund_apply.reference then
    raise exception 'the refund already has another provider reference' using errcode = 'PT409', hint = 'PAYMENT_REFERENCE_CONFLICT';
  end if;
  if v_old."status" <> 'pending' then
    v_status := v_old."status";
  end if;
  update "better_supabase"."payment_refunds" x set "reference" = coalesce(x."reference", nullif(trim(payment_refund_apply.reference), '')),
    "status" = v_status, "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_refund;
  select * into v_row from "better_supabase"."payments" x where x."id" = v_refund."payment_id" for update;
  if v_refund."status" = 'succeeded' then
    update "better_supabase"."payments" x set "refunded" = least(x."captured", greatest(x."refunded", (select coalesce(sum(y."amount"), 0)
      from "better_supabase"."payment_refunds" y where y."payment_id" = x."id" and y."status" = 'succeeded'))), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  if v_refund."status" is distinct from v_old."status" then
    if v_refund."status" = 'succeeded' then
      null;
    elsif v_refund."status" in ('failed', 'cancelled') then
      null;
    end if;
  end if;
  if v_refund."status" = 'succeeded' and v_refund."settled_at" is null and v_row."settled_at" is not null and coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_settle := false;
    if v_settle then
      update "better_supabase"."payment_refunds" x set "settled_at" = now() where x."id" = v_refund."id" returning * into v_refund;
    end if;
  end if;
  return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."tenant_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at");
end;
$$;
revoke execute on function "better_supabase"."payment_refund_apply"(uuid, text, text) from public, anon, authenticated;

create or replace function "better_supabase"."sync_payment_refund"(refund_id uuid, reference text, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."payment_refunds" x where x."id" = sync_payment_refund.refund_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'payments.write'), false)) then
    raise exception 'no such refund' using errcode = 'P0002', hint = 'PAYMENT_REFUND_NOT_FOUND';
  end if;
  return "better_supabase"."payment_refund_apply"(sync_payment_refund.refund_id, sync_payment_refund.reference, sync_payment_refund.status);
end;
$$;
revoke execute on function "better_supabase"."sync_payment_refund"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."sync_payment_refund"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."list_payment_refunds"(payment_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."payments"%rowtype;
begin
  select * into v_row from "better_supabase"."payments" x where x."id" = list_payment_refunds.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.read'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'paymentId', x."payment_id",
      'reference', x."reference", 'idempotencyKey', x."idempotency_key", 'amount', x."amount"::text,
      'currency', x."currency", 'status', x."status", 'reason', x."reason",
      'settledAt', x."settled_at", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") order by x."created_at", x."id")
    from "better_supabase"."payment_refunds" x where x."payment_id" = v_row."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_refunds"(uuid) from public, anon;
grant execute on function "better_supabase"."list_payment_refunds"(uuid) to authenticated, service_role;

-- The tenant's disputes, newest first, optionally of one status.
create or replace function "better_supabase"."list_payment_disputes"(tenant uuid, status text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_disputes.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'paymentId', x."payment_id",
      'reference', x."reference", 'amount', x."amount"::text, 'currency', x."currency",
      'status', x."status", 'reason', x."reason", 'evidenceDueAt', x."evidence_due_at",
      'closedAt', x."closed_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id")
    from "better_supabase"."payment_disputes" x where x."tenant_id" = list_payment_disputes.tenant
      and (list_payment_disputes.status is null or x."status" = list_payment_disputes.status)), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_disputes"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_payment_disputes"(uuid, text) to authenticated, service_role;

-- The tenant's payouts, newest first, optionally of one status.
create or replace function "better_supabase"."list_payment_payouts"(tenant uuid, status text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_payouts.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'tenantId', x."tenant_id", 'accountId', x."account_id", 'provider', x."provider", 'reference', x."reference", 'amount', x."amount", 'currency', x."currency", 'status', x."status", 'arrivalDate', x."arrival_date", 'failureCode', x."failure_code", 'failureReason', x."failure_reason", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id")
    from "better_supabase"."payment_payouts" x where x."tenant_id" = list_payment_payouts.tenant
      and (list_payment_payouts.status is null or x."status" = list_payment_payouts.status)), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_payouts"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_payment_payouts"(uuid, text) to authenticated, service_role;

-- Saves a payment method the provider holds for a payer (a registered
-- subject). method: { reference, type, customer, brand, last4, expires
-- (YYYY-MM), mandateReference, mandateStatus, isDefault }. Only references and
-- display fields: never a card number. The same provider reference updates.
create or replace function "better_supabase"."save_payment_method"(tenant uuid, payer_type text, payer_id text, provider text, method jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_method jsonb := coalesce(save_payment_method.method, '{}'::jsonb);
  v_row "better_supabase"."payment_methods"%rowtype;
  v_old "better_supabase"."payment_methods"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_payment_method.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if save_payment_method.payer_type is null or save_payment_method.payer_id is null
    or not false then
    raise exception 'the payer is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  if coalesce(trim(save_payment_method.provider), '') = '' or coalesce(trim(v_method ->> 'reference'), '') = ''
    or coalesce(v_method ->> 'type', '') !~ '^[a-z][a-z0-9_]{0,39}$' then
    raise exception 'a method has a provider, the provider''s reference and a type' using errcode = '22023', hint = 'PAYMENT_METHOD_INVALID';
  end if;
  if coalesce(v_method ->> 'last4', '0000') !~ '^[0-9A-Za-z]{4}$' or coalesce(v_method ->> 'expires', '2000-01') !~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
    or coalesce(v_method ->> 'mandateStatus', 'active') not in ('pending', 'active', 'inactive') then
    raise exception 'last4 is four characters, expires is YYYY-MM and a mandate is pending, active or inactive' using errcode = '22023', hint = 'PAYMENT_METHOD_INVALID';
  end if;
  select * into v_old from "better_supabase"."payment_methods" x
    where x."provider" = save_payment_method.provider and x."reference" = v_method ->> 'reference' for update;
  if found and (v_old."tenant_id" is distinct from save_payment_method.tenant or v_old."payer_type" is distinct from save_payment_method.payer_type
    or v_old."payer_id" is distinct from save_payment_method.payer_id) then
    raise exception 'this payment method is saved for another payer' using errcode = 'PT409', hint = 'PAYMENT_METHOD_TAKEN';
  end if;
  v_default := coalesce((v_method ->> 'isDefault')::boolean, v_old."is_default", false);
  if v_default then
    update "better_supabase"."payment_methods" x set "is_default" = false, "updated_at" = now()
      where x."tenant_id" = save_payment_method.tenant and x."payer_type" = save_payment_method.payer_type
        and x."payer_id" = save_payment_method.payer_id and x."is_default" and x."reference" <> v_method ->> 'reference';
  end if;
  insert into "better_supabase"."payment_methods" as x ("tenant_id", "payer_type", "payer_id", "provider", "customer", "reference", "type",
    "brand", "last4", "expires", "mandate_reference", "mandate_status", "is_default", "created_by")
  values (save_payment_method.tenant, save_payment_method.payer_type, save_payment_method.payer_id, save_payment_method.provider,
    nullif(trim(v_method ->> 'customer'), ''), v_method ->> 'reference', v_method ->> 'type', nullif(trim(v_method ->> 'brand'), ''),
    v_method ->> 'last4', v_method ->> 'expires', nullif(trim(v_method ->> 'mandateReference'), ''), v_method ->> 'mandateStatus', v_default, auth.uid())
  on conflict ("provider", "reference") do update set
    "customer" = excluded."customer", "type" = excluded."type", "brand" = excluded."brand",
    "last4" = excluded."last4", "expires" = excluded."expires",
    "mandate_reference" = excluded."mandate_reference", "mandate_status" = excluded."mandate_status",
    "is_default" = excluded."is_default", "updated_at" = now()
  returning * into v_row;
  if v_old."id" is null then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'customer', v_row."customer",
      'reference', v_row."reference", 'type', v_row."type", 'brand', v_row."brand", 'last4', v_row."last4",
      'expires', v_row."expires", 'mandateReference', v_row."mandate_reference", 'mandateStatus', v_row."mandate_status",
      'isDefault', v_row."is_default", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."save_payment_method"(uuid, text, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."save_payment_method"(uuid, text, text, text, jsonb) to authenticated, service_role;

-- A tenant's saved methods, of one payer when payer_type and payer_id are set.
create or replace function "better_supabase"."list_payment_methods"(tenant uuid, payer_type text default null, payer_id text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_methods.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'payerType', x."payer_type",
      'payerId', x."payer_id", 'provider', x."provider", 'customer', x."customer",
      'reference', x."reference", 'type', x."type", 'brand', x."brand", 'last4', x."last4",
      'expires', x."expires", 'mandateReference', x."mandate_reference", 'mandateStatus', x."mandate_status",
      'isDefault', x."is_default", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."is_default" desc, x."created_at", x."id")
    from "better_supabase"."payment_methods" x where x."tenant_id" = list_payment_methods.tenant
      and (list_payment_methods.payer_type is null or x."payer_type" = list_payment_methods.payer_type)
      and (list_payment_methods.payer_id is null or x."payer_id" = list_payment_methods.payer_id)), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_methods"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_payment_methods"(uuid, text, text) to authenticated, service_role;

-- Forgets a saved method. Detaching it at the provider is the caller's step.
create or replace function "better_supabase"."delete_payment_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_methods"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_methods" x where x."id" = delete_payment_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment method you can change' using errcode = 'P0002', hint = 'PAYMENT_METHOD_NOT_FOUND';
  end if;
  delete from "better_supabase"."payment_methods" x where x."id" = v_row."id";
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'customer', v_row."customer",
      'reference', v_row."reference", 'type', v_row."type", 'brand', v_row."brand", 'last4', v_row."last4",
      'expires', v_row."expires", 'mandateReference', v_row."mandate_reference", 'mandateStatus', v_row."mandate_status",
      'isDefault', v_row."is_default", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."delete_payment_method"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_payment_method"(uuid) to authenticated, service_role;

-- Applies one provider webhook event, once per provider and event id: a
-- redelivery returns outcome duplicate and changes nothing. event: { id,
-- type, paymentId (the provider's), reference (the payment's id, which the
-- provider carries back), amount (minor units), refundId, failureCode,
-- failureReason, dispute: { id, status, reason, amount, evidenceDueAt },
-- account: { id, status, capabilities } }. Types: payment.requires_action,
-- payment.processing, payment.authorized, payment.succeeded,
-- payment.failed, payment.canceled, refund.succeeded, refund.failed,
-- dispute.created, dispute.updated, dispute.closed and account.updated;
-- others are ignored. Service role only: the webhook inbox worker calls it.
create or replace function "better_supabase"."apply_payment_event"(provider text, event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id text := apply_payment_event.event ->> 'id';
  v_type text := apply_payment_event.event ->> 'type';
  v_row "better_supabase"."payments"%rowtype;
  v_refund "better_supabase"."payment_refunds"%rowtype;
  v_dispute "better_supabase"."payment_disputes"%rowtype;
  v_old_dispute "better_supabase"."payment_disputes"%rowtype;
  v_account "better_supabase"."payment_accounts"%rowtype;
  v_old_account "better_supabase"."payment_accounts"%rowtype;
  v_method "better_supabase"."payment_methods"%rowtype;
  v_payout "better_supabase"."payment_payouts"%rowtype;
  v_account_ref text := nullif(trim(apply_payment_event.event ->> 'accountId'), '');
  v_amount bigint;
  v_outcome text := 'applied';
  v_result jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role applies provider events' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if coalesce(trim(apply_payment_event.provider), '') = '' or coalesce(v_id, '') = '' or coalesce(v_type, '') = '' then
    raise exception 'an event has a provider, an id and a type' using errcode = '22023', hint = 'PAYMENT_EVENT_INVALID';
  end if;
  begin
    v_amount := (apply_payment_event.event ->> 'amount')::bigint;
  exception
    when invalid_text_representation or numeric_value_out_of_range then
      raise exception 'amount is whole minor units' using errcode = '22023', hint = 'PAYMENT_EVENT_INVALID';
  end;
  insert into "better_supabase"."payment_provider_events" ("provider", "event_id", "type", "outcome")
  values (apply_payment_event.provider, v_id, v_type, 'applied')
  on conflict do nothing;
  if not found then
    return jsonb_build_object('outcome', 'duplicate', 'eventId', v_id, 'type', v_type);
  end if;

  if v_type = 'account.updated' then
    select * into v_old_account from "better_supabase"."payment_accounts" x
      where x."provider" = apply_payment_event.provider and x."reference" = apply_payment_event.event -> 'account' ->> 'id' for update;
    if not found then
      v_outcome := 'ignored';
    else
      update "better_supabase"."payment_accounts" x set
        "status" = case when apply_payment_event.event -> 'account' ->> 'status' in ('pending', 'active', 'restricted', 'disabled')
          then apply_payment_event.event -> 'account' ->> 'status' else x."status" end,
        "capabilities" = case when jsonb_typeof(apply_payment_event.event -> 'account' -> 'capabilities') = 'object'
          then apply_payment_event.event -> 'account' -> 'capabilities' else x."capabilities" end,
        "updated_at" = now()
      where x."id" = v_old_account."id"
      returning * into v_account;
      if v_account."status" is distinct from v_old_account."status" or v_account."capabilities" is distinct from v_old_account."capabilities" then
        null;
      end if;
      v_result := jsonb_build_object('id', v_account."id", 'organizationId', v_account."tenant_id", 'provider', v_account."provider",
      'reference', v_account."reference", 'status', v_account."status", 'capabilities', v_account."capabilities",
      'isDefault', v_account."is_default", 'credentialRef', v_account."credential_ref",
      'createdAt', v_account."created_at", 'updatedAt', v_account."updated_at");
    end if;
  elsif v_type = 'mandate.updated' and coalesce(apply_payment_event.event -> 'mandate' ->> 'status', '') in ('pending', 'active', 'inactive') then
    if v_account_ref is not null then
      select * into v_account from "better_supabase"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."reference" = v_account_ref;
    end if;
    update "better_supabase"."payment_methods" x set
      "mandate_reference" = coalesce(nullif(trim(apply_payment_event.event -> 'mandate' ->> 'reference'), ''), x."mandate_reference"),
      "mandate_status" = apply_payment_event.event -> 'mandate' ->> 'status',
      "updated_at" = now()
    where x."provider" = apply_payment_event.provider
      and (v_account_ref is null or x."tenant_id" = v_account."tenant_id")
      and (
        (coalesce(apply_payment_event.event -> 'mandate' ->> 'reference', '') <> '' and x."mandate_reference" = apply_payment_event.event -> 'mandate' ->> 'reference')
        or (coalesce(apply_payment_event.event -> 'mandate' ->> 'paymentMethodId', '') <> '' and x."reference" = apply_payment_event.event -> 'mandate' ->> 'paymentMethodId')
      )
    returning * into v_method;
    if found then
      v_result := jsonb_build_object('id', v_method."id", 'organizationId', v_method."tenant_id", 'payerType', v_method."payer_type",
      'payerId', v_method."payer_id", 'provider', v_method."provider", 'customer', v_method."customer",
      'reference', v_method."reference", 'type', v_method."type", 'brand', v_method."brand", 'last4', v_method."last4",
      'expires', v_method."expires", 'mandateReference', v_method."mandate_reference", 'mandateStatus', v_method."mandate_status",
      'isDefault', v_method."is_default", 'createdAt', v_method."created_at", 'updatedAt', v_method."updated_at");
    else
      v_outcome := 'ignored';
    end if;
  elsif v_type in ('payout.created', 'payout.updated', 'payout.paid', 'payout.failed', 'payout.canceled')
    and coalesce(apply_payment_event.event -> 'payout' ->> 'id', '') <> '' then
    if v_account_ref is not null then
      select * into v_account from "better_supabase"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."reference" = v_account_ref;
    else
      select * into v_account from "better_supabase"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."is_default"
        order by x."created_at" limit 1;
    end if;
    if v_account."id" is null then
      v_outcome := 'ignored';
    else
      insert into "better_supabase"."payment_payouts" as x ("tenant_id", "account_id", "provider", "reference", "amount", "currency", "status", "arrival_date", "failure_code", "failure_reason")
      values (
        v_account."tenant_id",
        v_account."id",
        apply_payment_event.provider,
        apply_payment_event.event -> 'payout' ->> 'id',
        coalesce((apply_payment_event.event -> 'payout' ->> 'amount')::bigint, v_amount, 0),
        coalesce(nullif(upper(trim(apply_payment_event.event -> 'payout' ->> 'currency')), ''), 'EUR'),
        case apply_payment_event.event -> 'payout' ->> 'status'
          when 'canceled' then 'cancelled'
          when 'cancelled' then 'cancelled'
          when 'in_transit' then 'in_transit'
          when 'paid' then 'paid'
          when 'failed' then 'failed'
          else 'pending' end,
        (apply_payment_event.event -> 'payout' ->> 'arrivalDate')::date,
        left(nullif(trim(apply_payment_event.event -> 'payout' ->> 'failureCode'), ''), 100),
        left(nullif(trim(apply_payment_event.event -> 'payout' ->> 'failureReason'), ''), 1000)
      )
      on conflict ("provider", "reference") do update set
        "amount" = excluded."amount",
        "currency" = excluded."currency",
        "status" = case when x."status" in ('paid', 'failed', 'cancelled') then x."status" else excluded."status" end,
        "arrival_date" = coalesce(excluded."arrival_date", x."arrival_date"),
        "failure_code" = coalesce(excluded."failure_code", x."failure_code"),
        "failure_reason" = coalesce(excluded."failure_reason", x."failure_reason"),
        "updated_at" = now()
      returning * into v_payout;
      if v_type = 'payout.created' then
        null;
      elsif v_type = 'payout.updated' then
        null;
      elsif v_type = 'payout.paid' then
        null;
      elsif v_type = 'payout.failed' then
        null;
      elsif v_type = 'payout.canceled' then
        null;
      end if;
      v_result := jsonb_build_object('id', v_payout."id", 'tenantId', v_payout."tenant_id", 'accountId', v_payout."account_id", 'provider', v_payout."provider", 'reference', v_payout."reference", 'amount', v_payout."amount", 'currency', v_payout."currency", 'status', v_payout."status", 'arrivalDate', v_payout."arrival_date", 'failureCode', v_payout."failure_code", 'failureReason', v_payout."failure_reason", 'createdAt', v_payout."created_at", 'updatedAt', v_payout."updated_at");
    end if;
  else
    select * into v_row from "better_supabase"."payments" x
      where x."provider" = apply_payment_event.provider and x."reference" = apply_payment_event.event ->> 'paymentId'
        and (v_account_ref is null or exists (select 1 from "better_supabase"."payment_accounts" a where a."id" = x."account_id" and a."reference" = v_account_ref));
    if not found and coalesce(apply_payment_event.event ->> 'reference', '') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      select * into v_row from "better_supabase"."payments" x
        where x."id" = (apply_payment_event.event ->> 'reference')::uuid and x."provider" = apply_payment_event.provider
          and (x."reference" is null or x."reference" = apply_payment_event.event ->> 'paymentId')
          and (v_account_ref is null or exists (select 1 from "better_supabase"."payment_accounts" a where a."id" = x."account_id" and a."reference" = v_account_ref));
    end if;
    if v_row."id" is null then
      v_outcome := 'ignored';
    elsif v_type in ('payment.requires_action', 'payment.processing', 'payment.authorized', 'payment.succeeded', 'payment.failed', 'payment.canceled') then
      v_result := "better_supabase"."payment_apply"(v_row."id", apply_payment_event.event ->> 'paymentId', substr(v_type, 9),
        case when v_type = 'payment.succeeded' then v_amount end, null,
        apply_payment_event.event ->> 'failureCode', apply_payment_event.event ->> 'failureReason');
    elsif v_type in ('refund.pending', 'refund.succeeded', 'refund.failed', 'refund.canceled') and coalesce(apply_payment_event.event ->> 'refundId', '') <> '' then
      v_refund := null;
      select * into v_refund from "better_supabase"."payment_refunds" x
        where x."payment_id" = v_row."id" and x."reference" = apply_payment_event.event ->> 'refundId' for update;
      if v_refund."id" is null then
        -- Reconcile webhook-before-response races: bind an open pending refund
        -- row that has not stored its provider reference yet.
        select * into v_refund from "better_supabase"."payment_refunds" x
          where x."payment_id" = v_row."id" and x."reference" is null
            and x."status" = 'pending' and (v_amount is null or x."amount" = v_amount)
          order by x."created_at", x."id" limit 1 for update;
      end if;
      if v_refund."id" is null then
        -- A refund made at the provider, such as from its dashboard.
        if coalesce(v_amount, 0) <= 0 then
          v_outcome := 'ignored';
        else
          insert into "better_supabase"."payment_refunds" ("tenant_id", "payment_id", "reference", "idempotency_key", "amount", "currency")
          values (v_row."tenant_id", v_row."id", apply_payment_event.event ->> 'refundId',
            left(apply_payment_event.provider || ':' || (apply_payment_event.event ->> 'refundId'), 255), v_amount, v_row."currency")
          returning * into v_refund;
          null;
        end if;
      end if;
      if v_outcome = 'applied' then
        v_result := "better_supabase"."payment_refund_apply"(v_refund."id", apply_payment_event.event ->> 'refundId', substr(v_type, 8));
      end if;
    elsif v_type in ('dispute.created', 'dispute.updated', 'dispute.closed') and coalesce(apply_payment_event.event -> 'dispute' ->> 'id', '') <> '' then
      select * into v_old_dispute from "better_supabase"."payment_disputes" x
        where x."payment_id" = v_row."id" and x."reference" = apply_payment_event.event -> 'dispute' ->> 'id' for update;
      insert into "better_supabase"."payment_disputes" as x ("tenant_id", "payment_id", "reference", "amount", "currency", "status", "reason", "evidence_due_at", "closed_at")
      values (v_row."tenant_id", v_row."id", apply_payment_event.event -> 'dispute' ->> 'id',
        coalesce(v_amount, v_row."captured"), v_row."currency",
        case when apply_payment_event.event -> 'dispute' ->> 'status' in ('needs_response', 'under_review', 'won', 'lost')
          then apply_payment_event.event -> 'dispute' ->> 'status' else 'needs_response' end,
        left(apply_payment_event.event -> 'dispute' ->> 'reason', 100),
        (apply_payment_event.event -> 'dispute' ->> 'evidenceDueAt')::timestamptz,
        case when apply_payment_event.event -> 'dispute' ->> 'status' in ('won', 'lost') then now() end)
      on conflict ("payment_id", "reference") do update set
        "status" = case when x."status" in ('won', 'lost') then x."status" else excluded."status" end,
        "amount" = excluded."amount",
        "reason" = coalesce(excluded."reason", x."reason"),
        "evidence_due_at" = coalesce(excluded."evidence_due_at", x."evidence_due_at"),
        "closed_at" = coalesce(x."closed_at", excluded."closed_at"),
        "updated_at" = now()
      returning * into v_dispute;
      if v_old_dispute."id" is null then
        null;
      end if;
      if v_dispute."status" in ('won', 'lost') and v_old_dispute."status" is distinct from v_dispute."status" then
        null;
      elsif v_old_dispute."id" is not null and v_old_dispute."status" is distinct from v_dispute."status" then
        null;
      end if;
      v_result := jsonb_build_object('id', v_dispute."id", 'organizationId', v_dispute."tenant_id", 'paymentId', v_dispute."payment_id",
      'reference', v_dispute."reference", 'amount', v_dispute."amount"::text, 'currency', v_dispute."currency",
      'status', v_dispute."status", 'reason', v_dispute."reason", 'evidenceDueAt', v_dispute."evidence_due_at",
      'closedAt', v_dispute."closed_at", 'createdAt', v_dispute."created_at", 'updatedAt', v_dispute."updated_at");
    else
      v_outcome := 'ignored';
    end if;
  end if;
  update "better_supabase"."payment_provider_events" x set "outcome" = v_outcome, "payment_id" = v_row."id"
  where x."provider" = apply_payment_event.provider and x."event_id" = v_id;
  return jsonb_build_object('outcome', v_outcome, 'eventId', v_id, 'type', v_type, 'paymentId', v_row."id", 'result', v_result);
end;
$$;
revoke execute on function "better_supabase"."apply_payment_event"(text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."apply_payment_event"(text, jsonb) to service_role;

-- Saves a SEPA mandate for a payer (a registered subject). mandate:
-- { reference (default MND- and 16 characters), scheme (sepa_core, the
-- default, or sepa_b2b), signedOn (default today), debtorName, debtorIban,
-- debtorBic, oneOff, provider, activated (default false: the mandate waits for
-- its first online payment, see link_payment_mandate), retryAfterDays (3),
-- retryMaxAttempts (3) }. The reference is unique per tenant; saving the same
-- reference again for the same payer and account returns the mandate saved first.
-- @bsb-human-only
create or replace function "better_supabase"."create_payment_mandate"(tenant uuid, payer_type text, payer_id text, mandate jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_mandate jsonb := coalesce(create_payment_mandate.mandate, '{}'::jsonb);
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_reference text := coalesce(nullif(trim(v_mandate ->> 'reference'), ''), 'MND-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16)));
  v_iban text := upper(regexp_replace(coalesce(v_mandate ->> 'debtorIban', ''), '\s', '', 'g'));
  v_bic text := nullif(upper(trim(v_mandate ->> 'debtorBic')), '');
  v_signed date;
  v_after integer;
  v_max integer;
  v_active boolean := coalesce((v_mandate ->> 'activated')::boolean, false);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_payment_mandate.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if create_payment_mandate.payer_type is null or create_payment_mandate.payer_id is null
    or not false then
    raise exception 'the payer is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  begin
    v_signed := coalesce((v_mandate ->> 'signedOn')::date, current_date);
    v_after := coalesce((v_mandate ->> 'retryAfterDays')::integer, 3);
    v_max := coalesce((v_mandate ->> 'retryMaxAttempts')::integer, 3);
  exception
    when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
      raise exception 'signedOn is a date and the retry numbers are whole numbers' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end;
  if v_signed > current_date then
    raise exception 'a mandate is signed on or before today' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  if v_after < 1 or v_after > 60 or v_max < 0 or v_max > 10 then
    raise exception 'retryAfterDays is 1 to 60 and retryMaxAttempts 0 to 10' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  if coalesce(v_mandate ->> 'scheme', 'sepa_core') not in ('sepa_core', 'sepa_b2b')
    or v_iban !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$' or coalesce(trim(v_mandate ->> 'debtorName'), '') = ''
    or length(trim(v_mandate ->> 'debtorName')) > 70
    or (v_bic is not null and v_bic !~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$')
    or length(v_reference) > 35 or v_reference !~ '^[A-Za-z0-9/?:().,''+-]+$' or v_reference ~ '^/|/$|//' then
    raise exception 'a mandate has a scheme, a reference of at most 35 SEPA characters, the debtor''s name and a valid IBAN' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  begin
    insert into "better_supabase"."payment_mandates" ("tenant_id", "payer_type", "payer_id", "provider", "reference", "scheme",
      "signed_on", "debtor_name", "debtor_iban", "debtor_bic", "one_off", "status", "activated_at",
      "retry_after_days", "retry_max_attempts", "created_by")
    values (create_payment_mandate.tenant, create_payment_mandate.payer_type, create_payment_mandate.payer_id,
      nullif(trim(v_mandate ->> 'provider'), ''), v_reference, coalesce(v_mandate ->> 'scheme', 'sepa_core'),
      v_signed, trim(v_mandate ->> 'debtorName'), v_iban, v_bic, coalesce((v_mandate ->> 'oneOff')::boolean, false),
      case when v_active then 'active' else 'pending' end, case when v_active then now() end,
      v_after, v_max, auth.uid())
    returning * into v_row;
  exception
    when unique_violation then
      -- The same reference for the same payer and account is the same mandate.
      select * into v_row from "better_supabase"."payment_mandates" y
        where y."tenant_id" = create_payment_mandate.tenant and y."reference" = v_reference
          and y."payer_type" = create_payment_mandate.payer_type and y."payer_id" = create_payment_mandate.payer_id
          and y."debtor_iban" = v_iban;
      if found then
        return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
      end if;
      raise exception 'this mandate reference is already used' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_TAKEN';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_payment_mandate"(uuid, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_payment_mandate"(uuid, text, text, jsonb) to authenticated, service_role;

-- Names the online payment that captures a pending mandate. The mandate turns
-- active when that payment succeeds, or at once when it already has.
create or replace function "better_supabase"."link_payment_mandate"(mandate_id uuid, payment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_payment "better_supabase"."payments"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = link_payment_mandate.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  select * into v_payment from "better_supabase"."payments" y where y."id" = link_payment_mandate.payment_id and y."tenant_id" = v_row."tenant_id";
  if not found then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'pending' then
    raise exception 'only a pending mandate waits for its first payment' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_PENDING';
  end if;
  if v_payment."status" in ('failed', 'cancelled') then
    raise exception 'the payment failed or was cancelled' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_PAYMENT_ENDED';
  end if;
  update "better_supabase"."payment_mandates" x set "capture_id" = v_payment."id",
    "provider" = coalesce(x."provider", v_payment."provider"),
    "status" = case when v_payment."status" = 'succeeded' then 'active' else x."status" end,
    "activated_at" = case when v_payment."status" = 'succeeded' then now() else x."activated_at" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'active' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."link_payment_mandate"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."link_payment_mandate"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_payment_mandate"(mandate_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
begin
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = get_payment_mandate.mandate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.read'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_payment_mandate"(uuid) from public, anon;
grant execute on function "better_supabase"."get_payment_mandate"(uuid) to authenticated, service_role;

-- A tenant's mandates, newest first. filters is { payerType, payerId, status,
-- retryDueOn (a date: the mandates whose retry is due on or before it),
-- requestDue (true: those that wait for a payment request), limit }.
create or replace function "better_supabase"."list_payment_mandates"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_payment_mandates.filters, '{}'::jsonb);
  v_due date;
  v_limit integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_mandates.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  begin
    v_due := (v_filters ->> 'retryDueOn')::date;
    v_limit := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  exception
    when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
      raise exception 'retryDueOn is a date and limit a whole number' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s."id", 'organizationId', s."tenant_id", 'payerType', s."payer_type",
      'payerId', s."payer_id", 'provider', s."provider", 'reference', s."reference",
      'scheme', s."scheme", 'signedOn', s."signed_on", 'debtorName', s."debtor_name",
      'debtorIban', s."debtor_iban", 'debtorBic', s."debtor_bic", 'oneOff', s."one_off",
      'status', s."status",
      'sequence', case when s."one_off" then 'OOFF' when s."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', s."collections", 'lastCollectedOn', s."last_collected_on", 'final', s."final",
      'firstPaymentId', s."capture_id", 'activatedAt', s."activated_at",
      'revokedOn', s."revoked_on", 'revokedReason', s."revoked_reason",
      'retryAfterDays', s."retry_after_days", 'retryMaxAttempts', s."retry_max_attempts",
      'retryAttempts', s."retry_attempts", 'reversedOn', s."reversed_on",
      'nextRetryOn', s."next_retry_on", 'requestDue', s."request_due",
      'createdBy', s."created_by", 'createdAt', s."created_at", 'updatedAt', s."updated_at") order by s."created_at" desc, s."id")
    from (select * from "better_supabase"."payment_mandates" x
      where x."tenant_id" = list_payment_mandates.tenant
        and (v_filters ->> 'payerType' is null or x."payer_type" = v_filters ->> 'payerType')
        and (v_filters ->> 'payerId' is null or x."payer_id" = v_filters ->> 'payerId')
        and (v_filters ->> 'status' is null or x."status" = v_filters ->> 'status')
        and (v_due is null or (x."next_retry_on" is not null and x."next_retry_on" <= v_due))
        and (coalesce((v_filters ->> 'requestDue')::boolean, false) = false or x."request_due")
      order by x."created_at" desc, x."id"
      limit v_limit) s), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_mandates"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_payment_mandates"(uuid, jsonb) to authenticated, service_role;

-- Revokes a mandate from a day on (default today): no collection on or after
-- it, and no retry. A revoked or completed mandate is a conflict.
create or replace function "better_supabase"."revoke_payment_mandate"(mandate_id uuid, revoked_on date default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = revoke_payment_mandate.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."status" in ('revoked', 'completed') then
    raise exception 'the mandate is already revoked or completed' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_ENDED';
  end if;
  update "better_supabase"."payment_mandates" x set "status" = 'revoked', "revoked_on" = coalesce(revoke_payment_mandate.revoked_on, current_date),
    "revoked_reason" = left(nullif(trim(revoke_payment_mandate.reason), ''), 1000),
    "next_retry_on" = null, "request_due" = false, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."revoke_payment_mandate"(uuid, date, text) from public, anon;
grant execute on function "better_supabase"."revoke_payment_mandate"(uuid, date, text) to authenticated, service_role;

-- Counts a collection under an active mandate, as directDebitBatch does once
-- the bank accepts the file: the next sequence is RCUR, or the mandate
-- completes on a one-off or a final collection. A collection made while a
-- retry waits is that retry; any other collection starts the retry count over.
create or replace function "better_supabase"."record_payment_mandate_collection"(mandate_id uuid, collected_on date default null, final boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_on date := coalesce(record_payment_mandate_collection.collected_on, current_date);
  v_retry boolean;
  v_end boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = record_payment_mandate_collection.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' or (v_row."revoked_on" is not null and v_row."revoked_on" <= v_on) then
    raise exception 'only an active mandate can be collected' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_ACTIVE';
  end if;
  v_retry := v_row."next_retry_on" is not null or v_row."request_due";
  v_end := v_row."one_off" or coalesce(record_payment_mandate_collection.final, false);
  update "better_supabase"."payment_mandates" x set "collections" = x."collections" + 1, "last_collected_on" = v_on,
    "final" = v_end and not x."one_off", "status" = case when v_end then 'completed' else x."status" end,
    "retry_attempts" = case when v_retry then x."retry_attempts" else 0 end,
    "next_retry_on" = null, "request_due" = false, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."record_payment_mandate_collection"(uuid, date, boolean) from public, anon;
grant execute on function "better_supabase"."record_payment_mandate_collection"(uuid, date, boolean) to authenticated, service_role;

-- A collection came back (a storno). While retryable is true, the mandate is
-- active and fewer than retry_max_attempts retries were made, the next try is
-- retry_after_days after reversed_on (next_retry_on). Past that, or for a
-- reason a retry can't fix (retryable false: no mandate, closed account),
-- request_due is set: the payer is asked to pay online instead.
create or replace function "better_supabase"."reverse_payment_mandate_collection"(mandate_id uuid, reversed_on date default null, retryable boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_on date := coalesce(reverse_payment_mandate_collection.reversed_on, current_date);
  v_retry boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = reverse_payment_mandate_collection.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."collections" = 0 then
    raise exception 'nothing was collected under this mandate' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_COLLECTED';
  end if;
  v_retry := coalesce(reverse_payment_mandate_collection.retryable, true) and v_row."status" = 'active'
    and v_row."retry_attempts" < v_row."retry_max_attempts";
  update "better_supabase"."payment_mandates" x set "reversed_on" = v_on,
    "retry_attempts" = case when v_retry then x."retry_attempts" + 1 else x."retry_attempts" end,
    "next_retry_on" = case when v_retry then v_on + x."retry_after_days" end,
    "request_due" = not v_retry, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."reverse_payment_mandate_collection"(uuid, date, boolean) from public, anon;
grant execute on function "better_supabase"."reverse_payment_mandate_collection"(uuid, date, boolean) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."payment_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_refunds" as restrictive
  for select to public
  using (
    "tenant_id" in (select better_supabase.member_organization_ids())
    or ("tenant_id" in (select better_supabase.tenant_ids_with('payments.read')))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_refunds" as restrictive
  for insert to public
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_update on "better_supabase"."payment_refunds" as restrictive
  for update to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()))
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_refunds" as restrictive
  for delete to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_select on "better_supabase"."payment_disputes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_disputes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_disputes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_disputes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_payouts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_payouts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_payouts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_payouts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_methods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_methods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_methods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_methods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_mandates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_mandates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_mandates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_mandates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."payment_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_refunds"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_disputes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_payouts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_mandates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_193_payments.sql
-- better-supabase module: payments
-- @bsb-block-data payments
-- @bsb-hash sha256:c0d648cddf98b9fb8583b47f4b3623eb0479d7d58bb7c2b9083c38089ce573d5
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('payments', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_193_payments.sql
-- better-supabase module: payments
-- @bsb-block payments@1 managed
-- @bsb-hash sha256:5b818f63b73a698cf40c203b8bba80919e4fa6d106fb4406a0a262a076705d46
-- Provider payments over any payable record (an invoice, an order, a booking): each tenant's provider accounts such as Stripe Connect, payments with an idempotency key in bigint minor units mirroring the provider's status, refunds, disputes, saved methods and provider mandates as references only, SEPA mandates kept per payer with their sequence, revocation and a retry policy after a reversal, and provider webhooks applied once per event id. A payment that succeeds on an invoice or an order is recorded by that block.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Payments: provider payments over any payable record. A tenant's provider
-- accounts (Stripe Connect), payments bound to a record with an idempotency
-- key and a mirror of the provider's status, refunds, disputes, saved methods
-- and mandates as provider references, and provider webhooks applied once.
-- A payment that succeeds on an invoice or an order is recorded there.

-- A tenant's account with a payment provider, such as a Stripe Connect
-- account. reference is the provider's account id, never a key: a tenant's
-- own API key lives in the credentials block and credential_ref names it.
create table "better_supabase"."payment_accounts" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "provider" text not null constraint bsb_payment_accounts_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "reference" text not null constraint bsb_payment_accounts_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "status" text not null default 'pending' constraint bsb_payment_accounts_status_check check ("status" in ('pending', 'active', 'restricted', 'disabled')),
  -- The provider's capabilities, such as { "card_payments": "active" }.
  "capabilities" jsonb not null default '{}'::jsonb,
  "is_default" boolean not null default false,
  "credential_ref" text,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("provider", "reference")
);
create index "payment_accounts_tenant_idx" on "better_supabase"."payment_accounts" ("org_id", "provider");
create unique index "payment_accounts_default_idx" on "better_supabase"."payment_accounts" ("org_id", "provider") where "is_default";
alter table "better_supabase"."payment_accounts" enable row level security;
revoke all on "better_supabase"."payment_accounts" from public, anon, authenticated;
grant select on "better_supabase"."payment_accounts" to authenticated;
grant all on "better_supabase"."payment_accounts" to service_role;
create policy bsb_payment_accounts_read on "better_supabase"."payment_accounts"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A payment for a payable record (subject_type, subject_id): an invoice, an
-- order, a booking or any registered subject. A mirror of the provider's
-- payment: reference is its id, and status, captured and refunded follow its
-- webhooks. Money is minor units (ADR 0037). The client secret is never
-- stored.
create table "better_supabase"."payments" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "account_id" uuid references "better_supabase"."payment_accounts" ("id") on delete restrict,
  "provider" text not null constraint bsb_payments_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "reference" text constraint bsb_payments_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 255),
  "idempotency_key" text not null constraint bsb_payments_idempotency_key_check check (length("idempotency_key") >= 1 and length("idempotency_key") <= 255),
  "amount" bigint not null constraint bsb_payments_amount_check check ("amount" > 0),
  "currency" char(3) not null constraint bsb_payments_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "captured" bigint not null default 0 constraint bsb_payments_captured_check check ("captured" >= 0),
  "refunded" bigint not null default 0 constraint bsb_payments_refunded_check check ("refunded" >= 0),
  "status" text not null default 'requires_action' constraint bsb_payments_status_check check ("status" in ('requires_action', 'processing', 'authorized', 'succeeded', 'failed', 'cancelled')),
  "capture_method" text not null default 'automatic' constraint bsb_payments_capture_method_check check ("capture_method" in ('automatic', 'manual')),
  "customer" text constraint bsb_payments_customer_check check ("customer" is null or length("customer") <= 255),
  "failure_code" text constraint bsb_payments_failure_code_check check ("failure_code" is null or length("failure_code") <= 100),
  "failure_reason" text constraint bsb_payments_failure_reason_check check ("failure_reason" is null or length("failure_reason") <= 100),
  "description" text constraint bsb_payments_description_check check ("description" is null or length("description") <= 1000),
  "metadata" jsonb not null default '{}'::jsonb,
  -- When the payable's own block recorded the payment (an invoice payment,
  -- an order's paid total).
  "settled_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "idempotency_key"),
  constraint bsb_payments_check check ("refunded" <= "captured")
);
create unique index "payments_reference_idx" on "better_supabase"."payments" ("provider", "reference") where "reference" is not null;
create index "payments_subject_idx" on "better_supabase"."payments" ("org_id", "subject_type", "subject_id");
create index "payments_tenant_idx" on "better_supabase"."payments" ("org_id", "status", "created_at" desc);
create index "payments_account_idx" on "better_supabase"."payments" ("account_id") where "account_id" is not null;
alter table "better_supabase"."payments" enable row level security;
revoke all on "better_supabase"."payments" from public, anon, authenticated;
grant select on "better_supabase"."payments" to authenticated;
grant all on "better_supabase"."payments" to service_role;
create policy bsb_payments_read on "better_supabase"."payments"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A refund of a payment. reference is the provider's refund id.
create table "better_supabase"."payment_refunds" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "payment_id" uuid not null references "better_supabase"."payments" ("id") on delete cascade,
  "reference" text constraint bsb_payment_refunds_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 255),
  "idempotency_key" text not null constraint bsb_payment_refunds_idempotency_key_check check (length("idempotency_key") >= 1 and length("idempotency_key") <= 255),
  "amount" bigint not null constraint bsb_payment_refunds_amount_check check ("amount" > 0),
  "currency" char(3) not null constraint bsb_payment_refunds_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'pending' constraint bsb_payment_refunds_status_check check ("status" in ('pending', 'succeeded', 'failed', 'cancelled')),
  "reason" text constraint bsb_payment_refunds_reason_check check ("reason" is null or length("reason") <= 1000),
  "settled_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "idempotency_key")
);
create unique index "payment_refunds_reference_idx" on "better_supabase"."payment_refunds" ("payment_id", "reference") where "reference" is not null;
create index "payment_refunds_parent_idx" on "better_supabase"."payment_refunds" ("payment_id");
alter table "better_supabase"."payment_refunds" enable row level security;
revoke all on "better_supabase"."payment_refunds" from public, anon, authenticated;
grant select on "better_supabase"."payment_refunds" to authenticated;
grant all on "better_supabase"."payment_refunds" to service_role;
create policy bsb_payment_refunds_read on "better_supabase"."payment_refunds"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A dispute (chargeback) the payer opened with their bank. reference is the
-- provider's dispute id.
create table "better_supabase"."payment_disputes" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "payment_id" uuid not null references "better_supabase"."payments" ("id") on delete cascade,
  "reference" text not null constraint bsb_payment_disputes_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "amount" bigint not null constraint bsb_payment_disputes_amount_check check ("amount" >= 0),
  "currency" char(3) not null constraint bsb_payment_disputes_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'needs_response' constraint bsb_payment_disputes_status_check check ("status" in ('needs_response', 'under_review', 'won', 'lost')),
  "reason" text constraint bsb_payment_disputes_reason_check check ("reason" is null or length("reason") <= 100),
  "evidence_due_at" timestamptz,
  "closed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("payment_id", "reference")
);
create index "payment_disputes_tenant_idx" on "better_supabase"."payment_disputes" ("org_id", "status");
alter table "better_supabase"."payment_disputes" enable row level security;
revoke all on "better_supabase"."payment_disputes" from public, anon, authenticated;
grant select on "better_supabase"."payment_disputes" to authenticated;
grant all on "better_supabase"."payment_disputes" to service_role;
create policy bsb_payment_disputes_read on "better_supabase"."payment_disputes"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A payment method saved with the provider for a payer (a registered
-- subject): only the provider's reference and what a list shows (brand, last
-- four digits, expiry) and, for a debit, its mandate. Never card data.
create table "better_supabase"."payment_methods" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "payer_type" text not null,
  "payer_id" text not null,
  "provider" text not null constraint bsb_payment_methods_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "customer" text constraint bsb_payment_methods_customer_check check ("customer" is null or length("customer") <= 255),
  "reference" text not null constraint bsb_payment_methods_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "type" text not null constraint bsb_payment_methods_type_check check ("type" ~ '^[a-z][a-z0-9_]{0,39}$'),
  "brand" text constraint bsb_payment_methods_brand_check check ("brand" is null or length("brand") <= 40),
  "last4" text constraint bsb_payment_methods_last4_check check ("last4" is null or "last4" ~ '^[0-9A-Za-z]{4}$'),
  "expires" text constraint bsb_payment_methods_expires_check check ("expires" is null or "expires" ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  "mandate_reference" text constraint bsb_payment_methods_mandate_reference_check check ("mandate_reference" is null or length("mandate_reference") <= 255),
  "mandate_status" text constraint bsb_payment_methods_mandate_status_check check ("mandate_status" is null or "mandate_status" in ('pending', 'active', 'inactive')),
  "is_default" boolean not null default false,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("provider", "reference")
);
create index "payment_methods_payer_idx" on "better_supabase"."payment_methods" ("org_id", "payer_type", "payer_id");
create unique index "payment_methods_default_idx" on "better_supabase"."payment_methods" ("org_id", "payer_type", "payer_id") where "is_default";
alter table "better_supabase"."payment_methods" enable row level security;
revoke all on "better_supabase"."payment_methods" from public, anon, authenticated;
grant select on "better_supabase"."payment_methods" to authenticated;
grant all on "better_supabase"."payment_methods" to service_role;
create policy bsb_payment_methods_read on "better_supabase"."payment_methods"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- Provider webhook events applied once: a redelivered event id changes
-- nothing. Only the service role reads it.
create table "better_supabase"."payment_provider_events" (
  "provider" text not null,
  "event_id" text not null constraint bsb_payment_provider_events_event_id_check check (length("event_id") >= 1 and length("event_id") <= 255),
  "type" text not null,
  "payment_id" uuid references "better_supabase"."payments" ("id") on delete cascade,
  "outcome" text not null constraint bsb_payment_provider_events_outcome_check check ("outcome" in ('applied', 'ignored')),
  "received_at" timestamptz not null default now(),
  primary key ("provider", "event_id")
);
create index "payment_provider_events_target_idx" on "better_supabase"."payment_provider_events" ("payment_id") where "payment_id" is not null;
alter table "better_supabase"."payment_provider_events" enable row level security;
revoke all on "better_supabase"."payment_provider_events" from public, anon, authenticated;
grant all on "better_supabase"."payment_provider_events" to service_role;

-- Provider payouts to a tenant's bank account (stored from payout.* webhooks;
-- bank-feed matching is handled separately by the outbound/banking layer).
create table "better_supabase"."payment_payouts" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "account_id" uuid references "better_supabase"."payment_accounts" ("id") on delete set null,
  "provider" text not null constraint bsb_payment_payouts_provider_check check (length("provider") >= 1 and length("provider") <= 40),
  "reference" text not null constraint bsb_payment_payouts_reference_check check (length("reference") >= 1 and length("reference") <= 255),
  "amount" bigint not null,
  "currency" char(3) not null constraint bsb_payment_payouts_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'pending' constraint bsb_payment_payouts_status_check check ("status" in ('pending', 'in_transit', 'paid', 'failed', 'cancelled')),
  "arrival_date" date,
  "failure_code" text constraint bsb_payment_payouts_failure_code_check check ("failure_code" is null or length("failure_code") <= 100),
  "failure_reason" text constraint bsb_payment_payouts_failure_reason_check check ("failure_reason" is null or length("failure_reason") <= 1000),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("provider", "reference")
);
create index "payment_payouts_tenant_idx" on "better_supabase"."payment_payouts" ("org_id", "status", "created_at" desc);
create index "payment_payouts_account_idx" on "better_supabase"."payment_payouts" ("account_id");
alter table "better_supabase"."payment_payouts" enable row level security;
revoke all on "better_supabase"."payment_payouts" from public, anon, authenticated;
grant select on "better_supabase"."payment_payouts" to authenticated;
grant all on "better_supabase"."payment_payouts" to service_role;
create policy bsb_payment_payouts_read on "better_supabase"."payment_payouts"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- A SEPA direct debit mandate the tenant keeps for a payer (a registered
-- subject): the unique mandate reference (MndtId), the day the debtor signed,
-- the debtor's account, how many collections were made under it, and its
-- revocation. capture_id is the small online payment that captured it:
-- the mandate is pending until that payment succeeds. The retry columns hold
-- the policy after a reversal (storno): retry_after_days days after it, at
-- most retry_max_attempts times, then request_due asks for a payment request.
create table "better_supabase"."payment_mandates" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "payer_type" text not null,
  "payer_id" text not null,
  "provider" text constraint bsb_payment_mandates_provider_check check ("provider" is null or length("provider") >= 1 and length("provider") <= 40),
  "reference" text not null constraint bsb_payment_mandates_reference_check check (length("reference") >= 1 and length("reference") <= 35
    and "reference" ~ '^[A-Za-z0-9/?:().,''+-]+$' and "reference" !~ '^/|/$|//'),
  "scheme" text not null default 'sepa_core' constraint bsb_payment_mandates_scheme_check check ("scheme" in ('sepa_core', 'sepa_b2b')),
  "signed_on" date not null,
  "debtor_name" text not null constraint bsb_payment_mandates_debtor_name_check check (length("debtor_name") >= 1 and length("debtor_name") <= 70),
  "debtor_iban" text not null constraint bsb_payment_mandates_debtor_iban_check check ("debtor_iban" ~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'),
  "debtor_bic" text constraint bsb_payment_mandates_debtor_bic_check check ("debtor_bic" is null or "debtor_bic" ~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$'),
  "one_off" boolean not null default false,
  "status" text not null default 'pending' constraint bsb_payment_mandates_status_check check ("status" in ('pending', 'active', 'revoked', 'completed')),
  "collections" integer not null default 0 constraint bsb_payment_mandates_collections_check check ("collections" >= 0),
  "last_collected_on" date,
  "final" boolean not null default false,
  "capture_id" uuid references "better_supabase"."payments" ("id") on delete set null,
  "activated_at" timestamptz,
  "revoked_on" date,
  "revoked_reason" text constraint bsb_payment_mandates_revoked_reason_check check ("revoked_reason" is null or length("revoked_reason") <= 1000),
  "retry_after_days" integer not null default 3 constraint bsb_payment_mandates_retry_after_days_check check ("retry_after_days" >= 1 and "retry_after_days" <= 60),
  "retry_max_attempts" integer not null default 3 constraint bsb_payment_mandates_retry_max_attempts_check check ("retry_max_attempts" >= 0 and "retry_max_attempts" <= 10),
  "retry_attempts" integer not null default 0 constraint bsb_payment_mandates_retry_attempts_check check ("retry_attempts" >= 0),
  "reversed_on" date,
  "next_retry_on" date,
  "request_due" boolean not null default false,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "reference")
);
create index "payment_mandates_payer_idx" on "better_supabase"."payment_mandates" ("org_id", "payer_type", "payer_id");
create index "payment_mandates_retry_idx" on "better_supabase"."payment_mandates" ("org_id", "next_retry_on") where "next_retry_on" is not null;
create index "payment_mandates_capture_idx" on "better_supabase"."payment_mandates" ("capture_id") where "capture_id" is not null;
alter table "better_supabase"."payment_mandates" enable row level security;
revoke all on "better_supabase"."payment_mandates" from public, anon, authenticated;
grant select on "better_supabase"."payment_mandates" to authenticated;
grant all on "better_supabase"."payment_mandates" to service_role;
create policy bsb_payment_mandates_read on "better_supabase"."payment_mandates"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))));

-- Connects or updates a tenant's provider account, such as a Stripe Connect
-- account: reference is the provider's account id, credential_ref names a
-- key in the credentials block for a tenant that brings its own. The first
-- account of a provider, or one with is_default, is the one payments use.
create or replace function "better_supabase"."save_payment_account"(tenant uuid, provider text, reference text, status text default 'pending',
  capabilities jsonb default null, is_default boolean default null, credential_ref text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_accounts"%rowtype;
  v_old "better_supabase"."payment_accounts"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_payment_account.tenant, 'payments.manage'), false)) then
    raise exception 'not allowed to manage payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if coalesce(trim(save_payment_account.provider), '') = '' or coalesce(trim(save_payment_account.reference), '') = '' then
    raise exception 'an account has a provider and the provider''s account id' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  if coalesce(save_payment_account.status, 'pending') not in ('pending', 'active', 'restricted', 'disabled') then
    raise exception 'status is pending, active, restricted or disabled' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  if save_payment_account.capabilities is not null and jsonb_typeof(save_payment_account.capabilities) <> 'object' then
    raise exception 'capabilities is an object' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
  end if;
  select * into v_old from "better_supabase"."payment_accounts" x
    where x."provider" = save_payment_account.provider and x."reference" = save_payment_account.reference
    for update;
  if found and v_old."org_id" is distinct from save_payment_account.tenant then
    raise exception 'this provider account belongs to another organization' using errcode = 'PT409', hint = 'PAYMENT_ACCOUNT_TAKEN';
  end if;
  v_default := coalesce(save_payment_account.is_default, v_old."is_default", not exists (
    select 1 from "better_supabase"."payment_accounts" y where y."org_id" = save_payment_account.tenant and y."provider" = save_payment_account.provider and y."is_default"));
  if v_default then
    update "better_supabase"."payment_accounts" x set "is_default" = false, "updated_at" = now()
      where x."org_id" = save_payment_account.tenant and x."provider" = save_payment_account.provider
        and x."is_default" and x."reference" <> save_payment_account.reference;
  end if;
  insert into "better_supabase"."payment_accounts" as x ("org_id", "provider", "reference", "status", "capabilities", "is_default", "credential_ref")
  values (save_payment_account.tenant, save_payment_account.provider, save_payment_account.reference, coalesce(save_payment_account.status, 'pending'),
    coalesce(save_payment_account.capabilities, '{}'::jsonb), v_default, nullif(trim(save_payment_account.credential_ref), ''))
  on conflict ("provider", "reference") do update set
    "status" = excluded."status",
    "capabilities" = coalesce(save_payment_account.capabilities, x."capabilities"),
    "is_default" = excluded."is_default",
    "credential_ref" = coalesce(excluded."credential_ref", x."credential_ref"),
    "updated_at" = now()
  returning * into v_row;
  if v_old."id" is null then
    null;
  elsif v_old."status" is distinct from v_row."status" or v_old."capabilities" is distinct from v_row."capabilities"
    or v_old."is_default" is distinct from v_row."is_default" or v_old."credential_ref" is distinct from v_row."credential_ref" then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'provider', v_row."provider",
      'reference', v_row."reference", 'status', v_row."status", 'capabilities', v_row."capabilities",
      'isDefault', v_row."is_default", 'credentialRef', v_row."credential_ref",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."save_payment_account"(uuid, text, text, text, jsonb, boolean, text) from public, anon;
grant execute on function "better_supabase"."save_payment_account"(uuid, text, text, text, jsonb, boolean, text) to authenticated, service_role;

-- The tenant's provider accounts, the default ones first.
create or replace function "better_supabase"."list_payment_accounts"(tenant uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_accounts.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'provider', x."provider",
      'reference', x."reference", 'status', x."status", 'capabilities', x."capabilities",
      'isDefault', x."is_default", 'credentialRef', x."credential_ref",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."is_default" desc, x."created_at")
    from "better_supabase"."payment_accounts" x where x."org_id" = list_payment_accounts.tenant), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_accounts"(uuid) from public, anon;
grant execute on function "better_supabase"."list_payment_accounts"(uuid) to authenticated, service_role;

-- Opens a payment of amount (minor units) in currency for the payable record
-- subject_type/subject_id. The same idempotency_key returns the payment it
-- opened first, and refuses one for another record or amount. The account is
-- account_id, else the tenant's default account of the provider, else none
-- (the platform's own account). The TypeScript client then creates the
-- provider's payment and calls sync_payment.

create or replace function "better_supabase"."open_payment"(tenant uuid, subject_type text, subject_id text, amount bigint, currency text,
  idempotency_key text, provider text, account_id uuid default null, capture_method text default 'automatic',
  customer text default null, description text default null, metadata jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payments"%rowtype;
  v_account uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_payment.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if open_payment.amount is null or open_payment.amount <= 0 then
    raise exception 'an amount is more than zero minor units' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if open_payment.currency is null or open_payment.currency !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if coalesce(trim(open_payment.idempotency_key), '') = '' or length(open_payment.idempotency_key) > 255 then
    raise exception 'a payment has an idempotency key of 1 to 255 characters' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if coalesce(trim(open_payment.provider), '') = '' then
    raise exception 'a payment names its provider' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if coalesce(open_payment.capture_method, 'automatic') not in ('automatic', 'manual') then
    raise exception 'capture_method is automatic or manual' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if open_payment.metadata is not null and jsonb_typeof(open_payment.metadata) <> 'object' then
    raise exception 'metadata is an object' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select * into v_row from "better_supabase"."payments" x
    where x."org_id" = open_payment.tenant and x."idempotency_key" = open_payment.idempotency_key;
  if found then
    if v_row."subject_type" is distinct from open_payment.subject_type or v_row."subject_id" is distinct from open_payment.subject_id
      or v_row."amount" is distinct from open_payment.amount or v_row."currency" is distinct from open_payment.currency
      or v_row."provider" is distinct from open_payment.provider then
      raise exception 'this idempotency key opened a payment for another record or amount' using errcode = 'PT409', hint = 'PAYMENT_IDEMPOTENCY_CONFLICT';
    end if;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  if open_payment.subject_type is null or open_payment.subject_id is null
    or not false then
    raise exception 'the payable record is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  if open_payment.account_id is not null then
    select x."id" into v_account from "better_supabase"."payment_accounts" x
      where x."id" = open_payment.account_id and x."org_id" = open_payment.tenant
        and x."provider" = open_payment.provider and x."status" <> 'disabled';
    if v_account is null then
      raise exception 'the account is unknown, disabled or of another provider' using errcode = '22023', hint = 'PAYMENT_ACCOUNT_INVALID';
    end if;
  else
    select x."id" into v_account from "better_supabase"."payment_accounts" x
      where x."org_id" = open_payment.tenant and x."provider" = open_payment.provider
        and x."is_default" and x."status" <> 'disabled';
  end if;
  insert into "better_supabase"."payments" ("org_id", "subject_type", "subject_id", "account_id", "provider", "idempotency_key",
    "amount", "currency", "capture_method", "customer", "description", "metadata", "created_by")
  values (open_payment.tenant, open_payment.subject_type, open_payment.subject_id, v_account, open_payment.provider, open_payment.idempotency_key,
    open_payment.amount, open_payment.currency, coalesce(open_payment.capture_method, 'automatic'), nullif(trim(open_payment.customer), ''),
    nullif(trim(open_payment.description), ''), coalesce(open_payment.metadata, '{}'::jsonb), auth.uid())
  returning * into v_row;
  
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."open_payment"(uuid, text, text, bigint, text, text, text, uuid, text, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."open_payment"(uuid, text, text, bigint, text, text, text, uuid, text, text, text, jsonb) to authenticated, service_role;

-- Mirrors what the provider reports for payment_id: its reference (set once),
-- status, captured and refunded amounts and why it failed. A succeeded or
-- cancelled payment keeps its status against a late event, and amounts only
-- grow. A succeeded payment on an invoice or an order is recorded there, once,
-- when the service role applies it. Internal: sync_payment and
-- apply_payment_event call it.
create or replace function "better_supabase"."payment_apply"(payment_id uuid, reference text, status text, captured bigint,
  refunded bigint, failure_code text, failure_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payments"%rowtype;
  v_old "better_supabase"."payments"%rowtype;
  v_status text := case payment_apply.status when 'canceled' then 'cancelled' else payment_apply.status end;
  v_captured bigint;
  v_refunded bigint;
  v_settle boolean;
  v_mandate "better_supabase"."payment_mandates"%rowtype;
begin
  select * into v_old from "better_supabase"."payments" x where x."id" = payment_apply.payment_id for update;
  if not found then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if v_status is not null and v_status not in ('requires_action', 'processing', 'authorized', 'succeeded', 'failed', 'cancelled') then
    raise exception 'unknown payment status' using errcode = '22023', hint = 'PAYMENT_STATUS_INVALID';
  end if;
  if payment_apply.reference is not null and v_old."reference" is not null and v_old."reference" <> payment_apply.reference then
    raise exception 'the payment already has another provider reference' using errcode = 'PT409', hint = 'PAYMENT_REFERENCE_CONFLICT';
  end if;
  if coalesce(payment_apply.captured, 0) < 0 or coalesce(payment_apply.refunded, 0) < 0 or payment_apply.captured > v_old."amount" then
    raise exception 'captured is zero up to the amount, and refunded zero or more' using errcode = '22023', hint = 'PAYMENT_AMOUNT_INVALID';
  end if;
  if v_old."status" in ('succeeded', 'cancelled') or v_status is null then
    v_status := v_old."status";
  end if;
  -- Amounts only grow. A succeeded payment without a captured amount
  -- captured all of it.
  v_captured := greatest(v_old."captured", coalesce(payment_apply.captured,
    case when v_status = 'succeeded' then v_old."amount" else 0 end));
  v_refunded := least(v_captured, greatest(v_old."refunded", coalesce(payment_apply.refunded, 0)));
  update "better_supabase"."payments" x set
    "reference" = coalesce(x."reference", nullif(trim(payment_apply.reference), '')),
    "status" = v_status,
    "captured" = v_captured,
    "refunded" = v_refunded,
    "failure_code" = case when v_status = 'failed' then left(payment_apply.failure_code, 100) when v_status = 'succeeded' then null else x."failure_code" end,
    "failure_reason" = case when v_status = 'failed' then left(payment_apply.failure_reason, 100) when v_status = 'succeeded' then null else x."failure_reason" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  if v_row."status" is distinct from v_old."status" then
    case v_row."status"
      when 'authorized' then
        null;
      when 'succeeded' then
        null;
      when 'failed' then
        null;
      when 'cancelled' then
        null;
      else
        null;
    end case;
  end if;
  if v_row."status" = 'succeeded' and v_old."status" is distinct from 'succeeded' then
    select * into v_mandate from "better_supabase"."payment_mandates" m
      where m."capture_id" = v_row."id" and m."status" = 'pending' for update;
    if found then
      update "better_supabase"."payment_mandates" m set "status" = 'active', "activated_at" = now(), "updated_at" = now()
        where m."id" = v_mandate."id"
        returning * into v_mandate;
      null;
    end if;
  end if;
  if v_row."status" = 'succeeded' and v_row."settled_at" is null and v_row."captured" > 0 and coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_settle := false;
    if v_settle then
      update "better_supabase"."payments" x set "settled_at" = now() where x."id" = v_row."id" returning * into v_row;
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('changed', v_row."status" is distinct from v_old."status");
end;
$$;
revoke execute on function "better_supabase"."payment_apply"(uuid, text, text, bigint, bigint, text, text) from public, anon, authenticated;

-- What the provider answered for a payment the caller opened: its reference,
-- status and amounts. Takes payments.write.
create or replace function "better_supabase"."sync_payment"(payment_id uuid, reference text, status text, captured bigint default null,
  refunded bigint default null, failure_code text default null, failure_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  select x."org_id" into v_tenant from "better_supabase"."payments" x where x."id" = sync_payment.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'payments.write'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return "better_supabase"."payment_apply"(sync_payment.payment_id, sync_payment.reference, sync_payment.status, sync_payment.captured,
    sync_payment.refunded, sync_payment.failure_code, sync_payment.failure_reason);
end;
$$;
revoke execute on function "better_supabase"."sync_payment"(uuid, text, text, bigint, bigint, text, text) from public, anon;
grant execute on function "better_supabase"."sync_payment"(uuid, text, text, bigint, bigint, text, text) to authenticated, service_role;

create or replace function "better_supabase"."get_payment"(payment_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."payments"%rowtype;
begin
  select * into v_row from "better_supabase"."payments" x where x."id" = get_payment.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'payments.read'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id", 'accountId', v_row."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = v_row."account_id"),
      'provider', v_row."provider", 'reference', v_row."reference", 'idempotencyKey', v_row."idempotency_key",
      'amount', v_row."amount"::text, 'currency', v_row."currency", 'captured', v_row."captured"::text,
      'refunded', v_row."refunded"::text, 'status', v_row."status", 'captureMethod', v_row."capture_method",
      'customer', v_row."customer", 'failureCode', v_row."failure_code", 'failureReason', v_row."failure_reason",
      'description', v_row."description", 'metadata', v_row."metadata", 'settledAt', v_row."settled_at",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_payment"(uuid) from public, anon;
grant execute on function "better_supabase"."get_payment"(uuid) to authenticated, service_role;

-- Payments, latest first. filters is { status, provider, subjectType,
-- subjectId (each a value or a list), search (the provider reference or the
-- description), sort, direction, facet, count, limit, after, paged, total,
-- totalCap } (ADR 0749).
create or replace function "better_supabase"."list_payments"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_payments.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payments.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'provider') then
      raise exception 'facet is one of status, provider' using errcode = '22023', hint = 'PAYMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'provider' then (x."provider")::text end) as v
      from "better_supabase"."payments" x
      where x."org_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."payments" x
      where x."org_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."org_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."org_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."org_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'subjectType', x."subject_type",
      'subjectId', x."subject_id", 'accountId', x."account_id",
      'accountReference', (select y."reference" from "better_supabase"."payment_accounts" y where y."id" = x."account_id"),
      'provider', x."provider", 'reference', x."reference", 'idempotencyKey', x."idempotency_key",
      'amount', x."amount"::text, 'currency', x."currency", 'captured', x."captured"::text,
      'refunded', x."refunded"::text, 'status', x."status", 'captureMethod', x."capture_method",
      'customer', x."customer", 'failureCode', x."failure_code", 'failureReason', x."failure_reason",
      'description', x."description", 'metadata', x."metadata", 'settledAt', x."settled_at",
      'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payments" x
      where x."org_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."payments" x
      where x."org_id" = list_payments.tenant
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
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_payments"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_payments"(uuid, jsonb) to authenticated, service_role;

-- Opens a refund of a succeeded payment: amount null refunds what is left
-- after the refunds so far and those still pending. The same
-- idempotency_key returns the refund it opened first. The TypeScript client
-- then asks the provider and calls sync_payment_refund.
-- @bsb-human-only
create or replace function "better_supabase"."open_payment_refund"(payment_id uuid, amount bigint default null, reason text default null,
  idempotency_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payments"%rowtype;
  v_refund "better_supabase"."payment_refunds"%rowtype;
  v_left bigint;
  v_amount bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payments" x where x."id" = open_payment_refund.payment_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'payments.write'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if open_payment_refund.idempotency_key is not null then
    select * into v_refund from "better_supabase"."payment_refunds" x
      where x."org_id" = v_row."org_id" and x."idempotency_key" = open_payment_refund.idempotency_key;
    if found then
      if v_refund."payment_id" <> v_row."id" or (open_payment_refund.amount is not null and open_payment_refund.amount <> v_refund."amount") then
        raise exception 'this idempotency key opened a refund of another payment or amount' using errcode = 'PT409', hint = 'PAYMENT_IDEMPOTENCY_CONFLICT';
      end if;
      return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."org_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at") || jsonb_build_object('provider', v_row."provider", 'paymentReference', v_row."reference");
    end if;
  end if;
  if v_row."status" <> 'succeeded' or v_row."reference" is null then
    raise exception 'only a succeeded payment can be refunded' using errcode = 'PT409', hint = 'PAYMENT_NOT_REFUNDABLE';
  end if;
  v_left := v_row."captured" - v_row."refunded" - coalesce((select sum(y."amount") from "better_supabase"."payment_refunds" y
    where y."payment_id" = v_row."id" and y."status" = 'pending'), 0);
  v_amount := coalesce(open_payment_refund.amount, v_left);
  if v_amount <= 0 or v_amount > v_left then
    raise exception 'a refund is more than zero and at most what is left to refund' using errcode = '22023', hint = 'PAYMENT_REFUND_INVALID';
  end if;
  insert into "better_supabase"."payment_refunds" ("org_id", "payment_id", "idempotency_key", "amount", "currency", "reason", "created_by")
  values (v_row."org_id", v_row."id", coalesce(open_payment_refund.idempotency_key, gen_random_uuid()::text), v_amount,
    v_row."currency", left(nullif(trim(open_payment_refund.reason), ''), 1000), auth.uid())
  returning * into v_refund;
  null;
  return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."org_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at") || jsonb_build_object('provider', v_row."provider", 'paymentReference', v_row."reference");
end;
$$;
revoke execute on function "better_supabase"."open_payment_refund"(uuid, bigint, text, text) from public, anon;
grant execute on function "better_supabase"."open_payment_refund"(uuid, bigint, text, text) to authenticated, service_role;

-- Mirrors the provider's answer for a refund: its reference (set once) and
-- status. A finished refund keeps its status. A succeeded refund adds to the
-- payment's refunded amount and, when the payment was recorded on an invoice
-- or an order, is recorded there too. Internal.
create or replace function "better_supabase"."payment_refund_apply"(refund_id uuid, reference text, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_refund "better_supabase"."payment_refunds"%rowtype;
  v_old "better_supabase"."payment_refunds"%rowtype;
  v_row "better_supabase"."payments"%rowtype;
  v_status text := case payment_refund_apply.status when 'canceled' then 'cancelled' else payment_refund_apply.status end;
  v_settle boolean;
begin
  select * into v_old from "better_supabase"."payment_refunds" x where x."id" = payment_refund_apply.refund_id for update;
  if not found then
    raise exception 'no such refund' using errcode = 'P0002', hint = 'PAYMENT_REFUND_NOT_FOUND';
  end if;
  if v_status not in ('pending', 'succeeded', 'failed', 'cancelled') then
    raise exception 'unknown refund status' using errcode = '22023', hint = 'PAYMENT_STATUS_INVALID';
  end if;
  if payment_refund_apply.reference is not null and v_old."reference" is not null and v_old."reference" <> payment_refund_apply.reference then
    raise exception 'the refund already has another provider reference' using errcode = 'PT409', hint = 'PAYMENT_REFERENCE_CONFLICT';
  end if;
  if v_old."status" <> 'pending' then
    v_status := v_old."status";
  end if;
  update "better_supabase"."payment_refunds" x set "reference" = coalesce(x."reference", nullif(trim(payment_refund_apply.reference), '')),
    "status" = v_status, "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_refund;
  select * into v_row from "better_supabase"."payments" x where x."id" = v_refund."payment_id" for update;
  if v_refund."status" = 'succeeded' then
    update "better_supabase"."payments" x set "refunded" = least(x."captured", greatest(x."refunded", (select coalesce(sum(y."amount"), 0)
      from "better_supabase"."payment_refunds" y where y."payment_id" = x."id" and y."status" = 'succeeded'))), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  if v_refund."status" is distinct from v_old."status" then
    if v_refund."status" = 'succeeded' then
      null;
    elsif v_refund."status" in ('failed', 'cancelled') then
      null;
    end if;
  end if;
  if v_refund."status" = 'succeeded' and v_refund."settled_at" is null and v_row."settled_at" is not null and coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_settle := false;
    if v_settle then
      update "better_supabase"."payment_refunds" x set "settled_at" = now() where x."id" = v_refund."id" returning * into v_refund;
    end if;
  end if;
  return jsonb_build_object('id', v_refund."id", 'organizationId', v_refund."org_id", 'paymentId', v_refund."payment_id",
      'reference', v_refund."reference", 'idempotencyKey', v_refund."idempotency_key", 'amount', v_refund."amount"::text,
      'currency', v_refund."currency", 'status', v_refund."status", 'reason', v_refund."reason",
      'settledAt', v_refund."settled_at", 'createdBy', v_refund."created_by", 'createdAt', v_refund."created_at",
      'updatedAt', v_refund."updated_at");
end;
$$;
revoke execute on function "better_supabase"."payment_refund_apply"(uuid, text, text) from public, anon, authenticated;

create or replace function "better_supabase"."sync_payment_refund"(refund_id uuid, reference text, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  select x."org_id" into v_tenant from "better_supabase"."payment_refunds" x where x."id" = sync_payment_refund.refund_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'payments.write'), false)) then
    raise exception 'no such refund' using errcode = 'P0002', hint = 'PAYMENT_REFUND_NOT_FOUND';
  end if;
  return "better_supabase"."payment_refund_apply"(sync_payment_refund.refund_id, sync_payment_refund.reference, sync_payment_refund.status);
end;
$$;
revoke execute on function "better_supabase"."sync_payment_refund"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."sync_payment_refund"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."list_payment_refunds"(payment_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."payments"%rowtype;
begin
  select * into v_row from "better_supabase"."payments" x where x."id" = list_payment_refunds.payment_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'payments.read'), false)) then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'paymentId', x."payment_id",
      'reference', x."reference", 'idempotencyKey', x."idempotency_key", 'amount', x."amount"::text,
      'currency', x."currency", 'status', x."status", 'reason', x."reason",
      'settledAt', x."settled_at", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") order by x."created_at", x."id")
    from "better_supabase"."payment_refunds" x where x."payment_id" = v_row."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_refunds"(uuid) from public, anon;
grant execute on function "better_supabase"."list_payment_refunds"(uuid) to authenticated, service_role;

-- The tenant's disputes, newest first, optionally of one status.
create or replace function "better_supabase"."list_payment_disputes"(tenant uuid, status text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_disputes.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'paymentId', x."payment_id",
      'reference', x."reference", 'amount', x."amount"::text, 'currency', x."currency",
      'status', x."status", 'reason', x."reason", 'evidenceDueAt', x."evidence_due_at",
      'closedAt', x."closed_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id")
    from "better_supabase"."payment_disputes" x where x."org_id" = list_payment_disputes.tenant
      and (list_payment_disputes.status is null or x."status" = list_payment_disputes.status)), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_disputes"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_payment_disputes"(uuid, text) to authenticated, service_role;

-- The tenant's payouts, newest first, optionally of one status.
create or replace function "better_supabase"."list_payment_payouts"(tenant uuid, status text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_payouts.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'tenantId', x."org_id", 'accountId', x."account_id", 'provider', x."provider", 'reference', x."reference", 'amount', x."amount", 'currency', x."currency", 'status', x."status", 'arrivalDate', x."arrival_date", 'failureCode', x."failure_code", 'failureReason', x."failure_reason", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id")
    from "better_supabase"."payment_payouts" x where x."org_id" = list_payment_payouts.tenant
      and (list_payment_payouts.status is null or x."status" = list_payment_payouts.status)), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_payouts"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_payment_payouts"(uuid, text) to authenticated, service_role;

-- Saves a payment method the provider holds for a payer (a registered
-- subject). method: { reference, type, customer, brand, last4, expires
-- (YYYY-MM), mandateReference, mandateStatus, isDefault }. Only references and
-- display fields: never a card number. The same provider reference updates.
create or replace function "better_supabase"."save_payment_method"(tenant uuid, payer_type text, payer_id text, provider text, method jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_method jsonb := coalesce(save_payment_method.method, '{}'::jsonb);
  v_row "better_supabase"."payment_methods"%rowtype;
  v_old "better_supabase"."payment_methods"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_payment_method.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if save_payment_method.payer_type is null or save_payment_method.payer_id is null
    or not false then
    raise exception 'the payer is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  if coalesce(trim(save_payment_method.provider), '') = '' or coalesce(trim(v_method ->> 'reference'), '') = ''
    or coalesce(v_method ->> 'type', '') !~ '^[a-z][a-z0-9_]{0,39}$' then
    raise exception 'a method has a provider, the provider''s reference and a type' using errcode = '22023', hint = 'PAYMENT_METHOD_INVALID';
  end if;
  if coalesce(v_method ->> 'last4', '0000') !~ '^[0-9A-Za-z]{4}$' or coalesce(v_method ->> 'expires', '2000-01') !~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
    or coalesce(v_method ->> 'mandateStatus', 'active') not in ('pending', 'active', 'inactive') then
    raise exception 'last4 is four characters, expires is YYYY-MM and a mandate is pending, active or inactive' using errcode = '22023', hint = 'PAYMENT_METHOD_INVALID';
  end if;
  select * into v_old from "better_supabase"."payment_methods" x
    where x."provider" = save_payment_method.provider and x."reference" = v_method ->> 'reference' for update;
  if found and (v_old."org_id" is distinct from save_payment_method.tenant or v_old."payer_type" is distinct from save_payment_method.payer_type
    or v_old."payer_id" is distinct from save_payment_method.payer_id) then
    raise exception 'this payment method is saved for another payer' using errcode = 'PT409', hint = 'PAYMENT_METHOD_TAKEN';
  end if;
  v_default := coalesce((v_method ->> 'isDefault')::boolean, v_old."is_default", false);
  if v_default then
    update "better_supabase"."payment_methods" x set "is_default" = false, "updated_at" = now()
      where x."org_id" = save_payment_method.tenant and x."payer_type" = save_payment_method.payer_type
        and x."payer_id" = save_payment_method.payer_id and x."is_default" and x."reference" <> v_method ->> 'reference';
  end if;
  insert into "better_supabase"."payment_methods" as x ("org_id", "payer_type", "payer_id", "provider", "customer", "reference", "type",
    "brand", "last4", "expires", "mandate_reference", "mandate_status", "is_default", "created_by")
  values (save_payment_method.tenant, save_payment_method.payer_type, save_payment_method.payer_id, save_payment_method.provider,
    nullif(trim(v_method ->> 'customer'), ''), v_method ->> 'reference', v_method ->> 'type', nullif(trim(v_method ->> 'brand'), ''),
    v_method ->> 'last4', v_method ->> 'expires', nullif(trim(v_method ->> 'mandateReference'), ''), v_method ->> 'mandateStatus', v_default, auth.uid())
  on conflict ("provider", "reference") do update set
    "customer" = excluded."customer", "type" = excluded."type", "brand" = excluded."brand",
    "last4" = excluded."last4", "expires" = excluded."expires",
    "mandate_reference" = excluded."mandate_reference", "mandate_status" = excluded."mandate_status",
    "is_default" = excluded."is_default", "updated_at" = now()
  returning * into v_row;
  if v_old."id" is null then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'customer', v_row."customer",
      'reference', v_row."reference", 'type', v_row."type", 'brand', v_row."brand", 'last4', v_row."last4",
      'expires', v_row."expires", 'mandateReference', v_row."mandate_reference", 'mandateStatus', v_row."mandate_status",
      'isDefault', v_row."is_default", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."save_payment_method"(uuid, text, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."save_payment_method"(uuid, text, text, text, jsonb) to authenticated, service_role;

-- A tenant's saved methods, of one payer when payer_type and payer_id are set.
create or replace function "better_supabase"."list_payment_methods"(tenant uuid, payer_type text default null, payer_id text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_methods.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'payerType', x."payer_type",
      'payerId', x."payer_id", 'provider', x."provider", 'customer', x."customer",
      'reference', x."reference", 'type', x."type", 'brand', x."brand", 'last4', x."last4",
      'expires', x."expires", 'mandateReference', x."mandate_reference", 'mandateStatus', x."mandate_status",
      'isDefault', x."is_default", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."is_default" desc, x."created_at", x."id")
    from "better_supabase"."payment_methods" x where x."org_id" = list_payment_methods.tenant
      and (list_payment_methods.payer_type is null or x."payer_type" = list_payment_methods.payer_type)
      and (list_payment_methods.payer_id is null or x."payer_id" = list_payment_methods.payer_id)), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_methods"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_payment_methods"(uuid, text, text) to authenticated, service_role;

-- Forgets a saved method. Detaching it at the provider is the caller's step.
create or replace function "better_supabase"."delete_payment_method"(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_methods"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_methods" x where x."id" = delete_payment_method.method_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'payments.write'), false)) then
    raise exception 'no such payment method you can change' using errcode = 'P0002', hint = 'PAYMENT_METHOD_NOT_FOUND';
  end if;
  delete from "better_supabase"."payment_methods" x where x."id" = v_row."id";
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'customer', v_row."customer",
      'reference', v_row."reference", 'type', v_row."type", 'brand', v_row."brand", 'last4', v_row."last4",
      'expires', v_row."expires", 'mandateReference', v_row."mandate_reference", 'mandateStatus', v_row."mandate_status",
      'isDefault', v_row."is_default", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."delete_payment_method"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_payment_method"(uuid) to authenticated, service_role;

-- Applies one provider webhook event, once per provider and event id: a
-- redelivery returns outcome duplicate and changes nothing. event: { id,
-- type, paymentId (the provider's), reference (the payment's id, which the
-- provider carries back), amount (minor units), refundId, failureCode,
-- failureReason, dispute: { id, status, reason, amount, evidenceDueAt },
-- account: { id, status, capabilities } }. Types: payment.requires_action,
-- payment.processing, payment.authorized, payment.succeeded,
-- payment.failed, payment.canceled, refund.succeeded, refund.failed,
-- dispute.created, dispute.updated, dispute.closed and account.updated;
-- others are ignored. Service role only: the webhook inbox worker calls it.
create or replace function "better_supabase"."apply_payment_event"(provider text, event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id text := apply_payment_event.event ->> 'id';
  v_type text := apply_payment_event.event ->> 'type';
  v_row "better_supabase"."payments"%rowtype;
  v_refund "better_supabase"."payment_refunds"%rowtype;
  v_dispute "better_supabase"."payment_disputes"%rowtype;
  v_old_dispute "better_supabase"."payment_disputes"%rowtype;
  v_account "better_supabase"."payment_accounts"%rowtype;
  v_old_account "better_supabase"."payment_accounts"%rowtype;
  v_method "better_supabase"."payment_methods"%rowtype;
  v_payout "better_supabase"."payment_payouts"%rowtype;
  v_account_ref text := nullif(trim(apply_payment_event.event ->> 'accountId'), '');
  v_amount bigint;
  v_outcome text := 'applied';
  v_result jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role applies provider events' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if coalesce(trim(apply_payment_event.provider), '') = '' or coalesce(v_id, '') = '' or coalesce(v_type, '') = '' then
    raise exception 'an event has a provider, an id and a type' using errcode = '22023', hint = 'PAYMENT_EVENT_INVALID';
  end if;
  begin
    v_amount := (apply_payment_event.event ->> 'amount')::bigint;
  exception
    when invalid_text_representation or numeric_value_out_of_range then
      raise exception 'amount is whole minor units' using errcode = '22023', hint = 'PAYMENT_EVENT_INVALID';
  end;
  insert into "better_supabase"."payment_provider_events" ("provider", "event_id", "type", "outcome")
  values (apply_payment_event.provider, v_id, v_type, 'applied')
  on conflict do nothing;
  if not found then
    return jsonb_build_object('outcome', 'duplicate', 'eventId', v_id, 'type', v_type);
  end if;

  if v_type = 'account.updated' then
    select * into v_old_account from "better_supabase"."payment_accounts" x
      where x."provider" = apply_payment_event.provider and x."reference" = apply_payment_event.event -> 'account' ->> 'id' for update;
    if not found then
      v_outcome := 'ignored';
    else
      update "better_supabase"."payment_accounts" x set
        "status" = case when apply_payment_event.event -> 'account' ->> 'status' in ('pending', 'active', 'restricted', 'disabled')
          then apply_payment_event.event -> 'account' ->> 'status' else x."status" end,
        "capabilities" = case when jsonb_typeof(apply_payment_event.event -> 'account' -> 'capabilities') = 'object'
          then apply_payment_event.event -> 'account' -> 'capabilities' else x."capabilities" end,
        "updated_at" = now()
      where x."id" = v_old_account."id"
      returning * into v_account;
      if v_account."status" is distinct from v_old_account."status" or v_account."capabilities" is distinct from v_old_account."capabilities" then
        null;
      end if;
      v_result := jsonb_build_object('id', v_account."id", 'organizationId', v_account."org_id", 'provider', v_account."provider",
      'reference', v_account."reference", 'status', v_account."status", 'capabilities', v_account."capabilities",
      'isDefault', v_account."is_default", 'credentialRef', v_account."credential_ref",
      'createdAt', v_account."created_at", 'updatedAt', v_account."updated_at");
    end if;
  elsif v_type = 'mandate.updated' and coalesce(apply_payment_event.event -> 'mandate' ->> 'status', '') in ('pending', 'active', 'inactive') then
    if v_account_ref is not null then
      select * into v_account from "better_supabase"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."reference" = v_account_ref;
    end if;
    update "better_supabase"."payment_methods" x set
      "mandate_reference" = coalesce(nullif(trim(apply_payment_event.event -> 'mandate' ->> 'reference'), ''), x."mandate_reference"),
      "mandate_status" = apply_payment_event.event -> 'mandate' ->> 'status',
      "updated_at" = now()
    where x."provider" = apply_payment_event.provider
      and (v_account_ref is null or x."org_id" = v_account."org_id")
      and (
        (coalesce(apply_payment_event.event -> 'mandate' ->> 'reference', '') <> '' and x."mandate_reference" = apply_payment_event.event -> 'mandate' ->> 'reference')
        or (coalesce(apply_payment_event.event -> 'mandate' ->> 'paymentMethodId', '') <> '' and x."reference" = apply_payment_event.event -> 'mandate' ->> 'paymentMethodId')
      )
    returning * into v_method;
    if found then
      v_result := jsonb_build_object('id', v_method."id", 'organizationId', v_method."org_id", 'payerType', v_method."payer_type",
      'payerId', v_method."payer_id", 'provider', v_method."provider", 'customer', v_method."customer",
      'reference', v_method."reference", 'type', v_method."type", 'brand', v_method."brand", 'last4', v_method."last4",
      'expires', v_method."expires", 'mandateReference', v_method."mandate_reference", 'mandateStatus', v_method."mandate_status",
      'isDefault', v_method."is_default", 'createdAt', v_method."created_at", 'updatedAt', v_method."updated_at");
    else
      v_outcome := 'ignored';
    end if;
  elsif v_type in ('payout.created', 'payout.updated', 'payout.paid', 'payout.failed', 'payout.canceled')
    and coalesce(apply_payment_event.event -> 'payout' ->> 'id', '') <> '' then
    if v_account_ref is not null then
      select * into v_account from "better_supabase"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."reference" = v_account_ref;
    else
      select * into v_account from "better_supabase"."payment_accounts" x
        where x."provider" = apply_payment_event.provider and x."is_default"
        order by x."created_at" limit 1;
    end if;
    if v_account."id" is null then
      v_outcome := 'ignored';
    else
      insert into "better_supabase"."payment_payouts" as x ("org_id", "account_id", "provider", "reference", "amount", "currency", "status", "arrival_date", "failure_code", "failure_reason")
      values (
        v_account."org_id",
        v_account."id",
        apply_payment_event.provider,
        apply_payment_event.event -> 'payout' ->> 'id',
        coalesce((apply_payment_event.event -> 'payout' ->> 'amount')::bigint, v_amount, 0),
        coalesce(nullif(upper(trim(apply_payment_event.event -> 'payout' ->> 'currency')), ''), 'EUR'),
        case apply_payment_event.event -> 'payout' ->> 'status'
          when 'canceled' then 'cancelled'
          when 'cancelled' then 'cancelled'
          when 'in_transit' then 'in_transit'
          when 'paid' then 'paid'
          when 'failed' then 'failed'
          else 'pending' end,
        (apply_payment_event.event -> 'payout' ->> 'arrivalDate')::date,
        left(nullif(trim(apply_payment_event.event -> 'payout' ->> 'failureCode'), ''), 100),
        left(nullif(trim(apply_payment_event.event -> 'payout' ->> 'failureReason'), ''), 1000)
      )
      on conflict ("provider", "reference") do update set
        "amount" = excluded."amount",
        "currency" = excluded."currency",
        "status" = case when x."status" in ('paid', 'failed', 'cancelled') then x."status" else excluded."status" end,
        "arrival_date" = coalesce(excluded."arrival_date", x."arrival_date"),
        "failure_code" = coalesce(excluded."failure_code", x."failure_code"),
        "failure_reason" = coalesce(excluded."failure_reason", x."failure_reason"),
        "updated_at" = now()
      returning * into v_payout;
      if v_type = 'payout.created' then
        null;
      elsif v_type = 'payout.updated' then
        null;
      elsif v_type = 'payout.paid' then
        null;
      elsif v_type = 'payout.failed' then
        null;
      elsif v_type = 'payout.canceled' then
        null;
      end if;
      v_result := jsonb_build_object('id', v_payout."id", 'tenantId', v_payout."org_id", 'accountId', v_payout."account_id", 'provider', v_payout."provider", 'reference', v_payout."reference", 'amount', v_payout."amount", 'currency', v_payout."currency", 'status', v_payout."status", 'arrivalDate', v_payout."arrival_date", 'failureCode', v_payout."failure_code", 'failureReason', v_payout."failure_reason", 'createdAt', v_payout."created_at", 'updatedAt', v_payout."updated_at");
    end if;
  else
    select * into v_row from "better_supabase"."payments" x
      where x."provider" = apply_payment_event.provider and x."reference" = apply_payment_event.event ->> 'paymentId'
        and (v_account_ref is null or exists (select 1 from "better_supabase"."payment_accounts" a where a."id" = x."account_id" and a."reference" = v_account_ref));
    if not found and coalesce(apply_payment_event.event ->> 'reference', '') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      select * into v_row from "better_supabase"."payments" x
        where x."id" = (apply_payment_event.event ->> 'reference')::uuid and x."provider" = apply_payment_event.provider
          and (x."reference" is null or x."reference" = apply_payment_event.event ->> 'paymentId')
          and (v_account_ref is null or exists (select 1 from "better_supabase"."payment_accounts" a where a."id" = x."account_id" and a."reference" = v_account_ref));
    end if;
    if v_row."id" is null then
      v_outcome := 'ignored';
    elsif v_type in ('payment.requires_action', 'payment.processing', 'payment.authorized', 'payment.succeeded', 'payment.failed', 'payment.canceled') then
      v_result := "better_supabase"."payment_apply"(v_row."id", apply_payment_event.event ->> 'paymentId', substr(v_type, 9),
        case when v_type = 'payment.succeeded' then v_amount end, null,
        apply_payment_event.event ->> 'failureCode', apply_payment_event.event ->> 'failureReason');
    elsif v_type in ('refund.pending', 'refund.succeeded', 'refund.failed', 'refund.canceled') and coalesce(apply_payment_event.event ->> 'refundId', '') <> '' then
      v_refund := null;
      select * into v_refund from "better_supabase"."payment_refunds" x
        where x."payment_id" = v_row."id" and x."reference" = apply_payment_event.event ->> 'refundId' for update;
      if v_refund."id" is null then
        -- Reconcile webhook-before-response races: bind an open pending refund
        -- row that has not stored its provider reference yet.
        select * into v_refund from "better_supabase"."payment_refunds" x
          where x."payment_id" = v_row."id" and x."reference" is null
            and x."status" = 'pending' and (v_amount is null or x."amount" = v_amount)
          order by x."created_at", x."id" limit 1 for update;
      end if;
      if v_refund."id" is null then
        -- A refund made at the provider, such as from its dashboard.
        if coalesce(v_amount, 0) <= 0 then
          v_outcome := 'ignored';
        else
          insert into "better_supabase"."payment_refunds" ("org_id", "payment_id", "reference", "idempotency_key", "amount", "currency")
          values (v_row."org_id", v_row."id", apply_payment_event.event ->> 'refundId',
            left(apply_payment_event.provider || ':' || (apply_payment_event.event ->> 'refundId'), 255), v_amount, v_row."currency")
          returning * into v_refund;
          null;
        end if;
      end if;
      if v_outcome = 'applied' then
        v_result := "better_supabase"."payment_refund_apply"(v_refund."id", apply_payment_event.event ->> 'refundId', substr(v_type, 8));
      end if;
    elsif v_type in ('dispute.created', 'dispute.updated', 'dispute.closed') and coalesce(apply_payment_event.event -> 'dispute' ->> 'id', '') <> '' then
      select * into v_old_dispute from "better_supabase"."payment_disputes" x
        where x."payment_id" = v_row."id" and x."reference" = apply_payment_event.event -> 'dispute' ->> 'id' for update;
      insert into "better_supabase"."payment_disputes" as x ("org_id", "payment_id", "reference", "amount", "currency", "status", "reason", "evidence_due_at", "closed_at")
      values (v_row."org_id", v_row."id", apply_payment_event.event -> 'dispute' ->> 'id',
        coalesce(v_amount, v_row."captured"), v_row."currency",
        case when apply_payment_event.event -> 'dispute' ->> 'status' in ('needs_response', 'under_review', 'won', 'lost')
          then apply_payment_event.event -> 'dispute' ->> 'status' else 'needs_response' end,
        left(apply_payment_event.event -> 'dispute' ->> 'reason', 100),
        (apply_payment_event.event -> 'dispute' ->> 'evidenceDueAt')::timestamptz,
        case when apply_payment_event.event -> 'dispute' ->> 'status' in ('won', 'lost') then now() end)
      on conflict ("payment_id", "reference") do update set
        "status" = case when x."status" in ('won', 'lost') then x."status" else excluded."status" end,
        "amount" = excluded."amount",
        "reason" = coalesce(excluded."reason", x."reason"),
        "evidence_due_at" = coalesce(excluded."evidence_due_at", x."evidence_due_at"),
        "closed_at" = coalesce(x."closed_at", excluded."closed_at"),
        "updated_at" = now()
      returning * into v_dispute;
      if v_old_dispute."id" is null then
        null;
      end if;
      if v_dispute."status" in ('won', 'lost') and v_old_dispute."status" is distinct from v_dispute."status" then
        null;
      elsif v_old_dispute."id" is not null and v_old_dispute."status" is distinct from v_dispute."status" then
        null;
      end if;
      v_result := jsonb_build_object('id', v_dispute."id", 'organizationId', v_dispute."org_id", 'paymentId', v_dispute."payment_id",
      'reference', v_dispute."reference", 'amount', v_dispute."amount"::text, 'currency', v_dispute."currency",
      'status', v_dispute."status", 'reason', v_dispute."reason", 'evidenceDueAt', v_dispute."evidence_due_at",
      'closedAt', v_dispute."closed_at", 'createdAt', v_dispute."created_at", 'updatedAt', v_dispute."updated_at");
    else
      v_outcome := 'ignored';
    end if;
  end if;
  update "better_supabase"."payment_provider_events" x set "outcome" = v_outcome, "payment_id" = v_row."id"
  where x."provider" = apply_payment_event.provider and x."event_id" = v_id;
  return jsonb_build_object('outcome', v_outcome, 'eventId', v_id, 'type', v_type, 'paymentId', v_row."id", 'result', v_result);
end;
$$;
revoke execute on function "better_supabase"."apply_payment_event"(text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."apply_payment_event"(text, jsonb) to service_role;

-- Saves a SEPA mandate for a payer (a registered subject). mandate:
-- { reference (default MND- and 16 characters), scheme (sepa_core, the
-- default, or sepa_b2b), signedOn (default today), debtorName, debtorIban,
-- debtorBic, oneOff, provider, activated (default false: the mandate waits for
-- its first online payment, see link_payment_mandate), retryAfterDays (3),
-- retryMaxAttempts (3) }. The reference is unique per tenant; saving the same
-- reference again for the same payer and account returns the mandate saved first.
-- @bsb-human-only
create or replace function "better_supabase"."create_payment_mandate"(tenant uuid, payer_type text, payer_id text, mandate jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_mandate jsonb := coalesce(create_payment_mandate.mandate, '{}'::jsonb);
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_reference text := coalesce(nullif(trim(v_mandate ->> 'reference'), ''), 'MND-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16)));
  v_iban text := upper(regexp_replace(coalesce(v_mandate ->> 'debtorIban', ''), '\s', '', 'g'));
  v_bic text := nullif(upper(trim(v_mandate ->> 'debtorBic')), '');
  v_signed date;
  v_after integer;
  v_max integer;
  v_active boolean := coalesce((v_mandate ->> 'activated')::boolean, false);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_payment_mandate.tenant, 'payments.write'), false)) then
    raise exception 'not allowed to take payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  if create_payment_mandate.payer_type is null or create_payment_mandate.payer_id is null
    or not false then
    raise exception 'the payer is unknown or not in this organization' using errcode = '22023', hint = 'PAYMENT_SUBJECT_INVALID';
  end if;
  begin
    v_signed := coalesce((v_mandate ->> 'signedOn')::date, current_date);
    v_after := coalesce((v_mandate ->> 'retryAfterDays')::integer, 3);
    v_max := coalesce((v_mandate ->> 'retryMaxAttempts')::integer, 3);
  exception
    when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
      raise exception 'signedOn is a date and the retry numbers are whole numbers' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end;
  if v_signed > current_date then
    raise exception 'a mandate is signed on or before today' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  if v_after < 1 or v_after > 60 or v_max < 0 or v_max > 10 then
    raise exception 'retryAfterDays is 1 to 60 and retryMaxAttempts 0 to 10' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  if coalesce(v_mandate ->> 'scheme', 'sepa_core') not in ('sepa_core', 'sepa_b2b')
    or v_iban !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$' or coalesce(trim(v_mandate ->> 'debtorName'), '') = ''
    or length(trim(v_mandate ->> 'debtorName')) > 70
    or (v_bic is not null and v_bic !~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$')
    or length(v_reference) > 35 or v_reference !~ '^[A-Za-z0-9/?:().,''+-]+$' or v_reference ~ '^/|/$|//' then
    raise exception 'a mandate has a scheme, a reference of at most 35 SEPA characters, the debtor''s name and a valid IBAN' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end if;
  begin
    insert into "better_supabase"."payment_mandates" ("org_id", "payer_type", "payer_id", "provider", "reference", "scheme",
      "signed_on", "debtor_name", "debtor_iban", "debtor_bic", "one_off", "status", "activated_at",
      "retry_after_days", "retry_max_attempts", "created_by")
    values (create_payment_mandate.tenant, create_payment_mandate.payer_type, create_payment_mandate.payer_id,
      nullif(trim(v_mandate ->> 'provider'), ''), v_reference, coalesce(v_mandate ->> 'scheme', 'sepa_core'),
      v_signed, trim(v_mandate ->> 'debtorName'), v_iban, v_bic, coalesce((v_mandate ->> 'oneOff')::boolean, false),
      case when v_active then 'active' else 'pending' end, case when v_active then now() end,
      v_after, v_max, auth.uid())
    returning * into v_row;
  exception
    when unique_violation then
      -- The same reference for the same payer and account is the same mandate.
      select * into v_row from "better_supabase"."payment_mandates" y
        where y."org_id" = create_payment_mandate.tenant and y."reference" = v_reference
          and y."payer_type" = create_payment_mandate.payer_type and y."payer_id" = create_payment_mandate.payer_id
          and y."debtor_iban" = v_iban;
      if found then
        return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
      end if;
      raise exception 'this mandate reference is already used' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_TAKEN';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_payment_mandate"(uuid, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_payment_mandate"(uuid, text, text, jsonb) to authenticated, service_role;

-- Names the online payment that captures a pending mandate. The mandate turns
-- active when that payment succeeds, or at once when it already has.
create or replace function "better_supabase"."link_payment_mandate"(mandate_id uuid, payment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_payment "better_supabase"."payments"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = link_payment_mandate.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  select * into v_payment from "better_supabase"."payments" y where y."id" = link_payment_mandate.payment_id and y."org_id" = v_row."org_id";
  if not found then
    raise exception 'no such payment you can read' using errcode = 'P0002', hint = 'PAYMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'pending' then
    raise exception 'only a pending mandate waits for its first payment' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_PENDING';
  end if;
  if v_payment."status" in ('failed', 'cancelled') then
    raise exception 'the payment failed or was cancelled' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_PAYMENT_ENDED';
  end if;
  update "better_supabase"."payment_mandates" x set "capture_id" = v_payment."id",
    "provider" = coalesce(x."provider", v_payment."provider"),
    "status" = case when v_payment."status" = 'succeeded' then 'active' else x."status" end,
    "activated_at" = case when v_payment."status" = 'succeeded' then now() else x."activated_at" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'active' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."link_payment_mandate"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."link_payment_mandate"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_payment_mandate"(mandate_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
begin
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = get_payment_mandate.mandate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'payments.read'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_payment_mandate"(uuid) from public, anon;
grant execute on function "better_supabase"."get_payment_mandate"(uuid) to authenticated, service_role;

-- A tenant's mandates, newest first. filters is { payerType, payerId, status,
-- retryDueOn (a date: the mandates whose retry is due on or before it),
-- requestDue (true: those that wait for a payment request), limit }.
create or replace function "better_supabase"."list_payment_mandates"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_payment_mandates.filters, '{}'::jsonb);
  v_due date;
  v_limit integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_payment_mandates.tenant, 'payments.read'), false)) then
    raise exception 'not allowed to read payments' using errcode = '42501', hint = 'PAYMENTS_FORBIDDEN';
  end if;
  begin
    v_due := (v_filters ->> 'retryDueOn')::date;
    v_limit := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  exception
    when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
      raise exception 'retryDueOn is a date and limit a whole number' using errcode = '22023', hint = 'PAYMENT_MANDATE_INVALID';
  end;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s."id", 'organizationId', s."org_id", 'payerType', s."payer_type",
      'payerId', s."payer_id", 'provider', s."provider", 'reference', s."reference",
      'scheme', s."scheme", 'signedOn', s."signed_on", 'debtorName', s."debtor_name",
      'debtorIban', s."debtor_iban", 'debtorBic', s."debtor_bic", 'oneOff', s."one_off",
      'status', s."status",
      'sequence', case when s."one_off" then 'OOFF' when s."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', s."collections", 'lastCollectedOn', s."last_collected_on", 'final', s."final",
      'firstPaymentId', s."capture_id", 'activatedAt', s."activated_at",
      'revokedOn', s."revoked_on", 'revokedReason', s."revoked_reason",
      'retryAfterDays', s."retry_after_days", 'retryMaxAttempts', s."retry_max_attempts",
      'retryAttempts', s."retry_attempts", 'reversedOn', s."reversed_on",
      'nextRetryOn', s."next_retry_on", 'requestDue', s."request_due",
      'createdBy', s."created_by", 'createdAt', s."created_at", 'updatedAt', s."updated_at") order by s."created_at" desc, s."id")
    from (select * from "better_supabase"."payment_mandates" x
      where x."org_id" = list_payment_mandates.tenant
        and (v_filters ->> 'payerType' is null or x."payer_type" = v_filters ->> 'payerType')
        and (v_filters ->> 'payerId' is null or x."payer_id" = v_filters ->> 'payerId')
        and (v_filters ->> 'status' is null or x."status" = v_filters ->> 'status')
        and (v_due is null or (x."next_retry_on" is not null and x."next_retry_on" <= v_due))
        and (coalesce((v_filters ->> 'requestDue')::boolean, false) = false or x."request_due")
      order by x."created_at" desc, x."id"
      limit v_limit) s), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_mandates"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_payment_mandates"(uuid, jsonb) to authenticated, service_role;

-- Revokes a mandate from a day on (default today): no collection on or after
-- it, and no retry. A revoked or completed mandate is a conflict.
create or replace function "better_supabase"."revoke_payment_mandate"(mandate_id uuid, revoked_on date default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = revoke_payment_mandate.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."status" in ('revoked', 'completed') then
    raise exception 'the mandate is already revoked or completed' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_ENDED';
  end if;
  update "better_supabase"."payment_mandates" x set "status" = 'revoked', "revoked_on" = coalesce(revoke_payment_mandate.revoked_on, current_date),
    "revoked_reason" = left(nullif(trim(revoke_payment_mandate.reason), ''), 1000),
    "next_retry_on" = null, "request_due" = false, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."revoke_payment_mandate"(uuid, date, text) from public, anon;
grant execute on function "better_supabase"."revoke_payment_mandate"(uuid, date, text) to authenticated, service_role;

-- Counts a collection under an active mandate, as directDebitBatch does once
-- the bank accepts the file: the next sequence is RCUR, or the mandate
-- completes on a one-off or a final collection. A collection made while a
-- retry waits is that retry; any other collection starts the retry count over.
create or replace function "better_supabase"."record_payment_mandate_collection"(mandate_id uuid, collected_on date default null, final boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_on date := coalesce(record_payment_mandate_collection.collected_on, current_date);
  v_retry boolean;
  v_end boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = record_payment_mandate_collection.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' or (v_row."revoked_on" is not null and v_row."revoked_on" <= v_on) then
    raise exception 'only an active mandate can be collected' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_ACTIVE';
  end if;
  v_retry := v_row."next_retry_on" is not null or v_row."request_due";
  v_end := v_row."one_off" or coalesce(record_payment_mandate_collection.final, false);
  update "better_supabase"."payment_mandates" x set "collections" = x."collections" + 1, "last_collected_on" = v_on,
    "final" = v_end and not x."one_off", "status" = case when v_end then 'completed' else x."status" end,
    "retry_attempts" = case when v_retry then x."retry_attempts" else 0 end,
    "next_retry_on" = null, "request_due" = false, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."record_payment_mandate_collection"(uuid, date, boolean) from public, anon;
grant execute on function "better_supabase"."record_payment_mandate_collection"(uuid, date, boolean) to authenticated, service_role;

-- A collection came back (a storno). While retryable is true, the mandate is
-- active and fewer than retry_max_attempts retries were made, the next try is
-- retry_after_days after reversed_on (next_retry_on). Past that, or for a
-- reason a retry can't fix (retryable false: no mandate, closed account),
-- request_due is set: the payer is asked to pay online instead.
create or replace function "better_supabase"."reverse_payment_mandate_collection"(mandate_id uuid, reversed_on date default null, retryable boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."payment_mandates"%rowtype;
  v_on date := coalesce(reverse_payment_mandate_collection.reversed_on, current_date);
  v_retry boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."payment_mandates" x where x."id" = reverse_payment_mandate_collection.mandate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'payments.write'), false)) then
    raise exception 'no such payment mandate you can change' using errcode = 'P0002', hint = 'PAYMENT_MANDATE_NOT_FOUND';
  end if;
  if v_row."collections" = 0 then
    raise exception 'nothing was collected under this mandate' using errcode = 'PT409', hint = 'PAYMENT_MANDATE_NOT_COLLECTED';
  end if;
  v_retry := coalesce(reverse_payment_mandate_collection.retryable, true) and v_row."status" = 'active'
    and v_row."retry_attempts" < v_row."retry_max_attempts";
  update "better_supabase"."payment_mandates" x set "reversed_on" = v_on,
    "retry_attempts" = case when v_retry then x."retry_attempts" + 1 else x."retry_attempts" end,
    "next_retry_on" = case when v_retry then v_on + x."retry_after_days" end,
    "request_due" = not v_retry, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'payerType', v_row."payer_type",
      'payerId', v_row."payer_id", 'provider', v_row."provider", 'reference', v_row."reference",
      'scheme', v_row."scheme", 'signedOn', v_row."signed_on", 'debtorName', v_row."debtor_name",
      'debtorIban', v_row."debtor_iban", 'debtorBic', v_row."debtor_bic", 'oneOff', v_row."one_off",
      'status', v_row."status",
      'sequence', case when v_row."one_off" then 'OOFF' when v_row."collections" = 0 then 'FRST' else 'RCUR' end,
      'collections', v_row."collections", 'lastCollectedOn', v_row."last_collected_on", 'final', v_row."final",
      'firstPaymentId', v_row."capture_id", 'activatedAt', v_row."activated_at",
      'revokedOn', v_row."revoked_on", 'revokedReason', v_row."revoked_reason",
      'retryAfterDays', v_row."retry_after_days", 'retryMaxAttempts', v_row."retry_max_attempts",
      'retryAttempts', v_row."retry_attempts", 'reversedOn', v_row."reversed_on",
      'nextRetryOn', v_row."next_retry_on", 'requestDue', v_row."request_due",
      'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."reverse_payment_mandate_collection"(uuid, date, boolean) from public, anon;
grant execute on function "better_supabase"."reverse_payment_mandate_collection"(uuid, date, boolean) to authenticated, service_role;

-- The payment status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'processing>requires_action' then 'require_action'
        when 'authorized>requires_action' then 'require_action'
        when 'failed>requires_action' then 'require_action'
        when 'requires_action>processing' then 'process'
        when 'authorized>processing' then 'process'
        when 'failed>processing' then 'process'
        when 'requires_action>authorized' then 'authorize'
        when 'processing>authorized' then 'authorize'
        when 'failed>authorized' then 'authorize'
        when 'requires_action>succeeded' then 'succeed'
        when 'processing>succeeded' then 'succeed'
        when 'authorized>succeeded' then 'succeed'
        when 'failed>succeeded' then 'succeed'
        when 'requires_action>failed' then 'fail'
        when 'processing>failed' then 'fail'
        when 'authorized>failed' then 'fail'
        when 'requires_action>cancelled' then 'cancel'
        when 'processing>cancelled' then 'cancel'
        when 'authorized>cancelled' then 'cancel'
        when 'failed>cancelled' then 'cancel'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_status"() from public, anon, authenticated;
create trigger "bsb_payment_status_guard" after update on "better_supabase"."payments"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_status"();

-- The payment_refund status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_refund_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'pending>succeeded' then 'succeed'
        when 'pending>failed' then 'fail'
        when 'pending>cancelled' then 'cancel'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment refund can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_refund_status"() from public, anon, authenticated;
create trigger "bsb_payment_refund_status_guard" after update on "better_supabase"."payment_refunds"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_refund_status"();

-- The payment_dispute status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_dispute_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'needs_response>under_review' then 'review'
        when 'under_review>needs_response' then 'ask'
        when 'needs_response>won' then 'win'
        when 'under_review>won' then 'win'
        when 'needs_response>lost' then 'lose'
        when 'under_review>lost' then 'lose'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment dispute can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_dispute_status"() from public, anon, authenticated;
create trigger "bsb_payment_dispute_status_guard" after update on "better_supabase"."payment_disputes"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_dispute_status"();

-- The payment_mandate status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_mandate_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'pending>active' then 'activate'
        when 'pending>revoked' then 'revoke'
        when 'active>revoked' then 'revoke'
        when 'active>completed' then 'complete'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment mandate can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('revoke') then coalesce(better_supabase.can('tenant', new."org_id", 'payments.write'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_mandate_status"() from public, anon, authenticated;
create trigger "bsb_payment_mandate_status_guard" after update on "better_supabase"."payment_mandates"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_mandate_status"();

-- The payment_payout status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_payout_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'pending>in_transit' then 'transit'
        when 'pending>paid' then 'pay'
        when 'in_transit>paid' then 'pay'
        when 'pending>failed' then 'fail'
        when 'in_transit>failed' then 'fail'
        when 'pending>cancelled' then 'cancel'
        when 'in_transit>cancelled' then 'cancel'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment payout can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_payout_status"() from public, anon, authenticated;
create trigger "bsb_payment_payout_status_guard" after update on "better_supabase"."payment_payouts"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_payout_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."payment_accounts" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_accounts" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_accounts" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_accounts" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payments" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payments" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payments" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payments" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_refunds" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_refunds" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_refunds" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_refunds" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_disputes" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_disputes" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_disputes" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_disputes" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_payouts" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_payouts" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_payouts" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_payouts" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_methods" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_methods" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_methods" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_methods" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_mandates" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_mandates" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_mandates" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_mandates" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."payment_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_refunds"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_disputes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_payouts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."payment_mandates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_193_payments.sql
-- better-supabase module: payments
-- @bsb-block-data payments
-- @bsb-hash sha256:c0d648cddf98b9fb8583b47f4b3623eb0479d7d58bb7c2b9083c38089ce573d5
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('payments', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
