-- ==== alone: schema supabase/schemas/900_better_supabase_190_financing.sql
-- better-supabase module: financing
-- @bsb-block financing@1 managed
-- @bsb-hash sha256:9841e0d42aaf05751c57c2aa48efbe87d8fff3d52d03f7505a5370415c2009b3
-- Loans, hire purchase, and finance and operating leases of assets to parties: monthly annuity schedules with down payment, financed fees, APR, balloon or residual value, installments posted on the ledger when due and split into principal and interest, payoff quotes and early settlement, purchase or return at the end with excess usage charged, and termination that calls in the outstanding principal.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Financing: loans, hire purchase, and finance and operating leases repaid in
-- monthly annuity installments with a balloon or residual value. The schedule
-- splits each installment into principal and interest; installments post on
-- the ledger when due, and an early payoff, a purchase at the residual or a
-- return with excess usage closes the agreement.

-- A loan, hire purchase or lease of an asset (or of nothing, for a plain
-- loan) to a party, repaid in monthly installments with an optional balloon
-- or residual value. Money is minor units (ADR 0037).
create table "better_supabase"."financing_agreements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "asset_id" uuid references "better_supabase"."assets" ("id") on delete restrict,
  -- The borrower or lessee: a registered subject such as a contact.
  "party_type" text not null,
  "party_id" text not null,
  "title" text not null constraint bsb_financing_agreements_title_check check (length("title") >= 1 and length("title") <= 200),
  "kind" text not null constraint bsb_financing_agreements_kind_check check ("kind" in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease')),
  "status" text not null default 'draft' constraint bsb_financing_agreements_status_check check ("status" in ('draft', 'active', 'completed', 'settled', 'terminated')),
  "currency" char(3) not null constraint bsb_financing_agreements_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- The cash price of the asset, or the loan amount.
  "price" bigint not null constraint bsb_financing_agreements_price_check check ("price" > 0),
  "down_payment" bigint not null default 0 constraint bsb_financing_agreements_down_payment_check check ("down_payment" >= 0),
  -- Fees added to the amount financed, such as an arrangement fee.
  "fees" bigint not null default 0 constraint bsb_financing_agreements_fees_check check ("fees" >= 0),
  -- price - down_payment + fees: the amount financed.
  "principal" bigint not null constraint bsb_financing_agreements_principal_check check ("principal" > 0),
  -- The nominal yearly interest rate in basis points: 599 is 5.99%.
  "annual_rate_bps" integer not null constraint bsb_financing_agreements_annual_rate_bps_check check ("annual_rate_bps" >= 0 and "annual_rate_bps" <= 100000),
  "term_months" integer not null constraint bsb_financing_agreements_term_months_check check ("term_months" >= 1 and "term_months" <= 600),
  -- A loan's or hire purchase's last, larger payment, or a lease's residual
  -- value: what the lessee pays to keep the asset at the end.
  "balloon" bigint not null default 0 constraint bsb_financing_agreements_balloon_check check ("balloon" >= 0),
  -- Each monthly installment.
  "payment" bigint not null constraint bsb_financing_agreements_payment_check check ("payment" >= 0),
  "starts_on" date not null,
  "first_due_on" date not null,
  -- An operating lease's yearly usage allowance, such as 15 000 km, and the
  -- price per usage unit past it, charged at the end.
  "usage_allowance" numeric constraint bsb_financing_agreements_usage_allowance_check check ("usage_allowance" is null or "usage_allowance" >= 0),
  "usage_unit" text constraint bsb_financing_agreements_usage_unit_check check ("usage_unit" is null or length("usage_unit") >= 1 and length("usage_unit") <= 40),
  "excess_price" bigint not null default 0 constraint bsb_financing_agreements_excess_price_check check ("excess_price" >= 0),
  "start_meter" numeric,
  "end_meter" numeric,
  "activated_at" timestamptz,
  "ended_on" date,
  "end_reason" text constraint bsb_financing_agreements_end_reason_check check ("end_reason" is null or length("end_reason") <= 2000),
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_financing_agreements_check check ("down_payment" < "price"),
  constraint bsb_financing_agreements_check1 check ("balloon" < "principal"),
  constraint bsb_financing_agreements_check2 check ("first_due_on" >= "starts_on")
);
create index "financing_agreements_tenant_idx" on "better_supabase"."financing_agreements" ("tenant_id", "status", "starts_on" desc);
create index "financing_agreements_asset_idx" on "better_supabase"."financing_agreements" ("asset_id") where "asset_id" is not null;
create index "financing_agreements_party_idx" on "better_supabase"."financing_agreements" ("tenant_id", "party_type", "party_id");
alter table "better_supabase"."financing_agreements" enable row level security;
revoke all on "better_supabase"."financing_agreements" from public, anon, authenticated;
grant select on "better_supabase"."financing_agreements" to authenticated;
grant all on "better_supabase"."financing_agreements" to service_role;
create policy bsb_financing_agreements_read on "better_supabase"."financing_agreements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))));

-- The repayment schedule: one row per monthly installment with its principal
-- and interest, and a loan's balloon. Each posts on the ledger once, when due.
create table "better_supabase"."financing_installments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "agreement_id" uuid not null references "better_supabase"."financing_agreements" ("id") on delete cascade,
  "sequence" integer not null constraint bsb_financing_installments_sequence_check check ("sequence" >= 1),
  "kind" text not null default 'regular' constraint bsb_financing_installments_kind_check check ("kind" in ('regular', 'balloon')),
  "due_on" date not null,
  "amount" bigint not null constraint bsb_financing_installments_amount_check check ("amount" >= 0),
  "principal" bigint not null,
  "interest" bigint not null constraint bsb_financing_installments_interest_check check ("interest" >= 0),
  "balance_after" bigint not null constraint bsb_financing_installments_balance_after_check check ("balance_after" >= 0),
  "status" text not null default 'scheduled' constraint bsb_financing_installments_status_check check ("status" in ('scheduled', 'posted', 'cancelled')),
  "transaction_id" uuid,
  "posted_at" timestamptz,
  unique ("agreement_id", "sequence"),
  constraint bsb_financing_installments_check check ("amount" = "principal" + "interest")
);
create index "financing_installments_due_idx" on "better_supabase"."financing_installments" ("tenant_id", "status", "due_on");
create index "financing_installments_transaction_idx" on "better_supabase"."financing_installments" ("transaction_id") where "transaction_id" is not null;
alter table "better_supabase"."financing_installments" enable row level security;
revoke all on "better_supabase"."financing_installments" from public, anon, authenticated;
grant select on "better_supabase"."financing_installments" to authenticated;
grant all on "better_supabase"."financing_installments" to service_role;
create policy bsb_financing_installments_read on "better_supabase"."financing_installments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))));

-- The monthly annuity schedule of an amount financed: each installment's
-- interest on the balance at annual_rate_bps / 12, the rest off the
-- principal, so the balance reaches balloon after term_months. The last
-- installment takes the rounding. With schedule_balloon the balloon is a
-- last installment of its own on the same day; a lease keeps it as the
-- residual value instead. Pure arithmetic over its arguments.
create or replace function "better_supabase"."financing_schedule"(principal bigint, annual_rate_bps integer, term_months integer, balloon bigint, first_due_on date, schedule_balloon boolean)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_r numeric := financing_schedule.annual_rate_bps / 120000.0;
  v_n integer := financing_schedule.term_months;
  v_balance bigint := financing_schedule.principal;
  v_pay bigint;
  v_interest bigint;
  v_part bigint;
  v_due date;
  v_out jsonb := '[]'::jsonb;
begin
  if v_r = 0 then
    v_pay := round((financing_schedule.principal - financing_schedule.balloon)::numeric / v_n);
  else
    v_pay := round((financing_schedule.principal - financing_schedule.balloon / power(1 + v_r, v_n)) * v_r / (1 - power(1 + v_r, -v_n)));
  end if;
  for v_k in 1..v_n loop
    v_interest := round(v_balance * v_r);
    v_part := case when v_k = v_n then v_balance - financing_schedule.balloon else least(v_pay - v_interest, v_balance - financing_schedule.balloon) end;
    v_balance := v_balance - v_part;
    v_due := (financing_schedule.first_due_on + make_interval(months => v_k - 1))::date;
    v_out := v_out || jsonb_build_object('sequence', v_k, 'kind', 'regular', 'dueOn', v_due, 'amount', (v_part + v_interest)::text,
      'principal', v_part::text, 'interest', v_interest::text, 'balanceAfter', v_balance::text);
  end loop;
  if financing_schedule.schedule_balloon and financing_schedule.balloon > 0 then
    v_out := v_out || jsonb_build_object('sequence', v_n + 1, 'kind', 'balloon', 'dueOn', v_due, 'amount', financing_schedule.balloon::text,
      'principal', financing_schedule.balloon::text, 'interest', '0', 'balanceAfter', '0');
  end if;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."financing_schedule"(bigint, integer, integer, bigint, date, boolean) from public, anon, authenticated;

-- The installments, payment and total interest of terms, without saving
-- anything. terms: { kind, price, downPayment, fees, annualRateBps,
-- termMonths, balloon, startsOn, firstDueOn }; money is minor units.
create or replace function "better_supabase"."quote_financing"(tenant uuid, terms jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_terms jsonb := coalesce(quote_financing.terms, '{}'::jsonb);
  v_kind text;
  v_price bigint;
  v_down bigint;
  v_fees bigint;
  v_rate integer;
  v_term integer;
  v_balloon bigint;
  v_starts date;
  v_first date;
  v_principal bigint;
  v_schedule jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', quote_financing.tenant, 'financing.read'), false)) then
    raise exception 'not allowed to read financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  begin
    v_kind := coalesce(nullif(v_terms ->> 'kind', ''), 'loan');
    v_price := (v_terms ->> 'price')::bigint;
    v_down := coalesce((v_terms ->> 'downPayment')::bigint, 0);
    v_fees := coalesce((v_terms ->> 'fees')::bigint, 0);
    v_rate := coalesce((v_terms ->> 'annualRateBps')::integer, 0);
    v_term := (v_terms ->> 'termMonths')::integer;
    v_balloon := coalesce((v_terms ->> 'balloon')::bigint, 0);
    v_starts := coalesce((v_terms ->> 'startsOn')::date, current_date);
    v_first := coalesce((v_terms ->> 'firstDueOn')::date, (v_starts + interval '1 month')::date);
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
      raise exception 'terms hold whole minor units, a rate in basis points, a term in months and ISO dates' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  if v_kind not in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease') then
    raise exception 'kind is loan, hire_purchase, finance_lease or operating_lease' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_price is null or v_price <= 0 or v_down < 0 or v_down >= v_price or v_fees < 0 then
    raise exception 'the price is more than zero and more than the down payment, and fees are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_term is null or v_term not between 1 and 600 or v_rate not between 0 and 100000 then
    raise exception 'the term is 1 to 600 months and the rate 0 to 100000 basis points' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_principal := v_price - v_down + v_fees;
  if v_balloon < 0 or v_balloon >= v_principal then
    raise exception 'a balloon or residual is zero or more and less than the amount financed' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_first < v_starts then
    raise exception 'the first installment is due on or after the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_schedule := "better_supabase"."financing_schedule"(v_principal, v_rate, v_term, v_balloon, v_first, v_kind in ('loan', 'hire_purchase'));
  return jsonb_build_object('kind', v_kind, 'principal', v_principal::text, 'payment', (v_schedule -> 0 ->> 'amount'),
    'balloon', v_balloon::text, 'firstDueOn', v_first,
    'totalInterest', (select sum((s ->> 'interest')::bigint) from jsonb_array_elements(v_schedule) s)::text,
    'totalPayable', (v_down + (select sum((s ->> 'amount')::bigint) from jsonb_array_elements(v_schedule) s)
      + case when v_kind in ('loan', 'hire_purchase') then 0 else v_balloon end)::text,
    'installments', v_schedule);
end;
$$;
revoke execute on function "better_supabase"."quote_financing"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."quote_financing"(uuid, jsonb) to authenticated, service_role;

-- Creates a draft agreement with its schedule. terms: the quote_financing
-- terms plus { assetId, title, usageAllowance (a year), usageUnit,
-- excessPrice, currency, metadata }. fields: the extra columns to set.

create or replace function "better_supabase"."create_financing_agreement"(tenant uuid, party_type text, party_id text, terms jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_terms jsonb := coalesce(create_financing_agreement.terms, '{}'::jsonb);
  v_kind text;
  v_price bigint;
  v_down bigint;
  v_fees bigint;
  v_rate integer;
  v_term integer;
  v_balloon bigint;
  v_starts date;
  v_first date;
  v_principal bigint;
  v_schedule jsonb;
  v_asset uuid;
  v_asset_name text;
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_financing_agreement.tenant, 'financing.manage'), false)) then
    raise exception 'not allowed to manage financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  if create_financing_agreement.party_type is null or create_financing_agreement.party_id is null
    or not false then
    raise exception 'the borrower is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_PARTY_INVALID';
  end if;
  begin
    v_asset := nullif(v_terms ->> 'assetId', '')::uuid;
  exception
    when invalid_text_representation then
      raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
  end;
  if v_asset is not null then
    select a."name" into v_asset_name from "better_supabase"."assets" a
      where a."id" = v_asset and a."tenant_id" = create_financing_agreement.tenant;
    if not found then
      raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
    end if;
  end if;
  if coalesce(v_terms ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  begin
    v_kind := coalesce(nullif(v_terms ->> 'kind', ''), 'loan');
    v_price := (v_terms ->> 'price')::bigint;
    v_down := coalesce((v_terms ->> 'downPayment')::bigint, 0);
    v_fees := coalesce((v_terms ->> 'fees')::bigint, 0);
    v_rate := coalesce((v_terms ->> 'annualRateBps')::integer, 0);
    v_term := (v_terms ->> 'termMonths')::integer;
    v_balloon := coalesce((v_terms ->> 'balloon')::bigint, 0);
    v_starts := coalesce((v_terms ->> 'startsOn')::date, current_date);
    v_first := coalesce((v_terms ->> 'firstDueOn')::date, (v_starts + interval '1 month')::date);
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
      raise exception 'terms hold whole minor units, a rate in basis points, a term in months and ISO dates' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  if v_kind not in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease') then
    raise exception 'kind is loan, hire_purchase, finance_lease or operating_lease' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_price is null or v_price <= 0 or v_down < 0 or v_down >= v_price or v_fees < 0 then
    raise exception 'the price is more than zero and more than the down payment, and fees are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_term is null or v_term not between 1 and 600 or v_rate not between 0 and 100000 then
    raise exception 'the term is 1 to 600 months and the rate 0 to 100000 basis points' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_principal := v_price - v_down + v_fees;
  if v_balloon < 0 or v_balloon >= v_principal then
    raise exception 'a balloon or residual is zero or more and less than the amount financed' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_first < v_starts then
    raise exception 'the first installment is due on or after the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_schedule := "better_supabase"."financing_schedule"(v_principal, v_rate, v_term, v_balloon, v_first, v_kind in ('loan', 'hire_purchase'));
  if v_kind <> 'loan' and v_asset is null then
    raise exception 'hire purchase and leases finance an asset' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
  end if;
  begin
    insert into "better_supabase"."financing_agreements" ("tenant_id", "asset_id", "party_type", "party_id", "title", "kind", "currency",
      "price", "down_payment", "fees", "principal", "annual_rate_bps", "term_months", "balloon", "payment",
      "starts_on", "first_due_on", "usage_allowance", "usage_unit", "excess_price", "metadata", "created_by")
    values (create_financing_agreement.tenant, v_asset, create_financing_agreement.party_type, create_financing_agreement.party_id,
      coalesce(nullif(trim(v_terms ->> 'title'), ''), left(coalesce(v_asset_name, 'Loan'), 180) || ' ' || replace(v_kind, '_', ' ')),
      v_kind, v_terms ->> 'currency', v_price, v_down, v_fees, v_principal, v_rate, v_term, v_balloon, (v_schedule -> 0 ->> 'amount')::bigint,
      v_starts, v_first, (v_terms ->> 'usageAllowance')::numeric, nullif(v_terms ->> 'usageUnit', ''),
      coalesce((v_terms ->> 'excessPrice')::bigint, 0), coalesce(v_terms -> 'metadata', '{}'::jsonb), auth.uid())
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'a usage allowance and an excess price are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  insert into "better_supabase"."financing_installments" ("tenant_id", "agreement_id", "sequence", "kind", "due_on", "amount", "principal", "interest", "balance_after")
  select v_row."tenant_id", v_row."id", (s ->> 'sequence')::integer, s ->> 'kind', (s ->> 'dueOn')::date, (s ->> 'amount')::bigint,
    (s ->> 'principal')::bigint, (s ->> 'interest')::bigint, (s ->> 'balanceAfter')::bigint
  from jsonb_array_elements(v_schedule) s;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_financing_agreement"(uuid, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_financing_agreement"(uuid, text, text, jsonb) to authenticated, service_role;

-- Starts a draft agreement: the amount financed goes on the agreement's
-- principal account, against the amount paid out (price less the down
-- payment) and the financed fees as income. start_meter is the asset's
-- odometer or hour meter, for an operating lease's usage allowance.
-- @bsb-human-only
create or replace function "better_supabase"."activate_financing_agreement"(agreement_id uuid, start_meter numeric default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = activate_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft agreement can be activated' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.funded',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_row."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_funded', 'financing.funded:' || v_row."currency", 'Financing paid out ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -(v_row."price" - v_row."down_payment")),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_row."fees"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Amount financed', 'financing.funded:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.funded', memo_params => '{}'::jsonb);
  update "better_supabase"."financing_agreements" x set "status" = 'active', "activated_at" = now(),
      "start_meter" = activate_financing_agreement.start_meter, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."activate_financing_agreement"(uuid, numeric) from public, anon;
grant execute on function "better_supabase"."activate_financing_agreement"(uuid, numeric) to authenticated, service_role;

-- Posts every scheduled installment of an active agreement due on or before
-- through (default today), up to max_rows: what is due moves out of the
-- principal and into interest income. Each installment posts once. Without a
-- tenant it runs for every organization and needs the service role, so a
-- scheduled job can call it.
-- @bsb-human-only
create or replace function "better_supabase"."post_due_installments"(tenant uuid default null, through date default null, max_rows integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_through date := coalesce(post_due_installments.through, current_date);
  v_max integer := least(greatest(coalesce(post_due_installments.max_rows, 500), 1), 5000);
  v_count integer := 0;
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_inst "better_supabase"."financing_installments"%rowtype;
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if post_due_installments.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'posting installments for every organization needs the service role' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', post_due_installments.tenant, 'financing.manage'), false)) then
    raise exception 'not allowed to manage financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  for v_inst in
    select y.* from "better_supabase"."financing_installments" y
    join "better_supabase"."financing_agreements" x on x."id" = y."agreement_id"
    where y."status" = 'scheduled' and y."due_on" <= v_through and x."status" = 'active'
      and (post_due_installments.tenant is null or y."tenant_id" = post_due_installments.tenant)
    order by y."due_on", y."agreement_id", y."sequence"
    limit v_max
    for update of y skip locked
  loop
    select * into v_row from "better_supabase"."financing_agreements" x where x."id" = v_inst."agreement_id";
      v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.installment',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_inst."amount"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_inst."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_inst."interest"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Installment ' || v_inst."sequence", 'financing.installment:' || v_row."id"::text || ':' || v_inst."sequence", v_inst."due_on"::timestamptz,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.installment', memo_params => jsonb_build_object('sequence', v_inst."sequence"));
      update "better_supabase"."financing_installments" y set "status" = 'posted', "transaction_id" = v_tx, "posted_at" = now()
        where y."id" = v_inst."id";
      null;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."post_due_installments"(uuid, date, integer) from public, anon;
grant execute on function "better_supabase"."post_due_installments"(uuid, date, integer) to authenticated, service_role;

-- Records a payment from the borrower against what is due. With a reference
-- a second call returns the first payment.
create or replace function "better_supabase"."record_financing_payment"(agreement_id uuid, amount bigint, paid_at timestamptz default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_key text;
  v_tx uuid;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = record_financing_payment.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" = 'draft' then
    raise exception 'a draft agreement takes no payments' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if record_financing_payment.amount is null or record_financing_payment.amount <= 0 then
    raise exception 'a payment is more than zero minor units' using errcode = '22023', hint = 'FINANCING_PAYMENT_INVALID';
  end if;
  v_key := case when nullif(trim(record_financing_payment.reference), '') is not null
    then 'financing.payment:' || v_row."id"::text || ':' || trim(record_financing_payment.reference) end;
  select x."id" into v_tx from "better_supabase"."ledger_transactions" x
    where x."tenant_id" = v_row."tenant_id" and x."idempotency_key" = v_key;
  if v_tx is null then
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.payment',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_cash', 'financing.cash:' || v_row."currency", 'Financing cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', record_financing_payment.amount),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -record_financing_payment.amount)),
      'financing', v_row."id"::text, 'Payment', v_key, record_financing_payment.paid_at,
      jsonb_strip_nulls(jsonb_build_object('financingAgreementId', v_row."id", 'reference', nullif(trim(record_financing_payment.reference), ''))),
      memo_key => 'financing.payment', memo_params => '{}'::jsonb);
    null;
  end if;
  return jsonb_build_object('transactionId', v_tx, 'agreementId', v_row."id", 'amount', record_financing_payment.amount::text,
    'currency', v_row."currency", 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text);
end;
$$;
revoke execute on function "better_supabase"."record_financing_payment"(uuid, bigint, timestamptz, text) from public, anon;
grant execute on function "better_supabase"."record_financing_payment"(uuid, bigint, timestamptz, text) to authenticated, service_role;

-- What it takes to pay an active agreement off on payoff_on (default today):
-- what is due and unpaid, the principal outstanding once the installments
-- due by then are posted, the interest accrued since the last of them (on a
-- 365-day year), and a fee.
create or replace function "better_supabase"."quote_financing_payoff"(agreement_id uuid, payoff_on date default null, fee bigint default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_on date := coalesce(quote_financing_payoff.payoff_on, current_date);
  v_due_unposted bigint;
  v_principal_unposted bigint;
  v_since date;
  v_outstanding bigint;
  v_accrued bigint;
  v_arrears bigint;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = quote_financing_payoff.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active agreement can be paid off' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if coalesce(quote_financing_payoff.fee, 0) < 0 then
    raise exception 'a payoff fee is zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  select coalesce(sum(y."amount"), 0), coalesce(sum(y."principal"), 0) into v_due_unposted, v_principal_unposted
    from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled' and y."due_on" <= v_on;
  select coalesce(max(y."due_on"), v_row."starts_on") into v_since
    from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" <> 'cancelled' and y."due_on" <= v_on;
  v_outstanding := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0) - v_principal_unposted;
  v_arrears := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0) + v_due_unposted;
  v_accrued := round(v_outstanding * v_row."annual_rate_bps" / 10000.0 * greatest(v_on - v_since, 0) / 365.0);
  return jsonb_build_object('agreementId', v_row."id", 'payoffOn', v_on, 'currency', v_row."currency",
    'arrears', v_arrears::text, 'outstandingPrincipal', v_outstanding::text, 'accruedInterest', v_accrued::text,
    'fee', coalesce(quote_financing_payoff.fee, 0)::text,
    'total', (v_arrears + v_outstanding + v_accrued + coalesce(quote_financing_payoff.fee, 0))::text);
end;
$$;
revoke execute on function "better_supabase"."quote_financing_payoff"(uuid, date, bigint) from public, anon;
grant execute on function "better_supabase"."quote_financing_payoff"(uuid, date, bigint) to authenticated, service_role;

-- Pays an active agreement off early on settles_on (default today): the
-- installments due by then post, the outstanding principal, the accrued
-- interest and the fee become due at once, and the rest of the schedule is
-- cancelled. Record the borrower's payment with record_financing_payment.
-- @bsb-human-only
create or replace function "better_supabase"."settle_financing_agreement"(agreement_id uuid, settles_on date default null, fee bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_inst "better_supabase"."financing_installments"%rowtype;
  v_on date := coalesce(settle_financing_agreement.settles_on, current_date);
  v_quote jsonb;
  v_outstanding bigint;
  v_accrued bigint;
  v_fee bigint := coalesce(settle_financing_agreement.fee, 0);
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = settle_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  v_quote := "better_supabase"."quote_financing_payoff"(v_row."id", v_on, v_fee);
  for v_inst in
    select * from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled' and y."due_on" <= v_on
    order by y."sequence" for update
  loop
      v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.installment',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_inst."amount"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_inst."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_inst."interest"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Installment ' || v_inst."sequence", 'financing.installment:' || v_row."id"::text || ':' || v_inst."sequence", v_inst."due_on"::timestamptz,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.installment', memo_params => jsonb_build_object('sequence', v_inst."sequence"));
      update "better_supabase"."financing_installments" y set "status" = 'posted', "transaction_id" = v_tx, "posted_at" = now()
        where y."id" = v_inst."id";
      null;
  end loop;
  update "better_supabase"."financing_installments" y set "status" = 'cancelled' where y."agreement_id" = v_row."id" and y."status" = 'scheduled';
  v_outstanding := (v_quote ->> 'outstandingPrincipal')::bigint;
  v_accrued := (v_quote ->> 'accruedInterest')::bigint;
  if v_outstanding + v_accrued + v_fee > 0 then
    perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.settlement',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_outstanding + v_accrued + v_fee),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_outstanding),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -(v_accrued + v_fee)))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Early settlement', 'financing.settlement:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.settlement', memo_params => '{}'::jsonb);
  end if;
  update "better_supabase"."financing_agreements" x set "status" = 'settled', "ended_on" = v_on, "end_reason" = 'Settled early', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."settle_financing_agreement"(uuid, date, bigint) from public, anon;
grant execute on function "better_supabase"."settle_financing_agreement"(uuid, date, bigint) to authenticated, service_role;

-- Ends an agreement whose installments have all posted. A loan or hire
-- purchase is repaid (and the asset is the borrower's). A lease ends with
-- the residual value bought by the lessee when purchase, or the asset
-- returned at that value; with end_meter, usage past the yearly allowance
-- over the term is charged at the excess price.
-- @bsb-human-only
create or replace function "better_supabase"."complete_financing_agreement"(agreement_id uuid, end_meter numeric default null, purchase boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_left bigint;
  v_excess numeric;
  v_charge bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = complete_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active agreement can be completed' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled') then
    raise exception 'installments are still scheduled; post them or settle the agreement' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if complete_financing_agreement.end_meter is not null and v_row."start_meter" is not null
    and complete_financing_agreement.end_meter < v_row."start_meter" then
    raise exception 'the meter reads less than at the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_left := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0);
  if v_left > 0 then
    if v_row."kind" in ('loan', 'hire_purchase') or coalesce(complete_financing_agreement.purchase, false) then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.residual',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Residual value', 'financing.residual:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.residual', memo_params => '{}'::jsonb);
    else
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.residual',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_returned', 'financing.returned:' || v_row."currency", 'Financed assets returned ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Residual value', 'financing.residual:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.residual', memo_params => '{}'::jsonb);
    end if;
  end if;
  v_excess := complete_financing_agreement.end_meter - v_row."start_meter" - v_row."usage_allowance" * v_row."term_months" / 12.0;
  if v_row."excess_price" > 0 and v_excess > 0 then
    v_charge := round(v_excess * v_row."excess_price");
    perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.excess_usage',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_charge),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_charge))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Usage past the allowance', 'financing.excess_usage:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.excess_usage', memo_params => jsonb_build_object('excess', v_excess));
  end if;
  update "better_supabase"."financing_agreements" x set "status" = 'completed', "end_meter" = complete_financing_agreement.end_meter, "ended_on" = current_date,
      "end_reason" = case when x."kind" in ('loan', 'hire_purchase') then 'Repaid'
        when coalesce(complete_financing_agreement.purchase, false) then 'Purchased' else 'Returned' end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."complete_financing_agreement"(uuid, numeric, boolean) from public, anon;
grant execute on function "better_supabase"."complete_financing_agreement"(uuid, numeric, boolean) to authenticated, service_role;

-- Ends an agreement before its term. A draft ends without touching the
-- ledger. An active agreement (a default, a repossession) cancels the rest
-- of the schedule and calls in the outstanding principal: it becomes due.
-- @bsb-human-only
create or replace function "better_supabase"."terminate_financing_agreement"(agreement_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_left bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = terminate_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" not in ('draft', 'active') then
    raise exception 'this agreement has already ended' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  update "better_supabase"."financing_installments" y set "status" = 'cancelled' where y."agreement_id" = v_row."id" and y."status" = 'scheduled';
  if v_row."status" = 'active' then
    v_left := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0);
    if v_left > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.called_in',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Outstanding principal called in', 'financing.called_in:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.called_in', memo_params => '{}'::jsonb);
    end if;
  end if;
  update "better_supabase"."financing_agreements" x set "status" = 'terminated', "ended_on" = current_date,
      "end_reason" = nullif(trim(terminate_financing_agreement.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."terminate_financing_agreement"(uuid, text) from public, anon;
grant execute on function "better_supabase"."terminate_financing_agreement"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."get_financing_agreement"(agreement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = get_financing_agreement.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_financing_agreement"(uuid) from public, anon;
grant execute on function "better_supabase"."get_financing_agreement"(uuid) to authenticated, service_role;

-- Agreements, latest start first. filters is { status, kind, assetId,
-- partyType, partyId (each a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_financing_agreements"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_financing_agreements.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_financing_agreements.tenant, 'financing.read'), false)) then
    raise exception 'not allowed to read financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
      select 1 from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startsOn', 'createdAt') then
    raise exception 'sort is one of startsOn, createdAt' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_on", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."starts_on" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."starts_on" <= (v_after ->> 0)::date
          and (
            (x."starts_on" < (v_after ->> 0)::date)
            or (x."starts_on" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."starts_on" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_on", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."starts_on" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."starts_on" <= (v_after ->> 0)::date
          and (
            (x."starts_on" < (v_after ->> 0)::date)
            or (x."starts_on" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."starts_on" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_financing_agreements"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_financing_agreements"(uuid, jsonb) to authenticated, service_role;

-- An agreement's schedule, in order.
create or replace function "better_supabase"."list_financing_installments"(agreement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = list_financing_installments.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'agreementId', y."agreement_id", 'sequence', y."sequence",
      'kind', y."kind", 'dueOn', y."due_on", 'amount', y."amount"::text,
      'principal', y."principal"::text, 'interest', y."interest"::text,
      'balanceAfter', y."balance_after"::text, 'status', y."status",
      'transactionId', y."transaction_id", 'postedAt', y."posted_at", 'currency', v_row."currency") order by y."sequence"), '[]'::jsonb)
    from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id"
  );
end;
$$;
revoke execute on function "better_supabase"."list_financing_installments"(uuid) from public, anon;
grant execute on function "better_supabase"."list_financing_installments"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."financing_agreements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."financing_agreements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."financing_agreements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."financing_agreements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."financing_installments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."financing_installments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."financing_installments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."financing_installments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."financing_agreements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_190_financing.sql
-- better-supabase module: financing
-- @bsb-block-data financing
-- @bsb-hash sha256:d794ce6b2696275828fa7c15b7c851f90e80f4d52a7df328882d750d6e619c99
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('financing', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_190_financing.sql
-- better-supabase module: financing
-- @bsb-block financing@1 managed
-- @bsb-hash sha256:5258595f2f7df657ec9fabcc11a7883aa1201b7538574ec12a7fa22f1d39b7d8
-- Loans, hire purchase, and finance and operating leases of assets to parties: monthly annuity schedules with down payment, financed fees, APR, balloon or residual value, installments posted on the ledger when due and split into principal and interest, payoff quotes and early settlement, purchase or return at the end with excess usage charged, and termination that calls in the outstanding principal.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Financing: loans, hire purchase, and finance and operating leases repaid in
-- monthly annuity installments with a balloon or residual value. The schedule
-- splits each installment into principal and interest; installments post on
-- the ledger when due, and an early payoff, a purchase at the residual or a
-- return with excess usage closes the agreement.

-- A loan, hire purchase or lease of an asset (or of nothing, for a plain
-- loan) to a party, repaid in monthly installments with an optional balloon
-- or residual value. Money is minor units (ADR 0037).
create table "better_supabase"."financing_agreements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "asset_id" uuid references "better_supabase"."assets" ("id") on delete restrict,
  -- The borrower or lessee: a registered subject such as a contact.
  "party_type" text not null,
  "party_id" text not null,
  "title" text not null constraint bsb_financing_agreements_title_check check (length("title") >= 1 and length("title") <= 200),
  "kind" text not null constraint bsb_financing_agreements_kind_check check ("kind" in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease')),
  "status" text not null default 'draft' constraint bsb_financing_agreements_status_check check ("status" in ('draft', 'active', 'completed', 'settled', 'terminated')),
  "currency" char(3) not null constraint bsb_financing_agreements_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- The cash price of the asset, or the loan amount.
  "price" bigint not null constraint bsb_financing_agreements_price_check check ("price" > 0),
  "down_payment" bigint not null default 0 constraint bsb_financing_agreements_down_payment_check check ("down_payment" >= 0),
  -- Fees added to the amount financed, such as an arrangement fee.
  "fees" bigint not null default 0 constraint bsb_financing_agreements_fees_check check ("fees" >= 0),
  -- price - down_payment + fees: the amount financed.
  "principal" bigint not null constraint bsb_financing_agreements_principal_check check ("principal" > 0),
  -- The nominal yearly interest rate in basis points: 599 is 5.99%.
  "annual_rate_bps" integer not null constraint bsb_financing_agreements_annual_rate_bps_check check ("annual_rate_bps" >= 0 and "annual_rate_bps" <= 100000),
  "term_months" integer not null constraint bsb_financing_agreements_term_months_check check ("term_months" >= 1 and "term_months" <= 600),
  -- A loan's or hire purchase's last, larger payment, or a lease's residual
  -- value: what the lessee pays to keep the asset at the end.
  "balloon" bigint not null default 0 constraint bsb_financing_agreements_balloon_check check ("balloon" >= 0),
  -- Each monthly installment.
  "payment" bigint not null constraint bsb_financing_agreements_payment_check check ("payment" >= 0),
  "starts_on" date not null,
  "first_due_on" date not null,
  -- An operating lease's yearly usage allowance, such as 15 000 km, and the
  -- price per usage unit past it, charged at the end.
  "usage_allowance" numeric constraint bsb_financing_agreements_usage_allowance_check check ("usage_allowance" is null or "usage_allowance" >= 0),
  "usage_unit" text constraint bsb_financing_agreements_usage_unit_check check ("usage_unit" is null or length("usage_unit") >= 1 and length("usage_unit") <= 40),
  "excess_price" bigint not null default 0 constraint bsb_financing_agreements_excess_price_check check ("excess_price" >= 0),
  "start_meter" numeric,
  "end_meter" numeric,
  "activated_at" timestamptz,
  "ended_on" date,
  "end_reason" text constraint bsb_financing_agreements_end_reason_check check ("end_reason" is null or length("end_reason") <= 2000),
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_financing_agreements_check check ("down_payment" < "price"),
  constraint bsb_financing_agreements_check1 check ("balloon" < "principal"),
  constraint bsb_financing_agreements_check2 check ("first_due_on" >= "starts_on")
);
create index "financing_agreements_tenant_idx" on "better_supabase"."financing_agreements" ("tenant_id", "status", "starts_on" desc);
create index "financing_agreements_asset_idx" on "better_supabase"."financing_agreements" ("asset_id") where "asset_id" is not null;
create index "financing_agreements_party_idx" on "better_supabase"."financing_agreements" ("tenant_id", "party_type", "party_id");
alter table "better_supabase"."financing_agreements" enable row level security;
revoke all on "better_supabase"."financing_agreements" from public, anon, authenticated;
grant select on "better_supabase"."financing_agreements" to authenticated;
grant all on "better_supabase"."financing_agreements" to service_role;
create policy bsb_financing_agreements_read on "better_supabase"."financing_agreements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))));

-- The repayment schedule: one row per monthly installment with its principal
-- and interest, and a loan's balloon. Each posts on the ledger once, when due.
create table "better_supabase"."financing_installments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "agreement_id" uuid not null references "better_supabase"."financing_agreements" ("id") on delete cascade,
  "sequence" integer not null constraint bsb_financing_installments_sequence_check check ("sequence" >= 1),
  "kind" text not null default 'regular' constraint bsb_financing_installments_kind_check check ("kind" in ('regular', 'balloon')),
  "due_on" date not null,
  "amount" bigint not null constraint bsb_financing_installments_amount_check check ("amount" >= 0),
  "principal" bigint not null,
  "interest" bigint not null constraint bsb_financing_installments_interest_check check ("interest" >= 0),
  "balance_after" bigint not null constraint bsb_financing_installments_balance_after_check check ("balance_after" >= 0),
  "status" text not null default 'scheduled' constraint bsb_financing_installments_status_check check ("status" in ('scheduled', 'posted', 'cancelled')),
  "transaction_id" uuid,
  "posted_at" timestamptz,
  unique ("agreement_id", "sequence"),
  constraint bsb_financing_installments_check check ("amount" = "principal" + "interest")
);
create index "financing_installments_due_idx" on "better_supabase"."financing_installments" ("tenant_id", "status", "due_on");
create index "financing_installments_transaction_idx" on "better_supabase"."financing_installments" ("transaction_id") where "transaction_id" is not null;
alter table "better_supabase"."financing_installments" enable row level security;
revoke all on "better_supabase"."financing_installments" from public, anon, authenticated;
grant select on "better_supabase"."financing_installments" to authenticated;
grant all on "better_supabase"."financing_installments" to service_role;
create policy bsb_financing_installments_read on "better_supabase"."financing_installments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))));

-- The monthly annuity schedule of an amount financed: each installment's
-- interest on the balance at annual_rate_bps / 12, the rest off the
-- principal, so the balance reaches balloon after term_months. The last
-- installment takes the rounding. With schedule_balloon the balloon is a
-- last installment of its own on the same day; a lease keeps it as the
-- residual value instead. Pure arithmetic over its arguments.
create or replace function "better_supabase"."financing_schedule"(principal bigint, annual_rate_bps integer, term_months integer, balloon bigint, first_due_on date, schedule_balloon boolean)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_r numeric := financing_schedule.annual_rate_bps / 120000.0;
  v_n integer := financing_schedule.term_months;
  v_balance bigint := financing_schedule.principal;
  v_pay bigint;
  v_interest bigint;
  v_part bigint;
  v_due date;
  v_out jsonb := '[]'::jsonb;
begin
  if v_r = 0 then
    v_pay := round((financing_schedule.principal - financing_schedule.balloon)::numeric / v_n);
  else
    v_pay := round((financing_schedule.principal - financing_schedule.balloon / power(1 + v_r, v_n)) * v_r / (1 - power(1 + v_r, -v_n)));
  end if;
  for v_k in 1..v_n loop
    v_interest := round(v_balance * v_r);
    v_part := case when v_k = v_n then v_balance - financing_schedule.balloon else least(v_pay - v_interest, v_balance - financing_schedule.balloon) end;
    v_balance := v_balance - v_part;
    v_due := (financing_schedule.first_due_on + make_interval(months => v_k - 1))::date;
    v_out := v_out || jsonb_build_object('sequence', v_k, 'kind', 'regular', 'dueOn', v_due, 'amount', (v_part + v_interest)::text,
      'principal', v_part::text, 'interest', v_interest::text, 'balanceAfter', v_balance::text);
  end loop;
  if financing_schedule.schedule_balloon and financing_schedule.balloon > 0 then
    v_out := v_out || jsonb_build_object('sequence', v_n + 1, 'kind', 'balloon', 'dueOn', v_due, 'amount', financing_schedule.balloon::text,
      'principal', financing_schedule.balloon::text, 'interest', '0', 'balanceAfter', '0');
  end if;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."financing_schedule"(bigint, integer, integer, bigint, date, boolean) from public, anon, authenticated;

-- The installments, payment and total interest of terms, without saving
-- anything. terms: { kind, price, downPayment, fees, annualRateBps,
-- termMonths, balloon, startsOn, firstDueOn }; money is minor units.
create or replace function "better_supabase"."quote_financing"(tenant uuid, terms jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_terms jsonb := coalesce(quote_financing.terms, '{}'::jsonb);
  v_kind text;
  v_price bigint;
  v_down bigint;
  v_fees bigint;
  v_rate integer;
  v_term integer;
  v_balloon bigint;
  v_starts date;
  v_first date;
  v_principal bigint;
  v_schedule jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', quote_financing.tenant, 'financing.read'), false)) then
    raise exception 'not allowed to read financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  begin
    v_kind := coalesce(nullif(v_terms ->> 'kind', ''), 'loan');
    v_price := (v_terms ->> 'price')::bigint;
    v_down := coalesce((v_terms ->> 'downPayment')::bigint, 0);
    v_fees := coalesce((v_terms ->> 'fees')::bigint, 0);
    v_rate := coalesce((v_terms ->> 'annualRateBps')::integer, 0);
    v_term := (v_terms ->> 'termMonths')::integer;
    v_balloon := coalesce((v_terms ->> 'balloon')::bigint, 0);
    v_starts := coalesce((v_terms ->> 'startsOn')::date, current_date);
    v_first := coalesce((v_terms ->> 'firstDueOn')::date, (v_starts + interval '1 month')::date);
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
      raise exception 'terms hold whole minor units, a rate in basis points, a term in months and ISO dates' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  if v_kind not in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease') then
    raise exception 'kind is loan, hire_purchase, finance_lease or operating_lease' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_price is null or v_price <= 0 or v_down < 0 or v_down >= v_price or v_fees < 0 then
    raise exception 'the price is more than zero and more than the down payment, and fees are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_term is null or v_term not between 1 and 600 or v_rate not between 0 and 100000 then
    raise exception 'the term is 1 to 600 months and the rate 0 to 100000 basis points' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_principal := v_price - v_down + v_fees;
  if v_balloon < 0 or v_balloon >= v_principal then
    raise exception 'a balloon or residual is zero or more and less than the amount financed' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_first < v_starts then
    raise exception 'the first installment is due on or after the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_schedule := "better_supabase"."financing_schedule"(v_principal, v_rate, v_term, v_balloon, v_first, v_kind in ('loan', 'hire_purchase'));
  return jsonb_build_object('kind', v_kind, 'principal', v_principal::text, 'payment', (v_schedule -> 0 ->> 'amount'),
    'balloon', v_balloon::text, 'firstDueOn', v_first,
    'totalInterest', (select sum((s ->> 'interest')::bigint) from jsonb_array_elements(v_schedule) s)::text,
    'totalPayable', (v_down + (select sum((s ->> 'amount')::bigint) from jsonb_array_elements(v_schedule) s)
      + case when v_kind in ('loan', 'hire_purchase') then 0 else v_balloon end)::text,
    'installments', v_schedule);
end;
$$;
revoke execute on function "better_supabase"."quote_financing"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."quote_financing"(uuid, jsonb) to authenticated, service_role;

-- Creates a draft agreement with its schedule. terms: the quote_financing
-- terms plus { assetId, title, usageAllowance (a year), usageUnit,
-- excessPrice, currency, metadata }. fields: the extra columns to set.

create or replace function "better_supabase"."create_financing_agreement"(tenant uuid, party_type text, party_id text, terms jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_terms jsonb := coalesce(create_financing_agreement.terms, '{}'::jsonb);
  v_kind text;
  v_price bigint;
  v_down bigint;
  v_fees bigint;
  v_rate integer;
  v_term integer;
  v_balloon bigint;
  v_starts date;
  v_first date;
  v_principal bigint;
  v_schedule jsonb;
  v_asset uuid;
  v_asset_name text;
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_financing_agreement.tenant, 'financing.manage'), false)) then
    raise exception 'not allowed to manage financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  if create_financing_agreement.party_type is null or create_financing_agreement.party_id is null
    or not false then
    raise exception 'the borrower is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_PARTY_INVALID';
  end if;
  begin
    v_asset := nullif(v_terms ->> 'assetId', '')::uuid;
  exception
    when invalid_text_representation then
      raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
  end;
  if v_asset is not null then
    select a."name" into v_asset_name from "better_supabase"."assets" a
      where a."id" = v_asset and a."tenant_id" = create_financing_agreement.tenant;
    if not found then
      raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
    end if;
  end if;
  if coalesce(v_terms ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  begin
    v_kind := coalesce(nullif(v_terms ->> 'kind', ''), 'loan');
    v_price := (v_terms ->> 'price')::bigint;
    v_down := coalesce((v_terms ->> 'downPayment')::bigint, 0);
    v_fees := coalesce((v_terms ->> 'fees')::bigint, 0);
    v_rate := coalesce((v_terms ->> 'annualRateBps')::integer, 0);
    v_term := (v_terms ->> 'termMonths')::integer;
    v_balloon := coalesce((v_terms ->> 'balloon')::bigint, 0);
    v_starts := coalesce((v_terms ->> 'startsOn')::date, current_date);
    v_first := coalesce((v_terms ->> 'firstDueOn')::date, (v_starts + interval '1 month')::date);
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
      raise exception 'terms hold whole minor units, a rate in basis points, a term in months and ISO dates' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  if v_kind not in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease') then
    raise exception 'kind is loan, hire_purchase, finance_lease or operating_lease' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_price is null or v_price <= 0 or v_down < 0 or v_down >= v_price or v_fees < 0 then
    raise exception 'the price is more than zero and more than the down payment, and fees are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_term is null or v_term not between 1 and 600 or v_rate not between 0 and 100000 then
    raise exception 'the term is 1 to 600 months and the rate 0 to 100000 basis points' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_principal := v_price - v_down + v_fees;
  if v_balloon < 0 or v_balloon >= v_principal then
    raise exception 'a balloon or residual is zero or more and less than the amount financed' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_first < v_starts then
    raise exception 'the first installment is due on or after the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_schedule := "better_supabase"."financing_schedule"(v_principal, v_rate, v_term, v_balloon, v_first, v_kind in ('loan', 'hire_purchase'));
  if v_kind <> 'loan' and v_asset is null then
    raise exception 'hire purchase and leases finance an asset' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
  end if;
  begin
    insert into "better_supabase"."financing_agreements" ("tenant_id", "asset_id", "party_type", "party_id", "title", "kind", "currency",
      "price", "down_payment", "fees", "principal", "annual_rate_bps", "term_months", "balloon", "payment",
      "starts_on", "first_due_on", "usage_allowance", "usage_unit", "excess_price", "metadata", "created_by")
    values (create_financing_agreement.tenant, v_asset, create_financing_agreement.party_type, create_financing_agreement.party_id,
      coalesce(nullif(trim(v_terms ->> 'title'), ''), left(coalesce(v_asset_name, 'Loan'), 180) || ' ' || replace(v_kind, '_', ' ')),
      v_kind, v_terms ->> 'currency', v_price, v_down, v_fees, v_principal, v_rate, v_term, v_balloon, (v_schedule -> 0 ->> 'amount')::bigint,
      v_starts, v_first, (v_terms ->> 'usageAllowance')::numeric, nullif(v_terms ->> 'usageUnit', ''),
      coalesce((v_terms ->> 'excessPrice')::bigint, 0), coalesce(v_terms -> 'metadata', '{}'::jsonb), auth.uid())
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'a usage allowance and an excess price are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  insert into "better_supabase"."financing_installments" ("tenant_id", "agreement_id", "sequence", "kind", "due_on", "amount", "principal", "interest", "balance_after")
  select v_row."tenant_id", v_row."id", (s ->> 'sequence')::integer, s ->> 'kind', (s ->> 'dueOn')::date, (s ->> 'amount')::bigint,
    (s ->> 'principal')::bigint, (s ->> 'interest')::bigint, (s ->> 'balanceAfter')::bigint
  from jsonb_array_elements(v_schedule) s;
  perform "better_supabase".emit_event(
    'financing_agreement.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'assetId', v_row."asset_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'principal', v_row."principal"::text, 'payment', v_row."payment"::text, 'currency', v_row."currency"),
    'financing-agreements/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/financing'
  );
  perform better_supabase.audit_event(
    event_type => 'financing_agreement.created',
    category => 'billing',
    target_type => 'financing_agreement',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'created a financing agreement',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'assetId', v_row."asset_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'principal', v_row."principal"::text, 'payment', v_row."payment"::text, 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_financing_agreement"(uuid, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_financing_agreement"(uuid, text, text, jsonb) to authenticated, service_role;

-- Starts a draft agreement: the amount financed goes on the agreement's
-- principal account, against the amount paid out (price less the down
-- payment) and the financed fees as income. start_meter is the asset's
-- odometer or hour meter, for an operating lease's usage allowance.
-- @bsb-human-only
create or replace function "better_supabase"."activate_financing_agreement"(agreement_id uuid, start_meter numeric default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = activate_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft agreement can be activated' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.funded',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_row."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_funded', 'financing.funded:' || v_row."currency", 'Financing paid out ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -(v_row."price" - v_row."down_payment")),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_row."fees"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Amount financed', 'financing.funded:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.funded', memo_params => '{}'::jsonb);
  update "better_supabase"."financing_agreements" x set "status" = 'active', "activated_at" = now(),
      "start_meter" = activate_financing_agreement.start_meter, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event(
    'financing_agreement.activated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'assetId', v_row."asset_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'principal', v_row."principal"::text, 'payment', v_row."payment"::text, 'currency', v_row."currency"),
    'financing-agreements/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/financing'
  );
  perform better_supabase.audit_event(
    event_type => 'financing_agreement.activated',
    category => 'billing',
    target_type => 'financing_agreement',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'activated a financing agreement',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'assetId', v_row."asset_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'principal', v_row."principal"::text, 'payment', v_row."payment"::text, 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."activate_financing_agreement"(uuid, numeric) from public, anon;
grant execute on function "better_supabase"."activate_financing_agreement"(uuid, numeric) to authenticated, service_role;

-- Posts every scheduled installment of an active agreement due on or before
-- through (default today), up to max_rows: what is due moves out of the
-- principal and into interest income. Each installment posts once. Without a
-- tenant it runs for every organization and needs the service role, so a
-- scheduled job can call it.
-- @bsb-human-only
create or replace function "better_supabase"."post_due_installments"(tenant uuid default null, through date default null, max_rows integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_through date := coalesce(post_due_installments.through, current_date);
  v_max integer := least(greatest(coalesce(post_due_installments.max_rows, 500), 1), 5000);
  v_count integer := 0;
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_inst "better_supabase"."financing_installments"%rowtype;
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if post_due_installments.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'posting installments for every organization needs the service role' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', post_due_installments.tenant, 'financing.manage'), false)) then
    raise exception 'not allowed to manage financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  for v_inst in
    select y.* from "better_supabase"."financing_installments" y
    join "better_supabase"."financing_agreements" x on x."id" = y."agreement_id"
    where y."status" = 'scheduled' and y."due_on" <= v_through and x."status" = 'active'
      and (post_due_installments.tenant is null or y."tenant_id" = post_due_installments.tenant)
    order by y."due_on", y."agreement_id", y."sequence"
    limit v_max
    for update of y skip locked
  loop
    select * into v_row from "better_supabase"."financing_agreements" x where x."id" = v_inst."agreement_id";
      v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.installment',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_inst."amount"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_inst."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_inst."interest"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Installment ' || v_inst."sequence", 'financing.installment:' || v_row."id"::text || ':' || v_inst."sequence", v_inst."due_on"::timestamptz,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.installment', memo_params => jsonb_build_object('sequence', v_inst."sequence"));
      update "better_supabase"."financing_installments" y set "status" = 'posted', "transaction_id" = v_tx, "posted_at" = now()
        where y."id" = v_inst."id";
      perform "better_supabase".emit_event(
    'financing_agreement.charged',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'installmentId', v_inst."id", 'sequence', v_inst."sequence", 'dueOn', v_inst."due_on", 'amount', v_inst."amount"::text, 'currency', v_row."currency", 'transactionId', v_tx),
    'financing-agreements/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/financing'
  );
  perform better_supabase.audit_event(
    event_type => 'financing_agreement.charged',
    category => 'billing',
    target_type => 'financing_agreement',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'posted installment ' || v_inst."sequence",
    summary_params => jsonb_build_object('sequence', v_inst."sequence"),
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'installmentId', v_inst."id", 'sequence', v_inst."sequence", 'dueOn', v_inst."due_on", 'amount', v_inst."amount"::text, 'currency', v_row."currency", 'transactionId', v_tx)
  );
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."post_due_installments"(uuid, date, integer) from public, anon;
grant execute on function "better_supabase"."post_due_installments"(uuid, date, integer) to authenticated, service_role;

-- Records a payment from the borrower against what is due. With a reference
-- a second call returns the first payment.
create or replace function "better_supabase"."record_financing_payment"(agreement_id uuid, amount bigint, paid_at timestamptz default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_key text;
  v_tx uuid;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = record_financing_payment.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" = 'draft' then
    raise exception 'a draft agreement takes no payments' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if record_financing_payment.amount is null or record_financing_payment.amount <= 0 then
    raise exception 'a payment is more than zero minor units' using errcode = '22023', hint = 'FINANCING_PAYMENT_INVALID';
  end if;
  v_key := case when nullif(trim(record_financing_payment.reference), '') is not null
    then 'financing.payment:' || v_row."id"::text || ':' || trim(record_financing_payment.reference) end;
  select x."id" into v_tx from "better_supabase"."ledger_transactions" x
    where x."tenant_id" = v_row."tenant_id" and x."idempotency_key" = v_key;
  if v_tx is null then
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.payment',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_cash', 'financing.cash:' || v_row."currency", 'Financing cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', record_financing_payment.amount),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -record_financing_payment.amount)),
      'financing', v_row."id"::text, 'Payment', v_key, record_financing_payment.paid_at,
      jsonb_strip_nulls(jsonb_build_object('financingAgreementId', v_row."id", 'reference', nullif(trim(record_financing_payment.reference), ''))),
      memo_key => 'financing.payment', memo_params => '{}'::jsonb);
    perform "better_supabase".emit_event(
    'financing_agreement.paid',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'transactionId', v_tx, 'amount', record_financing_payment.amount::text, 'currency', v_row."currency"),
    'financing-agreements/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/financing'
  );
  perform better_supabase.audit_event(
    event_type => 'financing_agreement.paid',
    category => 'billing',
    target_type => 'financing_agreement',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'recorded a financing payment',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'transactionId', v_tx, 'amount', record_financing_payment.amount::text, 'currency', v_row."currency")
  );
  end if;
  return jsonb_build_object('transactionId', v_tx, 'agreementId', v_row."id", 'amount', record_financing_payment.amount::text,
    'currency', v_row."currency", 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text);
end;
$$;
revoke execute on function "better_supabase"."record_financing_payment"(uuid, bigint, timestamptz, text) from public, anon;
grant execute on function "better_supabase"."record_financing_payment"(uuid, bigint, timestamptz, text) to authenticated, service_role;

-- What it takes to pay an active agreement off on payoff_on (default today):
-- what is due and unpaid, the principal outstanding once the installments
-- due by then are posted, the interest accrued since the last of them (on a
-- 365-day year), and a fee.
create or replace function "better_supabase"."quote_financing_payoff"(agreement_id uuid, payoff_on date default null, fee bigint default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_on date := coalesce(quote_financing_payoff.payoff_on, current_date);
  v_due_unposted bigint;
  v_principal_unposted bigint;
  v_since date;
  v_outstanding bigint;
  v_accrued bigint;
  v_arrears bigint;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = quote_financing_payoff.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active agreement can be paid off' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if coalesce(quote_financing_payoff.fee, 0) < 0 then
    raise exception 'a payoff fee is zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  select coalesce(sum(y."amount"), 0), coalesce(sum(y."principal"), 0) into v_due_unposted, v_principal_unposted
    from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled' and y."due_on" <= v_on;
  select coalesce(max(y."due_on"), v_row."starts_on") into v_since
    from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" <> 'cancelled' and y."due_on" <= v_on;
  v_outstanding := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0) - v_principal_unposted;
  v_arrears := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0) + v_due_unposted;
  v_accrued := round(v_outstanding * v_row."annual_rate_bps" / 10000.0 * greatest(v_on - v_since, 0) / 365.0);
  return jsonb_build_object('agreementId', v_row."id", 'payoffOn', v_on, 'currency', v_row."currency",
    'arrears', v_arrears::text, 'outstandingPrincipal', v_outstanding::text, 'accruedInterest', v_accrued::text,
    'fee', coalesce(quote_financing_payoff.fee, 0)::text,
    'total', (v_arrears + v_outstanding + v_accrued + coalesce(quote_financing_payoff.fee, 0))::text);
end;
$$;
revoke execute on function "better_supabase"."quote_financing_payoff"(uuid, date, bigint) from public, anon;
grant execute on function "better_supabase"."quote_financing_payoff"(uuid, date, bigint) to authenticated, service_role;

-- Pays an active agreement off early on settles_on (default today): the
-- installments due by then post, the outstanding principal, the accrued
-- interest and the fee become due at once, and the rest of the schedule is
-- cancelled. Record the borrower's payment with record_financing_payment.
-- @bsb-human-only
create or replace function "better_supabase"."settle_financing_agreement"(agreement_id uuid, settles_on date default null, fee bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_inst "better_supabase"."financing_installments"%rowtype;
  v_on date := coalesce(settle_financing_agreement.settles_on, current_date);
  v_quote jsonb;
  v_outstanding bigint;
  v_accrued bigint;
  v_fee bigint := coalesce(settle_financing_agreement.fee, 0);
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = settle_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  v_quote := "better_supabase"."quote_financing_payoff"(v_row."id", v_on, v_fee);
  for v_inst in
    select * from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled' and y."due_on" <= v_on
    order by y."sequence" for update
  loop
      v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.installment',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_inst."amount"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_inst."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_inst."interest"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Installment ' || v_inst."sequence", 'financing.installment:' || v_row."id"::text || ':' || v_inst."sequence", v_inst."due_on"::timestamptz,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.installment', memo_params => jsonb_build_object('sequence', v_inst."sequence"));
      update "better_supabase"."financing_installments" y set "status" = 'posted', "transaction_id" = v_tx, "posted_at" = now()
        where y."id" = v_inst."id";
      perform "better_supabase".emit_event(
    'financing_agreement.charged',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'installmentId', v_inst."id", 'sequence', v_inst."sequence", 'dueOn', v_inst."due_on", 'amount', v_inst."amount"::text, 'currency', v_row."currency", 'transactionId', v_tx),
    'financing-agreements/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/financing'
  );
  perform better_supabase.audit_event(
    event_type => 'financing_agreement.charged',
    category => 'billing',
    target_type => 'financing_agreement',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'posted installment ' || v_inst."sequence",
    summary_params => jsonb_build_object('sequence', v_inst."sequence"),
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'installmentId', v_inst."id", 'sequence', v_inst."sequence", 'dueOn', v_inst."due_on", 'amount', v_inst."amount"::text, 'currency', v_row."currency", 'transactionId', v_tx)
  );
  end loop;
  update "better_supabase"."financing_installments" y set "status" = 'cancelled' where y."agreement_id" = v_row."id" and y."status" = 'scheduled';
  v_outstanding := (v_quote ->> 'outstandingPrincipal')::bigint;
  v_accrued := (v_quote ->> 'accruedInterest')::bigint;
  if v_outstanding + v_accrued + v_fee > 0 then
    perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.settlement',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_outstanding + v_accrued + v_fee),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_outstanding),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -(v_accrued + v_fee)))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Early settlement', 'financing.settlement:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.settlement', memo_params => '{}'::jsonb);
  end if;
  update "better_supabase"."financing_agreements" x set "status" = 'settled', "ended_on" = v_on, "end_reason" = 'Settled early', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event(
    'financing_agreement.settled',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'assetId', v_row."asset_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'principal', v_row."principal"::text, 'payment', v_row."payment"::text, 'currency', v_row."currency"),
    'financing-agreements/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/financing'
  );
  perform better_supabase.audit_event(
    event_type => 'financing_agreement.settled',
    category => 'billing',
    target_type => 'financing_agreement',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'settled a financing agreement',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'assetId', v_row."asset_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'principal', v_row."principal"::text, 'payment', v_row."payment"::text, 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."settle_financing_agreement"(uuid, date, bigint) from public, anon;
grant execute on function "better_supabase"."settle_financing_agreement"(uuid, date, bigint) to authenticated, service_role;

-- Ends an agreement whose installments have all posted. A loan or hire
-- purchase is repaid (and the asset is the borrower's). A lease ends with
-- the residual value bought by the lessee when purchase, or the asset
-- returned at that value; with end_meter, usage past the yearly allowance
-- over the term is charged at the excess price.
-- @bsb-human-only
create or replace function "better_supabase"."complete_financing_agreement"(agreement_id uuid, end_meter numeric default null, purchase boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_left bigint;
  v_excess numeric;
  v_charge bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = complete_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active agreement can be completed' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled') then
    raise exception 'installments are still scheduled; post them or settle the agreement' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if complete_financing_agreement.end_meter is not null and v_row."start_meter" is not null
    and complete_financing_agreement.end_meter < v_row."start_meter" then
    raise exception 'the meter reads less than at the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_left := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0);
  if v_left > 0 then
    if v_row."kind" in ('loan', 'hire_purchase') or coalesce(complete_financing_agreement.purchase, false) then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.residual',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Residual value', 'financing.residual:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.residual', memo_params => '{}'::jsonb);
    else
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.residual',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_returned', 'financing.returned:' || v_row."currency", 'Financed assets returned ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Residual value', 'financing.residual:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.residual', memo_params => '{}'::jsonb);
    end if;
  end if;
  v_excess := complete_financing_agreement.end_meter - v_row."start_meter" - v_row."usage_allowance" * v_row."term_months" / 12.0;
  if v_row."excess_price" > 0 and v_excess > 0 then
    v_charge := round(v_excess * v_row."excess_price");
    perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.excess_usage',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_charge),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_charge))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Usage past the allowance', 'financing.excess_usage:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.excess_usage', memo_params => jsonb_build_object('excess', v_excess));
  end if;
  update "better_supabase"."financing_agreements" x set "status" = 'completed', "end_meter" = complete_financing_agreement.end_meter, "ended_on" = current_date,
      "end_reason" = case when x."kind" in ('loan', 'hire_purchase') then 'Repaid'
        when coalesce(complete_financing_agreement.purchase, false) then 'Purchased' else 'Returned' end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event(
    'financing_agreement.completed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'assetId', v_row."asset_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'principal', v_row."principal"::text, 'payment', v_row."payment"::text, 'currency', v_row."currency"),
    'financing-agreements/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/financing'
  );
  perform better_supabase.audit_event(
    event_type => 'financing_agreement.completed',
    category => 'billing',
    target_type => 'financing_agreement',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'completed a financing agreement',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'assetId', v_row."asset_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'principal', v_row."principal"::text, 'payment', v_row."payment"::text, 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."complete_financing_agreement"(uuid, numeric, boolean) from public, anon;
grant execute on function "better_supabase"."complete_financing_agreement"(uuid, numeric, boolean) to authenticated, service_role;

-- Ends an agreement before its term. A draft ends without touching the
-- ledger. An active agreement (a default, a repossession) cancels the rest
-- of the schedule and calls in the outstanding principal: it becomes due.
-- @bsb-human-only
create or replace function "better_supabase"."terminate_financing_agreement"(agreement_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_left bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = terminate_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" not in ('draft', 'active') then
    raise exception 'this agreement has already ended' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  update "better_supabase"."financing_installments" y set "status" = 'cancelled' where y."agreement_id" = v_row."id" and y."status" = 'scheduled';
  if v_row."status" = 'active' then
    v_left := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0);
    if v_left > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.called_in',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Outstanding principal called in', 'financing.called_in:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.called_in', memo_params => '{}'::jsonb);
    end if;
  end if;
  update "better_supabase"."financing_agreements" x set "status" = 'terminated', "ended_on" = current_date,
      "end_reason" = nullif(trim(terminate_financing_agreement.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event(
    'financing_agreement.ended',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'assetId', v_row."asset_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'principal', v_row."principal"::text, 'payment', v_row."payment"::text, 'currency', v_row."currency"),
    'financing-agreements/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/financing'
  );
  perform better_supabase.audit_event(
    event_type => 'financing_agreement.ended',
    category => 'billing',
    target_type => 'financing_agreement',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'terminated a financing agreement',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'assetId', v_row."asset_id", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'principal', v_row."principal"::text, 'payment', v_row."payment"::text, 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."terminate_financing_agreement"(uuid, text) from public, anon;
grant execute on function "better_supabase"."terminate_financing_agreement"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."get_financing_agreement"(agreement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = get_financing_agreement.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_financing_agreement"(uuid) from public, anon;
grant execute on function "better_supabase"."get_financing_agreement"(uuid) to authenticated, service_role;

-- Agreements, latest start first. filters is { status, kind, assetId,
-- partyType, partyId (each a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_financing_agreements"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_financing_agreements.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_financing_agreements.tenant, 'financing.read'), false)) then
    raise exception 'not allowed to read financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
      select 1 from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startsOn', 'createdAt') then
    raise exception 'sort is one of startsOn, createdAt' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_on", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."starts_on" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."starts_on" <= (v_after ->> 0)::date
          and (
            (x."starts_on" < (v_after ->> 0)::date)
            or (x."starts_on" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."starts_on" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_on", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."starts_on" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."starts_on" <= (v_after ->> 0)::date
          and (
            (x."starts_on" < (v_after ->> 0)::date)
            or (x."starts_on" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."starts_on" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_financing_agreements"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_financing_agreements"(uuid, jsonb) to authenticated, service_role;

-- An agreement's schedule, in order.
create or replace function "better_supabase"."list_financing_installments"(agreement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = list_financing_installments.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'agreementId', y."agreement_id", 'sequence', y."sequence",
      'kind', y."kind", 'dueOn', y."due_on", 'amount', y."amount"::text,
      'principal', y."principal"::text, 'interest', y."interest"::text,
      'balanceAfter', y."balance_after"::text, 'status', y."status",
      'transactionId', y."transaction_id", 'postedAt', y."posted_at", 'currency', v_row."currency") order by y."sequence"), '[]'::jsonb)
    from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id"
  );
end;
$$;
revoke execute on function "better_supabase"."list_financing_installments"(uuid) from public, anon;
grant execute on function "better_supabase"."list_financing_installments"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."financing_agreements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."financing_agreements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."financing_agreements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."financing_agreements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."financing_installments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."financing_installments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."financing_installments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."financing_installments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."financing_agreements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.financing_agreements deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"financing_agreement","event_prefix":"financing_agreement"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_190_financing.sql
-- better-supabase module: financing
-- @bsb-block-data financing
-- @bsb-hash sha256:d794ce6b2696275828fa7c15b7c851f90e80f4d52a7df328882d750d6e619c99
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('financing', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_190_financing.sql
-- better-supabase module: financing
-- @bsb-block financing@1 managed
-- @bsb-hash sha256:4bc83cbfbea1a305a761ca718384011729d2bd97b40fe61fad3d14c267048db0
-- Loans, hire purchase, and finance and operating leases of assets to parties: monthly annuity schedules with down payment, financed fees, APR, balloon or residual value, installments posted on the ledger when due and split into principal and interest, payoff quotes and early settlement, purchase or return at the end with excess usage charged, and termination that calls in the outstanding principal.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Financing: loans, hire purchase, and finance and operating leases repaid in
-- monthly annuity installments with a balloon or residual value. The schedule
-- splits each installment into principal and interest; installments post on
-- the ledger when due, and an early payoff, a purchase at the residual or a
-- return with excess usage closes the agreement.

-- A loan, hire purchase or lease of an asset (or of nothing, for a plain
-- loan) to a party, repaid in monthly installments with an optional balloon
-- or residual value. Money is minor units (ADR 0037).
create table "app_private"."financing_agreements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "asset_id" uuid references "better_supabase"."assets" ("id") on delete restrict,
  -- The borrower or lessee: a registered subject such as a contact.
  "party_type" text not null,
  "party_id" text not null,
  "title" text not null constraint bsb_financing_agreements_title_check check (length("title") >= 1 and length("title") <= 200),
  "kind" text not null constraint bsb_financing_agreements_kind_check check ("kind" in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease')),
  "status" text not null default 'draft' constraint bsb_financing_agreements_status_check check ("status" in ('draft', 'active', 'completed', 'settled', 'terminated')),
  "currency" char(3) not null constraint bsb_financing_agreements_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- The cash price of the asset, or the loan amount.
  "price" bigint not null constraint bsb_financing_agreements_price_check check ("price" > 0),
  "down_payment" bigint not null default 0 constraint bsb_financing_agreements_down_payment_check check ("down_payment" >= 0),
  -- Fees added to the amount financed, such as an arrangement fee.
  "fees" bigint not null default 0 constraint bsb_financing_agreements_fees_check check ("fees" >= 0),
  -- price - down_payment + fees: the amount financed.
  "principal" bigint not null constraint bsb_financing_agreements_principal_check check ("principal" > 0),
  -- The nominal yearly interest rate in basis points: 599 is 5.99%.
  "annual_rate_bps" integer not null constraint bsb_financing_agreements_annual_rate_bps_check check ("annual_rate_bps" >= 0 and "annual_rate_bps" <= 100000),
  "term_months" integer not null constraint bsb_financing_agreements_term_months_check check ("term_months" >= 1 and "term_months" <= 600),
  -- A loan's or hire purchase's last, larger payment, or a lease's residual
  -- value: what the lessee pays to keep the asset at the end.
  "balloon" bigint not null default 0 constraint bsb_financing_agreements_balloon_check check ("balloon" >= 0),
  -- Each monthly installment.
  "payment" bigint not null constraint bsb_financing_agreements_payment_check check ("payment" >= 0),
  "starts_on" date not null,
  "first_due_on" date not null,
  -- An operating lease's yearly usage allowance, such as 15 000 km, and the
  -- price per usage unit past it, charged at the end.
  "usage_allowance" numeric constraint bsb_financing_agreements_usage_allowance_check check ("usage_allowance" is null or "usage_allowance" >= 0),
  "usage_unit" text constraint bsb_financing_agreements_usage_unit_check check ("usage_unit" is null or length("usage_unit") >= 1 and length("usage_unit") <= 40),
  "excess_price" bigint not null default 0 constraint bsb_financing_agreements_excess_price_check check ("excess_price" >= 0),
  "start_meter" numeric,
  "end_meter" numeric,
  "activated_at" timestamptz,
  "ended_on" date,
  "end_reason" text constraint bsb_financing_agreements_end_reason_check check ("end_reason" is null or length("end_reason") <= 2000),
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_financing_agreements_check check ("down_payment" < "price"),
  constraint bsb_financing_agreements_check1 check ("balloon" < "principal"),
  constraint bsb_financing_agreements_check2 check ("first_due_on" >= "starts_on")
);
create index "financing_agreements_tenant_idx" on "app_private"."financing_agreements" ("tenant_id", "status", "starts_on" desc);
create index "financing_agreements_asset_idx" on "app_private"."financing_agreements" ("asset_id") where "asset_id" is not null;
create index "financing_agreements_party_idx" on "app_private"."financing_agreements" ("tenant_id", "party_type", "party_id");
alter table "app_private"."financing_agreements" enable row level security;
revoke all on "app_private"."financing_agreements" from public, anon, authenticated;
grant select on "app_private"."financing_agreements" to authenticated;
grant all on "app_private"."financing_agreements" to service_role;
create policy bsb_financing_agreements_read on "app_private"."financing_agreements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))));

-- The repayment schedule: one row per monthly installment with its principal
-- and interest, and a loan's balloon. Each posts on the ledger once, when due.
create table "app_private"."financing_installments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "agreement_id" uuid not null references "app_private"."financing_agreements" ("id") on delete cascade,
  "sequence" integer not null constraint bsb_financing_installments_sequence_check check ("sequence" >= 1),
  "kind" text not null default 'regular' constraint bsb_financing_installments_kind_check check ("kind" in ('regular', 'balloon')),
  "due_on" date not null,
  "amount" bigint not null constraint bsb_financing_installments_amount_check check ("amount" >= 0),
  "principal" bigint not null,
  "interest" bigint not null constraint bsb_financing_installments_interest_check check ("interest" >= 0),
  "balance_after" bigint not null constraint bsb_financing_installments_balance_after_check check ("balance_after" >= 0),
  "status" text not null default 'scheduled' constraint bsb_financing_installments_status_check check ("status" in ('scheduled', 'posted', 'cancelled')),
  "transaction_id" uuid,
  "posted_at" timestamptz,
  unique ("agreement_id", "sequence"),
  constraint bsb_financing_installments_check check ("amount" = "principal" + "interest")
);
create index "financing_installments_due_idx" on "app_private"."financing_installments" ("tenant_id", "status", "due_on");
create index "financing_installments_transaction_idx" on "app_private"."financing_installments" ("transaction_id") where "transaction_id" is not null;
alter table "app_private"."financing_installments" enable row level security;
revoke all on "app_private"."financing_installments" from public, anon, authenticated;
grant select on "app_private"."financing_installments" to authenticated;
grant all on "app_private"."financing_installments" to service_role;
create policy bsb_financing_installments_read on "app_private"."financing_installments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))));

-- The monthly annuity schedule of an amount financed: each installment's
-- interest on the balance at annual_rate_bps / 12, the rest off the
-- principal, so the balance reaches balloon after term_months. The last
-- installment takes the rounding. With schedule_balloon the balloon is a
-- last installment of its own on the same day; a lease keeps it as the
-- residual value instead. Pure arithmetic over its arguments.
create or replace function "app_private"."financing_schedule"(principal bigint, annual_rate_bps integer, term_months integer, balloon bigint, first_due_on date, schedule_balloon boolean)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_r numeric := financing_schedule.annual_rate_bps / 120000.0;
  v_n integer := financing_schedule.term_months;
  v_balance bigint := financing_schedule.principal;
  v_pay bigint;
  v_interest bigint;
  v_part bigint;
  v_due date;
  v_out jsonb := '[]'::jsonb;
begin
  if v_r = 0 then
    v_pay := round((financing_schedule.principal - financing_schedule.balloon)::numeric / v_n);
  else
    v_pay := round((financing_schedule.principal - financing_schedule.balloon / power(1 + v_r, v_n)) * v_r / (1 - power(1 + v_r, -v_n)));
  end if;
  for v_k in 1..v_n loop
    v_interest := round(v_balance * v_r);
    v_part := case when v_k = v_n then v_balance - financing_schedule.balloon else least(v_pay - v_interest, v_balance - financing_schedule.balloon) end;
    v_balance := v_balance - v_part;
    v_due := (financing_schedule.first_due_on + make_interval(months => v_k - 1))::date;
    v_out := v_out || jsonb_build_object('sequence', v_k, 'kind', 'regular', 'dueOn', v_due, 'amount', (v_part + v_interest)::text,
      'principal', v_part::text, 'interest', v_interest::text, 'balanceAfter', v_balance::text);
  end loop;
  if financing_schedule.schedule_balloon and financing_schedule.balloon > 0 then
    v_out := v_out || jsonb_build_object('sequence', v_n + 1, 'kind', 'balloon', 'dueOn', v_due, 'amount', financing_schedule.balloon::text,
      'principal', financing_schedule.balloon::text, 'interest', '0', 'balanceAfter', '0');
  end if;
  return v_out;
end;
$$;
revoke execute on function "app_private"."financing_schedule"(bigint, integer, integer, bigint, date, boolean) from public, anon, authenticated;

-- The installments, payment and total interest of terms, without saving
-- anything. terms: { kind, price, downPayment, fees, annualRateBps,
-- termMonths, balloon, startsOn, firstDueOn }; money is minor units.
create or replace function "app_private"."quote_financing"(tenant uuid, terms jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_terms jsonb := coalesce(quote_financing.terms, '{}'::jsonb);
  v_kind text;
  v_price bigint;
  v_down bigint;
  v_fees bigint;
  v_rate integer;
  v_term integer;
  v_balloon bigint;
  v_starts date;
  v_first date;
  v_principal bigint;
  v_schedule jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', quote_financing.tenant, 'financing.read'), false)) then
    raise exception 'not allowed to read financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  begin
    v_kind := coalesce(nullif(v_terms ->> 'kind', ''), 'loan');
    v_price := (v_terms ->> 'price')::bigint;
    v_down := coalesce((v_terms ->> 'downPayment')::bigint, 0);
    v_fees := coalesce((v_terms ->> 'fees')::bigint, 0);
    v_rate := coalesce((v_terms ->> 'annualRateBps')::integer, 0);
    v_term := (v_terms ->> 'termMonths')::integer;
    v_balloon := coalesce((v_terms ->> 'balloon')::bigint, 0);
    v_starts := coalesce((v_terms ->> 'startsOn')::date, current_date);
    v_first := coalesce((v_terms ->> 'firstDueOn')::date, (v_starts + interval '1 month')::date);
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
      raise exception 'terms hold whole minor units, a rate in basis points, a term in months and ISO dates' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  if v_kind not in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease') then
    raise exception 'kind is loan, hire_purchase, finance_lease or operating_lease' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_price is null or v_price <= 0 or v_down < 0 or v_down >= v_price or v_fees < 0 then
    raise exception 'the price is more than zero and more than the down payment, and fees are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_term is null or v_term not between 1 and 600 or v_rate not between 0 and 100000 then
    raise exception 'the term is 1 to 600 months and the rate 0 to 100000 basis points' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_principal := v_price - v_down + v_fees;
  if v_balloon < 0 or v_balloon >= v_principal then
    raise exception 'a balloon or residual is zero or more and less than the amount financed' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_first < v_starts then
    raise exception 'the first installment is due on or after the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_schedule := "app_private"."financing_schedule"(v_principal, v_rate, v_term, v_balloon, v_first, v_kind in ('loan', 'hire_purchase'));
  return jsonb_build_object('kind', v_kind, 'principal', v_principal::text, 'payment', (v_schedule -> 0 ->> 'amount'),
    'balloon', v_balloon::text, 'firstDueOn', v_first,
    'totalInterest', (select sum((s ->> 'interest')::bigint) from jsonb_array_elements(v_schedule) s)::text,
    'totalPayable', (v_down + (select sum((s ->> 'amount')::bigint) from jsonb_array_elements(v_schedule) s)
      + case when v_kind in ('loan', 'hire_purchase') then 0 else v_balloon end)::text,
    'installments', v_schedule);
end;
$$;
revoke execute on function "app_private"."quote_financing"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."quote_financing"(uuid, jsonb) to authenticated, service_role;

-- Creates a draft agreement with its schedule. terms: the quote_financing
-- terms plus { assetId, title, usageAllowance (a year), usageUnit,
-- excessPrice, currency, metadata }. fields: the extra columns to set.

create or replace function "app_private"."create_financing_agreement"(tenant uuid, party_type text, party_id text, terms jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_terms jsonb := coalesce(create_financing_agreement.terms, '{}'::jsonb);
  v_kind text;
  v_price bigint;
  v_down bigint;
  v_fees bigint;
  v_rate integer;
  v_term integer;
  v_balloon bigint;
  v_starts date;
  v_first date;
  v_principal bigint;
  v_schedule jsonb;
  v_asset uuid;
  v_asset_name text;
  v_row "app_private"."financing_agreements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_financing_agreement.tenant, 'financing.manage'), false)) then
    raise exception 'not allowed to manage financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  if create_financing_agreement.party_type is null or create_financing_agreement.party_id is null
    or not false then
    raise exception 'the borrower is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_PARTY_INVALID';
  end if;
  begin
    v_asset := nullif(v_terms ->> 'assetId', '')::uuid;
  exception
    when invalid_text_representation then
      raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
  end;
  if v_asset is not null then
    select a."name" into v_asset_name from "better_supabase"."assets" a
      where a."id" = v_asset and a."tenant_id" = create_financing_agreement.tenant;
    if not found then
      raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
    end if;
  end if;
  if coalesce(v_terms ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  begin
    v_kind := coalesce(nullif(v_terms ->> 'kind', ''), 'loan');
    v_price := (v_terms ->> 'price')::bigint;
    v_down := coalesce((v_terms ->> 'downPayment')::bigint, 0);
    v_fees := coalesce((v_terms ->> 'fees')::bigint, 0);
    v_rate := coalesce((v_terms ->> 'annualRateBps')::integer, 0);
    v_term := (v_terms ->> 'termMonths')::integer;
    v_balloon := coalesce((v_terms ->> 'balloon')::bigint, 0);
    v_starts := coalesce((v_terms ->> 'startsOn')::date, current_date);
    v_first := coalesce((v_terms ->> 'firstDueOn')::date, (v_starts + interval '1 month')::date);
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
      raise exception 'terms hold whole minor units, a rate in basis points, a term in months and ISO dates' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  if v_kind not in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease') then
    raise exception 'kind is loan, hire_purchase, finance_lease or operating_lease' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_price is null or v_price <= 0 or v_down < 0 or v_down >= v_price or v_fees < 0 then
    raise exception 'the price is more than zero and more than the down payment, and fees are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_term is null or v_term not between 1 and 600 or v_rate not between 0 and 100000 then
    raise exception 'the term is 1 to 600 months and the rate 0 to 100000 basis points' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_principal := v_price - v_down + v_fees;
  if v_balloon < 0 or v_balloon >= v_principal then
    raise exception 'a balloon or residual is zero or more and less than the amount financed' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_first < v_starts then
    raise exception 'the first installment is due on or after the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_schedule := "app_private"."financing_schedule"(v_principal, v_rate, v_term, v_balloon, v_first, v_kind in ('loan', 'hire_purchase'));
  if v_kind <> 'loan' and v_asset is null then
    raise exception 'hire purchase and leases finance an asset' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
  end if;
  begin
    insert into "app_private"."financing_agreements" ("tenant_id", "asset_id", "party_type", "party_id", "title", "kind", "currency",
      "price", "down_payment", "fees", "principal", "annual_rate_bps", "term_months", "balloon", "payment",
      "starts_on", "first_due_on", "usage_allowance", "usage_unit", "excess_price", "metadata", "created_by")
    values (create_financing_agreement.tenant, v_asset, create_financing_agreement.party_type, create_financing_agreement.party_id,
      coalesce(nullif(trim(v_terms ->> 'title'), ''), left(coalesce(v_asset_name, 'Loan'), 180) || ' ' || replace(v_kind, '_', ' ')),
      v_kind, v_terms ->> 'currency', v_price, v_down, v_fees, v_principal, v_rate, v_term, v_balloon, (v_schedule -> 0 ->> 'amount')::bigint,
      v_starts, v_first, (v_terms ->> 'usageAllowance')::numeric, nullif(v_terms ->> 'usageUnit', ''),
      coalesce((v_terms ->> 'excessPrice')::bigint, 0), coalesce(v_terms -> 'metadata', '{}'::jsonb), auth.uid())
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'a usage allowance and an excess price are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  insert into "app_private"."financing_installments" ("tenant_id", "agreement_id", "sequence", "kind", "due_on", "amount", "principal", "interest", "balance_after")
  select v_row."tenant_id", v_row."id", (s ->> 'sequence')::integer, s ->> 'kind', (s ->> 'dueOn')::date, (s ->> 'amount')::bigint,
    (s ->> 'principal')::bigint, (s ->> 'interest')::bigint, (s ->> 'balanceAfter')::bigint
  from jsonb_array_elements(v_schedule) s;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "app_private"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."create_financing_agreement"(uuid, text, text, jsonb) from public, anon;
grant execute on function "app_private"."create_financing_agreement"(uuid, text, text, jsonb) to authenticated, service_role;

-- Starts a draft agreement: the amount financed goes on the agreement's
-- principal account, against the amount paid out (price less the down
-- payment) and the financed fees as income. start_meter is the asset's
-- odometer or hour meter, for an operating lease's usage allowance.
-- @bsb-human-only
create or replace function "app_private"."activate_financing_agreement"(agreement_id uuid, start_meter numeric default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."financing_agreements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."financing_agreements" x where x."id" = activate_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft agreement can be activated' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.funded',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_row."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_funded', 'financing.funded:' || v_row."currency", 'Financing paid out ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -(v_row."price" - v_row."down_payment")),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_row."fees"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Amount financed', 'financing.funded:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.funded', memo_params => '{}'::jsonb);
  update "app_private"."financing_agreements" x set "status" = 'active', "activated_at" = now(),
      "start_meter" = activate_financing_agreement.start_meter, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "app_private"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."activate_financing_agreement"(uuid, numeric) from public, anon;
grant execute on function "app_private"."activate_financing_agreement"(uuid, numeric) to authenticated, service_role;

-- Posts every scheduled installment of an active agreement due on or before
-- through (default today), up to max_rows: what is due moves out of the
-- principal and into interest income. Each installment posts once. Without a
-- tenant it runs for every organization and needs the service role, so a
-- scheduled job can call it.
-- @bsb-human-only
create or replace function "app_private"."post_due_installments"(tenant uuid default null, through date default null, max_rows integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_through date := coalesce(post_due_installments.through, current_date);
  v_max integer := least(greatest(coalesce(post_due_installments.max_rows, 500), 1), 5000);
  v_count integer := 0;
  v_row "app_private"."financing_agreements"%rowtype;
  v_inst "app_private"."financing_installments"%rowtype;
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if post_due_installments.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'posting installments for every organization needs the service role' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', post_due_installments.tenant, 'financing.manage'), false)) then
    raise exception 'not allowed to manage financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  for v_inst in
    select y.* from "app_private"."financing_installments" y
    join "app_private"."financing_agreements" x on x."id" = y."agreement_id"
    where y."status" = 'scheduled' and y."due_on" <= v_through and x."status" = 'active'
      and (post_due_installments.tenant is null or y."tenant_id" = post_due_installments.tenant)
    order by y."due_on", y."agreement_id", y."sequence"
    limit v_max
    for update of y skip locked
  loop
    select * into v_row from "app_private"."financing_agreements" x where x."id" = v_inst."agreement_id";
      v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.installment',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_inst."amount"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_inst."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_inst."interest"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Installment ' || v_inst."sequence", 'financing.installment:' || v_row."id"::text || ':' || v_inst."sequence", v_inst."due_on"::timestamptz,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.installment', memo_params => jsonb_build_object('sequence', v_inst."sequence"));
      update "app_private"."financing_installments" y set "status" = 'posted', "transaction_id" = v_tx, "posted_at" = now()
        where y."id" = v_inst."id";
      null;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "app_private"."post_due_installments"(uuid, date, integer) from public, anon;
grant execute on function "app_private"."post_due_installments"(uuid, date, integer) to authenticated, service_role;

-- Records a payment from the borrower against what is due. With a reference
-- a second call returns the first payment.
create or replace function "app_private"."record_financing_payment"(agreement_id uuid, amount bigint, paid_at timestamptz default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."financing_agreements"%rowtype;
  v_key text;
  v_tx uuid;
begin
  select * into v_row from "app_private"."financing_agreements" x where x."id" = record_financing_payment.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" = 'draft' then
    raise exception 'a draft agreement takes no payments' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if record_financing_payment.amount is null or record_financing_payment.amount <= 0 then
    raise exception 'a payment is more than zero minor units' using errcode = '22023', hint = 'FINANCING_PAYMENT_INVALID';
  end if;
  v_key := case when nullif(trim(record_financing_payment.reference), '') is not null
    then 'financing.payment:' || v_row."id"::text || ':' || trim(record_financing_payment.reference) end;
  select x."id" into v_tx from "better_supabase"."ledger_transactions" x
    where x."tenant_id" = v_row."tenant_id" and x."idempotency_key" = v_key;
  if v_tx is null then
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.payment',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_cash', 'financing.cash:' || v_row."currency", 'Financing cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', record_financing_payment.amount),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -record_financing_payment.amount)),
      'financing', v_row."id"::text, 'Payment', v_key, record_financing_payment.paid_at,
      jsonb_strip_nulls(jsonb_build_object('financingAgreementId', v_row."id", 'reference', nullif(trim(record_financing_payment.reference), ''))),
      memo_key => 'financing.payment', memo_params => '{}'::jsonb);
    null;
  end if;
  return jsonb_build_object('transactionId', v_tx, 'agreementId', v_row."id", 'amount', record_financing_payment.amount::text,
    'currency', v_row."currency", 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text);
end;
$$;
revoke execute on function "app_private"."record_financing_payment"(uuid, bigint, timestamptz, text) from public, anon;
grant execute on function "app_private"."record_financing_payment"(uuid, bigint, timestamptz, text) to authenticated, service_role;

-- What it takes to pay an active agreement off on payoff_on (default today):
-- what is due and unpaid, the principal outstanding once the installments
-- due by then are posted, the interest accrued since the last of them (on a
-- 365-day year), and a fee.
create or replace function "app_private"."quote_financing_payoff"(agreement_id uuid, payoff_on date default null, fee bigint default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."financing_agreements"%rowtype;
  v_on date := coalesce(quote_financing_payoff.payoff_on, current_date);
  v_due_unposted bigint;
  v_principal_unposted bigint;
  v_since date;
  v_outstanding bigint;
  v_accrued bigint;
  v_arrears bigint;
begin
  select * into v_row from "app_private"."financing_agreements" x where x."id" = quote_financing_payoff.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active agreement can be paid off' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if coalesce(quote_financing_payoff.fee, 0) < 0 then
    raise exception 'a payoff fee is zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  select coalesce(sum(y."amount"), 0), coalesce(sum(y."principal"), 0) into v_due_unposted, v_principal_unposted
    from "app_private"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled' and y."due_on" <= v_on;
  select coalesce(max(y."due_on"), v_row."starts_on") into v_since
    from "app_private"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" <> 'cancelled' and y."due_on" <= v_on;
  v_outstanding := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0) - v_principal_unposted;
  v_arrears := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0) + v_due_unposted;
  v_accrued := round(v_outstanding * v_row."annual_rate_bps" / 10000.0 * greatest(v_on - v_since, 0) / 365.0);
  return jsonb_build_object('agreementId', v_row."id", 'payoffOn', v_on, 'currency', v_row."currency",
    'arrears', v_arrears::text, 'outstandingPrincipal', v_outstanding::text, 'accruedInterest', v_accrued::text,
    'fee', coalesce(quote_financing_payoff.fee, 0)::text,
    'total', (v_arrears + v_outstanding + v_accrued + coalesce(quote_financing_payoff.fee, 0))::text);
end;
$$;
revoke execute on function "app_private"."quote_financing_payoff"(uuid, date, bigint) from public, anon;
grant execute on function "app_private"."quote_financing_payoff"(uuid, date, bigint) to authenticated, service_role;

-- Pays an active agreement off early on settles_on (default today): the
-- installments due by then post, the outstanding principal, the accrued
-- interest and the fee become due at once, and the rest of the schedule is
-- cancelled. Record the borrower's payment with record_financing_payment.
-- @bsb-human-only
create or replace function "app_private"."settle_financing_agreement"(agreement_id uuid, settles_on date default null, fee bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."financing_agreements"%rowtype;
  v_inst "app_private"."financing_installments"%rowtype;
  v_on date := coalesce(settle_financing_agreement.settles_on, current_date);
  v_quote jsonb;
  v_outstanding bigint;
  v_accrued bigint;
  v_fee bigint := coalesce(settle_financing_agreement.fee, 0);
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."financing_agreements" x where x."id" = settle_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  v_quote := "app_private"."quote_financing_payoff"(v_row."id", v_on, v_fee);
  for v_inst in
    select * from "app_private"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled' and y."due_on" <= v_on
    order by y."sequence" for update
  loop
      v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.installment',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_inst."amount"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_inst."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_inst."interest"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Installment ' || v_inst."sequence", 'financing.installment:' || v_row."id"::text || ':' || v_inst."sequence", v_inst."due_on"::timestamptz,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.installment', memo_params => jsonb_build_object('sequence', v_inst."sequence"));
      update "app_private"."financing_installments" y set "status" = 'posted', "transaction_id" = v_tx, "posted_at" = now()
        where y."id" = v_inst."id";
      null;
  end loop;
  update "app_private"."financing_installments" y set "status" = 'cancelled' where y."agreement_id" = v_row."id" and y."status" = 'scheduled';
  v_outstanding := (v_quote ->> 'outstandingPrincipal')::bigint;
  v_accrued := (v_quote ->> 'accruedInterest')::bigint;
  if v_outstanding + v_accrued + v_fee > 0 then
    perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.settlement',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_outstanding + v_accrued + v_fee),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_outstanding),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -(v_accrued + v_fee)))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Early settlement', 'financing.settlement:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.settlement', memo_params => '{}'::jsonb);
  end if;
  update "app_private"."financing_agreements" x set "status" = 'settled', "ended_on" = v_on, "end_reason" = 'Settled early', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "app_private"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."settle_financing_agreement"(uuid, date, bigint) from public, anon;
grant execute on function "app_private"."settle_financing_agreement"(uuid, date, bigint) to authenticated, service_role;

-- Ends an agreement whose installments have all posted. A loan or hire
-- purchase is repaid (and the asset is the borrower's). A lease ends with
-- the residual value bought by the lessee when purchase, or the asset
-- returned at that value; with end_meter, usage past the yearly allowance
-- over the term is charged at the excess price.
-- @bsb-human-only
create or replace function "app_private"."complete_financing_agreement"(agreement_id uuid, end_meter numeric default null, purchase boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."financing_agreements"%rowtype;
  v_left bigint;
  v_excess numeric;
  v_charge bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."financing_agreements" x where x."id" = complete_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active agreement can be completed' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if exists (select 1 from "app_private"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled') then
    raise exception 'installments are still scheduled; post them or settle the agreement' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if complete_financing_agreement.end_meter is not null and v_row."start_meter" is not null
    and complete_financing_agreement.end_meter < v_row."start_meter" then
    raise exception 'the meter reads less than at the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_left := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0);
  if v_left > 0 then
    if v_row."kind" in ('loan', 'hire_purchase') or coalesce(complete_financing_agreement.purchase, false) then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.residual',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Residual value', 'financing.residual:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.residual', memo_params => '{}'::jsonb);
    else
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.residual',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_returned', 'financing.returned:' || v_row."currency", 'Financed assets returned ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Residual value', 'financing.residual:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.residual', memo_params => '{}'::jsonb);
    end if;
  end if;
  v_excess := complete_financing_agreement.end_meter - v_row."start_meter" - v_row."usage_allowance" * v_row."term_months" / 12.0;
  if v_row."excess_price" > 0 and v_excess > 0 then
    v_charge := round(v_excess * v_row."excess_price");
    perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.excess_usage',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_charge),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_charge))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Usage past the allowance', 'financing.excess_usage:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.excess_usage', memo_params => jsonb_build_object('excess', v_excess));
  end if;
  update "app_private"."financing_agreements" x set "status" = 'completed', "end_meter" = complete_financing_agreement.end_meter, "ended_on" = current_date,
      "end_reason" = case when x."kind" in ('loan', 'hire_purchase') then 'Repaid'
        when coalesce(complete_financing_agreement.purchase, false) then 'Purchased' else 'Returned' end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "app_private"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."complete_financing_agreement"(uuid, numeric, boolean) from public, anon;
grant execute on function "app_private"."complete_financing_agreement"(uuid, numeric, boolean) to authenticated, service_role;

-- Ends an agreement before its term. A draft ends without touching the
-- ledger. An active agreement (a default, a repossession) cancels the rest
-- of the schedule and calls in the outstanding principal: it becomes due.
-- @bsb-human-only
create or replace function "app_private"."terminate_financing_agreement"(agreement_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."financing_agreements"%rowtype;
  v_left bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."financing_agreements" x where x."id" = terminate_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" not in ('draft', 'active') then
    raise exception 'this agreement has already ended' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  update "app_private"."financing_installments" y set "status" = 'cancelled' where y."agreement_id" = v_row."id" and y."status" = 'scheduled';
  if v_row."status" = 'active' then
    v_left := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0);
    if v_left > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.called_in',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Outstanding principal called in', 'financing.called_in:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.called_in', memo_params => '{}'::jsonb);
    end if;
  end if;
  update "app_private"."financing_agreements" x set "status" = 'terminated', "ended_on" = current_date,
      "end_reason" = nullif(trim(terminate_financing_agreement.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "app_private"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."terminate_financing_agreement"(uuid, text) from public, anon;
grant execute on function "app_private"."terminate_financing_agreement"(uuid, text) to authenticated, service_role;

create or replace function "app_private"."get_financing_agreement"(agreement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."financing_agreements"%rowtype;
begin
  select * into v_row from "app_private"."financing_agreements" x where x."id" = get_financing_agreement.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "app_private"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."get_financing_agreement"(uuid) from public, anon;
grant execute on function "app_private"."get_financing_agreement"(uuid) to authenticated, service_role;

-- Agreements, latest start first. filters is { status, kind, assetId,
-- partyType, partyId (each a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "app_private"."list_financing_agreements"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_financing_agreements.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_financing_agreements.tenant, 'financing.read'), false)) then
    raise exception 'not allowed to read financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text end) as v
      from "app_private"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
      select 1 from "app_private"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startsOn', 'createdAt') then
    raise exception 'sort is one of startsOn, createdAt' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "app_private"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "app_private"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_on", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."starts_on" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "app_private"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "app_private"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."starts_on" <= (v_after ->> 0)::date
          and (
            (x."starts_on" < (v_after ->> 0)::date)
            or (x."starts_on" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."starts_on" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "app_private"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "app_private"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_on", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."starts_on" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "app_private"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "app_private"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."starts_on" <= (v_after ->> 0)::date
          and (
            (x."starts_on" < (v_after ->> 0)::date)
            or (x."starts_on" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."starts_on" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "app_private"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "app_private"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."list_financing_agreements"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_financing_agreements"(uuid, jsonb) to authenticated, service_role;

-- An agreement's schedule, in order.
create or replace function "app_private"."list_financing_installments"(agreement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."financing_agreements"%rowtype;
begin
  select * into v_row from "app_private"."financing_agreements" x where x."id" = list_financing_installments.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'agreementId', y."agreement_id", 'sequence', y."sequence",
      'kind', y."kind", 'dueOn', y."due_on", 'amount', y."amount"::text,
      'principal', y."principal"::text, 'interest', y."interest"::text,
      'balanceAfter', y."balance_after"::text, 'status', y."status",
      'transactionId', y."transaction_id", 'postedAt', y."posted_at", 'currency', v_row."currency") order by y."sequence"), '[]'::jsonb)
    from "app_private"."financing_installments" y where y."agreement_id" = v_row."id"
  );
end;
$$;
revoke execute on function "app_private"."list_financing_installments"(uuid) from public, anon;
grant execute on function "app_private"."list_financing_installments"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."financing_agreements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."financing_agreements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."financing_agreements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."financing_agreements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."financing_installments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."financing_installments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."financing_installments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."financing_installments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."financing_agreements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_190_financing.sql
-- better-supabase module: financing
-- @bsb-block-data financing
-- @bsb-hash sha256:d794ce6b2696275828fa7c15b7c851f90e80f4d52a7df328882d750d6e619c99
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('financing', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_190_financing.sql
-- better-supabase module: financing
-- @bsb-block financing@1 managed
-- @bsb-hash sha256:731a2ab41ad050c0f8df9c77d3b91cae9336026efe5530bb0d90bf84b77cc186
-- Loans, hire purchase, and finance and operating leases of assets to parties: monthly annuity schedules with down payment, financed fees, APR, balloon or residual value, installments posted on the ledger when due and split into principal and interest, payoff quotes and early settlement, purchase or return at the end with excess usage charged, and termination that calls in the outstanding principal.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Financing: loans, hire purchase, and finance and operating leases repaid in
-- monthly annuity installments with a balloon or residual value. The schedule
-- splits each installment into principal and interest; installments post on
-- the ledger when due, and an early payoff, a purchase at the residual or a
-- return with excess usage closes the agreement.

-- A loan, hire purchase or lease of an asset (or of nothing, for a plain
-- loan) to a party, repaid in monthly installments with an optional balloon
-- or residual value. Money is minor units (ADR 0037).
create table "better_supabase"."financing_agreements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "asset_id" uuid references "better_supabase"."assets" ("id") on delete restrict,
  -- The borrower or lessee: a registered subject such as a contact.
  "party_type" text not null,
  "party_id" text not null,
  "title" text not null constraint bsb_financing_agreements_title_check check (length("title") >= 1 and length("title") <= 200),
  "kind" text not null constraint bsb_financing_agreements_kind_check check ("kind" in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease')),
  "status" text not null default 'draft' constraint bsb_financing_agreements_status_check check ("status" in ('draft', 'active', 'completed', 'settled', 'terminated')),
  "currency" char(3) not null constraint bsb_financing_agreements_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- The cash price of the asset, or the loan amount.
  "price" bigint not null constraint bsb_financing_agreements_price_check check ("price" > 0),
  "down_payment" bigint not null default 0 constraint bsb_financing_agreements_down_payment_check check ("down_payment" >= 0),
  -- Fees added to the amount financed, such as an arrangement fee.
  "fees" bigint not null default 0 constraint bsb_financing_agreements_fees_check check ("fees" >= 0),
  -- price - down_payment + fees: the amount financed.
  "principal" bigint not null constraint bsb_financing_agreements_principal_check check ("principal" > 0),
  -- The nominal yearly interest rate in basis points: 599 is 5.99%.
  "annual_rate_bps" integer not null constraint bsb_financing_agreements_annual_rate_bps_check check ("annual_rate_bps" >= 0 and "annual_rate_bps" <= 100000),
  "term_months" integer not null constraint bsb_financing_agreements_term_months_check check ("term_months" >= 1 and "term_months" <= 600),
  -- A loan's or hire purchase's last, larger payment, or a lease's residual
  -- value: what the lessee pays to keep the asset at the end.
  "balloon" bigint not null default 0 constraint bsb_financing_agreements_balloon_check check ("balloon" >= 0),
  -- Each monthly installment.
  "payment" bigint not null constraint bsb_financing_agreements_payment_check check ("payment" >= 0),
  "starts_on" date not null,
  "first_due_on" date not null,
  -- An operating lease's yearly usage allowance, such as 15 000 km, and the
  -- price per usage unit past it, charged at the end.
  "usage_allowance" numeric constraint bsb_financing_agreements_usage_allowance_check check ("usage_allowance" is null or "usage_allowance" >= 0),
  "usage_unit" text constraint bsb_financing_agreements_usage_unit_check check ("usage_unit" is null or length("usage_unit") >= 1 and length("usage_unit") <= 40),
  "excess_price" bigint not null default 0 constraint bsb_financing_agreements_excess_price_check check ("excess_price" >= 0),
  "start_meter" numeric,
  "end_meter" numeric,
  "activated_at" timestamptz,
  "ended_on" date,
  "end_reason" text constraint bsb_financing_agreements_end_reason_check check ("end_reason" is null or length("end_reason") <= 2000),
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_financing_agreements_check check ("down_payment" < "price"),
  constraint bsb_financing_agreements_check1 check ("balloon" < "principal"),
  constraint bsb_financing_agreements_check2 check ("first_due_on" >= "starts_on")
);
create index "financing_agreements_tenant_idx" on "better_supabase"."financing_agreements" ("tenant_id", "status", "starts_on" desc);
create index "financing_agreements_asset_idx" on "better_supabase"."financing_agreements" ("asset_id") where "asset_id" is not null;
create index "financing_agreements_party_idx" on "better_supabase"."financing_agreements" ("tenant_id", "party_type", "party_id");
alter table "better_supabase"."financing_agreements" enable row level security;
revoke all on "better_supabase"."financing_agreements" from public, anon, authenticated;
grant select on "better_supabase"."financing_agreements" to authenticated;
grant all on "better_supabase"."financing_agreements" to service_role;
create policy bsb_financing_agreements_read on "better_supabase"."financing_agreements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))));

-- The repayment schedule: one row per monthly installment with its principal
-- and interest, and a loan's balloon. Each posts on the ledger once, when due.
create table "better_supabase"."financing_installments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "agreement_id" uuid not null references "better_supabase"."financing_agreements" ("id") on delete cascade,
  "sequence" integer not null constraint bsb_financing_installments_sequence_check check ("sequence" >= 1),
  "kind" text not null default 'regular' constraint bsb_financing_installments_kind_check check ("kind" in ('regular', 'balloon')),
  "due_on" date not null,
  "amount" bigint not null constraint bsb_financing_installments_amount_check check ("amount" >= 0),
  "principal" bigint not null,
  "interest" bigint not null constraint bsb_financing_installments_interest_check check ("interest" >= 0),
  "balance_after" bigint not null constraint bsb_financing_installments_balance_after_check check ("balance_after" >= 0),
  "status" text not null default 'scheduled' constraint bsb_financing_installments_status_check check ("status" in ('scheduled', 'posted', 'cancelled')),
  "transaction_id" uuid,
  "posted_at" timestamptz,
  unique ("agreement_id", "sequence"),
  constraint bsb_financing_installments_check check ("amount" = "principal" + "interest")
);
create index "financing_installments_due_idx" on "better_supabase"."financing_installments" ("tenant_id", "status", "due_on");
create index "financing_installments_transaction_idx" on "better_supabase"."financing_installments" ("transaction_id") where "transaction_id" is not null;
alter table "better_supabase"."financing_installments" enable row level security;
revoke all on "better_supabase"."financing_installments" from public, anon, authenticated;
grant select on "better_supabase"."financing_installments" to authenticated;
grant all on "better_supabase"."financing_installments" to service_role;
create policy bsb_financing_installments_read on "better_supabase"."financing_installments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))));

-- The monthly annuity schedule of an amount financed: each installment's
-- interest on the balance at annual_rate_bps / 12, the rest off the
-- principal, so the balance reaches balloon after term_months. The last
-- installment takes the rounding. With schedule_balloon the balloon is a
-- last installment of its own on the same day; a lease keeps it as the
-- residual value instead. Pure arithmetic over its arguments.
create or replace function "better_supabase"."financing_schedule"(principal bigint, annual_rate_bps integer, term_months integer, balloon bigint, first_due_on date, schedule_balloon boolean)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_r numeric := financing_schedule.annual_rate_bps / 120000.0;
  v_n integer := financing_schedule.term_months;
  v_balance bigint := financing_schedule.principal;
  v_pay bigint;
  v_interest bigint;
  v_part bigint;
  v_due date;
  v_out jsonb := '[]'::jsonb;
begin
  if v_r = 0 then
    v_pay := round((financing_schedule.principal - financing_schedule.balloon)::numeric / v_n);
  else
    v_pay := round((financing_schedule.principal - financing_schedule.balloon / power(1 + v_r, v_n)) * v_r / (1 - power(1 + v_r, -v_n)));
  end if;
  for v_k in 1..v_n loop
    v_interest := round(v_balance * v_r);
    v_part := case when v_k = v_n then v_balance - financing_schedule.balloon else least(v_pay - v_interest, v_balance - financing_schedule.balloon) end;
    v_balance := v_balance - v_part;
    v_due := (financing_schedule.first_due_on + make_interval(months => v_k - 1))::date;
    v_out := v_out || jsonb_build_object('sequence', v_k, 'kind', 'regular', 'dueOn', v_due, 'amount', (v_part + v_interest)::text,
      'principal', v_part::text, 'interest', v_interest::text, 'balanceAfter', v_balance::text);
  end loop;
  if financing_schedule.schedule_balloon and financing_schedule.balloon > 0 then
    v_out := v_out || jsonb_build_object('sequence', v_n + 1, 'kind', 'balloon', 'dueOn', v_due, 'amount', financing_schedule.balloon::text,
      'principal', financing_schedule.balloon::text, 'interest', '0', 'balanceAfter', '0');
  end if;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."financing_schedule"(bigint, integer, integer, bigint, date, boolean) from public, anon, authenticated;

-- The installments, payment and total interest of terms, without saving
-- anything. terms: { kind, price, downPayment, fees, annualRateBps,
-- termMonths, balloon, startsOn, firstDueOn }; money is minor units.
create or replace function "better_supabase"."quote_financing"(tenant uuid, terms jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_terms jsonb := coalesce(quote_financing.terms, '{}'::jsonb);
  v_kind text;
  v_price bigint;
  v_down bigint;
  v_fees bigint;
  v_rate integer;
  v_term integer;
  v_balloon bigint;
  v_starts date;
  v_first date;
  v_principal bigint;
  v_schedule jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', quote_financing.tenant, 'financing.read'), false)) then
    raise exception 'not allowed to read financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  begin
    v_kind := coalesce(nullif(v_terms ->> 'kind', ''), 'loan');
    v_price := (v_terms ->> 'price')::bigint;
    v_down := coalesce((v_terms ->> 'downPayment')::bigint, 0);
    v_fees := coalesce((v_terms ->> 'fees')::bigint, 0);
    v_rate := coalesce((v_terms ->> 'annualRateBps')::integer, 0);
    v_term := (v_terms ->> 'termMonths')::integer;
    v_balloon := coalesce((v_terms ->> 'balloon')::bigint, 0);
    v_starts := coalesce((v_terms ->> 'startsOn')::date, current_date);
    v_first := coalesce((v_terms ->> 'firstDueOn')::date, (v_starts + interval '1 month')::date);
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
      raise exception 'terms hold whole minor units, a rate in basis points, a term in months and ISO dates' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  if v_kind not in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease') then
    raise exception 'kind is loan, hire_purchase, finance_lease or operating_lease' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_price is null or v_price <= 0 or v_down < 0 or v_down >= v_price or v_fees < 0 then
    raise exception 'the price is more than zero and more than the down payment, and fees are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_term is null or v_term not between 1 and 600 or v_rate not between 0 and 100000 then
    raise exception 'the term is 1 to 600 months and the rate 0 to 100000 basis points' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_principal := v_price - v_down + v_fees;
  if v_balloon < 0 or v_balloon >= v_principal then
    raise exception 'a balloon or residual is zero or more and less than the amount financed' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_first < v_starts then
    raise exception 'the first installment is due on or after the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_schedule := "better_supabase"."financing_schedule"(v_principal, v_rate, v_term, v_balloon, v_first, v_kind in ('loan', 'hire_purchase'));
  return jsonb_build_object('kind', v_kind, 'principal', v_principal::text, 'payment', (v_schedule -> 0 ->> 'amount'),
    'balloon', v_balloon::text, 'firstDueOn', v_first,
    'totalInterest', (select sum((s ->> 'interest')::bigint) from jsonb_array_elements(v_schedule) s)::text,
    'totalPayable', (v_down + (select sum((s ->> 'amount')::bigint) from jsonb_array_elements(v_schedule) s)
      + case when v_kind in ('loan', 'hire_purchase') then 0 else v_balloon end)::text,
    'installments', v_schedule);
end;
$$;
revoke execute on function "better_supabase"."quote_financing"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."quote_financing"(uuid, jsonb) to authenticated, service_role;

-- Creates a draft agreement with its schedule. terms: the quote_financing
-- terms plus { assetId, title, usageAllowance (a year), usageUnit,
-- excessPrice, currency, metadata }. fields: the extra columns to set.

create or replace function "better_supabase"."create_financing_agreement"(tenant uuid, party_type text, party_id text, terms jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_terms jsonb := coalesce(create_financing_agreement.terms, '{}'::jsonb);
  v_kind text;
  v_price bigint;
  v_down bigint;
  v_fees bigint;
  v_rate integer;
  v_term integer;
  v_balloon bigint;
  v_starts date;
  v_first date;
  v_principal bigint;
  v_schedule jsonb;
  v_asset uuid;
  v_asset_name text;
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_financing_agreement.tenant, 'financing.manage'), false)) then
    raise exception 'not allowed to manage financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  if create_financing_agreement.party_type is null or create_financing_agreement.party_id is null
    or not false then
    raise exception 'the borrower is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_PARTY_INVALID';
  end if;
  begin
    v_asset := nullif(v_terms ->> 'assetId', '')::uuid;
  exception
    when invalid_text_representation then
      raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
  end;
  if v_asset is not null then
    select a."name" into v_asset_name from "better_supabase"."assets" a
      where a."id" = v_asset and a."tenant_id" = create_financing_agreement.tenant;
    if not found then
      raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
    end if;
  end if;
  if coalesce(v_terms ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  begin
    v_kind := coalesce(nullif(v_terms ->> 'kind', ''), 'loan');
    v_price := (v_terms ->> 'price')::bigint;
    v_down := coalesce((v_terms ->> 'downPayment')::bigint, 0);
    v_fees := coalesce((v_terms ->> 'fees')::bigint, 0);
    v_rate := coalesce((v_terms ->> 'annualRateBps')::integer, 0);
    v_term := (v_terms ->> 'termMonths')::integer;
    v_balloon := coalesce((v_terms ->> 'balloon')::bigint, 0);
    v_starts := coalesce((v_terms ->> 'startsOn')::date, current_date);
    v_first := coalesce((v_terms ->> 'firstDueOn')::date, (v_starts + interval '1 month')::date);
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
      raise exception 'terms hold whole minor units, a rate in basis points, a term in months and ISO dates' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  if v_kind not in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease') then
    raise exception 'kind is loan, hire_purchase, finance_lease or operating_lease' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_price is null or v_price <= 0 or v_down < 0 or v_down >= v_price or v_fees < 0 then
    raise exception 'the price is more than zero and more than the down payment, and fees are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_term is null or v_term not between 1 and 600 or v_rate not between 0 and 100000 then
    raise exception 'the term is 1 to 600 months and the rate 0 to 100000 basis points' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_principal := v_price - v_down + v_fees;
  if v_balloon < 0 or v_balloon >= v_principal then
    raise exception 'a balloon or residual is zero or more and less than the amount financed' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_first < v_starts then
    raise exception 'the first installment is due on or after the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_schedule := "better_supabase"."financing_schedule"(v_principal, v_rate, v_term, v_balloon, v_first, v_kind in ('loan', 'hire_purchase'));
  if v_kind <> 'loan' and v_asset is null then
    raise exception 'hire purchase and leases finance an asset' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
  end if;
  begin
    insert into "better_supabase"."financing_agreements" ("tenant_id", "asset_id", "party_type", "party_id", "title", "kind", "currency",
      "price", "down_payment", "fees", "principal", "annual_rate_bps", "term_months", "balloon", "payment",
      "starts_on", "first_due_on", "usage_allowance", "usage_unit", "excess_price", "metadata", "created_by")
    values (create_financing_agreement.tenant, v_asset, create_financing_agreement.party_type, create_financing_agreement.party_id,
      coalesce(nullif(trim(v_terms ->> 'title'), ''), left(coalesce(v_asset_name, 'Loan'), 180) || ' ' || replace(v_kind, '_', ' ')),
      v_kind, v_terms ->> 'currency', v_price, v_down, v_fees, v_principal, v_rate, v_term, v_balloon, (v_schedule -> 0 ->> 'amount')::bigint,
      v_starts, v_first, (v_terms ->> 'usageAllowance')::numeric, nullif(v_terms ->> 'usageUnit', ''),
      coalesce((v_terms ->> 'excessPrice')::bigint, 0), coalesce(v_terms -> 'metadata', '{}'::jsonb), auth.uid())
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'a usage allowance and an excess price are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  insert into "better_supabase"."financing_installments" ("tenant_id", "agreement_id", "sequence", "kind", "due_on", "amount", "principal", "interest", "balance_after")
  select v_row."tenant_id", v_row."id", (s ->> 'sequence')::integer, s ->> 'kind', (s ->> 'dueOn')::date, (s ->> 'amount')::bigint,
    (s ->> 'principal')::bigint, (s ->> 'interest')::bigint, (s ->> 'balanceAfter')::bigint
  from jsonb_array_elements(v_schedule) s;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_financing_agreement"(uuid, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_financing_agreement"(uuid, text, text, jsonb) to authenticated, service_role;

-- Starts a draft agreement: the amount financed goes on the agreement's
-- principal account, against the amount paid out (price less the down
-- payment) and the financed fees as income. start_meter is the asset's
-- odometer or hour meter, for an operating lease's usage allowance.
-- @bsb-human-only
create or replace function "better_supabase"."activate_financing_agreement"(agreement_id uuid, start_meter numeric default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = activate_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft agreement can be activated' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.funded',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_row."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_funded', 'financing.funded:' || v_row."currency", 'Financing paid out ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -(v_row."price" - v_row."down_payment")),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_row."fees"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Amount financed', 'financing.funded:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.funded', memo_params => '{}'::jsonb);
  update "better_supabase"."financing_agreements" x set "status" = 'active', "activated_at" = now(),
      "start_meter" = activate_financing_agreement.start_meter, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."activate_financing_agreement"(uuid, numeric) from public, anon;
grant execute on function "better_supabase"."activate_financing_agreement"(uuid, numeric) to authenticated, service_role;

-- Posts every scheduled installment of an active agreement due on or before
-- through (default today), up to max_rows: what is due moves out of the
-- principal and into interest income. Each installment posts once. Without a
-- tenant it runs for every organization and needs the service role, so a
-- scheduled job can call it.
-- @bsb-human-only
create or replace function "better_supabase"."post_due_installments"(tenant uuid default null, through date default null, max_rows integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_through date := coalesce(post_due_installments.through, current_date);
  v_max integer := least(greatest(coalesce(post_due_installments.max_rows, 500), 1), 5000);
  v_count integer := 0;
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_inst "better_supabase"."financing_installments"%rowtype;
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if post_due_installments.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'posting installments for every organization needs the service role' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', post_due_installments.tenant, 'financing.manage'), false)) then
    raise exception 'not allowed to manage financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  for v_inst in
    select y.* from "better_supabase"."financing_installments" y
    join "better_supabase"."financing_agreements" x on x."id" = y."agreement_id"
    where y."status" = 'scheduled' and y."due_on" <= v_through and x."status" = 'active'
      and (post_due_installments.tenant is null or y."tenant_id" = post_due_installments.tenant)
    order by y."due_on", y."agreement_id", y."sequence"
    limit v_max
    for update of y skip locked
  loop
    select * into v_row from "better_supabase"."financing_agreements" x where x."id" = v_inst."agreement_id";
      v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.installment',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_inst."amount"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_inst."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_inst."interest"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Installment ' || v_inst."sequence", 'financing.installment:' || v_row."id"::text || ':' || v_inst."sequence", v_inst."due_on"::timestamptz,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.installment', memo_params => jsonb_build_object('sequence', v_inst."sequence"));
      update "better_supabase"."financing_installments" y set "status" = 'posted', "transaction_id" = v_tx, "posted_at" = now()
        where y."id" = v_inst."id";
      null;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."post_due_installments"(uuid, date, integer) from public, anon;
grant execute on function "better_supabase"."post_due_installments"(uuid, date, integer) to authenticated, service_role;

-- Records a payment from the borrower against what is due. With a reference
-- a second call returns the first payment.
create or replace function "better_supabase"."record_financing_payment"(agreement_id uuid, amount bigint, paid_at timestamptz default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_key text;
  v_tx uuid;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = record_financing_payment.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" = 'draft' then
    raise exception 'a draft agreement takes no payments' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if record_financing_payment.amount is null or record_financing_payment.amount <= 0 then
    raise exception 'a payment is more than zero minor units' using errcode = '22023', hint = 'FINANCING_PAYMENT_INVALID';
  end if;
  v_key := case when nullif(trim(record_financing_payment.reference), '') is not null
    then 'financing.payment:' || v_row."id"::text || ':' || trim(record_financing_payment.reference) end;
  select x."id" into v_tx from "better_supabase"."ledger_transactions" x
    where x."tenant_id" = v_row."tenant_id" and x."idempotency_key" = v_key;
  if v_tx is null then
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.payment',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_cash', 'financing.cash:' || v_row."currency", 'Financing cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', record_financing_payment.amount),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -record_financing_payment.amount)),
      'financing', v_row."id"::text, 'Payment', v_key, record_financing_payment.paid_at,
      jsonb_strip_nulls(jsonb_build_object('financingAgreementId', v_row."id", 'reference', nullif(trim(record_financing_payment.reference), ''))),
      memo_key => 'financing.payment', memo_params => '{}'::jsonb);
    null;
  end if;
  return jsonb_build_object('transactionId', v_tx, 'agreementId', v_row."id", 'amount', record_financing_payment.amount::text,
    'currency', v_row."currency", 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text);
end;
$$;
revoke execute on function "better_supabase"."record_financing_payment"(uuid, bigint, timestamptz, text) from public, anon;
grant execute on function "better_supabase"."record_financing_payment"(uuid, bigint, timestamptz, text) to authenticated, service_role;

-- What it takes to pay an active agreement off on payoff_on (default today):
-- what is due and unpaid, the principal outstanding once the installments
-- due by then are posted, the interest accrued since the last of them (on a
-- 365-day year), and a fee.
create or replace function "better_supabase"."quote_financing_payoff"(agreement_id uuid, payoff_on date default null, fee bigint default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_on date := coalesce(quote_financing_payoff.payoff_on, current_date);
  v_due_unposted bigint;
  v_principal_unposted bigint;
  v_since date;
  v_outstanding bigint;
  v_accrued bigint;
  v_arrears bigint;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = quote_financing_payoff.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active agreement can be paid off' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if coalesce(quote_financing_payoff.fee, 0) < 0 then
    raise exception 'a payoff fee is zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  select coalesce(sum(y."amount"), 0), coalesce(sum(y."principal"), 0) into v_due_unposted, v_principal_unposted
    from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled' and y."due_on" <= v_on;
  select coalesce(max(y."due_on"), v_row."starts_on") into v_since
    from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" <> 'cancelled' and y."due_on" <= v_on;
  v_outstanding := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0) - v_principal_unposted;
  v_arrears := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0) + v_due_unposted;
  v_accrued := round(v_outstanding * v_row."annual_rate_bps" / 10000.0 * greatest(v_on - v_since, 0) / 365.0);
  return jsonb_build_object('agreementId', v_row."id", 'payoffOn', v_on, 'currency', v_row."currency",
    'arrears', v_arrears::text, 'outstandingPrincipal', v_outstanding::text, 'accruedInterest', v_accrued::text,
    'fee', coalesce(quote_financing_payoff.fee, 0)::text,
    'total', (v_arrears + v_outstanding + v_accrued + coalesce(quote_financing_payoff.fee, 0))::text);
end;
$$;
revoke execute on function "better_supabase"."quote_financing_payoff"(uuid, date, bigint) from public, anon;
grant execute on function "better_supabase"."quote_financing_payoff"(uuid, date, bigint) to authenticated, service_role;

-- Pays an active agreement off early on settles_on (default today): the
-- installments due by then post, the outstanding principal, the accrued
-- interest and the fee become due at once, and the rest of the schedule is
-- cancelled. Record the borrower's payment with record_financing_payment.
-- @bsb-human-only
create or replace function "better_supabase"."settle_financing_agreement"(agreement_id uuid, settles_on date default null, fee bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_inst "better_supabase"."financing_installments"%rowtype;
  v_on date := coalesce(settle_financing_agreement.settles_on, current_date);
  v_quote jsonb;
  v_outstanding bigint;
  v_accrued bigint;
  v_fee bigint := coalesce(settle_financing_agreement.fee, 0);
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = settle_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  v_quote := "better_supabase"."quote_financing_payoff"(v_row."id", v_on, v_fee);
  for v_inst in
    select * from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled' and y."due_on" <= v_on
    order by y."sequence" for update
  loop
      v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.installment',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_inst."amount"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_inst."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_inst."interest"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Installment ' || v_inst."sequence", 'financing.installment:' || v_row."id"::text || ':' || v_inst."sequence", v_inst."due_on"::timestamptz,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.installment', memo_params => jsonb_build_object('sequence', v_inst."sequence"));
      update "better_supabase"."financing_installments" y set "status" = 'posted', "transaction_id" = v_tx, "posted_at" = now()
        where y."id" = v_inst."id";
      null;
  end loop;
  update "better_supabase"."financing_installments" y set "status" = 'cancelled' where y."agreement_id" = v_row."id" and y."status" = 'scheduled';
  v_outstanding := (v_quote ->> 'outstandingPrincipal')::bigint;
  v_accrued := (v_quote ->> 'accruedInterest')::bigint;
  if v_outstanding + v_accrued + v_fee > 0 then
    perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.settlement',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_outstanding + v_accrued + v_fee),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_outstanding),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -(v_accrued + v_fee)))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Early settlement', 'financing.settlement:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.settlement', memo_params => '{}'::jsonb);
  end if;
  update "better_supabase"."financing_agreements" x set "status" = 'settled', "ended_on" = v_on, "end_reason" = 'Settled early', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."settle_financing_agreement"(uuid, date, bigint) from public, anon;
grant execute on function "better_supabase"."settle_financing_agreement"(uuid, date, bigint) to authenticated, service_role;

-- Ends an agreement whose installments have all posted. A loan or hire
-- purchase is repaid (and the asset is the borrower's). A lease ends with
-- the residual value bought by the lessee when purchase, or the asset
-- returned at that value; with end_meter, usage past the yearly allowance
-- over the term is charged at the excess price.
-- @bsb-human-only
create or replace function "better_supabase"."complete_financing_agreement"(agreement_id uuid, end_meter numeric default null, purchase boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_left bigint;
  v_excess numeric;
  v_charge bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = complete_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active agreement can be completed' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled') then
    raise exception 'installments are still scheduled; post them or settle the agreement' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if complete_financing_agreement.end_meter is not null and v_row."start_meter" is not null
    and complete_financing_agreement.end_meter < v_row."start_meter" then
    raise exception 'the meter reads less than at the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_left := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0);
  if v_left > 0 then
    if v_row."kind" in ('loan', 'hire_purchase') or coalesce(complete_financing_agreement.purchase, false) then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.residual',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Residual value', 'financing.residual:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.residual', memo_params => '{}'::jsonb);
    else
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.residual',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_returned', 'financing.returned:' || v_row."currency", 'Financed assets returned ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Residual value', 'financing.residual:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.residual', memo_params => '{}'::jsonb);
    end if;
  end if;
  v_excess := complete_financing_agreement.end_meter - v_row."start_meter" - v_row."usage_allowance" * v_row."term_months" / 12.0;
  if v_row."excess_price" > 0 and v_excess > 0 then
    v_charge := round(v_excess * v_row."excess_price");
    perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.excess_usage',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_charge),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_charge))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Usage past the allowance', 'financing.excess_usage:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.excess_usage', memo_params => jsonb_build_object('excess', v_excess));
  end if;
  update "better_supabase"."financing_agreements" x set "status" = 'completed', "end_meter" = complete_financing_agreement.end_meter, "ended_on" = current_date,
      "end_reason" = case when x."kind" in ('loan', 'hire_purchase') then 'Repaid'
        when coalesce(complete_financing_agreement.purchase, false) then 'Purchased' else 'Returned' end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."complete_financing_agreement"(uuid, numeric, boolean) from public, anon;
grant execute on function "better_supabase"."complete_financing_agreement"(uuid, numeric, boolean) to authenticated, service_role;

-- Ends an agreement before its term. A draft ends without touching the
-- ledger. An active agreement (a default, a repossession) cancels the rest
-- of the schedule and calls in the outstanding principal: it becomes due.
-- @bsb-human-only
create or replace function "better_supabase"."terminate_financing_agreement"(agreement_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_left bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = terminate_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" not in ('draft', 'active') then
    raise exception 'this agreement has already ended' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  update "better_supabase"."financing_installments" y set "status" = 'cancelled' where y."agreement_id" = v_row."id" and y."status" = 'scheduled';
  if v_row."status" = 'active' then
    v_left := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0);
    if v_left > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.called_in',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Outstanding principal called in', 'financing.called_in:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.called_in', memo_params => '{}'::jsonb);
    end if;
  end if;
  update "better_supabase"."financing_agreements" x set "status" = 'terminated', "ended_on" = current_date,
      "end_reason" = nullif(trim(terminate_financing_agreement.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."terminate_financing_agreement"(uuid, text) from public, anon;
grant execute on function "better_supabase"."terminate_financing_agreement"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."get_financing_agreement"(agreement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = get_financing_agreement.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_financing_agreement"(uuid) from public, anon;
grant execute on function "better_supabase"."get_financing_agreement"(uuid) to authenticated, service_role;

-- Agreements, latest start first. filters is { status, kind, assetId,
-- partyType, partyId (each a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_financing_agreements"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_financing_agreements.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_financing_agreements.tenant, 'financing.read'), false)) then
    raise exception 'not allowed to read financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
      select 1 from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startsOn', 'createdAt') then
    raise exception 'sort is one of startsOn, createdAt' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_on", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."starts_on" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."starts_on" <= (v_after ->> 0)::date
          and (
            (x."starts_on" < (v_after ->> 0)::date)
            or (x."starts_on" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."starts_on" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_on", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."starts_on" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."starts_on" <= (v_after ->> 0)::date
          and (
            (x."starts_on" < (v_after ->> 0)::date)
            or (x."starts_on" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."starts_on" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_financing_agreements"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_financing_agreements"(uuid, jsonb) to authenticated, service_role;

-- An agreement's schedule, in order.
create or replace function "better_supabase"."list_financing_installments"(agreement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = list_financing_installments.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'agreementId', y."agreement_id", 'sequence', y."sequence",
      'kind', y."kind", 'dueOn', y."due_on", 'amount', y."amount"::text,
      'principal', y."principal"::text, 'interest', y."interest"::text,
      'balanceAfter', y."balance_after"::text, 'status', y."status",
      'transactionId', y."transaction_id", 'postedAt', y."posted_at", 'currency', v_row."currency") order by y."sequence"), '[]'::jsonb)
    from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id"
  );
end;
$$;
revoke execute on function "better_supabase"."list_financing_installments"(uuid) from public, anon;
grant execute on function "better_supabase"."list_financing_installments"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."financing_agreements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."financing_agreements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."financing_agreements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."financing_agreements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."financing_installments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."financing_installments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."financing_installments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."financing_installments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."financing_agreements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.financing.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."quote_financing"(tenant uuid, terms jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."quote_financing"($1, $2) $$;
revoke execute on function "api"."quote_financing"(uuid, jsonb) from public, anon;
grant execute on function "api"."quote_financing"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."create_financing_agreement"(tenant uuid, party_type text, party_id text, terms jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_financing_agreement"($1, $2, $3, $4) $$;
revoke execute on function "api"."create_financing_agreement"(uuid, text, text, jsonb) from public, anon;
grant execute on function "api"."create_financing_agreement"(uuid, text, text, jsonb) to authenticated, service_role;

create or replace function "api"."activate_financing_agreement"(agreement_id uuid, start_meter numeric default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."activate_financing_agreement"($1, $2) $$;
revoke execute on function "api"."activate_financing_agreement"(uuid, numeric) from public, anon;
grant execute on function "api"."activate_financing_agreement"(uuid, numeric) to authenticated, service_role;

create or replace function "api"."post_due_installments"(tenant uuid default null, through date default null, max_rows integer default 500)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."post_due_installments"($1, $2, $3) $$;
revoke execute on function "api"."post_due_installments"(uuid, date, integer) from public, anon;
grant execute on function "api"."post_due_installments"(uuid, date, integer) to authenticated, service_role;

create or replace function "api"."record_financing_payment"(agreement_id uuid, amount bigint, paid_at timestamptz default null, reference text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_financing_payment"($1, $2, $3, $4) $$;
revoke execute on function "api"."record_financing_payment"(uuid, bigint, timestamptz, text) from public, anon;
grant execute on function "api"."record_financing_payment"(uuid, bigint, timestamptz, text) to authenticated, service_role;

create or replace function "api"."quote_financing_payoff"(agreement_id uuid, payoff_on date default null, fee bigint default 0)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."quote_financing_payoff"($1, $2, $3) $$;
revoke execute on function "api"."quote_financing_payoff"(uuid, date, bigint) from public, anon;
grant execute on function "api"."quote_financing_payoff"(uuid, date, bigint) to authenticated, service_role;

create or replace function "api"."settle_financing_agreement"(agreement_id uuid, settles_on date default null, fee bigint default 0)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."settle_financing_agreement"($1, $2, $3) $$;
revoke execute on function "api"."settle_financing_agreement"(uuid, date, bigint) from public, anon;
grant execute on function "api"."settle_financing_agreement"(uuid, date, bigint) to authenticated, service_role;

create or replace function "api"."complete_financing_agreement"(agreement_id uuid, end_meter numeric default null, purchase boolean default false)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."complete_financing_agreement"($1, $2, $3) $$;
revoke execute on function "api"."complete_financing_agreement"(uuid, numeric, boolean) from public, anon;
grant execute on function "api"."complete_financing_agreement"(uuid, numeric, boolean) to authenticated, service_role;

create or replace function "api"."terminate_financing_agreement"(agreement_id uuid, reason text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."terminate_financing_agreement"($1, $2) $$;
revoke execute on function "api"."terminate_financing_agreement"(uuid, text) from public, anon;
grant execute on function "api"."terminate_financing_agreement"(uuid, text) to authenticated, service_role;

create or replace function "api"."get_financing_agreement"(agreement_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_financing_agreement"($1) $$;
revoke execute on function "api"."get_financing_agreement"(uuid) from public, anon;
grant execute on function "api"."get_financing_agreement"(uuid) to authenticated, service_role;

create or replace function "api"."list_financing_agreements"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_financing_agreements"($1, $2) $$;
revoke execute on function "api"."list_financing_agreements"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_financing_agreements"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."list_financing_installments"(agreement_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_financing_installments"($1) $$;
revoke execute on function "api"."list_financing_installments"(uuid) from public, anon;
grant execute on function "api"."list_financing_installments"(uuid) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_190_financing.sql
-- better-supabase module: financing
-- @bsb-block-data financing
-- @bsb-hash sha256:d794ce6b2696275828fa7c15b7c851f90e80f4d52a7df328882d750d6e619c99
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('financing', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_190_financing.sql
-- better-supabase module: financing
-- @bsb-block financing@1 managed
-- @bsb-hash sha256:6512f702e1d4d432865c9b7ff05e0d838581031160c4992cf224d9018532f359
-- Loans, hire purchase, and finance and operating leases of assets to parties: monthly annuity schedules with down payment, financed fees, APR, balloon or residual value, installments posted on the ledger when due and split into principal and interest, payoff quotes and early settlement, purchase or return at the end with excess usage charged, and termination that calls in the outstanding principal.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Financing: loans, hire purchase, and finance and operating leases repaid in
-- monthly annuity installments with a balloon or residual value. The schedule
-- splits each installment into principal and interest; installments post on
-- the ledger when due, and an early payoff, a purchase at the residual or a
-- return with excess usage closes the agreement.

-- A loan, hire purchase or lease of an asset (or of nothing, for a plain
-- loan) to a party, repaid in monthly installments with an optional balloon
-- or residual value. Money is minor units (ADR 0037).
-- better_supabase.financing_agreements is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."financing_agreements" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."financing_agreements" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."financing_agreements" add column if not exists "asset_id" uuid references "better_supabase"."assets" ("id") on delete restrict;
alter table "better_supabase"."financing_agreements" add column if not exists "party_type" text;
alter table "better_supabase"."financing_agreements" add column if not exists "party_id" text;
alter table "better_supabase"."financing_agreements" add column if not exists "title" text constraint bsb_financing_agreements_title_check check (length("title") >= 1 and length("title") <= 200);
alter table "better_supabase"."financing_agreements" add column if not exists "kind" text constraint bsb_financing_agreements_kind_check check ("kind" in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease'));
alter table "better_supabase"."financing_agreements" add column if not exists "status" text not null default 'draft' constraint bsb_financing_agreements_status_check check ("status" in ('draft', 'active', 'completed', 'settled', 'terminated'));
alter table "better_supabase"."financing_agreements" add column if not exists "currency" char(3) constraint bsb_financing_agreements_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."financing_agreements" add column if not exists "price" bigint constraint bsb_financing_agreements_price_check check ("price" > 0);
alter table "better_supabase"."financing_agreements" add column if not exists "down_payment" bigint not null default 0 constraint bsb_financing_agreements_down_payment_check check ("down_payment" >= 0);
alter table "better_supabase"."financing_agreements" add column if not exists "fees" bigint not null default 0 constraint bsb_financing_agreements_fees_check check ("fees" >= 0);
alter table "better_supabase"."financing_agreements" add column if not exists "principal" bigint constraint bsb_financing_agreements_principal_check check ("principal" > 0);
alter table "better_supabase"."financing_agreements" add column if not exists "annual_rate_bps" integer constraint bsb_financing_agreements_annual_rate_bps_check check ("annual_rate_bps" >= 0 and "annual_rate_bps" <= 100000);
alter table "better_supabase"."financing_agreements" add column if not exists "term_months" integer constraint bsb_financing_agreements_term_months_check check ("term_months" >= 1 and "term_months" <= 600);
alter table "better_supabase"."financing_agreements" add column if not exists "balloon" bigint not null default 0 constraint bsb_financing_agreements_balloon_check check ("balloon" >= 0);
alter table "better_supabase"."financing_agreements" add column if not exists "payment" bigint constraint bsb_financing_agreements_payment_check check ("payment" >= 0);
alter table "better_supabase"."financing_agreements" add column if not exists "starts_on" date;
alter table "better_supabase"."financing_agreements" add column if not exists "first_due_on" date;
alter table "better_supabase"."financing_agreements" add column if not exists "usage_allowance" numeric constraint bsb_financing_agreements_usage_allowance_check check ("usage_allowance" is null or "usage_allowance" >= 0);
alter table "better_supabase"."financing_agreements" add column if not exists "usage_unit" text constraint bsb_financing_agreements_usage_unit_check check ("usage_unit" is null or length("usage_unit") >= 1 and length("usage_unit") <= 40);
alter table "better_supabase"."financing_agreements" add column if not exists "excess_price" bigint not null default 0 constraint bsb_financing_agreements_excess_price_check check ("excess_price" >= 0);
alter table "better_supabase"."financing_agreements" add column if not exists "start_meter" numeric;
alter table "better_supabase"."financing_agreements" add column if not exists "end_meter" numeric;
alter table "better_supabase"."financing_agreements" add column if not exists "activated_at" timestamptz;
alter table "better_supabase"."financing_agreements" add column if not exists "ended_on" date;
alter table "better_supabase"."financing_agreements" add column if not exists "end_reason" text constraint bsb_financing_agreements_end_reason_check check ("end_reason" is null or length("end_reason") <= 2000);
alter table "better_supabase"."financing_agreements" add column if not exists "metadata" jsonb not null default '{}'::jsonb;
alter table "better_supabase"."financing_agreements" add column if not exists "created_by" uuid;
alter table "better_supabase"."financing_agreements" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."financing_agreements" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "financing_agreements_id_idx" on "better_supabase"."financing_agreements" ("id");
create index if not exists "financing_agreements_tenant_idx" on "better_supabase"."financing_agreements" ("tenant_id", "status", "starts_on" desc);
create index if not exists "financing_agreements_asset_idx" on "better_supabase"."financing_agreements" ("asset_id") where "asset_id" is not null;
create index if not exists "financing_agreements_party_idx" on "better_supabase"."financing_agreements" ("tenant_id", "party_type", "party_id");
alter table "better_supabase"."financing_agreements" enable row level security;
grant select on "better_supabase"."financing_agreements" to authenticated;
grant all on "better_supabase"."financing_agreements" to service_role;
create policy bsb_financing_agreements_select on "better_supabase"."financing_agreements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))));

-- The repayment schedule: one row per monthly installment with its principal
-- and interest, and a loan's balloon. Each posts on the ledger once, when due.
-- better_supabase.financing_installments is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."financing_installments" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."financing_installments" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."financing_installments" add column if not exists "agreement_id" uuid references "better_supabase"."financing_agreements" ("id") on delete cascade;
alter table "better_supabase"."financing_installments" add column if not exists "sequence" integer constraint bsb_financing_installments_sequence_check check ("sequence" >= 1);
alter table "better_supabase"."financing_installments" add column if not exists "kind" text not null default 'regular' constraint bsb_financing_installments_kind_check check ("kind" in ('regular', 'balloon'));
alter table "better_supabase"."financing_installments" add column if not exists "due_on" date;
alter table "better_supabase"."financing_installments" add column if not exists "amount" bigint constraint bsb_financing_installments_amount_check check ("amount" >= 0);
alter table "better_supabase"."financing_installments" add column if not exists "principal" bigint;
alter table "better_supabase"."financing_installments" add column if not exists "interest" bigint constraint bsb_financing_installments_interest_check check ("interest" >= 0);
alter table "better_supabase"."financing_installments" add column if not exists "balance_after" bigint constraint bsb_financing_installments_balance_after_check check ("balance_after" >= 0);
alter table "better_supabase"."financing_installments" add column if not exists "status" text not null default 'scheduled' constraint bsb_financing_installments_status_check check ("status" in ('scheduled', 'posted', 'cancelled'));
alter table "better_supabase"."financing_installments" add column if not exists "transaction_id" uuid;
alter table "better_supabase"."financing_installments" add column if not exists "posted_at" timestamptz;
create index if not exists "financing_installments_id_idx" on "better_supabase"."financing_installments" ("id");
create index if not exists "financing_installments_agreement_id_idx" on "better_supabase"."financing_installments" ("agreement_id");
create index if not exists "financing_installments_due_idx" on "better_supabase"."financing_installments" ("tenant_id", "status", "due_on");
create index if not exists "financing_installments_transaction_idx" on "better_supabase"."financing_installments" ("transaction_id") where "transaction_id" is not null;
alter table "better_supabase"."financing_installments" enable row level security;
grant select on "better_supabase"."financing_installments" to authenticated;
grant all on "better_supabase"."financing_installments" to service_role;
create policy bsb_financing_installments_select on "better_supabase"."financing_installments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))));

-- The monthly annuity schedule of an amount financed: each installment's
-- interest on the balance at annual_rate_bps / 12, the rest off the
-- principal, so the balance reaches balloon after term_months. The last
-- installment takes the rounding. With schedule_balloon the balloon is a
-- last installment of its own on the same day; a lease keeps it as the
-- residual value instead. Pure arithmetic over its arguments.
create or replace function "better_supabase"."financing_schedule"(principal bigint, annual_rate_bps integer, term_months integer, balloon bigint, first_due_on date, schedule_balloon boolean)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_r numeric := financing_schedule.annual_rate_bps / 120000.0;
  v_n integer := financing_schedule.term_months;
  v_balance bigint := financing_schedule.principal;
  v_pay bigint;
  v_interest bigint;
  v_part bigint;
  v_due date;
  v_out jsonb := '[]'::jsonb;
begin
  if v_r = 0 then
    v_pay := round((financing_schedule.principal - financing_schedule.balloon)::numeric / v_n);
  else
    v_pay := round((financing_schedule.principal - financing_schedule.balloon / power(1 + v_r, v_n)) * v_r / (1 - power(1 + v_r, -v_n)));
  end if;
  for v_k in 1..v_n loop
    v_interest := round(v_balance * v_r);
    v_part := case when v_k = v_n then v_balance - financing_schedule.balloon else least(v_pay - v_interest, v_balance - financing_schedule.balloon) end;
    v_balance := v_balance - v_part;
    v_due := (financing_schedule.first_due_on + make_interval(months => v_k - 1))::date;
    v_out := v_out || jsonb_build_object('sequence', v_k, 'kind', 'regular', 'dueOn', v_due, 'amount', (v_part + v_interest)::text,
      'principal', v_part::text, 'interest', v_interest::text, 'balanceAfter', v_balance::text);
  end loop;
  if financing_schedule.schedule_balloon and financing_schedule.balloon > 0 then
    v_out := v_out || jsonb_build_object('sequence', v_n + 1, 'kind', 'balloon', 'dueOn', v_due, 'amount', financing_schedule.balloon::text,
      'principal', financing_schedule.balloon::text, 'interest', '0', 'balanceAfter', '0');
  end if;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."financing_schedule"(bigint, integer, integer, bigint, date, boolean) from public, anon, authenticated;

-- The installments, payment and total interest of terms, without saving
-- anything. terms: { kind, price, downPayment, fees, annualRateBps,
-- termMonths, balloon, startsOn, firstDueOn }; money is minor units.
create or replace function "better_supabase"."quote_financing"(tenant uuid, terms jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_terms jsonb := coalesce(quote_financing.terms, '{}'::jsonb);
  v_kind text;
  v_price bigint;
  v_down bigint;
  v_fees bigint;
  v_rate integer;
  v_term integer;
  v_balloon bigint;
  v_starts date;
  v_first date;
  v_principal bigint;
  v_schedule jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', quote_financing.tenant, 'financing.read'), false)) then
    raise exception 'not allowed to read financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  begin
    v_kind := coalesce(nullif(v_terms ->> 'kind', ''), 'loan');
    v_price := (v_terms ->> 'price')::bigint;
    v_down := coalesce((v_terms ->> 'downPayment')::bigint, 0);
    v_fees := coalesce((v_terms ->> 'fees')::bigint, 0);
    v_rate := coalesce((v_terms ->> 'annualRateBps')::integer, 0);
    v_term := (v_terms ->> 'termMonths')::integer;
    v_balloon := coalesce((v_terms ->> 'balloon')::bigint, 0);
    v_starts := coalesce((v_terms ->> 'startsOn')::date, current_date);
    v_first := coalesce((v_terms ->> 'firstDueOn')::date, (v_starts + interval '1 month')::date);
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
      raise exception 'terms hold whole minor units, a rate in basis points, a term in months and ISO dates' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  if v_kind not in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease') then
    raise exception 'kind is loan, hire_purchase, finance_lease or operating_lease' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_price is null or v_price <= 0 or v_down < 0 or v_down >= v_price or v_fees < 0 then
    raise exception 'the price is more than zero and more than the down payment, and fees are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_term is null or v_term not between 1 and 600 or v_rate not between 0 and 100000 then
    raise exception 'the term is 1 to 600 months and the rate 0 to 100000 basis points' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_principal := v_price - v_down + v_fees;
  if v_balloon < 0 or v_balloon >= v_principal then
    raise exception 'a balloon or residual is zero or more and less than the amount financed' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_first < v_starts then
    raise exception 'the first installment is due on or after the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_schedule := "better_supabase"."financing_schedule"(v_principal, v_rate, v_term, v_balloon, v_first, v_kind in ('loan', 'hire_purchase'));
  return jsonb_build_object('kind', v_kind, 'principal', v_principal::text, 'payment', (v_schedule -> 0 ->> 'amount'),
    'balloon', v_balloon::text, 'firstDueOn', v_first,
    'totalInterest', (select sum((s ->> 'interest')::bigint) from jsonb_array_elements(v_schedule) s)::text,
    'totalPayable', (v_down + (select sum((s ->> 'amount')::bigint) from jsonb_array_elements(v_schedule) s)
      + case when v_kind in ('loan', 'hire_purchase') then 0 else v_balloon end)::text,
    'installments', v_schedule);
end;
$$;
revoke execute on function "better_supabase"."quote_financing"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."quote_financing"(uuid, jsonb) to authenticated, service_role;

-- Creates a draft agreement with its schedule. terms: the quote_financing
-- terms plus { assetId, title, usageAllowance (a year), usageUnit,
-- excessPrice, currency, metadata }. fields: the extra columns to set.

create or replace function "better_supabase"."create_financing_agreement"(tenant uuid, party_type text, party_id text, terms jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_terms jsonb := coalesce(create_financing_agreement.terms, '{}'::jsonb);
  v_kind text;
  v_price bigint;
  v_down bigint;
  v_fees bigint;
  v_rate integer;
  v_term integer;
  v_balloon bigint;
  v_starts date;
  v_first date;
  v_principal bigint;
  v_schedule jsonb;
  v_asset uuid;
  v_asset_name text;
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_financing_agreement.tenant, 'financing.manage'), false)) then
    raise exception 'not allowed to manage financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  if create_financing_agreement.party_type is null or create_financing_agreement.party_id is null
    or not false then
    raise exception 'the borrower is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_PARTY_INVALID';
  end if;
  begin
    v_asset := nullif(v_terms ->> 'assetId', '')::uuid;
  exception
    when invalid_text_representation then
      raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
  end;
  if v_asset is not null then
    select a."name" into v_asset_name from "better_supabase"."assets" a
      where a."id" = v_asset and a."tenant_id" = create_financing_agreement.tenant;
    if not found then
      raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
    end if;
  end if;
  if coalesce(v_terms ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  begin
    v_kind := coalesce(nullif(v_terms ->> 'kind', ''), 'loan');
    v_price := (v_terms ->> 'price')::bigint;
    v_down := coalesce((v_terms ->> 'downPayment')::bigint, 0);
    v_fees := coalesce((v_terms ->> 'fees')::bigint, 0);
    v_rate := coalesce((v_terms ->> 'annualRateBps')::integer, 0);
    v_term := (v_terms ->> 'termMonths')::integer;
    v_balloon := coalesce((v_terms ->> 'balloon')::bigint, 0);
    v_starts := coalesce((v_terms ->> 'startsOn')::date, current_date);
    v_first := coalesce((v_terms ->> 'firstDueOn')::date, (v_starts + interval '1 month')::date);
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
      raise exception 'terms hold whole minor units, a rate in basis points, a term in months and ISO dates' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  if v_kind not in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease') then
    raise exception 'kind is loan, hire_purchase, finance_lease or operating_lease' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_price is null or v_price <= 0 or v_down < 0 or v_down >= v_price or v_fees < 0 then
    raise exception 'the price is more than zero and more than the down payment, and fees are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_term is null or v_term not between 1 and 600 or v_rate not between 0 and 100000 then
    raise exception 'the term is 1 to 600 months and the rate 0 to 100000 basis points' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_principal := v_price - v_down + v_fees;
  if v_balloon < 0 or v_balloon >= v_principal then
    raise exception 'a balloon or residual is zero or more and less than the amount financed' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_first < v_starts then
    raise exception 'the first installment is due on or after the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_schedule := "better_supabase"."financing_schedule"(v_principal, v_rate, v_term, v_balloon, v_first, v_kind in ('loan', 'hire_purchase'));
  if v_kind <> 'loan' and v_asset is null then
    raise exception 'hire purchase and leases finance an asset' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
  end if;
  begin
    insert into "better_supabase"."financing_agreements" ("tenant_id", "asset_id", "party_type", "party_id", "title", "kind", "currency",
      "price", "down_payment", "fees", "principal", "annual_rate_bps", "term_months", "balloon", "payment",
      "starts_on", "first_due_on", "usage_allowance", "usage_unit", "excess_price", "metadata", "created_by")
    values (create_financing_agreement.tenant, v_asset, create_financing_agreement.party_type, create_financing_agreement.party_id,
      coalesce(nullif(trim(v_terms ->> 'title'), ''), left(coalesce(v_asset_name, 'Loan'), 180) || ' ' || replace(v_kind, '_', ' ')),
      v_kind, v_terms ->> 'currency', v_price, v_down, v_fees, v_principal, v_rate, v_term, v_balloon, (v_schedule -> 0 ->> 'amount')::bigint,
      v_starts, v_first, (v_terms ->> 'usageAllowance')::numeric, nullif(v_terms ->> 'usageUnit', ''),
      coalesce((v_terms ->> 'excessPrice')::bigint, 0), coalesce(v_terms -> 'metadata', '{}'::jsonb), auth.uid())
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'a usage allowance and an excess price are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  insert into "better_supabase"."financing_installments" ("tenant_id", "agreement_id", "sequence", "kind", "due_on", "amount", "principal", "interest", "balance_after")
  select v_row."tenant_id", v_row."id", (s ->> 'sequence')::integer, s ->> 'kind', (s ->> 'dueOn')::date, (s ->> 'amount')::bigint,
    (s ->> 'principal')::bigint, (s ->> 'interest')::bigint, (s ->> 'balanceAfter')::bigint
  from jsonb_array_elements(v_schedule) s;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_financing_agreement"(uuid, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_financing_agreement"(uuid, text, text, jsonb) to authenticated, service_role;

-- Starts a draft agreement: the amount financed goes on the agreement's
-- principal account, against the amount paid out (price less the down
-- payment) and the financed fees as income. start_meter is the asset's
-- odometer or hour meter, for an operating lease's usage allowance.
-- @bsb-human-only
create or replace function "better_supabase"."activate_financing_agreement"(agreement_id uuid, start_meter numeric default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = activate_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft agreement can be activated' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.funded',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_row."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_funded', 'financing.funded:' || v_row."currency", 'Financing paid out ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -(v_row."price" - v_row."down_payment")),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_row."fees"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Amount financed', 'financing.funded:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.funded', memo_params => '{}'::jsonb);
  update "better_supabase"."financing_agreements" x set "status" = 'active', "activated_at" = now(),
      "start_meter" = activate_financing_agreement.start_meter, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."activate_financing_agreement"(uuid, numeric) from public, anon;
grant execute on function "better_supabase"."activate_financing_agreement"(uuid, numeric) to authenticated, service_role;

-- Posts every scheduled installment of an active agreement due on or before
-- through (default today), up to max_rows: what is due moves out of the
-- principal and into interest income. Each installment posts once. Without a
-- tenant it runs for every organization and needs the service role, so a
-- scheduled job can call it.
-- @bsb-human-only
create or replace function "better_supabase"."post_due_installments"(tenant uuid default null, through date default null, max_rows integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_through date := coalesce(post_due_installments.through, current_date);
  v_max integer := least(greatest(coalesce(post_due_installments.max_rows, 500), 1), 5000);
  v_count integer := 0;
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_inst "better_supabase"."financing_installments"%rowtype;
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if post_due_installments.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'posting installments for every organization needs the service role' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', post_due_installments.tenant, 'financing.manage'), false)) then
    raise exception 'not allowed to manage financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  for v_inst in
    select y.* from "better_supabase"."financing_installments" y
    join "better_supabase"."financing_agreements" x on x."id" = y."agreement_id"
    where y."status" = 'scheduled' and y."due_on" <= v_through and x."status" = 'active'
      and (post_due_installments.tenant is null or y."tenant_id" = post_due_installments.tenant)
    order by y."due_on", y."agreement_id", y."sequence"
    limit v_max
    for update of y skip locked
  loop
    select * into v_row from "better_supabase"."financing_agreements" x where x."id" = v_inst."agreement_id";
      v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.installment',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_inst."amount"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_inst."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_inst."interest"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Installment ' || v_inst."sequence", 'financing.installment:' || v_row."id"::text || ':' || v_inst."sequence", v_inst."due_on"::timestamptz,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.installment', memo_params => jsonb_build_object('sequence', v_inst."sequence"));
      update "better_supabase"."financing_installments" y set "status" = 'posted', "transaction_id" = v_tx, "posted_at" = now()
        where y."id" = v_inst."id";
      null;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."post_due_installments"(uuid, date, integer) from public, anon;
grant execute on function "better_supabase"."post_due_installments"(uuid, date, integer) to authenticated, service_role;

-- Records a payment from the borrower against what is due. With a reference
-- a second call returns the first payment.
create or replace function "better_supabase"."record_financing_payment"(agreement_id uuid, amount bigint, paid_at timestamptz default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_key text;
  v_tx uuid;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = record_financing_payment.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" = 'draft' then
    raise exception 'a draft agreement takes no payments' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if record_financing_payment.amount is null or record_financing_payment.amount <= 0 then
    raise exception 'a payment is more than zero minor units' using errcode = '22023', hint = 'FINANCING_PAYMENT_INVALID';
  end if;
  v_key := case when nullif(trim(record_financing_payment.reference), '') is not null
    then 'financing.payment:' || v_row."id"::text || ':' || trim(record_financing_payment.reference) end;
  select x."id" into v_tx from "better_supabase"."ledger_transactions" x
    where x."tenant_id" = v_row."tenant_id" and x."idempotency_key" = v_key;
  if v_tx is null then
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.payment',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_cash', 'financing.cash:' || v_row."currency", 'Financing cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', record_financing_payment.amount),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -record_financing_payment.amount)),
      'financing', v_row."id"::text, 'Payment', v_key, record_financing_payment.paid_at,
      jsonb_strip_nulls(jsonb_build_object('financingAgreementId', v_row."id", 'reference', nullif(trim(record_financing_payment.reference), ''))),
      memo_key => 'financing.payment', memo_params => '{}'::jsonb);
    null;
  end if;
  return jsonb_build_object('transactionId', v_tx, 'agreementId', v_row."id", 'amount', record_financing_payment.amount::text,
    'currency', v_row."currency", 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text);
end;
$$;
revoke execute on function "better_supabase"."record_financing_payment"(uuid, bigint, timestamptz, text) from public, anon;
grant execute on function "better_supabase"."record_financing_payment"(uuid, bigint, timestamptz, text) to authenticated, service_role;

-- What it takes to pay an active agreement off on payoff_on (default today):
-- what is due and unpaid, the principal outstanding once the installments
-- due by then are posted, the interest accrued since the last of them (on a
-- 365-day year), and a fee.
create or replace function "better_supabase"."quote_financing_payoff"(agreement_id uuid, payoff_on date default null, fee bigint default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_on date := coalesce(quote_financing_payoff.payoff_on, current_date);
  v_due_unposted bigint;
  v_principal_unposted bigint;
  v_since date;
  v_outstanding bigint;
  v_accrued bigint;
  v_arrears bigint;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = quote_financing_payoff.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active agreement can be paid off' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if coalesce(quote_financing_payoff.fee, 0) < 0 then
    raise exception 'a payoff fee is zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  select coalesce(sum(y."amount"), 0), coalesce(sum(y."principal"), 0) into v_due_unposted, v_principal_unposted
    from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled' and y."due_on" <= v_on;
  select coalesce(max(y."due_on"), v_row."starts_on") into v_since
    from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" <> 'cancelled' and y."due_on" <= v_on;
  v_outstanding := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0) - v_principal_unposted;
  v_arrears := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0) + v_due_unposted;
  v_accrued := round(v_outstanding * v_row."annual_rate_bps" / 10000.0 * greatest(v_on - v_since, 0) / 365.0);
  return jsonb_build_object('agreementId', v_row."id", 'payoffOn', v_on, 'currency', v_row."currency",
    'arrears', v_arrears::text, 'outstandingPrincipal', v_outstanding::text, 'accruedInterest', v_accrued::text,
    'fee', coalesce(quote_financing_payoff.fee, 0)::text,
    'total', (v_arrears + v_outstanding + v_accrued + coalesce(quote_financing_payoff.fee, 0))::text);
end;
$$;
revoke execute on function "better_supabase"."quote_financing_payoff"(uuid, date, bigint) from public, anon;
grant execute on function "better_supabase"."quote_financing_payoff"(uuid, date, bigint) to authenticated, service_role;

-- Pays an active agreement off early on settles_on (default today): the
-- installments due by then post, the outstanding principal, the accrued
-- interest and the fee become due at once, and the rest of the schedule is
-- cancelled. Record the borrower's payment with record_financing_payment.
-- @bsb-human-only
create or replace function "better_supabase"."settle_financing_agreement"(agreement_id uuid, settles_on date default null, fee bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_inst "better_supabase"."financing_installments"%rowtype;
  v_on date := coalesce(settle_financing_agreement.settles_on, current_date);
  v_quote jsonb;
  v_outstanding bigint;
  v_accrued bigint;
  v_fee bigint := coalesce(settle_financing_agreement.fee, 0);
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = settle_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  v_quote := "better_supabase"."quote_financing_payoff"(v_row."id", v_on, v_fee);
  for v_inst in
    select * from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled' and y."due_on" <= v_on
    order by y."sequence" for update
  loop
      v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.installment',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_inst."amount"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_inst."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_inst."interest"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Installment ' || v_inst."sequence", 'financing.installment:' || v_row."id"::text || ':' || v_inst."sequence", v_inst."due_on"::timestamptz,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.installment', memo_params => jsonb_build_object('sequence', v_inst."sequence"));
      update "better_supabase"."financing_installments" y set "status" = 'posted', "transaction_id" = v_tx, "posted_at" = now()
        where y."id" = v_inst."id";
      null;
  end loop;
  update "better_supabase"."financing_installments" y set "status" = 'cancelled' where y."agreement_id" = v_row."id" and y."status" = 'scheduled';
  v_outstanding := (v_quote ->> 'outstandingPrincipal')::bigint;
  v_accrued := (v_quote ->> 'accruedInterest')::bigint;
  if v_outstanding + v_accrued + v_fee > 0 then
    perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.settlement',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_outstanding + v_accrued + v_fee),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_outstanding),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -(v_accrued + v_fee)))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Early settlement', 'financing.settlement:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.settlement', memo_params => '{}'::jsonb);
  end if;
  update "better_supabase"."financing_agreements" x set "status" = 'settled', "ended_on" = v_on, "end_reason" = 'Settled early', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."settle_financing_agreement"(uuid, date, bigint) from public, anon;
grant execute on function "better_supabase"."settle_financing_agreement"(uuid, date, bigint) to authenticated, service_role;

-- Ends an agreement whose installments have all posted. A loan or hire
-- purchase is repaid (and the asset is the borrower's). A lease ends with
-- the residual value bought by the lessee when purchase, or the asset
-- returned at that value; with end_meter, usage past the yearly allowance
-- over the term is charged at the excess price.
-- @bsb-human-only
create or replace function "better_supabase"."complete_financing_agreement"(agreement_id uuid, end_meter numeric default null, purchase boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_left bigint;
  v_excess numeric;
  v_charge bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = complete_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active agreement can be completed' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled') then
    raise exception 'installments are still scheduled; post them or settle the agreement' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if complete_financing_agreement.end_meter is not null and v_row."start_meter" is not null
    and complete_financing_agreement.end_meter < v_row."start_meter" then
    raise exception 'the meter reads less than at the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_left := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0);
  if v_left > 0 then
    if v_row."kind" in ('loan', 'hire_purchase') or coalesce(complete_financing_agreement.purchase, false) then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.residual',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Residual value', 'financing.residual:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.residual', memo_params => '{}'::jsonb);
    else
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.residual',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_returned', 'financing.returned:' || v_row."currency", 'Financed assets returned ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Residual value', 'financing.residual:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.residual', memo_params => '{}'::jsonb);
    end if;
  end if;
  v_excess := complete_financing_agreement.end_meter - v_row."start_meter" - v_row."usage_allowance" * v_row."term_months" / 12.0;
  if v_row."excess_price" > 0 and v_excess > 0 then
    v_charge := round(v_excess * v_row."excess_price");
    perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.excess_usage',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_charge),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_charge))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Usage past the allowance', 'financing.excess_usage:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.excess_usage', memo_params => jsonb_build_object('excess', v_excess));
  end if;
  update "better_supabase"."financing_agreements" x set "status" = 'completed', "end_meter" = complete_financing_agreement.end_meter, "ended_on" = current_date,
      "end_reason" = case when x."kind" in ('loan', 'hire_purchase') then 'Repaid'
        when coalesce(complete_financing_agreement.purchase, false) then 'Purchased' else 'Returned' end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."complete_financing_agreement"(uuid, numeric, boolean) from public, anon;
grant execute on function "better_supabase"."complete_financing_agreement"(uuid, numeric, boolean) to authenticated, service_role;

-- Ends an agreement before its term. A draft ends without touching the
-- ledger. An active agreement (a default, a repossession) cancels the rest
-- of the schedule and calls in the outstanding principal: it becomes due.
-- @bsb-human-only
create or replace function "better_supabase"."terminate_financing_agreement"(agreement_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_left bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = terminate_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" not in ('draft', 'active') then
    raise exception 'this agreement has already ended' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  update "better_supabase"."financing_installments" y set "status" = 'cancelled' where y."agreement_id" = v_row."id" and y."status" = 'scheduled';
  if v_row."status" = 'active' then
    v_left := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0);
    if v_left > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'financing.called_in',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Outstanding principal called in', 'financing.called_in:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.called_in', memo_params => '{}'::jsonb);
    end if;
  end if;
  update "better_supabase"."financing_agreements" x set "status" = 'terminated', "ended_on" = current_date,
      "end_reason" = nullif(trim(terminate_financing_agreement.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."terminate_financing_agreement"(uuid, text) from public, anon;
grant execute on function "better_supabase"."terminate_financing_agreement"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."get_financing_agreement"(agreement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = get_financing_agreement.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_financing_agreement"(uuid) from public, anon;
grant execute on function "better_supabase"."get_financing_agreement"(uuid) to authenticated, service_role;

-- Agreements, latest start first. filters is { status, kind, assetId,
-- partyType, partyId (each a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_financing_agreements"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_financing_agreements.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_financing_agreements.tenant, 'financing.read'), false)) then
    raise exception 'not allowed to read financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
      select 1 from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startsOn', 'createdAt') then
    raise exception 'sort is one of startsOn, createdAt' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_on", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."starts_on" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."starts_on" <= (v_after ->> 0)::date
          and (
            (x."starts_on" < (v_after ->> 0)::date)
            or (x."starts_on" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."starts_on" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_on", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."starts_on" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."starts_on" <= (v_after ->> 0)::date
          and (
            (x."starts_on" < (v_after ->> 0)::date)
            or (x."starts_on" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."starts_on" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."financing_agreements" x
      where x."tenant_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_financing_agreements"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_financing_agreements"(uuid, jsonb) to authenticated, service_role;

-- An agreement's schedule, in order.
create or replace function "better_supabase"."list_financing_installments"(agreement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = list_financing_installments.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'agreementId', y."agreement_id", 'sequence', y."sequence",
      'kind', y."kind", 'dueOn', y."due_on", 'amount', y."amount"::text,
      'principal', y."principal"::text, 'interest', y."interest"::text,
      'balanceAfter', y."balance_after"::text, 'status', y."status",
      'transactionId', y."transaction_id", 'postedAt', y."posted_at", 'currency', v_row."currency") order by y."sequence"), '[]'::jsonb)
    from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id"
  );
end;
$$;
revoke execute on function "better_supabase"."list_financing_installments"(uuid) from public, anon;
grant execute on function "better_supabase"."list_financing_installments"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."financing_agreements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."financing_agreements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."financing_agreements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."financing_agreements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."financing_installments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."financing_installments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."financing_installments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."financing_installments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."financing_agreements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_190_financing.sql
-- better-supabase module: financing
-- @bsb-block-data financing
-- @bsb-hash sha256:d794ce6b2696275828fa7c15b7c851f90e80f4d52a7df328882d750d6e619c99
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('financing', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_190_financing.sql
-- better-supabase module: financing
-- @bsb-block financing@1 managed
-- @bsb-hash sha256:9e9713526ab6686408d1018a4a35e1f590cd339c7e043710488f6ca8ea942fe5
-- Loans, hire purchase, and finance and operating leases of assets to parties: monthly annuity schedules with down payment, financed fees, APR, balloon or residual value, installments posted on the ledger when due and split into principal and interest, payoff quotes and early settlement, purchase or return at the end with excess usage charged, and termination that calls in the outstanding principal.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Financing: loans, hire purchase, and finance and operating leases repaid in
-- monthly annuity installments with a balloon or residual value. The schedule
-- splits each installment into principal and interest; installments post on
-- the ledger when due, and an early payoff, a purchase at the residual or a
-- return with excess usage closes the agreement.

-- A loan, hire purchase or lease of an asset (or of nothing, for a plain
-- loan) to a party, repaid in monthly installments with an optional balloon
-- or residual value. Money is minor units (ADR 0037).
create table "better_supabase"."financing_agreements" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "asset_id" uuid references "better_supabase"."assets" ("id") on delete restrict,
  -- The borrower or lessee: a registered subject such as a contact.
  "party_type" text not null,
  "party_id" text not null,
  "title" text not null constraint bsb_financing_agreements_title_check check (length("title") >= 1 and length("title") <= 200),
  "kind" text not null constraint bsb_financing_agreements_kind_check check ("kind" in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease')),
  "status" text not null default 'draft' constraint bsb_financing_agreements_status_check check ("status" in ('draft', 'active', 'completed', 'settled', 'terminated')),
  "currency" char(3) not null constraint bsb_financing_agreements_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- The cash price of the asset, or the loan amount.
  "price" bigint not null constraint bsb_financing_agreements_price_check check ("price" > 0),
  "down_payment" bigint not null default 0 constraint bsb_financing_agreements_down_payment_check check ("down_payment" >= 0),
  -- Fees added to the amount financed, such as an arrangement fee.
  "fees" bigint not null default 0 constraint bsb_financing_agreements_fees_check check ("fees" >= 0),
  -- price - down_payment + fees: the amount financed.
  "principal" bigint not null constraint bsb_financing_agreements_principal_check check ("principal" > 0),
  -- The nominal yearly interest rate in basis points: 599 is 5.99%.
  "annual_rate_bps" integer not null constraint bsb_financing_agreements_annual_rate_bps_check check ("annual_rate_bps" >= 0 and "annual_rate_bps" <= 100000),
  "term_months" integer not null constraint bsb_financing_agreements_term_months_check check ("term_months" >= 1 and "term_months" <= 600),
  -- A loan's or hire purchase's last, larger payment, or a lease's residual
  -- value: what the lessee pays to keep the asset at the end.
  "balloon" bigint not null default 0 constraint bsb_financing_agreements_balloon_check check ("balloon" >= 0),
  -- Each monthly installment.
  "payment" bigint not null constraint bsb_financing_agreements_payment_check check ("payment" >= 0),
  "starts_on" date not null,
  "first_due_on" date not null,
  -- An operating lease's yearly usage allowance, such as 15 000 km, and the
  -- price per usage unit past it, charged at the end.
  "usage_allowance" numeric constraint bsb_financing_agreements_usage_allowance_check check ("usage_allowance" is null or "usage_allowance" >= 0),
  "usage_unit" text constraint bsb_financing_agreements_usage_unit_check check ("usage_unit" is null or length("usage_unit") >= 1 and length("usage_unit") <= 40),
  "excess_price" bigint not null default 0 constraint bsb_financing_agreements_excess_price_check check ("excess_price" >= 0),
  "start_meter" numeric,
  "end_meter" numeric,
  "activated_at" timestamptz,
  "ended_on" date,
  "end_reason" text constraint bsb_financing_agreements_end_reason_check check ("end_reason" is null or length("end_reason") <= 2000),
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_financing_agreements_check check ("down_payment" < "price"),
  constraint bsb_financing_agreements_check1 check ("balloon" < "principal"),
  constraint bsb_financing_agreements_check2 check ("first_due_on" >= "starts_on")
);
create index "financing_agreements_tenant_idx" on "better_supabase"."financing_agreements" ("org_id", "status", "starts_on" desc);
create index "financing_agreements_asset_idx" on "better_supabase"."financing_agreements" ("asset_id") where "asset_id" is not null;
create index "financing_agreements_party_idx" on "better_supabase"."financing_agreements" ("org_id", "party_type", "party_id");
alter table "better_supabase"."financing_agreements" enable row level security;
revoke all on "better_supabase"."financing_agreements" from public, anon, authenticated;
grant select on "better_supabase"."financing_agreements" to authenticated;
grant all on "better_supabase"."financing_agreements" to service_role;
create policy bsb_financing_agreements_read on "better_supabase"."financing_agreements"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))));

-- The repayment schedule: one row per monthly installment with its principal
-- and interest, and a loan's balloon. Each posts on the ledger once, when due.
create table "better_supabase"."financing_installments" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "agreement_id" uuid not null references "better_supabase"."financing_agreements" ("id") on delete cascade,
  "sequence" integer not null constraint bsb_financing_installments_sequence_check check ("sequence" >= 1),
  "kind" text not null default 'regular' constraint bsb_financing_installments_kind_check check ("kind" in ('regular', 'balloon')),
  "due_on" date not null,
  "amount" bigint not null constraint bsb_financing_installments_amount_check check ("amount" >= 0),
  "principal" bigint not null,
  "interest" bigint not null constraint bsb_financing_installments_interest_check check ("interest" >= 0),
  "balance_after" bigint not null constraint bsb_financing_installments_balance_after_check check ("balance_after" >= 0),
  "status" text not null default 'scheduled' constraint bsb_financing_installments_status_check check ("status" in ('scheduled', 'posted', 'cancelled')),
  "transaction_id" uuid,
  "posted_at" timestamptz,
  unique ("agreement_id", "sequence"),
  constraint bsb_financing_installments_check check ("amount" = "principal" + "interest")
);
create index "financing_installments_due_idx" on "better_supabase"."financing_installments" ("org_id", "status", "due_on");
create index "financing_installments_transaction_idx" on "better_supabase"."financing_installments" ("transaction_id") where "transaction_id" is not null;
alter table "better_supabase"."financing_installments" enable row level security;
revoke all on "better_supabase"."financing_installments" from public, anon, authenticated;
grant select on "better_supabase"."financing_installments" to authenticated;
grant all on "better_supabase"."financing_installments" to service_role;
create policy bsb_financing_installments_read on "better_supabase"."financing_installments"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))));

-- The monthly annuity schedule of an amount financed: each installment's
-- interest on the balance at annual_rate_bps / 12, the rest off the
-- principal, so the balance reaches balloon after term_months. The last
-- installment takes the rounding. With schedule_balloon the balloon is a
-- last installment of its own on the same day; a lease keeps it as the
-- residual value instead. Pure arithmetic over its arguments.
create or replace function "better_supabase"."financing_schedule"(principal bigint, annual_rate_bps integer, term_months integer, balloon bigint, first_due_on date, schedule_balloon boolean)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_r numeric := financing_schedule.annual_rate_bps / 120000.0;
  v_n integer := financing_schedule.term_months;
  v_balance bigint := financing_schedule.principal;
  v_pay bigint;
  v_interest bigint;
  v_part bigint;
  v_due date;
  v_out jsonb := '[]'::jsonb;
begin
  if v_r = 0 then
    v_pay := round((financing_schedule.principal - financing_schedule.balloon)::numeric / v_n);
  else
    v_pay := round((financing_schedule.principal - financing_schedule.balloon / power(1 + v_r, v_n)) * v_r / (1 - power(1 + v_r, -v_n)));
  end if;
  for v_k in 1..v_n loop
    v_interest := round(v_balance * v_r);
    v_part := case when v_k = v_n then v_balance - financing_schedule.balloon else least(v_pay - v_interest, v_balance - financing_schedule.balloon) end;
    v_balance := v_balance - v_part;
    v_due := (financing_schedule.first_due_on + make_interval(months => v_k - 1))::date;
    v_out := v_out || jsonb_build_object('sequence', v_k, 'kind', 'regular', 'dueOn', v_due, 'amount', (v_part + v_interest)::text,
      'principal', v_part::text, 'interest', v_interest::text, 'balanceAfter', v_balance::text);
  end loop;
  if financing_schedule.schedule_balloon and financing_schedule.balloon > 0 then
    v_out := v_out || jsonb_build_object('sequence', v_n + 1, 'kind', 'balloon', 'dueOn', v_due, 'amount', financing_schedule.balloon::text,
      'principal', financing_schedule.balloon::text, 'interest', '0', 'balanceAfter', '0');
  end if;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."financing_schedule"(bigint, integer, integer, bigint, date, boolean) from public, anon, authenticated;

-- The installments, payment and total interest of terms, without saving
-- anything. terms: { kind, price, downPayment, fees, annualRateBps,
-- termMonths, balloon, startsOn, firstDueOn }; money is minor units.
create or replace function "better_supabase"."quote_financing"(tenant uuid, terms jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_terms jsonb := coalesce(quote_financing.terms, '{}'::jsonb);
  v_kind text;
  v_price bigint;
  v_down bigint;
  v_fees bigint;
  v_rate integer;
  v_term integer;
  v_balloon bigint;
  v_starts date;
  v_first date;
  v_principal bigint;
  v_schedule jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', quote_financing.tenant, 'financing.read'), false)) then
    raise exception 'not allowed to read financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  begin
    v_kind := coalesce(nullif(v_terms ->> 'kind', ''), 'loan');
    v_price := (v_terms ->> 'price')::bigint;
    v_down := coalesce((v_terms ->> 'downPayment')::bigint, 0);
    v_fees := coalesce((v_terms ->> 'fees')::bigint, 0);
    v_rate := coalesce((v_terms ->> 'annualRateBps')::integer, 0);
    v_term := (v_terms ->> 'termMonths')::integer;
    v_balloon := coalesce((v_terms ->> 'balloon')::bigint, 0);
    v_starts := coalesce((v_terms ->> 'startsOn')::date, current_date);
    v_first := coalesce((v_terms ->> 'firstDueOn')::date, (v_starts + interval '1 month')::date);
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
      raise exception 'terms hold whole minor units, a rate in basis points, a term in months and ISO dates' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  if v_kind not in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease') then
    raise exception 'kind is loan, hire_purchase, finance_lease or operating_lease' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_price is null or v_price <= 0 or v_down < 0 or v_down >= v_price or v_fees < 0 then
    raise exception 'the price is more than zero and more than the down payment, and fees are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_term is null or v_term not between 1 and 600 or v_rate not between 0 and 100000 then
    raise exception 'the term is 1 to 600 months and the rate 0 to 100000 basis points' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_principal := v_price - v_down + v_fees;
  if v_balloon < 0 or v_balloon >= v_principal then
    raise exception 'a balloon or residual is zero or more and less than the amount financed' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_first < v_starts then
    raise exception 'the first installment is due on or after the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_schedule := "better_supabase"."financing_schedule"(v_principal, v_rate, v_term, v_balloon, v_first, v_kind in ('loan', 'hire_purchase'));
  return jsonb_build_object('kind', v_kind, 'principal', v_principal::text, 'payment', (v_schedule -> 0 ->> 'amount'),
    'balloon', v_balloon::text, 'firstDueOn', v_first,
    'totalInterest', (select sum((s ->> 'interest')::bigint) from jsonb_array_elements(v_schedule) s)::text,
    'totalPayable', (v_down + (select sum((s ->> 'amount')::bigint) from jsonb_array_elements(v_schedule) s)
      + case when v_kind in ('loan', 'hire_purchase') then 0 else v_balloon end)::text,
    'installments', v_schedule);
end;
$$;
revoke execute on function "better_supabase"."quote_financing"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."quote_financing"(uuid, jsonb) to authenticated, service_role;

-- Creates a draft agreement with its schedule. terms: the quote_financing
-- terms plus { assetId, title, usageAllowance (a year), usageUnit,
-- excessPrice, currency, metadata }. fields: the extra columns to set.

create or replace function "better_supabase"."create_financing_agreement"(tenant uuid, party_type text, party_id text, terms jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_terms jsonb := coalesce(create_financing_agreement.terms, '{}'::jsonb);
  v_kind text;
  v_price bigint;
  v_down bigint;
  v_fees bigint;
  v_rate integer;
  v_term integer;
  v_balloon bigint;
  v_starts date;
  v_first date;
  v_principal bigint;
  v_schedule jsonb;
  v_asset uuid;
  v_asset_name text;
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_financing_agreement.tenant, 'financing.manage'), false)) then
    raise exception 'not allowed to manage financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  if create_financing_agreement.party_type is null or create_financing_agreement.party_id is null
    or not false then
    raise exception 'the borrower is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_PARTY_INVALID';
  end if;
  begin
    v_asset := nullif(v_terms ->> 'assetId', '')::uuid;
  exception
    when invalid_text_representation then
      raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
  end;
  if v_asset is not null then
    select a."name" into v_asset_name from "better_supabase"."assets" a
      where a."id" = v_asset and a."org_id" = create_financing_agreement.tenant;
    if not found then
      raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
    end if;
  end if;
  if coalesce(v_terms ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  begin
    v_kind := coalesce(nullif(v_terms ->> 'kind', ''), 'loan');
    v_price := (v_terms ->> 'price')::bigint;
    v_down := coalesce((v_terms ->> 'downPayment')::bigint, 0);
    v_fees := coalesce((v_terms ->> 'fees')::bigint, 0);
    v_rate := coalesce((v_terms ->> 'annualRateBps')::integer, 0);
    v_term := (v_terms ->> 'termMonths')::integer;
    v_balloon := coalesce((v_terms ->> 'balloon')::bigint, 0);
    v_starts := coalesce((v_terms ->> 'startsOn')::date, current_date);
    v_first := coalesce((v_terms ->> 'firstDueOn')::date, (v_starts + interval '1 month')::date);
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
      raise exception 'terms hold whole minor units, a rate in basis points, a term in months and ISO dates' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  if v_kind not in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease') then
    raise exception 'kind is loan, hire_purchase, finance_lease or operating_lease' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_price is null or v_price <= 0 or v_down < 0 or v_down >= v_price or v_fees < 0 then
    raise exception 'the price is more than zero and more than the down payment, and fees are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_term is null or v_term not between 1 and 600 or v_rate not between 0 and 100000 then
    raise exception 'the term is 1 to 600 months and the rate 0 to 100000 basis points' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_principal := v_price - v_down + v_fees;
  if v_balloon < 0 or v_balloon >= v_principal then
    raise exception 'a balloon or residual is zero or more and less than the amount financed' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  if v_first < v_starts then
    raise exception 'the first installment is due on or after the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_schedule := "better_supabase"."financing_schedule"(v_principal, v_rate, v_term, v_balloon, v_first, v_kind in ('loan', 'hire_purchase'));
  if v_kind <> 'loan' and v_asset is null then
    raise exception 'hire purchase and leases finance an asset' using errcode = '22023', hint = 'FINANCING_ASSET_INVALID';
  end if;
  begin
    insert into "better_supabase"."financing_agreements" ("org_id", "asset_id", "party_type", "party_id", "title", "kind", "currency",
      "price", "down_payment", "fees", "principal", "annual_rate_bps", "term_months", "balloon", "payment",
      "starts_on", "first_due_on", "usage_allowance", "usage_unit", "excess_price", "metadata", "created_by")
    values (create_financing_agreement.tenant, v_asset, create_financing_agreement.party_type, create_financing_agreement.party_id,
      coalesce(nullif(trim(v_terms ->> 'title'), ''), left(coalesce(v_asset_name, 'Loan'), 180) || ' ' || replace(v_kind, '_', ' ')),
      v_kind, v_terms ->> 'currency', v_price, v_down, v_fees, v_principal, v_rate, v_term, v_balloon, (v_schedule -> 0 ->> 'amount')::bigint,
      v_starts, v_first, (v_terms ->> 'usageAllowance')::numeric, nullif(v_terms ->> 'usageUnit', ''),
      coalesce((v_terms ->> 'excessPrice')::bigint, 0), coalesce(v_terms -> 'metadata', '{}'::jsonb), auth.uid())
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'a usage allowance and an excess price are zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end;
  insert into "better_supabase"."financing_installments" ("org_id", "agreement_id", "sequence", "kind", "due_on", "amount", "principal", "interest", "balance_after")
  select v_row."org_id", v_row."id", (s ->> 'sequence')::integer, s ->> 'kind', (s ->> 'dueOn')::date, (s ->> 'amount')::bigint,
    (s ->> 'principal')::bigint, (s ->> 'interest')::bigint, (s ->> 'balanceAfter')::bigint
  from jsonb_array_elements(v_schedule) s;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_financing_agreement"(uuid, text, text, jsonb) from public, anon;
grant execute on function "better_supabase"."create_financing_agreement"(uuid, text, text, jsonb) to authenticated, service_role;

-- Starts a draft agreement: the amount financed goes on the agreement's
-- principal account, against the amount paid out (price less the down
-- payment) and the financed fees as income. start_meter is the asset's
-- odometer or hour meter, for an operating lease's usage allowance.
-- @bsb-human-only
create or replace function "better_supabase"."activate_financing_agreement"(agreement_id uuid, start_meter numeric default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = activate_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft agreement can be activated' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  perform "better_supabase"."ledger_post"(v_row."org_id", 'financing.funded',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_row."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_funded', 'financing.funded:' || v_row."currency", 'Financing paid out ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -(v_row."price" - v_row."down_payment")),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_row."fees"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Amount financed', 'financing.funded:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.funded', memo_params => '{}'::jsonb);
  update "better_supabase"."financing_agreements" x set "status" = 'active', "activated_at" = now(),
      "start_meter" = activate_financing_agreement.start_meter, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."activate_financing_agreement"(uuid, numeric) from public, anon;
grant execute on function "better_supabase"."activate_financing_agreement"(uuid, numeric) to authenticated, service_role;

-- Posts every scheduled installment of an active agreement due on or before
-- through (default today), up to max_rows: what is due moves out of the
-- principal and into interest income. Each installment posts once. Without a
-- tenant it runs for every organization and needs the service role, so a
-- scheduled job can call it.
-- @bsb-human-only
create or replace function "better_supabase"."post_due_installments"(tenant uuid default null, through date default null, max_rows integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_through date := coalesce(post_due_installments.through, current_date);
  v_max integer := least(greatest(coalesce(post_due_installments.max_rows, 500), 1), 5000);
  v_count integer := 0;
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_inst "better_supabase"."financing_installments"%rowtype;
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if post_due_installments.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'posting installments for every organization needs the service role' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', post_due_installments.tenant, 'financing.manage'), false)) then
    raise exception 'not allowed to manage financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  for v_inst in
    select y.* from "better_supabase"."financing_installments" y
    join "better_supabase"."financing_agreements" x on x."id" = y."agreement_id"
    where y."status" = 'scheduled' and y."due_on" <= v_through and x."status" = 'active'
      and (post_due_installments.tenant is null or y."org_id" = post_due_installments.tenant)
    order by y."due_on", y."agreement_id", y."sequence"
    limit v_max
    for update of y skip locked
  loop
    select * into v_row from "better_supabase"."financing_agreements" x where x."id" = v_inst."agreement_id";
      v_tx := "better_supabase"."ledger_post"(v_row."org_id", 'financing.installment',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_inst."amount"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_inst."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_inst."interest"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Installment ' || v_inst."sequence", 'financing.installment:' || v_row."id"::text || ':' || v_inst."sequence", v_inst."due_on"::timestamptz,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.installment', memo_params => jsonb_build_object('sequence', v_inst."sequence"));
      update "better_supabase"."financing_installments" y set "status" = 'posted', "transaction_id" = v_tx, "posted_at" = now()
        where y."id" = v_inst."id";
      null;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."post_due_installments"(uuid, date, integer) from public, anon;
grant execute on function "better_supabase"."post_due_installments"(uuid, date, integer) to authenticated, service_role;

-- Records a payment from the borrower against what is due. With a reference
-- a second call returns the first payment.
create or replace function "better_supabase"."record_financing_payment"(agreement_id uuid, amount bigint, paid_at timestamptz default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_key text;
  v_tx uuid;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = record_financing_payment.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" = 'draft' then
    raise exception 'a draft agreement takes no payments' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if record_financing_payment.amount is null or record_financing_payment.amount <= 0 then
    raise exception 'a payment is more than zero minor units' using errcode = '22023', hint = 'FINANCING_PAYMENT_INVALID';
  end if;
  v_key := case when nullif(trim(record_financing_payment.reference), '') is not null
    then 'financing.payment:' || v_row."id"::text || ':' || trim(record_financing_payment.reference) end;
  select x."id" into v_tx from "better_supabase"."ledger_transactions" x
    where x."org_id" = v_row."org_id" and x."idempotency_key" = v_key;
  if v_tx is null then
    v_tx := "better_supabase"."ledger_post"(v_row."org_id", 'financing.payment',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_cash', 'financing.cash:' || v_row."currency", 'Financing cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', record_financing_payment.amount),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -record_financing_payment.amount)),
      'financing', v_row."id"::text, 'Payment', v_key, record_financing_payment.paid_at,
      jsonb_strip_nulls(jsonb_build_object('financingAgreementId', v_row."id", 'reference', nullif(trim(record_financing_payment.reference), ''))),
      memo_key => 'financing.payment', memo_params => '{}'::jsonb);
    null;
  end if;
  return jsonb_build_object('transactionId', v_tx, 'agreementId', v_row."id", 'amount', record_financing_payment.amount::text,
    'currency', v_row."currency", 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text);
end;
$$;
revoke execute on function "better_supabase"."record_financing_payment"(uuid, bigint, timestamptz, text) from public, anon;
grant execute on function "better_supabase"."record_financing_payment"(uuid, bigint, timestamptz, text) to authenticated, service_role;

-- What it takes to pay an active agreement off on payoff_on (default today):
-- what is due and unpaid, the principal outstanding once the installments
-- due by then are posted, the interest accrued since the last of them (on a
-- 365-day year), and a fee.
create or replace function "better_supabase"."quote_financing_payoff"(agreement_id uuid, payoff_on date default null, fee bigint default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_on date := coalesce(quote_financing_payoff.payoff_on, current_date);
  v_due_unposted bigint;
  v_principal_unposted bigint;
  v_since date;
  v_outstanding bigint;
  v_accrued bigint;
  v_arrears bigint;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = quote_financing_payoff.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active agreement can be paid off' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if coalesce(quote_financing_payoff.fee, 0) < 0 then
    raise exception 'a payoff fee is zero or more' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  select coalesce(sum(y."amount"), 0), coalesce(sum(y."principal"), 0) into v_due_unposted, v_principal_unposted
    from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled' and y."due_on" <= v_on;
  select coalesce(max(y."due_on"), v_row."starts_on") into v_since
    from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" <> 'cancelled' and y."due_on" <= v_on;
  v_outstanding := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0) - v_principal_unposted;
  v_arrears := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0) + v_due_unposted;
  v_accrued := round(v_outstanding * v_row."annual_rate_bps" / 10000.0 * greatest(v_on - v_since, 0) / 365.0);
  return jsonb_build_object('agreementId', v_row."id", 'payoffOn', v_on, 'currency', v_row."currency",
    'arrears', v_arrears::text, 'outstandingPrincipal', v_outstanding::text, 'accruedInterest', v_accrued::text,
    'fee', coalesce(quote_financing_payoff.fee, 0)::text,
    'total', (v_arrears + v_outstanding + v_accrued + coalesce(quote_financing_payoff.fee, 0))::text);
end;
$$;
revoke execute on function "better_supabase"."quote_financing_payoff"(uuid, date, bigint) from public, anon;
grant execute on function "better_supabase"."quote_financing_payoff"(uuid, date, bigint) to authenticated, service_role;

-- Pays an active agreement off early on settles_on (default today): the
-- installments due by then post, the outstanding principal, the accrued
-- interest and the fee become due at once, and the rest of the schedule is
-- cancelled. Record the borrower's payment with record_financing_payment.
-- @bsb-human-only
create or replace function "better_supabase"."settle_financing_agreement"(agreement_id uuid, settles_on date default null, fee bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_inst "better_supabase"."financing_installments"%rowtype;
  v_on date := coalesce(settle_financing_agreement.settles_on, current_date);
  v_quote jsonb;
  v_outstanding bigint;
  v_accrued bigint;
  v_fee bigint := coalesce(settle_financing_agreement.fee, 0);
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = settle_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  v_quote := "better_supabase"."quote_financing_payoff"(v_row."id", v_on, v_fee);
  for v_inst in
    select * from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled' and y."due_on" <= v_on
    order by y."sequence" for update
  loop
      v_tx := "better_supabase"."ledger_post"(v_row."org_id", 'financing.installment',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_inst."amount"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_inst."principal"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_inst."interest"))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Installment ' || v_inst."sequence", 'financing.installment:' || v_row."id"::text || ':' || v_inst."sequence", v_inst."due_on"::timestamptz,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.installment', memo_params => jsonb_build_object('sequence', v_inst."sequence"));
      update "better_supabase"."financing_installments" y set "status" = 'posted', "transaction_id" = v_tx, "posted_at" = now()
        where y."id" = v_inst."id";
      null;
  end loop;
  update "better_supabase"."financing_installments" y set "status" = 'cancelled' where y."agreement_id" = v_row."id" and y."status" = 'scheduled';
  v_outstanding := (v_quote ->> 'outstandingPrincipal')::bigint;
  v_accrued := (v_quote ->> 'accruedInterest')::bigint;
  if v_outstanding + v_accrued + v_fee > 0 then
    perform "better_supabase"."ledger_post"(v_row."org_id", 'financing.settlement',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_outstanding + v_accrued + v_fee),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_outstanding),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -(v_accrued + v_fee)))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Early settlement', 'financing.settlement:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.settlement', memo_params => '{}'::jsonb);
  end if;
  update "better_supabase"."financing_agreements" x set "status" = 'settled', "ended_on" = v_on, "end_reason" = 'Settled early', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."settle_financing_agreement"(uuid, date, bigint) from public, anon;
grant execute on function "better_supabase"."settle_financing_agreement"(uuid, date, bigint) to authenticated, service_role;

-- Ends an agreement whose installments have all posted. A loan or hire
-- purchase is repaid (and the asset is the borrower's). A lease ends with
-- the residual value bought by the lessee when purchase, or the asset
-- returned at that value; with end_meter, usage past the yearly allowance
-- over the term is charged at the excess price.
-- @bsb-human-only
create or replace function "better_supabase"."complete_financing_agreement"(agreement_id uuid, end_meter numeric default null, purchase boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_left bigint;
  v_excess numeric;
  v_charge bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = complete_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active agreement can be completed' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id" and y."status" = 'scheduled') then
    raise exception 'installments are still scheduled; post them or settle the agreement' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  if complete_financing_agreement.end_meter is not null and v_row."start_meter" is not null
    and complete_financing_agreement.end_meter < v_row."start_meter" then
    raise exception 'the meter reads less than at the start' using errcode = '22023', hint = 'FINANCING_TERMS_INVALID';
  end if;
  v_left := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0);
  if v_left > 0 then
    if v_row."kind" in ('loan', 'hire_purchase') or coalesce(complete_financing_agreement.purchase, false) then
      perform "better_supabase"."ledger_post"(v_row."org_id", 'financing.residual',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Residual value', 'financing.residual:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.residual', memo_params => '{}'::jsonb);
    else
      perform "better_supabase"."ledger_post"(v_row."org_id", 'financing.residual',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_returned', 'financing.returned:' || v_row."currency", 'Financed assets returned ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Residual value', 'financing.residual:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.residual', memo_params => '{}'::jsonb);
    end if;
  end if;
  v_excess := complete_financing_agreement.end_meter - v_row."start_meter" - v_row."usage_allowance" * v_row."term_months" / 12.0;
  if v_row."excess_price" > 0 and v_excess > 0 then
    v_charge := round(v_excess * v_row."excess_price");
    perform "better_supabase"."ledger_post"(v_row."org_id", 'financing.excess_usage',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_charge),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_income', 'financing.income:' || v_row."currency", 'Financing income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'financing.read', 'financing', null), 'amount', -v_charge))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Usage past the allowance', 'financing.excess_usage:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.excess_usage', memo_params => jsonb_build_object('excess', v_excess));
  end if;
  update "better_supabase"."financing_agreements" x set "status" = 'completed', "end_meter" = complete_financing_agreement.end_meter, "ended_on" = current_date,
      "end_reason" = case when x."kind" in ('loan', 'hire_purchase') then 'Repaid'
        when coalesce(complete_financing_agreement.purchase, false) then 'Purchased' else 'Returned' end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."complete_financing_agreement"(uuid, numeric, boolean) from public, anon;
grant execute on function "better_supabase"."complete_financing_agreement"(uuid, numeric, boolean) to authenticated, service_role;

-- Ends an agreement before its term. A draft ends without touching the
-- ledger. An active agreement (a default, a repossession) cancels the rest
-- of the schedule and calls in the outstanding principal: it becomes due.
-- @bsb-human-only
create or replace function "better_supabase"."terminate_financing_agreement"(agreement_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
  v_left bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = terminate_financing_agreement.agreement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'financing.manage'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  if v_row."status" not in ('draft', 'active') then
    raise exception 'this agreement has already ended' using errcode = 'PT409', hint = 'FINANCING_AGREEMENT_STATUS_INVALID';
  end if;
  update "better_supabase"."financing_installments" y set "status" = 'cancelled' where y."agreement_id" = v_row."id" and y."status" = 'scheduled';
  if v_row."status" = 'active' then
    v_left := coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0);
    if v_left > 0 then
      perform "better_supabase"."ledger_post"(v_row."org_id", 'financing.called_in',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_receivable', 'financing.receivable:' || v_row."id"::text, 'Due ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', v_left),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'financing_principal', 'financing.principal:' || v_row."id"::text, 'Principal ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'financing_agreement', v_row."id"::text, null, true, 'financing.read', 'financing',
      jsonb_build_object('financingAgreementId', v_row."id")), 'amount', -v_left))) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', v_row."id"::text, 'Outstanding principal called in', 'financing.called_in:' || v_row."id"::text, null,
        jsonb_build_object('financingAgreementId', v_row."id"),
        memo_key => 'financing.called_in', memo_params => '{}'::jsonb);
    end if;
  end if;
  update "better_supabase"."financing_agreements" x set "status" = 'terminated', "ended_on" = current_date,
      "end_reason" = nullif(trim(terminate_financing_agreement.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."terminate_financing_agreement"(uuid, text) from public, anon;
grant execute on function "better_supabase"."terminate_financing_agreement"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."get_financing_agreement"(agreement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = get_financing_agreement.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'assetId', v_row."asset_id",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'kind', v_row."kind",
      'status', v_row."status", 'currency', v_row."currency", 'price', v_row."price"::text,
      'downPayment', v_row."down_payment"::text, 'fees', v_row."fees"::text, 'principal', v_row."principal"::text,
      'annualRateBps', v_row."annual_rate_bps", 'termMonths', v_row."term_months", 'balloon', v_row."balloon"::text,
      'payment', v_row."payment"::text, 'startsOn', v_row."starts_on", 'firstDueOn', v_row."first_due_on",
      'usageAllowance', v_row."usage_allowance"::text, 'usageUnit', v_row."usage_unit", 'excessPrice', v_row."excess_price"::text,
      'startMeter', v_row."start_meter"::text, 'endMeter', v_row."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.principal:' || v_row."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'financing.receivable:' || v_row."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = v_row."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', v_row."activated_at", 'endedOn', v_row."ended_on", 'endReason', v_row."end_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_financing_agreement"(uuid) from public, anon;
grant execute on function "better_supabase"."get_financing_agreement"(uuid) to authenticated, service_role;

-- Agreements, latest start first. filters is { status, kind, assetId,
-- partyType, partyId (each a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_financing_agreements"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_financing_agreements.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_financing_agreements.tenant, 'financing.read'), false)) then
    raise exception 'not allowed to read financing' using errcode = '42501', hint = 'FINANCING_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."financing_agreements" x
      where x."org_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
      select 1 from "better_supabase"."financing_agreements" x
      where x."org_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startsOn', 'createdAt') then
    raise exception 'sort is one of startsOn, createdAt' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."org_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_on", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."starts_on" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."org_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."starts_on" <= (v_after ->> 0)::date
          and (
            (x."starts_on" < (v_after ->> 0)::date)
            or (x."starts_on" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."starts_on" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."org_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_on", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."starts_on" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."org_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."starts_on" <= (v_after ->> 0)::date
          and (
            (x."starts_on" < (v_after ->> 0)::date)
            or (x."starts_on" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."starts_on" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."org_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FINANCING_AGREEMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'assetId', x."asset_id",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'kind', x."kind",
      'status', x."status", 'currency', x."currency", 'price', x."price"::text,
      'downPayment', x."down_payment"::text, 'fees', x."fees"::text, 'principal', x."principal"::text,
      'annualRateBps', x."annual_rate_bps", 'termMonths', x."term_months", 'balloon', x."balloon"::text,
      'payment', x."payment"::text, 'startsOn', x."starts_on", 'firstDueOn', x."first_due_on",
      'usageAllowance', x."usage_allowance"::text, 'usageUnit', x."usage_unit", 'excessPrice', x."excess_price"::text,
      'startMeter', x."start_meter"::text, 'endMeter', x."end_meter"::text,
      'outstandingPrincipal', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'financing.principal:' || x."id"::text), 0)::text, 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'financing.receivable:' || x."id"::text), 0)::text, 'nextDue', (select jsonb_build_object('dueOn', y."due_on", 'amount', y."amount"::text) from "better_supabase"."financing_installments" y
      where y."agreement_id" = x."id" and y."status" = 'scheduled' order by y."sequence" limit 1),
      'activatedAt', x."activated_at", 'endedOn', x."ended_on", 'endReason', x."end_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."financing_agreements" x
      where x."org_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."financing_agreements" x
      where x."org_id" = list_financing_agreements.tenant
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
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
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
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_financing_agreements"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_financing_agreements"(uuid, jsonb) to authenticated, service_role;

-- An agreement's schedule, in order.
create or replace function "better_supabase"."list_financing_installments"(agreement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."financing_agreements"%rowtype;
begin
  select * into v_row from "better_supabase"."financing_agreements" x where x."id" = list_financing_installments.agreement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'financing.read'), false)) then
    raise exception 'no such financing agreement you can read' using errcode = 'P0002', hint = 'FINANCING_AGREEMENT_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'agreementId', y."agreement_id", 'sequence', y."sequence",
      'kind', y."kind", 'dueOn', y."due_on", 'amount', y."amount"::text,
      'principal', y."principal"::text, 'interest', y."interest"::text,
      'balanceAfter', y."balance_after"::text, 'status', y."status",
      'transactionId', y."transaction_id", 'postedAt', y."posted_at", 'currency', v_row."currency") order by y."sequence"), '[]'::jsonb)
    from "better_supabase"."financing_installments" y where y."agreement_id" = v_row."id"
  );
end;
$$;
revoke execute on function "better_supabase"."list_financing_installments"(uuid) from public, anon;
grant execute on function "better_supabase"."list_financing_installments"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."financing_agreements" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."financing_agreements" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."financing_agreements" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."financing_agreements" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."financing_installments" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('financing.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."financing_installments" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."financing_installments" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."financing_installments" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."financing_agreements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_190_financing.sql
-- better-supabase module: financing
-- @bsb-block-data financing
-- @bsb-hash sha256:d794ce6b2696275828fa7c15b7c851f90e80f4d52a7df328882d750d6e619c99
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('financing', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
